import Foundation

/// APPEARANCEKEYS tree: maps appearance name strings to UInt16 IDs that match
/// the `appearance` attribute values appearing in rendition keys.
///
/// CoreUI's runtime walks this tree by exact name-string match to resolve
/// the appearance slot in a rendition key. Every numeric ID that can appear
/// in a rendition key must have a row here, or the rendition lookup
/// silently fails (UIImage(named:) returns nil with no error).
///
/// iOS names the appearances `UIAppearanceAny` / `UIAppearanceDark`; macOS
/// names them `NSAppearanceNameSystem` / `NSAppearanceNameDarkAqua`. actool
/// only emits the dark row when a rendition uses it. On iOS the any row is
/// always present; on macOS a catalog without dark renditions has no
/// APPEARANCEKEYS tree at all (actool 26.6), which `entries` signals by
/// returning no rows.
enum AppearanceKeys {
    static let any: UInt16 = 0
    static let dark: UInt16 = 1

    static func entries(used: Set<UInt16>, platform: XCAssetCompiler.Platform = .iOS) -> [BOMTree.Entry] {
        let usesDark = used.contains(dark)
        let names: (any: String, dark: String)
        switch platform {
        case .iOS: names = ("UIAppearanceAny", "UIAppearanceDark")
        case .macOS:
            guard usesDark else { return [] }
            names = ("NSAppearanceNameSystem", "NSAppearanceNameDarkAqua")
        }
        var rows = [BOMTree.Entry(key: Data(names.any.utf8), value: encodeID(any))]
        if usesDark {
            rows.append(BOMTree.Entry(key: Data(names.dark.utf8), value: encodeID(dark)))
        }
        return rows
    }

    private static func encodeID(_ id: UInt16) -> Data {
        var w = ByteWriter()
        w.writeLE(id)
        return w.data
    }
}
