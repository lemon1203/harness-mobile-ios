import Foundation

// MARK: - 远程产物元数据与文件下载

/// `/session/artifacts` 的单条只读元数据；状态为 `ok` 时才有 `size` / `mtime`（毫秒时间戳）。
struct AIHubRemoteArtifactInfo: Equatable, Sendable {
    let path: String
    let status: String
    let size: Int?
    let mtime: Int?

    var isAvailable: Bool { status == "ok" }
}

/// 文件下载在进入网络或提交本地临时文件前失败时使用；不携带路径正文、密钥或响应密文。
enum AIHubFileTransferError: Error, LocalizedError, Equatable, Sendable {
    case invalidDestination
    case localFile(String)
    case invalidResponse(String)
    case decryptionFailed
    case integrityCheckFailed(String)

    var errorDescription: String? {
        switch self {
        case .invalidDestination:
            return "本地下载目标无效：需要一个有空父目录的文件 URL。"
        case .localFile(let message):
            return "写入本地临时文件失败：\(message)"
        case .invalidResponse(let message):
            return "远程文件响应不符合约定：\(message)"
        case .decryptionFailed:
            return "远程文件解密失败：密文、分块序号或认证标签未通过校验，请重新下载。"
        case .integrityCheckFailed(let message):
            return "远程文件完整性校验失败：\(message)"
        }
    }
}

/// 与插件 `shared/e2ee-chunks.js` / `mobile/session-file.js` 对齐的固定线上参数。
private enum AIHubFileWire {
    static let chunkBytes = 64 * 1024
    static let rangeBytes = 2 * 1024 * 1024
    static let chunksContentType = "application/x-dsh-e2ee-chunks"
    static let blockOverhead = 4 + AIHubE2EE.nonceByteCount + AIHubE2EE.tagByteCount
}

private struct AIHubPreparedFileRequest {
    let request: URLRequest
    let signedPath: String
    let ts: Int
    let requestNonce: String
    let keys: AIHubE2EE.SessionKeys
}

private struct AIHubRawFileSlice {
    let data: Data
    let response: HTTPURLResponse
    let signedPath: String
    let requestNonce: String
    let downKey: Data
}

private struct AIHubFileRangeHeader {
    let isEncrypted: Bool
    let offset: Int
    let length: Int
    let fileSize: Int
}

extension AIHubDirectClient {

    /// POST `/api/mobile/v1/session/artifacts`：一次最多查 200 条路径，返回与请求顺序一致的可用性、大小和 mtime。
    /// 仅做元数据读取；单条 denied/missing 不会使整次请求失败。
    func remoteArtifactInfos(sessionId: String, paths: [String]) async throws -> [AIHubRemoteArtifactInfo] {
        let sid = sessionId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sid.isEmpty else { throw AIHubDirectError.invalidRequest("缺少 sessionId。") }
        guard paths.count <= 200 else {
            throw AIHubDirectError.invalidRequest("一次最多查询 200 个远程产物路径。")
        }
        var seen = Set<String>()
        var unique: [String] = []
        unique.reserveCapacity(paths.count)
        for path in paths {
            guard !path.isEmpty else {
                throw AIHubDirectError.invalidRequest("远程产物路径不能为空。")
            }
            if seen.insert(path).inserted { unique.append(path) }
        }
        if unique.isEmpty { return [] }

        let reply = try await send(method: "POST",
                                   path: "session/artifacts",
                                   jsonBody: ["sessionId": sid, "paths": unique])
        guard (reply["ok"] as? Bool) == true,
              let rawItems = reply["items"] as? [Any] else {
            throw AIHubDirectError.invalidResponse
        }
        var result: [AIHubRemoteArtifactInfo] = []
        result.reserveCapacity(rawItems.count)
        for rawItem in rawItems {
            guard let item = rawItem as? JSONObject,
                  let path = item["path"] as? String, !path.isEmpty,
                  let status = item["status"] as? String, !status.isEmpty else {
                throw AIHubDirectError.invalidResponse
            }
            result.append(AIHubRemoteArtifactInfo(path: path,
                                                   status: status,
                                                   size: status == "ok" ? Self.nonnegativeJSONInt(item["size"]) : nil,
                                                   mtime: status == "ok" ? Self.nonnegativeJSONInt(item["mtime"]) : nil))
        }
        return result
    }

