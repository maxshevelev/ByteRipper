import XCTest
@testable import MEFirmware

/// File 7 of CSME 11–14 written anew: for another file 6, and from the running
/// files (`Design/ME_CLEANING.md` §6).
final class OEMSettingsFileTests: XCTestCase {
    private typealias Setting = (path: String, options: Int, mode: Int, value: [UInt8])

    private func le(_ value: Int, _ count: Int) -> [UInt8] {
        (0..<count).map { UInt8(truncatingIfNeeded: value >> (8 * $0)) }
    }

    private func name(_ text: String) -> [UInt8] {
        [UInt8](text.utf8) + [UInt8](repeating: 0, count: 12 - text.utf8.count)
    }

    /// A stream of named records, the paths being under `home`.
    private func named(_ settings: [Setting]) -> [UInt8] {
        var rows: [(name: String, mode: Int, options: Int, value: [UInt8]?)] = [("home", 0x1000, 0, nil)]
        var open: [String] = []
        func go(to folders: [String]) {
            while !folders.starts(with: open) { rows.append(("..", 0x1000, 0, nil)); open.removeLast() }
            for folder in folders[open.count...] { rows.append((folder, 0x1000, 0, nil)); open.append(folder) }
        }
        for setting in settings {
            let parts = setting.path.split(separator: "/").map(String.init)
            go(to: Array(parts.dropLast()))
            rows.append((parts.last!, setting.mode, setting.options, setting.value))
        }
        go(to: [])
        rows.append(("..", 0x1000, 0, nil))
        let start = 4 + rows.count * 28
        var table = le(rows.count, 4), values: [UInt8] = []
        for row in rows {
            table += name(row.name) + le(0, 2) + le(row.mode, 2) + le(row.options, 2)
                + le(row.value?.count ?? 0, 2) + le(0, 4) + le(start + (row.value == nil ? 0 : values.count), 4)
            values += row.value ?? []
        }
        return table + values
    }

    private func numbered(_ settings: [(id: Int, options: Int, value: [UInt8])]) -> [UInt8] {
        var table = le(settings.count, 4), values: [UInt8] = []
        for setting in settings {
            table += le(setting.id, 4) + le(4 + settings.count * 12 + values.count, 4)
                + le(setting.value.count, 2) + le(setting.options, 2)
            values += setting.value
        }
        return table + values
    }

    private func values(_ stream: [UInt8]?, major: Int) throws -> [String: [UInt8]] {
        let rows = try XCTUnwrap(OEMSettingsFile.rows(try XCTUnwrap(stream), major: major))
        return Dictionary(uniqueKeysWithValues: rows.filter { !$0.isFolder }.map { ($0.key, $0.value) })
    }

    // MARK: - For another file 6

    private func converted(_ oem: [UInt8], from old: [UInt8], to new: [UInt8], major: Int) -> [UInt8]? {
        OEMSettingsFile.converted(oem, from: old, to: new, major: major)?.stream
    }

    func testAnOEMsSettingWithoutAPlaceIsNamed() throws {
        func dropped(_ oem: [UInt8], _ old: [UInt8], _ new: [UInt8]) throws -> [String] {
            try XCTUnwrap(OEMSettingsFile.converted(oem, from: old, to: new, major: 14)).dropped
        }
        let old = numbered([(1, 1, [1]), (2, 1, [2]), (3, 1, [3])]), oem = numbered([(1, 1, [1]), (2, 1, [2]), (3, 1, [8])])
        XCTAssertEqual(try dropped(oem, old, numbered([(1, 1, [1]), (3, 1, [3])])), [], "2 was at Intel's default")
        XCTAssertEqual(try dropped(oem, old, numbered([(1, 1, [1]), (2, 1, [2])])), ["3"])
        XCTAssertEqual(try dropped(oem, old, numbered([(1, 1, [1]), (2, 1, [2]), (3, 0, [3])])), ["3"], "not the OEM's any more")
        func file(_ content: [UInt8]) -> [UInt8] { numbered([(0x1009_0100, 1, content)]) }
        let new = file(rules([(6, 0), (999, 0)]))
        XCTAssertEqual(try dropped(file(rules([(6, 0), (7, 5)])), file(rules([(6, 0), (7, 1)])), new), ["home/policy/cfgmgr/cfg_rules"])
        XCTAssertEqual(try dropped(file(rules([(6, 4), (7, 1)])), file(rules([(6, 0), (7, 1)])), new), [])
    }

