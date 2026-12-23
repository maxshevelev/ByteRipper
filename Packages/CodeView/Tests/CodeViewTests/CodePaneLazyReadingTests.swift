import AppKit
import XCTest
import CodeAnalysis
import Find
@testable import CodeView

/// A pane opened on a cut artifact's index reads a function's code when it is
/// shown, and the rest only for what needs all of it.
@MainActor
final class CodePaneLazyReadingTests: XCTestCase {
    private func json(_ entry: String, _ name: String, code: Bool) -> String {
        let c = "void \(name)(void) { }"
        let body = code
            ? "\"c\":\"\(c)\",\"instructions\":[{\"address\":\"\(entry)\",\"bytes\":\"C3\",\"mnemonic\":\"RET\",\"text\":\"RET\"}]"
            : "\"fingerprint\":\"\(CodeArtifact.fingerprint(name: name, signature: nil, c: c))\""
        return "{\"entry\":\"\(entry)\",\"name\":\"\(name)\",\"size\":1,\(body)}"
    }

    private func artifact(code: Bool, symbols: String = "[]") throws -> CodeArtifact {
        try JSONDecoder().decode(CodeArtifact.self, from: Data("""
        {"script_version":9,"program":{"image_base":"0x0"},"symbols":\(symbols),"functions":[\(json("0x220", "Alpha", code: code)),\(json("0x330", "Beta", code: code))]}
        """.utf8))
    }

    private func manifest() -> AnalysisManifest {
        AnalysisManifest(
            module: ModuleIdentity(sha256: SHA256Digest(data: Data([1])), size: 16, name: "M", kind: "TE",
                                   language: "x86:LE:32:default", imageBase: "0x0"),
            recipe: AnalysisRecipe(id: "code", exporter: 2, ghidra: "12.1.2", script: "ExportCode.java"),
            artifact: AnalysisArtifact(sha256: SHA256Digest(data: Data([2])), size: 1,
                                       mediaType: "application/json"),
            analyzedAt: "2026-11-03T00:00:00+00:00",
            stats: AnalysisStats(functions: 2, instructions: 2))
    }

    /// Every call of the loader, and its answer.
    @MainActor private final class Loader {
        var asked: [Set<CodeAddress>?] = []
        var failing = false
    }

    private func pane(_ loader: Loader) throws -> CodePaneView {
        let view = CodePaneView(manifest: manifest(), artifact: try artifact(code: false),
                                moduleBytes: Data(repeating: 0, count: 0x400), hexView: NSView())
        let whole = try artifact(code: true)
        view.onLoadFunctions = { [loader] entries in
            loader.asked.append(entries)
            if loader.failing { return nil }
            return whole.functions.filter { entries?.contains($0.entry) ?? true }
        }
        return view
    }

    private func settle() async {
        for _ in 0..<20 { await Task.yield() }
        RunLoop.main.run(until: Date().addingTimeInterval(0.01))
    }

    private func code(in view: NSView) -> String {
        if let text = view as? CodeTextView { return text.string }
        return view.subviews.lazy.map(code(in:)).first { !$0.isEmpty } ?? ""
    }

    func testTheFunctionOnScreenIsReadAloneAndDrawn() async throws {
        let loader = Loader()
        let view = try pane(loader)
        XCTAssertFalse(code(in: view).contains("void Alpha"))
        await settle()
        XCTAssertEqual(loader.asked, [[CodeAddress(0x220)]])
        XCTAssertTrue(code(in: view).contains("void Alpha(void)"))
        XCTAssertEqual(view.currentModelForTest.pendingFunctions, [1], "the other one is left unread")
        XCTAssertNotNil(view.currentModelForTest.line(at: CodeAddress(0x220)))
    }

    /// A read begun for the reading before lets its answer go when the pane
    /// has taken another reading meanwhile: the old artifact's functions are
    /// not the new one's.
    func testAReadForTheReadingBeforeIsLetGo() async throws {
        let loader = Loader()
        let view = try pane(loader)
        let later = try JSONDecoder().decode(CodeArtifact.self, from: Data("""
        {"script_version":9,"program":{"image_base":"0x0"},"functions":[\(json("0x220", "Gamma", code: true)),\(json("0x330", "Beta", code: true))]}
        """.utf8))
        view.adoptReading(manifest: manifest(), model: CodeModel(artifact: later, moduleBytes: nil))
        await settle()
        XCTAssertEqual(loader.asked, [[CodeAddress(0x220)]], "the read was asked for before")
        XCTAssertEqual(view.currentModelForTest.functions.map(\.name), ["Gamma", "Beta"])
        XCTAssertTrue(code(in: view).contains("void Gamma(void)"))
        XCTAssertFalse(code(in: view).contains("void Alpha"), "the old answer is not drawn")
    }

