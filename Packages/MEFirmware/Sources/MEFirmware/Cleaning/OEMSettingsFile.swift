import Foundation

/// File 7 of a CSME 11–14 volume, `fitc.cfg`, written anew where the one in the
/// dump is gone or belongs to another file 6 (`Design/ME_CLEANING.md` §6).
///
/// File 7 is file 6's own list cut down to what the OEM may set: every folder
/// row and every OEM row, in order, and the values one after another behind
/// them. So it follows from a file 6 and a value for each OEM row.
enum OEMSettingsFile {
    struct Row: Equatable {
        /// The path, or the file's number from CSME 13 on. A folder's ends in "/".
        let key: String
        let isFolder: Bool
        let isOEM: Bool
        let isEncrypted: Bool
        /// The row's own bytes: all but size and offset are carried over.
        let bytes: [UInt8]
        let value: [UInt8]

        var name: String { key.split(separator: "/").last.map(String.init) ?? key }
    }

    struct Written: Equatable {
        var stream: [UInt8]
        /// Settings the OEM had changed and the new list has no place for: the
        /// firmware does not know them any more.
        var dropped: [String] = []
        /// Settings that could not be read, by path: they hold Intel's default,
        /// the three system ids zeros.
        var unread: [String] = []
        /// Those of them that are not encrypted: lost, or damaged.
        var lost: [String] = []
        /// Settings known to come out other than the OEM's on some boards.
        var uncertain: [String] = []
        /// AMT has been in use, and changes settings that only the OEM's file
        /// would tell from the OEM's own.
        var isAMTUsed = false
    }

    // MARK: - The list

    /// The rows of file 6 or 7. Nil where a row or a value lies outside the
    /// file, or values share bytes: no real file does, and a made-up one could
    /// ask for gigabytes.
    static func rows(_ file: [UInt8], major: Int) -> [Row]? {
        let isNamed = major < 13, length = isNamed ? 28 : 12
        guard file.count >= 4 else { return nil }
        let count = little(file, 0, 4)
        guard count > 0, count <= (file.count - 4) / length else { return nil }
        var rows: [Row] = [], folders: [String] = [], valueBytes = 0
        let start = 4 + count * length
        for index in 0..<count {
            let at = 4 + index * length
            let bytes = Array(file[at..<(at + length)])
            var key = String(little(bytes, 0, 4), radix: 16), isFolder = false, isEncrypted = false
            let options = little(bytes, isNamed ? 16 : 10, 2)
            let size = little(bytes, isNamed ? 18 : 8, 2), offset = little(bytes, isNamed ? 24 : 4, 4)
            if isNamed {
                let name = String(decoding: bytes[..<12].prefix { $0 != 0 }, as: UTF8.self)
                let mode = little(bytes, 14, 2)
                isFolder = mode & 1 << 12 != 0
                isEncrypted = mode & 1 << 10 != 0
                if isFolder {
                    if name == ".." { _ = folders.popLast() } else { folders.append(name) }
                    guard folders.count <= 16 else { return nil }
                    key = folders.joined(separator: "/") + (name == ".." ? "/../" : "/")
                } else {
                    key = (folders + [name]).joined(separator: "/")
                }
            }
            if !isFolder, size > 0 {
                valueBytes += size
                guard offset >= start, offset <= file.count, size <= file.count - offset,
                      valueBytes <= file.count - start else { return nil }
            }
            rows.append(Row(key: key, isFolder: isFolder, isOEM: options & 1 != 0, isEncrypted: isEncrypted,
                            bytes: bytes, value: isFolder || size == 0 ? [] : Array(file[offset..<(offset + size)])))
        }
        return rows
    }

