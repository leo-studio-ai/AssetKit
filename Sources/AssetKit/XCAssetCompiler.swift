import Foundation

public struct CompileResult: Sendable {
    /// The compiled `Assets.car` bytes. Always present, even if the catalog
    /// contained no assets (callers receive a structurally valid empty CAR).
    public var carData: Data

    /// Glue needed to ship an `.appiconset` as part of an iOS app bundle.
    /// `nil` if the catalog contained no `.appiconset`. Present iff the
    /// catalog contained exactly one `.appiconset`.
    public var appIconBundle: AppIconBundle?

    public init(carData: Data, appIconBundle: AppIconBundle? = nil) {
        self.carData = carData
        self.appIconBundle = appIconBundle
    }
}

/// App-bundle glue derived from the catalog's `.appiconset`. The .car alone
/// is not enough to ship an app icon: on iOS, SpringBoard's icon-render
/// pipeline falls back to a set of loose PNGs in the bundle root, and on
/// macOS Finder reads an `.icns`; the `Info.plist` must declare them.
public struct AppIconBundle: Sendable {
    /// The basename of the `.appiconset` (e.g. "AppIcon"), used as the
    /// `CFBundleIconName` value.
    public var primaryIconName: String

    /// Plist keys to merge into the app's `Info.plist`. On iOS:
    /// `CFBundleIconName`, `CFBundleIcons`, `CFBundleIcons~ipad`, and the
    /// flat `CFBundleIconFiles` fallback list. On macOS: `CFBundleIconFile`
    /// and `CFBundleIconName`.
    public var infoPlistAdditions: [String: any Sendable]

    /// Files that must be copied next to `Assets.car`: on iOS the loose PNGs
    /// named per `CFBundleIconFiles` (e.g. `AppIcon60x60@2x.png`), which
    /// SpringBoard falls back to when it does not resolve the icon through
    /// the car; on macOS `<name>.icns`.
    public var looseFiles: [LooseFile]

    public init(
        primaryIconName: String,
        infoPlistAdditions: [String: any Sendable],
        looseFiles: [LooseFile]
    ) {
        self.primaryIconName = primaryIconName
        self.infoPlistAdditions = infoPlistAdditions
        self.looseFiles = looseFiles
    }
}

public struct LooseFile: Sendable {
    /// Filename relative to the app bundle root (e.g. "AppIcon60x60@2x.png").
    public var name: String
    public var data: Data

    public init(name: String, data: Data) {
        self.name = name
        self.data = data
    }
}

public struct XCAssetCompiler: Sendable {
    /// The platform the catalog is compiled for. It decides which idioms
    /// are kept and how the car is keyed.
    public enum Platform: Sendable {
        case iOS
        case macOS
    }

    /// An iOS device family, as actool's `--target-device`.
    public enum TargetDevice: Sendable, Hashable {
        case iphone
        case ipad
    }

    public var platform: Platform
    public var deploymentTarget: String
    /// The iOS device families the car serves (`TARGETED_DEVICE_FAMILY`).
    /// Ignored on macOS.
    public var targetDevices: Set<TargetDevice>
    /// Strategy used to rasterise `.svg` sources to PNG bytes. Defaults to
    /// `RsvgConvertRasterizer`, which shells out to `rsvg-convert`. Replace
    /// when you need a different rasteriser (no PATH dep, different
    /// performance profile, sandbox restrictions, etc).
    public var svgRasterizer: any SVGRasterizer

    public init(
        platform: Platform = .iOS,
        deploymentTarget: String,
        targetDevices: Set<TargetDevice> = [.iphone, .ipad],
        svgRasterizer: any SVGRasterizer = RsvgConvertRasterizer()
    ) {
        self.platform = platform
        self.deploymentTarget = deploymentTarget
        self.targetDevices = targetDevices
        self.svgRasterizer = svgRasterizer
    }

