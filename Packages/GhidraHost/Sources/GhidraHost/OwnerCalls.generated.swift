// Written by Scripts/owner-calls.py from owner-calls.json. Change that file, not this one.
import AgentKit
import Foundation

/// The calls of a module's owner and what they carry (`Design/TOOL_CONTRACTS.md` §5).
enum OwnerCalls {
    /// What both sides must agree on: an owner that says another is replaced.
    static let schema = "f9379d843556"

    static let hello = OwnerCall<OwnerNothing, Hello>(
        name: "hello", method: "GET", path: "/v1/hello")
    static let takeLease = OwnerCall<LeaseRequest, Lease>(
        name: "takeLease", method: "POST", path: "/v1/lease")
    static let releaseLease = OwnerCall<OwnerNothing, Released>(
        name: "releaseLease", method: "DELETE", path: "/v1/lease")
    static let facts = OwnerCall<FactsRequest, Facts>(
        name: "facts", method: "POST", path: "/v1/facts")
    static let stop = OwnerCall<StopRequest, Stopping>(
        name: "stop", method: "POST", path: "/v1/stop")

    /// What every answer is about.
    struct Identity: OwnerMessage, Equatable {
        var module: String
        var project: String?
        var program: String
        var language: String
        var imageBase: String

        enum CodingKeys: String, CodingKey, CaseIterable {
            case module
            case project
            case program
            case language
            case imageBase = "image_base"
        }
    }

    /// The owner, its build, and where its program stands.
    struct Hello: OwnerMessage, Equatable {
        var module: String
        var project: String?
        var program: String
        var language: String
        var imageBase: String
        var `protocol`: Int
        var schema: String
        var build: Int
        var ghidra: String
        var languagePatch: String?
        var decompilerPatch: String?
        var functions: Int
        var changed: Bool
        var writes: Int
        var leaseHolder: String?
        var leaseExpiresIn: Int?

        enum CodingKeys: String, CodingKey, CaseIterable {
            case module
            case project
            case program
            case language
            case imageBase = "image_base"
            case `protocol`
            case schema
            case build
            case ghidra
            case languagePatch = "language_patch"
            case decompilerPatch = "decompiler_patch"
            case functions
            case changed
            case writes
            case leaseHolder = "lease_holder"
            case leaseExpiresIn = "lease_expires_in"
        }
    }

    /// Who writes, and for how many seconds without a call.
    struct LeaseRequest: OwnerMessage, Equatable {
        var holder: String
        var ttl: Int

        enum CodingKeys: String, CodingKey, CaseIterable {
            case holder
            case ttl
        }
    }

    /// The token every write carries in X-Lease.
    struct Lease: OwnerMessage, Equatable {
        var module: String
        var project: String?
        var program: String
        var language: String
        var imageBase: String
        var token: String
        var expiresIn: Int

        enum CodingKeys: String, CodingKey, CaseIterable {
            case module
            case project
            case program
            case language
            case imageBase = "image_base"
            case token
            case expiresIn = "expires_in"
        }
    }

    /// The lease given back, the program saved.
    struct Released: OwnerMessage, Equatable {
        var module: String
        var project: String?
        var program: String
        var language: String
        var imageBase: String
        var released: Bool

        enum CodingKeys: String, CodingKey, CaseIterable {
            case module
            case project
            case program
            case language
            case imageBase = "image_base"
            case released
        }
    }

    /// The shapes, size-full, whose bodies are to list their constants.
    struct FactsRequest: OwnerMessage, Equatable {
        var constantsOf: [String]

        enum CodingKeys: String, CodingKey, CaseIterable {
            case constantsOf = "constants_of"
        }
    }

    /// What one reading of the program says of every function (TOOL_CONTRACTS §7.1).
    struct Facts: OwnerMessage, Equatable {
        var module: String
        var project: String?
        var program: String
        var language: String
        var imageBase: String
        var functions: [FunctionFact]

        enum CodingKeys: String, CodingKey, CaseIterable {
            case module
            case project
            case program
            case language
            case imageBase = "image_base"
            case functions
        }
    }

