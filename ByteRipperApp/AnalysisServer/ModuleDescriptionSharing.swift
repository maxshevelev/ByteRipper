import AppKit
import CodeAnalysis
import CodeView
import GhidraHost
import Localization
import ToolModuleKit

/// A module's description sent on as a PDF: the module's card and the whole
/// text of its newest revision, in the language on screen. A comparison on
/// screen is not in it. The system's share menu opens from the button, with a
/// line of ours that saves the file.
@MainActor
final class ModuleDescriptionSharing: NSObject, NSSharingServicePickerDelegate {
    static let shared = ModuleDescriptionSharing()

    /// What goes into the PDF, read from one manifest: its words and its
    /// revision belong together.
    struct Document {
        let card: ModuleDescriptionPDF.Card
        let texts: DescriptionTexts
        let language: String

        /// `Name r14.pdf`, with nothing in it a file's name may not hold.
        var fileName: String {
            let kept = String(card.name.map { "/:\\".contains($0) || $0.isNewline ? "_" : $0 })
            // A leading dot would hide the file.
            return String((kept.hasPrefix(".") ? "_" + kept.dropFirst() : kept).prefix(100)) + " " + card.edition + ".pdf"
        }
    }

    enum Failure: Error { case noDescription, noTranslation }

    /// How long the share menu waits for the catalogue to say where the
    /// module is listed; without an answer the PDF goes without that field.
    private static let catalogueWait: TimeInterval = 4

    private var picker: NSSharingServicePicker?
    private var file: URL?
    private weak var window: NSWindow?

    /// `listed`: where the module stands in the catalogue, when it is known.
    /// `stillShown`: whether the button still stands for this module once the
    /// file is made; if not, nothing opens.
    func share(_ module: SHA256Digest, language: String, listed: String? = nil, from button: NSButton,
               stillShown: @escaping () -> Bool = { true }) {
        button.isEnabled = false
        Task { @MainActor in
            defer { button.isEnabled = true }
            do {
                var place = listed
                if place == nil { place = await Self.listed(module) }
                let document = try await Self.document(of: module, language: language, listed: place)
                let file = try Self.write(document)
                guard button.window != nil, !button.isHiddenOrHasHiddenAncestor, stillShown() else { return }
                self.file = file
                window = button.window
                let picker = NSSharingServicePicker(items: [file])
                picker.delegate = self
                self.picker = picker
                picker.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            } catch {
                Self.present(error, in: button.window)
            }
        }
    }

    // MARK: - The document

    static func document(of module: SHA256Digest, language: String, listed: String?, root: URL? = nil) async throws -> Document {
        let root = root ?? CodeAnalysisStore.root
        let (manifest, texts) = try await StoreReading.run { () throws -> (AnalysisManifest, DescriptionTexts) in
            // An analysis without a description is not a revision of it.
            let described = CodeAnalysisIndex.load(from: root, module: module).manifests.filter { $0.reading?.description != nil }
            guard let manifest = CodeAnalysisIndex(manifests: described).newest(for: module) else {
                throw Failure.noDescription
            }
            let store = try ContentStore(root: root, create: false)
            var texts = try store.descriptionTexts(for: manifest, asking: false)
            // A translation on screen that is not kept here is asked for again.
            if texts.language(for: language) != language { texts = try store.descriptionTexts(for: manifest, asking: true) }
            guard texts.english?.isEmpty == false else { throw Failure.noDescription }
            // Never another language than the one on screen, unsaid.
            guard texts.language(for: language) == language else { throw Failure.noTranslation }
            return (manifest, texts)
        }
        var fields = CatalogTreeNode.moduleFields(readiness: manifest.reviewProgress, isEC: manifest.module.kind == "EC",
                                                  revision: manifest.reading?.rev, module: module)
        if let listed { fields.append((L("Listed under"), listed)) }
        let card = ModuleDescriptionPDF.Card(name: manifest.module.name.isEmpty ? module.hex : manifest.module.name,
                                             fields: fields, edition: "r\(manifest.reading?.rev ?? 0)")
        return Document(card: card, texts: texts, language: language)
    }

    /// Where the catalogue lists the module, asked of the server; nil without
    /// one, or when it does not answer in time.
    private static func listed(_ module: SHA256Digest) async -> String? {
        guard let client = CatalogClient(of: .shared) else { return nil }
        let asked = Task { () -> (boards: [CatalogClient.Board], ids: Set<String>)? in
            async let overview = client.overview()
            async let ids = client.firmwareIDs(ofModule: module)
            return try? await (overview.boards, ids)
        }
        let late = Task {
            try await Task.sleep(nanoseconds: UInt64(catalogueWait * 1e9))
            asked.cancel()
        }
        defer { late.cancel() }
        guard let found = await asked.value else { return nil }
        return CatalogTreeNode.foundIn(found.ids, boards: found.boards.map { CatalogTreeNode(board: $0) })
    }

    // MARK: - The file

    /// In a folder of its own: the file's name is what the receiver sees. Those
    /// of earlier days go, since whoever was sent one has it by now.
    static func write(_ document: Document, under folder: URL? = nil) throws -> URL {
        let folder = folder ?? FileManager.default.temporaryDirectory
            .appendingPathComponent("SharedDescriptions", isDirectory: true)
        let files = FileManager.default
        for old in (try? files.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.creationDateKey])) ?? [] {
            let made = (try? old.resourceValues(forKeys: [.creationDateKey]))?.creationDate
            if let made, made.timeIntervalSinceNow < -24 * 3600 { try? files.removeItem(at: old) }
        }
        let own = folder.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try files.createDirectory(at: own, withIntermediateDirectories: true)
        let file = own.appendingPathComponent(document.fileName)
        try ModuleDescriptionPDF.write(document.card, texts: document.texts, language: document.language, to: file)
        return file
    }

    // MARK: - The share menu

    func sharingServicePicker(_ sharingServicePicker: NSSharingServicePicker, sharingServicesForItems items: [Any],
                              proposedSharingServices proposedServices: [NSSharingService]) -> [NSSharingService] {
        let image = NSImage(systemSymbolName: "square.and.arrow.down", accessibilityDescription: nil) ?? NSImage()
        let save = NSSharingService(title: L("Save PDF…"), image: image, alternateImage: nil) { [weak self] in
            MainActor.assumeIsolated { self?.save() }
        }
        return [save] + proposedServices
    }

    private func save() {
        guard let file, let window else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        panel.nameFieldStringValue = file.lastPathComponent
        panel.beginSheetModal(for: window) { answer in
            guard answer == .OK, let target = panel.url else { return }
            do {
                try Data(contentsOf: file).write(to: target, options: .atomic)
            } catch {
                Self.present(error, in: window)
            }
        }
    }

    private static func present(_ error: Error, in window: NSWindow?) {
        guard let window else { return }
        let alert = NSAlert()
        alert.messageText = L("The PDF could not be made")
        alert.informativeText = switch error {
        case Failure.noDescription: L("The store holds no description of this module.")
        case Failure.noTranslation: L("The translation could not be read from the analysis server.")
        case is ModuleDescriptionPDF.Failure: ""
        default: error.localizedDescription
        }
        alert.beginSheetModal(for: window)
    }
}

extension CatalogClient {
    /// The catalogue of the server the app reads; nil without one.
    @MainActor init?(of location: CodeAnalysisLocation) {
        guard let server = location.server else { return nil }
        let remote = GhidraRemote(base: server.url, token: server.token)
        self.init(call: { arguments in try await remote.catalog(arguments) },
                  isStalePage: { ($0 as? GhidraHostError)?.code == "stale_page" })
    }
}