    func testListsOfTwoKindsAreNotMatched() {
        XCTAssertNil(converted(numbered([(0x1000_0001, 1, [9])]), from: numbered([(0x1000_0001, 1, [1])]),
                               to: numbered([(0x1100_0001, 1, [1])]), major: 14))
    }

    func testARunningSettingWithoutAPlaceIsNamed() throws {
        let old = named([("a/x", 1, 0, [1]), ("a/y", 1, 0, [1]), ("a/z", 1, 0, [1])]), new = named([("a/x", 1, 0, [1])])
        let result = try XCTUnwrap(OEMSettingsFile.rebuilt(
            from: running([("a/x", [2]), ("a/y", [2]), ("a/z", [1])]), old: old, new: new, major: 12, platform: 0))
        XCTAssertEqual(result.dropped, ["home/a/y"])
        XCTAssertEqual(result.stream, named([("a/x", 1, 0, [2])]))
    }

    func testEveryFileOfTheCatalogueReads() {
        for file in IntelConfigurations.bundled {
            let isNamed = file[4..<8].elementsEqual("home".utf8)
            XCTAssertNotNil(OEMSettingsFile.rows(file, major: isNamed ? 12 : 14))
        }
    }

    func testTheOEMsValuesGoOverAndTheDefaultsAreTheNewOnes() throws {
        let old = numbered([(1, 1, [1]), (2, 1, [2]), (3, 0, [3]), (4, 1, [4])])
        let new = numbered([(1, 1, [1, 1]), (2, 1, [2, 2]), (3, 0, [3, 3]), (5, 1, [5])])
        let oem = numbered([(1, 1, [1]), (2, 1, [9]), (4, 1, [8])])
        for major in [13, 14] {
            XCTAssertEqual(converted(oem, from: old, to: new, major: major),
                           numbered([(1, 1, [1, 1]), (2, 1, [9]), (5, 1, [5])]))
            XCTAssertEqual(converted(oem, from: old, to: old, major: major), oem)
        }
    }

    func testNamedFilesAreMatchedByTheirPaths() throws {
        let old = named([("a/x", 1, 0, [1]), ("b/x", 1, 0, [2])])
        let new = named([("b/x", 1, 0, [3]), ("a/y", 1, 0, [4]), ("a/x", 1, 0, [5]), ("icc/prof7", 1, 0, [6])])
        let oem = named([("a/x", 1, 0, [7]), ("b/x", 1, 0, [2])])
        XCTAssertEqual(try values(converted(oem, from: old, to: new, major: 12), major: 12),
                       ["home/b/x": [3], "home/a/y": [4], "home/a/x": [7], "home/icc/prof7": []])
    }

    private func rules(_ rules: [(number: Int, value: Int)], access: Int = 0x0C) -> [UInt8] {
        rules.flatMap { le($0.number, 4) + le(access, 3) + le(4, 1) + le($0.value, 4) }
    }

    /// One file holds many settings; its rows also say who may write them,
    /// which is the firmware's. 999 is a place not in use, and which are
    /// differs between builds.
    func testTheRulesAreMatchedByTheirNumbers() throws {
        let old = rules([(0, 1), (1, 2), (999, 0), (3, 4)])
        let oem = rules([(0, 1), (1, 7), (999, 0), (3, 8)])
        let new = rules([(0, 5), (1, 6), (2, 9), (3, 1), (4, 4)], access: 0x0E)
        let expected = rules([(0, 5), (1, 7), (2, 9), (3, 8), (4, 4)], access: 0x0E)
        let path = "policy/cfgmgr/cfg_rules"
        XCTAssertEqual(converted(named([(path, 1, 0, oem)]), from: named([(path, 1, 0, old)]),
                                                 to: named([(path, 1, 0, new)]), major: 12),
                       named([(path, 1, 0, expected)]))
        for id in [0x1009_0100, 0x1109_0100] {
            XCTAssertEqual(converted(numbered([(id, 1, oem)]), from: numbered([(id, 1, old)]),
                                                     to: numbered([(id, 1, new)]), major: 14),
                           numbered([(id, 1, expected)]))
        }
    }