    /// The loader is the reading's: a new reading's function is never asked of
    /// the artifact before, which may have another function at that entry.
    func testANewReadingDoesNotAskTheLoaderOfTheOneBefore() async throws {
        let loader = Loader()
        let view = try pane(loader)
        await settle()
        func later(code: Bool) throws -> CodeArtifact {
            try JSONDecoder().decode(CodeArtifact.self, from: Data("""
            {"script_version":9,"program":{"image_base":"0x0"},"functions":[\(json("0x220", "Gamma", code: code))]}
            """.utf8))
        }
        view.adoptReading(manifest: manifest(), model: CodeModel(artifact: try later(code: false), moduleBytes: nil))
        view.selectFunction(at: 0)
        await settle()
        XCTAssertEqual(loader.asked.count, 1, "only the reading before was read from it")
        XCTAssertFalse(code(in: view).contains("void Alpha"), "the old artifact's code is not the new one's")
        let whole = try later(code: true)
        view.onLoadFunctions = { _ in whole.functions }
        await settle()
        XCTAssertEqual(view.currentModelForTest.functions.map(\.name), ["Gamma"])
        XCTAssertTrue(code(in: view).contains("void Gamma(void)"))
    }

    /// Whoever waits for a function's code is answered when a new reading takes
    /// the pane first: the read it waited for is let go.
    func testAWaitForCodeEndsWhenANewReadingArrives() async throws {
        let view = try pane(Loader())
        await settle()
        var held: CheckedContinuation<Void, Never>?
        view.onLoadFunctions = { _ in
            await withCheckedContinuation { held = $0 }
            return nil
        }
        var answered = false
        let waiting = Task { @MainActor in
            await view.readCode(at: CodeLocation(function: CodeAddress(0x330), address: nil))
            answered = true
        }
        await settle()
        XCTAssertNotNil(held, "the read is under way")
        XCTAssertFalse(answered)
        view.adoptReading(manifest: manifest(), model: CodeModel(artifact: try artifact(code: true), moduleBytes: nil))
        await settle()
        XCTAssertTrue(answered)
        held?.resume()
        await settle()
        waiting.cancel()
    }

    /// What was not read says so, and is asked for again when the reader returns.
    func testAFailedReadSaysSoAndTriesAgainOnReturn() async throws {
        let loader = Loader()
        loader.failing = true
        let view = try pane(loader)
        await settle()
        XCTAssertTrue(code(in: view).contains("has not been read"))
        XCTAssertEqual(loader.asked.count, 1, "no asking over and over")

        loader.failing = false
        view.follow(.function(1))
        await settle()
        XCTAssertTrue(code(in: view).contains("void Beta(void)"))
        view.follow(.function(0))
        await settle()
        XCTAssertTrue(code(in: view).contains("void Alpha(void)"))
        XCTAssertTrue(view.currentModelForTest.pendingFunctions.isEmpty)
    }

    /// A function opened before its code is read is flashed once the code is
    /// in: its name in the signature, not nothing.
    func testAFunctionOpenedUnreadIsFlashedOnceRead() async throws {
        let loader = Loader()
        let view = try pane(loader)
        view.frame = NSRect(x: 0, y: 0, width: 640, height: 360)
        view.layoutSubtreeIfNeeded()
        await settle()
        view.restore(function: 0, instruction: nil, showsC: true)
        view.follow(.function(1))
        XCTAssertNil(view.lastFlash, "nothing to flash before the code is in")
        await settle()
        let text = code(in: view) as NSString
        XCTAssertEqual(view.lastFlash, .c(text.range(of: "Beta")))
    }

    /// A usage in a function not read yet is selected once the code is in;
    /// a row opened meanwhile takes its place.
    func testAUsageInAnUnreadFunctionIsSelectedOnceRead() async throws {
        let loader = Loader()
        let view = try pane(loader)
        view.frame = NSRect(x: 0, y: 0, width: 640, height: 360)
        view.layoutSubtreeIfNeeded()
        await settle()
        view.restore(function: 0, instruction: nil, showsC: true)
        let c = "void Beta(void) { }" as NSString
        let word = c.range(of: "Beta")
        let hit = TextSearchHit(range: UInt64(word.location)..<UInt64(NSMaxRange(word)), line: 0,
                                lineText: c as String, rangeInLine: word.location..<NSMaxRange(word))
        view.openSearchHit(.function(1), hit: hit)
        await settle()
        let text = view.cTextViewForTests
        XCTAssertEqual((text.string as NSString).substring(with: text.selectedRange()), "Beta")

        // Unread again, and another row opened before the code comes.
        view.adoptReading(manifest: manifest(), model: CodeModel(artifact: try artifact(code: false), moduleBytes: nil))
        view.openSearchHit(.function(1), hit: hit)
        view.openSearchHit(.function(0), hit: nil)
        view.openSearchHit(.description, hit: nil)
        view.openSearchHit(.function(0), hit: nil)
        await settle()
        XCTAssertEqual(view.state.function, 0)
        XCTAssertEqual(text.selectedRange().length, 0, "the earlier row is not marked over the later one")
    }

