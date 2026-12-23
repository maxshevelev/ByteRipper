import AppKit

/// The one way the app asks a question that blocks, whichever tab or window
/// asks it: a test has nobody to click.
@MainActor enum AppModal {
    /// True when the app runs inside the XCTest runner (a test host). A modal
    /// alert has no human to click it there, so every blocking prompt must
    /// short-circuit to a conservative default — otherwise a stray prompt (the
    /// file-changed Reload/Keep alert, an error) hangs the test suite forever.
    nonisolated static var isRunningTests: Bool {
        let environment = ProcessInfo.processInfo.environment
        return environment["XCTestConfigurationFilePath"] != nil
            || environment["XCTestBundlePath"] != nil
    }

    /// Answers alerts in place of the user, so a test can choose a specific
    /// button rather than living with the call site's default — needed wherever
    /// the buttons do three different things and each has to be covered.
    ///
    /// Consulted only under test, so it can never intercept a real alert.
    static var responder: ((NSAlert) -> NSApplication.ModalResponse)?

    /// Presents `alert` modally, or returns `defaultInTest` immediately when
    /// running under XCTest. Callers pick a response that leaves the document
    /// untouched (Cancel / Keep Current Contents) so a stray alert can never
    /// discard edits or reload a file mid-test. Exposed (internal) so a test
    /// can pin the suppression contract.
    @discardableResult
    static func present(_ alert: NSAlert, defaultInTest: NSApplication.ModalResponse) -> NSApplication.ModalResponse {
        guard !isRunningTests else { return responder?(alert) ?? defaultInTest }
        return alert.runModal()
    }
}
