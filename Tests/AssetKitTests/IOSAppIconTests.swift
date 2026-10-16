import Foundation
import Testing
@testable import AssetKit

@Suite("iOS app icon")
struct IOSAppIconTests {
    @Test("An icon set's mac entries do not ship on iOS")
    func macEntriesStayOff() async throws {
        let fixtures = try #require(Bundle.module.url(forResource: "Fixtures", withExtension: nil))
        let iphone = fixtures.appendingPathComponent("Test.xcassets/AppIcon.appiconset")
        let mac = fixtures.appendingPathComponent("macOS.xcassets/AppIcon.appiconset")
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ios-icon-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }

        func catalog(_ name: String, from sets: [URL]) throws -> URL {
            let icon = root.appendingPathComponent("\(name).xcassets/AppIcon.appiconset")
            try FileManager.default.createDirectory(at: icon, withIntermediateDirectories: true)
            var images: [Any] = []
            for set in sets {
                let contents = try JSONSerialization.jsonObject(
                    with: Data(contentsOf: set.appendingPathComponent("Contents.json"))) as? [String: Any]
                for case let image as [String: Any] in contents?["images"] as? [Any] ?? [] {
                    images.append(image)
                    let file = try #require(image["filename"] as? String)
                    try FileManager.default.copyItem(
                        at: set.appendingPathComponent(file), to: icon.appendingPathComponent(file))
                }
            }
            try JSONSerialization.data(withJSONObject: ["images": images, "info": ["author": "xcode", "version": 1]])
                .write(to: icon.appendingPathComponent("Contents.json"))
            return icon.deletingLastPathComponent()
        }

        let compiler = XCAssetCompiler(platform: .iOS, deploymentTarget: "16.0", svgRasterizer: StubSVGRasterizer())
        let alone = try #require(try await compiler.compile(catalog: catalog("Alone", from: [iphone])).appIconBundle)
        let mixed = try #require(try await compiler.compile(catalog: catalog("Mixed", from: [iphone, mac])).appIconBundle)

        #expect(mixed.looseFiles.map(\.name) == alone.looseFiles.map(\.name))
        #expect(!mixed.looseFiles.contains { $0.name.hasPrefix("AppIcon16x16") })
        #expect(NSDictionary(dictionary: mixed.infoPlistAdditions) == NSDictionary(dictionary: alone.infoPlistAdditions))
    }

    @Test("Icon renditions follow the target devices, as actool's --target-device")
    func targetDevices() async throws {
        let fixtures = try #require(Bundle.module.url(forResource: "Fixtures", withExtension: nil))
        func renditions(_ catalog: String) async throws -> [Rendition] {
            let loaded = try await CatalogLoader().load(catalog: fixtures.appendingPathComponent(catalog))
            let icon = try #require(loaded.appIcon)
            return try ImageRenderer.appIconRenditions(for: icon, files: AppIconPlistEmitter.emit(icon).iconFiles)
        }
        func idioms(_ renditions: [Rendition], _ devices: Set<XCAssetCompiler.TargetDevice>) -> Set<Idiom> {
            Set(XCAssetCompiler.select(renditions, for: .iOS, targetDevices: devices).map(\.idiom))
        }

        // A single-size icon keys both idioms; actool keeps the targeted ones.
        let singleSize = try await renditions("iOS.xcassets")
        #expect(idioms(singleSize, [.iphone, .ipad]) == [.iphone, .ipad])
        #expect(idioms(singleSize, [.iphone]) == [.iphone])
        #expect(idioms(singleSize, [.ipad]) == [.ipad])
        // An icon set with only iPhone entries still ships them for iPad.
        #expect(idioms(try await renditions("Test.xcassets"), [.ipad]) == [.iphone])
    }
}