    /// One function. A thunk has no body here; a short body, under four instructions, lists its rows. `own_text`: the program holds words of a review that are not offered and not an entry's.
    struct FunctionFact: OwnerMessage, Equatable {
        var address: String
        var name: String
        var named: Bool
        var thunk: Bool
        var body: String?
        var rows: [FactRow]?
        var referenceBytes: String?
        var globals: [FactGlobal]
        var calls: [FactCall]
        var constants: [FactConstant]?
        var mark: FactMark?
        var ownText: Bool
        var declined: [String]

        enum CodingKeys: String, CodingKey, CaseIterable {
            case address
            case name
            case named
            case thunk
            case body
            case rows
            case referenceBytes = "reference_bytes"
            case globals
            case calls
            case constants
            case mark
            case ownText = "own_text"
            case declined
        }
    }

    /// One instruction and the targets of its references but a fallthrough.
    struct FactRow: OwnerMessage, Equatable {
        var address: String
        var bytes: String
        var references: [String]

        enum CodingKeys: String, CodingKey, CaseIterable {
            case address
            case bytes
            case references
        }
    }

    /// A datum the body reads at an offset from its entry; shared says whether its type is a shared one.
    struct FactGlobal: OwnerMessage, Equatable {
        var offset: String
        var address: String
        var name: String?
        var type: String?
        var guid: String?
        var text: String?
        var shared: Bool

        enum CodingKeys: String, CodingKey, CaseIterable {
            case offset
            case address
            case name
            case type
            case guid
            case text
            case shared
        }
    }

    /// A call or a jump out of the body, or a function's address taken, by the number of its instruction: the callee behind every thunk, or an external function's library and name.
    struct FactCall: OwnerMessage, Equatable {
        var place: Int
        var to: String?
        var external: String?

        enum CodingKeys: String, CodingKey, CaseIterable {
            case place
            case to
            case external
        }
    }

    /// A value an instruction holds that is no address; in_flow says the instruction is a call or a jump, argument_of is the function it is handed to.
    struct FactConstant: OwnerMessage, Equatable {
        var offset: String
        var operand: Int
        var value: String
        var inFlow: Bool
        var argumentOf: String?

        enum CodingKeys: String, CodingKey, CaseIterable {
            case offset
            case operand
            case value
            case inFlow = "in_flow"
            case argumentOf = "argument_of"
        }
    }

    /// The entry the project links the function to, and whether its review changed since.
    struct FactMark: OwnerMessage, Equatable {
        var id: String
        var version: Int
        var edited: Bool
        var codes: [String]?

        enum CodingKeys: String, CodingKey, CaseIterable {
            case id
            case version
            case edited
            case codes
        }
    }

    /// Ends the owner. With `force` also where the program cannot be saved: the work is given up.
    struct StopRequest: OwnerMessage, Equatable {
        var force: Bool

        enum CodingKeys: String, CodingKey, CaseIterable {
            case force
        }
    }

    /// The program is saved, and the owner ends after this answer.
    struct Stopping: OwnerMessage, Equatable {
        var stopping: Bool

        enum CodingKeys: String, CodingKey, CaseIterable {
            case stopping
        }
    }
}

extension OwnerCalls.Identity {
    init(from decoder: Decoder) throws {
        try OwnerStrict.onlyKnown(CodingKeys.self, in: decoder)
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        module = try fields.decode(String.self, forKey: .module)
        project = fields.contains(.project) ? try fields.decode(String.self, forKey: .project) : nil
        program = try fields.decode(String.self, forKey: .program)
        language = try fields.decode(String.self, forKey: .language)
        imageBase = try fields.decode(String.self, forKey: .imageBase)
    }
}

