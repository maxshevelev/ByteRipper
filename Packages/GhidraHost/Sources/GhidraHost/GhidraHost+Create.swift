import CodeAnalysis
import ECImage
import Foundation

/// A module being made: its import and Ghidra's analysis.
struct ModuleMaking {
    let id = UUID()
    let name: String
    let since = Date()
    let task: Task<ProjectState, Error>
}

extension GhidraHost {
    /// PEI or DXE, when the caller does not say: a TE image is a PEIM, and so,
    /// on a PC, is a 32-bit PE; a 64-bit one is a DXE driver.
    public enum Phase: String, Sendable {
        case pei, dxe
    }

    /// The image's machine: in the TE header, or in the PE header `e_lfanew`
    /// points at.
    static func machine(of blob: Data) -> UInt16? {
        let bytes = [UInt8](blob.prefix(0x1000))
        func u16(_ at: Int) -> UInt16? { at + 1 < bytes.count ? UInt16(bytes[at]) | UInt16(bytes[at + 1]) << 8 : nil }
        if TEImage.isTE(blob) { return u16(2) }
        guard bytes.count > 0x40, bytes[0] == 0x4D, bytes[1] == 0x5A else { return nil }
        let lfanew = Int(bytes[0x3C]) | Int(bytes[0x3D]) << 8 | Int(bytes[0x3E]) << 16 | Int(bytes[0x3F]) << 24
        return u16(lfanew + 4)
    }

    /// A module's identity from the bytes it is opened by: their SHA-256, or
    /// for an EC image the SHA-256 of its image with the bytes the EC
    /// rewrites normalised (`ECFirmware`) — a BIOS copy and a chip read of
    /// one firmware are one module.
    public static func moduleDigest(of blob: Data) -> SHA256Digest {
        if ECFirmware.isEC(blob), let firmware = try? ECFirmware(slice: blob),
           let digest = SHA256Digest(hex: firmware.sha256) {
            return digest
        }
        return SHA256Digest(data: blob)
    }

    /// Whether the bytes are an image a module is made of: a PE (MZ), a TE
    /// (VZ), or an EC firmware image of a known family.
    public static func isModuleImage(_ blob: Data) -> Bool {
        blob.count > 2 && (blob.prefix(2) == Data("MZ".utf8) || blob.prefix(2) == Data("VZ".utf8)
                           || ECFirmware.isEC(blob))
    }

    /// The name an EC image's module gets (its version string); nil for
    /// anything else.
    public static func ecModuleName(_ blob: Data) -> String? {
        ECFirmware.isEC(blob) ? (try? ECFirmware(slice: blob))?.moduleName : nil
    }

    static func guessPhase(_ blob: Data) -> Phase {
        TEImage.isTE(blob) || machine(of: blob) == 0x14C ? .pei : .dxe
    }

    /// Step 1 of a module (§5.2): the import — a TE image as the PE it
    /// stands for — Ghidra's analysis and, with `uefi`, the UEFI pass, in one
    /// `analyzeHeadless` run that keeps the project; then `state.json`. A
    /// module that already has a project is left as it is.
    /// With `patience`, a caller that would wait longer is told `busy`; the
    /// module is made all the same (M13).
    @discardableResult
    public func create(module blob: Data, name: String, source: ProjectState.Source? = nil,
                       phase: Phase? = nil, uefi: Bool = true, patience: TimeInterval? = nil,
                       progress: @escaping @Sendable (String) -> Void = { _ in }) async throws -> ProjectState {
        let digest = Self.moduleDigest(of: blob)
        // A module that is there after all — brought back from the store — is
        // opened, whatever an earlier making of it came to.
        if creating[digest] == nil, let failure = unheardFailures.removeValue(forKey: digest),
           !project(digest).exists { throw failure }
        createsWaiting[digest, default: 0] += 1
        defer {
            let left = (createsWaiting[digest] ?? 1) - 1
            createsWaiting[digest] = left > 0 ? left : nil
        }
        let making = creating[digest] ?? begin(blob, digest: digest, name: name, source: source, phase: phase, uefi: uefi,
                                               progress: progress)
        if let patience { try await wait(for: making, of: digest, patience: patience) }
        return try await making.task.value
    }

