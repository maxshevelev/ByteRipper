import Foundation

/// Two sequences matched the way Python's `difflib.SequenceMatcher` matches
/// them with no junk (Ratcliff–Obershelp): the longest common stretch, then the
/// same on each side of it. Ties go to the earliest stretch, as there, so a
/// result measured with difflib is the result here.
public struct SequenceMatch<Element: Hashable> {
    public struct Block: Equatable, Sendable {
        public let a: Int
        public let b: Int
        public let size: Int
    }

    public enum Tag: String, Sendable {
        case equal, replace, delete, insert
    }

    public struct Opcode: Equatable, Sendable {
        public let tag: Tag
        public let a: Range<Int>
        public let b: Range<Int>
    }

    public let a: [Element]
    public let b: [Element]
    private let positions: [Element: [Int]]

    public init(_ a: [Element], _ b: [Element]) {
        self.a = a
        self.b = b
        var positions: [Element: [Int]] = [:]
        for (index, element) in b.enumerated() { positions[element, default: []].append(index) }
        self.positions = positions
    }

    /// The longest stretch common to `a[aRange]` and `b[bRange]`; of several,
    /// the one that starts first in `a`, then in `b`.
    func longest(_ aRange: Range<Int>, _ bRange: Range<Int>) -> Block {
        var best = Block(a: aRange.lowerBound, b: bRange.lowerBound, size: 0)
        var lengths: [Int: Int] = [:]
        for i in aRange {
            var next: [Int: Int] = [:]
            for j in positions[a[i]] ?? [] {
                if j < bRange.lowerBound { continue }
                if j >= bRange.upperBound { break }
                let k = (lengths[j - 1] ?? 0) + 1
                next[j] = k
                if k > best.size { best = Block(a: i - k + 1, b: j - k + 1, size: k) }
            }
            lengths = next
        }
        return best
    }

    /// The common stretches in order, adjacent ones joined, ending with the
    /// empty block at both ends as difflib's does.
    public var matchingBlocks: [Block] {
        var queue = [(0..<a.count, 0..<b.count)]
        var blocks: [Block] = []
        while let (aRange, bRange) = queue.popLast() {
            let block = longest(aRange, bRange)
            guard block.size > 0 else { continue }
            blocks.append(block)
            if aRange.lowerBound < block.a && bRange.lowerBound < block.b {
                queue.append((aRange.lowerBound..<block.a, bRange.lowerBound..<block.b))
            }
            if block.a + block.size < aRange.upperBound && block.b + block.size < bRange.upperBound {
                queue.append(((block.a + block.size)..<aRange.upperBound, (block.b + block.size)..<bRange.upperBound))
            }
        }
        blocks.sort { ($0.a, $0.b, $0.size) < ($1.a, $1.b, $1.size) }
        var joined: [Block] = []
        var current = Block(a: 0, b: 0, size: 0)
        for block in blocks {
            if current.a + current.size == block.a && current.b + current.size == block.b {
                current = Block(a: current.a, b: current.b, size: current.size + block.size)
            } else {
                if current.size > 0 { joined.append(current) }
                current = block
            }
        }
        if current.size > 0 { joined.append(current) }
        joined.append(Block(a: a.count, b: b.count, size: 0))
        return joined
    }

    /// How to turn `a` into `b`, stretch by stretch.
    public var opcodes: [Opcode] {
        var i = 0, j = 0
        var out: [Opcode] = []
        for block in matchingBlocks {
            let tag: Tag? = i < block.a && j < block.b ? .replace : i < block.a ? .delete : j < block.b ? .insert : nil
            if let tag { out.append(Opcode(tag: tag, a: i..<block.a, b: j..<block.b)) }
            i = block.a + block.size
            j = block.b + block.size
            if block.size > 0 { out.append(Opcode(tag: .equal, a: block.a..<i, b: block.b..<j)) }
        }
        return out
    }
}
