import Foundation

/// BITMAPKEYS tree: one row per asset, keyed by its NameIdentifier, that
/// summarises which attribute values the asset's renditions use.
///
/// Structure (verified against actool 26.6):
/// - The tree is `isPathInternal = true` and uses a `blockSize` of 1024.
/// - Each leaf entry's "key" slot is an inline u32 NameIdentifier.
/// - Each value is `[1, 0, (n + 1) * 4, n]` followed by one u32 per
///   KEYFORMAT attribute (n of them), all little-endian.
///
/// Without this tree, `UIImage(named:)` returns nil on device even though
/// `assetutil --info` parses the file and FACETKEYS/RENDITIONS resolve.
enum BitmapKeys {
    /// The row for one asset whose renditions have `keys`.
    ///
    /// Appearance, identifier, element and part slots are -1. Every other
    /// slot sets one bit per value the asset's renditions use: bit `value`
    /// for values below 32, and for subtypes the bit actool assigns that
    /// device subtype. This reproduces every row of actool 26.6's output
    /// for image, color and app icon catalogs on iOS and macOS.
    static func descriptor(keys: [RenditionKey], format: [AttributeID]) -> Data {
        var w = ByteWriter()
        w.writeLE(UInt32(1))
        w.writeLE(UInt32(0))
        w.writeLE(UInt32((format.count + 1) * 4))
        w.writeLE(UInt32(format.count))
        for attribute in format {
            switch attribute {
            case .appearance, .identifier, .element, .part:
                w.writeLE(UInt32.max)
            default:
                w.writeLE(keys.reduce(UInt32(0)) { $0 | bit(attribute, $1.token(attribute)) })
            }
        }
        return w.data
    }

    /// Subtypes are device classes whose values (568, 1792, ...) exceed the
    /// mask; these are the bits actool sets for the ones observed.
    private static let subtypeBits: [UInt16: UInt32] = [568: 1, 1792: 16]

    private static func bit(_ attribute: AttributeID, _ value: UInt16) -> UInt32 {
        if attribute == .subtype, let bit = subtypeBits[value] {
            return 1 << bit
        }
        return value < 32 ? 1 << UInt32(value) : 0
    }
}