    /// Starts making a module, in a task of its own: a caller that hangs up or
    /// is told `busy` does not stop the module, and the next call joins it.
    private func begin(_ blob: Data, digest: SHA256Digest, name: String, source: ProjectState.Source?,
                       phase: Phase?, uefi: Bool, progress: @escaping @Sendable (String) -> Void) -> ModuleMaking {
        let making = ModuleMaking(name: name, task: Task {
            defer { creating[digest] = nil }
            do {
                return try await make(module: blob, digest: digest, name: name, source: source, phase: phase,
                                      uefi: uefi, progress: progress)
            } catch {
                // Every create was told `busy` and left: kept for the next, or
                // an analysis that fails late would be repeated for ever.
                if createsWaiting[digest] == nil { unheardFailures[digest] = error }
                throw error
            }
        })
        creating[digest] = making
        return making
    }

    /// Waits for a module being made, as long as an agent's call may; at once
    /// for any other. How the making ended is for the caller to find: a failed
    /// one left no module.
    /// Several modules share the one limit.
    func untilMade(_ modules: SHA256Digest..., patience: TimeInterval? = nil) async throws {
        let deadline = Date().addingTimeInterval(patience ?? makingPatience)
        for module in modules {
            guard let making = creating[module] else { continue }
            try await wait(for: making, of: module, patience: max(0, deadline.timeIntervalSinceNow))
        }
    }

