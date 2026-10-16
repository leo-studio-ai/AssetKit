import Foundation

struct AppIconPlistResult: Sendable {
    var infoPlistAdditions: [String: any Sendable]
    var iconName: String
    var iconFiles: [IconFile]
    /// The light 1024 pt source of a single-size icon, which the loose
    /// PNGs are scaled down from.
    var singleSizeSource: URL? = nil
}

struct IconFile: Sendable, Hashable {
    var idiom: Idiom
    var pointSize: Double
    var scale: Int
    var sourceURL: URL
    var outputName: String
    var appearance: Appearance? = nil
    /// Expanded from a single-size (universal 1024 pt) entry; has no loose
    /// PNG of its own.
    var singleSize = false
}

enum AppIconPlistEmitter {
    static func emit(_ appIcon: LoadedAppIcon) throws -> AppIconPlistResult {
        var iphoneFiles: [String] = []
        var ipadFiles: [String] = []
        var allFiles: [IconFile] = []

        var singleSizeSource: URL?

        for image in appIcon.contents.images {
            guard let filename = image.filename, !filename.isEmpty else {
                // Xcode leaves the dark and tinted slots empty unless filled.
                if image.appearances != nil { continue }
                throw XCAssetCompilerError.appIconSizeMissing(asset: appIcon.name, size: image.size)
            }
            // ponytail: tinted icons need actool's gray pixel formats, which
            // AssetKit does not write, so they are left out. Add them with
            // GA8/GA16 bitmap support.
            if image.appearances?.contains(where: { $0.value == "tinted" }) == true { continue }
            let appearance = image.appearances?.first { $0.darkLuminosity }
            let src = appIcon.directory.appendingPathComponent(filename)
            guard FileManager.default.fileExists(atPath: src.path) else {
                throw XCAssetCompilerError.missingReferencedFile(asset: appIcon.name, filename: filename)
            }
            guard let (w, _) = image.pointSize else {
                throw XCAssetCompilerError.appIconSizeMissing(asset: appIcon.name, size: image.size)
            }
            guard let scale = image.scale?.factor else {
                // Single-size icon: one universal 1024 pt image, which actool
                // keys at scale 1 for iPhone and iPad and scales down for the
                // loose 60 pt and 76 pt @2x PNGs.
                guard image.idiom == .universal else {
                    throw XCAssetCompilerError.appIconSizeMissing(asset: appIcon.name, size: image.size)
                }
                for idiom in [Idiom.iphone, .ipad] {
                    allFiles.append(IconFile(
                        idiom: idiom, pointSize: w, scale: 1, sourceURL: src,
                        outputName: "\(appIcon.name)\(formatSize(w))x\(formatSize(w))",
                        appearance: appearance, singleSize: true
                    ))
                }
                if appearance == nil {
                    singleSizeSource = src
                    for name in ["\(appIcon.name)60x60"] where !iphoneFiles.contains(name) { iphoneFiles.append(name) }
                    for name in ["\(appIcon.name)60x60", "\(appIcon.name)76x76"] where !ipadFiles.contains(name) {
                        ipadFiles.append(name)
                    }
                }
                continue
            }
            let bundleName = "\(appIcon.name)\(formatSize(w))x\(formatSize(w))"
            let entry = IconFile(
                idiom: image.idiom,
                pointSize: w,
                scale: scale,
                sourceURL: src,
                outputName: bundleName,
                appearance: appearance
            )
            allFiles.append(entry)
            if appearance != nil { continue }
            switch image.idiom {
            case .iphone:
                if !iphoneFiles.contains(bundleName) { iphoneFiles.append(bundleName) }
            case .ipad:
                if !ipadFiles.contains(bundleName) { ipadFiles.append(bundleName) }
            default:
                break
            }
        }

        var bundleIcons: [String: any Sendable] = [
            "CFBundleIconName": appIcon.name,
        ]
        if !iphoneFiles.isEmpty {
            bundleIcons["CFBundlePrimaryIcon"] = [
                "CFBundleIconName": appIcon.name,
                "CFBundleIconFiles": iphoneFiles,
            ] as [String: any Sendable]
        }

        var additions: [String: any Sendable] = [
            "CFBundleIcons": bundleIcons,
            "CFBundleIconName": appIcon.name,
        ]

        if !ipadFiles.isEmpty {
            additions["CFBundleIcons~ipad"] = [
                "CFBundleIconName": appIcon.name,
                "CFBundlePrimaryIcon": [
                    "CFBundleIconName": appIcon.name,
                    "CFBundleIconFiles": ipadFiles,
                ] as [String: any Sendable],
            ] as [String: any Sendable]
        }

        let fallback = Array(Set(iphoneFiles + ipadFiles)).sorted()
        if !fallback.isEmpty {
            additions["CFBundleIconFiles"] = fallback
        }

        return AppIconPlistResult(
            infoPlistAdditions: additions,
            iconName: appIcon.name,
            iconFiles: allFiles,
            singleSizeSource: singleSizeSource
        )
    }

    private static func formatSize(_ n: Double) -> String {
        let rounded = n.rounded()
        if abs(n - rounded) < 0.001 {
            return String(format: "%.0f", n)
        }
        return String(format: "%g", n)
    }
}
