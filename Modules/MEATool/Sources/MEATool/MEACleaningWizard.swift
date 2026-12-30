import Foundation
import LocalizedText
import MEFirmware

/// The dialog of Clear ME without its views: which page is up, what it says and
/// whether it can go on. One window where the region has all it needs; three
/// pages where OEM settings are lost and a file can give them, and one more
/// where Intel's are wanted (`Design/ME_CLEANING.md` §6). The two are asked for
/// apart: Intel's file may be from any board, the OEM's only from the same.
public struct MEACleaningWizard: Sendable {
    public enum Page: Sendable { case preparation, intel, settings, confirmation }
    /// Where the lost settings come from.
    public enum Choice: String, Sendable { case file, asIs }
    public enum Mark: Sendable { case info, warning, done, running, waiting, failed }

    public indirect enum Block: Sendable {
        case heading(LocalizedText)
        case title(LocalizedText)
        case text(LocalizedText)
        case row(Mark, LocalizedText)
        case setting(String, LocalizedText)
        case choice(Choice, LocalizedText, isOn: Bool)
        case fileButton(LocalizedText)
        /// A small line, and one that names a file.
        case note(LocalizedText)
        case file(String)
        /// What belongs to the choice above it.
        case under([Block])
    }

    public struct Screen: Sendable {
        public var title: LocalizedText
        /// The three steps, where there are any, and the one that is up.
        public var trail: [LocalizedText] = []
        public var current = 0
        public var intro: LocalizedText?
        public var left: [Block] = []
        public var right: [Block] = []
        /// The default button; nil where nothing can be done.
        public var action: LocalizedText?
        public var isReady = false
        public var hasBack = false
    }

    /// A file the reader chose, and what came of it; nil while it is read.
    public struct Chosen: Sendable {
        public var name: String
        /// It is asked for Intel's settings, not the OEM's.
        public var isIntel: Bool
        public var version: String?
        public var source: OEMSettingsSource?
        public var result: Result<MEACleaning.Plan, any Error>?

        public init(name: String, isIntel: Bool = false, version: String? = nil,
                    result: Result<MEACleaning.Plan, any Error>? = nil) {
            self.name = name
            self.isIntel = isIntel
            self.version = version
            self.result = result
        }
    }

    private enum Need {
        case settings(MERegionCleaner.Configuration)
        case wholeFile(isDamaged: Bool, MERegionCleaner.Refusal.Cause)
    }

    public private(set) var page = Page.preparation
    public private(set) var choice: Choice?
    public private(set) var chosen: Chosen?
    public private(set) var intelFile: Chosen?
    private let steps: [MEACleaning.Step]
    private var stepsDone = 0
    private var prepared: Result<MEACleaning.Plan, any Error>?
    /// Of the firmware in the dump, four numbers.
    private var version = ""
    private let manufacturing: ManufacturingState?

    public init(major: Int, manufacturing: ManufacturingState?) {
        steps = MEACleaning.steps(major: major)
        self.manufacturing = manufacturing
    }

    // MARK: - What happens

    /// `step` is running: the ones before it are done.
    public mutating func show(_ step: MEACleaning.Step) {
        guard prepared == nil, let index = steps.firstIndex(of: step) else { return }
        stepsDone = index
    }

    public mutating func finish(_ result: Result<MEACleaning.Plan, any Error>, version: String?) {
        prepared = result
        self.version = version ?? ""
        if case .success = result { stepsDone = steps.count }
    }

    public mutating func choose(_ choice: Choice) { self.choice = choice }

    public mutating func choose(_ file: Chosen) {
        // Reading a file stops the reading of the one before.
        if file.isIntel, chosen?.result == nil { chosen = nil }
        finishReading(file)
        if !file.isIntel { choice = .file }
    }

    /// What came of the file chosen last; the choice stays as it is by now.
    public mutating func finishReading(_ file: Chosen) {
        if file.isIntel { intelFile = file } else { chosen = file }
    }

    public mutating func goOn() {
        guard screen.isReady, let index = pages.firstIndex(of: page), index + 1 < pages.count else { return }
        page = pages[index + 1]
    }

    public mutating func goBack() {
        guard let index = pages.firstIndex(of: page), index > 0 else { return }
        page = pages[index - 1]
    }

    /// Whether the default button writes: the last page, or the only one.
    public var isLast: Bool { pages.isEmpty || page == .confirmation }

    /// The page says why the region cannot be cleaned, and offers nothing.
    public var isRefused: Bool { screen.action == nil }

    /// What is written when it is pressed.
    public var plan: MEACleaning.Plan? {
        switch need {
        case nil: return try? base?.get()
        case .wholeFile: return try? chosen?.result?.get()
        case .settings:
            switch choice {
            case .file: return try? chosen?.result?.get()
            case .asIs: return try? base?.get()
            case nil: return nil
            }
        }
    }

    /// None where one window does.
    private var pages: [Page] {
        guard needsIntel || need != nil else { return [] }
        return [.preparation] + (needsIntel ? [.intel] : []) + (need != nil ? [.settings] : []) + [.confirmation]
    }

