import Foundation
import PlatformKit

/// The version of the on-disk manifest and bundle shapes. A reader refuses a
/// number it does not know rather than guessing at a newer file.
public enum CodeAnalysisSchema {
    public static let current = 1
}

/// A SHA-256 as sixty-four lower-case hex digits.
///
/// A type rather than a string because a digest is a key, not a note: the
/// store's paths, the manifests and the bundles all have to agree on its
/// spelling, and a wrong one has to be refused at the boundary rather than
/// become a directory name.
public struct SHA256Digest: Hashable, Sendable, Codable, Comparable, CustomStringConvertible {
    public let hex: String

    public init?(hex: String) {
        let lowered = hex.lowercased()
        guard lowered.count == 64,
              lowered.allSatisfy({ $0.isHexDigit })
        else { return nil }
        self.hex = lowered
    }

    public init(data: Data) {
        self.hex = Platform.sha256Hex(of: data)
    }

    public var description: String { hex }

    public static func < (lhs: SHA256Digest, rhs: SHA256Digest) -> Bool {
        lhs.hex < rhs.hex
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let text = try container.decode(String.self)
        guard let digest = SHA256Digest(hex: text) else {
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "\(text) is not a SHA-256")
        }
        self = digest
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(hex)
    }
}

/// The manifest's address: a module's bytes and the recipe that analyzed them.
///
/// The same module with another exporter or another Ghidra is a different key,
/// which is why an analysis is never silently overwritten by a newer tool.
public struct AnalysisKey: Hashable, Sendable, Codable, Comparable, CustomStringConvertible {
    public let module: SHA256Digest
    public let recipe: String

    public init?(module: SHA256Digest, recipe: String) {
        guard SafeName.isSafe(recipe) else { return nil }
        self.module = module
        self.recipe = recipe
    }

    /// `"<module-sha>/<recipe>"`, the form a reference and a bundle list.
    public init?(_ text: String) {
        guard let slash = text.firstIndex(of: "/") else { return nil }
        let moduleText = String(text[..<slash])
        let recipe = String(text[text.index(after: slash)...])
        guard let module = SHA256Digest(hex: moduleText) else { return nil }
        self.init(module: module, recipe: recipe)
    }

    public var description: String { "\(module.hex)/\(recipe)" }

    public static func < (lhs: AnalysisKey, rhs: AnalysisKey) -> Bool {
        lhs.description < rhs.description
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let text = try container.decode(String.self)
        guard let key = AnalysisKey(text) else {
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "\(text) is not <module-sha>/<recipe>")
        }
        self = key
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(description)
    }
}

/// The module bytes an analysis belongs to. The hash names the bytes; the rest
/// is what the panel shows beside them.
public struct ModuleIdentity: Codable, Equatable, Sendable {
    public var sha256: SHA256Digest
    public var size: Int
    public var name: String
    public var kind: String?
    public var language: String?
    public var imageBase: String?
    /// The boot phase the UEFI pass typed the entry point for: `pei`, `dxe`.
    public var phase: String?
    /// What an EC module (kind `EC`) was cut from; nil for any other.
    public var ec: ECModuleFacts?

    public init(sha256: SHA256Digest, size: Int, name: String,
                kind: String? = nil, language: String? = nil, imageBase: String? = nil,
                phase: String? = nil, ec: ECModuleFacts? = nil) {
        self.sha256 = sha256
        self.size = size
        self.name = name
        self.kind = kind
        self.language = language
        self.imageBase = imageBase
        self.phase = phase
        self.ec = ec
    }

    private enum CodingKeys: String, CodingKey {
        case sha256, size, name, kind, language, phase, ec
        case imageBase = "image_base"
    }
}

/// An EC firmware module's facts beside its identity: its identity hashes
/// [0, `extent`) of the slice it was read from, with the bytes the EC
/// rewrites in its own flash normalised (`ECImage.ECFirmware`).
public struct ECModuleFacts: Codable, Equatable, Sendable {
    public struct Masked: Codable, Equatable, Sendable {
        public var offset: Int
        public var actual: Int
        public var normalised: Int