    /// The file 7 that belongs to `intel`, the rows of a file 6.
    static func stream(_ intel: [Row], major: Int, value: (Row) -> [UInt8]) -> [UInt8]? {
        let isNamed = major < 13, length = isNamed ? 28 : 12
        let rows = intel.filter { $0.isFolder || $0.isOEM }
        let start = 4 + rows.count * length
        var table = bytes(rows.count, 4), values: [UInt8] = []
        for row in rows {
            var out = row.bytes
            if row.isFolder {
                out.replaceSubrange(24..<28, with: bytes(start, 4))
            } else {
                let content = value(row)
                guard content.count <= 0xFFFF else { return nil }
                let size = isNamed ? 18 : 8, offset = isNamed ? 24 : 4
                out.replaceSubrange(size..<(size + 2), with: bytes(content.count, 2))
                out.replaceSubrange(offset..<(offset + 4), with: bytes(start + values.count, 4))
                values += content
            }
            table += out
        }
        return table + values
    }

    // MARK: - The two ways to it

    /// `oem`, written for the file 6 `old`, brought in line with `new`: the
    /// OEM's values go over, and what it had left at Intel's default takes the
    /// new default. Nil where a value does not read, or the two lists are not
    /// of one kind.
    static func converted(_ oem: [UInt8], from old: [UInt8], to new: [UInt8], major: Int) -> Written? {
        guard let set = rows(oem, major: major), let before = rows(old, major: major),
              let after = rows(new, major: major) else { return nil }
        let values = values(set), defaults = Self.values(before)
        guard isOneVariant(before, after) else { return nil }
        var isWhole = true
        let stream = stream(after, major: major) { row in
            guard let value = values[row.key] else { return unset(row) }
            guard let merged = merged(value, over: defaults[row.key], into: row, major: major, isRunning: false) else {
                isWhole = false
                return row.value
            }
            return merged
        }
        guard isWhole, let stream else { return nil }
        return Written(stream: stream, dropped: dropped(set.map { ($0, $0.value) }, defaults: defaults, from: after,
                                                        major: major, isRunning: false))
    }

    /// Whether most settings of one file 6 have a place in another: a Corporate
    /// ME has far more of them than a Consumer one.
    static func isOneVariant(_ before: [Row], _ after: [Row]) -> Bool {
        let places = Set(after.map(\.key))
        return before.filter { places.contains($0.key) }.count * 2 > before.count
    }

    /// The file 7 a board of CSME 11 or 12 was built with, as far as its running
    /// files in `/home` tell. `old` is the file 6 of the volume, `new` the
    /// firmware's own. Throws where the running files do not read, or one is gone:
    /// all 59 dumps at hand have every setting that is not encrypted.
    static func rebuilt(from files: [MFSLowLevelFile], old: [UInt8], new: [UInt8],
                        major: Int, platform: Int) throws -> Written {
        guard major == 11 || major == 12 else { throw NotRebuilt.generation }
        guard let home = MFSHomeDecoder.homeDirectory(files: files, variant: "CSME", major: major,
                                                      minor: 0, hotfix: 0, platform: platform),
              let before = rows(old, major: major), let after = rows(new, major: major)
        else { throw NotRebuilt.unreadable }
        var running: [String: (isEncrypted: Bool, content: [UInt8]?)] = [:]
        let contents = Dictionary(files.map { ($0.index, $0) }) { first, _ in first }
        func walk(_ entries: [MFSHomeRecord], _ path: String) {
            for entry in entries {
                let key = path + "/" + entry.name
                if entry.isFolder { walk(entry.children, key); continue }
                // A file nothing was written into has a row and either no
                // content or its integrity table alone.
                let file = contents[entry.fileIndex]
                let isLost = file.map { !$0.intact || (entry.size == 0 && !$0.content.isEmpty && entry.integrity == nil) }
                    ?? entry.integrityProtection
                running[key] = (entry.encryptionProtection,
                                isLost ? nil : [UInt8](file?.content.prefix(entry.size) ?? Data()))
            }
        }
        walk(home.entries, "home")

        let settings = before.filter { !$0.isFolder && $0.isOEM && !$0.isEncrypted }
        guard !settings.isEmpty else { throw NotRebuilt.unreadable }
        let gone = settings.map(\.key).filter { running[$0] == nil }
        guard gone.isEmpty else { throw NotRebuilt.missing(gone) }

        let defaults = values(before)
        var unread: [String] = [], lost: [String] = [], uncertain: [String] = [], isAMTUsed = false
        let stream = stream(after, major: major) { row in
            guard let file = running[row.key] else {
                // The old file 6 had it, so it was lost; otherwise it is new.
                if defaults[row.key] != nil {
                    unread.append(row.key)
                    if !row.isEncrypted { lost.append(row.key) }
                }
                return unset(row)
            }
            if row.isEncrypted || file.isEncrypted {
                unread.append(row.key)
                // The tool writes zeros for the three ids Intel leaves empty.
                return row.value.isEmpty && row.name.hasPrefix("sysintid") ? [0, 0, 0, 0] : row.value
            }
            if changing.contains(row.key) { uncertain.append(row.key) }
            if state.contains(row.key) {
                if amtState.contains(row.key), file.content != defaults[row.key] { isAMTUsed = true }
                return row.value
            }
            guard let content = file.content,
                  // Empty where Intel has a value: known of the clock profiles
                  // and of `csme_pins` alone, elsewhere it may be a lost file.
                  !content.isEmpty || row.value.isEmpty || spareProfiles.contains(row.key) || row.key == pins,
                  let value = merged(content, over: defaults[row.key], into: row, major: major, isRunning: true) else {
                unread.append(row.key)
                lost.append(row.key)
                return row.value
            }
            return value
        }
        let read = before.compactMap { row in
            running[row.key].flatMap { $0.isEncrypted || state.contains(row.key) ? nil : $0.content }.map { (row, $0) }
        }
        let dropped = dropped(read, defaults: defaults, from: after, major: major, isRunning: true)
        guard let stream else { throw NotRebuilt.unreadable }
        return Written(stream: stream, dropped: dropped, unread: unread, lost: lost, uncertain: uncertain, isAMTUsed: isAMTUsed)
    }

