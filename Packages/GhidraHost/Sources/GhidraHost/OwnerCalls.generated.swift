// Written by Scripts/owner-calls.py from owner-calls.json. Change that file, not this one.
import AgentKit
import Foundation

/// The calls of a module's owner and what they carry (`Design/TOOL_CONTRACTS.md` §5).
enum OwnerCalls {
    /// What both sides must agree on: an owner that says another is replaced.
    static let schema = "7a0b8cc65fcf"

    static let hello = OwnerCall<OwnerNothing, Hello>(
        name: "hello", method: "GET", path: "/v1/hello")
    static let takeLease = OwnerCall<LeaseRequest, Lease>(
        name: "takeLease", method: "POST", path: "/v1/lease")
    static let releaseLease = OwnerCall<OwnerNothing, Released>(
        name: "releaseLease", method: "DELETE", path: "/v1/lease")
    static let stop = OwnerCall<OwnerNothing, Stopping>(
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
        var modification: Int
        var writes: Int
        var writesLost: String?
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
            case modification
            case writes
            case writesLost = "writes_lost"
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

    /// The owner saves and ends after this answer.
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
        modification = try fields.decode(Int.self, forKey: .modification)
        writes = try fields.decode(Int.self, forKey: .writes)
        writesLost = fields.contains(.writesLost) ? try fields.decode(String.self, forKey: .writesLost) : nil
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

extension OwnerCalls.Stopping {
    init(from decoder: Decoder) throws {
        try OwnerStrict.onlyKnown(CodingKeys.self, in: decoder)
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        stopping = try fields.decode(Bool.self, forKey: .stopping)
    }
}
