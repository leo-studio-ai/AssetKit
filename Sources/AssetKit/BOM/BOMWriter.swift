import Foundation

/// Writes a BOM (Bill of Materials) container.
///
/// Format derived from the public BOM headers (libbom) and reverse engineering
/// in https://blog.timac.org/2018/1018-reverse-engineering-the-car-file-format/
/// and https://dbg.re/posts/car-file-format/.
///
/// Container layout, big-endian throughout, as actool 26.6 writes it:
/// - 512-byte header at offset 0. `numberOfBlocks` counts the real blocks,
///   not the reserved null block 0.
/// - Block payloads, each starting on a 16-byte boundary (zero padding).
/// - Variables table on the next 16-byte boundary: `count u32` then per-entry
///   `{ blockID u32, nameLen u8, name[nameLen] }`.
/// - Block index table on the next 16-byte boundary: `count u32` then
///   `(addr u32, len u32)` pairs, block 0 null, with at least 256 slots
///   (unused slots zero), followed by an empty 20-byte free list (`count
///   u32` plus two zero pairs). `indexLength` covers both.
struct BOMWriter {
    struct Block {
        var data: Data
    }

    struct Variable {
        var name: String
        var blockID: UInt32
    }

    private var blocks: [Block] = []
    private var variables: [Variable] = []

    init() {
        // Block 0 is reserved/null.
        blocks.append(Block(data: Data()))
    }

    @discardableResult
    mutating func addBlock(_ data: Data) -> UInt32 {
        blocks.append(Block(data: data))
        return UInt32(blocks.count - 1)
    }

    mutating func setVariable(_ name: String, blockID: UInt32) {
        variables.append(Variable(name: name, blockID: blockID))
    }

    /// Replaces the payload of a block reserved earlier with `addBlock`, for
    /// blocks that must precede data they point to.
    mutating func setBlock(_ id: UInt32, _ data: Data) {
        blocks[Int(id)] = Block(data: data)
    }

    /// Smallest index table actool writes; unused slots stay zero.
    static let minimumIndexCount = 256

    func finalize() -> Data {
        var writer = ByteWriter()

        // Header placeholder; we patch addresses after we know payload size.
        writer.write(Array("BOMStore".utf8)) // 0x00: magic (8 bytes)
        writer.writeBE(UInt32(1))            // 0x08: version
        writer.writeBE(UInt32(blocks.count - 1)) // 0x0C: numberOfBlocks (block 0 excluded)
        writer.writeBE(UInt32(0))            // 0x10: indexOffset (patched)
        writer.writeBE(UInt32(0))            // 0x14: indexLength (patched)
        writer.writeBE(UInt32(0))            // 0x18: varsOffset (patched)
        writer.writeBE(UInt32(0))            // 0x1C: varsLength (patched)
        writer.writeZeros(512 - writer.offset)

        var blockOffsets: [UInt32] = [0] // block 0 is null
        for block in blocks.dropFirst() {
            writer.alignTo16()
            blockOffsets.append(UInt32(writer.offset))
            writer.write(block.data)
        }

        writer.alignTo16()
        let varsOffset = UInt32(writer.offset)
        writer.writeBE(UInt32(variables.count))
        for v in variables {
            writer.writeBE(v.blockID)
            let nameBytes = Array(v.name.utf8)
            precondition(nameBytes.count <= 255)
            writer.write(byte: UInt8(nameBytes.count))
            writer.write(nameBytes)
        }
        let varsLength = UInt32(writer.offset) - varsOffset

        writer.alignTo16()
        let indexOffset = UInt32(writer.offset)
        let indexCount = max(Self.minimumIndexCount, blocks.count)
        writer.writeBE(UInt32(indexCount))
        for i in 0..<indexCount {
            let inUse = i > 0 && i < blocks.count
            writer.writeBE(inUse ? blockOffsets[i] : 0)
            writer.writeBE(inUse ? UInt32(blocks[i].data.count) : 0)
        }
        writer.writeZeros(20)                // free list: count 0, two empty pairs
        let indexLength = UInt32(writer.offset) - indexOffset

        writer.patchBE(indexOffset, at: 0x10)
        writer.patchBE(indexLength, at: 0x14)
        writer.patchBE(varsOffset, at: 0x18)
        writer.patchBE(varsLength, at: 0x1C)

        return writer.data
    }
}
