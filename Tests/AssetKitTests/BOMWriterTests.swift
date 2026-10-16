import Foundation
import Testing
@testable import AssetKit

@Suite("BOMWriter")
struct BOMWriterTests {
    @Test("Header has BOMStore magic and points to non-zero index/vars")
    func headerLayout() {
        var bom = BOMWriter()
        let id = bom.addBlock(Data([0xAA, 0xBB, 0xCC]))
        bom.setVariable("DEMO", blockID: id)
        let data = bom.finalize()
        let bytes = [UInt8](data)
        #expect(Array(bytes.prefix(8)) == Array("BOMStore".utf8))
        // version is BE u32 at 0x08
        #expect(bytes[8...11] == [0, 0, 0, 1])
        // numberOfBlocks is BE u32 at 0x0C: the one block we added (the
        // reserved null block 0 is not counted).
        #expect(bytes[12...15] == [0, 0, 0, 1])
        let indexOff = Int(readU32BE(data, 0x10))
        let indexLen = Int(readU32BE(data, 0x14))
        let varsOff = Int(readU32BE(data, 0x18))
        // The block starts right after the header; vars, then the index
        // follow, each on a 16-byte boundary.
        #expect(readU32BE(data, indexOff + 4 + 8) == 512)
        #expect(varsOff == 528)
        #expect(indexOff % 16 == 0 && indexOff > varsOff)
        // 256 index slots plus the empty 20-byte free list run to the end.
        #expect(readU32BE(data, indexOff) == 256)
        #expect(indexLen == 4 + 256 * 8 + 20)
        #expect(indexOff + indexLen == data.count)
    }

    @Test("Tree round-trip: parse our own output structurally")
    func treeRoundTrip() {
        var bom = BOMWriter()
        let slot = BOMTree.reserve(in: &bom)
        let stored = BOMTree.store([
            .init(key: Data("charlie".utf8), value: Data([0x03])),
            .init(key: Data("alpha".utf8), value: Data([0x01])),
            .init(key: Data("bravo".utf8), value: Data([0x02])),
        ], in: &bom)
        BOMTree.write(stored, into: slot, of: &bom)
        bom.setVariable("TREE", blockID: slot.header)
        let data = bom.finalize()

        let blocks = blockIndex(data)
        #expect(variable("TREE", in: data) == slot.header)
        let header = blocks[Int(slot.header)]
        #expect(header.count == 29)
        #expect(readU32BE(data, header.lowerBound) == BOMTree.treeMagic)
        #expect(readU32BE(data, header.lowerBound + 8) == slot.firstPage)
        // Keys of different lengths: no inline key area, keyLength -1.
        #expect(readU32BE(data, header.lowerBound + 21) == 0xFFFF_FFFF)

        let leaf = blocks[Int(slot.firstPage)]
        #expect(leaf.count == 4096)
        #expect(readU16BE(data, leaf.lowerBound) == 1)
        #expect(readU16BE(data, leaf.lowerBound + 2) == 3)
        // Entries sorted by key: alpha, bravo, charlie.
        let firstKeyBlock = blocks[Int(readU32BE(data, leaf.lowerBound + 16))]
        #expect(data[firstKeyBlock] == Data("alpha".utf8))
    }

    @Test("Trees larger than one page split under a branch page")
    func multiPageTree() {
        var bom = BOMWriter()
        let slot = BOMTree.reserve(in: &bom)
        let count = 1200
        let stored = BOMTree.store((0..<count).map { i in
            BOMTree.Entry(key: Data(String(format: "key%05d", i).utf8), value: Data([UInt8(i & 0xFF)]))
        }, in: &bom)
        BOMTree.write(stored, into: slot, of: &bom)
        let data = bom.finalize()
        let blocks = blockIndex(data)

        let root = blocks[Int(readU32BE(data, blocks[Int(slot.header)].lowerBound + 8))]
        #expect(readU16BE(data, root.lowerBound) == 0, "root is a branch")
        let separators = Int(readU16BE(data, root.lowerBound + 2))
        #expect(separators == 2, "1200 keys fill three pages of at most 510")
        var leafCounts: [Int] = []
        for i in 0...separators {
            let child = blocks[Int(readU32BE(data, root.lowerBound + 12 + i * 8))]
            #expect(readU16BE(data, child.lowerBound) == 1)
            leafCounts.append(Int(readU16BE(data, child.lowerBound + 2)))
        }
        #expect(leafCounts == [400, 400, 400])
        #expect(leafCounts.allSatisfy { $0 <= BOMTree.maxKeys(blockSize: 4096) })
    }

    /// Byte ranges of every block, by block id.
    private func blockIndex(_ data: Data) -> [Range<Int>] {
        let indexOff = Int(readU32BE(data, 0x10))
        let count = Int(readU32BE(data, indexOff))
        return (0..<count).map { i in
            let addr = Int(readU32BE(data, indexOff + 4 + i * 8))
            let len = Int(readU32BE(data, indexOff + 8 + i * 8))
            return addr..<(addr + len)
        }
    }

    private func variable(_ name: String, in data: Data) -> UInt32? {
        let varsOff = Int(readU32BE(data, 0x18))
        var cursor = varsOff + 4
        for _ in 0..<readU32BE(data, varsOff) {
            let blockID = readU32BE(data, cursor)
            let nameLen = Int(data[cursor + 4])
            let found = String(decoding: data[(cursor + 5)..<(cursor + 5 + nameLen)], as: UTF8.self)
            if found == name { return blockID }
            cursor += 5 + nameLen
        }
        return nil
    }

    private func readU32BE(_ data: Data, _ offset: Int) -> UInt32 {
        let b0 = UInt32(data[data.index(data.startIndex, offsetBy: offset)])
        let b1 = UInt32(data[data.index(data.startIndex, offsetBy: offset + 1)])
        let b2 = UInt32(data[data.index(data.startIndex, offsetBy: offset + 2)])
        let b3 = UInt32(data[data.index(data.startIndex, offsetBy: offset + 3)])
        return (b0 << 24) | (b1 << 16) | (b2 << 8) | b3
    }

    private func readU16BE(_ data: Data, _ offset: Int) -> UInt16 {
        let b0 = UInt16(data[data.index(data.startIndex, offsetBy: offset)])
        let b1 = UInt16(data[data.index(data.startIndex, offsetBy: offset + 1)])
        return (b0 << 8) | b1
    }
}
