import Foundation

/// Writes BOM B+ trees in the physical layout actool 26.6 uses.
///
/// - Tree header block (29 bytes, big-endian): `'tree' u32`, `version u32`,
///   `rootBlockID u32`, `blockSize u32`, `pathCount u32`,
///   `isPathInternal u8`, `keyLength i32`, 4 reserved zero bytes.
///   `keyLength` is the length shared by every key, -1 when key lengths
///   vary, and 0 for internal-key trees.
/// - Page block: `isLeaf u16`, `count u16`, `forwardLink u32`,
///   `backwardLink u32`, then `count` pairs. Leaves pair
///   `(valueBlockID, keyBlockID)`; branches pair `(childPage,
///   keyBlockID of that child's last entry)` and store the last child after
///   the pairs.
/// - External-key pages (RENDITIONS, FACETKEYS, APPEARANCEKEYS) follow the
///   pairs with 4 zero bytes and, when all keys have one length, the keys
///   inline (single-page trees only, see `write`). The page is zero-padded to `blockSize`, and then by the inline
///   key bytes once more: actool reserves the key area twice.
/// - Internal-key pages (BITMAPKEYS) store the u32 key itself in the key
///   slot and are padded to `blockSize`, with no key area.
///
/// A page holds at most `(blockSize - 12) / 8` pairs (assetutil rejects
/// more: "page->numKeys > tree->maxKeys"), so larger trees are split into
/// evenly filled leaves under one branch page.
enum BOMTree {
    struct Entry {
        var key: Data
        var value: Data
    }

    /// An entry whose key and value already live in their own blocks.
    struct StoredEntry {
        var key: Data
        var keyBlockID: UInt32
        var valueBlockID: UInt32
    }

    /// Entry of an internal-key tree: the key is stored in the page itself.
    struct InlineKeyEntry {
        var key: UInt32
        var valueBlockID: UInt32
    }

    /// The two blocks every tree claims up front: its header and its first
    /// page. actool allocates both before the entry data, so the caller
    /// reserves them early and fills them in once the entry blocks exist.
    struct Slot {
        var header: UInt32
        var firstPage: UInt32
    }

    static let treeMagic: UInt32 = 0x74726565 // 'tree'
    static let defaultBlockSize: UInt32 = 4096

    static func reserve(in bom: inout BOMWriter) -> Slot {
        Slot(header: bom.addBlock(Data()), firstPage: bom.addBlock(Data()))
    }

    /// Adds a key block and a value block for each entry, key first, in the
    /// order given.
    static func store(_ entries: [Entry], in bom: inout BOMWriter) -> [StoredEntry] {
        entries.map { entry in
            let keyID = bom.addBlock(entry.key)
            let valueID = bom.addBlock(entry.value)
            return StoredEntry(key: entry.key, keyBlockID: keyID, valueBlockID: valueID)
        }
    }

    /// Fills `slot` with a tree over `entries`, sorted by key bytes. Pages
    /// beyond the first are appended to the end of `bom`.
    static func write(
        _ entries: [StoredEntry],
        into slot: Slot,
        of bom: inout BOMWriter,
        blockSize: UInt32 = defaultBlockSize
    ) {
        let sorted = entries.sorted { byteCompare($0.key, $1.key) < 0 }
        let pages = split(sorted, blockSize: blockSize)
        // ponytail: CoreUI misreads inline keys past the first leaf of our
        // multi-page trees (assetutil reports page 2 values as unsized), so
        // those trees store keys only in their own blocks, which it reads.
        let inlineKeys = pages.count == 1 && Set(sorted.map(\.key.count)).count <= 1
        let pageIDs = pageIDs(count: pages.count, first: slot.firstPage, in: &bom)
        for (i, page) in pages.enumerated() {
            var w = ByteWriter()
            writePageHeader(&w, isLeaf: true, count: page.count, siblings: pageIDs, index: i)
            for entry in page {
                w.writeBE(entry.valueBlockID)
                w.writeBE(entry.keyBlockID)
            }
            let keys = page.map(\.key)
            bom.setBlock(pageIDs[i], finishExternalPage(&w, keys: keys, inline: inlineKeys, blockSize: blockSize))
        }
        var root = pageIDs[0]
        if pages.count > 1 {
            var w = ByteWriter()
            writePageHeader(&w, isLeaf: false, count: pages.count - 1, siblings: [], index: 0)
            for (pageID, page) in zip(pageIDs, pages).dropLast() {
                w.writeBE(pageID)
                w.writeBE(page[page.endIndex - 1].keyBlockID)
            }
            w.writeBE(pageIDs[pageIDs.count - 1])
            let separators = pages.dropLast().map { $0[$0.endIndex - 1].key }
            root = bom.addBlock(finishExternalPage(&w, keys: separators, inline: inlineKeys, blockSize: blockSize))
        }
        let keyLength = inlineKeys ? (sorted.first?.key.count ?? 0) : -1
        bom.setBlock(slot.header, header(
            root: root, blockSize: blockSize, pathCount: sorted.count, isInternal: false, keyLength: keyLength
        ))
    }

