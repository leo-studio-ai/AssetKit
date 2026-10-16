import Foundation

/// Orchestrates the BOM container and CAR-specific blocks/trees.
///
/// Blocks are allocated in the order actool allocates them (26.6 and 27.0
/// agree):
///
/// 1. CARHEADER
/// 2. RENDITIONS, FACETKEYS, APPEARANCEKEYS: tree header + first page each
///    (macOS catalogs without dark renditions have no APPEARANCEKEYS)
/// 3. APPEARANCEKEYS entries (dark row first on iOS, last on macOS), then
///    FACETKEYS entries
///    sorted by name (key block, then value block)
/// 4. KEYFORMAT
/// 5. RENDITIONS entries, in rendition list order
/// 6. EXTENDED_METADATA
/// 7. BITMAPKEYS tree header + first page, then its value blocks
/// 8. Further tree pages, for trees too large for one page
///
/// The vars table lists CARHEADER, RENDITIONS, FACETKEYS, APPEARANCEKEYS,
/// KEYFORMAT, EXTENDED_METADATA, BITMAPKEYS, in that order.
struct CARWriter: Sendable {
    var platform: XCAssetCompiler.Platform = .iOS
    var deploymentTarget: String
    var renditions: [Rendition]

    func write() throws -> Data {
        let layout = CARLayout(renditions: renditions)
        var bom = BOMWriter()

        // KEYFORMAT is catalog-wide and actool only lists the attributes in
        // use: the base eight, plus dimension2 when some rendition carries
        // an Icon Index (app icons). Rendition keys pack exactly these
        // tokens in this order (actool 27.0: icon cars 18-byte keys, color
        // cars 16-byte keys).
        let usesIconIndex = renditions.contains { rendition in
            if case .bitmap(let body) = rendition.body, body.kind == .appIcon {
                return true
            }
            return false
        }
        let keyFormat: [AttributeID] = switch platform {
        case .iOS: usesIconIndex ? v1KeyFormat : baseKeyFormat
        case .macOS: macKeyFormat(iconIndex: usesIconIndex)
        }

        let identifiers = Dictionary(uniqueKeysWithValues: layout.assets.map { ($0.name, $0.identifier) })
        let keys = renditions.map { RenditionKey(rendition: $0, identifier: identifiers[$0.name]) }
        let renditionEntries = zip(keys, renditions).map { key, rendition in
            BOMTree.Entry(key: key.encode(format: keyFormat), value: csiData(for: rendition))
        }
        let facetEntries = layout.assets.map { asset in
            BOMTree.Entry(
                key: Data(asset.name.utf8),
                value: FacetKeys.value(identifier: asset.identifier, kind: asset.kind)
            )
        }
        let appearanceEntries = AppearanceKeys.entries(used: layout.usedAppearances, platform: platform)
        // actool writes a BITMAPKEYS row for every asset.
        let keysByIdentifier = Dictionary(grouping: keys, by: \.identifier)
        let bitmapEntries = layout.assets.map { asset in
            (
                key: UInt32(asset.identifier),
                value: BitmapKeys.descriptor(keys: keysByIdentifier[asset.identifier] ?? [], format: keyFormat)
            )
        }

        let headerID = bom.addBlock(CARHeaderBlock.data(
            renditionCount: UInt32(renditions.count),
            keySemantics: platform == .macOS ? 1 : 2
        ))
        let renditionsTree = BOMTree.reserve(in: &bom)
        let facetTree = BOMTree.reserve(in: &bom)
        let appearanceTree = appearanceEntries.isEmpty ? nil : BOMTree.reserve(in: &bom)
        let sortedByKey = { (entries: [BOMTree.Entry]) in
            entries.sorted { BOMTree.byteCompare($0.key, $1.key) < 0 }
        }
        // actool 27.0 stores the dark row first on iOS and last on macOS
        // (26.6 put it first on both); no reader depends on this order.
        let storedAppearances = BOMTree.store(
            platform == .iOS ? appearanceEntries.reversed() : appearanceEntries, in: &bom)
        let storedFacets = BOMTree.store(sortedByKey(facetEntries), in: &bom)
        let keyFormatID = bom.addBlock(KeyFormatBlock.data(attributes: keyFormat))
        let storedRenditions = BOMTree.store(renditionEntries, in: &bom)
        let extendedMetadataID = bom.addBlock(ExtendedMetadata.data(
            deploymentTarget: deploymentTarget,
            platform: platform == .macOS ? "macosx" : "ios"
        ))
        var bitmapTree: BOMTree.Slot?
        var storedBitmaps: [BOMTree.InlineKeyEntry] = []
        if !bitmapEntries.isEmpty {
            bitmapTree = BOMTree.reserve(in: &bom)
            storedBitmaps = bitmapEntries.map { entry in
                BOMTree.InlineKeyEntry(key: entry.key, valueBlockID: bom.addBlock(entry.value))
            }
        }

        BOMTree.write(storedRenditions, into: renditionsTree, of: &bom)
        BOMTree.write(storedFacets, into: facetTree, of: &bom)
        if let appearanceTree {
            BOMTree.write(storedAppearances, into: appearanceTree, of: &bom)
        }
        if let bitmapTree {
            BOMTree.write(storedBitmaps, into: bitmapTree, of: &bom, blockSize: 1024)
        }

        bom.setVariable("CARHEADER", blockID: headerID)
        bom.setVariable("RENDITIONS", blockID: renditionsTree.header)
        bom.setVariable("FACETKEYS", blockID: facetTree.header)
        if let appearanceTree {
            bom.setVariable("APPEARANCEKEYS", blockID: appearanceTree.header)
        }
        bom.setVariable("KEYFORMAT", blockID: keyFormatID)
        bom.setVariable("EXTENDED_METADATA", blockID: extendedMetadataID)
        if let bitmapTree {
            bom.setVariable("BITMAPKEYS", blockID: bitmapTree.header)
        }

        return bom.finalize()
    }

    private func csiData(for rendition: Rendition) -> Data {
        switch rendition.body {
        case .bitmap(let body):
            let scaleFactor = UInt32(rendition.scale?.factor ?? 1) * 100
            return CSIWriter.bitmap(name: rendition.name, body: body, scaleFactor: scaleFactor)
        case .multiSized(let body):
            return CSIWriter.multiSized(name: rendition.name, body: body)
        case .color(let body):
            return CSIWriter.color(name: rendition.name, body: body)
        case .preservedSource(let body):
            // SVG renditions are scale-free; the reference leaves
            // scaleFactor=0 for them. JPGs respect the @Nx suffix the same
            // way PNGs do.
            let scaleFactor: UInt32 = {
                switch body.format {
                case .svg: return 0
                case .jpeg: return UInt32(rendition.scale?.factor ?? 1) * 100
                }
            }()
            return CSIWriter.preservedSource(body: body, scaleFactor: scaleFactor)
        }
    }
}
