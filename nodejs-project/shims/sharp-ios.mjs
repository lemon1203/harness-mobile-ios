// Pure-JavaScript JPEG subset for the official image attachment store on iOS.
//
// The packaged sharp binding has no ios-arm64 build, and NodeMobile runs V8
// without JIT/Wasm on iOS, so the native and WebAssembly sharp backends cannot
// load. DSH only uses sharp to validate, orient, resize, and JPEG-encode
// opaque raster images here. This module implements that subset with jpeg-js.

import jpeg from 'jpeg-js';

const MAX_DECODE_MEGAPIXELS = 64;
const MAX_DECODE_MEMORY_MB = 192;
const FRAME_MARKERS = new Set([0xc0, 0xc1, 0xc2]);
const RESIZE_OPTIONS = new Set(['width', 'height', 'fit', 'withoutEnlargement']);
const JPEG_OPTIONS = new Set(['quality']);
const TO_BUFFER_OPTIONS = new Set(['resolveWithObject']);

function unsupported(detail) {
  return new Error(`sharp iOS shim: ${detail} is not supported`);
}

function invalidJpeg(detail) {
  return new Error(`sharp iOS shim: invalid JPEG (${detail})`);
}

function startsWithAscii(bytes, text) {
  if (bytes.length < text.length) return false;
  for (let i = 0; i < text.length; i += 1) {
    if (bytes[i] !== text.charCodeAt(i)) return false;
  }
  return true;
}

function readUInt16(bytes, offset, littleEndian) {
  return littleEndian
    ? bytes[offset] | (bytes[offset + 1] << 8)
    : (bytes[offset] << 8) | bytes[offset + 1];
}

function readUInt32(bytes, offset, littleEndian) {
  if (littleEndian) {
    return (bytes[offset]
      | (bytes[offset + 1] << 8)
      | (bytes[offset + 2] << 16)
      | (bytes[offset + 3] << 24)) >>> 0;
  }
  return ((bytes[offset] << 24)
    | (bytes[offset + 1] << 16)
    | (bytes[offset + 2] << 8)
    | bytes[offset + 3]) >>> 0;
}

function exifOrientation(app1) {
  if (!startsWithAscii(app1, 'Exif\0\0')) return undefined;
  const tiff = app1.subarray(6);
  if (tiff.length < 8) return undefined;
  const littleEndian = tiff[0] === 0x49 && tiff[1] === 0x49;
  const bigEndian = tiff[0] === 0x4d && tiff[1] === 0x4d;
  if (!littleEndian && !bigEndian) return undefined;
  if (readUInt16(tiff, 2, littleEndian) !== 42) return undefined;
  const directoryOffset = readUInt32(tiff, 4, littleEndian);
  if (directoryOffset + 2 > tiff.length) return undefined;
  const entries = readUInt16(tiff, directoryOffset, littleEndian);
  for (let i = 0; i < entries; i += 1) {
    const entry = directoryOffset + 2 + i * 12;
    if (entry + 12 > tiff.length) break;
    if (readUInt16(tiff, entry, littleEndian) !== 0x0112) continue;
    const type = readUInt16(tiff, entry + 2, littleEndian);
    const count = readUInt16(tiff, entry + 4, littleEndian);
    if (type !== 3 || count < 1) return undefined;
    const value = readUInt16(tiff, entry + 8, littleEndian);
    return value >= 1 && value <= 8 ? value : undefined;
  }
  return undefined;
}

