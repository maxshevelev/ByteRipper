import AppKit
import ByteRipperCore
import KeyBindings
import Localization
import PartCodec

/// Update in Parent: a part's bytes back into the document they came from, in
/// any tab that shows the part (`Design/UEFI/UPDATE_IN_PARENT.md` §3).
extension SurfaceHost {
    /// Puts `pane`'s bytes back into the document they came out of, as one
    /// undo step there named after the tab. The parent becomes dirty; nothing
    /// is written to disk. What cannot be put back is said, and nothing moves.
    ///
    /// The tab's codec says what goes back (`PartCodec.encode`): the same
    /// bytes, the bytes encoded again, a body compressed again and the image
    /// laid out around it. A quick codec is written on the spot; a slow one
    /// works off the main actor behind a sheet, and the task is handed back for
    /// whoever has to wait on it.
    ///
    /// A refusal that is the codec's caution (`PartRefusal.override`) offers
    /// to go on; chosen, the update runs again with `overrides` holding it.
    @discardableResult
    func performUpdateInParent(of pane: PaneViewModel, overrides: Set<String> = []) -> Task<Void, Never>? {
        guard let origin = pane.origin, origin.hasChanges(in: pane) else { return nil }
        let stepName = Self.updateStepName(of: pane)
        switch origin.planUpdate(from: pane) {
        case .refused(let refusal):
            presentAlert(title: refusal.title.text, message: refusal.message.text, outcome: .problem)
            return nil

        case .encode(let codec, let bytes, let confirm):
            guard let parent = origin.parent, let document = parent.document,
                  let content = try? DocumentPartReader(document: document)
            else { return nil }
            if confirm, !confirmOverwritingChangedSource(of: origin) { return nil }
            let partParent = PartParent(content: content, source: origin.sourceRange,
                                        name: origin.parentName, partName: origin.partName, overrides: overrides)
            let retry: @MainActor (String) -> Void = { [weak self, weak pane] token in
                guard let self, let pane else { return }
                self.performUpdateInParent(of: pane, overrides: overrides.union([token]))
            }

            guard !codec.isImmediate else {
                do {
                    let update = try codec.encode(bytes, into: partParent)
                    finishUpdate(update, from: pane, into: parent, for: origin, content: content,
                                 tabBytes: bytes, named: stepName, on: nil)
                } catch {
                    presentRefusal(error, of: origin, on: nil, retry: retry)
                }
                return nil
            }

            let generation = parent.contentGeneration
            let handle = UpdateHandle()
            let operation = beginUpdateOperation(in: parent, for: origin, handle: handle)
            let progressing = PartParent(content: content, source: origin.sourceRange,
                                         name: origin.parentName, partName: origin.partName,
                                         overrides: overrides) { phase, fraction in
                if let phase { operation.rename(phase) }
                if let fraction { operation.report(fraction) }
            }
            let task = Task { [weak self] in
                let result = await Task.detached(priority: .userInitiated) {
                    Result { try codec.encode(bytes, into: progressing) }
                }.value
                operation.finish()
                // Abandoned from the sheet: nothing was written, and nothing
                // will be.
                guard let self, !Task.isCancelled else { return }
                // Said on the parent's window — the tab the update landed in,
                // brought to the front for it — and as a sheet, so its panels
                // rebuild while the message is up.
                let sheetWindow = (self.hostShowing(parent) ?? self).view.window
                switch result {
                case .failure(let error):
                    self.presentRefusal(error, of: origin, on: sheetWindow, retry: retry)
                case .success(let update):
                    // Worked out over the bytes as they were when asked.
                    guard parent.contentGeneration == generation, parent.document === document else {
                        self.presentSheetAlert(
                            title: L("“%1$@” changed", origin.parentName),
                            message: L("It changed while the update was being worked out. Nothing was written."),
                            on: sheetWindow,
                            outcome: .problem
                        )
                        return
                    }
                    self.finishUpdate(update, from: pane, into: parent, for: origin, content: content,
                                      tabBytes: bytes, named: stepName, on: sheetWindow)
                }
            }
            handle.task = task
            return task
        }
    }

    /// Writes an update the codec worked out, shows where it landed and says
    /// so — with what the codec had to say about it, and how to take it back.
    private func finishUpdate(
        _ update: PartUpdate, from pane: PaneViewModel, into parent: PaneViewModel,
        for origin: DocumentOrigin, content: any PartReader, tabBytes: [UInt8],
        named stepName: String, on window: NSWindow?
    ) {
        do {
            guard try landUpdate(update, into: parent, for: origin, content: content,
                                 tabBytes: tabBytes, named: stepName) else { return }
        } catch {
            presentFileError(L("Could not update “%1$@”.", origin.parentName), error,
                             url: parent.document?.url)
            return
        }
        revealUpdateDestination(from: pane, to: parent)
        presentSheetAlert(
            title: L("Updated “%1$@”", origin.parentName),
            message: (update.notes.map(\.text) + [Self.undoLine(for: origin)]).joined(separator: "\n\n"),
            on: window ?? (hostShowing(parent) ?? self).view.window,
            outcome: .success)
    }