    /// 下载 `/api/mobile/v1/session/file` 到调用方指定的 App 本地临时文件 URL。
    ///
    /// 文件按 2MiB 对齐分片请求、逐片校验并写入同目录隐藏临时文件，全部成功后才原子替换目标；
    /// 网络/认证/解密失败或 Task 取消都会清理半成品。`remotePath` 只进入 E2EE 请求体，绝不用于拼接本地文件名。
    /// proto2 响应按 `application/x-dsh-e2ee-chunks` 解密；也接受 proto1 的明文文件字节响应。
    /// - Returns: 校验完成的文件总字节数。
    @discardableResult
    func downloadRemoteFile(sessionId: String, path remotePath: String, to destinationURL: URL) async throws -> Int {
        let sid = sessionId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sid.isEmpty else { throw AIHubDirectError.invalidRequest("缺少 sessionId。") }
        guard !remotePath.isEmpty else { throw AIHubDirectError.invalidRequest("缺少远程文件路径。") }

        let destination = destinationURL.standardizedFileURL
        guard destination.isFileURL, !destination.path.isEmpty, !destination.lastPathComponent.isEmpty else {
            throw AIHubFileTransferError.invalidDestination
        }
        let fm = FileManager.default
        let parent = destination.deletingLastPathComponent()
        var parentIsDirectory: ObjCBool = false
        guard fm.fileExists(atPath: parent.path, isDirectory: &parentIsDirectory),
              parentIsDirectory.boolValue else {
            throw AIHubFileTransferError.invalidDestination
        }
        var destinationIsDirectory: ObjCBool = false
        if fm.fileExists(atPath: destination.path, isDirectory: &destinationIsDirectory),
           destinationIsDirectory.boolValue {
            throw AIHubFileTransferError.invalidDestination
        }

        // 不把远端文件名拼进本地路径；临时文件固定落在调用方给出的目标父目录中，保证同卷原子移动。
        let staging = parent.appendingPathComponent(".aihub-download-\(UUID().uuidString).part", isDirectory: false)
        guard fm.createFile(atPath: staging.path, contents: nil, attributes: nil) else {
            throw AIHubFileTransferError.localFile("无法创建临时下载文件。")
        }
        let handle: FileHandle
        do {
            handle = try FileHandle(forWritingTo: staging)
        } catch {
            try? fm.removeItem(at: staging)
            throw AIHubFileTransferError.localFile(error.localizedDescription)
        }

        var committed = false
        do {
            var offset = 0
            var confirmedFileSize: Int?

            while true {
                try Task.checkCancellation()
                let slice = try await fetchFileSlice(sessionId: sid,
                                                     path: remotePath,
                                                     offset: offset,
                                                     requestedLength: AIHubFileWire.rangeBytes)
                let header = try Self.validateFileHeaders(slice.response,
                                                          body: slice.data,
                                                          requestedOffset: offset,
                                                          requestedLength: AIHubFileWire.rangeBytes,
                                                          expectedFileSize: confirmedFileSize)
                if let confirmedFileSize, confirmedFileSize != header.fileSize {
                    throw AIHubFileTransferError.integrityCheckFailed("远程文件大小在下载期间发生变化，请重试。")
                }
                confirmedFileSize = header.fileSize

                let plain: Data
                if header.isEncrypted {
                    plain = try Self.decryptFileRange(data: slice.data,
                                                      plaintextLength: header.length,
                                                      offset: header.offset,
                                                      signedPath: slice.signedPath,
                                                      requestNonce: slice.requestNonce,
                                                      downKey: slice.downKey)
                } else {
                    plain = slice.data
                }
                guard plain.count == header.length else {
                    throw AIHubFileTransferError.integrityCheckFailed("解密后的分片长度与响应头不一致。")
                }
                if !plain.isEmpty {
                    try handle.write(contentsOf: plain)
                }

                let (nextOffset, overflow) = offset.addingReportingOverflow(header.length)
                guard !overflow, nextOffset <= header.fileSize else {
                    throw AIHubFileTransferError.integrityCheckFailed("分片偏移超出文件大小。")
                }
                offset = nextOffset
                guard let total = confirmedFileSize else {
                    throw AIHubFileTransferError.invalidResponse("缺少文件大小。")
                }
                if offset == total { break }
                guard header.length > 0 else {
                    throw AIHubFileTransferError.integrityCheckFailed("远程文件在到达声明大小前提前结束。")
                }
            }

            try Task.checkCancellation()
            try handle.close()
            if fm.fileExists(atPath: destination.path) {
                try fm.replaceItemAt(destination, withItemAt: staging, backupItemName: nil, options: [])
            } else {
                try fm.moveItem(at: staging, to: destination)
            }
            committed = true
            return confirmedFileSize ?? 0
        } catch {
            try? handle.close()
            if !committed { try? fm.removeItem(at: staging) }
            if error is CancellationError { throw error }
            if let typed = error as? AIHubDirectError { throw typed }
            if let typed = error as? AIHubFileTransferError { throw typed }
            throw AIHubFileTransferError.localFile(error.localizedDescription)
        }
    }

