#if canImport(AppKit)
import AppKit
import Foundation
import Testing
@testable import AssetKit

/// Compiles the macOS fixture catalog, places the car in a bundle, and
/// loads every asset through AppKit, which reads it with CoreUI the way a
/// shipping app does. macOS only.
@Suite("CoreUI runtime loading")
struct RuntimeLoadingTests {
    let bundle: Bundle
    let fixture: URL

    init() async throws {
        fixture = try #require(Bundle.module.url(
            forResource: "macOS", withExtension: "xcassets", subdirectory: "Fixtures"))
        let compiler = XCAssetCompiler(
            platform: .macOS, deploymentTarget: "15.0", svgRasterizer: StubSVGRasterizer())
        let result = try await compiler.compile(catalog: fixture)

        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("assetkit-runtime-\(UUID().uuidString).bundle")
        let resources = root.appendingPathComponent("Contents/Resources")
        try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
        try result.carData.write(to: resources.appendingPathComponent("Assets.car"))
        var info: [String: Any] = [
            // Unique per run: AppKit caches bundles by identifier.
            "CFBundleIdentifier": "org.xtool.assetkit.runtime-\(UUID().uuidString)",
            "CFBundlePackageType": "BNDL",
        ]
        for (key, value) in result.appIconBundle?.infoPlistAdditions ?? [:] {
            info[key] = value
        }
        for file in result.appIconBundle?.looseFiles ?? [] {
            try file.data.write(to: resources.appendingPathComponent(file.name))
        }
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            .write(to: root.appendingPathComponent("Contents/Info.plist"))
        bundle = try #require(Bundle(url: root))
    }

    @Test("Images load in light and dark, pixel for pixel", arguments: [
        (NSAppearance.Name.aqua, "glyph@1x.png"),
        (NSAppearance.Name.darkAqua, "glyph-dark@1x.png"),
    ])
    func glyph(appearance: NSAppearance.Name, source: String) throws {
        let image = try #require(bundle.image(forResource: "Glyph"))
        #expect(image.size == NSSize(width: 13, height: 9))
        let loaded = try render(image, appearance: appearance)
        let expected = try pixels(of: fixture.appendingPathComponent("Glyph.imageset/\(source)"))
        #expect(loaded.count == expected.count)
        let maxDifference = zip(loaded, expected).map { abs(Int($0) - Int($1)) }.max() ?? .max
        #expect(maxDifference <= 2, "max channel difference \(maxDifference)")
    }

    @Test("JPEG and SVG images load")
    func otherImages() throws {
        let photo = try #require(bundle.image(forResource: "Photo"))
        #expect(photo.size == NSSize(width: 20, height: 10))
        let green = try render(photo, appearance: .aqua)
        #expect(green[1] > 120 && green[0] < 40 && green[2] < 40, "\(green.prefix(4))")

        let vector = try #require(bundle.image(forResource: "Vector"))
        #expect(vector.size == NSSize(width: 24, height: 24))
        // StubSVGRasterizer paints magenta.
        let magenta = try render(vector, appearance: .aqua)
        #expect(Array(magenta.prefix(4)) == [255, 0, 255, 255])
    }

    @Test("Colors resolve per appearance")
    func colors() throws {
        let accent = try #require(NSColor(named: "Accent", bundle: bundle))
        #expect(components(accent, .aqua, .sRGB) == [1, 0, 0, 1])
        #expect(components(accent, .darkAqua, .sRGB) == [0, 0, 1, 1])

        let wide = try #require(NSColor(named: "Wide", bundle: bundle))
        #expect(components(wide, .aqua, .displayP3) == [0.2, 0.4, 0.6, 1])

        let gray = try #require(NSColor(named: "Gray", bundle: bundle))
        #expect(components(gray, .aqua, .genericGamma22Gray) == [0.5, 1])

        let label = try #require(NSColor(named: "Label", bundle: bundle))
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            #expect(components(label, appearance, .sRGB) == components(.labelColor, appearance, .sRGB))
        }
    }

    @Test("The app icon resolves from the car and the icns", arguments: [16, 32, 128, 512])
    func appIcon(points: Int) throws {
        let name = try #require(bundle.infoDictionary?["CFBundleIconName"] as? String)
        let fromCar = try #require(bundle.image(forResource: name))
        let file = try #require(bundle.infoDictionary?["CFBundleIconFile"] as? String)
        let icnsURL = try #require(bundle.url(forResource: file, withExtension: "icns"))
        let fromIcns = try #require(NSImage(contentsOf: icnsURL))
        #expect(fromIcns.representations.count == 4)
        for icon in [fromCar, fromIcns] {
            icon.size = NSSize(width: points, height: points)
            // Fixture icons are orange with a white center square.
            let pixels = try render(icon, appearance: .aqua)
            #expect(Array(pixels.prefix(4)) == [255, 140, 0, 255])
            let center = (points / 2 * points + points / 2) * 4
            #expect(Array(pixels[center..<center + 4]) == [255, 255, 255, 255])
        }
    }

    /// Draws `image` at its point size and scale 1 under `appearance`, as
    /// RGBA8 in sRGB.
    private func render(_ image: NSImage, appearance: NSAppearance.Name) throws -> [UInt8] {
        let width = Int(image.size.width), height = Int(image.size.height)
        var buffer = [UInt8](repeating: 0, count: width * height * 4)
        try buffer.withUnsafeMutableBytes { raw in
            let context = try #require(CGContext(
                data: raw.baseAddress, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            let previous = NSGraphicsContext.current
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
            defer { NSGraphicsContext.current = previous }
            try #require(NSAppearance(named: appearance)).performAsCurrentDrawingAppearance {
                image.draw(in: NSRect(x: 0, y: 0, width: width, height: height))
            }
        }
        return buffer
    }

    private func pixels(of url: URL) throws -> [UInt8] {
        let image = try #require(NSImage(contentsOf: url))
        return try render(image, appearance: .aqua)
    }

    /// Components of `color` resolved under `appearance` in `space`, rounded
    /// to three decimals.
    private func components(
        _ color: NSColor, _ appearance: NSAppearance.Name, _ space: NSColorSpace
    ) -> [Double] {
        var result: [Double] = []
        NSAppearance(named: appearance)?.performAsCurrentDrawingAppearance {
            guard let converted = color.usingColorSpace(space) else { return }
            var values = [CGFloat](repeating: 0, count: converted.numberOfComponents)
            converted.getComponents(&values)
            result = values.map { ($0 * 1000).rounded() / 1000 }
        }
        return result
    }
}
#endif