function parseJpegHeader(input) {
  const bytes = Buffer.from(input.buffer, input.byteOffset, input.byteLength);
  if (bytes.length < 4 || bytes[0] !== 0xff || bytes[1] !== 0xd8) {
    throw invalidJpeg('missing SOI');
  }

  let offset = 2;
  let frame;
  let scanStart = -1;
  let sawEnd = false;
  let exif;
  let xmp;
  let iptc;
  let icc;
  let comments;
  let orientation;

  while (offset < bytes.length) {
    if (bytes[offset] !== 0xff) throw invalidJpeg('expected marker');
    while (offset < bytes.length && bytes[offset] === 0xff) offset += 1;
    if (offset >= bytes.length) break;
    const marker = bytes[offset];
    offset += 1;

    if (marker === 0xd9) {
      sawEnd = true;
      break;
    }
    if (marker === 0xd8 || marker === 0x01 || (marker >= 0xd0 && marker <= 0xd7)) {
      continue;
    }
    if (marker === 0x00) throw invalidJpeg('unexpected stuffed byte outside scan');
    if (offset + 2 > bytes.length) throw invalidJpeg('truncated segment length');
    const segmentLength = (bytes[offset] << 8) | bytes[offset + 1];
    if (segmentLength < 2 || offset + segmentLength > bytes.length) {
      throw invalidJpeg('truncated segment');
    }
    const payloadStart = offset + 2;
    const payloadEnd = offset + segmentLength;
    const payload = bytes.subarray(payloadStart, payloadEnd);

    if (FRAME_MARKERS.has(marker)) {
      if (payload.length < 6) throw invalidJpeg('short frame header');
      const precision = payload[0];
      const height = (payload[1] << 8) | payload[2];
      const width = (payload[3] << 8) | payload[4];
      const components = payload[5];
      if (precision !== 8) throw invalidJpeg(`unsupported precision ${precision}`);
      if (width < 1 || height < 1) throw invalidJpeg('empty frame');
      if (components !== 1 && components !== 3) {
        throw invalidJpeg(`unsupported component count ${components}`);
      }
      if (payload.length < 6 + components * 3) throw invalidJpeg('short frame component table');
      frame = { width, height, components, progressive: marker === 0xc2 };
    } else if (marker === 0xe1) {
      if (startsWithAscii(payload, 'Exif\0\0')) {
        exif = Buffer.from(payload);
        const parsed = exifOrientation(payload);
        if (parsed !== undefined) orientation = parsed;
      } else if (startsWithAscii(payload, 'http://ns.adobe.com/xap/1.0/\0')) {
        xmp = Buffer.from(payload);
      }
    } else if (marker === 0xe2 && startsWithAscii(payload, 'ICC_PROFILE\0')) {
      icc = Buffer.from(payload);
    } else if (marker === 0xed && startsWithAscii(payload, 'Photoshop 3.0\0')) {
      iptc = Buffer.from(payload);
    } else if (marker === 0xfe) {
      comments = Buffer.from(payload);
    } else if (marker === 0xda) {
      scanStart = payloadEnd;
      break;
    }
    offset = payloadEnd;
  }

  if (!frame) throw invalidJpeg('missing SOF frame');
  if (scanStart < 0) throw invalidJpeg('missing SOS scan');
  if (!sawEnd) {
    for (let i = scanStart; i + 1 < bytes.length; i += 1) {
      if (bytes[i] === 0xff && bytes[i + 1] === 0xd9) {
        sawEnd = true;
        break;
      }
    }
  }

  const metadata = {
    format: 'jpeg',
    size: bytes.length,
    width: frame.width,
    height: frame.height,
    space: frame.components === 1 ? 'b-w' : 'srgb',
    channels: frame.components,
    depth: 'uchar',
    hasAlpha: false,
    hasProfile: icc !== undefined,
    pages: 1,
    isProgressive: frame.progressive,
  };
  if (exif !== undefined) metadata.exif = exif;
  if (xmp !== undefined) metadata.xmp = xmp;
  if (iptc !== undefined) metadata.iptc = iptc;
  if (icc !== undefined) metadata.icc = icc;
  if (comments !== undefined) metadata.comments = comments;
  if (orientation !== undefined) metadata.orientation = orientation;
  return { metadata, complete: sawEnd };
}

function decodeJpeg(input) {
  try {
    const decoded = jpeg.decode(input, {
      useTArray: true,
      formatAsRGBA: true,
      tolerantDecoding: false,
      maxResolutionInMP: MAX_DECODE_MEGAPIXELS,
      maxMemoryUsageInMB: MAX_DECODE_MEMORY_MB,
    });
    return {
      width: decoded.width,
      height: decoded.height,
      data: Buffer.from(decoded.data.buffer, decoded.data.byteOffset, decoded.data.byteLength),
    };
  } catch (error) {
    throw new Error(`sharp iOS shim: JPEG decode failed: ${error instanceof Error ? error.message : String(error)}`);
  }
}

