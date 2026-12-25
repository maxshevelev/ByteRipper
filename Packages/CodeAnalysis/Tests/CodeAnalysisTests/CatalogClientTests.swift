import XCTest
@testable import CodeAnalysis

/// The error a fake throws in place of a `stale_page` refusal; the client's
/// `isStalePage` decides which errors are those.
private struct StalePage: Error {}

/// The catalogue client (TOOL_CONTRACTS §20; Design/CATALOG.md C12): it reads
/// the server's real `code_catalog` answers. The fixtures below are the JSON
/// `GhidraHost.catalog` writes — `nodeObject`, `firmwareObject`, `moduleObject`,
/// `countsObject` and the switch on `query.subject` — not the client's own
/// decoding, so a passing test proves the client reads what the server sends.
/// CodeAnalysis cannot reach GhidraHost (the dependency runs the other way), so
/// the shapes are written by hand from that code; the client is never changed.
final class CatalogClientTests: XCTestCase {
    private func digest(_ text: String) -> SHA256Digest { SHA256Digest(data: Data(text.utf8)) }

    // MARK: - Fixtures, as GhidraHost.catalog writes them

    /// `countsObject`: the three readiness counts.
    private func counts(_ mechanical: Int = 0, _ partial: Int = 0, _ complete: Int = 0) -> [String: Any] {
        ["mechanical": mechanical, "partial": partial, "complete": complete]
    }

    /// `moduleObject`: a module row, `kind` and `revision` null where absent.
    /// `hex` overrides the module's SHA-256, so a test can send one that is not.
    private func module(_ name: String, readiness: String = "complete", kind: String? = nil,
                        revision: Int? = nil, hex: String? = nil) -> [String: Any] {
        var object: [String: Any] = ["module": hex ?? digest(name).hex, "name": name, "readiness": readiness]
        if let kind { object["kind"] = kind } else { object["kind"] = NSNull() }
        if let revision { object["revision"] = revision } else { object["revision"] = NSNull() }
        return object
    }

    /// `firmwareObject`: id, profile, counts and the optional version/chip/
    /// instance/modules. `devices` is written empty, as a firmware with no
    /// devices is; the client does not read it.
    private func firmware(_ id: String, profile: String = "uefi", version: String? = nil,
                          instance: String? = nil, chip: String? = nil, counts: [String: Any]? = nil,
                          modules: [[String: Any]]? = nil) -> [String: Any] {
        var object: [String: Any] = ["id": id, "profile": profile, "devices": [], "counts": counts ?? self.counts()]
        if let version { object["version"] = version } else { object["version"] = NSNull() }
        if let chip { object["chip"] = chip } else { object["chip"] = NSNull() }
        if let instance { object["instance"] = instance }
        if let modules { object["modules"] = modules }
        return object
    }

    /// `nodeObject`: a board node with its firmware. `devices` empty, `model`
    /// null where the board has none. `devices` nil leaves the key out, as an
    /// older server that does not name the board's devices writes it.
    private func board(_ id: String, board: String, title: String, model: String? = nil,
                       firmware: [[String: Any]], devices: [[String: Any]]? = []) -> [String: Any] {
        var object: [String: Any] = ["id": id, "board": board, "title": title, "firmware": firmware]
        if let devices { object["devices"] = devices }
        if let model { object["model"] = model } else { object["model"] = NSNull() }
        return object
    }

    /// One device row of `nodeObject`: the id always, vendor/model/note null
    /// where the console was not told them.
    private func device(_ id: String, vendor: String? = nil, model: String? = nil,
                        note: String? = nil) -> [String: Any] {
        var object: [String: Any] = ["id": id]
        object["vendor"] = vendor ?? NSNull()
        object["model"] = model ?? NSNull()
        object["note"] = note ?? NSNull()
        return object
    }

    /// `namedObject` inside a link or source: the firmware it names, `devices`
    /// empty and version null where those are unknown. The client reads only
    /// the id.
    private func named(_ id: String) -> [String: Any] {
        ["id": id, "devices": [], "version": NSNull()]
    }

    /// One link of `catalogObject`: the firmware it names, the word null where
    /// the link carries none. The client reads only the firmware's id.
    private func link(_ firmwareId: String) -> [String: Any] {
        ["firmware": named(firmwareId), "by": NSNull(), "account": NSNull(), "at": NSNull(), "quote": NSNull()]
    }