    /// Why the running files do not give a file 7.
    enum NotRebuilt: Error, Equatable {
        case generation, unreadable
        /// By path.
        case missing([String])
    }

    /// `file` with the values of `keys` that `other` holds. Both are written
    /// for the file 6 `intel`.
    static func replacing(_ keys: Set<String>, in file: [UInt8], from other: [UInt8], intel: [UInt8],
                          major: Int) -> [UInt8]? {
        guard let list = rows(intel, major: major), let own = rows(file, major: major).map(values),
              let given = rows(other, major: major).map(values) else { return nil }
        return stream(list, major: major) { row in
            (keys.contains(row.key) ? given[row.key] : nil) ?? own[row.key] ?? row.value
        }
    }

    // MARK: - A value

    /// A setting the OEM did not touch, or the old file 6 did not have. The tool leaves the spare
    /// clock profiles empty in every build (70 images of CSME 11), whatever
    /// Intel's default holds.
    private static func unset(_ row: Row) -> [UInt8] { spareProfiles.contains(row.key) ? [] : row.value }
    private static let spareProfiles = Set((1...15).map { "home/icc/prof\($0)" })

    /// What the engine writes for itself: file 7 holds Intel's default there.
    /// End of Manufacturing is among them; a factory that orders it closed is
    /// not told from a board that has closed it, and open can be closed later.
    private static let state: Set<String> = amtState.union([
        "home/bup/invokemebx", "home/bup/mbp", "home/fwupdate/fwuavgerase", "home/fwupdate/fwuavgwrite",
        "home/icc/dynregs", "home/mca/eom",
    ])
    private static let amtState: Set<String> = [
        "home/amt/rtfd/re.state", "home/amt/skip_rtfd/prov.state", "home/amt/skip_rtfd/uim.policy",
        "home/amt/skip_rtfd/unprov.rcvry",
    ]
    /// Came out other than the OEM's on 6, 5 and 3 of the 15 boards that could
    /// be checked.
    private static let changing: Set<String> = [
        rules, "home/chipsetinit/mphytbl", "home/icc/mphytbl", "home/mca/eom",
    ]
    private static let pins = "home/gpio/csme_pins"
    private static let rules = "home/policy/cfgmgr/cfg_rules"
    /// A rule: number (4 bytes), access (3), length of the value (1), value (4). 999 numbers a place
    /// that is not in use; which are, differs between builds.
    private static let ruleLength = 12, unusedRule = 999
    /// The rules whose value is the engine's own finding, not a setting.
    private static let runningRules: Set<Int> = [0, 1, 2, 29, 31, 32]
    private static let selfTest = "home/policy/Bist/auto_config"

