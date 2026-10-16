import Foundation

/// FACETKEYS maps human-readable asset names to a list of attribute pairs that
/// CoreUI uses to seed a rendition lookup.
///
/// Value layout (verified against actool output, Xcode 26 / CoreUI 970):
/// - `cursorHotSpotX u16`, `cursorHotSpotY u16`
/// - `numberOfAttributes u16`
/// - array of `(attributeName u16, attributeValue u16)`
enum FacetKeys {
    static func value(for name: String, kind: Kind) -> Data {
        var w = ByteWriter()
        w.writeLE(UInt16(0))            // cursorHotSpotX
        w.writeLE(UInt16(0))            // cursorHotSpotY
        let identifier = nameHash(name)
        let pairs = kind.pairs(identifier: identifier)
        w.writeLE(UInt16(pairs.count))
        for (attrName, attrValue) in pairs {
            w.writeLE(attrName)
            w.writeLE(attrValue)
        }
        return w.data
    }

    enum Kind {
        case appIcon
        case image
        case color

        func pairs(identifier: UInt16) -> [(UInt16, UInt16)] {
            switch self {
            case .appIcon:
                return [
                    (UInt16(AttributeID.element.rawValue), RenditionKey.Element.bitmap.rawValue),
                    (UInt16(AttributeID.part.rawValue), RenditionKey.Part.appIcon.rawValue),
                    (UInt16(AttributeID.identifier.rawValue), identifier),
                ]
            case .image:
                return [
                    (UInt16(AttributeID.element.rawValue), RenditionKey.Element.bitmap.rawValue),
                    (UInt16(AttributeID.part.rawValue), RenditionKey.Part.image.rawValue),
                    (UInt16(AttributeID.identifier.rawValue), identifier),
                ]
            case .color:
                return [
                    (UInt16(AttributeID.element.rawValue), RenditionKey.Element.bitmap.rawValue),
                    (UInt16(AttributeID.part.rawValue), RenditionKey.Part.color.rawValue),
                    (UInt16(AttributeID.identifier.rawValue), identifier),
                ]
            }
        }
    }

    /// The NameIdentifier actool assigns an asset name: a Bernstein
    /// multiply-by-33 hash seeded with 0x189D7 over the UTF-8 bytes, kept in
    /// 64 bits, then folded to 16 bits with the same multiplier (Horner over
    /// the four 16-bit limbs, high limb last). Zero is reserved, so a zero
    /// fold becomes 1. Matching actool's identifiers keeps lookups that hash
    /// the name themselves working, and makes our cars diffable against
    /// actool's. Algorithm and golden values as documented by
    /// https://github.com/viraptor/actool (src/name_hash.rs).
    static func nameHash(_ name: String) -> UInt16 {
        var h: UInt64 = 0x189D7
        for byte in name.utf8 {
            h = h &* 33 &+ UInt64(byte)
        }
        var folded: UInt64 = 0
        for shift in [0, 16, 32, 48] as [UInt64] {
            folded = folded &* 33 &+ ((h >> shift) & 0xFFFF)
        }
        let result = UInt16(truncatingIfNeeded: folded)
        return result == 0 ? 1 : result
    }
}