    // MARK: 文件下载：签名请求与按片执行

    private func makeSignedFileRequest(jsonBody: JSONObject) throws -> AIHubPreparedFileRequest {
        let normalizedBase = try Self.normalizedBaseURL(baseURL)
        let signedPath = try Self.signedPath(for: "session/file")
        guard !paired.instanceId.isEmpty, !paired.deviceId.isEmpty, !paired.deviceCredential.isEmpty,
              Self.isValidDeviceKey(paired.deviceKeyBase64URL),
              Self.isValidKeyId(paired.keyId) else {
            throw AIHubDirectError.invalidCredentials
        }
        let deviceKey: Data
        do {
            deviceKey = try AIHubE2EE.base64URLDecode(paired.deviceKeyBase64URL)
        } catch {
            throw AIHubDirectError.invalidCredentials
        }
        guard deviceKey.count == AIHubE2EE.keyByteCount else { throw AIHubDirectError.invalidCredentials }
        let keys: AIHubE2EE.SessionKeys
        do {
            keys = try AIHubE2EE.deriveSessionKeys(deviceKey: deviceKey)
        } catch {
            throw AIHubDirectError.invalidCredentials
        }

        let plaintext: Data
        do {
            plaintext = try JSONSerialization.data(withJSONObject: jsonBody, options: [.sortedKeys])
        } catch {
            throw AIHubDirectError.invalidRequest("文件请求参数无效。")
        }
        let sealed: Data
        do {
            sealed = try AIHubE2EE.seal(key: keys.up,
                                        nonce: AIHubE2EE.randomNonce(),
                                        plaintext: plaintext,
                                        aad: Data(AIHubE2EE.upAAD(method: "POST", path: signedPath).utf8))
        } catch {
            throw AIHubDirectError.invalidRequest("无法加密文件请求。")
        }
        let body = AIHubE2EE.upBody(sealedBase64: AIHubE2EE.base64Encode(sealed))
        let ts = currentTimestampMillis()
        let requestNonce = AIHubE2EE.base64URLEncode(AIHubE2EE.randomNonce())
        let canonical = AIHubE2EE.canonicalString(method: "POST",
                                                  path: signedPath,
                                                  query: "",
                                                  ts: ts,
                                                  nonce: requestNonce,
                                                  body: body)
        let signature = AIHubE2EE.sign(sigKey: keys.sig, canonical: canonical)
        guard let url = URL(string: normalizedBase.absoluteString + signedPath) else {
            throw AIHubDirectError.invalidBaseURL
        }

        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 60)
        request.httpMethod = "POST"
        request.httpBody = body
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/x-dsh-e2ee-chunks, application/octet-stream;q=0.9, */*;q=0.1",
                         forHTTPHeaderField: "Accept")
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        request.setValue("no-store", forHTTPHeaderField: "Cache-Control")
        request.setValue(String(AIHubE2EE.protoVersion), forHTTPHeaderField: "X-Dsh-Proto")
        request.setValue(paired.keyId, forHTTPHeaderField: "X-Dsh-Key-Id")
        request.setValue(String(ts), forHTTPHeaderField: "X-Dsh-Ts")
        request.setValue(requestNonce, forHTTPHeaderField: "X-Dsh-Nonce")
        request.setValue(signature, forHTTPHeaderField: "X-Dsh-Sig")
        request.setValue(paired.deviceCredential, forHTTPHeaderField: "X-Dsh-Device-Credential")
        request.setValue(paired.deviceId, forHTTPHeaderField: "X-Dsh-Device")
        request.setValue(paired.instanceId, forHTTPHeaderField: "X-Dsh-Instance")
        request.setValue("Harness Mobile", forHTTPHeaderField: "X-Dsh-Device-Name")
        request.setValue("ios", forHTTPHeaderField: "X-Dsh-Platform")
        return AIHubPreparedFileRequest(request: request,
                                        signedPath: signedPath,
                                        ts: ts,
                                        requestNonce: requestNonce,
                                        keys: keys)
    }

    /// 一次只取一个对齐分片；时钟偏差重新校准后最多重试一次，每次都用新的 ts/nonce/请求密文。
    private func fetchFileSlice(sessionId: String,
                                path: String,
                                offset: Int,
                                requestedLength: Int) async throws -> AIHubRawFileSlice {
        var retriedClockSkew = false
        while true {
            try Task.checkCancellation()
            let prepared = try makeSignedFileRequest(jsonBody: [
                "sessionId": sessionId,
                "path": path,
                "offset": offset,
                "length": requestedLength,
            ])
            let data: Data
            let response: HTTPURLResponse
            do {
                let result = try await session.data(for: prepared.request)
                guard let http = result.1 as? HTTPURLResponse else { throw AIHubDirectError.invalidResponse }
                data = result.0
                response = http
            } catch let error as AIHubDirectError {
                throw error
            } catch is CancellationError {
                throw CancellationError()
            } catch let error as URLError {
                if Task.isCancelled || error.code == .cancelled { throw CancellationError() }
                throw AIHubDirectError.network(Self.friendlyNetworkMessage(for: error))
            } catch {
                if Task.isCancelled { throw CancellationError() }
                throw AIHubDirectError.network("网络请求失败：\(error.localizedDescription)")
            }

            if response.statusCode != 200 && response.statusCode != 206 {
                let retryAfter = Self.retryAfterSeconds(response.value(forHTTPHeaderField: "Retry-After"))
                let failure = fileServerFailure(data: data,
                                                statusCode: response.statusCode,
                                                retryAfter: retryAfter,
                                                prepared: prepared)
                if failure.code == "e2ee-clock-skew", !retriedClockSkew,
                   let serverTime = failure.serverTime, serverTime.isFinite {
                    clockOffsetMs = serverTime - Self.nowMillis()
                    retriedClockSkew = true
                    continue
                }
                throw Self.mapFailure(failure)
            }

            return AIHubRawFileSlice(data: data,
                                     response: response,
                                     signedPath: prepared.signedPath,
                                     requestNonce: prepared.requestNonce,
                                     downKey: prepared.keys.down)
        }
    }

    private func fileServerFailure(data: Data,
                                   statusCode: Int,
                                   retryAfter: Int?,
                                   prepared: AIHubPreparedFileRequest) -> AIHubServerFailure {
        if let outer = Self.jsonObject(data) {
            let candidate = (outer["env"] as? JSONObject) ?? outer
            if let inner = try? decryptEnvelope(candidate,
                                                keys: prepared.keys,
                                                method: "POST",
                                                signedPath: prepared.signedPath,
                                                ts: prepared.ts,
                                                requestNonce: prepared.requestNonce),
               Self.isFailurePayload(inner) {
                return Self.parseServerFailure(raw: inner, statusCode: statusCode, retryAfter: retryAfter)
            }
        }
        return Self.parseServerFailure(data: data, statusCode: statusCode, retryAfter: retryAfter)
    }

    // MARK: 文件下载：响应头、密文块与完整性

    private static func nonnegativeJSONInt(_ raw: Any?) -> Int? {
        guard let number = raw as? NSNumber else { return nil }
        let value = number.doubleValue
        guard value.isFinite, value >= 0, value < 9_223_372_036_854_775_808.0,
              value.rounded() == value else { return nil }
        return Int(value)
    }

    private static func responseHeaderInt(_ response: HTTPURLResponse, _ name: String) -> Int? {
        guard let raw = response.value(forHTTPHeaderField: name)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty, raw.allSatisfy({ $0.isNumber }),
              let value = Int(raw), value >= 0 else { return nil }
        return value
    }

    internal static func mediaType(_ response: HTTPURLResponse) -> String {
        let raw = response.value(forHTTPHeaderField: "Content-Type") ?? ""
        let primary = raw.split(separator: ";", maxSplits: 1, omittingEmptySubsequences: true)
            .first.map { String($0) } ?? ""
        return primary.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private static func validateFileHeaders(_ response: HTTPURLResponse,
                                            body: Data,
                                            requestedOffset: Int,
                                            requestedLength: Int,
                                            expectedFileSize: Int?) throws -> AIHubFileRangeHeader {
        let mime = mediaType(response)
        let isEncrypted = mime == AIHubFileWire.chunksContentType
        if isEncrypted {
            guard response.statusCode == 200 else {
                throw AIHubFileTransferError.invalidResponse("加密文件分片应返回 HTTP 200。")
            }
            guard (response.value(forHTTPHeaderField: "X-Dsh-Proto") ?? "").trimmingCharacters(in: .whitespacesAndNewlines) == "2" else {
                throw AIHubFileTransferError.invalidResponse("加密文件响应缺少协议 v2 标记。")
            }
            guard let innerType = response.value(forHTTPHeaderField: "X-Dsh-Content-Type"),
                  !innerType.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw AIHubFileTransferError.invalidResponse("加密文件响应缺少真实内容类型。")
            }
        } else {
            guard response.statusCode == 200 || response.statusCode == 206 else {
                throw AIHubFileTransferError.invalidResponse("明文文件响应状态码异常。")
            }
            if let proto = response.value(forHTTPHeaderField: "X-Dsh-Proto")?
                .trimmingCharacters(in: .whitespacesAndNewlines), proto == "2" {
                throw AIHubFileTransferError.invalidResponse("协议 v2 文件响应不是加密分块。")
            }
        }
        if let contentEncoding = response.value(forHTTPHeaderField: "Content-Encoding")?
            .trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           !contentEncoding.isEmpty, contentEncoding != "identity" {
            throw AIHubFileTransferError.invalidResponse("文件流不支持传输压缩（\(contentEncoding)）。")
        }
        guard let contentLength = responseHeaderInt(response, "Content-Length"),
              contentLength == body.count else {
            throw AIHubFileTransferError.invalidResponse("Content-Length 与实际收到的字节数不一致。")
        }
        guard let rangeStart = responseHeaderInt(response, "X-Dsh-Range-Start"),
              let rangeLength = responseHeaderInt(response, "X-Dsh-Range-Length"),
              let fileSize = responseHeaderInt(response, "X-Dsh-File-Size") else {
            throw AIHubFileTransferError.invalidResponse("缺少文件范围响应头。")
        }
        guard rangeStart == requestedOffset else {
            throw AIHubFileTransferError.integrityCheckFailed("响应分片起点与请求偏移不一致。")
        }
        if let expectedFileSize, expectedFileSize != fileSize {
            throw AIHubFileTransferError.integrityCheckFailed("远程文件大小在下载期间发生变化，请重试。")
        }
        guard fileSize >= requestedOffset else {
            throw AIHubFileTransferError.integrityCheckFailed("声明文件大小小于当前读取偏移。")
        }
        let expectedRangeLength = min(requestedLength, fileSize - requestedOffset)
        guard rangeLength == expectedRangeLength else {
            throw AIHubFileTransferError.integrityCheckFailed("响应分片长度与请求范围不一致。")
        }
        guard rangeLength <= AIHubFileWire.rangeBytes else {
            throw AIHubFileTransferError.invalidResponse("响应分片超过 2MiB 上限。")
        }

        if isEncrypted {
            let fullBlocks = rangeLength / AIHubFileWire.chunkBytes
            let blockCount = fullBlocks + 1
            let expectedWireLength = rangeLength + blockCount * AIHubFileWire.blockOverhead
            guard body.count == expectedWireLength else {
                throw AIHubFileTransferError.integrityCheckFailed("加密分片总长度与声明范围不一致。")
            }
        } else {
            guard body.count == rangeLength else {
                throw AIHubFileTransferError.integrityCheckFailed("明文分片长度与声明范围不一致。")
            }
        }
        return AIHubFileRangeHeader(isEncrypted: isEncrypted,
                                    offset: rangeStart,
                                    length: rangeLength,
                                    fileSize: fileSize)
    }

    /// 解密一个从 `offset` 起的范围响应。插件每 64KiB 一块，并且无论范围是否整块对齐都再发一个尾块
    /// （尾块明文可为 0 字节）。块序号从 `offset / 64KiB + 1` 起；AAD 的 nonce 是本次 HTTP 请求头 nonce。
    private static func decryptFileRange(data: Data,
                                         plaintextLength: Int,
                                         offset: Int,
                                         signedPath: String,
                                         requestNonce: String,
                                         downKey: Data) throws -> Data {
        guard plaintextLength >= 0, plaintextLength <= AIHubFileWire.rangeBytes else {
            throw AIHubFileTransferError.invalidResponse("范围长度无效。")
        }
        let fullBlocks = plaintextLength / AIHubFileWire.chunkBytes
        let remainder = plaintextLength % AIHubFileWire.chunkBytes
        let blockCount = fullBlocks + 1
        let expectedWireLength = plaintextLength + blockCount * AIHubFileWire.blockOverhead
        guard data.count == expectedWireLength else {
            throw AIHubFileTransferError.integrityCheckFailed("加密分片总长度无效。")
        }

        var plaintext = Data()
        plaintext.reserveCapacity(plaintextLength)
        var cursor = 0
        let baseSeq = offset / AIHubFileWire.chunkBytes + 1
        for blockIndex in 0..<blockCount {
            try Task.checkCancellation()
            let expectedPlainLength = blockIndex < fullBlocks ? AIHubFileWire.chunkBytes : remainder
            let expectedDeclaredLength = expectedPlainLength + AIHubE2EE.tagByteCount
            guard data.count - cursor >= 4 else {
                throw AIHubFileTransferError.integrityCheckFailed("加密分块头不完整。")
            }
            let start = data.startIndex + cursor
            let declaredLength = (Int(data[start]) << 24)
                | (Int(data[start + 1]) << 16)
                | (Int(data[start + 2]) << 8)
                | Int(data[start + 3])
            guard declaredLength == expectedDeclaredLength else {
                throw AIHubFileTransferError.integrityCheckFailed("加密分块长度与预期不符。")
            }
            let sealedLength = AIHubE2EE.nonceByteCount + declaredLength
            let totalLength = 4 + sealedLength
            guard data.count - cursor >= totalLength else {
                throw AIHubFileTransferError.integrityCheckFailed("加密分块内容不完整。")
            }
            let sealedStart = start + 4
            let sealed = data.subdata(in: sealedStart..<(sealedStart + sealedLength))
            let aad = Data(AIHubE2EE.fileAAD(path: signedPath,
                                             nonce: requestNonce,
                                             seq: baseSeq + blockIndex).utf8)
            let clear: Data
            do {
                clear = try AIHubE2EE.open(key: downKey, sealed: sealed, aad: aad)
            } catch {
                throw AIHubFileTransferError.decryptionFailed
            }
            guard clear.count == expectedPlainLength else {
                throw AIHubFileTransferError.integrityCheckFailed("解密后的分块长度与预期不符。")
            }
            plaintext.append(clear)
            cursor += totalLength
        }
        guard cursor == data.count, plaintext.count == plaintextLength else {
            throw AIHubFileTransferError.integrityCheckFailed("加密分片块数与总长度不一致。")
        }
        return plaintext
    }
}
