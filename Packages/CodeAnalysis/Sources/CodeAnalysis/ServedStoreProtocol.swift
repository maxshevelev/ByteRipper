import Foundation

/// The bodies a served store (`CASService`, under `/cas/v1`) and its client
/// (`RemoteStore`) exchange. Both sides decode the same types, so the protocol
/// is written once (`Design/SERVER_PLAN.md` §4).
public enum ServedStoreProtocol {
    /// Raised when an answer changes shape, never for an addition.
    public static let version = 1
    public static let prefix = "/cas/v1"

    /// The tools the account's level gives an agent that asks through the app
    /// (`Design/SERVER_ACCOUNTS.md` §8).
    public enum AgentTools: String, Sendable {
        /// None that gives an agent code.
        case none
        /// Published analyses, read, and the reports about tools.
        case reading
        /// Every one.
        case review

        /// A server's word; one this build does not know gives nothing.
        public init(word: String) { self = Self(rawValue: word) ?? .none }
    }

    public struct Hello: Codable, Equatable, Sendable {
        public var protocolVersion: Int
        /// The served store's `identity()`.
        public var store: String
        /// Minted when the server starts: a sequence number means something
        /// only within one epoch.
        public var epoch: String
        public var seq: Int
        /// `AgentTools`, in its word. Nil from a server that predates it.
        public var agentTools: String?
        /// Whether a module's own bytes are given where this was asked: false
        /// at the public entrance, whatever the account's level. Nil from a
        /// server that predates it, and says nothing of the bytes then.
        public var givesModules: Bool?

        public init(protocolVersion: Int = ServedStoreProtocol.version, store: String,
                    epoch: String, seq: Int, agentTools: AgentTools? = nil, givesModules: Bool? = nil) {
            self.givesModules = givesModules
            self.agentTools = agentTools?.rawValue
            self.protocolVersion = protocolVersion
            self.store = store
            self.epoch = epoch
            self.seq = seq
        }

        private enum CodingKeys: String, CodingKey {
            case protocolVersion = "protocol"
            case store, epoch, seq
            case agentTools = "agent_tools"
            case givesModules = "gives_modules"
        }
    }

    public struct Modules: Codable, Equatable, Sendable {
        public var modules: [ServedModule]

        public init(modules: [ServedModule]) {
            self.modules = modules
        }
    }

    public struct PutAnalysis: Codable, Equatable, Sendable {
        public var module: ModuleIdentity
        public var recipe: AnalysisRecipe
        /// An object put before this call.
        public var artifact: SHA256Digest
        public var source: SourceIdentity?
        public var reading: AnalysisReading?
        public var replace: Bool?
        public var discardReading: Bool?

        public init(module: ModuleIdentity, recipe: AnalysisRecipe, artifact: SHA256Digest,
                    source: SourceIdentity? = nil, reading: AnalysisReading? = nil,
                    replace: Bool? = nil, discardReading: Bool? = nil) {
            self.module = module
            self.recipe = recipe
            self.artifact = artifact
            self.source = source
            self.reading = reading
            self.replace = replace
            self.discardReading = discardReading
        }

        private enum CodingKeys: String, CodingKey {
            case module, recipe, artifact, source, reading, replace
            case discardReading = "discard_reading"
        }
    }

    public struct RecordRevision: Codable, Equatable, Sendable {
        public var reading: AnalysisReading
        /// The code this revision published; nil from a client of an older
        /// server, and in a history written before revisions kept it.
        public var artifact: SHA256Digest?
        public var by: String?

        public init(reading: AnalysisReading, artifact: SHA256Digest? = nil, by: String? = nil) {
            self.reading = reading
            self.artifact = artifact
            self.by = by
        }
    }

    public struct SetRef: Codable, Equatable, Sendable {
        public var analyses: [AnalysisKey]

        public init(analyses: [AnalysisKey]) {
            self.analyses = analyses
        }
    }

    /// The objects asked of `POST objects/parts`. The answer is a run of
    /// frames, one per name in this order: the name in hex, its length as eight
    /// big-endian bytes, then that many bytes of gzip file; length 0 for an
    /// object the store does not have.
    public struct Parts: Codable, Equatable, Sendable {
        /// The most names one request may carry.
        public static let limit = 1024
        public var sha256: [SHA256Digest]

        public init(sha256: [SHA256Digest]) {
            self.sha256 = sha256
        }
    }

    public struct Export: Codable, Equatable, Sendable {
        public var keys: [AnalysisKey]

        public init(keys: [AnalysisKey]) {
            self.keys = keys
        }
    }

    /// The modules with a confirmed translation, without the texts.
    public struct Translations: Codable, Equatable, Sendable {
        public var modules: [ServedTranslations]

        public init(modules: [ServedTranslations]) {
            self.modules = modules
        }
    }

    public struct Problems: Codable, Equatable, Sendable {
        public var problems: [String]

        public init(problems: [String]) {
            self.problems = problems
        }
    }

    /// What changed since a sequence number. `resync` says the client cannot
    /// tell from the list — another epoch, or further back than the server
    /// remembers — and must read every module again.
    public struct Changes: Codable, Equatable, Sendable {
        public var store: String
        public var epoch: String
        public var seq: Int
        public var modules: [SHA256Digest]
        public var resync: Bool
        /// The library registry changed: a mirror reads its index again. Nil
        /// from a server that predates the registry.
        public var library: Bool?
        /// The GUID registry changed: a mirror reads it again. Nil from a
        /// server that predates it.
        public var guids: Bool?
        /// The chips whose register registry changed: a mirror reads each
        /// again. Nil when none did, and from a server that predates it.
        public var registers: [String]?
        /// The catalogue's book changed — a link, a device, a firmware: the
        /// app's catalogue reads it again. A module's own change is in
        /// `modules`. Nil when it did not, and from a server that predates it.
        public var catalogue: Bool?
        /// A confirmed translation of a description came, changed or was
        /// withdrawn: a mirror reads their list again. Nil when none did, and
        /// from a server that predates them.
        public var translations: Bool?
        /// As in `Hello`: the level as it is at this request. Nil changes nothing.
        public var agentTools: String?

        private enum CodingKeys: String, CodingKey {
            case store, epoch, seq, modules, resync, library, guids, registers, catalogue, translations
            case agentTools = "agent_tools"
        }

        public init(store: String, epoch: String, seq: Int, modules: [SHA256Digest], resync: Bool,
                    library: Bool? = nil, guids: Bool? = nil, registers: [String]? = nil,
                    catalogue: Bool? = nil, translations: Bool? = nil) {
            self.store = store
            self.epoch = epoch
            self.seq = seq
            self.modules = modules
            self.resync = resync
            self.library = library
            self.guids = guids
            self.registers = registers
            self.catalogue = catalogue
            self.translations = translations
        }
    }

    public struct Failure: Codable, Equatable, Sendable {
        public var error: String
        /// The rights a 403 is about, by name — `cas.write` — when the
        /// refusal names them (`Design/SERVER_HEADLESS_PLAN.md` decision 4).
        public var rights: [String]?
    }
}