function applyOrientation(image, orientation) {
  if (orientation === undefined || orientation === 1) return image;
  const { width: sw, height: sh, data: source } = image;
  const swapAxes = orientation >= 5;
  const dw = swapAxes ? sh : sw;
  const dh = swapAxes ? sw : sh;
  const destination = Buffer.alloc(dw * dh * 4);

  for (let y = 0; y < dh; y += 1) {
    for (let x = 0; x < dw; x += 1) {
      let sx;
      let sy;
      switch (orientation) {
        case 2: sx = sw - 1 - x; sy = y; break;
        case 3: sx = sw - 1 - x; sy = sh - 1 - y; break;
        case 4: sx = x; sy = sh - 1 - y; break;
        case 5: sx = y; sy = x; break;
        case 6: sx = y; sy = sh - 1 - x; break;
        case 7: sx = sw - 1 - y; sy = sh - 1 - x; break;
        case 8: sx = sw - 1 - y; sy = x; break;
        default: return image;
      }
      const sourceIndex = (sy * sw + sx) * 4;
      const destinationIndex = (y * dw + x) * 4;
      destination[destinationIndex] = source[sourceIndex];
      destination[destinationIndex + 1] = source[sourceIndex + 1];
      destination[destinationIndex + 2] = source[sourceIndex + 2];
      destination[destinationIndex + 3] = source[sourceIndex + 3];
    }
  }
  return { width: dw, height: dh, data: destination };
}

function resizeImage(image, target) {
  const requestedWidth = target.width;
  const requestedHeight = target.height;
  if (requestedWidth === undefined && requestedHeight === undefined) return image;
  let scale = Infinity;
  if (requestedWidth !== undefined) scale = Math.min(scale, requestedWidth / image.width);
  if (requestedHeight !== undefined) scale = Math.min(scale, requestedHeight / image.height);
  if (!Number.isFinite(scale)) return image;
  if (target.withoutEnlargement && scale >= 1) return image;

  const width = Math.max(1, Math.round(image.width * scale));
  const height = Math.max(1, Math.round(image.height * scale));
  if (width === image.width && height === image.height) return image;

  const source = image.data;
  const destination = Buffer.alloc(width * height * 4);
  const xScale = image.width / width;
  const yScale = image.height / height;
  for (let y = 0; y < height; y += 1) {
    const sourceY = (y + 0.5) * yScale - 0.5;
    const y0 = Math.max(0, Math.min(image.height - 1, Math.floor(sourceY)));
    const y1 = Math.max(0, Math.min(image.height - 1, y0 + 1));
    const fy = Math.max(0, Math.min(1, sourceY - Math.floor(sourceY)));
    for (let x = 0; x < width; x += 1) {
      const sourceX = (x + 0.5) * xScale - 0.5;
      const x0 = Math.max(0, Math.min(image.width - 1, Math.floor(sourceX)));
      const x1 = Math.max(0, Math.min(image.width - 1, x0 + 1));
      const fx = Math.max(0, Math.min(1, sourceX - Math.floor(sourceX)));
      const i00 = (y0 * image.width + x0) * 4;
      const i10 = (y0 * image.width + x1) * 4;
      const i01 = (y1 * image.width + x0) * 4;
      const i11 = (y1 * image.width + x1) * 4;
      const out = (y * width + x) * 4;
      for (let channel = 0; channel < 3; channel += 1) {
        const top = source[i00 + channel] * (1 - fx) + source[i10 + channel] * fx;
        const bottom = source[i01 + channel] * (1 - fx) + source[i11 + channel] * fx;
        destination[out + channel] = Math.round(top * (1 - fy) + bottom * fy);
      }
      destination[out + 3] = 255;
    }
  }
  return { width, height, data: destination };
}