    /// Writes an update the codec worked out into the parent. False when the
    /// parent's bytes could not be read to work out what the source becomes;
    /// throws when the write itself fails, with the link as it was.
    private func landUpdate(
        _ update: PartUpdate, into parent: PaneViewModel, for origin: DocumentOrigin,
        content: any PartReader, tabBytes: [UInt8], named stepName: String
    ) throws -> Bool {
        // What the source will be once the run is written: the parent as it is,
        // with the run laid over it. The file never changes length.
        guard var source = try? content.read(update.source) else { return false }
        let run = update.offset..<(update.offset + UInt64(update.bytes.count))
        let overlap = max(run.lowerBound, update.source.lowerBound)..<min(run.upperBound, update.source.upperBound)
        if !overlap.isEmpty {
            source.replaceSubrange(
                Int(overlap.lowerBound - update.source.lowerBound)..<Int(overlap.upperBound - update.source.lowerBound),
                with: update.bytes[Int(overlap.lowerBound - run.lowerBound)..<Int(overlap.upperBound - run.lowerBound)])
        }
        try writeUpdate(update.bytes, at: update.offset, into: parent, for: origin,
                        tabBytes: tabBytes, sourceBytes: source, sourceRange: update.source, named: stepName)
        return true
    }

    /// Update in Parent with no questions and no dialogs: what the menu command
    /// does, the answers handed back instead of shown. `overwritingChangedSource`
    /// is the answer to the one question the command asks. The parent's tab is
    /// brought forward to show where the bytes landed, as the command does.
    ///
    /// `updatingAnyway` is the answer to the codec's caution, when it has one
    /// (`PartRefusal.override`): the update goes on past it, as Update Anyway
    /// does. Without it the caution comes back as a refusal that offers it.
    func updateInParentQuietly(of pane: PaneViewModel,
                               overwritingChangedSource: Bool,
                               updatingAnyway: Bool = false) async -> QuietUpdateOutcome {
        guard let origin = pane.origin, origin.hasChanges(in: pane) else { return .unchanged }
        switch origin.planUpdate(from: pane) {
        case .refused(let refusal):
            return .refused(refusal)
        case .encode(let codec, let bytes, let confirm):
            guard let parent = origin.parent, let document = parent.document,
                  let content = try? DocumentPartReader(document: document) else {
                return .refused(PartRefusal(
                    title: L("The parent is closed"),
                    message: L("“%1$@” is no longer open, so there is nothing to put “%2$@” back into.",
                               origin.parentName, origin.partName)))
            }
            if confirm, !overwritingChangedSource { return .sourceChanged }
            let generation = parent.contentGeneration
            var overrides: Set<String> = []
            var result: Result<PartUpdate, Error>
            repeat {
                let partParent = PartParent(content: content, source: origin.sourceRange,
                                            name: origin.parentName, partName: origin.partName,
                                            overrides: overrides)
                if codec.isImmediate {
                    result = Result { try codec.encode(bytes, into: partParent) }
                } else {
                    result = await Task.detached(priority: .userInitiated) {
                        Result { try codec.encode(bytes, into: partParent) }
                    }.value
                }
                // Each caution the codec raises is gone past once, as Update
                // Anyway goes past it; one it raises again is its refusal.
                guard updatingAnyway, case .failure(let error) = result,
                      let token = (error as? PartRefusal)?.override?.token, !overrides.contains(token)
                else { break }
                overrides.insert(token)
            } while true
            switch result {
            case .failure(let error):
                return .refused(error as? PartRefusal ?? PartRefusal(
                    title: L("“%1$@” cannot be put back", origin.partName), message: .verbatim("\(error)")))
            case .success(let update):
                // Worked out over the bytes as they were when asked.
                guard parent.contentGeneration == generation, parent.document === document else {
                    return .parentChanged
                }
                do {
                    guard try landUpdate(update, into: parent, for: origin, content: content, tabBytes: bytes,
                                         named: Self.updateStepName(of: pane)) else {
                        return .writeFailed(L("The tab could not be read"))
                    }
                } catch {
                    return .writeFailed(error.localizedDescription)
                }
                revealUpdateDestination(from: pane, to: parent)
                return .updated(update)
            }
        }
    }

    /// What the parent's Edit menu offers to undo after an update: in the
    /// app's language even when an agent asked for the update in English.
    static func updateStepName(of pane: PaneViewModel) -> String {
        L("Update from %1$@", in: Localization.appLanguage, pane.status.fileName)
    }