    private func wait(for making: ModuleMaking, of module: SHA256Digest, patience: TimeInterval) async throws {
        let deadline = Date().addingTimeInterval(patience)
        while creating[module]?.id == making.id {
            guard Date() < deadline else {
                let seconds = Int(Date().timeIntervalSince(making.since))
                let ahead = creating.values.filter { $0.since < making.since }.count
                throw GhidraHostError(.owner, "busy: \(making.name) is still being analysed, \(seconds) s so far"
                                      + (ahead == 0 ? "" : ", with \(ahead) other new module(s) before it")
                                      + (analysisWaitsFor.map(Self.waitingText) ?? "")
                                      + ". The analysis goes on: wait a little and send the same call again. "
                                      + "This is not a defect to report", status: 503)
            }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
    }

    private static func waitingText(_ shortage: OwnerShortage) -> String {
        switch shortage {
        case .number(let most):
            return ", waiting for a Ghidra process: all \(most) are held by modules in work"
        case .memory:
            return ", waiting for memory: too little is free for another Ghidra process, and those that run are "
                + "held by modules in work"
        }
    }

    /// Ghidra's analysis of a new module, while the host goes on answering
    /// (M13): it takes minutes for a large driver, and a wait that held the
    /// host stopped the catalogue and every other module. One at a time, in
    /// the order they came, and counted as an owner, so that no more Ghidra
    /// processes run than owners may (M10).
    private func analyze(_ module: SHA256Digest, _ install: GhidraInstall, _ arguments: [String],
                         log: URL) async throws -> Int32 {
        let turn = UUID()
        analysisLine.append(turn)
        defer { analysisLine.removeAll { $0 == turn } }
        while analysisLine.first != turn { try await Task.sleep(nanoseconds: 100_000_000) }
        // With every owner held it keeps its place in the line and asks again.
        while true {
            let seen = ownersSeen()
            guard let refusal = await roomForOwner(module) else { break }
            analysisWaitsFor = refusal.shortage
            defer { analysisWaitsFor = nil }
            try await untilOwnersChange(from: seen, after: refusal.shortage)
        }
        defer { roomTaken.remove(module) }
        var environment = install.environment
        if let bytes = resources.analysisMemory { environment["GHIDRA_HEADLESS_MAXMEM"] = "\(bytes >> 20)m" }
        return try await Subprocess.finish(install.analyzeHeadless, arguments, log: log, timeout: 1800,
                                           environment: environment)
    }

    private func make(module blob: Data, digest: SHA256Digest, name: String, source: ProjectState.Source?,
                      phase: Phase?, uefi: Bool, progress: @escaping @Sendable (String) -> Void) async throws
        -> ProjectState {
        // The module's bytes go into the store, which reads its tables from
        // them for the code index — an EC image's as its module is named.
        // Not having them costs the tables' values, not the module.
        let bytes = ECFirmware.isEC(blob) ? (try? ECFirmware(slice: blob))?.image ?? blob : blob
        try? await writer.writeModuleBytes(bytes, module: digest)
        let project = self.project(digest)
        if !project.exists { try await restoreProject(digest) }
        if project.exists { return try project.state() }
        if ECFirmware.isEC(blob) {
            return try await createEC(blob, digest: digest, project: project, name: name, source: source,
                                      progress: progress)
        }
        // Ghidra refuses a project whose path has an element starting with ".".
        if project.folder.pathComponents.contains(where: { $0.hasPrefix(".") }) {
            throw GhidraHostError(.project, "\(project.folder.path): Ghidra refuses a project path with an element "
                                  + "starting with '.'")
        }
        let install = try ghidra()
        let kind: String
        let image: Data
        let programName: String
        if TEImage.isTE(blob) {
            do {
                image = try TEImage.convert(blob)
            } catch {
                throw GhidraHostError(.project, "\(name): \(error)", status: 422)
            }
            kind = "TE"
            programName = "\(name).pe"
        } else if blob.prefix(2) == Data("MZ".utf8) {
            image = blob
            kind = "PE32"
            programName = "\(name).efi"
        } else {
            throw GhidraHostError(.project, "\(name): neither a PE (MZ), a TE (VZ) nor an EC firmware image",
                                  status: 422)
        }
        let chosen = phase ?? Self.guessPhase(blob)
        var pass: (gdt: URL, guids: URL)?
        if uefi {
            let paths = try await UEFITypes.ensure(install: install, sources: configuration.sources,
                                                   progress: progress)
            pass = (paths.archive(bits32: Self.machine(of: blob) == 0x14C), paths.guidsTSV)
        }
        try FileManager.default.createDirectory(at: project.folder, withIntermediateDirectories: true)
        let work = FileManager.default.temporaryDirectory
            .appendingPathComponent("ghidra-owner-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: work) }
        let imageURL = work.appendingPathComponent(programName)
        try image.write(to: imageURL)

        progress("Ghidra: \(name) (analysis\(uefi ? ", UEFI names" : ""))")
        var arguments = [project.folder.path, GhidraProject.name, "-import", imageURL.path, "-overwrite",
                         "-scriptPath", configuration.sources.scripts.path]
        if let pass {
            arguments += ["-postScript", "ApplyUefi.java", pass.gdt.path, pass.guids.path, chosen.rawValue]
        }
        let log = project.folder.appendingPathComponent("analyze.log")
        let status = try await analyze(digest, install, arguments, log: log)
        // A script that does not compile is skipped with an error in the log,
        // and the run still exits 0: a project without the UEFI pass would be
        // recorded as having had one.
        let text = (try? String(contentsOf: log, encoding: .utf8)) ?? ""
        guard status == 0, !text.contains("SCRIPT ERROR"),
              FileManager.default.fileExists(atPath: project.folder.appendingPathComponent("\(GhidraProject.name).gpr").path)
        else {
            let tail = text.split(separator: "\n").suffix(30).joined(separator: "\n")
            throw GhidraHostError(.project, "Ghidra failed (exit \(status)); log: \(log.path)\n\(tail)")
        }
        let state = ProjectState(
            schema: 1, project: UUID().uuidString.lowercased(),
            module: .init(sha256: digest.hex, size: blob.count, name: name, kind: kind,
                          phase: pass == nil ? nil : chosen.rawValue,
                          bits: Self.machine(of: blob) == 0x14C ? 32 : 64),
            program: programName,
            madeWith: .init(ghidra: install.version, types: pass == nil ? nil : UEFITypes.types,
                            passes: pass == nil ? [] : ["ApplyUefi.java"]),
            source: source, archive: pass?.gdt.path, createdAt: Self.now(), reviewed: false, published: nil)
        try project.write(state)
        return state
    }
}

extension GhidraHost {
    /// The pass an EC module is made with (`Skills/ghidra-uefi/scripts`):
    /// its blocks before the analysis, then the vectors, the interrupt
    /// dispatch and the registers named.
    static let ecPass = "ApplyItEc.java"
    /// The EC pass of an 8051-core ITE image (family `ite-8051`).
    static let ec8051Pass = "ApplyIte8051.java"

    /// Whether a project was made with one of the EC passes.
    static func isECPass(_ passes: [String]) -> Bool {
        passes.contains(ecPass) || passes.contains(ec8051Pass)
    }

    /// The family of an EC module's project, from what it recorded.
    static func ecFamily(_ state: ProjectState) -> ECChipFamily? {
        guard state.module.kind == "EC" else { return nil }
        let id = state.module.ec?.family ?? ECChipFamily.iteNDS32.id
        return ECChipFamily.all.first { $0.id == id }
    }

    /// The data RAM of an EC module's program: what its creation recorded,
    /// else the family's (TOOL_CONTRACTS §18 W11).
    static func ecRAM(_ state: ProjectState, _ family: ECChipFamily) -> Range<Int> {
        if let ram = state.module.ec?.ram, ram.start < ram.end { return ram.start..<ram.end }
        return Int(family.ram.lowerBound)..<Int(family.ram.upperBound)
    }

    /// What `ghidra_create` says of an EC module's RAM beside the owner's
    /// hello: where the block lies, and a warning where the reset code gave no
    /// place, or left the range open (W11). Nothing for a module
    /// that records none.
    public static func ecCreated(_ state: ProjectState) -> [String: Any] {
        guard let ec = state.module.ec else { return [:] }
        var said = ec.pages.map(pagesCreated) ?? [:]
        guard let ram = ec.ram else { return said }
        let start = String(format: "0x%X", ram.start), end = String(format: "0x%X", ram.end)
        said["ram"] = ["start": start, "end": end, "from": ram.from]
        if let doubt = ram.doubt {
            let assumed = ram.from == ECDataRAM.Source.family.rawValue
            said["warnings"] = (said["warnings"] as? [[String: String]] ?? []) + [["code": assumed ? "ec_ram_assumed" : "ec_ram_uncertain",
                                 "text": "the `ram` block \(start)-\(end) is "
                                     + (assumed ? "the chip family's usual place" : "read from the reset code, but not surely whole")
                                     + ": \(doubt). Compare it with the addresses the code uses before you review"]]
        }
        return said
    }

    /// The most rows of one list `ghidra_create` answers; its count says how many there are.
    static let pagesListed = 200

    /// An ENE image's part of it (W13): the build record, and what was not read.
    private static func pagesCreated(_ pages: ECModuleFacts.Pages) -> [String: Any] {
        func hex(_ values: [Int]) -> [String] { values.map { String(format: "0x%X", $0) } }
        var warnings: [[String: String]] = []
        if !pages.farCallsPastEnd.isEmpty {
            warnings.append(["code": "ec_image_incomplete",
                             "text": "\(pages.farCallsPastEnd.count) calls across pages lead past the module's end "
                                 + "(`far_calls_not_read`): the file may be cut short"])
        }
        if pages.runtimeArea == nil {
            warnings.append(["code": "ec_runtime_area_unknown",
                             "text": "the image's code does not say where the EC keeps what it writes at run time: a read of "
                                 + "the chip and a copy in a BIOS of the same firmware may be two modules"])
        }
        var said: [String: Any] = [
            "vectors_not_read": hex(pages.vectorsNotRead),
            "far_calls_not_read": hex(Array(pages.farCallsNotRead.prefix(pagesListed))),
            "far_calls_not_read_count": pages.farCallsNotRead.count, "window_calls_count": pages.windowCalls.count,
            "window_calls": pages.windowCalls.prefix(pagesListed).map { ["from": String(format: "0x%X", $0.from), "to": String(format: "0x%X", $0.to)] }]
        var build: [String: String] = [:]
        if let date = pages.built { build["date"] = date }
        if let series = pages.series { build["series"] = series }
        if !build.isEmpty { said["build"] = build }
        if !warnings.isEmpty { said["warnings"] = warnings }
        return said
    }

    /// What the file of this call held where the EC writes its own code
    /// (W13), also when the module stands already: of an ENE image only.
    public static func ecRewritten(_ blob: Data) -> [String: Any] {
        guard ECFirmware.isEC(blob), let firmware = try? ECFirmware(slice: blob), firmware.pageCalls != nil else { return [:] }
        var said: [String: Any] = ["rewritten": firmware.masked.map {
            ["offset": String(format: "0x%X", $0.offset), "held": String(format: "%02X", $0.actual),
             "module": String(format: "%02X", $0.normalised)]
        }]
        if let after = firmware.afterImage {
            said["after_image"] = ["from": String(format: "0x%X", after.first), "bytes": after.count]
        }
        return said
    }

    /// Labels a probe of one firmware found and the code does not derive:
    /// by the module's identity, so they never land on another image. The
    /// per-pin descriptor tables of `ITE8380-EC-V0.00` (strides 0x2C and
    /// 0x20), left untyped.
    static let ecKnownLabels: [String: [(name: String, address: Int)]] = [
        "889159a794a3015e5547312b224db1f43c76daeddb90069ee856e32b6eac2b39": [
            ("PinDescTable_A", 0x239F8), ("PinDescTable_B", 0x23AD4)
        ]
    ]

    /// An EC firmware image made a module: [0, extent) normalised, imported
    /// raw at the family's flash base as its language, the EC pass run
    /// before Ghidra's analysis (`-preScript`), no EDK2 types.
    func createEC(_ blob: Data, digest: SHA256Digest, project: GhidraProject, name: String,
                  source: ProjectState.Source?, progress: @escaping @Sendable (String) -> Void) async throws
        -> ProjectState {
        let firmware: ECFirmware
        do {
            firmware = try ECFirmware(slice: blob)
        } catch {
            throw GhidraHostError(.project, "\(name): \(error)", status: 422)
        }
        if project.folder.pathComponents.contains(where: { $0.hasPrefix(".") }) {
            throw GhidraHostError(.project, "\(project.folder.path): Ghidra refuses a project path with an element "
                                  + "starting with '.'")
        }
        let install = try ghidra()
        let family = firmware.family
        let programName = "\(name).bin"
        try FileManager.default.createDirectory(at: project.folder, withIntermediateDirectories: true)
        let work = FileManager.default.temporaryDirectory
            .appendingPathComponent("ghidra-owner-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: work) }
        let imageURL = work.appendingPathComponent(programName)
        try firmware.image.write(to: imageURL)
        let layoutURL = work.appendingPathComponent("ec-layout.json")
        var passInput = try await ecPassInput(firmware, name: name)
        let pass = family.architecture == .i8051 ? Self.ec8051Pass : Self.ecPass
        if let banking = family.banking, var object = try JSONSerialization.jsonObject(with: passInput) as? [String: Any] {
            // ApplyIte8051 lays the banks from the image itself, and maps
            // the spaces by the family's rule.
            object["image"] = imageURL.path
            object["banking"] = ["window_start": banking.window.lowerBound, "window_end": banking.window.upperBound,
                                 "first_bank": banking.firstBank]
            object["linear_spaces"] = family.linearSpaces
            passInput = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .prettyPrinted])
        }
        try passInput.write(to: layoutURL)

        progress("Ghidra: \(name) (EC, analysis)")
        var arguments = [project.folder.path, GhidraProject.name, "-import", imageURL.path, "-overwrite",
                         "-processor", family.language, "-loader", "BinaryLoader",
                         "-loader-baseAddr", String(format: "0x%llX", family.flashBase)]
        if let banking = family.banking {
            // The common code only: the banks are overlays the pass makes.
            arguments += ["-loader-length", String(format: "0x%llX", min(UInt64(firmware.image.count), banking.firstBank)),
                          "-loader-blockName", "COMMON"]
        }
        arguments += ["-scriptPath", configuration.sources.scripts.path, "-preScript", pass, layoutURL.path]
        // After the analysis: the flash past the image (ApplyItEc `post`,
        // which writes what it found), or the Keil switches (ApplyIte8051 `post`).
        let flashURL = work.appendingPathComponent("ec-flash.json")
        arguments += ["-postScript", pass, layoutURL.path, "post"]
        // ApplyItEc says what flash the code uses, ApplyIte8051 what of an ENE
        // image's common code goes straight into the window.
        if pass == Self.ecPass || firmware.pageCalls != nil { arguments.append(flashURL.path) }
        let log = project.folder.appendingPathComponent("analyze.log")
        let status = try await analyze(digest, install, arguments, log: log)
        let text = (try? String(contentsOf: log, encoding: .utf8)) ?? ""
        guard status == 0, !text.contains("SCRIPT ERROR"), text.contains(pass == Self.ecPass ? "ApplyItEc done" : "ApplyIte8051 done"),
              pass == Self.ecPass || text.contains("ApplyIte8051 post done"),
              FileManager.default.fileExists(atPath: project.folder.appendingPathComponent("\(GhidraProject.name).gpr").path)
        else {
            let tail = text.split(separator: "\n").suffix(30).joined(separator: "\n")
            throw GhidraHostError(.project, "Ghidra failed (exit \(status)); log: \(log.path)\n\(tail)")
        }
        var references: [ECModuleFacts.FlashRef]?
        if !ecCreatesAsBefore866 {
            if pass == Self.ecPass {
                guard let found = try? Self.ecUsedReferences(Data(contentsOf: flashURL)) else {
                    throw GhidraHostError(.project, "the EC pass did not say what flash the code uses past the image "
                                          + "(ApplyItEc `post`); log: \(log.path)")
                }
                references = found
            } else {
                references = []
            }
        }
        var facts = ECModuleFacts(
            family: family.id, extent: firmware.extent, extentSource: firmware.extentSource.rawValue,
            sliceSize: firmware.sliceSize, rawSHA256: firmware.rawSHA256,
            masked: firmware.masked.map { .init(offset: $0.offset, actual: Int($0.actual), normalised: Int($0.normalised)) },
            chipRead: firmware.chipRead, hostUpdateSize: family.hostUpdateSize, signature: firmware.version,
            refsPastExtent: references,
            ram: .init(start: Int(firmware.ram.range.lowerBound), end: Int(firmware.ram.range.upperBound),
                       from: firmware.ram.source.rawValue, doubt: firmware.ram.doubt))
        if let calls = firmware.pageCalls {
            struct Found: Decodable { let window_calls: [ECModuleFacts.Pages.FlowInto] }
            guard let found = try? JSONDecoder().decode(Found.self, from: Data(contentsOf: flashURL)) else {
                throw GhidraHostError(.project, "the EC pass did not say which calls go straight into the code window "
                                      + "(ApplyIte8051 `post`); log: \(log.path)")
            }
            facts.pages = .init(built: firmware.buildRecord?.date, series: firmware.buildRecord?.series,
                                runtimeArea: family.runtimeAreaIsRead ? family.runtimeAreaStart : nil,
                                vectorsNotRead: calls.vectorsNotRead,
                                farCallsNotRead: (calls.rowsNotRead + calls.rowsPastImage.map(\.at)).sorted(),
                                farCallsPastEnd: calls.rowsPastImage.map(\.at), windowCalls: found.window_calls)
        }
        let state = ProjectState(
            schema: 1, project: UUID().uuidString.lowercased(),
            module: .init(sha256: digest.hex, size: firmware.extent, name: name, kind: "EC", phase: nil,
                          bits: family.architecture == .i8051 ? 16 : 32, ec: facts),
            program: programName,
            madeWith: .init(ghidra: install.version, types: nil, passes: [pass]),
            source: source, archive: nil, createdAt: Self.now(), reviewed: false, published: nil)
        try project.write(state)
        return state
    }

    /// The references past the extent that count, from what
    /// `ApplyItEc.flashPastImage` answered: those from code the program holds.
    static func ecUsedReferences(_ answer: Data) throws -> [ECModuleFacts.FlashRef] {
        struct Answer: Decodable {
            let references: [ECModuleFacts.FlashRef]
            enum CodingKeys: String, CodingKey { case references = "refs_past_extent" }
        }
        return try JSONDecoder().decode(Answer.self, from: answer).references
    }

    /// All the EC pass reads besides the image: the layout, the register and
    /// IRQ maps, and the chip's register bits as the registry holds them.
    func ecPassInput(_ firmware: ECFirmware, name: String) async throws -> Data {
        let family = firmware.family
        var passInput = try Self.ecPassInput(firmware, name: name, reference: configuration.ecReference)
        // The chip's register bits, from the register registry: ApplyItEc
        // types each register that has them with the chip's own structure.
        if !ecCreatesAsBefore866, let chip = ECRegisterChip.all.first(where: { $0.family == family }),
           let file = try? await writer.readRegisterFile(chip.id),
           var object = try JSONSerialization.jsonObject(with: passInput) as? [String: Any] {
            object["register_bits"] = Self.ecRegisterBits(file, chip: chip)
            object["chip"] = chip.id
            passInput = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .prettyPrinted])
        }
        if ecCreatesAsBefore866, var object = try JSONSerialization.jsonObject(with: passInput) as? [String: Any] {
            object["refs_past_extent"] = nil
            // Nor the eflash_data block, which ApplyItEc makes only up to
            // host_update_size.
            object["host_update_size"] = nil
            object["flash_data_end"] = nil
            // Nor the IT8227E overlays of the register and IRQ maps.
            object = Self.ecMapInputBeforeOverlays(object)
            passInput = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .prettyPrinted])
        }
        return passInput
    }

    /// What the EC pass's flash references read (`ApplyItEc.flashReferences`),
    /// at creation and in `ecReapply` alike: the extent, the size a host
    /// update rewrites, the references past the extent, and where the
    /// `eflash_data` block ends (`ecFlashDataEnd`).
    static func ecFlashReferenceInput(_ firmware: ECFirmware) -> [String: Any] {
        var input: [String: Any] = [
            "extent": firmware.extent,
            "refs_past_extent": firmware.referencesPastExtent.map { ["address": $0.address, "from": $0.from] }]
        if let size = firmware.family.hostUpdateSize { input["host_update_size"] = size }
        if let end = ecFlashDataEnd(firmware.family, sliceSize: firmware.sliceSize, chipRead: firmware.chipRead) {
            input["flash_data_end"] = end
        }
        return input
    }

    /// The end of the flash data area the `eflash_data` block covers: what a
    /// host update rewrites, and on a chip read the whole read — every byte
    /// of it is the EC's flash, and the code points past the host update's
    /// end where the image itself reaches beyond it (IT5507E, NM-E681: an
    /// extent of 0x2E95C, its log at 0x3B800 of a 256 KB read). A slice of a
    /// BIOS copy is not taken past the host update: what follows there is
    /// not known to be the EC's. The pass takes the block further where the
    /// code is shown to use the flash (`ApplyItEc.flashPastImage`,
    /// TOOL_CONTRACTS §18 W7): NM-F701's settings at 0x3A000 of a 192 KB read.
    static func ecFlashDataEnd(_ family: ECChipFamily, sliceSize: Int, chipRead: Bool) -> Int? {
        let ends = [family.hostUpdateSize, chipRead ? Int(family.flashBase) + sliceSize : nil]
        return ends.compactMap { $0 }.max()
    }

    /// The registers whose bits the registry names, as ApplyItEc reads them:
    /// each register's address and name, and its bits — a bit with a pin only
    /// when the pin is in the chip's package. Sorted by address.
    static func ecRegisterBits(_ file: ECRegisterFile, chip: ECRegisterChip) -> [[String: Any]] {
        file.standing(.register).compactMap { key, entry -> (UInt64, [String: Any])? in
            guard let address = UInt64(key.dropFirst(2), radix: 16), let bits = entry.current.bits, !bits.isEmpty else {
                return nil
            }
            let rows: [[String: Any]] = bits.map { bit in
                var row: [String: Any] = ["lsb": bit.lsb, "width": bit.width, "name": bit.name]
                if let meaning = bit.meaning { row["meaning"] = meaning }
                if let pin = bit.pin, bit.package == nil || bit.package == chip.package {
                    row["pin"] = pin
                    if let package = bit.package ?? chip.package { row["package"] = package }
                }
                if let source = bit.source { row["source"] = source }
                return row
            }
            return (address, ["address": address, "name": entry.current.name,
                              "width": entry.current.width ?? 1, "bits": rows])
        }.sorted { $0.0 < $1.0 }.map(\.1)
    }

    /// The chip an EC module's name gives it (`IT5507E EC (Legion 7 NM-E681)`):
    /// the image tells only the family, and the register map is one chip's.
    static func ecModuleChip(_ name: String) -> String? {
        name.range(of: #"\bIT[0-9]{4}[A-Z]{0,2}\b"#, options: .regularExpression).map { String(name[$0]) }
    }

    /// What the EC pass reads: the family's memory map, the layout read from
    /// the image, and the register and interrupt maps of the family.
    static func ecPassInput(_ firmware: ECFirmware, name: String, reference: URL?) throws -> Data {
        let family = firmware.family
        var input: [String: Any] = ecFlashReferenceInput(firmware)
        input.merge([
            "family": family.id,
            "flash_base": family.flashBase,
            "ram": [firmware.ram.range.lowerBound, firmware.ram.range.upperBound],
            "regs": [family.registers.lowerBound, family.registers.upperBound],
            "signature": family.signatureForm(of: firmware.image) == 2 ? family.textSignatureOffset : family.signatureOffset,
            "version": family.signatureForm(of: firmware.image) == 2 ? family.textSignatureOffset : family.versionOffset,
            // The printable run the family reads as the version: the datum
            // is exactly that long, so it never covers the code after it.
            "version_length": family.version(of: firmware.image)?.utf8.count ?? 0,
            "known_labels": (ecKnownLabels[firmware.sha256] ?? []).map { ["name": $0.name, "address": $0.address] }
        ]) { _, new in new }
        input["layout"] = try JSONSerialization.jsonObject(with: try firmware.layout.json())
        if let chip = ecModuleChip(name) { input["module_chip"] = chip }
        if let calls = firmware.pageCalls, let select = family.banking?.pages {
            input["further_regs"] = family.furtherRegisters.map { [$0.lowerBound, $0.upperBound] }
            input["version_label"] = "ProjectName"
            input["page_calls"] = [
                "register": select.register, "base": select.base,
                "stubs": calls.stubs.map { ["at": $0.at, "page": $0.page, "returns_to": $0.returnsTo] },
                "rows": calls.rows.map { ["at": $0.at, "target": $0.target] },
                "vectors": calls.vectors.map { ["at": $0.at, "target": $0.target, "name": $0.name] as [String: Any] }
            ] as [String: Any]
        }
        if let reference, family.takesITEMaps {
            input.merge(try ecMapInput(reference: reference)) { _, new in new }
        }
        return try JSONSerialization.data(withJSONObject: input, options: [.sortedKeys, .prettyPrinted])
    }

    /// The register and interrupt maps as the EC pass reads them, at
    /// creation and in `ecReapply` alike: `registers` (each with its status),
    /// `registers_replaced` (the `# replaced:` names an earlier map gave),
    /// `irq_sources` (the one name the list gives an interrupt), `irq_notes`
    /// (that entry's description, source and status) and `irqs_replaced`.
    static func ecMapInput(reference: URL) throws -> [String: Any] {
        var input: [String: Any] = [:]
        let registers = reference.appendingPathComponent("it83xx-registers.tsv")
        let irqs = reference.appendingPathComponent("it83xx-irqs.tsv")
        guard FileManager.default.fileExists(atPath: registers.path) else {
            throw GhidraHostError(.install, "\(registers.path): the EC register map is missing")
        }
        let map = try ECRegisterMap(tsv: String(contentsOf: registers, encoding: .utf8))
        let glossaryFile = reference.appendingPathComponent("it83xx-glossary.tsv")
        let glossary = FileManager.default.fileExists(atPath: glossaryFile.path)
            ? ecGlossary(tsv: try String(contentsOf: glossaryFile, encoding: .utf8)) : [:]
        func row(_ register: ECRegisterMap.Register) -> [String: Any] {
            var row: [String: Any] = ["name": register.name, "address": register.address, "width": register.width,
                                      "block": register.block, "source": register.source]
            if let note = register.description { row["description"] = note }
            if let status = register.status { row["status"] = status }
            if let block = glossary["block\t" + register.block] {
                row["block_full"] = block.full
                if !block.plain.isEmpty { row["block_plain"] = block.plain }
            }
            if let own = glossary["register\t" + register.name] { row["full"] = own.full }
            return row
        }
        input["registers"] = map.registers.map(row)
        input["registers_replaced"] = map.replaced.map(row)
        if FileManager.default.fileExists(atPath: irqs.path) {
            let names = try ECInterruptMap(tsv: String(contentsOf: irqs, encoding: .utf8))
            input["irq_sources"] = Dictionary(uniqueKeysWithValues: names.names.keys.compactMap { irq in
                names.source(of: irq).map { (String(irq), $0) }
            })
            func note(_ entry: ECInterruptMap.Entry) -> [String: Any] {
                var note: [String: Any] = ["irq": entry.irq, "name": entry.name, "source": entry.source]
                if let text = entry.description { note["description"] = text }
                if let status = entry.status { note["status"] = status }
                return note
            }
            input["irq_notes"] = Dictionary(uniqueKeysWithValues: names.names.keys.compactMap { irq in
                names.entry(of: irq).map { (String(irq), note($0)) }
            })
            input["irqs_replaced"] = names.replaced.map(note)
        }
        return input
    }

    /// The glossary the register notes spell blocks and registers out with
    /// (`it83xx-glossary.tsv`, built by `build_glossary.py`): `kind<TAB>name`
    /// to the expansion and, for a block, what it does.
    static func ecGlossary(tsv text: String) -> [String: (full: String, plain: String)] {
        var entries: [String: (full: String, plain: String)] = [:]
        var header = true
        for line in text.split(separator: "\n", omittingEmptySubsequences: true) where !line.hasPrefix("#") {
            if header { header = false; continue }
            let columns = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard columns.count >= 4, !columns[2].isEmpty else { continue }
            entries[columns[0] + "\t" + columns[1]] = (columns[2], columns[3])
        }
        return entries
    }

    /// The maps as a build before the IT8227E overlays gave them, for a
    /// test's project (`ecCreatesAsBefore866`): every register the IT8320
    /// header names, no status; every interrupt its IT8320 name, no note.
    static func ecMapInputBeforeOverlays(_ input: [String: Any]) -> [String: Any] {
        var input = input
        let replaced = input["registers_replaced"] as? [[String: Any]] ?? []
        let replacedAt = Set(replaced.compactMap { $0["address"] as? UInt64 })
        var registers = (input["registers"] as? [[String: Any]] ?? [])
            .filter { !replacedAt.contains($0["address"] as? UInt64 ?? 0) && $0["status"] as? String != "firmware" }
        registers += replaced
        registers = registers.map { row in
            var row = row
            row["status"] = nil
            for key in ["block_full", "block_plain", "full"] { row[key] = nil }
            return row
        }.sorted { ($0["address"] as? UInt64 ?? 0, $0["name"] as? String ?? "") < ($1["address"] as? UInt64 ?? 0, $1["name"] as? String ?? "") }
        input["registers"] = registers
        input["registers_replaced"] = nil
        var sources = input["irq_sources"] as? [String: String] ?? [:]
        for entry in input["irqs_replaced"] as? [[String: Any]] ?? [] {
            if let irq = entry["irq"] as? Int, let name = entry["name"] as? String { sources[String(irq)] = name }
        }
        input["irq_sources"] = sources
        input["irq_notes"] = nil
        input["irqs_replaced"] = nil
        return input
    }
}