        public init(offset: Int, actual: Int, normalised: Int) {
            self.offset = offset
            self.actual = actual
            self.normalised = normalised
        }
    }

    /// The chip family's id: `ite-nds32`.
    public var family: String
    /// Where the linked image ends; only [0, extent) is the module.
    public var extent: Int
    /// `crt0` (the reset code's `.data` copy) or `heuristic` (last byte not erased).
    public var extentSource: String
    /// The slice the module was read from, and its SHA-256 as read.
    public var sliceSize: Int
    public var rawSHA256: String
    public var masked: [Masked]
    /// The slice is a read of the chip: past the image, the EC's run-time data.
    public var chipRead: Bool
    /// How many bytes the BIOS's EC update writes — not the extent.
    public var hostUpdateSize: Int?
    /// The ITE signature text (`ITE8380-EC-V0.00`): a mark of the toolchain
    /// every ITE image carries, not the firmware's version. Stored as
    /// `signature`; a module written before reads it from `version`.
    public var signature: String?
    /// The flash addresses past the extent the code refers to, each with the
    /// instruction that does (`FlashRef_<address>` in the program). Optional:
    /// a module created before it was recorded reads without it.
    public var refsPastExtent: [FlashRef]?
    /// The program's data RAM and what gave it. Nil in a module made before
    /// it was recorded: the family's range then.
    public var ram: RAM?

    public struct RAM: Codable, Equatable, Sendable {
        public var start: Int
        public var end: Int
        /// `reset_code`, or `family` where the reset code did not say.
        public var from: String
        /// What the reset code leaves open about the range, in words.
        public var doubt: String?

        public init(start: Int, end: Int, from: String, doubt: String? = nil) {
            self.start = start
            self.end = end
            self.from = from
            self.doubt = doubt
        }
    }

    public struct FlashRef: Codable, Equatable, Sendable {
        public var address: Int
        public var from: Int

        public init(address: Int, from: Int) {
            self.address = address
            self.from = from
        }
    }

    public init(family: String, extent: Int, extentSource: String, sliceSize: Int, rawSHA256: String,
                masked: [Masked], chipRead: Bool, hostUpdateSize: Int?, signature: String?,
                refsPastExtent: [FlashRef]? = nil, ram: RAM? = nil) {
        self.family = family
        self.extent = extent
        self.extentSource = extentSource
        self.sliceSize = sliceSize
        self.rawSHA256 = rawSHA256
        self.masked = masked
        self.chipRead = chipRead
        self.hostUpdateSize = hostUpdateSize
        self.signature = signature
        self.refsPastExtent = refsPastExtent
        self.ram = ram
    }

    /// What the creation of an image whose code selects its flash pages could
    /// and could not read of it (TOOL_CONTRACTS §18 W13). Addresses in the
    /// image. Nil for every other image.
    public var pages: Pages?

    public struct Pages: Codable, Equatable, Sendable {
        /// The build record's date and series.
        public var built: String?
        public var series: String?
        /// The start of the run-time area where the code gives it.
        public var runtimeArea: Int?
        /// The places of interrupt vectors that hold no `LJMP`.
        public var vectorsNotRead: [Int]
        /// Table rows left as code; those of them past the module's end.
        public var farCallsNotRead: [Int]
        public var farCallsPastEnd: [Int]
        /// Flows from the common pages straight into the window.
        public var windowCalls: [FlowInto]

        public struct FlowInto: Codable, Equatable, Sendable {
            public var from: Int
            public var to: Int

            public init(from: Int, to: Int) {
                self.from = from
                self.to = to
            }
        }

        public init(built: String?, series: String?, runtimeArea: Int?, vectorsNotRead: [Int], farCallsNotRead: [Int],
                    farCallsPastEnd: [Int], windowCalls: [FlowInto]) {
            self.built = built
            self.series = series
            self.runtimeArea = runtimeArea
            self.vectorsNotRead = vectorsNotRead
            self.farCallsNotRead = farCallsNotRead
            self.farCallsPastEnd = farCallsPastEnd
            self.windowCalls = windowCalls
        }

