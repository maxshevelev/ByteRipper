import Foundation

/// A type's C as the owner prints it, read member by member: what a proposal
/// leaves out of the archive's version (TOOL_CONTRACTS §16.1 L2). The print
/// says all it needs: a structure's fields come with their offsets, an enum's
/// members with their values.
struct TypeText: Equatable {
    struct Member: Equatable {
        /// The line before its comment, without an enum member's comma.
        var code: String
        var comment: String
        /// Empty for bits without a name.
        var name: String
        /// An enum member's value as printed; nil for a field.
        var value: String?
        /// A field's first bit from the start of the type; nil in an enum.
        var place: Int?
        /// A field's declaration without its name.
        var type = ""
    }

    enum Kind { case enumeration, structure, union, other }

    var kind: Kind
    var head: String
    var members: [Member]
    var tail: String

    /// Nil for a type with no members to read: a plain typedef, a function.
    init?(_ c: String) {
        let lines = c.components(separatedBy: "\n")
        guard lines.count >= 2, let first = lines.first, first.hasSuffix("{"), let last = lines.last, last.hasPrefix("}") else {
            return nil
        }
        let words = first.split(separator: " ").map(String.init)
        switch words.first == "typedef" ? words.dropFirst().first : words.first {
        case "enum": kind = .enumeration
        case "struct": kind = .structure
        case "union": kind = .union
        default: kind = .other
        }
        head = first
        tail = last
        members = []
        var nextBit: Int?
        for line in lines.dropFirst().dropLast() {
            var (code, comment) = GhidraHost.codeAndComment(line)
            if kind == .enumeration {
                if code.hasSuffix(",") { code.removeLast() }
                let parts = code.components(separatedBy: " = ")
                guard parts.count == 2 else { return nil }
                members.append(Member(code: code, comment: comment, name: parts[0].trimmingCharacters(in: .whitespaces),
                                      value: parts[1].trimmingCharacters(in: .whitespaces)))
                continue
            }
            let field = Self.field(code)
            var place = field.offset * 8
            if let bits = field.bits {
                // Bits follow each other from the first one's place.
                if kind == .structure, let next = nextBit { place = max(place, next) }
                nextBit = place + bits
            } else {
                nextBit = nil
            }
            members.append(Member(code: code, comment: comment, name: field.name, value: nil, place: place, type: field.type))
        }
    }

    private static func field(_ code: String) -> (offset: Int, name: String, type: String, bits: Int?) {
        var text = code.trimmingCharacters(in: .whitespaces), offset = 0, bits: Int?
        if text.hasPrefix("/* 0x"), let end = text.range(of: "*/") {
            offset = Int(text[text.index(text.startIndex, offsetBy: 5)..<end.lowerBound].trimmingCharacters(in: .whitespaces),
                         radix: 16) ?? 0
            text = text[end.upperBound...].trimmingCharacters(in: .whitespaces)
        }
        if text.hasSuffix(";") { text.removeLast() }
        if let colon = text.range(of: " : ", options: .backwards), let count = Int(text[colon.upperBound...]) {
            bits = count
            text = String(text[..<colon.lowerBound])
        }
        for pattern in [#"\(\s*(?:\w+\s+)*\*+\s*(\w+)"#, #"\s\**(\w+)\s*(?:\[[^\]]*\]\s*)*$"#] {
            guard let regex = try? NSRegularExpression(pattern: pattern),
                  let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
                  let range = Range(match.range(at: 1), in: text) else { continue }
            let name = String(text[range])
            text.removeSubrange(range)
            return (offset, name, text + (bits.map { " : \($0)" } ?? ""), bits)
        }
        return (offset, "", text, bits)
    }

    var text: String {
        let lines = members.enumerated().map { place, member -> String in
            let comma = kind == .enumeration && place + 1 < members.count ? "," : ""
            return member.code + comma + (member.comment.isEmpty ? "" : " // " + member.comment)
        }
        return ([head] + lines + [tail]).joined(separator: "\n")
    }

    /// Whether a field's name says nothing: Ghidra's own, or a placeholder a review gave.
    private static func isPlaceholder(_ name: String) -> Bool {
        name.isEmpty || name.range(of: #"^(field\d*_0x|(?i:Unknown|Pad|Padding)([0-9A-Fa-f]*|_.*)$)"#,
                                   options: [.regularExpression]) != nil
    }

    /// Each enum member of the archive's with its successor in `proposed`: the
    /// one of the same name, or else one of the same value that is no other
    /// member's successor.
    static func successors(of archive: TypeText, in proposed: TypeText) -> [Int: Int] {
        var found: [Int: Int] = [:], used: Set<Int> = []
        for (place, member) in archive.members.enumerated() {
            guard let same = proposed.members.firstIndex(where: { $0.name == member.name }) else { continue }
            found[place] = same
            used.insert(same)
        }
        for (place, member) in archive.members.enumerated() where found[place] == nil {
            guard let same = proposed.members.indices.first(where: {
                !used.contains($0) && proposed.members[$0].value == member.value
            }) else { continue }
            found[place] = same
            used.insert(same)
        }
        return found
    }

