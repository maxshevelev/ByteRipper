import CodeAnalysis
import Foundation

/// Follows the analysis store for one tab, once it has shown code: the tab's
/// own code screen and its dock's panels are drawn again when their analysis
/// is published again.
@MainActor final class CodeStoreFollower {
    private weak var dock: FragmentPanels?
    private var watcher: CodeStoreWatcher?
    private var rootObserver: NSObjectProtocol?
    private var translationsObserver: NSObjectProtocol?
    /// How many times the store was looked through for what is shown: only the
    /// last look redraws.
    private var scans = 0

    init(dock: FragmentPanels) { self.dock = dock }

    deinit {
        if let translationsObserver { NotificationCenter.default.removeObserver(translationsObserver) }
        if let rootObserver { NotificationCenter.default.removeObserver(rootObserver) }
    }

    /// Starts following the store, once per tab, when the tab first shows
    /// code. The watcher is the same FSEvents stream the UEFI tree's badges
    /// follow; it costs nothing while nothing is written.
    func follow() {
        guard watcher == nil else { return }
        if translationsObserver == nil {
            translationsObserver = NotificationCenter.default.addObserver(
                forName: CodeAnalysisLocation.translationsMayHaveChanged, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.dock?.tab?.reloadTranslations() }
            }
        }
        watcher = CodeStoreWatcher(root: CodeAnalysisStore.root) { [weak self] in
            MainActor.assumeIsolated { self?.changed() }
        }
        // The analyses moved — to a server's mirror, or back to this Mac:
        // follow the new folder, and read what it holds.
        rootObserver = NotificationCenter.default.addObserver(
            forName: CodeAnalysisPaths.rootDidChange, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.watcher?.stop()
                self.watcher = nil
                if let observer = self.rootObserver {
                    NotificationCenter.default.removeObserver(observer)
                }
                self.rootObserver = nil
                self.follow()
                self.changed()
            }
        }
    }

    /// The store changed: every code screen and panel of this tab whose
    /// analysis now names another artifact or reading — a review published
    /// again, a re-run that replaced it — is drawn from it, where the reader
    /// was. A screen whose analysis is unchanged, or gone, stays as it is.
    func changed() {
        var shown: [(pane: PaneViewModel?, panel: FragmentDock.PanelID?, manifest: AnalysisManifest)] = []
        if let own = dock?.tab?.ownCodeScreen {
            shown.append((own.pane, nil, own.manifest))
        }
        for (id, manifest) in dock?.codeManifests ?? [] {
            shown.append((nil, id, manifest))
        }
        guard !shown.isEmpty else { return }
        let root = CodeAnalysisStore.root
        let manifests = shown.map(\.manifest)
        scans += 1
        let scan = scans
        Task { @MainActor [weak self] in
            let stored = await StoreReading.run {
                () -> [AnalysisKey: AnalysisManifest] in
                guard let store = try? ContentStore(root: root, create: false) else { return [:] }
                let index = CodeAnalysisIndex(manifests: store.usableAnalyses())
                var found: [AnalysisKey: AnalysisManifest] = [:]
                for shown in manifests {
                    guard let key = shown.key else { continue }
                    // The reading is followed, not the recipe: a publish
                    // through a newer exporter puts the next revision under
                    // another recipe and leaves this one where it was.
                    let current = (try? store.analysis(module: key.module, recipe: key.recipe))
                        .flatMap { store.canRead($0.artifact.sha256) ? $0 : nil } ?? shown
                    let manifest = index.latestReading(of: current)
                    guard manifest != shown else { continue }
                    found[key] = manifest
                }
                return found
            }
            // A later change is being looked at: it looks at every screen shown,
            // and this one may have read the store before it.
            guard let self, self.scans == scan else { return }
            for item in shown {
                // A new reading over the same artifact — a description, a
                // comment — is a new revision to show too.
                guard let key = item.manifest.key, let now = stored[key],
                      now.artifact.sha256 != item.manifest.artifact.sha256
                        || now.reading != item.manifest.reading else { continue }
                if let pane = item.pane {
                    self.dock?.tab?.redrawOwnCode(with: now, for: pane)
                } else if let id = item.panel {
                    self.dock?.redrawCode(id, with: now)
                }
            }
        }
    }
}
