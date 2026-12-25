import Foundation

/// A number the artifact spells as hexadecimal, e.g. `"0x4BF"`.
///
/// A type rather than a string because it is used for comparison and for
/// mapping into the module; a malformed one must be refused at the boundary,
/// not printed in a listing as if it were an address.
public struct CodeAddress: Codable, Hashable, Sendable, Comparable, CustomStringConvertible {
    public let value: UInt64

    public init(_ value: UInt64) {
        self.value = value
    }

    public init?(hex text: String) {
        var text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if text.hasPrefix("0x") || text.hasPrefix("0X") {
            text.removeFirst(2)
        }
        guard !text.isEmpty, text.count <= 16,
              text.allSatisfy({ $0.isHexDigit }),
              let value = UInt64(text, radix: 16)
        else { return nil }
        self.value = value
    }

    public var description: String {
        "0x" + String(value, radix: 16, uppercase: true)
    }

    public static func < (lhs: CodeAddress, rhs: CodeAddress) -> Bool {
        lhs.value < rhs.value
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let text = try container.decode(String.self)
        guard let address = CodeAddress(hex: text) else {
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "\(text) is not a code address")
        }
        self = address
    }

    /// As the exporter writes it: `0x` and the hex digits.
    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(description)
    }
}

/// How far a review has got with a function (v7).
///
/// The exporter writes it per function, so the panel can group a module by
/// what still lacks work. An artifact from before v7 has no level: nothing
/// is known about those functions, and they are shown as unrecorded rather
/// than guessed into `decompiled`.
public enum ReviewLevel: String, Decodable, Sendable, CaseIterable {
    /// No gap remains: a plate, a step comment (not in a function of at
    /// most 48 instructions), and real names and types
    /// for every parameter and local.
    case full
    /// Some work is done, but at least one gap remains.
    case partial
    /// Nothing of the review: a placeholder name and nothing else.
    case decompiled
    /// A link to a registry entry. Never stored: a reader says it of a function
    /// it read through the registry (`LibraryView`).
    case library
    /// An external function or a thunk: the exporter writes no C for it.
    case noBody = "no_body"
    /// A stub (v11): the body does nothing — only the prologue and the
    /// epilogue, or one call of another stub — or a review marked it so.
    case stub
}

/// Whose library a registry function is: the code a module links in rather than
/// its own, by the vendor that ships it.
public enum LibraryKind: String, Codable, Sendable, CaseIterable {
    /// EDK2's own libraries: BaseMemoryLib, HobLib, PeiServicesLib, …
    case edk2
    /// AMD's platform code, AGESA: its I/O, assert and debug routines.
    case amd
    /// Intel's platform code, FSP and its Reference Code.
    case intel
    /// ITE's EC firmware code: its chip support libraries (an EC module's).
    case ite
    /// The compiler's own runtime an EC image links in: the Andes NDS32
    /// toolchain's libgcc/newlib routines (memcpy, division helpers), Keil
    /// C51's `?C?` routines in an 8051 image (`?C?CCASE`, `?C?IMUL`).
    case toolchain
}

/// The typed form of `code.json` (`Skills/ghidra-review/reference/code-artifact.md`).
///
/// The artifact is the one-time result of Ghidra reading a module. This type is
/// a reader: it keeps what the panel and an agent ask for, validates the fields
/// they rely on, and ignores fields a later exporter may add. An artifact whose
/// `script_version` this reader does not know is refused rather than read
/// halfway.
public struct CodeArtifact: Decodable, Equatable, Sendable {
    /// The exporter versions this reader understands. A new exporter writes a
    /// new number; an old artifact stays readable beside it.
    ///
    /// 3 has the same shape as 2. It keeps UTF-16 strings, which 2 dropped,
    /// and names `ReportStatusCode` candidates only in a 32-bit image. 4 adds,
    /// all optional: where each function's name came from, the decompiled C's
    /// spans (what each token is, and what a call or a global names), and the
    /// named data — the GUIDs, service tables and interfaces the UEFI pass
    /// named.
    ///
    /// 5 follows each port write back to the call that supplies its value:
    /// `post_codes` are the writes to port 0x80 with the value and the
    /// wrappers it went through, `port_writes` the other ports, and each
    /// function's `c_sites` place its calls in the C. Later, and optional:
    /// `equates` — the names a review gave its constants, with the enum each
    /// is a member of and what it stands for — `types`, the C of the types
    /// the decompiled C names, and each function's `c_fields`.
    ///
    /// 6 adds one span kind: a call the processor model makes into one of its
    /// own named operations (x86's `InterruptDescriptorTableRegister` for
    /// SIDT) is written as `pcode` instead of a function with no target.
    ///
    /// 7 adds each function's review level and the gaps that keep it from
    /// full (`review_level`, `review_gaps`). Both are optional: an older
    /// artifact has no level, and its functions are shown as not recorded.
    ///
    /// 8 adds a library function's `library_kind`: EDK2, AMD AGESA or Intel
    /// FSP/RC. Optional: a library function without it is shown as a
    /// library whose kind was not recorded.
    ///
    /// 9 adds a function's `library_entry`: the library registry entry it was
    /// matched with, the entry's version, and whether the function is that
    /// entry. Optional: a function without it is not in the registry.
    ///
    /// 10 adds a function's `body`, the key the library registry knows it by,
    /// so a reader finds the one description of a library function from the
    /// artifact alone. Optional: an older artifact finds it by `library_entry`.
    ///
    /// 12 adds, to a `c_fields` entry that names a bit field, where its bits
    /// are as Ghidra laid them out: the byte its storage starts at, the
    /// first bit and the count. Optional: an older entry is a field whose
    /// bits are not recorded.
    ///
    /// 13 writes a one-byte type's fields without the `/* 0x00 */` offset
    /// column: they all lie at 0. A reader takes a field line without it as
    /// one at offset 0.
    ///
    /// 14 marks a chip's register in the C — a volatile global the decompiler
    /// prints in its special colour — as a `global` span with its address, as
    /// any other global. Nothing to read differently: an older C leaves the
    /// register unmarked.
    public static let supportedScriptVersions: Set<Int> = [2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14]

