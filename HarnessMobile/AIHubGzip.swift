import Foundation

/// 纯 Foundation 的 RFC1952 gzip 解压器（DEFLATE stored/fixed/dynamic），供 M2 SSE `z:"g"` 帧使用。
/// 不引入额外系统框架/白名单依赖；AES-GCM 已在解压前认证密文，解压后仍校验 CRC32 与 ISIZE。
enum AIHubGzip {
    enum GzipError: Swift.Error {
        case invalidHeader
        case invalidStream
        case truncated
        case tooLarge
    }

    private static let maxOutputBytes = 16 * 1024 * 1024

    private static let lengthBase: [Int] = [
        3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31,
        35, 43, 51, 59, 67, 83, 99, 115, 131, 163, 195, 227, 258,
    ]
    private static let lengthExtra: [Int] = [
        0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2,
        3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0,
    ]
    private static let distanceBase: [Int] = [
        1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97,
        129, 193, 257, 385, 513, 769, 1025, 1537, 2049, 3073, 4097,
        6145, 8193, 12289, 16385, 24577,
    ]
    private static let distanceExtra: [Int] = [
        0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5,
        6, 6, 7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13,
    ]
    private static let codeLengthOrder: [Int] = [
        16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15,
    ]

    static func inflate(_ data: Data) throws -> Data {
        let bytes = [UInt8](data)
        guard bytes.count >= 18, bytes[0] == 0x1f, bytes[1] == 0x8b, bytes[2] == 8 else {
            throw GzipError.invalidHeader
        }
        let flags = bytes[3]
        var headerPos = 10
        if flags & 0x04 != 0 { // FEXTRA
            guard headerPos + 2 <= bytes.count else { throw GzipError.truncated }
            let extraLen = Int(bytes[headerPos]) | (Int(bytes[headerPos + 1]) << 8)
            headerPos += 2
            guard headerPos + extraLen <= bytes.count else { throw GzipError.truncated }
            headerPos += extraLen
        }
        if flags & 0x08 != 0 { // FNAME
            while headerPos < bytes.count, bytes[headerPos] != 0 { headerPos += 1 }
            guard headerPos < bytes.count else { throw GzipError.truncated }
            headerPos += 1
        }
        if flags & 0x10 != 0 { // FCOMMENT
            while headerPos < bytes.count, bytes[headerPos] != 0 { headerPos += 1 }
            guard headerPos < bytes.count else { throw GzipError.truncated }
            headerPos += 1
        }
        if flags & 0x02 != 0 { // FHCRC
            guard headerPos + 2 <= bytes.count else { throw GzipError.truncated }
            headerPos += 2
        }
        guard headerPos <= bytes.count, bytes.count - headerPos >= 8 else { throw GzipError.truncated }

        let reader = BitReader(Array(bytes[headerPos...]))
        var fixedLengths = [UInt8](repeating: 8, count: 288)
        for index in 144..<256 { fixedLengths[index] = 9 }
        for index in 256..<280 { fixedLengths[index] = 7 }
        let fixedLiteral = try HuffmanTable(lengths: fixedLengths)
        let fixedDistance = try HuffmanTable(lengths: [UInt8](repeating: 5, count: 32))

        var output: [UInt8] = []
        while true {
            let isFinal = try reader.readBits(1) == 1
            let blockType = try reader.readBits(2)
            switch blockType {
            case 0:
                reader.alignToByte()
                let len = try reader.readUInt16()
                let nlen = try reader.readUInt16()
                guard len == (~nlen & 0xFFFF) else { throw GzipError.invalidStream }
                let raw = try reader.readRawBytes(Int(len))
                guard output.count + raw.count <= maxOutputBytes else { throw GzipError.tooLarge }
                output.append(contentsOf: raw)
            case 1:
                try inflateBlock(reader, literal: fixedLiteral, distance: fixedDistance, into: &output)
            case 2:
                let tables = try readDynamicTables(reader)
                try inflateBlock(reader, literal: tables.literal, distance: tables.distance, into: &output)
            default:
                throw GzipError.invalidStream
            }
            if isFinal { break }
        }

        reader.alignToByte()
        let expectedCRC = try reader.readUInt32()
        let expectedSize = try reader.readUInt32()
        guard expectedSize == UInt32(output.count & 0xFFFFFFFF) else { throw GzipError.invalidStream }
        guard crc32(output) == expectedCRC else { throw GzipError.invalidStream }
        return Data(output)
    }

    private static func readDynamicTables(_ reader: BitReader) throws -> (literal: HuffmanTable, distance: HuffmanTable) {
        let literalCount = Int(try reader.readBits(5)) + 257
        let distanceCount = Int(try reader.readBits(5)) + 1
        let codeLengthCount = Int(try reader.readBits(4)) + 4
        var codeLengths = [UInt8](repeating: 0, count: 19)
        for index in 0..<codeLengthCount {
            codeLengths[codeLengthOrder[index]] = UInt8(try reader.readBits(3))
        }
        let codeTable = try HuffmanTable(lengths: codeLengths)
        var allLengths: [UInt8] = []
        allLengths.reserveCapacity(literalCount + distanceCount)
        while allLengths.count < literalCount + distanceCount {
            let symbol = try codeTable.decode(reader)
            switch symbol {
            case 0...15:
                allLengths.append(UInt8(symbol))
            case 16:
                guard let previous = allLengths.last else { throw GzipError.invalidStream }
                let repeatCount = 3 + Int(try reader.readBits(2))
                for _ in 0..<repeatCount {
                    guard allLengths.count < literalCount + distanceCount else { throw GzipError.invalidStream }
                    allLengths.append(previous)
                }
            case 17:
                let repeatCount = 3 + Int(try reader.readBits(3))
                for _ in 0..<repeatCount {
                    guard allLengths.count < literalCount + distanceCount else { throw GzipError.invalidStream }
                    allLengths.append(0)
                }
            case 18:
                let repeatCount = 11 + Int(try reader.readBits(7))
                for _ in 0..<repeatCount {
                    guard allLengths.count < literalCount + distanceCount else { throw GzipError.invalidStream }
                    allLengths.append(0)
                }
            default:
                throw GzipError.invalidStream
            }
        }
        let literalTable = try HuffmanTable(lengths: Array(allLengths.prefix(literalCount)))
        let distanceTable = try HuffmanTable(lengths: Array(allLengths.dropFirst(literalCount)))
        return (literalTable, distanceTable)
    }