    func testTheOEMsAccessToARuleGoesOver() {
        func file(_ content: [UInt8]) -> [UInt8] { numbered([(0x1009_0100, 1, content)]) }
        let old = rules([(6, 0)]) + rules([(7, 1)]), oem = rules([(6, 0)]) + rules([(7, 1)], access: 0x0E)
        let new = rules([(6, 2)]) + rules([(7, 3)])
        XCTAssertEqual(converted(file(oem), from: file(old), to: file(new), major: 14),
                       file(rules([(6, 2)]) + rules([(7, 3)], access: 0x0E)))
    }

    /// The spare clock profiles stay empty where Intel has filled them since.
    func testASpareProfileStaysEmpty() throws {
        let old = named([("icc/prof7", 1, 0, []), ("icc/prof0", 1, 0, [])])
        let new = named([("icc/prof7", 1, 0, [6]), ("icc/prof0", 1, 0, [6])])
        XCTAssertEqual(try values(converted(old, from: old, to: new, major: 11), major: 11),
                       ["home/icc/prof7": [], "home/icc/prof0": [6]])
    }

    func testRulesThatDoNotReadAreNotDroppedInSilence() {
        let good = rules([(0, 1), (1, 2)])
        for bad in [good + [0], rules([(1, 1), (1, 2)])] {
            XCTAssertNil(converted(numbered([(0x1009_0100, 1, bad)]),
                                                   from: numbered([(0x1009_0100, 1, good)]),
                                                   to: numbered([(0x1009_0100, 1, good)]), major: 13))
        }
    }

    func testADamagedListIsNotRead() {
        XCTAssertNil(OEMSettingsFile.rows([], major: 12))
        XCTAssertNil(OEMSettingsFile.rows(le(0, 4), major: 12))
        XCTAssertNil(OEMSettingsFile.rows(le(0x7FFF_FFFF, 4) + le(0, 40), major: 12))
        var stream = numbered([(1, 1, [1, 2])])
        stream.replaceSubrange(8..<12, with: le(0xFFFF_FFFF, 4))
        XCTAssertNil(OEMSettingsFile.rows(stream, major: 14))
        stream.replaceSubrange(8..<12, with: le(17, 4))
        XCTAssertNil(OEMSettingsFile.rows(stream, major: 14), "the last byte lies behind the end")
        stream.replaceSubrange(8..<12, with: le(14, 4))
        XCTAssertNil(OEMSettingsFile.rows(stream, major: 14), "a value inside the table")
        var shared = numbered([(1, 1, [1, 2]), (2, 1, [3, 4])])
        shared.replaceSubrange(20..<24, with: le(28, 4))
        XCTAssertNotNil(OEMSettingsFile.rows(shared, major: 14))
        shared.removeLast()
        XCTAssertNil(OEMSettingsFile.rows(shared, major: 14), "values that share bytes")
        XCTAssertNotNil(OEMSettingsFile.rows(named([(String(repeating: "a/", count: 15) + "x", 1, 0, [1])]), major: 12))
        XCTAssertNil(OEMSettingsFile.rows(named([(String(repeating: "a/", count: 16) + "x", 1, 0, [1])]), major: 12))
    }

    // MARK: - From the running files

    /// The files of `/home`. A value of nil is an encrypted file.
    private func running(_ files: [(path: String, value: [UInt8]?)]) -> [MFSLowLevelFile] {
        OEMSettingsFileTests.running(files).map { MFSLowLevelFile(index: $0.index, content: Data($0.content), intact: true) }
    }

    static func running(_ files: [(path: String, value: [UInt8]?)]) -> [(index: Int, content: [UInt8])] {
        func row(_ index: Int, _ text: String, _ mode: Int) -> [UInt8] {
            (0..<4).map { UInt8(truncatingIfNeeded: index >> (8 * $0)) } + [UInt8(mode & 0xFF), UInt8(mode >> 8)]
                + [UInt8](repeating: 0, count: 10) + [UInt8](text.utf8) + [UInt8](repeating: 0, count: 12 - text.utf8.count)
        }
        let markers = row(8, ".", 0x4200) + row(8, "..", 0x4200)
        var folders: [String: Int] = ["": 8], contents: [Int: [UInt8]] = [8: markers], next = 20
        for file in files {
            let parts = file.path.split(separator: "/").map(String.init)
            var path = ""
            for folder in parts.dropLast() {
                let parent = folders[path]!
                path += "/" + folder
                if folders[path] == nil {
                    folders[path] = next
                    contents[parent]! += row(next, folder, 0x4200)
                    contents[next] = markers
                    next += 1
                }
            }
            contents[folders[path]!]! += row(next, parts.last!, file.value == nil ? 0x400 : 0)
            // Nothing is stored of an empty file but its row.
            if file.value != [] { contents[next] = file.value ?? [0xEE, 0xEE] }
            next += 1
        }
        for index in folders.values { contents[index]! += [UInt8](repeating: 0x77, count: 0x28) }
        return contents.map { ($0.key, $0.value) }.sorted { $0.0 < $1.0 }
    }