class JpegPipeline {
  constructor(input, options = {}, shared = undefined) {
    if (!(input instanceof Uint8Array)) {
      throw new TypeError('sharp iOS shim expects a Buffer or Uint8Array');
    }
    for (const key of Object.keys(options ?? {})) {
      if (key !== 'failOn' && key !== 'limitInputPixels') {
        throw unsupported(`constructor option "${key}"`);
      }
    }
    this.input = Buffer.from(input.buffer, input.byteOffset, input.byteLength);
    this.shared = shared ?? { decoded: undefined, header: undefined };
    this.autoOrient = false;
    this.target = undefined;
    this.output = undefined;
    this.quality = 80;
  }

  clone() {
    const copy = new JpegPipeline(this.input, {}, this.shared);
    copy.autoOrient = this.autoOrient;
    copy.target = this.target;
    copy.output = this.output;
    copy.quality = this.quality;
    return copy;
  }

  header() {
    if (this.shared.header === undefined) this.shared.header = parseJpegHeader(this.input);
    return this.shared.header;
  }

  async metadata() {
    return this.header().metadata;
  }

  rotate(...args) {
    if (args.length !== 0) throw unsupported('rotate() with arguments');
    this.autoOrient = true;
    return this;
  }

  toColourspace(space) {
    if (space !== 'srgb') throw unsupported(`toColourspace("${space}")`);
    return this;
  }

  resize(options) {
    if (options === null || typeof options !== 'object') {
      throw unsupported('resize() without an options object');
    }
    for (const key of Object.keys(options)) {
      if (!RESIZE_OPTIONS.has(key)) throw unsupported(`resize() option "${key}"`);
    }
    if (options.fit !== undefined && options.fit !== 'inside') {
      throw unsupported(`resize() with fit "${options.fit}"`);
    }
    for (const dimension of ['width', 'height']) {
      const value = options[dimension];
      if (value !== undefined && (!Number.isFinite(value) || value <= 0)) {
        throw unsupported(`resize() ${dimension} "${value}"`);
      }
    }
    this.target = { ...options };
    return this;
  }

  jpeg(options = {}) {
    for (const key of Object.keys(options ?? {})) {
      if (!JPEG_OPTIONS.has(key)) throw unsupported(`jpeg() option "${key}"`);
    }
    this.output = 'jpeg';
    this.quality = options?.quality ?? 80;
    return this;
  }

  webp() {
    throw unsupported('webp output');
  }

  raw(...args) {
    if (args.length !== 0) throw unsupported('raw() with arguments');
    this.output = 'raw';
    return this;
  }

  decoded() {
    if (this.shared.decoded === undefined) {
      if (!this.header().complete) throw new Error('sharp iOS shim: JPEG decode failed: missing EOI');
      this.shared.decoded = decodeJpeg(this.input);
    }
    return this.shared.decoded;
  }

  async toBuffer(options = {}) {
    for (const key of Object.keys(options ?? {})) {
      if (!TO_BUFFER_OPTIONS.has(key)) throw unsupported(`toBuffer() option "${key}"`);
    }
    if (this.output !== 'jpeg' && this.output !== 'raw') {
      throw unsupported('toBuffer() without jpeg() or raw()');
    }
    const header = this.header();
    let image = this.decoded();
    if (this.autoOrient) image = applyOrientation(image, header.metadata.orientation);
    if (this.target !== undefined) image = resizeImage(image, this.target);

    let data;
    let info;
    if (this.output === 'raw') {
      data = image.data;
      info = { format: 'raw', size: data.length, width: image.width, height: image.height, channels: 4 };
    } else {
      const encoded = jpeg.encode({ data: image.data, width: image.width, height: image.height }, this.quality);
      data = Buffer.from(encoded.data.buffer, encoded.data.byteOffset, encoded.data.byteLength);
      info = { format: 'jpeg', size: data.length, width: image.width, height: image.height, channels: 3 };
    }
    return options?.resolveWithObject ? { data, info } : data;
  }
}

function sharp(input, options) {
  return new JpegPipeline(input, options);
}

export default sharp;
export { sharp as 'module.exports' };