    private static func inflateBlock(_ reader: BitReader,
                                     literal: HuffmanTable,
                                     distance: HuffmanTable,
                                     into output: inout [UInt8]) throws {
        while true {
            let symbol = try literal.decode(reader)
            if symbol < 256 {
                guard output.count < maxOutputBytes else { throw GzipError.tooLarge }
                output.append(UInt8(symbol))
            } else if symbol == 256 {
                return
            } else {
                guard symbol >= 257, symbol <= 285 else { throw GzipError.invalidStream }
                let lengthIndex = symbol - 257
                let length = lengthBase[lengthIndex] + Int(try reader.readBits(lengthExtra[lengthIndex]))
                let distanceSymbol = try distance.decode(reader)
                guard distanceSymbol < distanceBase.count else { throw GzipError.invalidStream }
                let back = distanceBase[distanceSymbol] + Int(try reader.readBits(distanceExtra[distanceSymbol]))
                guard back > 0, back <= output.count,
                      output.count + length <= maxOutputBytes else { throw GzipError.invalidStream }
                for _ in 0..<length {
                    output.append(output[output.count - back])
                }
            }
        }
    }

    private static func crc32(_ bytes: [UInt8]) -> UInt32 {
        var crc: UInt32 = 0xFFFFFFFF
        for byte in bytes {
            crc ^= UInt32(byte)
            for _ in 0..<8 {
                crc = (crc >> 1) ^ ((crc & 1) == 1 ? 0xEDB88320 : 0)
            }
        }
        return ~crc
    }

    private final class BitReader {
        private let bytes: [UInt8]
        private var pos = 0
        private var bitBuffer: UInt64 = 0
        private var bitCount = 0

        init(_ bytes: [UInt8]) { self.bytes = bytes }

        func readBits(_ count: Int) throws -> UInt32 {
            guard count >= 0, count <= 24 else { throw GzipError.invalidStream }
            while bitCount < count {
                guard pos < bytes.count else { throw GzipError.truncated }
                bitBuffer |= UInt64(bytes[pos]) << bitCount
                pos += 1
                bitCount += 8
            }
            let mask: UInt64 = count == 0 ? 0 : ((1 << count) - 1)
            let value = UInt32(bitBuffer & mask)
            bitBuffer >>= count
            bitCount -= count
            return value
        }

        func alignToByte() {
            bitBuffer = 0
            bitCount = 0
        }

        func readUInt16() throws -> UInt16 {
            let low = UInt32(try readBits(8))
            let high = UInt32(try readBits(8))
            return UInt16(low | (high << 8))
        }

        func readUInt32() throws -> UInt32 {
            var value: UInt32 = 0
            for shift in stride(from: 0, to: 32, by: 8) {
                value |= UInt32(try readBits(8)) << shift
            }
            return value
        }

        func readRawBytes(_ count: Int) throws -> [UInt8] {
            guard count >= 0, pos + count <= bytes.count else { throw GzipError.truncated }
            let slice = Array(bytes[pos..<(pos + count)])
            pos += count
            return slice
        }
    }

    private struct HuffmanTable {
        private let counts: [Int]
        private let firstCode: [Int]
        private let firstSymbol: [Int]
        private let symbols: [Int]

        init(lengths: [UInt8]) throws {
            var counts = [Int](repeating: 0, count: 16)
            for length in lengths {
                guard length <= 15 else { throw GzipError.invalidStream }
                if length > 0 { counts[Int(length)] += 1 }
            }
            var left = 1
            for bits in 1...15 {
                left <<= 1
                left -= counts[bits]
                guard left >= 0 else { throw GzipError.invalidStream }
            }
            var code = 0
            var symbol = 0
            var firstCode = [Int](repeating: 0, count: 16)
            var firstSymbol = [Int](repeating: 0, count: 16)
            for bits in 1...15 {
                code = (code + counts[bits - 1]) << 1
                symbol += counts[bits - 1]
                firstCode[bits] = code
                firstSymbol[bits] = symbol
            }
            var ordered: [(length: Int, symbol: Int)] = []
            for (index, length) in lengths.enumerated() where length > 0 {
                ordered.append((Int(length), index))
            }
            ordered.sort { $0.length == $1.length ? $0.symbol < $1.symbol : $0.length < $1.length }
            self.counts = counts
            self.firstCode = firstCode
            self.firstSymbol = firstSymbol
            self.symbols = ordered.map { $0.symbol }
        }

        func decode(_ reader: BitReader) throws -> Int {
            var code = 0
            for bits in 1...15 {
                code = (code << 1) | Int(try reader.readBits(1))
                let count = counts[bits]
                if count > 0, code >= firstCode[bits], code < firstCode[bits] + count {
                    return symbols[firstSymbol[bits] + code - firstCode[bits]]
                }
            }
            throw GzipError.invalidStream
        }
    }
}