    private func rebuilt(_ files: [MFSLowLevelFile], _ intel: [UInt8], major: Int = 12) -> OEMSettingsFile.Written? {
        try? OEMSettingsFile.rebuilt(from: files, old: intel, new: intel, major: major, platform: 0)
    }

    func testTheRunningSettingsAreTakenAndTheEnginesStateIsNot() throws {
        let intel = named([
            ("icc/prof0", 1, 0, [1]), ("icc/prof1", 1, 0, [1]), ("icc/dynregs", 1, 0, [2]),
            ("mca/eom", 1, 0, [0]), ("mca/own", 0, 0, [3]),
            ("pavp/hdcp_ports", 1, 0x400, [1]), ("hci/sysintid1", 1, 0x400, []),
            ("hci/lost", 1, 0x400, [6]),
        ])
        let files = running([
            ("icc/prof0", [9, 9]), ("icc/prof1", []), ("icc/dynregs", [8]), ("mca/eom", [1]), ("mca/own", [7]),
            ("pavp/hdcp_ports", nil), ("hci/sysintid1", nil),
        ])
        let result = try XCTUnwrap(rebuilt(files, intel))
        XCTAssertEqual(try values(result.stream, major: 12), [
            "home/icc/prof0": [9, 9], "home/icc/prof1": [], "home/icc/dynregs": [2], "home/mca/eom": [0],
            "home/pavp/hdcp_ports": [1], "home/hci/sysintid1": [0, 0, 0, 0], "home/hci/lost": [6],
        ])
        XCTAssertEqual(result.unread, ["home/pavp/hdcp_ports", "home/hci/sysintid1", "home/hci/lost"])
        XCTAssertEqual(result.uncertain, ["home/mca/eom"])
        XCTAssertFalse(result.isAMTUsed)
    }

    /// CSME 13 and 14 name a setting by its number, which says its file; the
    /// integrity table behind the content is of a length of its own.
    static func numbered(_ settings: [(id: Int, value: [UInt8])]) -> [UInt8] {
        OEMSettingsFileTests().numbered(settings.map { ($0.id, 1, $0.value) })
    }

    func testTheRunningSettingsOfNumberedFilesAreTaken() throws {
        let intel = Self.numbered([(0x1001_0000, [1, 1]), (0x1002_0000, [0]), (0x1009_0300, [1, 0, 0, 0]),
                                   (0x1007_0000, [1]), (0x1009_0100, rules([(1, 0), (5, 0), (48, 0)]))])
        for (major, platform, long, short) in [(13, 1, 0x28, 0x28), (13, 0x11, 0x38, 0x28), (14, 2, 0x28, 0x28),
                                               (14, 5, 0x34, 0x34)] {
            func file(_ index: Int, _ content: [UInt8], _ tail: Int) -> MFSLowLevelFile {
                .init(index: index, content: Data(content + [UInt8](repeating: 0x77, count: tail)), intact: true)
            }
            let files = [file(20, [9], long), file(90, [1], long), file(79, [7, 0x80, 0, 0], short),
                         file(30, [2], short), file(70, rules([(1, 8), (5, 8), (48, 1)]), long)]
            let result = try OEMSettingsFile.rebuilt(from: files, old: intel, new: intel, major: major, platform: platform)
            let isReadable = platform == 0x11
            XCTAssertEqual(try values(result.stream, major: major), [
                "home/gpio/csme_pins": [9], "home/mca/eom": [0], "home/policy/Bist/auto_config": [7, 0, 0, 0],
                "home/pavp/hdcp_ports": [isReadable ? 2 : 1],
                "home/policy/cfgmgr/cfg_rules": rules([(1, 0), (5, 8), (48, 0)]),
            ], "CSME \(major), platform \(platform)")
            XCTAssertEqual(result.unread, isReadable ? [] : ["home/pavp/hdcp_ports"])
            XCTAssertEqual(result.uncertain, ["home/mca/eom", "home/policy/cfgmgr/cfg_rules"])
            XCTAssertThrowsError(try OEMSettingsFile.rebuilt(from: Array(files.dropFirst()), old: intel, new: intel,
                                                             major: major, platform: platform)) {
                XCTAssertEqual($0 as? OEMSettingsFile.NotRebuilt, .missing(["home/gpio/csme_pins"]))
            }
        }
    }

