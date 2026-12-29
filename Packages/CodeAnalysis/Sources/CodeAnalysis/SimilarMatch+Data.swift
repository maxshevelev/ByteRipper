import Foundation

/// Where each datum went: the paired functions vote for it. Two instructions
/// that do the same thing in a pair — aligned, or the only one of their kind
/// in each body — refer to one datum; an address both bodies use in one role
/// stayed where it was.
extension SimilarMatch.Matcher {
    typealias Role = String

    static let roles: [String: Role] = ["READ": "read", "WRITE": "write", "DATA": "address", "PARAM": "address"]
    /// Encoding widths an operation carries in its name (`sbi333`, `addi45`,
    /// `j8`): one store is one store.
    static let widths: Set<String> = ["333", "45", "37", "36", "38", "33", "8", "5", "10", "16"]

    static func operation(_ text: String) -> String {
        let mnemonic = SimilarMatch.mnemonicOf(text)
        var index = mnemonic.startIndex
        while index < mnemonic.endIndex {
            if widths.contains(String(mnemonic[index...])) { return String(mnemonic[..<index]) }
            index = mnemonic.index(after: index)
        }
        return mnemonic
    }

    static func dataReferences(_ instruction: SimilarMatch.Instruction) -> [(Int, Role)] {
        instruction.references.compactMap { reference in roles[reference.type].map { (reference.to, $0) } }
    }

    /// Whether a pair of references can be one datum at all.
    func comparable(_ x: Int, _ y: Int) -> Bool {
        x < spaces.registers.lowerBound && y < spaces.registers.lowerBound && a[x] == nil && b[y] == nil
            && spaces.ram.contains(x) == spaces.targetRAM.contains(y)
    }

    func votes() -> [Int: [Int: Set<Int>]] {
        var votes: [Int: [Int: Set<Int>]] = [:]
        for x in pairs.keys.sorted() {
            let y = pairs[x]!
            let p = a[x]!.instructions, q = b[y]!.instructions
            let operations = SequenceMatch(p.map { Self.operation($0.text) }, q.map { Self.operation($0.text) })
            for block in operations.matchingBlocks {
                for k in 0..<block.size {
                    let r = Self.dataReferences(p[block.a + k]).sorted { ($0.0, $0.1) < ($1.0, $1.1) }
                    let s = Self.dataReferences(q[block.b + k]).sorted { ($0.0, $0.1) < ($1.0, $1.1) }
                    guard r.count == s.count, !r.isEmpty else { continue }
                    for ((from, role), (to, other)) in zip(r, s) where role == other && comparable(from, to) {
                        votes[from, default: [:]][to, default: []].insert(x)
                    }
                }
            }
            // The same address in the same role in both bodies stayed where it was.
            func used(_ instructions: [SimilarMatch.Instruction]) -> Set<[String]> {
                Set(instructions.flatMap { Self.dataReferences($0).map { [String($0.0), $0.1] } })
            }
            for item in used(p).intersection(used(q)) {
                let address = Int(item[0])!
                guard a[address] == nil, address < spaces.registers.lowerBound,
                      spaces.ram.contains(address) == spaces.targetRAM.contains(address) else { continue }
                votes[address, default: [:]][address, default: []].insert(x)
            }
            // A reference whose operation and role occur once in each body.
            func once(_ instructions: [SimilarMatch.Instruction]) -> [[String]: Int] {
                var seen: [[String]: [Int]] = [:]
                for instruction in instructions {
                    for (address, role) in Self.dataReferences(instruction) {
                        seen[[Self.operation(instruction.text), role], default: []].append(address)
                    }
                }
                return seen.compactMapValues { $0.count == 1 ? $0[0] : nil }
            }
            let onceTarget = once(q)
            for (key, from) in once(p) {
                guard let to = onceTarget[key], comparable(from, to) else { continue }
                votes[from, default: [:]][to, default: []].insert(x)
            }
        }
        return votes
    }