    public let scriptVersion: Int
    public let ghidra: String
    public let program: Program?
    public let blocks: [Block]
    public let strings: [StringEntry]
    public internal(set) var functions: [Function]
    /// Before v5, every OUT instruction, as it reads; from v5, the writes to
    /// port 0x80 — and to a port the analysis could not tell — at the place
    /// that supplies the value.
    public internal(set) var postCodes: [PostCode]
    /// The writes to every other port (v5): CMOS, PCI configuration, the
    /// keyboard controller.
    public internal(set) var portWrites: [PostCode]
    public internal(set) var statusCodeCalls: [StatusCodeCall]
    /// Named data, from v4 on: what the UEFI pass named, and what the image's
    /// own symbols did. Empty for an older artifact.
    public let symbols: [Symbol]
    /// The names a review gave the constants instructions hold — an I/O
    /// port, an MSR, a register bit — and what each stands for. Empty when
    /// the exporter wrote none.
    public let equates: [Equate]
    /// The types the decompiled C names, as C, with their comments. Empty
    /// when the exporter wrote none.
    public let types: [TypeDefinition]
    /// The groups a review put the module's code in — the functions, global
    /// variables and types of one subsystem, with what it does. Empty when
    /// the review made none, or the exporter wrote none.
    public let groups: [Group]

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let version = try container.decode(Int.self, forKey: .scriptVersion)
        guard Self.supportedScriptVersions.contains(version) else {
            throw CodeArtifactError.unsupportedVersion(version)
        }
        scriptVersion = version
        ghidra = try container.decodeIfPresent(String.self, forKey: .ghidra) ?? "unknown"
        program = try container.decodeIfPresent(Program.self, forKey: .program)
        blocks = try container.decodeIfPresent([Block].self, forKey: .blocks) ?? []
        strings = try container.decodeIfPresent([StringEntry].self, forKey: .strings) ?? []
        functions = try container.decodeIfPresent([Function].self, forKey: .functions) ?? []
        postCodes = try container.decodeIfPresent([PostCode].self, forKey: .postCodes) ?? []
        portWrites = try container.decodeIfPresent([PostCode].self, forKey: .portWrites) ?? []
        let calls = try container.decodeIfPresent(
            [StatusCodeCall].self, forKey: .statusCodeCalls) ?? []
        // The v2 exporter took any call through `[reg + 0x58]` for
        // ReportStatusCode. That is the slot in the 32-bit PEI services table
        // only; in a 64-bit image it is Boot Services' SetTimer or Runtime
        // Services' SetVariable, so the list is noise and is not shown.
        statusCodeCalls = version == 2 && (program?.is64Bit ?? false) ? [] : calls
        symbols = try container.decodeIfPresent([Symbol].self, forKey: .symbols) ?? []
        equates = try container.decodeIfPresent([Equate].self, forKey: .equates) ?? []
        types = try container.decodeIfPresent([TypeDefinition].self, forKey: .types) ?? []
        // An artifact exported before functions and types joined the groups
        // names its groups of variables `variable_groups`.
        groups = try container.decodeIfPresent([Group].self, forKey: .groups)
            ?? container.decodeIfPresent([Group].self, forKey: .variableGroups) ?? []
    }

    private enum CodingKeys: String, CodingKey {
        case scriptVersion = "script_version"
        case ghidra, program, blocks, strings, functions
        case postCodes = "post_codes"
        case portWrites = "port_writes"
        case statusCodeCalls = "status_code_calls"
        case symbols, equates, types, groups
        case variableGroups = "variable_groups"
    }

    /// What a review put together, as a source file would hold it: the
    /// group's name, what the subsystem does, and its members — functions
    /// by entry, global variables by address, types and enums by name.
    public struct Group: Decodable, Equatable, Sendable {
        public let name: String
        public let description: String?
        public let functions: [CodeAddress]
        public let variables: [CodeAddress]
        public let types: [String]

        public init(name: String, description: String?, functions: [CodeAddress] = [],
                    variables: [CodeAddress] = [], types: [String] = []) {
            self.name = name
            self.description = description
            self.functions = functions
            self.variables = variables
            self.types = types
        }

        public init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            name = try container.decode(String.self, forKey: .name)
            description = try container.decodeIfPresent(String.self, forKey: .description)
            functions = try container.decodeIfPresent([CodeAddress].self, forKey: .functions) ?? []
            // A group of variables alone listed them as `addresses`.
            variables = try container.decodeIfPresent([CodeAddress].self, forKey: .variables)
                ?? container.decodeIfPresent([CodeAddress].self, forKey: .addresses) ?? []
            types = try container.decodeIfPresent([String].self, forKey: .types) ?? []
        }

        private enum CodingKeys: String, CodingKey {
            case name, description, functions, variables, addresses, types
        }
    }

    /// What Ghidra says about the program it read. `sha256` is the hash of the
    /// **converted** PE the loader saw, not the firmware module's hash; the
    /// module key comes from the manifest, not from here.
    public struct Program: Decodable, Equatable, Sendable {
        public let name: String?
        public let language: String?
        public let imageBase: CodeAddress?
        public let sha256: String?
        public let executable: String?

        public init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            name = try container.decodeIfPresent(String.self, forKey: .name)
            language = try container.decodeIfPresent(String.self, forKey: .language)
            imageBase = try container.decodeIfPresent(CodeAddress.self, forKey: .imageBase)
            sha256 = try container.decodeIfPresent(String.self, forKey: .sha256)
            executable = try container.decodeIfPresent(String.self, forKey: .executable)
        }

        private enum CodingKeys: String, CodingKey {
            case name, language, sha256, executable
            case imageBase = "image_base"
        }

        /// Whether Ghidra's language id names a 64-bit processor
        /// (`x86:LE:64:default`). An unknown language is not assumed to be.
        public var is64Bit: Bool {
            guard let language else { return false }
            let parts = language.split(separator: ":")
            return parts.count >= 3 && parts[2] == "64"
        }
    }

    /// One memory block Ghidra built. `end` is Ghidra's inclusive end; the
    /// module layout is read from the original headers, not from here.
    public struct Block: Decodable, Equatable, Sendable {
        public let name: String
        public let start: CodeAddress
        public let end: CodeAddress
        public let executable: Bool
        public let initialized: Bool

        public init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            name = try container.decode(String.self, forKey: .name)
            start = try container.decode(CodeAddress.self, forKey: .start)
            end = try container.decode(CodeAddress.self, forKey: .end)
            executable = try container.decodeIfPresent(Bool.self, forKey: .executable) ?? false
            initialized = try container.decodeIfPresent(Bool.self, forKey: .initialized) ?? false
        }

        private enum CodingKeys: String, CodingKey {
            case name, start, end, executable, initialized
        }
    }

    /// A string Ghidra defined, at its address.
    public struct StringEntry: Decodable, Equatable, Sendable {
        public let address: CodeAddress
        public let type: String
        public let value: String

        public init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            address = try container.decode(CodeAddress.self, forKey: .address)
            type = try container.decodeIfPresent(String.self, forKey: .type) ?? "string"
            value = try container.decode(String.self, forKey: .value)
        }

        private enum CodingKeys: String, CodingKey {
            case address, type, value
        }
    }

    /// One function, its callers and callees, its decompiled C if Ghidra
    /// produced any, and its instructions in address order.
    public struct Function: Decodable, Equatable, Sendable {
        /// Whether this holds only what the index says of the function.
        public var codeIsPending: Bool { fingerprint != nil }

        /// What the function reads as, with or without its code at hand: two
        /// functions that read alike have the same one.
        public var readingFingerprint: String {
            fingerprint ?? CodeArtifact.fingerprint(name: name, signature: signature, c: c)
        }

        public let entry: CodeAddress
        public internal(set) var name: String
        public let size: Int?
        public internal(set) var signature: String?
        public let external: Bool
        public let thunk: Bool
        public let callers: [CodeAddress]
        public let callees: [CodeAddress]
        public internal(set) var c: String?
        /// What each token of `c` is, from v4 on; empty before.
        public internal(set) var cSpans: [CSpan]
        /// Where each call is made, by the call's own address (v5): the place
        /// of an instruction of the listing in the C.
        public internal(set) var cSites: [CSite]
        /// Where each structure field is named in `c`: the structure and the
        /// field's offset in it.
        public internal(set) var cFields: [CField]
        /// The one line of `c` that stands for the blocks the decompiler
        /// left out as unreachable, when there were two or more; nil
        /// otherwise.
        public internal(set) var cUnreachable: CUnreachable?
        /// Where the name came from (v4): `DEFAULT` for Ghidra's FUN_
        /// placeholder, `ANALYSIS` for the UEFI pass, `IMPORTED` for the
        /// image's own symbols, `USER_DEFINED` for a person's.
        public internal(set) var nameSource: String?
        /// Why the UEFI pass gave the name, in the pass's words.
        public internal(set) var nameReason: String?
        /// Why the signature is what it is, apart from the name's reason.
        public internal(set) var signatureReason: String?
        /// A review placed the parameters itself, past what a calling convention gives.
        public internal(set) var customStorage: Bool?
        /// How far the review has got (v7); nil when the artifact predates
        /// it or names a level this reader does not know.
        public internal(set) var reviewLevel: ReviewLevel?
        /// What keeps the function from `full` (v7): a subset of `name`,
        /// `plate`, `comments`, `params`, `locals`. Empty for a library
        /// function, for a `no_body` one, and before v7.
        public internal(set) var reviewGaps: [String]
        /// A stub no call, table slot or data reference reaches (v11).
        public internal(set) var unused: Bool?
        /// The registry number a link stores; nil for a function of the module.
        public let registryNumber: String?
        /// Whose library the entry says it is. Set by `LibraryView`, never stored.
        public internal(set) var libraryKind: LibraryKind?
        /// The entry a link reads from. Set by `LibraryView`, never stored.
        public internal(set) var libraryEntry: LibraryEntry?
        /// This reading's C is the registry entry's, not the artifact's own. Set
        /// by `LibraryView`, never stored.
        public internal(set) var textFromRegistry = false
        /// Names in that C still carrying the publisher's address, no place for
        /// them here being known. Set by `LibraryView`, never stored.
        public internal(set) var publisherAddresses: [String] = []
        /// The equates the registry's C prints, at this module's addresses: what
        /// a printed name means is the entry's. Set by `LibraryView`, never stored.
        public internal(set) var entryEquates: [Equate] = []
        /// Its registry entry could not be read, so this is the artifact's own
        /// text. Set by `LibraryView`, never stored.
        public internal(set) var textUnavailable = false
        /// What the index of a cut artifact says the function reads as, when
        /// this is that entry and not the function: its code has yet to be read.
        public let fingerprint: String?
        public internal(set) var instructions: [Instruction]
        /// A link's addresses for what its code names outside itself: a registry
        /// number or a datum's label, each to where it is in this module.
        public let targets: [String: CodeAddress]
        /// The key the library registry knows this body by (v10):
        /// `<size>-<full>-<specific>`. Nil for a body too short to key, an
        /// external, a thunk, and before v10.
        public let body: String?
        /// A digest of the bytes the body's data references point at: two bodies
        /// with one key can differ here, since the key masks the operand. Nil
        /// for a body with none, and before the exporter wrote it.
        public let referenceBytes: String?
        /// The module globals the body reads and their types
        /// (`LibraryGlobal`). Nil before the exporter wrote them.
        public let globals: [LibraryGlobal]?

        /// Whether the name is Ghidra's placeholder rather than evidence.
        public var hasPlaceholderName: Bool {
            nameSource == "DEFAULT" || (nameSource == nil && name.hasPrefix("FUN_"))
        }

        public init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            entry = try container.decode(CodeAddress.self, forKey: .entry)
            registryNumber = try container.decodeIfPresent(String.self, forKey: .registryNumber)
            // A link has no name of its own, and no other field that describes it.
            let isLink = registryNumber != nil
            name = try isLink ? "FUN_" + (LibraryView.hex(entry, width: 8) ?? String(entry.value, radix: 16))
                : container.decode(String.self, forKey: .name)
            size = try container.decodeIfPresent(Int.self, forKey: .size)
            signature = try isLink ? nil : container.decodeIfPresent(String.self, forKey: .signature)
            external = try container.decodeIfPresent(Bool.self, forKey: .external) ?? false
            thunk = try container.decodeIfPresent(Bool.self, forKey: .thunk) ?? false
            callers = try container.decodeIfPresent([CodeAddress].self, forKey: .callers) ?? []
            callees = try container.decodeIfPresent([CodeAddress].self, forKey: .callees) ?? []
            targets = try container.decodeIfPresent([String: CodeAddress].self, forKey: .targets) ?? [:]
            c = try isLink ? nil : container.decodeIfPresent(String.self, forKey: .c)
            cSpans = try isLink ? [] : container.decodeIfPresent([CSpan].self, forKey: .cSpans) ?? []
            cSites = try isLink ? [] : container.decodeIfPresent([CSite].self, forKey: .cSites) ?? []
            cFields = try isLink ? [] : container.decodeIfPresent([CField].self, forKey: .cFields) ?? []
            cUnreachable = try isLink ? nil : container.decodeIfPresent(CUnreachable.self, forKey: .cUnreachable)
            nameSource = try isLink ? "DEFAULT" : container.decodeIfPresent(String.self, forKey: .nameSource)
            nameReason = try isLink ? nil : container.decodeIfPresent(String.self, forKey: .nameReason)
            signatureReason = try isLink ? nil : container.decodeIfPresent(String.self, forKey: .signatureReason)
            customStorage = try isLink ? nil : container.decodeIfPresent(Bool.self, forKey: .customStorage)
            // Decoded as the raw string so an unknown level is nil, not a
            // refusal of the whole artifact: a later exporter may add one. No
            // stored function is at the `library` level: a reader says that of a link.
            let level = try isLink ? nil : container.decodeIfPresent(String.self, forKey: .reviewLevel)
            reviewLevel = level == ReviewLevel.library.rawValue ? nil : level.flatMap(ReviewLevel.init(rawValue:))
            reviewGaps = try isLink ? [] : container.decodeIfPresent([String].self, forKey: .reviewGaps) ?? []
            unused = try isLink ? nil : container.decodeIfPresent(Bool.self, forKey: .unused)
            fingerprint = try container.decodeIfPresent(String.self, forKey: .fingerprint)
            body = try container.decodeIfPresent(String.self, forKey: .body)
            referenceBytes = try container.decodeIfPresent(String.self, forKey: .referenceBytes)
            globals = try container.decodeIfPresent([LibraryGlobal].self, forKey: .globals)
            instructions = try container.decodeIfPresent(
                [Instruction].self, forKey: .instructions) ?? []
        }

        private enum CodingKeys: String, CodingKey {
            case entry, name, size, signature, external, thunk
            case callers, callees, c, instructions
            case cSpans = "c_spans"
            case cSites = "c_sites"
            case cFields = "c_fields"
            case cUnreachable = "c_unreachable"
            case nameSource = "name_source"
            case nameReason = "name_reason"
            case signatureReason = "signature_reason"
            case customStorage = "custom_storage"
            case reviewLevel = "review_level"
            case reviewGaps = "review_gaps"
            case unused
            case registryNumber = "registry"
            case targets
            case fingerprint, body, globals
            case referenceBytes = "reference_bytes"
        }
    }

    /// The registry entry a link reads from.
    public struct LibraryEntry: Equatable, Sendable {
        public let id: String
        public let version: Int
        /// The assert codes this body holds where the entry's first body holds others.
        public let codes: [String]

        init(id: String, version: Int, codes: [String]) {
            self.id = id
            self.version = version
            self.codes = codes
        }
    }

    /// One token of the decompiled C: where it is (UTF-16 units into `c`),
    /// what it is, and — for a called function or a global — the address it
    /// names. Written as `[start, length, kind]` or `[start, length, kind,
    /// target]`.
    public struct CSpan: Decodable, Equatable, Sendable {
        public enum Kind: String, Sendable {
            case keyword, comment, type, constant, parameter, local, function, global
            /// A call the processor model makes into a named operation of its
            /// own — x86's SIDT — with no function behind the name.
            case pcode
        }

        public let start: Int
        public let length: Int
        /// Nil for a kind this reader does not know: the span is not drawn.
        public let kind: Kind?
        public let target: CodeAddress?

        public init(start: Int, length: Int, kind: Kind?, target: CodeAddress?) {
            self.start = start
            self.length = length
            self.kind = kind
            self.target = target
        }

        public init(from decoder: Decoder) throws {
            var container = try decoder.unkeyedContainer()
            start = try container.decode(Int.self)
            length = try container.decode(Int.self)
            kind = Kind(rawValue: try container.decode(String.self))
            target = container.isAtEnd ? nil : try container.decodeIfPresent(CodeAddress.self)
            guard start >= 0, length > 0 else {
                throw DecodingError.dataCorruptedError(
                    in: container, debugDescription: "a span must have a place and a length")
            }
        }
    }

    /// The called name of a call in the C and the call's address, written as
    /// `[start, length, address]` in UTF-16 units into `c`.
    public struct CSite: Decodable, Equatable, Sendable {
        public let start: Int
        public let length: Int
        public let address: CodeAddress

        public init(from decoder: Decoder) throws {
            var container = try decoder.unkeyedContainer()
            start = try container.decode(Int.self)
            length = try container.decode(Int.self)
            address = try container.decode(CodeAddress.self)
            guard start >= 0, length > 0 else {
                throw DecodingError.dataCorruptedError(
                    in: container, debugDescription: "a site must have a place and a length")
            }
        }
    }

    /// The blocks Ghidra's decompiler removed as unreachable — with the
    /// values it knows, no path runs them — and the line of the C that says
    /// so, written as `[start, length, [address, …]]`. The instructions are
    /// still in the listing; only the C leaves them out.
    public struct CUnreachable: Decodable, Equatable, Sendable {
        public let start: Int
        public let length: Int
        /// The removed blocks' first addresses, in the decompiler's order.
        public let blocks: [CodeAddress]

        public init(from decoder: Decoder) throws {
            var container = try decoder.unkeyedContainer()
            start = try container.decode(Int.self)
            length = try container.decode(Int.self)
            blocks = try container.decode([CodeAddress].self)
            guard start >= 0, length > 0 else {
                throw DecodingError.dataCorruptedError(
                    in: container, debugDescription: "the line must have a place and a length")
            }
        }
    }

    /// A structure field named in the C, written as `[start, length, type,
    /// offset]`: UTF-16 units into `c`, the structure's name, and the
    /// field's offset in it.
    public struct CField: Decodable, Equatable, Sendable {
        public let start: Int
        public let length: Int
        public let type: String
        public let offset: Int
        /// A bit field's bits, as Ghidra laid them out by the compiler's
        /// rules; nil for a field that is not one, or one an older exporter
        /// wrote.
        public let bits: BitPlace?

        /// Where a bit field's bits are: `storage` is the byte its storage
        /// unit starts at in the type, `first` the lowest bit counted from
        /// that unit's least significant bit, `count` how many.
        public struct BitPlace: Equatable, Sendable {
            public let storage: Int
            public let first: Int
            public let count: Int

            public init(storage: Int, first: Int, count: Int) {
                self.storage = storage
                self.first = first
                self.count = count
            }
        }

        public init(start: Int, length: Int, type: String, offset: Int, bits: BitPlace? = nil) {
            self.start = start
            self.length = length
            self.type = type
            self.offset = offset
            self.bits = bits
        }

        public init(from decoder: Decoder) throws {
            var container = try decoder.unkeyedContainer()
            start = try container.decode(Int.self)
            length = try container.decode(Int.self)
            type = try container.decode(String.self)
            offset = try container.decode(Int.self)
            guard start >= 0, length > 0, offset >= 0 else {
                throw DecodingError.dataCorruptedError(
                    in: container, debugDescription: "a field must have a place, a length and an offset")
            }
            if !container.isAtEnd {
                let storage = try container.decode(Int.self), first = try container.decode(Int.self)
                let count = try container.decode(Int.self)
                guard storage >= 0, first >= 0, count > 0 else {
                    throw DecodingError.dataCorruptedError(
                        in: container, debugDescription: "a bit field must have a storage, a first bit and a count")
                }
                bits = BitPlace(storage: storage, first: first, count: count)
            } else {
                bits = nil
            }
        }
    }

    /// A name a review gave a constant: an I/O port, an MSR, a register bit.
    /// `comment` is what the name stands for and where it is known from, as
    /// the enum member it belongs to says; `references` are the operands
    /// that hold it, by instruction address and operand index.
    public struct Equate: Decodable, Equatable, Sendable {
        public struct Use: Equatable, Sendable {
            public let address: CodeAddress
            public let operand: Int
        }

        public let name: String
        public let value: UInt64
        /// The enum the name is a member of; nil for a bare name.
        public let enumName: String?
        public let comment: String?
        public let references: [Use]

        init(name: String, value: UInt64, enumName: String?, comment: String?, references: [Use]) {
            self.name = name
            self.value = value
            self.enumName = enumName
            self.comment = comment
            self.references = references
        }

        public init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            name = try container.decode(String.self, forKey: .name)
            value = try container.decode(CodeAddress.self, forKey: .value).value
            enumName = try container.decodeIfPresent(String.self, forKey: .enumName)
            comment = try container.decodeIfPresent(String.self, forKey: .comment)
            var list = try container.nestedUnkeyedContainer(forKey: .references)
            var uses: [Use] = []
            while !list.isAtEnd {
                var pair = try list.nestedUnkeyedContainer()
                uses.append(Use(address: try pair.decode(CodeAddress.self), operand: try pair.decode(Int.self)))
            }
            references = uses
        }

        private enum CodingKeys: String, CodingKey {
            case name, value, comment, references
            case enumName = "enum"
        }
    }

    /// A type the C names, as C: every field with its offset and comment.
    public struct TypeDefinition: Decodable, Equatable, Sendable {
        public let name: String
        /// Where Ghidra keeps it: `/ByteRipper/…` for a review's, the EDK2
        /// archive's category for one of EDK2's.
        public let path: String?
        /// `struct`, `union`, `enum`, `typedef`, `function`.
        public let kind: String
        public let size: Int
        public let description: String?
        public let c: String
        /// Taken from the shared review types: a library's type, not the
        /// module's (TOOL_CONTRACTS §16.1). False in an artifact from before.
        public let shared: Bool
        /// The shared type's library (`edk2`, `amd`, `board:NM-D562`, …); nil
        /// for one shared before every type had one.
        public let library: String?
        /// A shared type this module wrote the archive's version of: it
        /// counts against this review until complete (§16.1 L4).
        public let written: Bool
        /// The library's type an own type was withdrawn as (§16.1 L3): this
        /// review's unfinished work until what uses it is retyped.
        public let isLibraryType: String?

        public init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            name = try container.decode(String.self, forKey: .name)
            shared = try container.decodeIfPresent(Bool.self, forKey: .shared) ?? false
            library = try container.decodeIfPresent(String.self, forKey: .library)
            written = try container.decodeIfPresent(Bool.self, forKey: .written) ?? false
            isLibraryType = try container.decodeIfPresent(String.self, forKey: .isLibraryType)
            path = try container.decodeIfPresent(String.self, forKey: .path)
            kind = try container.decodeIfPresent(String.self, forKey: .kind) ?? "builtin"
            size = try container.decodeIfPresent(Int.self, forKey: .size) ?? 0
            description = try container.decodeIfPresent(String.self, forKey: .description)
            c = try container.decode(String.self, forKey: .c)
        }

        private enum CodingKeys: String, CodingKey {
            case name, path, kind, size, description, c, shared, library, written
            case isLibraryType = "is"
        }
    }

    /// A named place in the module's data (v4).
    public struct Symbol: Decodable, Equatable, Sendable {
        public let address: CodeAddress
        public let name: String
        public let type: String?
        public let source: String?
        public let reason: String?
        /// What a review wrote at the datum — its plate, pre, end-of-line or
        /// repeatable comment: what the name stands for.
        public let comment: String?

        public init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            address = try container.decode(CodeAddress.self, forKey: .address)
            name = try container.decode(String.self, forKey: .name)
            type = try container.decodeIfPresent(String.self, forKey: .type)
            source = try container.decodeIfPresent(String.self, forKey: .source)
            reason = try container.decodeIfPresent(String.self, forKey: .reason)
            comment = try container.decodeIfPresent(String.self, forKey: .comment)
        }

        private enum CodingKeys: String, CodingKey {
            case address, name, type, source, reason, comment
        }
    }

    /// One instruction: its address, the bytes as stored in the image, and
    /// what Ghidra made of them. `bytes` is empty when Ghidra could not read
    /// them; the listing still has its text.
    public struct Instruction: Decodable, Equatable, Sendable {
        public let address: CodeAddress
        public let bytes: [UInt8]
        public let mnemonic: String?
        public let text: String
        public let flow: String?
        public let references: [Reference]

        public init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            address = try container.decode(CodeAddress.self, forKey: .address)
            let rawBytes = try container.decodeIfPresent(String.self, forKey: .bytes) ?? ""
            guard let parsed = Self.parseBytes(rawBytes) else {
                throw DecodingError.dataCorruptedError(
                    forKey: .bytes, in: container,
                    debugDescription: "\(rawBytes) is not a byte string")
            }
            bytes = parsed
            mnemonic = try container.decodeIfPresent(String.self, forKey: .mnemonic)
            text = try container.decode(String.self, forKey: .text)
            flow = try container.decodeIfPresent(String.self, forKey: .flow)
            references = try container.decodeIfPresent(
                [Reference].self, forKey: .references) ?? []
        }

        private static func parseBytes(_ text: String) -> [UInt8]? {
            let tokens = text.split(whereSeparator: { $0.isWhitespace })
            if tokens.isEmpty { return [] }
            var bytes: [UInt8] = []
            bytes.reserveCapacity(tokens.count)
            for token in tokens {
                guard token.count == 2, let byte = UInt8(token, radix: 16) else {
                    return nil
                }
                bytes.append(byte)
            }
            return bytes
        }

        private enum CodingKeys: String, CodingKey {
            case address, bytes, mnemonic, text, flow, references
        }
    }

    /// A non-fallthrough reference from an instruction.
    public struct Reference: Decodable, Equatable, Sendable {
        public let to: CodeAddress
        public let type: String

        public init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            to = try container.decode(CodeAddress.self, forKey: .to)
            type = try container.decodeIfPresent(String.self, forKey: .type) ?? ""
        }

        private enum CodingKeys: String, CodingKey {
            case to, type
        }
    }

    /// A write to an I/O port. Before v5 an OUT instruction as it reads, its
    /// `port` the operand (`DX` mostly). From v5 the place that supplies the
    /// value — the OUT itself, or the call of IoWrite8, of a PostCode(), of a
    /// halt routine that writes it — with the port and the value as numbers
    /// when the code says them, and what is left when it does not.
    public struct PostCode: Decodable, Equatable, Sendable {
        /// Why a port or a value is missing (v5).
        public enum Unresolved: String, Sendable {
            /// The function writes a port its caller names, and no caller
            /// was found: a service another module calls through a table.
            case portParameter = "port-parameter"
            case portComputed = "port-computed"
            /// The value comes from a caller that was not found.
            case valueParameter = "value-parameter"
            /// The value is worked out at run time: a table, a loop, a read.
            case valueComputed = "value-computed"
        }

        /// A function the value went through on its way to the OUT,
        /// innermost last.
        public struct Wrapper: Decodable, Equatable, Sendable {
            public let function: CodeAddress
            public let name: String?
        }

        public let address: CodeAddress
        public let function: CodeAddress?
        public let port: String
        /// The value written (v5); nil when the code does not say it.
        public let value: UInt64?
        /// The width of the write in bytes (v5).
        public let width: Int?
        public let unresolved: Unresolved?
        /// A helper's branch chooses between this and other rows of the same
        /// call, and the call's arguments do not say which (§19 P4).
        public let branchUndecided: Bool
        /// The functions between this place and the OUT, outermost first.
        public let via: [Wrapper]
        public internal(set) var text: String

        /// The port as a number, when it is one.
        public var portNumber: UInt64? {
            port.lowercased().hasPrefix("0x") ? UInt64(port.dropFirst(2), radix: 16) : nil
        }

        public init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            address = try container.decode(CodeAddress.self, forKey: .address)
            function = try container.decodeIfPresent(CodeAddress.self, forKey: .function)
            port = try container.decodeIfPresent(String.self, forKey: .port) ?? ""
            value = try container.decodeIfPresent(String.self, forKey: .value).flatMap { text in
                text.lowercased().hasPrefix("0x") ? UInt64(text.dropFirst(2), radix: 16) : UInt64(text)
            }
            width = try container.decodeIfPresent(Int.self, forKey: .width)
            unresolved = try container.decodeIfPresent(String.self, forKey: .unresolved).flatMap(Unresolved.init)
            branchUndecided = try container.decodeIfPresent(Bool.self, forKey: .branchUndecided) ?? false
            via = try container.decodeIfPresent([Wrapper].self, forKey: .via) ?? []
            text = try container.decodeIfPresent(String.self, forKey: .text) ?? ""
        }

        private enum CodingKeys: String, CodingKey {
            case address, function, port, value, width, unresolved, via, text
            case branchUndecided = "branch_undecided"
        }
    }

    /// A call through a table entry that may be `ReportStatusCode`. A
    /// candidate, not a conclusion; the context is what says whether it is.
    public struct StatusCodeCall: Decodable, Equatable, Sendable {
        public let address: CodeAddress
        public let function: CodeAddress?
        public internal(set) var text: String
        public internal(set) var context: [String]

        public init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            address = try container.decode(CodeAddress.self, forKey: .address)
            function = try container.decodeIfPresent(CodeAddress.self, forKey: .function)
            text = try container.decode(String.self, forKey: .text)
            context = try container.decodeIfPresent([String].self, forKey: .context) ?? []
        }

        private enum CodingKeys: String, CodingKey {
            case address, function, text, context
        }
    }
}

extension CodeArtifact {
    /// Each function's review gaps by its entry, in the analysis's words:
    /// what `review_gaps` recorded at the publish, and `return` when the
    /// prototype's return type is still the decompiler's. The reading a
    /// registry decision is made on — the listing's local variables are not,
    /// since they include stack slots the decompiled C never mentions.
    public func reviewGapsByEntry() -> [String: [String]] {
        var gaps: [String: [String]] = [:]
        for function in functions {
            var words = function.reviewGaps
            if LibraryEntryReview.hasPlaceholderReturn(function.signature) { words.append("return") }
            gaps[function.entry.description.lowercased()] = words
        }
        return gaps
    }
}