extension OwnerCalls.Hello {
    init(from decoder: Decoder) throws {
        try OwnerStrict.onlyKnown(CodingKeys.self, in: decoder)
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        module = try fields.decode(String.self, forKey: .module)
        project = fields.contains(.project) ? try fields.decode(String.self, forKey: .project) : nil
        program = try fields.decode(String.self, forKey: .program)
        language = try fields.decode(String.self, forKey: .language)
        imageBase = try fields.decode(String.self, forKey: .imageBase)
        `protocol` = try fields.decode(Int.self, forKey: .protocol)
        schema = try fields.decode(String.self, forKey: .schema)
        build = try fields.decode(Int.self, forKey: .build)
        ghidra = try fields.decode(String.self, forKey: .ghidra)
        languagePatch = fields.contains(.languagePatch) ? try fields.decode(String.self, forKey: .languagePatch) : nil
        decompilerPatch = fields.contains(.decompilerPatch) ? try fields.decode(String.self, forKey: .decompilerPatch) : nil
        functions = try fields.decode(Int.self, forKey: .functions)
        changed = try fields.decode(Bool.self, forKey: .changed)
        writes = try fields.decode(Int.self, forKey: .writes)
        leaseHolder = fields.contains(.leaseHolder) ? try fields.decode(String.self, forKey: .leaseHolder) : nil
        leaseExpiresIn = fields.contains(.leaseExpiresIn) ? try fields.decode(Int.self, forKey: .leaseExpiresIn) : nil
    }
}

extension OwnerCalls.LeaseRequest {
    init(from decoder: Decoder) throws {
        try OwnerStrict.onlyKnown(CodingKeys.self, in: decoder)
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        holder = try fields.decode(String.self, forKey: .holder)
        ttl = try fields.decode(Int.self, forKey: .ttl)
    }
}

extension OwnerCalls.Lease {
    init(from decoder: Decoder) throws {
        try OwnerStrict.onlyKnown(CodingKeys.self, in: decoder)
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        module = try fields.decode(String.self, forKey: .module)
        project = fields.contains(.project) ? try fields.decode(String.self, forKey: .project) : nil
        program = try fields.decode(String.self, forKey: .program)
        language = try fields.decode(String.self, forKey: .language)
        imageBase = try fields.decode(String.self, forKey: .imageBase)
        token = try fields.decode(String.self, forKey: .token)
        expiresIn = try fields.decode(Int.self, forKey: .expiresIn)
    }
}

extension OwnerCalls.Released {
    init(from decoder: Decoder) throws {
        try OwnerStrict.onlyKnown(CodingKeys.self, in: decoder)
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        module = try fields.decode(String.self, forKey: .module)
        project = fields.contains(.project) ? try fields.decode(String.self, forKey: .project) : nil
        program = try fields.decode(String.self, forKey: .program)
        language = try fields.decode(String.self, forKey: .language)
        imageBase = try fields.decode(String.self, forKey: .imageBase)
        released = try fields.decode(Bool.self, forKey: .released)
    }
}

extension OwnerCalls.FactsRequest {
    init(from decoder: Decoder) throws {
        try OwnerStrict.onlyKnown(CodingKeys.self, in: decoder)
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        constantsOf = try fields.decode([String].self, forKey: .constantsOf)
    }
}

extension OwnerCalls.Facts {
    init(from decoder: Decoder) throws {
        try OwnerStrict.onlyKnown(CodingKeys.self, in: decoder)
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        module = try fields.decode(String.self, forKey: .module)
        project = fields.contains(.project) ? try fields.decode(String.self, forKey: .project) : nil
        program = try fields.decode(String.self, forKey: .program)
        language = try fields.decode(String.self, forKey: .language)
        imageBase = try fields.decode(String.self, forKey: .imageBase)
        functions = try fields.decode([OwnerCalls.FunctionFact].self, forKey: .functions)
    }
}