    /// Fills `slot` with an internal-key tree over `entries`, sorted by key.
    static func write(
        _ entries: [InlineKeyEntry],
        into slot: Slot,
        of bom: inout BOMWriter,
        blockSize: UInt32
    ) {
        let sorted = entries.sorted { $0.key < $1.key }
        let pages = split(sorted, blockSize: blockSize)
        let pageIDs = pageIDs(count: pages.count, first: slot.firstPage, in: &bom)
        for (i, page) in pages.enumerated() {
            var w = ByteWriter()
            writePageHeader(&w, isLeaf: true, count: page.count, siblings: pageIDs, index: i)
            for entry in page {
                w.writeBE(entry.valueBlockID)
                w.writeBE(entry.key)
            }
            w.writeZeros(max(0, Int(blockSize) - w.offset))
            bom.setBlock(pageIDs[i], w.data)
        }
        var root = pageIDs[0]
        if pages.count > 1 {
            var w = ByteWriter()
            writePageHeader(&w, isLeaf: false, count: pages.count - 1, siblings: [], index: 0)
            for (pageID, page) in zip(pageIDs, pages).dropLast() {
                w.writeBE(pageID)
                w.writeBE(page[page.endIndex - 1].key)
            }
            w.writeBE(pageIDs[pageIDs.count - 1])
            w.writeZeros(max(0, Int(blockSize) - w.offset))
            root = bom.addBlock(w.data)
        }
        bom.setBlock(slot.header, header(
            root: root, blockSize: blockSize, pathCount: sorted.count, isInternal: true, keyLength: 0
        ))
    }

    /// Most pairs a page holds: the 12-byte page header, then 8 bytes each.
    static func maxKeys(blockSize: UInt32) -> Int {
        (Int(blockSize) - 12) / 8
    }

    /// As few evenly filled pages as hold `entries`; at least one, possibly
    /// empty.
    static func split<T>(_ entries: [T], blockSize: UInt32) -> [ArraySlice<T>] {
        let capacity = maxKeys(blockSize: blockSize)
        let count = max(1, (entries.count + capacity - 1) / capacity)
        var pages: [ArraySlice<T>] = []
        var start = 0
        for i in 0..<count {
            let size = entries.count / count + (i < entries.count % count ? 1 : 0)
            pages.append(entries[start..<start + size])
            start += size
        }
        return pages
    }

    private static func pageIDs(count: Int, first: UInt32, in bom: inout BOMWriter) -> [UInt32] {
        [first] + (1..<max(1, count)).map { _ in bom.addBlock(Data()) }
    }

    /// `isLeaf`, `count`, and the links to the neighbours of `siblings[index]`.
    private static func writePageHeader(
        _ w: inout ByteWriter, isLeaf: Bool, count: Int, siblings: [UInt32], index: Int
    ) {
        w.writeBE(UInt16(isLeaf ? 1 : 0))
        w.writeBE(UInt16(count))
        w.writeBE(index + 1 < siblings.count ? siblings[index + 1] : 0)    // forwardLink
        w.writeBE(index > 0 ? siblings[index - 1] : 0)                     // backwardLink
    }

    private static func finishExternalPage(
        _ w: inout ByteWriter, keys: [Data], inline: Bool, blockSize: UInt32
    ) -> Data {
        w.writeZeros(4)
        var keyAreaLength = 0
        if inline {
            for key in keys {
                w.write(key)
                keyAreaLength += key.count
            }
        }
        w.writeZeros(max(0, Int(blockSize) + keyAreaLength - w.offset))
        return w.data
    }

    private static func header(
        root: UInt32, blockSize: UInt32, pathCount: Int, isInternal: Bool, keyLength: Int
    ) -> Data {
        var w = ByteWriter()
        w.writeBE(treeMagic)
        w.writeBE(UInt32(1))                        // version
        w.writeBE(root)
        w.writeBE(blockSize)
        w.writeBE(UInt32(pathCount))
        w.write(byte: isInternal ? 1 : 0)
        w.writeBE(UInt32(bitPattern: Int32(keyLength)))
        w.writeZeros(4)                             // reserved
        return w.data
    }

    static func byteCompare(_ a: Data, _ b: Data) -> Int {
        let count = min(a.count, b.count)
        for i in 0..<count {
            let av = a[a.index(a.startIndex, offsetBy: i)]
            let bv = b[b.index(b.startIndex, offsetBy: i)]
            if av != bv { return av < bv ? -1 : 1 }
        }
        if a.count != b.count { return a.count < b.count ? -1 : 1 }
        return 0
    }
}