    /// The archive's enum members `proposed` leaves without a successor.
    static func membersGone(archive: String, proposed: String) -> [String] {
        guard let there = TypeText(archive), let mine = TypeText(proposed), there.kind == .enumeration,
              mine.kind == .enumeration else { return [] }
        let found = successors(of: there, in: mine)
        return there.members.indices.filter { found[$0] == nil }.map { there.members[$0].name }
    }

    /// Each of the archive's fields with the one that is it in `proposed`: the
    /// field of the same name, or else one whose name is new to the type in its
    /// place. A union's members share one place: there a new member of the type.
    static func heirs(of archive: TypeText, in proposed: TypeText) -> [Int: Int] {
        let before = Set(archive.members.map(\.name))
        var fresh = proposed.members.indices.filter {
            !isPlaceholder(proposed.members[$0].name) && !before.contains(proposed.members[$0].name)
        }
        let union = archive.kind == .union || proposed.kind == .union
        var found: [Int: Int] = [:]
        for (place, member) in archive.members.enumerated() {
            if member.name.isEmpty {
                found[place] = proposed.members.firstIndex { $0.name.isEmpty && $0.place == member.place && $0.type == member.type }
            } else if let same = proposed.members.firstIndex(where: { $0.name == member.name }) {
                found[place] = same
            } else if let heir = fresh.firstIndex(where: {
                union ? proposed.members[$0].type == member.type : proposed.members[$0].place == member.place
            }) {
                found[place] = fresh.remove(at: heir)
            }
        }
        return found
    }

    /// The archive's named fields `proposed` drops: the name is gone, and no
    /// field whose name is new to the type stands in its place. A field that
    /// only moved is not one, and one the next field moved up over is.
    static func fieldsGone(archive: String, proposed: String) -> [String] {
        guard let there = TypeText(archive), let mine = TypeText(proposed),
              [.structure, .union].contains(there.kind), [.structure, .union].contains(mine.kind) else { return [] }
        let found = heirs(of: there, in: mine)
        return there.members.indices.filter { found[$0] == nil && !isPlaceholder(there.members[$0].name) }.map { there.members[$0].name }
    }

    /// `proposed` with what it leaves out and the archive keeps: the comment of
    /// every member or field that stays and has none, and with `members` the
    /// enum members without a successor. `kept` names them.
    static func filled(archive: String, proposed: String, members addsMembers: Bool = false) -> (c: String, kept: [String]) {
        guard let there = TypeText(archive), var mine = TypeText(proposed), there.kind == mine.kind else { return (proposed, []) }
        var kept: [String] = []
        let heirs = there.kind == .enumeration ? successors(of: there, in: mine) : heirs(of: there, in: mine)
        for (from, to) in heirs.sorted(by: { $0.key < $1.key }) {
            let comment = there.members[from].comment
            guard !comment.isEmpty, mine.members[to].comment.isEmpty else { continue }
            mine.members[to].comment = comment
            kept.append(mine.members[to].name)
        }
        if addsMembers, there.kind == .enumeration {
            for place in there.members.indices where heirs[place] == nil {
                let member = there.members[place]
                // The print's order: by value, then by name.
                let at = mine.members.firstIndex { Self.precedes(member, $0) } ?? mine.members.count
                mine.members.insert(member, at: at)
                kept.append(member.name)
            }
        }
        return kept.isEmpty ? (proposed, []) : (mine.text, kept)
    }

    /// The text agreed as the archive would hold it now: `read` is what the
    /// voters read, `now` the archive's of today. What the proposal left out and
    /// what was written since are both filled in; nil when it would lose a
    /// comment written since.
    static func inForce(read: String, proposed: String, now: String) -> String? {
        GhidraHost.keepingNewerComments(filed: read, proposed: filled(archive: read, proposed: proposed, members: true).c, now: now)
    }

    private static func precedes(_ a: Member, _ b: Member) -> Bool {
        func number(_ member: Member) -> UInt64 { UInt64((member.value ?? "").dropFirst(2), radix: 16) ?? 0 }
        let (one, other) = (Int64(bitPattern: number(a)), Int64(bitPattern: number(b)))
        return one == other ? a.name < b.name : one < other
    }

    /// Whether the archive's `now` has the layout of `text`; an enum may have
    /// members more, which another module gave it.
    static func holdsLayout(_ now: String?, of text: String?) -> Bool {
        if GhidraHost.sameLayout(now, text) { return true }
        guard let now = now.flatMap(TypeText.init), let text = text.flatMap(TypeText.init), now.kind == .enumeration,
              text.kind == .enumeration, now.head == text.head, now.tail == text.tail else { return false }
        return text.members.allSatisfy { member in
            now.members.contains { $0.name == member.name && $0.value == member.value }
        }
    }
}
