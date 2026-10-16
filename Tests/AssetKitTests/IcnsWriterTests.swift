import Foundation
import Testing
@testable import AssetKit

@Suite("icns writer")
struct IcnsWriterTests {
    @Test("Writes actool's four elements in actool's order")
    func elements() throws {
        let directory = try #require(Bundle.module.url(
            forResource: "AppIcon", withExtension: "appiconset", subdirectory: "Fixtures/macOS.xcassets"))
        let files = [16.0, 32, 128, 256, 512].flatMap { points in
            [1, 2].map { scale in
                IconFile(
                    idiom: .mac, pointSize: points, scale: scale,
                    sourceURL: directory.appendingPathComponent("icon_\(Int(points))x\(Int(points))@\(scale)x.png"),
                    outputName: "AppIcon"
                )
            }
        }
        let icns = try IcnsWriter.write(files)
        #expect(icns.prefix(4) == Data("icns".utf8))
        #expect(Int(icns.bigEndianUInt32(at: 4)) == icns.count)

        var types: [String] = []
        var offset = 8
        while offset < icns.count {
            types.append(String(decoding: icns[offset..<offset + 4], as: UTF8.self))
            offset += Int(icns.bigEndianUInt32(at: offset + 4))
        }
        #expect(offset == icns.count)
        #expect(types == ["ic13", "ic11", "ic04", "ic07"])
    }

    @Test("PackBits output decodes back to its input")
    func packBitsRoundTrip() {
        let inputs: [[UInt8]] = [
            [],
            [7],
            [1, 2, 3],
            [UInt8](repeating: 9, count: 300),
            (0..<300).map { UInt8($0 % 7 == 0 ? 0 : $0 % 256) },
            [UInt8](repeating: 1, count: 2) + (0..<200).map { UInt8($0 % 256) } + [UInt8](repeating: 4, count: 131),
        ]
        for input in inputs {
            #expect(unpack([UInt8](IcnsWriter.packBits(input))) == input)
        }
    }

    private func unpack(_ packed: [UInt8]) -> [UInt8] {
        var out: [UInt8] = []
        var i = 0
        while i < packed.count {
            let n = Int(packed[i])
            if n < 0x80 {
                out += packed[i + 1...i + 1 + n]
                i += n + 2
            } else {
                out += [UInt8](repeating: packed[i + 1], count: n - 0x7D)
                i += 2
            }
        }
        return out
    }
}

private extension Data {
    func bigEndianUInt32(at offset: Int) -> UInt32 {
        self[startIndex + offset..<startIndex + offset + 4].reduce(0) { $0 << 8 | UInt32($1) }
    }
}