    /// Why a part did not go back, in the codec's words — and, when it is the
    /// codec's caution rather than an impossibility, the choice to go on,
    /// which `retry` makes with the override's token.
    private func presentRefusal(_ error: Error, of origin: DocumentOrigin, on window: NSWindow?,
                                retry: @escaping @MainActor (String) -> Void = { _ in }) {
        let refusal = error as? PartRefusal
        if let refusal, let override = refusal.override {
            lastAlert = AlertRecord(title: refusal.title.text, message: refusal.message.text, outcome: .problem)
            let alert = NSAlert()
            alert.messageText = refusal.title.text
            alert.informativeText = refusal.message.text
            alert.alertStyle = .warning
            alert.icon = AlertOutcome.problem.icon
            alert.addButton(withTitle: L("Cancel"))
            alert.addButton(withTitle: override.button.text)
            // Going on is the risk, so it is not the default.
            alert.buttons[1].hasDestructiveAction = true
            let answer: (NSApplication.ModalResponse) -> Void = { response in
                guard response == .alertSecondButtonReturn else { return }
                MainActor.assumeIsolated { retry(override.token) }
            }
            if let updateConfirm {
                answer(updateConfirm(alert))
            } else if !MainViewController.isRunningTests, let window = window ?? view.window {
                alert.beginSheetModal(for: window, completionHandler: answer)
            } else {
                // Cancel in tests.
                answer(MainViewController.presentModal(alert, defaultInTest: .alertFirstButtonReturn))
            }
            return
        }
        presentSheetAlert(title: refusal?.title.text ?? L("“%1$@” cannot be put back", origin.partName),
                          message: refusal?.message.text ?? "\(error)", on: window ?? view.window,
                          outcome: .problem)
    }

    /// What an update says last: where it can be taken back. The update is one
    /// undo step in the parent, not in the tab it was made in.
    private static func undoLine(for origin: DocumentOrigin) -> String {
        L("%1$@ in “%2$@” takes it back.", KeyboardShortcuts.gesture(for: MenuCommandID.undo), origin.parentName)
    }

    /// Where an update is seen while it is worked out: the parent's tab comes
    /// to the front — the change lands there — and a sheet on its window says
    /// what is being done, how far it has got, with a Cancel that abandons it
    /// (`BlockingOperationSheet`). The sheet is modal to that window: the plan
    /// is worked out over the parent's bytes as they were when asked, and an
    /// edit made meanwhile would only be thrown away with it. Nothing is written
    /// until the plan is done, so abandoning costs nothing.
    private func beginUpdateOperation(
        in parent: PaneViewModel, for origin: DocumentOrigin, handle: UpdateHandle
    ) -> BackgroundOperation {
        let owner: any SurfaceHost = hostShowing(parent) ?? self
        owner.view.window?.makeKeyAndOrderFront(nil)
        let operation = BackgroundOperation(
            name: L("Getting ready")
        ) { [handle] in
            handle.task?.cancel()
            // The plan cannot be stopped halfway, but its result is thrown
            // away, so the sheet goes now rather than when it finishes.
            handle.operation?.finish()
        }
        handle.operation = operation
        BlockingOperationSheet.present(
            operation, title: L("Updating “%1$@” from “%2$@”", origin.parentName, origin.partName), from: owner)
        return operation
    }

    /// Writes an update into the parent as one undo step, with the link moved
    /// on first — so the change notice the write posts finds the link intact
    /// and nothing left to put back — and moved back if the write fails.
    private func writeUpdate(
        _ bytes: [UInt8], at offset: UInt64, into parent: PaneViewModel, for origin: DocumentOrigin,
        tabBytes: [UInt8], sourceBytes: [UInt8], sourceRange: Range<UInt64>, named name: String
    ) throws {
        let snapshot = origin.adopt(tabBytes: tabBytes, sourceBytes: sourceBytes, sourceRange: sourceRange)
        guard !bytes.isEmpty else { return }
        do {
            try parent.applyToolWrites([(offset: offset, bytes: bytes)], named: name)
        } catch {
            origin.restore(snapshot)
            throw error
        }
    }

    /// The source changed in the parent after the tab was opened: overwriting
    /// those changes is the reader's call.
    private func confirmOverwritingChangedSource(of origin: DocumentOrigin) -> Bool {
        let alert = NSAlert()
        alert.messageText = L("“%1$@” has changed in %2$@", origin.partName, origin.parentName)
        alert.informativeText = L("Its bytes there are no longer the ones this part was opened from. Updating overwrites those changes with this part's bytes.")
        alert.addButton(withTitle: L("Overwrite"))
        alert.addButton(withTitle: L("Cancel"))
        if let updateConfirm {
            return updateConfirm(alert) == .alertFirstButtonReturn
        }
        // Cancel in tests.
        return MainViewController.presentModal(alert, defaultInTest: .alertSecondButtonReturn)
            == .alertFirstButtonReturn
    }
}

/// What Update in Parent came to, for a caller that asks no questions and
/// shows no dialogs — the agent: every case the menu command answers with
/// an alert is a value here.
enum QuietUpdateOutcome {
    /// The part holds nothing the parent has not got back.
    case unchanged
    /// It cannot go back: the parent is closed or read-only, or the codec
    /// refused — in the codec's words, put into words by the caller.
    case refused(PartRefusal)
    /// The source changed in the parent since the part was opened; going
    /// back would overwrite that, and it was not allowed to.
    case sourceChanged
    /// The parent changed while the update was worked out; nothing was written.
    case parentChanged
    /// The write itself failed; nothing was written.
    case writeFailed(String)
    case updated(PartUpdate)
}

/// What the (×) of an update reaches the update through.
private final class UpdateHandle {
    var task: Task<Void, Never>?
    weak var operation: BackgroundOperation?
}