    /// One source of `catalogObject`: its dump and file, the firmware it came
    /// from — null where the source names none — and the account that kept it.
    private func source(_ firmwareId: String?, dump: String? = nil, file: String? = nil,
                        by: String = "bench-1") -> [String: Any] {
        var object: [String: Any] = [:]
        object["dump"] = dump ?? NSNull()
        object["file"] = file ?? NSNull()
        object["firmware"] = firmwareId.map(named) ?? NSNull()
        object["by"] = by
        return object
    }

    private func json(_ object: [String: Any]) -> Data {
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) else {
            XCTFail("the fixture is not valid JSON")
            return Data()
        }
        return data
    }

    /// The `.all` answer: the boards, the unknown counts and `next`.
    private func overviewAnswer(boards: [[String: Any]], unknown: [String: Any],
                                version: Int = CatalogBook.currentSchema, next: String? = nil) -> Data {
        var object: [String: Any] = ["catalogue_version": version, "boards": boards, "unknown": unknown]
        object["next"] = next ?? NSNull()
        return json(object)
    }

    /// The `.firmware` answer: one firmware with its modules, and `next`.
    private func firmwareAnswer(_ firmware: [String: Any],
                                version: Int = CatalogBook.currentSchema, next: String? = nil) -> Data {
        var object: [String: Any] = ["catalogue_version": version, "firmware": firmware]
        object["next"] = next ?? NSNull()
        return json(object)
    }

    /// The `.unknown` answer: module rows, and `next`.
    private func unknownAnswer(_ modules: [[String: Any]],
                               version: Int = CatalogBook.currentSchema, next: String? = nil) -> Data {
        var object: [String: Any] = ["catalogue_version": version, "modules": modules]
        object["next"] = next ?? NSNull()
        return json(object)
    }

    /// The `.module` answer: `catalogObject`'s links and sources for the
    /// module, and `next`. The client reads only the firmware ids they name.
    private func moduleAnswer(_ module: SHA256Digest, links: [[String: Any]], sources: [[String: Any]],
                              version: Int = CatalogBook.currentSchema, next: String? = nil) -> Data {
        var object: [String: Any] = ["catalogue_version": version, "module": module.hex,
                                     "links": links, "sources": sources]
        object["next"] = next ?? NSNull()
        return json(object)
    }

    // MARK: - The fakes

    /// A client over one fixed answer, with the default `isStalePage`.
    private func client(_ answer: Data) -> CatalogClient {
        CatalogClient(call: { _ in answer })
    }

    /// A fake `code_catalog`: it gives each step in turn — a page, or a stale
    /// refusal — and keeps every request, so a test reads the arguments back.
    private actor FakeCatalog {
        enum Step { case page(Data); case stale }
        private let steps: [Step]
        private var seen: [Data] = []
        init(_ steps: [Step]) { self.steps = steps }
        func call(_ data: Data) async throws -> Data {
            seen.append(data)
            switch steps[min(seen.count - 1, steps.count - 1)] {
            case .page(let data): return data
            case .stale: throw StalePage()
            }
        }
        func requests() -> [Data] { seen }
    }

    private func client(_ fake: FakeCatalog,
                        isStalePage: @escaping @Sendable (Error) -> Bool = { _ in false }) -> CatalogClient {
        CatalogClient(call: { data in try await fake.call(data) }, isStalePage: isStalePage)
    }

    private func arguments(_ request: Data) throws -> [String: Any] {
        try XCTUnwrap(try JSONSerialization.jsonObject(with: request) as? [String: Any])
    }

    // MARK: - The tests

    /// overview(): the boards with their firmware and counts, the unknown
    /// counts, and a firmware's title — its version, or its instance where no
    /// version is known.
    func testOverviewReadsBoardsFirmwareCountsAndTheUnknown() async throws {
        let versioned = firmware("fw-versioned", version: "HHCN31WW", counts: counts(0, 1, 2))
        let instanceOnly = firmware("fw-instance", version: nil, instance: "BIOS dump")
        let node = board("board-1", board: "NM-D562", title: "NM-D562", firmware: [versioned, instanceOnly])
        let answer = overviewAnswer(boards: [node], unknown: counts(1, 2, 3))

        let (boards, unknown) = try await client(answer).overview()

        XCTAssertEqual(boards.count, 1)
        let parsed = try XCTUnwrap(boards.first)
        XCTAssertEqual(parsed.id, "board-1")
        XCTAssertEqual(parsed.board, "NM-D562")
        XCTAssertEqual(parsed.title, "NM-D562")
        XCTAssertNil(parsed.model, "a board with no model")
        XCTAssertEqual(parsed.firmware.count, 2)
        XCTAssertEqual(parsed.firmware[0].title, "HHCN31WW", "the version is the title")
        XCTAssertEqual(parsed.firmware[0].counts, CatalogClient.Counts(mechanical: 0, partial: 1, complete: 2))
        XCTAssertEqual(parsed.firmware[1].title, "BIOS dump", "the instance names it where no version is known")
        XCTAssertEqual(unknown, CatalogClient.Counts(mechanical: 1, partial: 2, complete: 3))
        XCTAssertEqual(unknown.total, 6)
    }

    /// Paging: a fake answers two pages — `next`, then null. Every board from
    /// both pages arrives once and in order; the second request carries `after`
    /// equal to the first page's `next`; every request carries `limit`.
    func testPagingReadsEveryPageOnceInTheOrder() async throws {
        let first = overviewAnswer(boards: [board("b1", board: "Board One", title: "Board One", firmware: [])],
                                   unknown: counts(), next: "gen.1")
        let second = overviewAnswer(boards: [board("b2", board: "Board Two", title: "Board Two", firmware: [])],
                                    unknown: counts(), next: nil)
        let fake = FakeCatalog([.page(first), .page(second)])

        let (boards, _) = try await client(fake).overview()

        XCTAssertEqual(boards.map(\.id), ["b1", "b2"], "both boards, once each, in order")
        let requests = await fake.requests()
        XCTAssertEqual(requests.count, 2, "two pages, two requests")
        for request in requests {
            XCTAssertEqual(try arguments(request)["limit"] as? Int, 200, "every request carries limit")
        }
        XCTAssertNil(try arguments(try XCTUnwrap(requests.first))["after"], "the first has no after")
        XCTAssertEqual(try arguments(try XCTUnwrap(requests.last))["after"] as? String, "gen.1",
                       "the second carries the first page's next as after")
    }

    /// An answer that names its own page as the next one ends the read: it
    /// was read for ever, the pages kept in memory.
    func testAPageThatNamesItselfAsTheNextIsAnError() async throws {
        let same = overviewAnswer(boards: [board("b1", board: "Board One", title: "Board One", firmware: [])],
                                  unknown: counts(), next: "gen.1")
        let fake = FakeCatalog([.page(same)])
        do {
            _ = try await client(fake).overview()
            XCTFail("read to an end there is not")
        } catch is CatalogClient.SamePageAgain {}
        let overview = await fake.requests()
        XCTAssertEqual(overview.count, 2, "the second answer names the page it is")

        // Two pages that name each other.
        let other = overviewAnswer(boards: [], unknown: counts(), next: "gen.2")
        let round = FakeCatalog([.page(same), .page(other), .page(same)])
        do {
            _ = try await client(round).overview()
            XCTFail("read to an end there is not")
        } catch is CatalogClient.SamePageAgain {}

        let module = digest("module")
        let modules = FakeCatalog([.page(moduleAnswer(module, links: [], sources: [], next: "gen.1"))])
        do {
            _ = try await client(modules).firmwareIDs(ofModule: module)
            XCTFail("read to an end there is not")
        } catch is CatalogClient.SamePageAgain {}
    }

    /// modules(ofFirmware:) sends `firmware: id`; unknownModules() sends
    /// `unknown: true`. Both read module rows: the three readinesses, kind "EC"
    /// marking isEC, and a null revision reading as nil.
    func testModulesAndUnknownSendTheirArgumentsAndReadRows() async throws {
        let rows = [
            module("Mech", readiness: "mechanical"),
            module("Part", readiness: "partial", revision: 4),
            module("Comp", readiness: "complete"),
            module("ECImage", readiness: "complete", kind: "EC"),
        ]
        let fakeFirmware = FakeCatalog([.page(firmwareAnswer(firmware("fw-1", modules: rows)))])
        let parsed = try await client(fakeFirmware).modules(ofFirmware: "fw-1")
        XCTAssertEqual(parsed.map(\.name), ["Mech", "Part", "Comp", "ECImage"])
        XCTAssertEqual(parsed[0].readiness, .mechanical)
        XCTAssertEqual(parsed[1].readiness, .partial)
        XCTAssertEqual(parsed[2].readiness, .complete)
        XCTAssertEqual(parsed[1].revision, 4)
        XCTAssertTrue(parsed[3].isEC, "kind EC marks isEC")
        XCTAssertFalse(parsed[0].isEC)
        let firmwareRequests = await fakeFirmware.requests()
        let firmwareRequest = try arguments(try XCTUnwrap(firmwareRequests.first))
        XCTAssertEqual(firmwareRequest["firmware"] as? String, "fw-1", "modules(ofFirmware:) sends firmware: id")
        XCTAssertEqual(firmwareRequest["limit"] as? Int, 200)

        let fakeUnknown = FakeCatalog([.page(unknownAnswer([module("Orphan", readiness: "mechanical")]))])
        let unknown = try await client(fakeUnknown).unknownModules()
        XCTAssertEqual(unknown.map(\.name), ["Orphan"])
        XCTAssertNil(unknown[0].revision, "a null revision reads as nil")
        let unknownRequests = await fakeUnknown.requests()
        let unknownRequest = try arguments(try XCTUnwrap(unknownRequests.first))
        XCTAssertEqual(unknownRequest["unknown"] as? Bool, true, "unknownModules() sends unknown: true")
    }

    /// A catalogue_version this build does not read: the call throws
    /// OtherVersion, and serverIsNewer is right both ways.
    func testAnotherCatalogueVersionThrowsOtherVersion() async throws {
        let newer = overviewAnswer(boards: [], unknown: counts(), version: CatalogBook.currentSchema + 1)
        do {
            _ = try await client(newer).overview()
            XCTFail("a newer catalogue version must throw")
        } catch let error as CatalogClient.OtherVersion {
            XCTAssertEqual(error.server, CatalogBook.currentSchema + 1)
            XCTAssertEqual(error.reader, CatalogBook.currentSchema)
            XCTAssertTrue(error.serverIsNewer, "the server writes a newer catalogue")
        }
        let older = overviewAnswer(boards: [], unknown: counts(), version: CatalogBook.currentSchema - 1)
        do {
            _ = try await client(older).overview()
            XCTFail("an older catalogue version must throw")
        } catch let error as CatalogClient.OtherVersion {
            XCTAssertEqual(error.server, CatalogBook.currentSchema - 1)
            XCTAssertEqual(error.reader, CatalogBook.currentSchema)
            XCTAssertFalse(error.serverIsNewer, "the server is not newer")
        }
    }

    /// A module whose `module` is not a SHA-256, or whose readiness is a word
    /// this build does not know: the call throws — it is not silently dropped.
    func testAMalformedModuleOrReadinessThrows() async throws {
        let badHex = unknownAnswer([module("Bad", hex: "not-a-sha-256")])
        do {
            _ = try await client(badHex).unknownModules()
            XCTFail("a module that is not a SHA-256 must throw")
        } catch {
            // it threw: the row was refused, not dropped
        }
        let badReadiness = unknownAnswer([module("Bad", readiness: "almost")])
        do {
            _ = try await client(badReadiness).unknownModules()
            XCTFail("an unknown readiness must throw")
        } catch {
            // it threw
        }
    }

    /// A stale page: the read starts again from its first page, once. Each
    /// board arrives once, from the restarted read only, and the restarted
    /// first request carries no `after`.
    func testAStalePageRestartsTheReadAndEachItemArrivesOnce() async throws {
        let firstPage = overviewAnswer(boards: [board("b1", board: "Board One", title: "Board One", firmware: [])],
                                       unknown: counts(), next: "gen.1")
        let secondPage = overviewAnswer(boards: [board("b2", board: "Board Two", title: "Board Two", firmware: [])],
                                        unknown: counts(), next: nil)
        // First read: page one, then a stale page. The restart reads both again.
        let fake = FakeCatalog([.page(firstPage), .stale, .page(firstPage), .page(secondPage)])

        let (boards, _) = try await client(fake, isStalePage: { $0 is StalePage }).overview()

        XCTAssertEqual(boards.map(\.id), ["b1", "b2"], "each board once, from the restarted read")
        let requests = await fake.requests()
        XCTAssertEqual(requests.count, 4, "two reads of two pages")
        XCTAssertNil(try arguments(try XCTUnwrap(requests.first))["after"])
        XCTAssertEqual(try arguments(try XCTUnwrap(requests[1]))["after"] as? String, "gen.1")
        XCTAssertNil(try arguments(try XCTUnwrap(requests[2]))["after"],
                     "the restarted first request has no after")
        XCTAssertEqual(try arguments(try XCTUnwrap(requests[3]))["after"] as? String, "gen.1")
    }

    /// A stale page twice in a row: the first restart is spent, so the second
    /// stale refusal reaches the caller.
    func testASecondStalePageReachesTheCaller() async throws {
        let firstPage = overviewAnswer(boards: [board("b1", board: "Board One", title: "Board One", firmware: [])],
                                       unknown: counts(), next: "gen.1")
        let fake = FakeCatalog([.page(firstPage), .stale, .page(firstPage), .stale])
        do {
            _ = try await client(fake, isStalePage: { $0 is StalePage }).overview()
            XCTFail("a second stale page must reach the caller")
        } catch is StalePage {
            // it reached the caller
        } catch {
            XCTFail("expected a stale page error, got \(error)")
        }
        let requests = await fake.requests()
        XCTAssertEqual(requests.count, 4, "one restart, then the error — no third read")
    }

    /// With the default `isStalePage`, a stale refusal is not accepted: it
    /// reaches the caller at once, and the read is not started again.
    func testWithoutIsStalePageTheErrorReachesTheCallerAtOnce() async throws {
        let firstPage = overviewAnswer(boards: [board("b1", board: "Board One", title: "Board One", firmware: [])],
                                       unknown: counts(), next: "gen.1")
        let fake = FakeCatalog([.page(firstPage), .stale])
        do {
            _ = try await client(fake).overview()
            XCTFail("the stale refusal must reach the caller")
        } catch is StalePage {
            // it reached the caller at once
        } catch {
            XCTFail("expected a stale page error, got \(error)")
        }
        let requests = await fake.requests()
        XCTAssertEqual(requests.count, 2, "no restart with the default isStalePage")
    }

    /// overview(): a board's devices — the maker and model where the console
    /// was told them, null where it was not — read from the board object.
    func testOverviewReadsTheDevicesOfABoard() async throws {
        let node = board("board-1", board: "NM-D562", title: "NM-D562", firmware: [firmware("fw-1")],
                         devices: [device("dev-1", vendor: "Lenovo", model: "ThinkPad X1"),
                                   device("dev-2")])
        let answer = overviewAnswer(boards: [node], unknown: counts())

        let (boards, _) = try await client(answer).overview()

        let parsed = try XCTUnwrap(boards.first)
        XCTAssertEqual(parsed.devices, [CatalogClient.Device(id: "dev-1", vendor: "Lenovo",
                                                             model: "ThinkPad X1", note: nil),
                                        CatalogClient.Device(id: "dev-2", vendor: nil, model: nil, note: nil)])
    }

    /// A board from a server that does not name its devices: the key is not
    /// there, and the board reads as having no devices rather than throwing.
    func testABoardFromAnOlderServerHasNoDevices() async throws {
        let node = board("board-1", board: "NM-D562", title: "NM-D562", firmware: [], devices: nil)
        let answer = overviewAnswer(boards: [node], unknown: counts())

        let (boards, _) = try await client(answer).overview()

        XCTAssertNil(try XCTUnwrap(boards.first).devices, "an older server says nothing about the devices")
    }

    /// firmwareIDs(ofModule:): the firmware a module stands in, from its
    /// links — a module linked to two firmware names both — and the request
    /// carries the module's hex and the limit.
    func testFirmwareIDsCollectsFromLinks() async throws {
        let m = digest("module-in-two")
        let fake = FakeCatalog([.page(moduleAnswer(m, links: [link("fw-one"), link("fw-two")], sources: []))])

        let ids = try await client(fake).firmwareIDs(ofModule: m)

        XCTAssertEqual(ids, ["fw-one", "fw-two"], "both firmware the module is linked to")
        let requests = await fake.requests()
        let request = try arguments(try XCTUnwrap(requests.first))
        XCTAssertEqual(request["module"] as? String, m.hex, "firmwareIDs sends module: hex")
        XCTAssertEqual(request["limit"] as? Int, 200)
    }

    /// A source names a firmware the module has no link to: the tree lists a
    /// module only under the firmware it is linked to, so the read takes ids
    /// from links alone and that firmware is not in the result.
    func testASourceAloneDoesNotNameAFirmware() async throws {
        let m = digest("module-source-only")
        let answer = moduleAnswer(m, links: [link("fw-linked")], sources: [source("fw-source-only")])

        let ids = try await client(answer).firmwareIDs(ofModule: m)

        XCTAssertEqual(ids, ["fw-linked"], "the source's firmware, with no link to it, is not read")
    }

    /// firmwareIDs(ofModule:) pages: the first page's `next` "gen.1", the
    /// second null. The firmware of both pages arrives once each; the second
    /// request carries `after` "gen.1"; every request carries `limit`.
    func testFirmwareIDSPagesWithAfter() async throws {
        let m = digest("module-paged")
        let first = moduleAnswer(m, links: [link("fw-1")], sources: [], next: "gen.1")
        let second = moduleAnswer(m, links: [link("fw-2")], sources: [], next: nil)
        let fake = FakeCatalog([.page(first), .page(second)])

        let ids = try await client(fake).firmwareIDs(ofModule: m)

        XCTAssertEqual(ids, ["fw-1", "fw-2"], "both pages' firmware, once each")
        let requests = await fake.requests()
        XCTAssertEqual(requests.count, 2, "two pages, two requests")
        for request in requests {
            XCTAssertEqual(try arguments(request)["limit"] as? Int, 200, "every request carries limit")
        }
        XCTAssertNil(try arguments(try XCTUnwrap(requests.first))["after"], "the first has no after")
        XCTAssertEqual(try arguments(try XCTUnwrap(requests.last))["after"] as? String, "gen.1",
                       "the second carries the first page's next as after")
    }

    /// A module no board holds yet: no links, no sources — an empty set, not
    /// an error, and the request still carries the module's hex.
    func testAModuleNoBoardHoldsHasNoFirmwareIDs() async throws {
        let m = digest("module-unheld")
        let fake = FakeCatalog([.page(moduleAnswer(m, links: [], sources: []))])

        let ids = try await client(fake).firmwareIDs(ofModule: m)

        XCTAssertTrue(ids.isEmpty, "a module no board holds stands in no firmware")
        let requests = await fake.requests()
        let request = try arguments(try XCTUnwrap(requests.first))
        XCTAssertEqual(request["module"] as? String, m.hex)
        XCTAssertEqual(request["limit"] as? Int, 200)
    }

    /// firmwareIDs(ofModule:) checks the catalogue version like the other
    /// reads: a version this build does not read throws OtherVersion.
    func testFirmwareIDsOfAnotherCatalogueVersionThrows() async throws {
        let m = digest("module-other-version")
        let newer = moduleAnswer(m, links: [], sources: [], version: CatalogBook.currentSchema + 1)
        do {
            _ = try await client(newer).firmwareIDs(ofModule: m)
            XCTFail("a newer catalogue version must throw")
        } catch let error as CatalogClient.OtherVersion {
            XCTAssertEqual(error.server, CatalogBook.currentSchema + 1)
            XCTAssertEqual(error.reader, CatalogBook.currentSchema)
            XCTAssertTrue(error.serverIsNewer, "the server writes a newer catalogue")
        }
    }

    /// A stale page in a firmwareIDs read: the read starts again from its
    /// first page, once. Each firmware arrives once, from the restarted read
    /// only, and the restarted first request carries no `after`.
    func testAFirmwareIDsStalePageRestartsTheRead() async throws {
        let m = digest("module-stale")
        let firstPage = moduleAnswer(m, links: [link("fw-1")], sources: [], next: "gen.1")
        let secondPage = moduleAnswer(m, links: [link("fw-2")], sources: [], next: nil)
        // First read: page one, then a stale page. The restart reads both again.
        let fake = FakeCatalog([.page(firstPage), .stale, .page(firstPage), .page(secondPage)])

        let ids = try await client(fake, isStalePage: { $0 is StalePage }).firmwareIDs(ofModule: m)

        XCTAssertEqual(ids, ["fw-1", "fw-2"], "each firmware once, from the restarted read")
        let requests = await fake.requests()
        XCTAssertEqual(requests.count, 4, "two reads of two pages")
        // Guarded so a short list reports the count failure above, not a trap here.
        if requests.count == 4 {
            XCTAssertNil(try arguments(requests[2])["after"],
                         "the restarted first request has no after")
            XCTAssertEqual(try arguments(requests[3])["after"] as? String, "gen.1")
        }
    }
}