    /// The line a function was left at outlives the wait for its code: the
    /// words shown meanwhile have no line 0 to overwrite it with.
    func testALineKeptSurvivesTheWaitForTheCode() async throws {
        let loader = Loader()
        let view = try pane(loader)
        view.restoreTopLines(["0x220": 20])
        XCTAssertEqual(view.topLinePositions["0x220"], 20)
        await settle()
        XCTAssertTrue(code(in: view).contains("void Alpha(void)"))
    }

    /// A global's popover says what the global is from the artifact alone:
    /// its usages are the index's, behind Show Usages, so no function's code
    /// is read before it opens.
    func testAGlobalsPopoverOpensWithoutReadingEveryFunction() async throws {
        let loader = Loader()
        let whole = try artifact(code: true)
        let cut = try artifact(code: false, symbols:
            #"[{"address":"0x380","name":"gState","type":"UINT8","source":"USER_DEFINED"}]"#)
        let view = CodePaneView(manifest: manifest(), artifact: cut,
                                moduleBytes: Data(repeating: 0, count: 0x400), hexView: NSView())
        view.onLoadFunctions = { [loader] entries in
            loader.asked.append(entries)
            return whole.functions.filter { entries?.contains($0.entry) ?? true }
        }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 480),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = view
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        await settle()
        let asked = loader.asked
        let explained = try XCTUnwrap(view.currentModelForTest.explanation(ofGlobal: CodeAddress(0x380)))
        view.showExplanation(explained, relativeTo: NSRect(x: 10, y: 10, width: 10, height: 10), of: view)
        await settle()
        XCTAssertEqual(loader.asked, asked, "no function was read for the popover")
        XCTAssertEqual(view.currentModelForTest.pendingFunctions, [1])
    }

    /// A whole artifact asks for nothing.
    func testAWholeArtifactIsNeverRead() async throws {
        let loader = Loader()
        let view = CodePaneView(manifest: manifest(), artifact: try artifact(code: true),
                                moduleBytes: Data(repeating: 0, count: 0x400), hexView: NSView())
        view.onLoadFunctions = { [loader] entries in
            loader.asked.append(entries)
            return nil
        }
        await settle()
        XCTAssertTrue(loader.asked.isEmpty)
    }

    /// The Search tab reads every function's code before it searches: a
    /// function not read yet is searched too (#41).
    func testTheSearchTabReadsEveryFunctionFirst() async throws {
        let loader = Loader()
        let view = try pane(loader)
        await settle()
        view.searchAllFunctions(TextQuery(text: "void"))
        for _ in 0..<400 where view.isSearchingAllForTests || view.searchResultsForTests.isEmpty {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertTrue(loader.asked.contains { $0 == nil || $0 == [CodeAddress(0x330)] }, "\(loader.asked)")
        XCTAssertEqual(view.searchResultsForTests.map(\.function), ["Alpha", "Beta"])
    }

    /// A selection made in one function's C is not carried to the next —
    /// one whose code arrives only after it is shown, or one Back and
    /// Forward return to.
    func testASelectionIsNotCarriedToAnotherFunction() async throws {
        let loader = Loader()
        let view = try pane(loader)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 480),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = view
        view.layoutSubtreeIfNeeded()
        view.restore(function: 0, instruction: nil, showsC: true)
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        await settle()
        let text = view.cTextViewForTests
        XCTAssertTrue(text.string.contains("void Alpha"))
        window.makeFirstResponder(text)
        text.setSelectedRange(NSRange(location: 5, length: 5))
        view.follow(.function(1))
        XCTAssertEqual(text.selectedRange().length, 0, "while reading")
        await settle()
        XCTAssertTrue(text.string.contains("void Beta"))
        XCTAssertEqual(text.selectedRange().length, 0, "after the read: \(text.selectedRange())")
        // Back and Forward arrive at a function too: a selection made by
        // hand is not put back.
        text.setSelectedRange(NSRange(location: 5, length: 4))
        view.goBack()
        await settle()
        XCTAssertTrue(text.string.contains("void Alpha"))
        XCTAssertEqual(text.selectedRange().length, 0, "back: \(text.selectedRange())")
        view.goForward()
        await settle()
        XCTAssertTrue(text.string.contains("void Beta"))
        XCTAssertEqual(text.selectedRange().length, 0, "forward: \(text.selectedRange())")
    }
}
