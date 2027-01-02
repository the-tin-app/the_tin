import Accelerate
import Foundation

/// The code of every card the small scanner knows, read from `codes.bin`: for each card 128 numbers
/// for the whole card, 128 for its name and 128 for its number.
///
/// Layout (little-endian): `TINC`, then five UInt32 (format version 1, cards, numbers per code, where
/// the ids start, how long they are), zeros up to byte 32; the three tables as Int8, one row per
/// card; the three lists of Float32 row scales; the ids, one per line.
final class SmallCardCodes {
    enum ReadError: Error, Equatable { case notACodeFile, unknownVersion(Int), truncated, idCount }

    let ids: [String]
    private let whole: [Float], name: [Float], number: [Float]
    private let length = SmallScannerFormat.codeLength

    init(data: Data) throws {
        let header = 32
        guard data.count >= header, data.prefix(4) == Data("TINC".utf8) else { throw ReadError.notACodeFile }
        func word(_ i: Int) -> Int {
            data.withUnsafeBytes { Int(UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: 4 + 4 * i, as: UInt32.self))) }
        }
        guard word(0) == 1 else { throw ReadError.unknownVersion(word(0)) }
        let cards = word(1), width = word(2), idsAt = word(3), idsLength = word(4)
        guard width == SmallScannerFormat.codeLength, cards > 0, cards < 1_000_000,
              idsAt == header + 3 * cards * width + 3 * cards * 4,
              data.count >= idsAt + idsLength else { throw ReadError.truncated }

        var tables: [[Float]] = []
        data.withUnsafeBytes { raw in
            for t in 0..<3 {
                var table = [Float](repeating: 0, count: cards * width)
                let from = raw.baseAddress!.advanced(by: header + t * cards * width).assumingMemoryBound(to: Int8.self)
                vDSP_vflt8(from, 1, &table, 1, vDSP_Length(cards * width))
                let scales = header + 3 * cards * width + t * cards * 4
                table.withUnsafeMutableBufferPointer { out in
                    for c in 0..<cards {
                        var s = Float(bitPattern: UInt32(littleEndian:
                            raw.loadUnaligned(fromByteOffset: scales + 4 * c, as: UInt32.self)))
                        let rowStart = out.baseAddress! + c * width
                        vDSP_vsmul(rowStart, 1, &s, rowStart, 1, vDSP_Length(width))
                    }
                }
                tables.append(table)
            }
        }
        whole = tables[0]; name = tables[1]; number = tables[2]
        let start = data.startIndex + idsAt
        ids = String(decoding: data[start..<(start + idsLength)], as: UTF8.self)
            .split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        guard ids.count == cards else { throw ReadError.idCount }
    }

    /// How like each card this one is. `names` and `numbers` hold the codes of the strips cut a few
    /// lines apart; the best of them counts, because where the line sits moves with the crop.
    func scores(whole code: [Float], names: [[Float]], numbers: [[Float]]) -> [Float] {
        var total = product(whole, code)
        for (table, strips) in [(name, names), (number, numbers)] {
            guard let first = strips.first else { continue }
            var best = product(table, first)
            for strip in strips.dropFirst() {
                best = vDSP.maximum(best, product(table, strip))
            }
            total = vDSP.add(total, vDSP.multiply(SmallScannerFormat.stripWeight, best))
        }
        return total
    }

    private func product(_ table: [Float], _ code: [Float]) -> [Float] {
        precondition(code.count == length)
        var out = [Float](repeating: 0, count: ids.count)
        vDSP_mmul(table, 1, code, 1, &out, 1, vDSP_Length(ids.count), 1, vDSP_Length(length))
        return out
    }
}