    public func compile(catalog catalogURL: URL) async throws -> CompileResult {
        let loader = CatalogLoader()
        let loaded = try await loader.load(catalog: catalogURL)

        var renditions: [Rendition] = []

        for imageSet in loaded.imageSets {
            renditions.append(contentsOf: try ImageRenderer.renditions(
                for: imageSet,
                svgRasterizer: svgRasterizer
            ))
        }
        for colorSet in loaded.colorSets {
            renditions.append(contentsOf: try ColorRenderer.renditions(for: colorSet))
        }

        var appIconBundle: AppIconBundle?
        if let appIcon = loaded.appIcon {
            let plist = try AppIconPlistEmitter.emit(appIcon)
            // Icon Index ranks the sizes of the icons this platform uses, and
            // only those ship. iOS leaves out `mac` entries, as actool does.
            let iconFiles = platform == .macOS
                ? plist.iconFiles.filter { $0.idiom == .mac || $0.idiom == .universal }
                : plist.iconFiles.filter { $0.idiom != .mac }
            renditions.append(contentsOf: try ImageRenderer.appIconRenditions(for: appIcon, files: iconFiles))

            switch platform {
            case .iOS:
                var looseFiles: [LooseFile] = []
                for file in iconFiles where !file.singleSize && file.appearance == nil {
                    let suffix = file.scale == 1 ? "" : "@\(file.scale)x"
                    let target = "\(file.outputName)\(suffix).png"
                    let data = try Data(contentsOf: file.sourceURL)
                    looseFiles.append(LooseFile(name: target, data: data))
                }
                if let source = plist.singleSizeSource {
                    let png = try Data(contentsOf: source)
                    looseFiles.append(LooseFile(
                        name: "\(appIcon.name)60x60@2x.png", data: try PNGSource.downscaled(png, to: 120)))
                    looseFiles.append(LooseFile(
                        name: "\(appIcon.name)76x76@2x~ipad.png", data: try PNGSource.downscaled(png, to: 152)))
                }
                appIconBundle = AppIconBundle(
                    primaryIconName: plist.iconName,
                    infoPlistAdditions: plist.infoPlistAdditions,
                    looseFiles: looseFiles
                )
            case .macOS:
                // Finder and the Dock read CFBundleIconFile's icns; AppKit
                // resolves CFBundleIconName through the car.
                appIconBundle = AppIconBundle(
                    primaryIconName: appIcon.name,
                    infoPlistAdditions: [
                        "CFBundleIconFile": appIcon.name,
                        "CFBundleIconName": appIcon.name,
                    ],
                    looseFiles: [LooseFile(name: "\(appIcon.name).icns", data: try IcnsWriter.write(iconFiles))]
                )
            }
        }

        let writer = CARWriter(
            platform: platform,
            deploymentTarget: deploymentTarget,
            renditions: Self.select(renditions, for: platform, targetDevices: targetDevices)
        )
        let bytes = try writer.write()

        return CompileResult(carData: bytes, appIconBundle: appIconBundle)
    }

    /// The renditions `platform` uses, as actool picks them. iOS drops
    /// `mac` entries, and `iphone` or `ipad` entries for devices it does not
    /// target unless the asset has none for a targeted device. macOS keeps
    /// `universal` and `mac` entries at 1x and 2x; its keys carry no idiom,
    /// so a `mac` entry replaces the `universal` one for the same slot.
    static func select(
        _ renditions: [Rendition], for platform: Platform, targetDevices: Set<TargetDevice> = [.iphone, .ipad]
    ) -> [Rendition] {
        switch platform {
        case .iOS:
            let targeted = Set(targetDevices.map { $0 == .iphone ? Idiom.iphone : .ipad })
            let ios = renditions.filter { $0.idiom != .mac }
            let servesTarget = Set(ios.filter { targeted.contains($0.idiom) }.map(\.name))
            return ios.filter {
                ($0.idiom != .iphone && $0.idiom != .ipad) || targeted.contains($0.idiom) || !servesTarget.contains($0.name)
            }
        case .macOS:
            let candidates = renditions.filter {
                ($0.idiom == .universal || $0.idiom == .mac) && $0.scale != .x3
            }
            let macSlots = Set(candidates.filter { $0.idiom == .mac }.map(slot))
            return candidates.filter { $0.idiom == .mac || !macSlots.contains(slot($0)) }
        }
    }

    private static func slot(_ rendition: Rendition) -> SlotKey {
        var key = RenditionKey(rendition: rendition)
        key.idiom = 0
        return SlotKey(name: rendition.name, key: key)
    }

    private struct SlotKey: Hashable {
        var name: String
        var key: RenditionKey
    }
}