    /// Image data is one datum when it holds the same bytes, or the same
    /// functions in the same slots; flash data past the images' bytes is one
    /// place on one chip.
    func sameContent(_ x: Int, _ y: Int, width: Int = 16) -> Bool {
        if x >= source.extent || y >= target.extent { return x == y }
        guard x >= 0, y >= 0 else { return false }
        // Near the end of the bytes, what is left of them.
        let p = source.image[x..<min(x + width, source.extent)], q = target.image[y..<min(y + width, target.extent)]
        if !p.isEmpty && p.elementsEqual(q) { return true }
        guard p.count == width, q.count == width else { return false }
        func word(_ bytes: ArraySlice<UInt8>, _ at: Int) -> Int {
            let i = bytes.startIndex + at
            return Int(bytes[i]) | Int(bytes[i + 1]) << 8 | Int(bytes[i + 2]) << 16 | Int(bytes[i + 3]) << 24
        }
        var hits = 0
        for offset in stride(from: 0, to: width - 3, by: 4) {
            let from = word(p, offset), to = word(q, offset)
            guard let partner = pairs[from] else { continue }
            if partner != to { return false }
            hits += 1
        }
        return hits >= 2
    }

    /// Source address → (target address, votes).
    func dataMap() -> [Int: (Int, Int)] {
        let votes = votes()
        // A pair with the same instructions, however it was found.
        let sameInstructions = Set(pairs.filter { a[$0.key]!.tokens == b[$0.value]!.tokens }.map(\.key))
        var best: [Int: (Int, Int)] = [:], taken: [Int: Int] = [:]
        // The strongest claims first; a target once taken leaves every other list.
        while true {
            var claims: [Int: [(Int, Int)]] = [:]   // target → [(votes, source)]
            for from in votes.keys.sorted() where best[from] == nil {
                let ranked = votes[from]!.filter { taken[$0.key] == nil }
                    .sorted { $0.value.count != $1.value.count ? $0.value.count > $1.value.count : $0.key < $1.key }
                guard let top = ranked.first else { continue }
                let n = top.value.count, second = ranked.count > 1 ? ranked[1].value.count : 0
                if spaces.ram.contains(from) {
                    // RAM: two paired functions at least, and twice the next.
                    guard n >= 2 && n > 2 * second else { continue }
                } else {
                    // Image data: no rival, and the bytes or the code agree.
                    guard second == 0, sameContent(from, top.key) || !top.value.isDisjoint(with: sameInstructions) else { continue }
                }
                claims[top.key, default: []].append((n, from))
            }
            var progressed = false
            for (to, list) in claims {
                let ordered = list.sorted { $0.0 != $1.0 ? $0.0 > $1.0 : $0.1 > $1.1 }
                guard ordered.count == 1 || ordered[0].0 > ordered[1].0 else { continue }
                best[ordered[0].1] = (to, ordered[0].0)
                taken[to] = ordered[0].1
                progressed = true
            }
            if !progressed { break }
        }
        // Image data between two mapped neighbours that moved by one
        // distance, referred to on either side: the bytes decide.
        var sourceReferences = Set<Int>(), targetReferences = Set<Int>()
        for body in a.values { for instruction in body.instructions { sourceReferences.formUnion(Self.dataReferences(instruction).map(\.0)) } }
        for body in b.values { for instruction in body.instructions { targetReferences.formUnion(Self.dataReferences(instruction).map(\.0)) } }
        let image = best.keys.filter { $0 < source.extent }.sorted()
        for (low, high) in zip(image, image.dropFirst()) {
            let distance = best[low]!.0 - low
            guard best[high]!.0 - high == distance, high - low <= 0x100 else { continue }
            let candidates = sourceReferences.union(targetReferences.map { $0 - distance })
            for address in candidates.filter({ low < $0 && $0 < high }).sorted()
            where best[address] == nil && taken[address + distance] == nil && sameContent(address, address + distance, width: 4) {
                best[address] = (address + distance, 0)
                taken[address + distance] = address
            }
        }
        return best
    }
}