        enum CodingKeys: String, CodingKey {
            case built, series
            case runtimeArea = "runtime_area"
            case vectorsNotRead = "vectors_not_read"
            case farCallsNotRead = "far_calls_not_read"
            case farCallsPastEnd = "far_calls_past_end"
            case windowCalls = "window_calls"
        }
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        family = try container.decode(String.self, forKey: .family)
        extent = try container.decode(Int.self, forKey: .extent)
        extentSource = try container.decode(String.self, forKey: .extentSource)
        sliceSize = try container.decode(Int.self, forKey: .sliceSize)
        rawSHA256 = try container.decode(String.self, forKey: .rawSHA256)
        masked = try container.decode([Masked].self, forKey: .masked)
        chipRead = try container.decode(Bool.self, forKey: .chipRead)
        hostUpdateSize = try container.decodeIfPresent(Int.self, forKey: .hostUpdateSize)
        signature = try container.decodeIfPresent(String.self, forKey: .signature)
            ?? container.decodeIfPresent(String.self, forKey: .version)
        refsPastExtent = try container.decodeIfPresent([FlashRef].self, forKey: .refsPastExtent)
        ram = try container.decodeIfPresent(RAM.self, forKey: .ram)
        pages = try container.decodeIfPresent(Pages.self, forKey: .pages)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(family, forKey: .family)
        try container.encode(extent, forKey: .extent)
        try container.encode(extentSource, forKey: .extentSource)
        try container.encode(sliceSize, forKey: .sliceSize)
        try container.encode(rawSHA256, forKey: .rawSHA256)
        try container.encode(masked, forKey: .masked)
        try container.encode(chipRead, forKey: .chipRead)
        try container.encodeIfPresent(hostUpdateSize, forKey: .hostUpdateSize)
        try container.encodeIfPresent(signature, forKey: .signature)
        try container.encodeIfPresent(refsPastExtent, forKey: .refsPastExtent)
        try container.encodeIfPresent(ram, forKey: .ram)
        try container.encodeIfPresent(pages, forKey: .pages)
    }

    private enum CodingKeys: String, CodingKey {
        case family, extent, masked, signature, ram, pages
        /// The field's name before the signature was told from a version.
        case version
        case refsPastExtent = "refs_past_extent"
        case extentSource = "extent_source"
        case sliceSize = "slice_size"
        case rawSHA256 = "raw_sha256"
        case chipRead = "chip_read"
        case hostUpdateSize = "host_update_size"
    }
}

/// What produced an analysis: the exporter's version, the Ghidra that ran,
/// and — when the UEFI pass ran — the EDK2 tag it typed with and its scripts.
public struct AnalysisRecipe: Codable, Equatable, Sendable {
    public var id: String
    public var exporter: Int
    public var ghidra: String?
    public var script: String
    public var types: String?
    public var passes: [String]?

    public init(id: String, exporter: Int, ghidra: String?, script: String,
                types: String? = nil, passes: [String]? = nil) {
        self.id = id
        self.exporter = exporter
        self.ghidra = ghidra
        self.script = script
        self.types = types
        self.passes = passes
    }

