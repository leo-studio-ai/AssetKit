import Foundation
import Testing
@testable import AssetKit

/// End-to-end CI gate: compile the bundled fixture catalog, then shell out to
/// Apple's `assetutil --info` and assert it parses our `Assets.car` cleanly
/// with the expected rendition fields. macOS-only; the test is skipped where
/// `xcrun` is unavailable.
///
/// This is the durable verification for CoreUI format compatibility. The
/// underlying byte format drifts across Xcode releases (see
/// `Sources/AssetKit/CAR/KeyFormat.swift`), so this test will catch
/// the regression on a future macOS runner before users do.
@Suite("assetutil parse gate")
struct AssetutilParseTests {

    @Test(
        "assetutil parses the compiled Assets.car and reports expected fields",
        .enabled(if: ProcessLauncher.isAvailable)
    )
    func parsesCleanly() async throws {
        let bundle = Bundle.module
        guard let fixtureURL = bundle.url(
            forResource: "Test",
            withExtension: "xcassets",
            subdirectory: "Fixtures"
        ) else {
            Issue.record("Fixtures/Test.xcassets missing from test bundle")
            return
        }

        let scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("xcasset-assetutil-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }

        let compiler = XCAssetCompiler(
            deploymentTarget: "16.0",
            svgRasterizer: StubSVGRasterizer()
        )
        let result = try await compiler.compile(catalog: fixtureURL)
        let carURL = scratch.appendingPathComponent("Assets.car")
        try result.carData.write(to: carURL)

        let invocation = try ProcessLauncher.run(
            executable: "/usr/bin/xcrun",
            arguments: ["assetutil", "--info", carURL.path]
        )

        if invocation.exitCode != 0 {
            let stderr = String(decoding: invocation.stderr, as: UTF8.self)
            Issue.record("""
            xcrun assetutil exited \(invocation.exitCode):
            \(stderr)
            """)
            return
        }

        guard let entries = try JSONSerialization.jsonObject(with: invocation.stdout) as? [[String: Any]] else {
            Issue.record("assetutil output did not parse as a JSON array of objects")
            return
        }

        try assertHeader(entries.first)

        let renditions = entries.dropFirst().filter { $0["AssetType"] as? String == "Icon Image" }
        // @2x, @3x, and the @3x source keyed again as the 90 pt
        // large-phone icon (subtype 1792), as actool 26.6 emits it.
        #expect(renditions.count == 3, "expected three raw Icon Image renditions")

        for (i, rendition) in renditions.enumerated() {
            #expect(rendition["Idiom"] as? String == "phone", "rendition[\(i)] idiom")
            #expect(rendition["Name"] as? String == "AppIcon", "rendition[\(i)] name")
            #expect(rendition["Encoding"] as? String == "ARGB", "rendition[\(i)] encoding")
            #expect(rendition["BitsPerComponent"] as? Int == 8, "rendition[\(i)] BitsPerComponent")
            #expect(rendition["ColorModel"] as? String == "RGB", "rendition[\(i)] ColorModel")
            #expect((rendition["Colorspace"] as? String)?.lowercased() == "srgb", "rendition[\(i)] Colorspace")
        }

        let twoX = renditions.first { ($0["Scale"] as? Int) == 2 && $0["Subtype"] == nil }
        let largePhone = renditions.first { ($0["Subtype"] as? Int) == 1792 }
        let threeX = renditions.first { ($0["Scale"] as? Int) == 3 }
        #expect(twoX?["PixelWidth"] as? Int == 120)
        #expect(twoX?["PixelHeight"] as? Int == 120)
        #expect(twoX?["RenditionName"] as? String == "icon@2x.png")
        #expect(threeX?["PixelWidth"] as? Int == 180)
        #expect(threeX?["PixelHeight"] as? Int == 180)
        #expect(threeX?["RenditionName"] as? String == "icon@3x.png")
        #expect(largePhone?["Scale"] as? Int == 2)
        #expect(largePhone?["PixelWidth"] as? Int == 180)
        #expect(largePhone?["Icon Index"] as? Int == 2)
    }

    @Test(
        "assetutil reads trees that span several pages",
        .enabled(if: ProcessLauncher.isAvailable)
    )
    func parsesMultiPageTrees() throws {
        // 1100 colorsets: RENDITIONS and FACETKEYS need three 4096-byte
        // pages, BITMAPKEYS nine 1024-byte ones.
        let renditions = (0..<1100).map { i in
            Rendition(
                name: String(format: "Color%04d", i),
                idiom: .universal,
                scale: nil,
                appearance: nil,
                gamut: .sRGB,
                body: .color(ColorBody(components: [Double(i % 256) / 255, 0, 0, 1], colorSpaceID: 1))
            )
        }
        let car = try CARWriter(deploymentTarget: "16.0", renditions: renditions).write()
        let carURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("xcasset-multipage-\(UUID().uuidString).car")
        try car.write(to: carURL)
        defer { try? FileManager.default.removeItem(at: carURL) }

        let invocation = try ProcessLauncher.run(
            executable: "/usr/bin/xcrun",
            arguments: ["assetutil", "--info", carURL.path]
        )
        #expect(invocation.exitCode == 0, "\(String(decoding: invocation.stderr, as: UTF8.self))")
        let entries = try JSONSerialization.jsonObject(with: invocation.stdout) as? [[String: Any]] ?? []
        #expect(entries.count == 1101)
        // An entry CoreUI fails to resolve reads as "Corrupt data".
        let colors = entries.dropFirst().filter { $0["AssetType"] as? String == "Color" }
        #expect(colors.count == 1100)
        // 24 of these names share a hash with another; each still resolves
        // to its own color.
        #expect(Set(colors.compactMap { $0["Name"] as? String }).count == 1100)
        #expect(Set(colors.compactMap { $0["NameIdentifier"] as? Int }).count == 1100)
    }

    @Test(
        "assetutil reads a macOS car keyed like actool's",
        .enabled(if: ProcessLauncher.isAvailable)
    )
    func parsesMacOSCar() throws {
        func color(_ idiom: Idiom, _ red: Double, dark: Bool = false) -> Rendition {
            Rendition(
                name: "Accent", idiom: idiom, scale: nil, appearance: dark ? .dark : nil, gamut: .sRGB,
                body: .color(ColorBody(components: [red, 0, 0, 1], colorSpaceID: 1))
            )
        }
        // The mac entry replaces the universal one; the iPhone one is dropped.
        let renditions = XCAssetCompiler.select(
            [color(.universal, 0.25), color(.mac, 0.5), color(.iphone, 0.75), color(.universal, 1, dark: true)],
            for: .macOS
        )
        // actool keeps only 1x and 2x on macOS.
        var triple = color(.universal, 0.25)
        triple.scale = .x3
        #expect(XCAssetCompiler.select([triple], for: .macOS).isEmpty)
        let car = try CARWriter(platform: .macOS, deploymentTarget: "15.0", renditions: renditions).write()
        let carURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("xcasset-macos-\(UUID().uuidString).car")
        try car.write(to: carURL)
        defer { try? FileManager.default.removeItem(at: carURL) }

        let invocation = try ProcessLauncher.run(
            executable: "/usr/bin/xcrun",
            arguments: ["assetutil", "--info", carURL.path]
        )
        #expect(invocation.exitCode == 0, "\(String(decoding: invocation.stderr, as: UTF8.self))")
        let entries = try JSONSerialization.jsonObject(with: invocation.stdout) as? [[String: Any]] ?? []
        let header = entries.first ?? [:]
        #expect(header["Platform"] as? String == "macosx")
        #expect(header["Appearances"] as? [String: Int]
            == ["NSAppearanceNameSystem": 0, "NSAppearanceNameDarkAqua": 1])
        #expect(header["Key Format"] as? [String] == [
            "kCRThemeAppearanceName", "kCRThemeLocalizationName", "kCRThemeElementName",
            "kCRThemePartName", "kCRThemeSizeName", "kCRThemeIdentifierName",
            "kCRThemeLayerName", "kCRThemeScaleName",
        ])
        let reds = entries.dropFirst().compactMap { ($0["Color components"] as? [Double])?.first }
        #expect(reds.sorted() == [0.5, 1])
    }

    private func assertHeader(_ header: [String: Any]?) throws {
        guard let header else {
            Issue.record("assetutil output missing header entry")
            return
        }
        #expect(header["StorageVersion"] as? Int == 17, "StorageVersion mismatch")
        #expect(header["Platform"] as? String == "ios", "Platform mismatch")
        #expect(header["SchemaVersion"] as? Int == 2, "SchemaVersion mismatch")
    }
}

private enum ProcessLauncher {
    struct Invocation {
        var exitCode: Int32
        var stdout: Data
        var stderr: Data
    }

    static var isAvailable: Bool {
        #if os(macOS)
        return FileManager.default.fileExists(atPath: "/usr/bin/xcrun")
        #else
        return false
        #endif
    }

    static func run(executable: String, arguments: [String]) throws -> Invocation {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        let stdout = Pipe()
        let stderr = Pipe()
        process.standardOutput = stdout
        process.standardError = stderr
        try process.run()
        // Drain stderr concurrently so neither pipe fills up and blocks the
        // child (assetutil output for large cars exceeds a pipe buffer).
        nonisolated(unsafe) var errData = Data()
        let errDone = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            errData = stderr.fileHandleForReading.readDataToEndOfFile()
            errDone.signal()
        }
        let outData = stdout.fileHandleForReading.readDataToEndOfFile()
        errDone.wait()
        process.waitUntilExit()
        return Invocation(exitCode: process.terminationStatus, stdout: outData, stderr: errData)
    }
}