    private var needsIntel: Bool {
        if case .failure(MERegionCleaner.Refusal.foreignIntelConfiguration) = prepared { return true }
        return false
    }

    /// The cleaning without the OEM's file.
    private var base: Result<MEACleaning.Plan, any Error>? { needsIntel ? intelFile?.result : prepared }

    private var need: Need? {
        switch base {
        case .success(let plan):
            let configuration = plan.outcome.configuration
            return configuration.unread.isEmpty && configuration.uncertain.isEmpty ? nil : .settings(configuration)
        case .failure(MERegionCleaner.Refusal.noOEMConfiguration(let isDamaged, let cause)):
            return .wholeFile(isDamaged: isDamaged, cause)
        case .failure, nil:
            return nil
        }
    }

    // MARK: - What it says

    public var screen: Screen {
        let pages = self.pages
        guard !pages.isEmpty else { return singleScreen }
        var screen: Screen
        switch page {
        case .preparation: screen = preparationScreen
        case .intel: screen = intelScreen
        case .settings: screen = settingsScreen
        case .confirmation: screen = confirmationScreen
        }
        screen.trail = pages.enumerated().map { index, page in
            let number = String(index + 1)
            switch page {
            case .preparation: return L("%1$@. Preparation", number)
            case .intel: return L("%1$@. Intel settings", number)
            case .settings: return L("%1$@. OEM settings", number)
            case .confirmation: return L("%1$@. Confirmation", number)
            }
        }
        screen.current = pages.firstIndex(of: page) ?? 0
        screen.hasBack = page != .preparation
        return screen
    }

    private var stepBlocks: [Block] {
        [.heading(L("Check"))] + steps.enumerated().map { index, step in
            let mark: Mark = index < stepsDone ? .done
                : index > stepsDone ? .waiting : prepared == nil ? .running : .failed
            return .row(mark, step.title)
        }
    }

    private var singleScreen: Screen {
        switch prepared {
        case nil:
            return Screen(title: L("Cleaning the ME region"), left: stepBlocks, action: L("Clear ME", context: "dialog"))
        case .failure(let error):
            let reason = (error as? MERegionCleaner.Refusal).map(MEACleaning.explanation)
                ?? L("Could not read the file: %1$@", error.localizedDescription)
            return Screen(title: L("The ME region was not changed"), left: stepBlocks,
                          right: [.heading(L("Reason")), .text(reason)])
        case .success(let plan):
            return Screen(title: L("Clear the ME region?"), left: stepBlocks,
                          right: changes(plan) + warnings(plan), action: L("Clear ME", context: "dialog"), isReady: true)
        }
    }

    private var preparationScreen: Screen {
        var result: [Block] = [.heading(L("Result"))]
        if case .success(let plan) = prepared { result.append(.row(.info, MEACleaning.areas(plan.outcome))) }
        if needsIntel {
            result.append(.row(.warning, MEACleaning.foreignIntel))
        } else if let isDamaged = isOEMDamaged {
            result.append(.row(.warning, MEACleaning.noOEMFile(isDamaged: isDamaged)))
        }
        return Screen(title: L("Cleaning the ME region"), left: stepBlocks, right: result, action: L("Next"), isReady: true)
    }

    private var isOEMDamaged: Bool? {
        switch need {
        case .settings(let configuration): return configuration.isOEMDamaged
        case .wholeFile(let isDamaged, _): return isDamaged
        case nil: return nil
        }
    }

    private var intelScreen: Screen {
        Screen(title: L("Cleaning needs an ME region of the same version"),
               left: [.row(.failed, MEACleaning.foreignIntel),
                      .row(.failed, L("ByteRipper does not have intel.cfg for version %1$@.", version)),
                      .row(.warning, L("With the present file the ME would create its working files from settings of another version and may work with errors."))],
               right: [.title(L("Choose a file")),
                       .text(L("An ME region of version %1$@, or an image with it. Intel's universal region will do.", version))]
                   + blocks(of: intelFile),
               action: L("Next"), isReady: need != nil || plan != nil)
    }

    private var settingsScreen: Screen {
        var screen: Screen
        switch need {
        case .settings(let configuration):
            screen = Screen(title: L("Some OEM settings cannot be restored from the MFS"))
            if choice == .file, let chosen, case .success(let plan) = chosen.result {
                screen.intro = L("The OEM settings will be restored from the MFS working files, the missing ones taken from the chosen file.")
                screen.left = taken(plan.outcome.configuration, from: chosen.name)
            } else {
                screen.intro = configuration.isOEMDamaged
                    ? L("The file with the OEM settings in the MFS (fitc.cfg) is damaged. Cleaning can restore these settings from the MFS working files, but not completely:")
                    : L("The MFS has no file with the OEM settings (fitc.cfg). Cleaning can restore these settings from the MFS working files, but not completely:")
                screen.left = lost(configuration)
            }
            screen.right = [.title(L("What to do with these settings?")),
                            .choice(.file, L("Take them from another file"), isOn: choice == .file),
                            .under([.note(Self.wantedFile)] + blocks(of: chosen)),
                            .choice(.asIs, L("Clear without them"), isOn: choice == .asIs),
                            .under(asIs(configuration).map(Block.note))]
        case .wholeFile(let isDamaged, let cause):
            screen = Screen(title: L("Cleaning needs a file with the OEM settings"))
            screen.left = [.row(.failed, MEACleaning.noOEMFile(isDamaged: isDamaged)),
                           .row(.failed, MEACleaning.explanation(cause)),
                           .row(.warning, L("Without the OEM settings the board may not start."))]
            screen.right = [.title(L("Choose a file")), .text(Self.wantedFile)] + blocks(of: chosen)
        case nil:
            return singleScreen
        }
        screen.action = L("Next")
        screen.isReady = plan != nil
        return screen
    }