    /// The recipe as a path-safe name, e.g. `code-v2-ghidra-12.1.2`.
    public static func identifier(exporter: Int, ghidra: String?, languagePatch: String? = nil) -> String {
        let raw = ghidra ?? "unknown"
        let cleaned = raw
            .replacingOccurrences(of: "[^A-Za-z0-9._-]+", with: "-", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        let id = "code-v\(exporter)-ghidra-\(cleaned.isEmpty ? "unknown" : cleaned)"
        guard let languagePatch else { return id }
        return id + "-lang-" + languagePatch
            .replacingOccurrences(of: "[^A-Za-z0-9._-]+", with: "-", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
    }
}

/// The object a manifest names.
public struct AnalysisArtifact: Codable, Equatable, Sendable {
    public var sha256: SHA256Digest
    public var size: Int
    public var mediaType: String

    public init(sha256: SHA256Digest, size: Int, mediaType: String) {
        self.sha256 = sha256
        self.size = size
        self.mediaType = mediaType
    }

    private enum CodingKeys: String, CodingKey {
        case sha256, size
        case mediaType = "media_type"
    }
}

/// Where the module came from, when the caller knows.
public struct SourceIdentity: Codable, Equatable, Sendable {
    public var path: String?
    public var document: String?
    public var node: String?

    public init(path: String? = nil, document: String? = nil, node: String? = nil) {
        self.path = path
        self.document = document
        self.node = node
    }
}

/// What the artifact holds, counted without parsing its contents here.
public struct AnalysisStats: Codable, Equatable, Sendable {
    public var functions: Int
    public var instructions: Int
    public var strings: Int
    public var postCodeWrites: Int
    public var statusCodeCandidates: Int
    /// How many functions stand at each review level (`ReviewLevel`'s raw
    /// values; a link to a registry entry counts as `library`): how far the
    /// module's review has got, for a list that cannot read every artifact.
    /// Nil in a manifest written before it was counted.
    public var reviewLevels: [String: Int]?
    /// How many of the module's functions, globals, types and enums no group
    /// of the review holds (`CodeNodes.ungrouped`): an EC review is not
    /// complete while any is (ghidra-ec rule 9). Nil in a manifest written
    /// before it was counted, which `recount-stats` fills.
    public var ungrouped: Int?

    public init(functions: Int = 0, instructions: Int = 0, strings: Int = 0,
                postCodeWrites: Int = 0, statusCodeCandidates: Int = 0, reviewLevels: [String: Int]? = nil,
                ungrouped: Int? = nil) {
        self.functions = functions
        self.instructions = instructions
        self.strings = strings
        self.postCodeWrites = postCodeWrites
        self.statusCodeCandidates = statusCodeCandidates
        self.reviewLevels = reviewLevels
        self.ungrouped = ungrouped
    }

    private enum CodingKeys: String, CodingKey {
        case functions, instructions, strings, ungrouped
        case postCodeWrites = "post_code_writes"
        case statusCodeCandidates = "status_code_candidates"
        case reviewLevels = "review_levels"
    }
}

/// Whose code a module is: the category a review gives it from the module's
/// own bytes (`Skills/ghidra-review/reference/description.md`, "Origin"), how
/// sure that is, and the vendor's name where the category has one. It travels
/// in the review document (`origin`) and is copied into the reading, so a list
/// shows it without reading the description.
public struct ModuleOrigin: Codable, Equatable, Hashable, Sendable {
    public enum Category: String, Codable, CaseIterable, Sendable {
        /// The code matches EDK2.
        case edk2
        /// An EDK2 module with the vendor's changes, its FILE_GUID kept or not.
        case edk2Modified = "edk2_modified"
        /// AMD AGESA.
        case amd
        /// Intel FSP or reference code.
        case intel
        /// The firmware vendor's or the board maker's own (Insyde, AMI, Lenovo…).
        case vendor
        /// The review could not tell.
        case unknown
    }

    public enum Confidence: String, Codable, CaseIterable, Sendable {
        /// Compared with the source, or named in the module's own bytes.
        case established
        /// Concluded from patterns: strings, interfaces, linked libraries.
        case inferred
    }

    public var category: Category
    /// Nil for `unknown`: nothing was concluded.
    public var confidence: Confidence?
    /// The vendor's name, for `vendor` and `edk2_modified`: "Insyde", "AMI".
    public var vendor: String?

    public init(category: Category, confidence: Confidence?, vendor: String? = nil) {
        self.category = category
        self.confidence = confidence
        self.vendor = vendor
    }

    /// The origin a review document carries, when it carries a readable one.
    public static func of(reviewDocument document: Data) -> ModuleOrigin? {
        guard let object = try? JSONSerialization.jsonObject(with: document) as? [String: Any],
              let origin = object["origin"] as? [String: Any],
              let category = (origin["category"] as? String).flatMap(Category.init(rawValue:)) else { return nil }
        let confidence = (origin["confidence"] as? String).flatMap(Confidence.init(rawValue:))
        if confidence == nil, category != .unknown { return nil }
        let vendor = (origin["vendor"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        return ModuleOrigin(category: category, confidence: confidence, vendor: vendor)
    }
}

/// Which reading of a module an artifact renders: its revision in the
/// module's one history (`Design/GHIDRA_SHARED_PLAN.md` §5.6). A mechanical
/// artifact — Ghidra and the UEFI pass, nobody's decisions — has none.
public struct AnalysisReading: Codable, Equatable, Sendable {
    /// The Ghidra project an earlier build named the reading by. A revision
    /// knows nothing of the project now: nil in everything written since, and
    /// read from an older file only to be ignored.
    public var project: String?
    public var rev: Int
    /// The review document harvested with this publish, when there is one.
    public var review: SHA256Digest?
    /// The module's description — Markdown, what the module is for, how it
    /// works and how it is built (`Skills/ghidra-review/reference/description.md`)
    /// — as this publish left it; nil while nobody has written one.
    public var description: SHA256Digest?
    /// Whose code the module is, as the review established it; nil while the
    /// review has not said, and in everything published before it could.
    public var origin: ModuleOrigin?
    /// What the module installs, locates and is notified of, as the review
    /// read it from the code; nil while it has written none of the three.
    public var interfaces: ModuleInterfaces?
    /// The analysis profile the publish was made under, `"<id>@<version>"`
    /// (`AnalysisProfile.stamp`); nil in everything published before it was
    /// recorded, and for a module no profile covers.
    public var profile: String?
    /// Each record the review set and its status (`unanswered`, `partial`,
    /// `complete`, `none`), by record id (`ModuleRecords`); nil while it has
    /// set none, and in everything published before records were kept. The
    /// rows stay in the review document.
    public var records: [String: String]?

    public init(project: String? = nil, rev: Int, review: SHA256Digest? = nil, description: SHA256Digest? = nil,
                origin: ModuleOrigin? = nil, interfaces: ModuleInterfaces? = nil, profile: String? = nil,
                records: [String: String]? = nil) {
        self.project = project
        self.rev = rev
        self.review = review
        self.description = description
        self.origin = origin
        self.interfaces = interfaces
        self.profile = profile
        self.records = records
    }

    /// The objects this reading names besides the artifact.
    public var objects: [SHA256Digest] { [review, description].compactMap { $0 } }
}

/// Who published a revision, as the server knew it from the request's token
/// and from nothing the caller said (`Design/TOOL_CONTRACTS.md` P17). One of
/// the three is set; a form a later build adds reads here as none of them.
public struct RevisionPublisher: Codable, Equatable, Sendable {
    /// The login of the account the token belonged to at the publish.
    public private(set) var account: String?
    /// The name of a token that belonged to no account.
    public private(set) var token: String?
    /// The server's own job.
    public private(set) var job: String?

    /// The agent of `login`; of a token of nobody's, the token.
    public static func agent(of login: String?, token: String) -> RevisionPublisher {
        var publisher = RevisionPublisher()
        if let login { publisher.account = login } else { publisher.token = token }
        return publisher
    }

    public static let republish = job("republish")
    public static let retype = job("retype")

    private static func job(_ name: String) -> RevisionPublisher {
        var publisher = RevisionPublisher()
        publisher.job = name
        return publisher
    }
}

/// One revision of a reading as the history keeps it: the reading, and when
/// and by whom it was published.
public struct ReviewRevision: Codable, Equatable, Sendable {
    /// What an earlier build named the project by; nil since, and ignored.
    public var project: String?
    public var rev: Int
    public var review: SHA256Digest
    /// The module's description at this revision, when it had one.
    public var description: SHA256Digest?
    /// The code this revision published — the artifact the panel reads to
    /// show it, and diff another revision against. Nil in a history written
    /// before revisions kept their code.
    public var artifact: SHA256Digest?
    /// The entries of the functions whose C this revision changed, by a
    /// non-empty diff with the revision before it (`changedEntries`). Nil when
    /// that has not been worked out: a history written before revisions said so.
    public var changedFunctions: [String]?
    public var recordedAt: String
    public var by: String?
    /// Whose agent published it; nil in a history written before revisions
    /// said so, and for a publish no token was behind.
    public var publisher: RevisionPublisher?
    /// The analysis profile this revision was made under, `"<id>@<version>"`
    /// (`AnalysisProfile.stamp`); nil in a history written before revisions
    /// recorded it.
    public var profile: String?

    public init(project: String? = nil, rev: Int, review: SHA256Digest, description: SHA256Digest? = nil,
                artifact: SHA256Digest? = nil, changedFunctions: [String]? = nil,
                recordedAt: String, by: String? = nil, publisher: RevisionPublisher? = nil,
                profile: String? = nil) {
        self.profile = profile
        self.publisher = publisher
        self.project = project
        self.rev = rev
        self.review = review
        self.description = description
        self.artifact = artifact
        self.changedFunctions = changedFunctions
        self.recordedAt = recordedAt
        self.by = by
    }

    /// Whether the server's own job published it. Before the publisher was
    /// kept, a job said so in `by`, which a client's publish could not.
    var isJobs: Bool {
        guard let publisher else {
            return ["republish run by ", "retype run by ", "server retype"].contains { by?.hasPrefix($0) == true }
        }
        return publisher.job != nil
    }

    /// The objects this revision names: its code, its review document and its
    /// description.
    public var objects: [SHA256Digest] {
        [review] + (description.map { [$0] } ?? []) + (artifact.map { [$0] } ?? [])
    }

    private enum CodingKeys: String, CodingKey {
        case project, rev, review, description, artifact, by, publisher, profile
        case recordedAt = "recorded_at"
        case changedFunctions = "changed_functions"
    }
}

/// `reviews/<module-sha>/manifest.json`: every revision of the module, oldest
/// first — the base for a diff and for pruning. Which reading
/// is current is the analysis manifest's `reading`, never this file's.
public struct ReviewHistory: Codable, Equatable, Sendable {
    public var schema: Int
    public var module: SHA256Digest
    public var revisions: [ReviewRevision]

    public init(schema: Int = CodeAnalysisSchema.current, module: SHA256Digest,
                revisions: [ReviewRevision] = []) {
        self.schema = schema
        self.module = module
        self.revisions = revisions
    }

    /// The newest revision and, where the server's own job published it, the
    /// last one before it that is not a job's: whose review it stands on.
    public var newestAndReviewed: [ReviewRevision] {
        let ordered = revisions.sorted { $0.rev > $1.rev }
        guard let newest = ordered.first else { return [] }
        guard newest.isJobs else { return [newest] }
        return [newest] + ordered.filter { !$0.isJobs }.prefix(1)
    }
}

/// One analysis: which module, which recipe, which object, and what it holds.
public struct AnalysisManifest: Codable, Equatable, Sendable {
    public var schema: Int
    public var module: ModuleIdentity
    public var recipe: AnalysisRecipe
    public var artifact: AnalysisArtifact
    public var source: SourceIdentity
    public var analyzedAt: String
    public var stats: AnalysisStats
    public var reading: AnalysisReading?
    /// The artifact its project last published, when the store has since put
    /// links in place of functions the registry took: still that project's
    /// publish, for the next one to replace.
    public var relinkedFrom: SHA256Digest?

    public init(schema: Int = CodeAnalysisSchema.current, module: ModuleIdentity,
                recipe: AnalysisRecipe, artifact: AnalysisArtifact,
                source: SourceIdentity = SourceIdentity(),
                analyzedAt: String, stats: AnalysisStats,
                reading: AnalysisReading? = nil) {
        self.schema = schema
        self.module = module
        self.recipe = recipe
        self.artifact = artifact
        self.source = source
        self.analyzedAt = analyzedAt
        self.stats = stats
        self.reading = reading
    }

    public var key: AnalysisKey? { AnalysisKey(module: module.sha256, recipe: recipe.id) }

    private enum CodingKeys: String, CodingKey {
        case schema, module, recipe, artifact, source, stats, reading
        case analyzedAt = "analyzed_at"
        case relinkedFrom = "relinked_from"
    }
}

/// How an incoming analysis stands to the one stored under the same key, by
/// their readings. Only an artifact that is not the stored one is compared.
public enum ReadingOrder: Equatable, Sendable {
    /// A later revision, or a reading over a mechanical artifact: it replaces
    /// the stored one.
    case newer
    /// The stored revision or one before it.
    case notNewer
    /// A mechanical artifact over a reviewed one: the reading is kept.
    case unreviewedOverReviewed
    /// Two different projects' readings, as a build that named projects
    /// told them apart. A module has one history now: nothing answers this.
    case otherProject
    /// Two mechanical artifacts that differ: the stored one stays, as today.
    case unreviewed

    public init(incoming: AnalysisReading?, stored: AnalysisReading?) {
        switch (incoming, stored) {
        case (nil, nil): self = .unreviewed
        case (.some, nil): self = .newer
        case (nil, .some): self = .unreviewedOverReviewed
        case let (.some(incoming), .some(stored)):
            self = incoming.rev > stored.rev ? .newer : .notNewer
        }
    }
}

/// A named set of analyses a project or a person keeps. Garbage collection
/// removes what no reference reaches.
public struct AnalysisRef: Codable, Equatable, Sendable {
    public var name: String
    public var analyses: [AnalysisKey]
    public var updatedAt: String

    public init(name: String, analyses: [AnalysisKey], updatedAt: String) {
        self.name = name
        self.analyses = analyses
        self.updatedAt = updatedAt
    }

    private enum CodingKeys: String, CodingKey {
        case name, analyses
        case updatedAt = "updated_at"
    }
}

/// What a collection pass did, or would do.
public struct GarbageReport: Codable, Equatable, Sendable {
    public var objects: Int
    public var analyses: Int
    public var keptAnalyses: Int
    public var keptObjects: Int
    public var dryRun: Bool

    public init(objects: Int, analyses: Int, keptAnalyses: Int,
                keptObjects: Int, dryRun: Bool) {
        self.objects = objects
        self.analyses = analyses
        self.keptAnalyses = keptAnalyses
        self.keptObjects = keptObjects
        self.dryRun = dryRun
    }

    private enum CodingKeys: String, CodingKey {
        case objects, analyses
        case keptAnalyses = "kept_analyses"
        case keptObjects = "kept_objects"
        case dryRun = "dry_run"
    }
}

/// The list a bundle carries: what it holds, and when it was written.
public struct BundleInfo: Codable, Equatable, Sendable {
    public var schema: Int
    public var createdAt: String
    public var analyses: [AnalysisKey]

    public init(schema: Int = CodeAnalysisSchema.current, createdAt: String,
                analyses: [AnalysisKey]) {
        self.schema = schema
        self.createdAt = createdAt
        self.analyses = analyses
    }

    private enum CodingKeys: String, CodingKey {
        case schema, analyses
        case createdAt = "created_at"
    }
}

/// What a bundle import did with each analysis it carried. One analysis the
/// store cannot take does not stop the others.
public struct BundleImport: Codable, Equatable, Sendable {
    /// One analysis the store did not take, and why.
    public struct Entry: Codable, Equatable, Sendable {
        /// Why, as a reader acts on it.
        public enum Kind: String, Codable, Sendable {
            /// The store holds a later revision of the same reading.
            case olderRevision = "older_revision"
            /// The store holds a reading; the bundle, a mechanical artifact.
            case reviewedStored = "reviewed_stored"
            /// Both mechanical, and not the same artifact.
            case otherAnalysis = "other_analysis"
            /// Another project's reading: kept aside under `conflicts/`.
            case otherProject = "other_project"
            /// The bundle's entry cannot be read or does not match its hash.
            case damaged
            /// The bundle holds part of the artifact, and the store not the rest.
            case incomplete
        }

        public var key: String
        public var reason: String
        public var kind: Kind

        public init(key: String, reason: String, kind: Kind) {
            self.key = key
            self.reason = reason
            self.kind = kind
        }
    }

    /// Written: new here, or a newer reading than the stored one.
    public var imported: [AnalysisManifest] = []
    /// Already here with the same artifact.
    public var unchanged: [AnalysisManifest] = []
    /// Not taken: an older reading, a mechanical artifact over a reading,
    /// another mechanical artifact, or an entry the bundle got wrong.
    public var skipped: [Entry] = []
    /// Another project's reading of an analysis stored here, kept aside under
    /// `conflicts/` for a person to choose.
    public var conflicts: [Entry] = []

    public init() {}

    /// The analyses a reader can now find for the bundle's keys: written or
    /// already there.
    public var present: [AnalysisManifest] { imported + unchanged }

    /// The entries whose analysis a reader will not see as the bundle had
    /// it: another project's reading in use instead, another mechanical
    /// artifact, or an entry the bundle got wrong. An older revision, or a
    /// mechanical artifact under a reading, is superseded rather than lost.
    public var notTaken: [Entry] {
        conflicts + skipped.filter { $0.kind == .otherAnalysis || $0.kind == .damaged }
    }
}

/// A file or directory name the store may use: ASCII letters, digits, dot,
/// underscore and hyphen; not empty, and not a path traversal.
enum SafeName {
    static func isSafe(_ text: String) -> Bool {
        guard !text.isEmpty, text != ".", text != ".." else { return false }
        return text.unicodeScalars.allSatisfy { scalar in
            switch scalar.value {
            case 0x61...0x7A, 0x41...0x5A, 0x30...0x39, 0x2E, 0x5F, 0x2D:
                return true
            default:
                return false
            }
        }
    }
}

/// The ISO-8601 time a manifest carries: seconds, and `+00:00` for UTC — the
/// shape the Python store that came before `byteripper-cas` wrote, so old and
/// new manifests sort together. The offset is written out rather than left to
/// `XXX`: on this platform that reads back `Z`.
enum Timestamps {
    static func now() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss'+00:00'"
        return formatter.string(from: Date())
    }
}

/// How far a module's review has got, by its stored analysis alone: what a
/// list of modules shows without reading every artifact.
public enum ReviewProgress: Int, Sendable, Comparable, CaseIterable {
    /// Ghidra's analysis and the UEFI pass: nobody's review. A published
    /// revision stays here while it holds only what machines wrote — the
    /// registry's links and the pass's signatures: no function full, no
    /// description, no origin.
    case mechanical
    /// A review has done something of its own, and something is still short:
    /// a function below the bar, no description, or levels not counted (a
    /// manifest written before they were).
    case partial
    /// Every function full, linked to the registry or bodiless, the module
    /// described, and every record its profile gates answered: a UEFI
    /// module's installs, lookups and notifications (`ModuleInterfaces`), an
    /// EC module's tables complete or none (`RecordsGate`) — partial does not
    /// count. An EC module also has every function, global, type and enum in
    /// a group (ghidra-ec rule 9), as far as its manifest counted them.
    case complete

    public static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }

    /// The levels that leave nothing to review.
    static let done: Set<String> = [ReviewLevel.full.rawValue, ReviewLevel.library.rawValue, ReviewLevel.noBody.rawValue,
                                     ReviewLevel.stub.rawValue]
}

extension AnalysisReading {
    /// Whether every record the reading's profile gates is answered.
    var recordsAnswered: Bool {
        let profile = analysisProfile ?? .uefi
        let gatesInterfaces = profile.records.contains { $0.id == "interfaces" && $0.unansweredGate }
        if gatesInterfaces, interfaces?.isComplete != true { return false }
        return RecordsGate.of(profile: profile, statuses: records ?? [:])?.passed ?? true
    }
}

public extension AnalysisManifest {
    var reviewProgress: ReviewProgress {
        guard let reading else { return .mechanical }
        let described = reading.description != nil || reading.origin != nil || reading.interfaces != nil
            || reading.records != nil
        if let levels = stats.reviewLevels, !described, (levels[ReviewLevel.full.rawValue] ?? 0) == 0 {
            return .mechanical
        }
        guard let levels = stats.reviewLevels, reading.description != nil, reading.recordsAnswered
        else { return .partial }
        let short = levels.contains { level, count in count > 0 && !ReviewProgress.done.contains(level) }
        // ghidra-ec rule 9: what no group holds keeps an EC review short. A
        // manifest that never counted it is judged without it until
        // `recount-stats` counts it.
        if reading.analysisProfile?.skill == "ghidra-ec", let ungrouped = stats.ungrouped, ungrouped > 0 {
            return .partial
        }
        return short ? .partial : .complete
    }
}