    func testTheTraceSettingsAreNamedFromCSME13On() throws {
        let content = Data([UInt8](repeating: 4, count: 1 + 0x28)), file6 = Self.numbered([(0x1000_2600, [1])])
        let numbered = try OEMSettingsFile.rebuilt(from: [.init(index: 262, content: content, intact: true)],
                                                   old: file6, new: file6, major: 13, platform: 1)
        XCTAssertEqual(numbered.uncertain, ["home/ish_srv/trace_config"])
        let intel = named([("ish_srv/trace_config", 1, 0, [1])])
        XCTAssertEqual(rebuilt(running([("ish_srv/trace_config", [4])]), intel)?.uncertain, [])
    }

    /// Head and length as on a CSME 14 board: 4608 bytes built, 5076 running.
    func testWhatTheEngineAppendsToTheLanesIsTakenOff() {
        var built = [UInt8](repeating: 5, count: 4608)
        built.replaceSubrange(2..<4, with: [0xFF, 0xFF])
        built[10] = 8
        built.replaceSubrange(20..<28, with: [0, 0x0F, 0, 0, 0, 0, 0, 0])
        var running = built + [UInt8](repeating: 6, count: 468)
        running.replaceSubrange(2..<4, with: [243, 32])
        running[10] = 12
        running.replaceSubrange(20..<24, with: [71, 90, 0, 15])
        XCTAssertEqual(OEMSettingsFile.withoutAppendix(running), built)
        XCTAssertEqual(OEMSettingsFile.withoutAppendix(built), built)
        XCTAssertEqual(OEMSettingsFile.withoutAppendix([1, 2]), [1, 2])
        // The head of a CSME 13 board, 3992 bytes built.
        var short = [UInt8](repeating: 5, count: 3992)
        short.replaceSubrange(2..<4, with: [0xFF, 0xFF])
        short.replaceSubrange(8..<11, with: [0x0F, 0, 8])
        short.replaceSubrange(18..<28, with: [0, 0x0F, 0, 0, 0, 0, 0, 0, 0, 0])
        var used = short + [UInt8](repeating: 6, count: 384)
        used.replaceSubrange(2..<4, with: [218, 192])
        used[10] = 12
        used.replaceSubrange(18..<22, with: [61, 186, 0, 15])
        XCTAssertEqual(OEMSettingsFile.withoutAppendix(used), short)
        running[20] = 0xFF
        XCTAssertEqual(OEMSettingsFile.withoutAppendix(running), running, "a place outside the file")
    }

    /// What the engine adds is no change by the OEM, so it is not told as lost.
    func testWhatTheEngineAddedIsNotADroppedSetting() throws {
        let old = named([("a/x", 1, 0, [1]), ("a/y", 1, 0, [1]), ("policy/Bist/auto_config", 1, 0, [1, 0, 0, 0]),
                         ("amt/skip_rtfd/ncsi", 1, 0, [7, 7])])
        let files = running([("a/x", [1]), ("a/y", [1]), ("policy/Bist/auto_config", [1, 0x80, 0, 0]),
                             ("amt/skip_rtfd/ncsi", [7, 7, 9, 9])])
        let result = try OEMSettingsFile.rebuilt(from: files, old: old, new: named([("a/x", 1, 0, [1]), ("a/y", 1, 0, [1])]),
                                                 major: 12, platform: 0)
        XCTAssertEqual(result.dropped, [])
    }