    private var confirmationScreen: Screen {
        guard let plan else { return Screen(title: L("Clear the ME region?")) }
        return Screen(title: L("Clear the ME region?"), left: changes(plan), right: warnings(plan),
                      action: L("Clear ME", context: "dialog"), isReady: true)
    }

    private func changes(_ plan: MEACleaning.Plan) -> [Block] {
        [.heading(L("What changes"))]
            + MEACleaning.changes(plan.outcome, file: chosen?.name ?? "", intelFile: intelFile?.name ?? "").map { .row(.info, $0) }
    }

    private func warnings(_ plan: MEACleaning.Plan) -> [Block] {
        [.heading(L("Warnings"))]
            + MEACleaning.warnings(plan.outcome, manufacturing: manufacturing).map { .row(.warning, $0) }
    }

    // MARK: - The settings

    private static var wantedFile: LocalizedText {
        L("The vendor's BIOS or a dump of the same board with fitc.cfg in its MFS.")
    }

    private func lost(_ configuration: MERegionCleaner.Configuration) -> [Block] {
        group(L("Encrypted in the MFS"), configuration.unread.filter { !configuration.lost.contains($0) })
            + group(L("Missing or damaged in the MFS"), configuration.lost)
            + group(L("May differ from the original fitc.cfg"), configuration.uncertain)
    }

    private func taken(_ configuration: MERegionCleaner.Configuration, from name: String) -> [Block] {
        group(L("To be taken from %1$@:", name), configuration.source?.settings ?? [])
            + group(L("Not in the chosen file"), configuration.unread + configuration.uncertain)
    }

    private func group(_ title: LocalizedText, _ paths: [String]) -> [Block] {
        guard !paths.isEmpty else { return [] }
        var seen: Set<String> = []
        return [.title(title)] + paths.map(MEACleaning.name).filter { seen.insert($0).inserted }
            .map { .setting($0, MEACleaning.purpose(ofSetting: $0)) }
    }

    /// What the settings hold when the region is cleaned without a file.
    private func asIs(_ configuration: MERegionCleaner.Configuration) -> [LocalizedText] {
        let eom = configuration.uncertain.filter { MEACleaning.name($0) == "eom" }
        let running = configuration.uncertain.filter { !eom.contains($0) }
        if !configuration.unread.isEmpty, configuration.lost.isEmpty, !eom.isEmpty, !running.isEmpty {
            return [L("The encrypted settings and eom get Intel's defaults; %1$@ get the values of the MFS working files.",
                      MEACleaning.names(running))]
        }
        let defaults = configuration.unread + eom
        return (defaults.isEmpty ? [] : [L("Get Intel's defaults: %1$@.", MEACleaning.names(defaults))])
            + (running.isEmpty ? [] : [L("Get the values of the MFS working files: %1$@.", MEACleaning.names(running))])
    }

    // MARK: - A chosen file

    /// The file and what came of it, and the button that chooses one.
    private func blocks(of file: Chosen?) -> [Block] {
        guard let file else { return [.fileButton(L("Choose File…"))] }
        let another = Block.fileButton(L("Choose Another File…"))
        var blocks: [Block] = [.note(L("Chosen file:")), .file(file.name)]
        guard let result = file.result else { return blocks + [.row(.running, L("Checking the file…")), another] }
        var reason: LocalizedText?
        switch result {
        case .success: break
        // `intel.cfg` was taken; the OEM's file is asked for on the next page.
        case .failure(MERegionCleaner.Refusal.noOEMConfiguration) where file.isIntel: break
        case .failure(let error):
            reason = MEACleaning.explanation(ofFile: error, version: file.version ?? "", dump: version)
        }
        switch result {
        case .failure(OEMSettingsSource.Unfit.otherGeneration), .failure(OEMSettingsSource.Unfit.otherBuild):
            break // The reason names both versions.
        default:
            if let given = file.version {
                blocks.append(given == version ? .row(.done, L("ME version %1$@, as in the dump", given))
                    : .row(.warning, L("ME version %1$@, the dump has %2$@", given, version)))
            }
        }
        blocks.append(reason.map { .row(.failed, $0) }
            ?? .row(.done, file.isIntel ? L("intel.cfg found") : L("fitc.cfg found")))
        return blocks + [another]
    }
}
