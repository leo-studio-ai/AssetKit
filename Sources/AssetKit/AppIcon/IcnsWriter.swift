import Foundation
import PNG

/// Builds the `.icns` actool writes next to the car for a macOS
/// `.appiconset`. actool 26.6 writes four elements, in this order:
///
/// - `ic13` 256 px PNG, from the 128 pt @2x source
/// - `ic11` 32 px PNG, from the 16 pt @2x source
/// - `ic04` 16 px ARGB, from the 16 pt @1x source
/// - `ic07` 128 px PNG, from the 128 pt @1x source
///
/// Larger sizes come from the car's icon renditions. PNG sources are
/// embedded as they are (actool re-encodes them); a size missing from the
/// set drops its element.
enum IcnsWriter {
    static func write(_ files: [IconFile]) throws -> Data {
        var data = Data("icns".utf8) + be32(0)
        for (type, pointSize, scale) in [("ic13", 128.0, 2), ("ic11", 16.0, 2), ("ic04", 16.0, 1), ("ic07", 128.0, 1)] {
            let candidates = files.filter { $0.pointSize == pointSize && $0.scale == scale }
            guard let file = candidates.first(where: { $0.idiom == .mac }) ?? candidates.first else { continue }
            let png = try Data(contentsOf: file.sourceURL)
            let payload = type == "ic04" ? try argb(fromPNG: png) : png
            data += Data(type.utf8) + be32(UInt32(payload.count + 8)) + payload
        }
        data.replaceSubrange(4..<8, with: be32(UInt32(data.count)))
        return data
    }

    /// `ARGB`, then the alpha, red, green and blue planes (straight alpha),
    /// each PackBits-compressed.
    static func argb(fromPNG png: Data) throws -> Data {
        var stream = MemoryBytestream(bytes: [UInt8](png))
        let pixels = try PNG.Image.decompress(stream: &stream).unpack(as: PNG.RGBA<UInt8>.self)
        var data = Data("ARGB".utf8)
        for plane in [pixels.map(\.a), pixels.map(\.r), pixels.map(\.g), pixels.map(\.b)] {
            data += packBits(plane)
        }
        return data
    }

    /// icns PackBits: a byte below 0x80 copies the next n + 1 bytes; a byte
    /// n of 0x80 or more repeats the next byte n - 0x7D times (3...130).
    static func packBits(_ bytes: [UInt8]) -> Data {
        var out = Data()
        var literal: [UInt8] = []
        func flushLiteral() {
            guard !literal.isEmpty else { return }
            out.append(UInt8(literal.count - 1))
            out.append(contentsOf: literal)
            literal.removeAll()
        }
        var i = 0
        while i < bytes.count {
            var run = 1
            while i + run < bytes.count, bytes[i + run] == bytes[i], run < 130 { run += 1 }
            if run >= 3 {
                flushLiteral()
                out.append(UInt8(run + 0x7D))
                out.append(bytes[i])
                i += run
            } else {
                literal.append(bytes[i])
                if literal.count == 128 { flushLiteral() }
                i += 1
            }
        }
        flushLiteral()
        return out
    }

    private static func be32(_ value: UInt32) -> Data {
        withUnsafeBytes(of: value.bigEndian) { Data($0) }
    }
}