    func testWithoutTheRunningSettingsNothingIsMadeUp() {
        let intel = named([("a/x", 1, 0, [1]), ("a/y", 1, 0, [1]), ("a/z", 1, 0, [1])])
        XCTAssertNil(rebuilt([], intel), "no home folder")
        XCTAssertNil(rebuilt(running([("a/x", [2]), ("a/y", [2])]), intel), "one of three is gone")
        let whole = running([("a/x", [2]), ("a/y", [2]), ("a/z", [2])])
        XCTAssertNotNil(rebuilt(whole, intel))
        XCTAssertNil(rebuilt(whole, intel, major: 14))
        XCTAssertNil(rebuilt(running([("a/x", nil)]), named([("a/x", 1, 0x400, [1])])), "nothing that can be read")
    }

    /// An empty file is the OEM's choice where that is known of, and otherwise
    /// perhaps a lost one.
    func testAnEmptyFileIsNamedUnlessKnown() throws {
        let intel = named([("gpio/csme_pins", 1, 0, [1]), ("a/x", 1, 0, [1]), ("a/y", 1, 0, [])])
        let result = try XCTUnwrap(rebuilt(running([("gpio/csme_pins", []), ("a/x", []), ("a/y", [])]), intel))
        XCTAssertEqual(try values(result.stream, major: 12),
                       ["home/gpio/csme_pins": [], "home/a/x": [1], "home/a/y": []])
        XCTAssertEqual(result.unread, ["home/a/x"])
    }

    func testWhatTheEngineWritesIntoASettingIsTakenOut() throws {
        let rulesPath = "policy/cfgmgr/cfg_rules", testPath = "policy/Bist/auto_config", amt = "amt/rtfd/re.state"
        func files(_ rules: [UInt8], _ test: [UInt8], _ state: [UInt8]) -> [Setting] {
            [(rulesPath, 1, 0, rules), (testPath, 1, 0, test), (amt, 1, 0, state)]
        }
        let old = named(files(rules([(1, 0), (5, 0), (29, 0)]), [1, 0, 0, 0], [0]))
        let new = named(files(rules([(1, 3), (5, 3), (29, 3)]), [2, 0, 0, 0], [9]))
        func rebuilt(_ rules: [UInt8], _ test: [UInt8], _ state: [UInt8]) throws -> OEMSettingsFile.Written {
            try XCTUnwrap(OEMSettingsFile.rebuilt(
                from: running([(rulesPath, rules), (testPath, test), (amt, state)]), old: old, new: new,
                major: 12, platform: 0))
        }
        let run = try rebuilt(rules([(1, 8), (5, 8), (29, 8)]), [1, 0x80, 0, 0], [0])
        XCTAssertEqual(run.stream, named(files(rules([(1, 3), (5, 8), (29, 3)]), [2, 0, 0, 0], [9])),
                       "the test's mark is no change by the OEM")
        XCTAssertFalse(run.isAMTUsed, "Intel's new default is no sign of AMT")
        let set = try rebuilt(rules([(1, 0), (5, 0), (29, 0)]), [7, 0x81, 0, 0], [4])
        XCTAssertEqual(set.stream, named(files(rules([(1, 3), (5, 3), (29, 3)]), [7, 1, 0, 0], [9])))
        XCTAssertTrue(set.isAMTUsed)
        XCTAssertEqual(set.uncertain, ["home/" + rulesPath])
    }

    static func intel(_ value: UInt8, port: UInt8 = 1) -> [UInt8] {
        OEMSettingsFileTests().named([("a/x", 1, 0, [value]), ("pavp/hdcp_ports", 1, 0x400, [port])])
    }

    /// A file 6 with none of the settings of `intel(_:)`.
    static let otherVariant = OEMSettingsFileTests().named((0 ..< 9).map { ("a/\($0)", 1, 0, [1]) })

    /// Two files the configuration map of CSME 12 has.
    static let mapped = OEMSettingsFileTests().named([("mca/eom", 1, 0, [0]), ("pavp/lspcon_port", 1, 0x400, [0])])

    func testADamagedRunningFileIsNamed() throws {
        let intel = named([("a/x", 1, 0, [1]), ("a/y", 1, 0, [1])])
        let files = running([("a/x", [2]), ("a/y", [3])]).map {
            MFSLowLevelFile(index: $0.index, content: $0.content, intact: $0.content != Data([3]))
        }
        let result = try XCTUnwrap(rebuilt(files, intel))
        XCTAssertEqual(try values(result.stream, major: 12), ["home/a/x": [2], "home/a/y": [1]])
        XCTAssertEqual(result.unread, ["home/a/y"])
    }
}