    /// `value` for `row`, whose default was `old` in the file 6 it was made
    /// for. Nil where it does not fit the row.
    private static func merged(_ value: [UInt8], over old: [UInt8]?, into row: Row, major: Int,
                               isRunning: Bool) -> [UInt8]? {
        if isRules(row, major: major) {
            // One file of many settings: each is judged by itself.
            guard let set = ruleValues(value), ruleValues(row.value) != nil,
                  let before = old.map(ruleValues) ?? [:] else { return nil }
            var out = row.value
            for at in stride(from: 0, to: out.count, by: ruleLength) {
                let number = little(out, at, 4)
                guard number != unusedRule, !(isRunning && runningRules.contains(number)),
                      let setting = set[number] else { continue }
                // An OEM changes the access of a rule too (rule 7 on 4 of 43 dumps).
                if setting.access != before[number]?.access {
                    out.replaceSubrange((at + 4)..<(at + 7), with: setting.access)
                }
                if setting.value != before[number]?.value {
                    out.replaceSubrange((at + 8)..<(at + 12), with: setting.value)
                }
            }
            return out
        }
        if isRunning, row.key == selfTest, value.count == 4 {
            // Bit 15: the test has run.
            let setting = [value[0], value[1] & 0x7F, value[2], value[3]]
            return setting == old ? row.value : setting
        }
        return value == old ? unset(row) : value
    }

    /// The settings among `values` that differ from the old default and that
    /// `after` has no place for: a whole record, or a rule in the file of rules.
    private static func dropped(_ values: [(row: Row, value: [UInt8])], defaults: [String: [UInt8]], from after: [Row],
                                major: Int, isRunning: Bool) -> [String] {
        let places = Dictionary(after.filter { !$0.isFolder && $0.isOEM }.map { ($0.key, $0) }) { first, _ in first }
        return values.filter { row, value in
            guard !row.isFolder, row.isOEM, value != defaults[row.key] else { return false }
            guard let place = places[row.key] else { return true }
            guard isRules(row, major: major), let set = ruleValues(value), let known = ruleValues(place.value)
            else { return false }
            let before = defaults[row.key].flatMap(ruleValues) ?? [:]
            return set.contains { number, rule in
                known[number] == nil && !(isRunning && runningRules.contains(number))
                    && (before[number].map { $0 != rule } ?? true)
            }
        }.map(\.row.key)
    }

    /// From CSME 13 on a file goes by its number; the first byte is the table's.
    private static func isRules(_ row: Row, major: Int) -> Bool {
        major < 13 ? row.key == rules : Int(row.key, radix: 16).map { $0 & 0xFF_FFFF } == 0x09_0100
    }

    private static func ruleValues(_ file: [UInt8]) -> [Int: (access: [UInt8], value: [UInt8])]? {
        guard file.count % ruleLength == 0 else { return nil }
        var out: [Int: (access: [UInt8], value: [UInt8])] = [:]
        for at in stride(from: 0, to: file.count, by: ruleLength) {
            let number = little(file, at, 4)
            if number == unusedRule { continue }
            guard file[at + 7] == 4, out[number] == nil else { return nil }
            out[number] = (Array(file[(at + 4)..<(at + 7)]), Array(file[(at + 8)..<(at + 12)]))
        }
        return out
    }

    private static func values(_ rows: [Row]) -> [String: [UInt8]] {
        Dictionary(rows.filter { !$0.isFolder }.map { ($0.key, $0.value) }) { first, _ in first }
    }

    private static func little(_ bytes: [UInt8], _ at: Int, _ count: Int) -> Int {
        (0..<count).reduce(0) { $0 | Int(bytes[at + $1]) << (8 * $1) }
    }

    private static func bytes(_ value: Int, _ count: Int) -> [UInt8] {
        (0..<count).map { UInt8(truncatingIfNeeded: value >> (8 * $0)) }
    }
}