extension OwnerCalls.FunctionFact {
    init(from decoder: Decoder) throws {
        try OwnerStrict.onlyKnown(CodingKeys.self, in: decoder)
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        address = try fields.decode(String.self, forKey: .address)
        name = try fields.decode(String.self, forKey: .name)
        named = try fields.decode(Bool.self, forKey: .named)
        thunk = try fields.decode(Bool.self, forKey: .thunk)
        body = fields.contains(.body) ? try fields.decode(String.self, forKey: .body) : nil
        rows = fields.contains(.rows) ? try fields.decode([OwnerCalls.FactRow].self, forKey: .rows) : nil
        referenceBytes = fields.contains(.referenceBytes) ? try fields.decode(String.self, forKey: .referenceBytes) : nil
        globals = try fields.decode([OwnerCalls.FactGlobal].self, forKey: .globals)
        calls = try fields.decode([OwnerCalls.FactCall].self, forKey: .calls)
        constants = fields.contains(.constants) ? try fields.decode([OwnerCalls.FactConstant].self, forKey: .constants) : nil
        mark = fields.contains(.mark) ? try fields.decode(OwnerCalls.FactMark.self, forKey: .mark) : nil
        ownText = try fields.decode(Bool.self, forKey: .ownText)
        declined = try fields.decode([String].self, forKey: .declined)
    }
}

extension OwnerCalls.FactRow {
    init(from decoder: Decoder) throws {
        try OwnerStrict.onlyKnown(CodingKeys.self, in: decoder)
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        address = try fields.decode(String.self, forKey: .address)
        bytes = try fields.decode(String.self, forKey: .bytes)
        references = try fields.decode([String].self, forKey: .references)
    }
}

extension OwnerCalls.FactGlobal {
    init(from decoder: Decoder) throws {
        try OwnerStrict.onlyKnown(CodingKeys.self, in: decoder)
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        offset = try fields.decode(String.self, forKey: .offset)
        address = try fields.decode(String.self, forKey: .address)
        name = fields.contains(.name) ? try fields.decode(String.self, forKey: .name) : nil
        type = fields.contains(.type) ? try fields.decode(String.self, forKey: .type) : nil
        guid = fields.contains(.guid) ? try fields.decode(String.self, forKey: .guid) : nil
        text = fields.contains(.text) ? try fields.decode(String.self, forKey: .text) : nil
        shared = try fields.decode(Bool.self, forKey: .shared)
    }
}

extension OwnerCalls.FactCall {
    init(from decoder: Decoder) throws {
        try OwnerStrict.onlyKnown(CodingKeys.self, in: decoder)
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        place = try fields.decode(Int.self, forKey: .place)
        to = fields.contains(.to) ? try fields.decode(String.self, forKey: .to) : nil
        external = fields.contains(.external) ? try fields.decode(String.self, forKey: .external) : nil
    }
}

extension OwnerCalls.FactConstant {
    init(from decoder: Decoder) throws {
        try OwnerStrict.onlyKnown(CodingKeys.self, in: decoder)
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        offset = try fields.decode(String.self, forKey: .offset)
        operand = try fields.decode(Int.self, forKey: .operand)
        value = try fields.decode(String.self, forKey: .value)
        inFlow = try fields.decode(Bool.self, forKey: .inFlow)
        argumentOf = fields.contains(.argumentOf) ? try fields.decode(String.self, forKey: .argumentOf) : nil
    }
}

extension OwnerCalls.FactMark {
    init(from decoder: Decoder) throws {
        try OwnerStrict.onlyKnown(CodingKeys.self, in: decoder)
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        id = try fields.decode(String.self, forKey: .id)
        version = try fields.decode(Int.self, forKey: .version)
        edited = try fields.decode(Bool.self, forKey: .edited)
        codes = fields.contains(.codes) ? try fields.decode([String].self, forKey: .codes) : nil
    }
}

extension OwnerCalls.StopRequest {
    init(from decoder: Decoder) throws {
        try OwnerStrict.onlyKnown(CodingKeys.self, in: decoder)
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        force = try fields.decode(Bool.self, forKey: .force)
    }
}

extension OwnerCalls.Stopping {
    init(from decoder: Decoder) throws {
        try OwnerStrict.onlyKnown(CodingKeys.self, in: decoder)
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        stopping = try fields.decode(Bool.self, forKey: .stopping)
    }
}
