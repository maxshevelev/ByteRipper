import Foundation

/// The module's async external API (`Skills/sync-mea-engine/reference/async-api.md`):
/// an `actor` serialises parsing and keeps the main thread free, and heavy work
/// never blocks the UI.
///
/// The pipeline inside `analyze` is single-pass with one suspended dependency:
/// structures that need no database (FPT, manifest) decode first; at the
/// identification step the pipeline awaits the data source (`MEA.dat`,
/// live-fetched on first use, cached in memory) and then continues the *same*
/// analysis to completion — the file is never re-parsed. The region is read
/// once.
public actor MEFirmwareAnalyzer {
    private let data: any MEADataSource

    public init(data: any MEADataSource = MEAGitHubDataRepository()) {
        self.data = data
    }

    /// Analyse one engine region (or a larger image handed as `region`, e.g.
    /// the ME partition extracted from a dump). `baseOffset` is the region's
    /// position inside the caller's larger file; reported partition offsets are
    /// shifted by it.
    ///
    /// `descriptorBytes` is the whole-flash image's descriptor page, when the
    /// caller has one: the End of Manufacturing row needs the flash
    /// descriptor's BIOS master masks to tell a locked descriptor from one the
    /// host may still rewrite, and an extracted ME region carries no
    /// descriptor of its own. Passing nothing leaves that one check out
    /// (`ManufacturingBasis.descriptorOpen` stays nil); every other fact is
    /// read from the region alone.
    public func analyze(region: Data, baseOffset: Int = 0,
                        descriptorBytes: Data? = nil) async throws -> FirmwareAnalysis {
        try await analyze(region: region, baseOffset: baseOffset,
                          descriptorBytes: descriptorBytes,
                          findsIndependentFirmware: true)
    }

    /// The analysis proper. `findsIndependentFirmware` is false for the nested
    /// runs over the IUP partitions this one finds, so an image cannot send the
    /// analyzer looking inside its own sub-firmware forever.
    private func analyze(region: Data, baseOffset: Int, descriptorBytes: Data?,
                         findsIndependentFirmware: Bool) async throws -> FirmwareAnalysis {
        // Which half of the generation the board is — mobile or desktop — is
        // the descriptor's answer: the PCH strap section is laid out over
        // different lengths by the two halves, and nothing else in a dump says
        // which it is. No descriptor (an extracted region) and an unknown
        // length both leave the question open, and the configuration is then
        // read with the mobile map, which is what every map was before the
        // choice existed. It is a fact about the board rather than about the
        // firmware, so it is answered even by the analysis with no manifest.
        let platformFamily = descriptorBytes
            .flatMap(FlashDescriptor.pchStrapWords(in:))
            .flatMap(MEConfigurationMap.MEPlatformFamily.init(strapWords:))
        // ——— Stage 1: container decode that needs no database. ———
        // FPT and the $MN2/$MAN manifest are the ported links of the spine
        // (upstream-map "Flash & IFWI layout", "CSE manifest & partitions").
        let fpt = FPTParser.parseFirst(in: region)
        let regions: [FPTRegion] = (fpt?.partitions ?? []).enumerated().map { index, part in
            FPTRegion(id: index, name: part.name,
                      offset: baseOffset + part.offset, size: part.size, flags: part.flags)
        }

        // The CSE Layout Table that precedes the operational $FPT on IFWI
        // whole-flash images (upstream cse_lt region analysis): its Data/Boot/
        // Temp/ELog partition inventory, plus 1.7 redundancy + CRC-32 validity.
        // A pre-IFWI engine (CSME 11, e.g. old.bin) has none → nil. A wrong 1.7
        // CRC is the same warning upstream raises (MEA.py 11553).
        let cseLayoutTable: CSELayoutTable? = fpt?.cseLayout.map { layout in
            CSELayoutTable(
                offset: baseOffset + layout.base,
                version: layout.version,
                redundancy: layout.redundancy,
                checksumValid: layout.checksumValid,
                partitions: layout.slots.enumerated().map { index, slot in
                    CSELayoutPartition(id: index, name: slot.name,
                                       offset: baseOffset + slot.offset,
                                       size: slot.size, empty: slot.empty)
                })
        }
        var cseLayoutIssues: [Issue] = []
        if let layout = fpt?.cseLayout, layout.version == 0x17, layout.checksumValid == false {
            cseLayoutIssues.append(Issue(id: 10, severity: .warning,
                message: "Checksum of the IFWI 1.7 CSE Layout Table at "
                    + "0x\(String(baseOffset + layout.base, radix: 16)) is INVALID."))
        }

        // Boot Partition Descriptor Tables: each non-empty CSE-LT Boot partition
        // opens with a BPDT directory of the ME sub-partitions packed inside it
        // (upstream bpdt_anl, MEA.py 11850–12107). A pre-IFWI engine has no CSE
        // LT and therefore no boot partitions → nil. No Issue is raised on a bad
        // 1.7 CRC: upstream only displays that Checksum, it does not error.
        let bootPartitions: [BPDT]? = fpt?.cseLayout.flatMap { layout in
            layout.slots.compactMap { slot in
                guard slot.name.hasPrefix("Boot"), !slot.empty else { return nil }
                let hi = min(slot.offset + slot.size, region.count)
                guard let bpdtBase = IFWI.firstBpdt(in: region, lo: slot.offset, hi: hi),
                      let info = IFWI.bpdtTable(in: region, at: bpdtBase,
                                                partitionName: slot.name)
                else { return nil }
                return BPDT(
                    offset: baseOffset + info.base,
                    partitionName: slot.name,
                    version: info.version,
                    redundancy: info.redundancy,
                    checksumValid: info.checksumValid,
                    fitMajor: info.fitMajor, fitMinor: info.fitMinor,
                    fitHotfix: info.fitHotfix, fitBuild: info.fitBuild,
                    entries: info.slots.enumerated().map { index, slot in
                        BPDTPartition(id: index, name: slot.name, type: slot.type,
                                      offset: baseOffset + slot.offset,
                                      size: slot.size, empty: slot.empty)
                    })
            }
        }

        // Phase 9: the CSE file system. The oldest layout — MFS — appears as a
        // raw flash region on both real dumps (CSME 12.0.3 and CSME 15.0.30), in
        // an FPT partition named "MFS". Decode its volume (page inventory →
        // system chunk assembly → volume header + FAT) entirely from bytes,
        // verified byte-for-byte on both. The newer EFST/EFS/FTBL layout lives
        // inside the Huffman vfs/fpf module bodies (needs decompression targets)
        // and is a later increment.
        var mfsVolume: MFSVolume? = nil
        // The parsed low-level volume facts are retained so the identity-gated
        // Home-Directory / per-file Integrity decode below can re-walk the file
        // bytes once variant/major/minor (both layout selectors) are known.
        var mfsInfo: MFSVolumeInfo? = nil
        var mfsIssues: [Issue] = []
        // An MFS *backup* area — an FPT partition named "MFSB" (upstream
        // mfsb_found) or a main "MFS" region in backup state — decodes as MFSB
        // header/entry records, not as a paged volume. Resolved after the page
        // decode below: a page-less main region falls back here; a dedicated
        // "MFSB" partition always lands here.
        var mfsBackup: MFSBackup? = nil
        var mfsBackupIssues: [Issue] = []
        if let mfsRegion = regions.first(where: { $0.name == "MFS" }) {
            let volumeOffset = mfsRegion.offset - baseOffset
            if let info = MFSParser.parse(in: region, offset: volumeOffset,
                                          size: mfsRegion.size) {
                mfsInfo = info
                // The present low-level files are the used records whose FAT chain
                // assembled real content; upstream lists those, not empty records.
                let present = info.files.filter { !$0.content.isEmpty }
                mfsVolume = MFSVolume(
                    offset: mfsRegion.offset, pageSize: info.pageSize,
                    pageCount: info.systemPageCount + info.dataPageCount,
                    systemPageCount: info.systemPageCount,
                    dataPageCount: info.dataPageCount,
                    signatureValid: info.volumeSignatureValid,
                    volumeSize: info.volumeSize,
                    computedVolumeSize: info.computedVolumeSize,
                    fileRecordCount: info.fileRecordCount,
                    usedFileCount: info.usedFileCount,
                    ftblDictionary: info.ftblDictionary,
                    ftblPlatform: info.ftblPlatform,
                    ftblReserved: info.ftblReserved,
                    usesFTBL: info.usesFTBL,
                    presentFileCount: present.count,
                    fileBytes: present.reduce(0) { $0 + $1.content.count },
                    // Where each file is, moved from the volume's buffer to the
                    // image; the digest is of the whole chain until the
                    // Integrity split below says where the content ends.
                    files: present.map {
                        MFSFile(index: $0.index, size: $0.content.count,
                                extents: $0.extents.map {
                                    ($0.lowerBound + mfsRegion.offset)..<($0.upperBound + mfsRegion.offset)
                                },
                                contentDigest: Digest.sha256Hex($0.content),
                                chainIntact: $0.intact)
                    },
                    // The Configuration streams are filled in phase 9: which
                    // record struct they carry is `get_cfg_rec_size`, and that
                    // needs the identity this phase does not have yet.
                    configurations: [])
                if !info.volumeSignatureValid {
                    mfsIssues.append(Issue(id: 8, severity: .warning,
                        message: "MFS volume at 0x\(String(mfsRegion.offset, radix: 16)) "
                            + "is present but its assembled System volume header is "
                            + "missing or its signature is invalid."))
                } else if !info.fileChainsIntact {
                    mfsIssues.append(Issue(id: 13, severity: .warning,
                        message: "MFS volume at 0x\(String(mfsRegion.offset, radix: 16)) "
                            + "has a low-level file whose FAT chunk chain is corrupt "
                            + "(ends early or cycles)."))
                }
            } else {
                // A main MFS region that carries no MFS pages may instead be in
                // *backup* state — its first bytes are the MFSB signature (a
                // hot/corrupt volume). Upstream mfs_anl enters the same R0/R1
                // branches there (MEA.py 7528), so try the backup decode before
                // declaring the partition unrecognizable.
                mfsBackup = MFSBackupDecoder.parse(in: region,
                                                   offset: volumeOffset,
                                                   size: mfsRegion.size,
                                                   absoluteOffset: mfsRegion.offset)
                if mfsBackup == nil {
                    mfsIssues.append(Issue(id: 8, severity: .warning,
                        message: "Skipped MFS partition at 0x\(String(mfsRegion.offset, radix: 16)): "
                            + "unrecognizable format (no MFS pages found)."))
                }
            }
        }

        // A dedicated MFS Backup partition (FPT name "MFSB") is decoded as a
        // backup area outright; it outranks the main-region fallback above.
        if mfsBackup == nil,
           let mfsbRegion = regions.first(where: { $0.name == "MFSB" }) {
            mfsBackup = MFSBackupDecoder.parse(in: region,
                                               offset: mfsbRegion.offset - baseOffset,
                                               size: mfsbRegion.size,
                                               absoluteOffset: mfsbRegion.offset)
            if mfsBackup == nil {
                mfsBackupIssues.append(Issue(id: 8, severity: .warning,
                    message: "Skipped MFS Backup partition at 0x\(String(mfsbRegion.offset, radix: 16)): "
                        + "unrecognizable format."))
            }
        }

        // Mirror the errors upstream raises for a decoded backup area
        // (MEA.py 7540–7542 / 7560–7562 / 7569–7572 / 7588–7614) into two
        // aggregated warnings: one for the header, one for the body/entries.
        if let backup = mfsBackup {
            switch backup.format {
            case .r0:
                if !backup.headerCRCValid {
                    mfsBackupIssues.append(Issue(id: 17, severity: .warning,
                        message: "MFS Backup at 0x\(String(backup.offset, radix: 16)) "
                            + String(format: "(R0) Header CRC-32 0x%08X is INVALID.",
                                     backup.headerCRCStored)))
                }
                if backup.reconstructedVolumeParses == false {
                    mfsBackupIssues.append(Issue(id: 18, severity: .warning,
                        message: "MFS Backup at 0x\(String(backup.offset, radix: 16)) (R0) "
                            + "body does not reconstruct into a valid MFS volume."))
                }
            case .r1:
                var headerDefects: [String] = []
                if backup.headerRevisionValid == false {
                    headerDefects.append(String(format: "Revision %d, expected 1",
                                                 backup.headerRevision ?? 0))
                }
                if !backup.headerCRCValid {
                    headerDefects.append(String(format: "Header CRC-32 0x%08X is INVALID",
                                                backup.headerCRCStored))
                }
                if !headerDefects.isEmpty {
                    mfsBackupIssues.append(Issue(id: 17, severity: .warning,
                        message: "MFS Backup at 0x\(String(backup.offset, radix: 16)) (R1): "
                            + headerDefects.joined(separator: "; ") + "."))
                }
                var entryDefects: [String] = []
                for entry in backup.entries {
                    var defects: [String] = []
                    if !entry.revisionValid {
                        defects.append(String(format: "Revision %d, expected 1", entry.revision))
                    }
                    if !entry.headerCRCValid {
                        defects.append(String(format: "Entry Header CRC-32 0x%08X is INVALID",
                                              entry.headerCRCStored))
                    }
                    if !entry.dataCRCValid {
                        defects.append(String(format: "Entry Data CRC-32 0x%08X is INVALID",
                                              entry.dataCRCStored))
                    }
                    if !defects.isEmpty {
                        entryDefects.append("entry \(entry.fileIndex) "
                            + defects.joined(separator: ", "))
                    }
                }
                if !entryDefects.isEmpty {
                    mfsBackupIssues.append(Issue(id: 18, severity: .warning,
                        message: "MFS Backup at 0x\(String(backup.offset, radix: 16)) (R1): "
                            + entryDefects.joined(separator: "; ") + "."))
                }
            }
        }

        // Phase 9 (newer FS): the EFS paged filesystem and the FITC
        // ("OEM Configuration") store appear as raw FPT partitions named "EFS"
        // and "FITC" on the newest whole-flash layout (CSME 15.0.30 — the 1.bin
        // dump; EFS @0x267000, FITC @0x1F2000), not inside a Huffman module
        // body. Their decode is purely on-flash bytes: the EFS page inventory,
        // System-page header fields, index permutation and the CRC-32s of the
        // page header / index area / Data Page headers and footers; and the FITC
        // header/length/checksum facts. The EFS *files* (names + per-file
        // integrity) and the FITC *config records* are named and checked through
        // the external FileTable.dat EFST/FTBL rows — a parked DB increment, same
        // wall as the MFS FTBL naming. The older CSME 11/12 layouts carry no EFS
        // region → both stay nil there.
        var efsVolume: EFSVolume? = nil
        var oemConfiguration: OEMConfiguration? = nil
        var fsIssues: [Issue] = []
        if let efsRegion = regions.first(where: { $0.name == "EFS" }) {
            if let efs = EFSParser.parse(in: region,
                                         offset: efsRegion.offset - baseOffset,
                                         size: efsRegion.size,
                                         absoluteOffset: efsRegion.offset,
                                         mfsDictionary: mfsInfo?.ftblDictionary) {
                efsVolume = efs
                // Mirror the errors upstream raises while still decoding the
                // structure: fold the non-expected structural/CRC findings into
                // one warning rather than one Issue per line.
                let defects = Self.efsDefects(efs)
                if !defects.isEmpty {
                    fsIssues.append(Issue(id: 15, severity: .warning,
                        message: "EFS partition at 0x\(String(efsRegion.offset, radix: 16)): "
                            + defects.joined(separator: "; ") + "."))
                }
            } else {
                fsIssues.append(Issue(id: 14, severity: .warning,
                    message: "Skipped EFS partition at 0x\(String(efsRegion.offset, radix: 16)): "
                        + "unrecognizable format (no System page)."))
            }
        }
        if let fitcRegion = regions.first(where: { $0.name == "FITC" }),
           let cfg = FITCParser.parse(in: region,
                                      offset: fitcRegion.offset - baseOffset,
                                      size: fitcRegion.size,
                                      absoluteOffset: fitcRegion.offset) {
            oemConfiguration = cfg
            var defects: [String] = []
            if cfg.headerCRCValid == false {
                defects.append("Header CRC-32 is INVALID")
            }
            if cfg.dataCRCValid == false {
                defects.append("Data CRC-32 is INVALID")
            }
            if cfg.paddingAllFF == false {
                defects.append("data in padding, possibly unknown Header revision")
            }
            if !defects.isEmpty {
                fsIssues.append(Issue(id: 16, severity: .warning,
                    message: "FITC partition at 0x\(String(fitcRegion.offset, radix: 16)): "
                        + defects.joined(separator: "; ") + "."))
            }
        }

        // Phase 12 (GSC, upstream-map row 79): a GSC "INFO" $FPT partition.
        // Upstream info_anl (MEA.py 9134) decodes one during the partition walk
        // of a GSC-family image — a u32 revision (must be 1) then a GSC_Info_FWI
        // image header and the trailing GSC_Info_IUP rows. Only such images name
        // an FPT partition "INFO", so the name gates the decode (it stays nil on
        // the CSME/IUP dumps, none of which carry one). No GSC dump exists among
        // the oracles — this path is fixture-exercised.
        var gscInfo: GSCInfo? = nil
        var gscInfoIssues: [Issue] = []
        if let infoRegion = regions.first(where: { $0.name == "INFO" }),
           let info = GSCInfoParser.decode(in: region,
                                           offset: infoRegion.offset - baseOffset,
                                           size: infoRegion.size,
                                           baseOffset: baseOffset) {
            gscInfo = info
            if !info.revisionValid {
                gscInfoIssues.append(Issue(id: 12, severity: .warning,
                    message: "Unknown GSC Information Partition revision "
                        + "\(info.revision) at 0x\(String(infoRegion.offset, radix: 16)); "
                        + "expected 1."))
            }
        }

        // A flash image carries many $MN2/$MAN copies (one per engine/IUP
        // partition, plus recovery copies); identify the *operational* one — on
        // CSME 12/15 the FTPR copy, not the RBEP recovery copy that comes first
        // in file order (the phase-3 fix for the false "not in the database").
        let candidates = ManifestParser.parseCandidates(in: region)
        let manifest = ManifestSelection.selectOperational(candidates: candidates,
                                                           fpt: fpt, in: region)
        let manifestSummary = manifest.map { m -> ManifestSummary in
            let format: ManifestFormat
            switch m.format {
            case .r0: format = .r0
            case .r1: format = .r1
            case .r2: format = .r2
            }
            return ManifestSummary(
                offset: baseOffset + m.base,
                tag: m.tag,
                format: format,
                major: m.major, minor: m.minor, hotfix: m.hotfix, build: m.build,
                svn: m.svn, day: m.day, month: m.month, year: m.year,
                keyHash: m.rsaPublicKey.map { Digest.sha256Hex($0) },
                signatureHash: m.rsaSignature.map { Digest.sha256Hex($0) },
                vcn: m.vcn,
                // Row 11 (Production Ready): a pre-CSE (R0) ME 8–10 / TXE
                // image keeps this bit in a `$DAT` marker past the manifest
                // rather than in the manifest's own flags — and an ME 2–7 has
                // none at all, which is why the console prints no such row
                // for one. An R1/R2 manifest carries it in Flags bit 0.
                productionReady: m.format == .r0
                    ? PreCSEME.productionReady(in: region, manifestBase: m.base)
                    : m.pvBit
            )
        }

        // The operational partition's module directory: the $CPD that owns the
        // chosen manifest (the back-scan ManifestSelection's fallback uses).
        // An FPT-selected manifest with no owning $CPD yields nil (still reported
        // by the manifest summary alone). Directory *integrity* (R1 Checksum-8 /
        // R2 CRC-32, trailing-empty-entry overrun, content-overflow) surfaces as
        // Issues next to the decoded facts.
        var codePartition: CodePartition? = nil
        var cpdIssues: [Issue] = []
        if let m = manifest,
           let owner = CPDParser.findPrecedingCPD(in: region, before: m.base) {
            let header = owner.header
            let entries = CPDParser.entries(of: header, in: region, cpdBase: header.base)
            let checksumValid = CPDParser.checksumValid(header, in: region)
            if let checksumValid, !checksumValid {
                cpdIssues.append(Issue(id: 4, severity: .warning,
                    message: "Checksum of $CPD partition \"\(header.partitionName)\" is INVALID."))
            }
            let trailing = CPDParser.trailingEmptyEntryCount(of: header, in: region)
            if trailing > 0 {
                let noun = trailing == 1 ? "entry" : "entries"
                cpdIssues.append(Issue(id: 5, severity: .note,
                    message: "$CPD partition \"\(header.partitionName)\" has \(trailing) empty "
                        + "trailing module \(noun) beyond its declared count "
                        + "(\(header.numModules))."))
            }
            let contentEnd = CPDParser.moduleContentEnd(of: header, entries: entries)
            if contentEnd > region.count {
                cpdIssues.append(Issue(id: 6, severity: .warning,
                    message: "Modules of $CPD partition \"\(header.partitionName)\" extend past "
                        + "the end of the region (content end 0x\(String(contentEnd, radix: 16)) "
                        + "> region size 0x\(String(region.count, radix: 16)))."))
            }
            // Header-revision family, chosen from the manifest alone (stage-1,
            // no DB): decides which tag headers decode as their `_R2` structs.
            let family = CPDExtensionParser.family(
                major: m.major, minor: m.minor, hotfix: m.hotfix, build: m.build,
                year: m.year, month: m.month, keyLength: m.rsaPublicKey?.count)

            // CSE extension chain of the chosen manifest's own module (upstream
            // ext_anl .man): the entry whose content base holds the manifest is
            // the partition's manifest module. Its size bounds the walk; the
            // chain starts right after the manifest struct.
            let extensions: [CPDExtension]? = entries.first { entry in
                !entry.isHuffman && header.base + entry.offset == m.base && entry.size > 0
            }.map { module in
                CPDExtensionParser.decode(
                    in: region,
                    moduleContentBase: m.base,
                    moduleSize: Int(module.size),
                    chainStart: m.base + m.headerLengthBytes,
                    family: family,
                    baseOffset: baseOffset)
            }

            // Per-module metadata: a `.met` companion (name suffix `.met`, always
            // uncompressed) has a body that *is* an extension chain starting at
            // its content base — its leading 0x0A block carries the owner
            // module's compression / encryption / sizes / hash. The manifest
            // module's own `.man` chain (surfaced as `CodePartition.extensions`)
            // is attached to its row too, so every carrier shows its blocks.
            var modules: [CPDModule] = []
            for (index, entry) in entries.enumerated() {
                var rowExtensions: [CPDExtension]? = nil
                if !entry.isHuffman, entry.size > 0 {
                    if entry.name.hasSuffix(".met") {
                        rowExtensions = CPDExtensionParser.decodeMetBody(
                            in: region,
                            contentBase: header.base + entry.offset,
                            bodySize: Int(entry.size),
                            family: family,
                            baseOffset: baseOffset)
                    } else if header.base + entry.offset == m.base {
                        rowExtensions = extensions   // the manifest module itself
                    }
                }
                modules.append(CPDModule(
                    id: index, name: entry.name, offset: entry.offset,
                    isHuffman: entry.isHuffman, size: Int(entry.size),
                    extensions: rowExtensions))
            }
            codePartition = CodePartition(
                name: header.partitionName,
                offset: baseOffset + header.base,
                headerVersion: header.headerVersion,
                headerLength: header.headerLength,
                entryCount: header.numModules,
                checksumValid: checksumValid,
                modules: modules,
                extensions: extensions)
        }

        // Phase 11: the chosen manifest's RSA signature validity. Nil when not
        // checkable — no RSA block decoded, a window that does not fit the
        // region, or a degenerate modulus (synthetic fixtures) — and that stays
        // nil rather than raising an issue (upstream's "Empty RSA block" is
        // reported *valid*, its pow crash is a different, non-real edge).
        //
        // The region's own SHA-256/SHA-384/CRC-32 are deliberately *not* taken
        // here: they are three passes over the whole buffer that answer three
        // detail rows, and they were about two thirds of the work of a parse.
        // `checksums` therefore comes back nil and the caller asks for it with
        // `checksums(of:)` when something is actually going to read it.
        let rsaSignatureValid = manifest.flatMap { Self.rsaSignatureValid(for: $0, in: region) }

        var issues: [Issue] = []
        if fpt == nil {
            issues.append(Issue(id: 1, severity: .note,
                                message: "No $FPT partition table found in the region."))
        }
        issues.append(contentsOf: cpdIssues)
        issues.append(contentsOf: mfsIssues)
        issues.append(contentsOf: mfsBackupIssues)
        issues.append(contentsOf: fsIssues)
        issues.append(contentsOf: gscInfoIssues)
        issues.append(contentsOf: cseLayoutIssues)
        if rsaSignatureValid == false {
            let m = manifest
            issues.append(Issue(id: 9, severity: .error,
                message: "RSA Signature of \(m?.tag ?? "manifest") at "
                    + "0x\(String(baseOffset + (m?.base ?? 0), radix: 16)) is INVALID."))
        }

        // No manifest: nothing to identify, and no database is needed — return
        // the structural facts immediately (keeps a pure-FPT parse offline).
        guard let manifest else {
            return FirmwareAnalysis(
                family: .unknown, variant: "",
                version: Version(major: 0, minor: 0, hotfix: 0, build: 0),
                securityVersion: nil, release: .unknown, type: .region,
                sku: "", platform: "", manufactureDate: nil,
                sizeBytes: region.count, databaseName: nil,
                rsaSignatureValid: nil, checksums: nil,
                regions: regions, manifest: manifestSummary,
                codePartition: nil, mfsVolume: mfsVolume,
                cseLayoutTable: cseLayoutTable, bootPartitions: bootPartitions,
                mmeDirectory: nil, gscInfo: gscInfo,
                efsVolume: efsVolume, oemConfiguration: oemConfiguration,
                platformFamily: platformFamily,
                issues: issues)
        }

        // ——— Stage 2: identification — awaits the live MEA.dat once, then
        // continues this same analysis (finish-after-data, no re-parse). ———
        let database = try await data.database()
        let hasRomBypass = regions.contains {
            $0.name == "ROMB" && $0.size != 0 && $0.size != 0xFFFF_FFFF
                && $0.offset != 0xFFFF_FFFF
        }
        let identity = Identifier.identify(
            manifest: manifest, database: database, hasRomBypass: hasRomBypass,
            moduleNames: codePartition?.modules.map(\.name) ?? [])

        if !identity.identified {
            // var_rsa_db == False path of get_variant: key matched nothing usable.
            issues.append(Issue(id: 2, severity: .note,
                                message: "RSA public key not found in the firmware database; "
                                    + "variant could not be determined."))
        } else {
            // Ours, past upstream: not said of a generation newer than any key
            // or firmware row the database holds (CSME 18+ against a database
            // that stops at 16) — it could not be in it, so the note would say
            // nothing.
            let beyondDatabase = database.newestKnownMajor(variant: identity.variant)
                .map { identity.major > $0 } ?? false
            if identity.databaseName == nil && !beyondDatabase {
                // note_new_fw (~9958): a recognised engine whose firmware row is absent.
                issues.append(Issue(id: 3, severity: .note,
                                    message: "This firmware is not in the database."))
            }
        }

        if let cp = codePartition {
            // Phase 8 integrity, LZMA half: every module whose `.met` advertises
            // LZMA and no encryption must decompress and match its stored hash.
            // No dictionary and no database — so, unlike the Huffman half, it
            // runs for a firmware that was not identified too.
            issues.append(contentsOf: Self.lzmaValidationIssues(
                for: cp, in: region, baseOffset: baseOffset))
        }

        // Phase 10: CSME 12+ SKU ("Consumer H") from the operational partition's
        // CSE_Ext_0C/0x0F_R2 facts + the matched MEA.dat row's platform cell.
        // The top-level `platform` (chipset support, e.g. "CNP"/"TGP") is gated on
        // the MFS PCH-init decode (`pch_init_final`) upstream — a later increment
        // — so it stays empty for the MFS-carrying dumps.
        let skuText = Self.skuText(identity: identity, codePartition: codePartition,
                                   year: manifest.year, month: manifest.month)

        // Phase 12 (IUP): the Independent PMC/PCHC/PHY families fill the
        // top-level Chipset Support platform, Chipset SKU letter and PMC chipset
        // stepping straight from their manifest identity (pmc/pchc/phy_anl) —
        // no MFS/PCH-init involved. CSE families return nil here and keep the
        // Phase-10 CSME SKU / empty platform.
        let iup = IUPDescriptor.facts(family: identity.family,
                                      variant: identity.variant,
                                      major: identity.major,
                                      minor: identity.minor,
                                      hotfix: identity.hotfix)

        // Phase 12 (pre-CSE ME, upstream-map row 50): the classic `$SKU`
        // SKU_Attributes (SKU_Attributes/`get_flags`, MEA.py 1044–12654) fills
        // the `SKU` and `Chipset Support` rows of the `.me` family (major 2–10)
        // — e.g. ME10 `SKUType 0` → "5MB", `minor 0` → "WPT-LP". The decode is
        // DB-free (pure byte scan from the manifest), so it runs once identity
        // has named the family `.me`; other families return nil here and keep
        // the Phase-10 CSME SKU / empty platform / IUP path above.
        let preCSE = identity.family == .me
            ? PreCSEME.summary(in: region, manifestBase: manifest.base,
                               major: identity.major, minor: identity.minor,
                               hotfix: identity.hotfix, build: identity.build)
            : nil

        // Phase 12 (pre-CSE ME, upstream-map rows 51/52): the `$MME` module
        // directory (+ trailing `$MCP`) of an R0 `.me` manifest (`$MN2` ME 6–10,
        // `$MAN` ME 2–5). Upstream walks these rows only for region-size /
        // uncharted-partition math, so the directory facts are surfaced as a
        // self-contained inventory (see `MMEModuleDirectory`). An R0 manifest
        // whose declared directory under-decodes (a row's tag was not `$MME`,
        // upstream's sanity break) is noted, never repaired.
        var moduleInventory: MMEModuleDirectory? = nil
        if identity.family == .me, manifest.format == .r0 {
            let mme = PreCSEModule.decode(
                in: region, manifestBase: manifest.base,
                headerLengthBytes: manifest.headerLengthBytes,
                manifestTag: manifest.tag,
                declaredModules: manifest.numModules ?? 0,
                baseOffset: baseOffset)
            if let mme, mme.modules.count < mme.declaredModules {
                issues.append(Issue(id: 11, severity: .note,
                    message: "Pre-CSE \(manifest.tag) module directory declares "
                        + "\(mme.declaredModules) modules but only "
                        + "\(mme.modules.count) `$MME` rows decoded."))
            }
            moduleInventory = mme
        }

        // Phase 12 (GSC OROM, upstream-map rows 30/80): when the region is an
        // OROM firmware image (upstream `is_orom_img`), scan it for `orom_pat`
        // and decode each GSC_OROM_Header + GSC_OROM_PCI_Data pair (MEA.py
        // 12149–12179). Non-OROM regions keep nil. No OROM dump exists among
        // the oracles — the gate is dormant until an OROM RSA key matches the
        // database, and the decoder is fixture-exercised.
        let oromImages: [GSCOROMImage]? = identity.family == .orom
            ? GSCOROM.decode(in: region, baseOffset: baseOffset) : nil

        // Phase 12 (upstream-map rows 54/55): the RBE/PM metadata table of the
        // operational code partition. Upstream `get_rbe_pm_met` (MEA.py 9711)
        // scans the decompressed body of the `pm`/`rbe` module for the run of
        // contiguous `RBE_PM_Metadata` rows (VEN_ID 0x8086). An uncompressed body
        // decodes purely structurally; a Huffman one (the real dumps) needs the
        // live dictionary for this identity and is skipped when the fetch fails
        // or the identity carries no variant/major. Both are best-effort: nil
        // simply means no decodable pm/rbe module body was present.
        let rbePm: [RBE_PMMetadata]?
        if let cp = codePartition {
            let huffmanPM = cp.modules.contains {
                ($0.name == "pm" || $0.name == "rbe") && $0.isHuffman
            }
            let dictionaries = huffmanPM ? try? await data.huffmanDictionaries() : nil
            rbePm = Self.rbePmMetadata(for: cp, in: region, baseOffset: baseOffset,
                                       variant: identity.variant, major: identity.major,
                                       minor: identity.minor, dictionaries: dictionaries)
        } else {
            rbePm = nil
        }

        // Phase 8 integrity, Huffman half — after the metadata table, whose
        // hashes are what a module without a `.met` is checked against. Every
        // Huffman module the directory can place is decompressed against the
        // live Huffman.dat dictionary for this (variant, major, minor): one with
        // a `.met` must come out at its declared size, one without must hash to
        // a row of the table. Best-effort: a missing/unfetchable dictionary
        // skips the check rather than failing the analysis, and an image the
        // engine could not name has no dictionary to pick.
        var unmatchedHashes: [String]? = nil
        if identity.identified, let cp = codePartition,
           Self.hasHuffmanModuleToValidate(cp, in: region, baseOffset: baseOffset) {
            let dictionaries = try? await data.huffmanDictionaries()
            // The FTPR `pm` table's hashes, and those of every RBEP `rbe` table.
            let rbeHashes = Self.rbeMetadataHashes(
                atCPDs: Self.rbepOffsets(fpt: fpt, bootPartitions: bootPartitions,
                                         baseOffset: baseOffset)
                    .filter { $0 != cp.offset - baseOffset },
                in: region, baseOffset: baseOffset,
                family: CPDExtensionParser.family(
                    major: manifest.major, minor: manifest.minor, hotfix: manifest.hotfix,
                    build: manifest.build, year: manifest.year, month: manifest.month,
                    keyLength: manifest.rsaPublicKey?.count),
                variant: identity.variant, major: identity.major, minor: identity.minor,
                dictionaries: dictionaries)
            issues.append(contentsOf: Self.huffmanValidationIssues(
                for: cp, in: region, baseOffset: baseOffset,
                variant: identity.variant, major: identity.major, minor: identity.minor,
                dictionaries: dictionaries, rbePmHashes: (rbePm ?? []).map(\.hash) + rbeHashes))

            // What the tables list that no module accounts for, over every
            // `$CPD` partition the image lists — the operational one first, each
            // partition name once (Boot 2's backup of Boot 1 adds nothing).
            let tables = (rbePm ?? []).map(\.hash) + rbeHashes
            if !tables.isEmpty {
                let family = CPDExtensionParser.family(
                    major: manifest.major, minor: manifest.minor, hotfix: manifest.hotfix,
                    build: manifest.build, year: manifest.year, month: manifest.month,
                    keyLength: manifest.rsaPublicKey?.count)
                var partitions = [cp]
                var names: Set<String> = [cp.name]
                for offset in Self.partitionOffsets(fpt: fpt, bootPartitions: bootPartitions,
                                                    baseOffset: baseOffset) {
                    guard let partition = Self.codePartition(atCPD: offset, in: region,
                                                             baseOffset: baseOffset, family: family),
                          names.insert(partition.name).inserted else { continue }
                    partitions.append(partition)
                }
                unmatchedHashes = Self.unmatchedMetadataHashes(
                    tables, among: partitions, in: region, baseOffset: baseOffset,
                    dictionary: dictionaries?.dictionary(variant: identity.variant,
                                                         major: identity.major, minor: identity.minor))
            }
        }

        // Phase 9 (structural): the Unlock Token Flags. An image may carry a
        // debug unlock token as an FPT partition named "UTOK" or "STKN", and
        // such a partition may *end* with a 0x20-byte `UTFL` structure
        // (upstream reads it at the partition's tail, MEA.py 6637/6650). It is
        // optional there and optional here: a token without the tag is not a
        // finding, and the list simply has no row for it.
        let unlockTokenFlags = regions
            .filter { UnlockTokenParser.partitionNames.contains($0.name) }
            .compactMap {
                UnlockTokenParser.flags(in: region, offset: $0.offset - baseOffset,
                                        size: $0.size, absoluteOffset: $0.offset,
                                        partition: $0.name)
            }

        // Phase 9 (identity-gated): the legacy file-8 Home Directory and the
        // per-reserved-file Integrity tables of a `vfs_starts_at_0`-false volume
        // (CSME 11–14 + SPS/TXE analogues), mirroring upstream `mfs_home_anl` and
        // the reserved walk (get_sec_hdr_size / get_vfs_start_0). Both selectors
        // need variant/major/minor, so this decode is deferred past identity; a
        // no-manifest region (guard above) or a volume whose files start at 0
        // keeps nil. The gate is the identity selector alone: upstream runs this
        // walk whatever the FTBL triple says, and then hands the files it did
        // not take to the FTBL naming below (`if mfs_file[0] not in
        // mfs_parsed_idx`, MEA.py 8134) — a CSME 14 volume with an FTBL triple
        // gets both. The decode is best-effort and adds no Issues — a dirty
        // file-8 simply yields no Home Directory.
        if !MFSHomeDecoder.vfsStartsAtZero(variant: identity.variant,
                                           major: identity.major,
                                           minor: identity.minor),
           let info = mfsInfo {
            mfsVolume?.homeDirectory = MFSHomeDecoder.homeDirectory(
                files: info.files, variant: identity.variant,
                major: identity.major, minor: identity.minor,
                hotfix: identity.hotfix, platform: info.ftblPlatform)
            mfsVolume?.reservedIntegrity = MFSHomeDecoder.reservedIntegrity(
                files: info.files, variant: identity.variant,
                major: identity.major, minor: identity.minor,
                hotfix: identity.hotfix, platform: info.ftblPlatform,
                isAFS: false)
        }

        // Phase 9 (identity-gated, and the one decode that waits for a
        // database): an FTBL-mode volume's files end with an
        // `MFS_Integrity_Table`, and *which* of them do is not in the bytes —
        // the file table says so (upstream `mfs_home13_anl` reads the flag out
        // of FTBL before it splits the file). So the flags are fetched, the
        // split is byte work, and what lands in the model is the tail's own
        // numbers plus the content length without it.
        //
        // Best-effort in every direction: no table (offline, rate-limited, a
        // volume the table does not describe) leaves every `contentSize` nil
        // and `size` the whole chain, which is what the flash says. No Issue is
        // raised — a missing database is not a finding about the firmware.
        //
        // One read serves both file systems: the EFS walk below needs the same
        // table (its own `EFST` half, and the `FTBL` flags beside it), and the
        // source answers the second ask out of what the first fetched.
        //
        // The chipset-table read below asks the same table a third question:
        // which record of an ID-keyed (0xC) Intel Configuration is the
        // `mphytbl*` file, a thing only the `FTBL` row keyed by its File ID
        // says.
        let configRecordSize = MFSHomeDecoder.configRecordSize(
            variant: identity.variant, major: identity.major,
            minor: identity.minor, platform: mfsInfo?.ftblPlatform ?? -1)
        let intelConfiguration = Self.moduleBody(named: "intl.cfg",
                                                 of: codePartition,
                                                 in: region, baseOffset: baseOffset)
        var fileTable: FileTable? = nil
        if mfsVolume?.usesFTBL == true || efsVolume != nil
            || (configRecordSize == 0xC
                && (mfsInfo != nil || intelConfiguration != nil)) {
            fileTable = try? await data.fileTable()
            if fileTable?.isEmpty == true { fileTable = nil }
        }
        if mfsVolume?.usesFTBL == true, let info = mfsInfo, !info.files.isEmpty,
           let table = fileTable {
            let resolution = table.resolve(platform: info.ftblPlatform,
                                           dictionary: info.ftblDictionary)
            let protected = Set(table.records(namingFileIndices: Set(info.files.map(\.index)),
                                              platform: resolution.platform,
                                              dictionary: resolution.dictionary)
                .filter { $0.value.integrity }.keys)
            let splits = MFSHomeDecoder.ftblFileIntegrity(
                files: info.files, protectedIndices: protected,
                variant: identity.variant, major: identity.major,
                minor: identity.minor, platform: info.ftblPlatform)
            let byIndex = Dictionary(uniqueKeysWithValues: splits.map { ($0.fileIndex, $0) })
            let contents = Dictionary(info.files.map { ($0.index, $0.content) },
                                      uniquingKeysWith: { first, _ in first })
            if var volume = mfsVolume {
                volume.files = volume.files.map { file in
                    guard let split = byIndex[file.index] else { return file }
                    var file = file
                    file.contentSize = split.contentSize
                    file.integrity = split.integrity
                    if let content = contents[file.index] {
                        file.contentDigest = Digest.sha256Hex(content.prefix(split.contentSize))
                    }
                    return file
                }
                mfsVolume = volume
            }
        }

        // Phase 9 (identity-gated, database): the EFS volume's files. Its Data
        // pages are one flat byte area with no directory in them — the offsets
        // that cut it into files are the file table's `EFST` records, and which
        // of those files end with an Integrity table is the `FTBL` flag beside
        // them (upstream calls that read necessary, not optional: without the
        // flag a file's content length cannot be worked out, MEA.py 8846). The
        // platform and dictionary are the *MFS* volume's, as upstream hands
        // them to `efs_anl`; the revision is the EFS System page's own.
        //
        // Best-effort like the MFS split: no table, no `EFST` for this volume,
        // or a table whose offsets the data area does not carry leaves `files`
        // empty, which is the honest answer about a volume that names nothing
        // itself. No Issue — a missing database is not a finding about the
        // firmware.
        //
        // Ours, past upstream: where `FileTable.dat` names nothing for the
        // volume, or names it only through a platform it had to assume (CSME
        // 18 and later write platform 0x12, which the file does not carry), the
        // tables the Flash Image Tools themselves carry are tried
        // (`MFITFileTables.choose`) — the one that fits the volume's bytes
        // locates its files, and the volume says which (`fileTable`).
        if var efs = efsVolume,
           let efsRegion = regions.first(where: { $0.name == "EFS" }) {
            let area = EFSParser.dataArea(in: region,
                                          offset: efsRegion.offset - baseOffset,
                                          size: efsRegion.size,
                                          order: efs.dataPageOrder)
            let located = Self.locateEFSFiles(
                area: area, volume: efs, fileTable: fileTable,
                mfsPlatform: mfsInfo?.ftblPlatform ?? -1,
                mfsDictionary: mfsInfo?.ftblDictionary ?? -1,
                family: identity.family,
                firmware: FITVersion(major: identity.major, minor: identity.minor,
                                     hotfix: identity.hotfix, build: identity.build))
            if let located {
                // Where each file is in the image: its stored bytes, after the
                // 4-byte metadata, through the pages the area was read from.
                let pages = EFSParser.dataAreaPages(in: region,
                                                    offset: efsRegion.offset - baseOffset,
                                                    size: efsRegion.size,
                                                    order: efs.dataPageOrder)
                    .map { ($0.lowerBound + baseOffset)..<($0.upperBound + baseOffset) }
                efs.files = EFSParser.files(
                    dataArea: area, entries: located.entries,
                    integrityFileIDs: located.protected,
                    variant: identity.variant, major: identity.major,
                    minor: identity.minor, platform: located.platform)
                    .map { file in
                        var file = file
                        let start = file.dataOffset + EFSParser.metadataSize
                        file.extents = EFSParser.extents(of: start..<(start + file.storedSize),
                                                         through: pages)
                        return file
                    }
                efs.fileTable = located.table
                if located.emptyUnderEveryTable { efs.emptyUnderEveryTable = true }
                efsVolume = efs
            }
        }

        // Phase 9 (identity-gated): the Intel (6) and OEM (7) Configuration
        // record streams. Which record struct they carry is not in the bytes —
        // `get_cfg_rec_size` answers it from variant/major/minor and the FTBL
        // platform (0x1C named records on CSME 11/12 and their analogues, 0xC
        // ID-keyed ones on CSME 13–16) — so the decode waits for the identity
        // rather than guessing the stride from the layout, which would read one
        // struct as the other and print a table of nonsense.
        var mfsConfigurations: [MFSConfigDecode] = []
        var mfsConfigurationsByID: [MFSConfigIDDecode] = []
        if let info = mfsInfo {
            let decoded = MFSHomeDecoder.configurations(
                files: info.files, variant: identity.variant,
                major: identity.major, minor: identity.minor,
                platform: info.ftblPlatform)
            mfsConfigurations = decoded.byName
            mfsConfigurationsByID = decoded.byID
            mfsVolume?.configurations = decoded.byName.map {
                MFSConfiguration(owningFile: $0.owningFile,
                                 records: $0.records.map(Self.configRecord))
            }
            if !decoded.byID.isEmpty {
                mfsVolume?.configurationsByID = decoded.byID.map {
                    MFSConfigurationByID(owningFile: $0.owningFile,
                                         records: $0.records.map(Self.configRecord))
                }
            }
        }

        // Phase 9 (identity-gated): the FITC partition's own payload, which is
        // one more Configuration record stream — low-level file 7, the OEM
        // `fitc.cfg`, kept as a partition of its own on the newer whole-flash
        // layouts (upstream `fitc_anl` hands it straight to `mfs_cfg_anl`,
        // MEA.py 8611). The header facts were read in the structural phase; the
        // records need the same identity-selected struct as a volume's, so they
        // are read here, off the partition's bytes again.
        if var oem = oemConfiguration,
           let fitcRegion = regions.first(where: { $0.name == "FITC" }),
           let payload = FITCParser.configPayload(in: region,
                                                  offset: fitcRegion.offset - baseOffset,
                                                  size: fitcRegion.size) {
            let size = MFSHomeDecoder.configRecordSize(
                variant: identity.variant, major: identity.major,
                minor: identity.minor, platform: mfsInfo?.ftblPlatform ?? -1)
            if size == 0xC {
                oem.recordsByID = (MFSParser.decodeConfigIDRecords(payload) ?? [])
                    .map(Self.configRecord)
            } else if let records = MFSParser.decodeConfigRecords(payload) {
                oem.records = records.map(Self.configRecord)
            }
            // Where the records' own bytes are: the partition's address plus
            // its header, which is 0x10 on the revision-1 layout and 0x04 on
            // the alpha one whose first u32 is the length. A record's `offset`
            // is relative to this, so the two together are its bytes in the
            // dump — the read the Manufacturing row and the panel's Full Info
            // both do.
            oem.payloadOffset = fitcRegion.offset + (oem.headerRevision == 1 ? 0x10 : 0x04)
            oemConfiguration = oem
        }

        // Phase 9 (identity-gated, database for the ID-keyed layouts): the
        // Intel Configuration's Chipset Initialization Tables (upstream
        // mphytbl/pch_init_anl). Only the tables' *stepping letters* are
        // identity-gated (variant/major/minor/build + manifest date decide
        // absolute vs bitfield vs build rules), so the decode is deferred past
        // identity. Unlike the Home Directory it is not gated on
        // `vfs_starts_at_0` — a config stream is read wherever its files start.
        //
        // Two sources, in upstream's own order: the MFS volume's low-level file
        // 6 first, then the FTPR `intl.cfg` module, which *replaces* whatever
        // the volume said — with its own empty answer too, exactly as
        // `ext_anl` overwrites `pch_init_final` (MEA.py 5999–6009). A CSME
        // 15/16 FTBL volume carries no file 6 at all, so `intl.cfg` is the only
        // copy it has. Best-effort throughout: no mphytbl record, or no file
        // table to recognise one by, → nil and no Issues.
        //
        // The two land in two places, because they are two facts:
        // `mfsVolume.pchInit` keeps what that volume held, and `chipsetInit`
        // carries the image's answer — which is why the override needs no
        // volume to hang on and an `intl.cfg` beside an MFS-less image is read
        // like any other (upstream reaches that case too, its
        // `get_cfg_rec_size` defaulting without a platform).
        if let info = mfsInfo {
            mfsVolume?.pchInit = configRecordSize == 0x1C
                ? PCHInitDecoder.decode(
                    files: info.files, configurations: mfsConfigurations,
                    variant: identity.variant, major: identity.major,
                    minor: identity.minor, build: identity.build,
                    year: manifest.year, month: manifest.month, day: manifest.day)
                : PCHInitDecoder.decode(
                    files: info.files, configurationsByID: mfsConfigurationsByID,
                    fileTable: fileTable, platform: info.ftblPlatform,
                    dictionary: info.ftblDictionary,
                    variant: identity.variant, major: identity.major,
                    minor: identity.minor, build: identity.build,
                    year: manifest.year, month: manifest.month, day: manifest.day)
        }
        var chipsetInit = mfsVolume?.pchInit
        if let stream = intelConfiguration {
            chipsetInit = PCHInitDecoder.decode(
                intelConfiguration: stream, recordSize: configRecordSize,
                fileTable: fileTable,
                platform: mfsInfo?.ftblPlatform ?? -1,
                dictionary: mfsInfo?.ftblDictionary ?? -1,
                variant: identity.variant, major: identity.major,
                minor: identity.minor, build: identity.build,
                year: manifest.year, month: manifest.month, day: manifest.day)
        }

        // Default-output rows 9/10 (ARB Security Version Number / Version
        // Control Number): hoisted from the operational chain's CSE_Ext_0F
        // ARBSVN/VCN and CSE_Ext_03 VCN (last seen per tag; upstream 6185 and
        // 6245–6246, where 0x03 is preferred and 0x0F is the fallback). The
        // pre-CSE R0 manifest has no extension chain — its +0x34 VCN (already
        // `ManifestSummary.vcn`) is the top-level fallback.
        let chainHoist = CPDExtensionParser.hoist(codePartition?.extensions ?? [])

        // Row 4 (Type) + row 14 (OEM Configuration): the classifier and the OEM
        // detector both answer only once identity has named the family/major.
        // `isIFWI` mirrors upstream's `ifwi_exist` — a non-empty CSE-LT Boot
        // slot present — independent of whether its BPDT decoded. The classifier
        // keeps `.unknown` for families outside the Stock/Update/Extracted axis
        // (Independent, or an ME 2–7 sub-branch the engine has no oracle for);
        // Summary keeps those rows grey.
        let isIFWI = fpt?.cseLayout?.slots.contains { slot in
            slot.name.hasPrefix("Boot") && !slot.empty
        } == true
        let firmwareType = FirmwareTypeClassifier.classify(
            family: identity.family, major: identity.major,
            isIFWI: isIFWI, fpt: fpt, region: region)
        // The four things that raise the File System State to Configured
        // (upstream `oem_config or fitc_found or mfsb_found or cdmd_found`):
        // the Flash Image Tool's own configuration module, and the three
        // configuration partitions.
        let configurationFound = (OEMDetector.fitConfiguration(
            codePartition, in: region, baseOffset: baseOffset) ? ["fitc.cfg"] : [])
            + (fpt?.partitions.filter { part in
                ["FITC", "CDMD", "MFSB"].contains(part.name) && !part.empty
            }.map(\.name) ?? [])
        // What step 2 of row 17 had to go on, said apart from the state: a
        // volume that could not be read leaves the state where the other
        // steps put it, and the reader should know that.
        let efsEvidence = Self.efsEvidence(
            volume: efsVolume,
            partitionOffset: regions.first(where: { $0.name == "EFS" && $0.size > 0 })?.offset)
        // Step 1 of row 17 asks the *identity* selector, not the volume
        // header's FTBL triple: upstream reads the reserved files by index
        // whenever the volume's files do not start at 0 (`get_vfs_start_0`,
        // MEA.py 7465/7888), and names them through FTBL separately. The two
        // disagree on a CSME 14 volume whose triple says FTBL — `usesFTBL`
        // there would claim nothing from indices and report Unconfigured.
        var fileSystemState = MFSStateDecoder.decide(
            vfsStartsAtZero: MFSHomeDecoder.vfsStartsAtZero(variant: identity.variant,
                                                            major: identity.major,
                                                            minor: identity.minor),
            presentFileIndices: mfsInfo?.files
                .filter { !$0.content.isEmpty }
                .map(\.index) ?? [],
            efs: efsEvidence,
            configuration: configurationFound)
        fileSystemState.basis.efsFileTable = efsVolume?.fileTable
            .flatMap { MFITFileTables.table(id: $0)?.toolLabel }
        fileSystemState.basis.efsEmptyUnderEveryTable = efsVolume?.emptyUnderEveryTable

        // ——— The three facts a repair bench asks that MEAnalyzer does not
        // print: whether this image closes Manufacturing on its first boot,
        // which Boot Guard profile it is built for, and which OEM public key
        // hash it carries. Ours; the addresses, the values and the ground truth
        // behind each are in Skills/me-eom-structures/reference/structures.md.
        //
        // The Manufacturing switch is one setting written in two places. The
        // OEM Configuration (FITC) partition holds the record the build wrote —
        // the setting the platform applies when it enters End of Manufacturing
        // — and the MFS volume's own files hold the record as the file system
        // carries it, which is the only copy in a region handed over without
        // its OEM Configuration partition. Both are found by the FTBL File IDs
        // `FileTable.dat` gives those files, which is why the live page needs
        // the database: without it a built image's files carry no IDs, and the
        // page is left unread rather than guessed at.
        //
        // What the *board* has already done — `/home/mca/eom` in the live file
        // system — is read for nothing but the sake of knowing the file system
        // was read: the row answers for the next first boot, not for the
        // machine the dump came from (`ManufacturingState`).
        var liveFileIDs: [Int: Int] = [:]
        var liveFilesResolved = false
        if let info = mfsInfo, let table = fileTable, !info.files.isEmpty,
           info.usesFTBL {
            // Only an FTBL volume's files carry File IDs: an older volume names
            // its records the other way (`MFSConfigurationByID`'s doc comment),
            // and its order is read from file 7 (`EOMSetting`).
            let resolution = table.resolve(platform: info.ftblPlatform,
                                           dictionary: info.ftblDictionary)
            let naming = table.records(namingFileIndices: Set(info.files.map(\.index)),
                                       platform: resolution.platform,
                                       dictionary: resolution.dictionary)
            liveFilesResolved = !naming.isEmpty
            let wanted = [ManufacturingDecoder.FileID.eomConfig,
                          ManufacturingDecoder.FileID.eom,
                          ManufacturingDecoder.FileID.manufLock]
            for file in info.files {
                guard let entry = naming[file.index],
                      let fileID = Int(entry.fileID, radix: 16),
                      wanted.contains(fileID),
                      let first = file.content.first else { continue }
                // The record is 2 bytes and little-endian: the flag is byte 0's
                // bit 0, `FlexibleEomSettings` its bits 1–2, so the first byte
                // is the whole of what the verdict needs.
                liveFileIDs[fileID] = Int(first)
            }
        }
        var imageEOMConfig: Int? = nil
        if let fitc = oemConfiguration, let payload = fitc.payloadOffset,
           let records = fitc.recordsByID {
            for record in records
            where record.fileID == ManufacturingDecoder.FileID.eomConfig {
                let at = payload - baseOffset + record.offset
                if at >= 0, at < region.count {
                    imageEOMConfig = Int(region[region.startIndex + at])
                }
            }
        }
        // The board's own record of having been through End of Manufacturing:
        // read only where the file system's File IDs are, and nil where the
        // volume is an image that never booted.
        let manufacturingLock = liveFileIDs[ManufacturingDecoder.FileID.manufLock]
            .map(ManufacturingDecoder.lock)
        let manufacturing = ManufacturingDecoder.decide(ManufacturingDecoder.Inputs(
            imageEOMConfig: imageEOMConfig,
            imageEOM: identity.family == .csme && (11...14).contains(identity.major)
                ? mfsInfo.flatMap { EOMSetting.isOrdered(in: $0, major: identity.major) } : nil,
            liveEOMConfig: liveFileIDs[ManufacturingDecoder.FileID.eomConfig],
            // The descriptor's BIOS master: all ones in both masks is a
            // descriptor the host may still rewrite, which is the state the
            // factory ships and the one MFIT's own rule about the flag is
            // about. No descriptor (an extracted region) leaves the check out.
            descriptorOpen: descriptorBytes
                .flatMap { FlashDescriptor.biosMaster(in: $0) }
                .map { $0.read == 0xFFF && $0.write == 0xFFF },
            // CSME 11 and later decide this: their descriptors carry the v2
            // access rights the verdict is read from, and the build may
            // order it as well: file 7 of the volume to 14, FITC from 15. An older family has neither, and answers
            // `noSwitch`.
            hasSwitch: identity.family == .csme && identity.major >= 11,
            liveFilesResolved: liveFilesResolved))

        // The ME configuration, file by file: the map's paths, and for each
        // one both copies an image carries of it — the OEM Configuration
        // (FITC) partition's record of the file, or on CSME 11 to 14 the one in
        // the volume's own files 6 and 7, which is what the build wrote, and the
        // MFS volume's own file, which is what the platform holds now. Neither is
        // dropped in favour of the other: the panel shows them side by side,
        // because a setting the platform rewrote and one the build chose answer
        // different questions. A setting the map knows and the file does not carry
        // is left out (`ConfigurationDecoder`); the paths are the ones
        // `FileTable.dat` gives, so this reads on any generation whose files carry
        // File IDs.
        //
        // The map is the one this generation and this half of it have: a
        // generation nobody has mapped yet reads no configuration at all rather
        // than another generation's offsets, and a half a dump cannot name is
        // read as the mobile one (`MEConfigurationMap.forME(major:family:)`).
        let configurationMap = MEConfigurationMap.forME(major: identity.major,
                                                        family: platformFamily)
        var imageConfigurationBytes: [String: Data] = [:]
        var liveConfigurationBytes: [String: Data] = [:]
        // The length of each live file that is ciphertext: its bytes are not
        // settings, so nothing below decodes them.
        var encryptedConfigurationSizes: [String: Int] = [:]
        // The feature pins the tool built into `/home/gpio/csme_pins`, if any:
        // read below with the value classes of this generation.
        var gpioReadings: GPIOPinReadings? = nil
        let gpioPath = "/home/gpio/csme_pins"
        if let map = configurationMap, let info = mfsInfo, !info.files.isEmpty {
            // How long each file's content is, where the Integrity split said:
            // the raw chain carries the trailer and the table after it, and a
            // setting is never read out of those.
            var contentSizes: [Int: Int] = [:]
            var ownEncryption: [Int: Bool] = [:]
            for recorded in mfsVolume?.files ?? [] {
                if let size = recorded.contentSize { contentSizes[recorded.index] = size }
                ownEncryption[recorded.index] = recorded.integrity?.encryptionProtection
            }
            // The tool's path for each file: the image's file table where it
            // has one, and otherwise the volume's own home directory. A CSME 12
            // volume keeps its names there and carries no `FileTable.dat`, so
            // without this the configuration would read nothing on that
            // generation however good its map is. Only an FTBL volume's files
            // are named through the table, as for the EOM files above: a table
            // can be loaded for a volume whose files are not FTBL's — an
            // ID-keyed Intel Configuration asks for one — and its low-level
            // indices are no FTBL file's.
            var pathByIndex: [Int: String] = [:]
            var encrypted: Set<Int> = []
            if info.usesFTBL, let table = fileTable {
                let resolution = table.resolve(platform: info.ftblPlatform,
                                               dictionary: info.ftblDictionary)
                let naming = table.records(namingFileIndices: Set(info.files.map(\.index)),
                                           platform: resolution.platform,
                                           dictionary: resolution.dictionary)
                for file in info.files {
                    guard let entry = naming[file.index],
                          let fileID = Int(entry.fileID, radix: 16),
                          let path = table.record(withFileID: fileID,
                                                  platform: resolution.platform,
                                                  dictionary: resolution.dictionary)?.path
                    else { continue }
                    pathByIndex[file.index] = path
                    // The file's own table says it of this file, the image's
                    // file table of every file of that name.
                    if ownEncryption[file.index] ?? entry.encryption { encrypted.insert(file.index) }
                }
            } else if let home = mfsVolume?.homeDirectory {
                func walk(_ records: [MFSHomeRecord], prefix: String) {
                    for record in records {
                        let path = prefix + "/" + record.name
                        if record.isFolder {
                            walk(record.children, prefix: path)
                        } else {
                            pathByIndex[record.fileIndex] = path
                            contentSizes[record.fileIndex] = record.size
                            if record.encryptionProtection { encrypted.insert(record.fileIndex) }
                        }
                    }
                }
                walk(home.entries, prefix: "/home")
            }
            for file in info.files {
                guard let path = pathByIndex[file.index], map.file(at: path) != nil
                else { continue }
                // An empty file is empty whatever its flag says: only its
                // Integrity table is stored.
                let size = contentSizes[file.index] ?? file.content.count
                if encrypted.contains(file.index), size > 0 {
                    encryptedConfigurationSizes[path] = size
                } else {
                    liveConfigurationBytes[path] = Data(file.content.prefix(size))
                }
            }

            // `/home/gpio/csme_pins` is not a setting of the configuration map:
            // it is the file the tool's `MeFeaturePins` settings are built into,
            // and its records are read on their own. On CSME 11 and 12 it is a
            // record of the MFS's Intel Configuration stream, whose content
            // lives inside the owning low-level file at the record's offset;
            // where the volume names its files by ID, it is a file of its own.
            var gpioBytes: Data?
            // The OEM Configuration stream (owning file 7) overrides the
            // Intel one (6) where both name the file, as it does for every
            // configuration record; an image that carries only the Intel copy
            // is read from that.
            let pinStreams = (mfsVolume?.configurations ?? []).filter {
                $0.records.contains { $0.name == "csme_pins" && !$0.isFolder }
            }
            let pinConfiguration = pinStreams.first { $0.owningFile == 7 }
                ?? pinStreams.first
            if let pinConfiguration,
               let pin = pinConfiguration.records.first(where: {
                    $0.name == "csme_pins" && !$0.isFolder
               }),
               let owning = info.files.first(where: {
                    $0.index == pinConfiguration.owningFile
               }),
               pin.size > 0, pin.offset >= 0,
               pin.offset + pin.size <= owning.content.count {
                let start = owning.content.startIndex + pin.offset
                gpioBytes = owning.content.subdata(in: start..<(start + pin.size))
            } else if let pinIndex = pathByIndex.first(where: { $0.value == gpioPath })?.key,
                      !encrypted.contains(pinIndex),
                      let file = info.files.first(where: { $0.index == pinIndex }),
                      !file.content.isEmpty {
                let size = contentSizes[pinIndex] ?? file.content.count
                gpioBytes = Data(file.content.prefix(size))
            }
            if let bytes = gpioBytes, !bytes.isEmpty,
               let pinMap = GPIOPinMap.forME(major: identity.major),
               let pins = GPIOPinReader.pins(in: bytes, map: pinMap,
                                             major: identity.major),
               !pins.isEmpty {
                gpioReadings = GPIOPinReadings(path: gpioPath, fromImage: false,
                                               pins: pins)
            }
        }
        if let map = configurationMap, let fitc = oemConfiguration,
           let payload = fitc.payloadOffset,
           let records = fitc.recordsByID, let table = fileTable {
            let resolution = table.resolve(platform: mfsInfo?.ftblPlatform ?? -1,
                                           dictionary: mfsInfo?.ftblDictionary ?? -1)
            for record in records {
                guard let path = table.record(withFileID: record.fileID,
                                              platform: resolution.platform,
                                              dictionary: resolution.dictionary)?.path,
                      map.file(at: path) != nil else { continue }
                let at = payload - baseOffset + record.offset
                guard at >= 0, record.size > 0, at + record.size <= region.count else { continue }
                let start = region.startIndex + at
                imageConfigurationBytes[path] = region.subdata(in: start..<(start + record.size))
            }
        }
        // CSME 11 to 14 have no such record in the partition: the build put the
        // files into the volume itself, as the streams of low-level files 6
        // (intel.cfg) and 7 (fitc.cfg). The OEM's record of a file replaces
        // Intel's, so 7 is read after 6. A file 7 whose chain is broken, or
        // that holds no record, is not read at all: part of it would leave
        // Intel's defaults standing for the settings that were lost.
        let isFile7Whole = mfsInfo?.files.contains { $0.index == 7 && $0.intact } == true
        if let map = configurationMap, let info = mfsInfo {
            var built: [String: Data] = [:]
            func keep(_ path: String, owner: Int, offset: Int, size: Int) {
                guard map.file(at: path) != nil,
                      let stream = info.files.first(where: { $0.index == owner })?.content,
                      size > 0, offset >= 0, offset + size <= stream.count else { return }
                let start = stream.startIndex + offset
                built[path] = stream.subdata(in: start..<(start + size))
            }
            for stream in (mfsVolume?.configurations ?? []).sorted(by: { $0.owningFile < $1.owningFile })
            where stream.owningFile != 7 || isFile7Whole {
                for file in stream.files {
                    keep(file.path, owner: stream.owningFile, offset: file.record.offset, size: file.record.size)
                }
            }
            if let streams = mfsVolume?.configurationsByID, let table = fileTable {
                let resolution = table.resolve(platform: info.ftblPlatform, dictionary: info.ftblDictionary)
                for stream in streams.sorted(by: { $0.owningFile < $1.owningFile })
                where stream.owningFile != 7 || isFile7Whole {
                    for record in stream.records {
                        guard let path = table.record(withFileID: record.fileID, platform: resolution.platform,
                                                      dictionary: resolution.dictionary)?.path else { continue }
                        keep(path, owner: stream.owningFile, offset: record.offset, size: record.size)
                    }
                }
            }
            imageConfigurationBytes.merge(built) { partition, _ in partition }
        }
        // On those generations a volume without a whole file 7 has lost the
        // OEM's settings, or never had any: what was read above is Intel's
        // defaults. CSME 13.30 keeps no files 6 and 7; the one image of it at
        // hand has the OEM Configuration partition.
        var isOEMConfigurationMissing: Bool?
        var isIntelConfigurationForeign: Bool?
        if identity.family == .csme, (11...14).contains(identity.major), let volume = mfsVolume,
           mfsInfo != nil {
            let hasFile7 = isFile7Whole
                && (volume.configurations.contains { $0.owningFile == 7 && !$0.records.isEmpty }
                    || (volume.configurationsByID ?? []).contains { $0.owningFile == 7 && !$0.records.isEmpty })
            isOEMConfigurationMissing = !hasFile7 && (oemConfiguration?.recordsByID ?? []).isEmpty
            if let intel = mfsInfo?.files.first(where: { $0.index == 6 }), intel.intact, !intel.content.isEmpty {
                isIntelConfigurationForeign = IntelConfigurations.isForeign([UInt8](intel.content), in: region)
            }
        }
        // Where the live file system does not carry the pin file — an empty
        // copy, or an image never through its first boot — the build's own copy
        // in the OEM Configuration partition is read, as the configuration
        // files are.
        if gpioReadings == nil, let pinMap = GPIOPinMap.forME(major: identity.major),
           let fitc = oemConfiguration, let payload = fitc.payloadOffset,
           let records = fitc.recordsByID, let table = fileTable {
            let resolution = table.resolve(platform: mfsInfo?.ftblPlatform ?? -1,
                                           dictionary: mfsInfo?.ftblDictionary ?? -1)
            for record in records {
                guard let path = table.record(withFileID: record.fileID,
                                              platform: resolution.platform,
                                              dictionary: resolution.dictionary)?.path,
                      path == gpioPath else { continue }
                let at = payload - baseOffset + record.offset
                guard at >= 0, record.size > 0, at + record.size <= region.count else { break }
                let start = region.startIndex + at
                let bytes = region.subdata(in: start..<(start + record.size))
                if let pins = GPIOPinReader.pins(in: bytes, map: pinMap,
                                                 major: identity.major), !pins.isEmpty {
                    gpioReadings = GPIOPinReadings(path: gpioPath, fromImage: true,
                                                   pins: pins)
                }
                break
            }
        }
        let configuration = configurationMap.map { map -> [ConfigurationFile] in
            // Which branch of each conditionally placed setting the image
            // holds — read once, from the same two pages the files below are,
            // so a setting's value and the place it was read from agree.
            let conditions = ConfigurationDecoder.conditions(of: map,
                imageBytes: imageConfigurationBytes, liveBytes: liveConfigurationBytes)
            return map.files.compactMap { layout -> ConfigurationFile? in
                // A conditional place the image does not hold is not a row of
                // this file: the other branch's copy is the same setting, and
                // the file's own page carries it there.
                let settings = layout.settings.filter { conditions.holds($0, in: layout.path) }
                guard !settings.isEmpty else { return nil }
                let kept = MEConfigurationMap.File(path: layout.path, alias: layout.alias,
                                                   settings: settings)
                func marked(_ page: ConfigurationFile.Page?) -> ConfigurationFile.Page? {
                    guard var page else { return nil }
                    page.settings = page.settings.map { setting in
                        var setting = setting
                        setting.condition = conditions.placed[setting.name]
                        setting.disabled = conditions.disabled[setting.name]
                        return setting
                    }
                    return page
                }
                let fitc = imageConfigurationBytes[layout.path]
                    .flatMap { ConfigurationDecoder.page(of: kept, bytes: $0) }
                let mfs = encryptedConfigurationSizes[layout.path]
                    .map { ConfigurationFile.Page(size: $0, settings: [], isEncrypted: true) }
                    ?? liveConfigurationBytes[layout.path]
                    .flatMap { ConfigurationDecoder.page(of: kept, bytes: $0) }
                guard fitc != nil || mfs != nil else { return nil }
                return ConfigurationFile(path: layout.path, alias: layout.alias,
                                         fitc: marked(fitc), mfs: marked(mfs))
            }
        } ?? []

        // Boot Guard: the profile is one fact with two keepings — the JSON
        // record of the CDMD configuration partition where the image has one,
        // and the UEP area's bit array where it does not (every CSME 15 image)
        // — and the key hash a value the UEP area repeats. None is in any
        // specification, all are read by shape — see `BootGuardReader`.
        let uepArea = Self.regionBytes("UEP", regions: regions,
                                       region: region, baseOffset: baseOffset)
        // Where an image has no CDMD record, the profile is the UEP area's Boot
        // Guard bits — and which shape of container they sit in is the
        // generation's, as the key record's offsets are: the first bit array of
        // CSME 15 and 16 (0x6E), the area's own record on CSME 12, 13 and 14
        // (its flags byte at 0x4C, or at 0x64 on Ice Lake's layout). Each shape
        // was settled by builds of one image whose `.xml` readings differ in this
        // field and nothing else — three FIT 15 builds of a CSME 15 image, four
        // FIT 14.0 builds of a CSME 14 one, four FIT 13.0 builds of a CSME 13 one
        // — and each layout's guards reject the others, so a container whose
        // layout is not the expected one answers nothing rather than a profile.
        // CSME 18 is read through the tool's own UEP layout (`UEPMap`): its
        // `BTG_PROFILE` setting is the profile's own number (0, 3, 4 or 5), and
        // the CSME 18 dump at hand reads 5 — beside `KM_ID` 1 and `OEM_ID`
        // 0x103C, the vendor's PCI ID, which is what says the placement is
        // aligned. CSME 11 has no area at all; no later generation has a map.
        func profileFromUEP(_ area: Data) -> BootGuardProfile? {
            guard identity.family == .csme else { return nil }
            if (12...14).contains(identity.major) {
                return BootGuardReader.profile(inRecordUEPArea: area, major: identity.major)
            }
            if (15...16).contains(identity.major) {
                return BootGuardReader.profile(inUEPArea: area)
            }
            if identity.major >= 18,
               let map = UEPMap.forME(major: identity.major),
               let readings = UEPReader.readings(in: area, map: map),
               let value = readings.first(where: { $0.name == "BTG_PROFILE" })?.value {
                return BootGuardProfile(rawValue: "\(value)")
            }
            return nil
        }
        // The FPF settings the area's first bit array records, through the
        // tool's own layout for this generation (`UEPMap`). Most of them read
        // zero on a vendor dump; that is the state the build wrote.
        let uepReadings = uepArea.flatMap { area in
            UEPMap.forME(major: identity.major).flatMap { UEPReader.readings(in: area, map: $0) }
        }
        // The CPU strap message and the MIP table's other containers (CSME,
        // PMC IOE, IOE): on CSME 18 they are not in the descriptor's MIP area
        // but in the FITC partition's MIP table (`smip` nvar), which the FITC
        // payload's record table carries. Only the generations with a map are
        // read (`CPUStrapMap.forME`, `MIPStrapMap.forME`).
        let fitcPayload = regions.first(where: { $0.name == "FITC" })
            .flatMap { (fitcRegion: FPTRegion) -> Data? in
                FITCParser.configPayload(in: region,
                                         offset: fitcRegion.offset - baseOffset,
                                         size: fitcRegion.size)
            }
        let cpuStraps = fitcPayload.flatMap { payload in
            CPUStrapMap.forME(major: identity.major).flatMap {
                MIPTableReader.cpuStraps(in: payload, map: $0)
            }
        }
        let mipStraps = fitcPayload.flatMap { payload in
            MIPStrapMap.forME(major: identity.major).flatMap {
                MIPTableReader.containers(in: payload, map: $0)
            }
        }
        let sphyNvar = fitcPayload.flatMap { payload in
            SphyNvarMap.forME(major: identity.major).flatMap {
                SphyNvarReader.readings(in: payload, map: $0)
            }
        }
        let uepProfile = uepArea.flatMap(profileFromUEP)
        let bootGuardProfile = Self.regionBytes("CDMD", regions: regions,
                                                region: region, baseOffset: baseOffset)
            .flatMap(BootGuardReader.profile(in:))
            ?? uepProfile
        // An image with no UEP area at all is not a missing reading: it is the
        // finding that this layout has none where the key would be
        // (`OEMKeyHash.unrecognized`), which is what CSME 11 answers.
        // Which record holds the key depends on the generation — a 32-byte
        // SHA-256 on CSME 12 to 14, a 48-byte SHA-384 on 15 and later — so the
        // reading needs the identity the engine already worked out.
        let oemPublicKeyHash = BootGuardReader.oemPublicKeyHash(in: uepArea ?? Data(),
                                                                major: identity.major)
        // The hardware binding — Flash Image Tool's "Hardware Binding Enabled",
        // which its help calls the FPF hardware and RPMC / RPMB binding. It is
        // not a setting of any map the panel reads: the tool keeps it in a file
        // of its own, one byte of `DisabledEnabledValues`. The file system's
        // copy is the state in force, the build's the fallback; a volume and a
        // partition with neither leaves it `notInImage`, which is a finding and
        // not a nil.
        let bindingPath = "/home/bup/bup_sku/hw_binding"
        let bindingBytes = Self.fileBytes(path: bindingPath, volume: mfsInfo, table: fileTable)
            ?? Self.recordBytes(path: bindingPath, fitc: oemConfiguration, table: fileTable,
                                mfsInfo: mfsInfo, region: region, baseOffset: baseOffset)
        let hardwareBinding: HardwareBinding = bindingBytes.flatMap { bytes in
            bytes.first.map { byte in
                switch byte {
                case 0x00: return .disabled
                case 0x01: return .enabled
                default: return .other(byte)
                }
            }
        } ?? .notInImage
        let oemEvidence = OEMDetector.evidence(
            fpt: fpt, bootPartitions: bootPartitions, codePartition: codePartition,
            in: region, baseOffset: baseOffset)
        let oemCustomized = !oemEvidence.isEmpty
        // Row 19's non-IFWI source: the classifier's own `fitc_ver_found`
        // gate — the $FPT header's FIT, present only on an image resolved to
        // Extracted by that real FIT (the one non-IFWI branch upstream prints a
        // row 19 from, MEA.py 12581–12586). The whole decision lives in the
        // classifier, where fw_type and its FIT share one gate.
        let fptHeaderFIT = FirmwareTypeClassifier.fptHeaderFIT(
            family: identity.family, major: identity.major,
            type: firmwareType, fpt: fpt, isIFWI: isIFWI)

        // Row 18: how far the firmware reaches from its `$FPT`, which is what
        // upstream prints as Size — not the size of the buffer it was handed.
        // CSME 16 dropped the 4 KiB rounding for MFIT-built images. The same
        // walk answers what row 15 needs to know about the image's tail.
        let layout = fpt.map { fpt in
            FirmwareEndCalculator.layout(
                in: region,
                partitions: fpt.partitions,
                fptStart: fpt.fptStart,
                cseLayout: fpt.cseLayout,
                hasFlashDescriptor: FlashDescriptor.meRegion(in: region) != nil,
                ignores4KAlignment: identity.family == .csme && identity.major >= 16)
        }
        let firmwareSize = layout?.firmwareSize

        // Row 15: FWUpdate rewrites the engine's partitions and leaves the
        // independent ones alone, so it needs each one the platform requires
        // to be in the region's own `$FPT` — not inside a boot partition.
        let fwUpdateSupport = layout.flatMap { layout in
            FWUpdateSupportDecider.result(
                family: identity.family, major: identity.major,
                minor: identity.minor, type: firmwareType,
                sku: preCSE?.sku ?? iup?.sku ?? skuText,
                iup: FWUpdateSupportDecider.IUPPresence(
                    partitions: fpt?.partitions ?? []),
                layout: layout, fptStart: fpt?.fptStart ?? 0)
        }

        // The independent (IUP) firmware stitched into this image: each such
        // partition is a firmware in its own right, so it is analysed by this
        // same pipeline over its own bytes — which is what makes its table
        // read like the engine's (version, release, chipset SKU and stepping,
        // the security numbers, the date and its own size).
        var independent: [FirmwareAnalysis] = []
        if findsIndependentFirmware {
            let slots = Self.independentSlots(fpt: fpt, bootPartitions: bootPartitions,
                                              baseOffset: baseOffset,
                                              regionCount: region.count)
            let merged = Self.mergingRedundantCopies(slots, in: region)
            for entry in merged.unique {
                let slot = entry.slot.range
                let start = region.startIndex + slot.lowerBound
                let slice = region.subdata(in: start..<(region.startIndex + slot.upperBound))
                // A partition that does not decode is left out rather than
                // reported as an empty table: upstream collects a block only
                // for what its own analysis could read.
                guard var analysis = try? await analyze(
                    region: slice, baseOffset: baseOffset + slot.lowerBound,
                    descriptorBytes: descriptorBytes,
                    findsIndependentFirmware: false),
                    analysis.manifest != nil
                else { continue }
                if !entry.copies.isEmpty { analysis.redundantCopies = entry.copies }
                independent.append(analysis)
            }
            for differing in merged.differing {
                issues.append(Issue(id: 20, severity: .warning,
                    message: "Partition \(differing.name) differs between "
                        + differing.places.joined(separator: " and ")
                        + ": the copies are not the same firmware."))
            }
        }

        return FirmwareAnalysis(
            family: identity.family,
            variant: identity.variant,
            version: Version(major: identity.major, minor: identity.minor,
                             hotfix: identity.hotfix, build: identity.build,
                             meMajor: identity.meMajor, meMinor: identity.meMinor,
                             meHotfix: identity.meHotfix, meBuild: identity.meBuild),
            securityVersion: identity.securityVersion,
            release: identity.release,
            type: firmwareType,
            sku: preCSE?.sku ?? iup?.sku ?? skuText,
            // Row 22: a pre-CSE family and an IUP image name their own
            // platform; a CSE one is named from its version, and only where
            // no chipset initialisation table already says which chipset it
            // initialises.
            platform: preCSE?.platform ?? iup?.platform
                ?? CSEPlatformNames.name(
                    family: identity.family, major: identity.major,
                    minor: identity.minor,
                    chipsetInitTable: Self.chipsetInitTable(of: chipsetInit))
                ?? "",
            // The main table's stepping: an IUP image's own derived letter,
            // else what the database records for this firmware.
            chipsetStepping: iup?.chipsetStepping ?? identity.chipsetStepping,
            manufactureDate: Self.manufactureDate(day: manifest.day,
                                                  month: manifest.month,
                                                  year: manifest.year),
            sizeBytes: region.count,
            firmwareSizeBytes: firmwareSize,
            databaseName: identity.databaseName,
            rsaSignatureValid: rsaSignatureValid,
            checksums: nil,
            regions: regions,
            manifest: manifestSummary,
            codePartition: codePartition,
            mfsVolume: mfsVolume,
            chipsetInit: chipsetInit,
            mfsBackup: mfsBackup,
            cseLayoutTable: cseLayoutTable,
            bootPartitions: bootPartitions,
            fptHeaderFIT: fptHeaderFIT,
            mmeDirectory: moduleInventory,
            gscInfo: gscInfo,
            oromImages: oromImages,
            rbePmMetadata: rbePm,
            efsVolume: efsVolume,
            oemConfiguration: oemConfiguration,
            unlockTokenFlags: unlockTokenFlags.isEmpty ? nil : unlockTokenFlags,
            arbSvn: chainHoist.arbSvn,
            vcn: chainHoist.vcnDirect ?? chainHoist.vcn0F ?? manifestSummary?.vcn,
            nvmCompatibility: chainHoist.nvm,
            // Row 17: what the file system says about itself, then the two
            // raises upstream applies after it — a written EFS volume, and any
            // configuration partition at all. Answered for every image, as
            // upstream's own variable is; the row's family gate is the panel's.
            mfsState: fileSystemState.state,
            mfsStateBasis: fileSystemState.basis,
            // Ours: the three facts a bench asks of a dump it is about to
            // flash. The model's own doc comments say what each means and where
            // it lives; `ManufacturingDecoder` and `BootGuardReader` decide
            // them.
            manufacturingState: manufacturing.state,
            manufacturingBasis: manufacturing.basis,
            manufacturingLock: manufacturingLock,
            platformFamily: platformFamily,
            configuration: configuration.isEmpty ? nil : configuration,
            isOEMConfigurationMissing: isOEMConfigurationMissing,
            isIntelConfigurationForeign: isIntelConfigurationForeign,
            gpioPins: gpioReadings,
            bootGuardProfile: bootGuardProfile,
            uepSettings: uepReadings,
            cpuStraps: cpuStraps,
            mipStraps: mipStraps,
            sphyNvar: sphyNvar,
            hardwareBinding: hardwareBinding,
            oemPublicKeyHash: oemPublicKeyHash,
            // Row 12a is CSME 11's alone, the way upstream gates it, so the
            // token is read only there — a later family's row cell 4 means
            // something else.
            powerDownMitigation: (identity.family == .csme && identity.major == 11)
                ? identity.powerDownMitigation.flatMap(PowerDownMitigation.init(databaseToken:))
                : nil,
            workstationSupport: chainHoist.workstation,
            patsburgSupport: preCSE?.patsburgSupport,
            // Row 21: ME 7 alone carries the two blacklist entries, at fixed
            // offsets in its own manifest.
            downgradeBlacklist: (identity.family == .me && identity.major == 7)
                ? Self.downgradeBlacklist(in: region, manifest: manifest)
                : nil,
            oemCustomized: oemCustomized,
            oemCustomizationEvidence: oemEvidence,
            fwUpdateSupport: fwUpdateSupport,
            independentFirmware: independent.isEmpty ? nil : independent,
            unmatchedMetadataHashes: unmatchedHashes,
            issues: issues)
    }

    /// Where the independent (IUP) firmware of an image sits, in the order the
    /// console prints their tables: every Power Management Controller, then
    /// every Platform Controller Hub Configuration, then every USB Type C
    /// Physical.
    ///
    /// Both inventories are searched, as upstream searches both: the region's
    /// own `$FPT` (MEA.py 12427–12456) and, on an IFWI image, each boot
    /// partition's `BPDT` (11930–11960) — a stitched PMC lives in one or the
    /// other depending on how the image was built. Region-relative ranges,
    /// clamped to what was actually handed over.
    /// One partition of an independent firmware: its name, its region-relative
    /// bytes, and the inventory that lists it — "$FPT", or the boot partition
    /// whose BPDT does ("Boot 1").
    struct IndependentSlot: Equatable {
        var name: String
        var range: Range<Int>
        var place: String
    }

    /// The slots with every byte-identical copy folded into the first one that
    /// holds those bytes, and the partitions listed in more than one place
    /// whose copies are not the same bytes.
    ///
    /// CSE Redundancy keeps a backup of Boot 1 in Boot 2, so every independent
    /// firmware of Boot 1 is there twice. Upstream prints a table for each
    /// (MEA.py 11850–12070 walks every boot BPDT and never deduplicates); the
    /// two tables say nothing the one does not, so the copy goes into the
    /// first's `copies`. Copies that differ are two firmwares and stay two.
    nonisolated static func mergingRedundantCopies(
        _ slots: [IndependentSlot], in region: Data
    ) -> (unique: [(slot: IndependentSlot, copies: [String])],
          differing: [(name: String, places: [String])]) {
        func bytes(_ range: Range<Int>) -> Data {
            region.subdata(in: (region.startIndex + range.lowerBound)..<(region.startIndex + range.upperBound))
        }
        var unique: [(slot: IndependentSlot, copies: [String])] = []
        var differing: [(name: String, places: [String])] = []
        for slot in slots {
            let content = bytes(slot.range)
            if let index = unique.firstIndex(where: {
                $0.slot.name == slot.name && $0.slot.range.count == slot.range.count
                    && bytes($0.slot.range) == content
            }) {
                unique[index].copies.append(slot.place)
                continue
            }
            if let other = unique.first(where: { $0.slot.name == slot.name }) {
                if let index = differing.firstIndex(where: { $0.name == slot.name }) {
                    differing[index].places.append(slot.place)
                } else {
                    differing.append((slot.name, [other.slot.place, slot.place]))
                }
            }
            unique.append((slot, []))
        }
        return (unique, differing)
    }

    private nonisolated static func independentSlots(
        fpt: FPTParser.Result?, bootPartitions: [BPDT]?,
        baseOffset: Int, regionCount: Int
    ) -> [IndependentSlot] {
        /// The partition names of each family, upstream's own sets.
        let families: [[String]] = [
            ["PMCP", "PCOD"],                    // Power Management Controller
            ["PCHC"],                            // Platform Controller Hub Configuration
            ["PPHY", "NPHY", "SPHY", "PHYP"],    // USB Type C Physical
        ]
        // (name, region-relative offset, size) of every non-empty partition of
        // both inventories.
        var candidates: [(name: String, offset: Int, size: Int, place: String)] = []
        for part in fpt?.partitions ?? [] where !part.empty {
            candidates.append((part.name, part.offset, part.size, "$FPT"))
        }
        for boot in bootPartitions ?? [] {
            for entry in boot.entries where !entry.empty {
                // BPDT entry offsets are absolute in the analysed image.
                candidates.append((entry.name, entry.offset - baseOffset, entry.size, boot.partitionName))
            }
        }

        var slots: [IndependentSlot] = []
        for names in families {
            for candidate in candidates where names.contains(candidate.name) {
                let start = candidate.offset
                let end = candidate.offset + candidate.size
                guard start >= 0, candidate.size > 0, start < regionCount else { continue }
                let range = start..<min(end, regionCount)
                // The same partition can be listed twice (a $FPT entry that
                // also appears in a boot BPDT); one table per firmware.
                guard !slots.contains(where: { $0.range == range }) else { continue }
                slots.append(IndependentSlot(name: candidate.name, range: range, place: candidate.place))
            }
        }
        return slots
    }

    /// The two Downgrade Blacklist entries of an ME 7 manifest, as the model
    /// carries them — nil when neither line blacklists anything.
    /// A decoded Configuration record as the model carries it. Two streams and
    /// two record structs share these, so the mapping is written once.
    private static func configRecord(_ r: MFSRawConfigRecord) -> MFSConfigRecord {
        MFSConfigRecord(name: r.name, isFolder: r.isFolder, size: r.size,
                        offset: r.offset, unixRights: r.unixRights,
                        integrityProtection: r.integrity,
                        encryptionProtection: r.encryption,
                        antiReplayProtection: r.antiReplay,
                        oemConfigurable: r.oemConfigurable,
                        mcaConfigurable: r.mcaConfigurable,
                        reserved: r.reserved, ownerUserID: r.ownerUserID,
                        ownerGroupID: r.ownerGroupID)
    }

    private static func configRecord(_ r: MFSRawConfigIDRecord) -> MFSConfigIDRecord {
        MFSConfigIDRecord(fileID: r.fileID, offset: r.offset, size: r.size,
                          oemConfigurable: r.oemConfigurable,
                          unknownFlags: r.unknownFlags)
    }

    /// The bytes of one FPT region, by its name — what the Boot Guard facts are
    /// read out of (the profile from the CDMD partition, the OEM public key
    /// hash from the UEP area). nil when the image has no such region, or its
    /// declared range runs past the bytes the analyser was handed.
    private static func regionBytes(_ name: String, regions: [FPTRegion],
                                    region: Data, baseOffset: Int) -> Data? {
        guard let part = regions.first(where: { $0.name == name && $0.size > 0 }) else {
            return nil
        }
        let start = part.offset - baseOffset
        guard start >= 0, start + part.size <= region.count else { return nil }
        let from = region.startIndex + start
        return region.subdata(in: from..<(from + part.size))
    }

    private static func downgradeBlacklist(
        in region: Data, manifest: ManifestParser.Manifest
    ) -> DowngradeBlacklist? {
        let entries = PreCSEME.downgradeBlacklist(in: region,
                                                  manifestBase: manifest.base)
        guard entries.sevenZero != nil || entries.sevenOne != nil else { return nil }
        func version(_ entry: PreCSEME.BlacklistEntry?) -> Version3? {
            entry.map { Version3(minor: $0.minor, hotfix: $0.hotfix, build: $0.build) }
        }
        return DowngradeBlacklist(sevenZero: version(entries.sevenZero),
                                  sevenOne: version(entries.sevenOne))
    }

    /// One `$CPD` module's bytes as they sit in the region: the module
    /// directory's own offset from the `$CPD` base, its own size, and no
    /// decompression — the configuration modules read this way are stored
    /// plain, and upstream slices them straight out of the buffer (MEA.py
    /// 5999). Nil when the partition carries no such module, when the module is
    /// empty the way upstream's `entry_empty` counts empty (no bytes, or all
    /// 0xFF), or when its extent runs past the region.
    private static func moduleBody(named name: String, of partition: CodePartition?,
                                   in region: Data, baseOffset: Int) -> Data? {
        guard let partition,
              let module = partition.modules.first(where: { $0.name == name }),
              module.size > 0 else { return nil }
        let start = partition.offset - baseOffset + module.offset
        guard start >= 0, start + module.size <= region.count else { return nil }
        let body = region.subdata(in: (region.startIndex + start)
                                    ..< (region.startIndex + start + module.size))
        return body.allSatisfy { $0 == 0xFF } ? nil : body
    }

    /// Whether the image carries a chipset initialisation table — the thing
    /// that decides whether a CSME platform is named at all. Asked of the
    /// image's final aggregate, which by then has read both of the streams that
    /// can hold one (the volume's file 6, the FTPR `intl.cfg`): upstream's own
    /// gate is the emptiness of `pch_init_final`.
    private static func chipsetInitTable(of chipsetInit: MFSPCHInit?)
        -> CSEPlatformNames.ChipsetInitTable {
        chipsetInit?.chipsets.isEmpty == false ? .present : .absent
    }

    /// Validate the chosen manifest's RSA signature against its protected-data
    /// window, mirroring upstream `rsa_sig_val` (MEA.py 10218):
    /// `hash_data = buffer[base:base+0x80] + buffer[base+HeaderLength*4 : base+Size*4]`.
    /// Returns nil when the signature cannot be checked — no key/signature/exponent
    /// decoded, the struct is not fully in the region, or the modulus is
    /// degenerate (RSA.validate returns nil there; a synthetic even modulus is
    /// "not checkable", not "invalid").
    /// The region's own SHA-256, SHA-384 and CRC-32 — what `FirmwareAnalysis`
    /// carries in `checksums`, and what `analyze` deliberately leaves nil.
    ///
    /// Each is an independent pass over the whole buffer, and together they
    /// were about two thirds of the work of a parse while answering only three
    /// detail rows. So they are the caller's to ask for, when something is
    /// going to read them; the three still run as child tasks side by side, on
    /// separate cores rather than end to end.
    ///
    /// `nonisolated` on purpose: this needs nothing the actor protects, and
    /// queueing it behind the actor would make a checksum request wait on
    /// whatever parse is running. An empty region has nothing to measure and
    /// comes back with every field nil, the way `analyze` used to leave it.
    public nonisolated static func checksums(of region: Data) async -> Checksums {
        guard !region.isEmpty else { return Checksums() }
        return await regionChecksums(of: region)
    }

    private static func regionChecksums(of region: Data) async -> Checksums {
        async let sha256 = Digest.sha256Hex(region)
        async let sha384 = Digest.sha384Hex(region)
        async let crc32 = CRC32.crc32(region)
        return Checksums(sha256: await sha256,
                         sha384: await sha384,
                         crc32: await crc32)
    }

    private static func rsaSignatureValid(for m: ManifestParser.Manifest,
                                          in region: Data) -> Bool? {
        guard let key = m.rsaPublicKey, let signature = m.rsaSignature,
              let exponent = m.rsaExponent else { return nil }
        // Window 1: first 0x80 of the struct; window 2: header-end … manifest-end.
        let hdrEnd = m.base + m.headerLengthBytes
        let sizeEnd = m.base + m.sizeBytes
        guard m.base + 0x80 <= region.count, hdrEnd <= sizeEnd,
              sizeEnd <= region.count else { return nil }
        var protected = region.subdata(in: m.base..<(m.base + 0x80))
        if sizeEnd > hdrEnd {
            protected.append(region.subdata(in: hdrEnd..<sizeEnd))
        }
        return RSA.validate(tag: m.tag, publicKey: key, exponent: exponent,
                            signature: signature, protectedData: protected)?.valid
    }

    /// Where a Huffman module's compressed stream is and how long it is on both
    /// sides — what decompressing it needs.
    struct HuffmanSlice: Equatable {
        var module: CPDModule
        /// Region-relative start of the stream.
        var offset: Int
        /// The stream's length, chunk directory included.
        var compressedSize: Int
        var uncompressedSize: Int
        /// The `.met`'s stored hash; nil for a module with no metadata.
        var hash: String?
        /// The sizes come from a `.met`, rather than from the `$CPD` directory.
        var fromMetadata: Bool
    }

    /// Every Huffman module that can be decompressed, with its sizes.
    ///
    /// A module with a `.met` takes both sizes from its Module Attributes block
    /// (only when it advertises Huffman and no encryption). A module with none —
    /// every Huffman module of a CSME 15 FTPR — has only its uncompressed size in
    /// the directory, and its compressed size is worked out the way upstream
    /// does (MEA.py `ext_anl` Stage 3, 6655–6680): up to where the next entry
    /// starts, the last one up to the partition's end (Partition Info 0x03/0x16)
    /// or else up to the first `FF FF` (no Huffman codeword is 0xFFFF); an answer
    /// past the uncompressed size, or below zero, is not believed; and a FIT- or
    /// OEM-customized partition, whose directory sizes are accurate, is not
    /// adjusted. An empty module (erased, or past the region) is left out.
    static func huffmanSlices(for cp: CodePartition, in region: Data, baseOffset: Int) -> [HuffmanSlice] {
        let headerBase = cp.offset - baseOffset
        func bytes(at start: Int, count: Int) -> Data {
            guard start >= 0, start < region.count, count > 0 else { return Data() }
            let end = min(region.count, start + count)
            return region.subdata(in: (region.startIndex + start)..<(region.startIndex + end))
        }
        // Upstream's entry_empty: nothing there, or exactly `size` bytes of 0xFF.
        func isEmpty(_ module: CPDModule) -> Bool {
            let data = bytes(at: headerBase + module.offset, count: module.size)
            return data.isEmpty || (data.count == module.size && data.allSatisfy { $0 == 0xFF })
        }
        // A real OEM key, as opposed to Intel's 0xBCCB placeholder.
        // Upstream's bccb_pat: CB BC, nine bytes, 00, "$MN2".
        func isPlaceholderKey(_ data: Data) -> Bool {
            let head = [UInt8](data.prefix(0x50))
            let tag = [UInt8]("$MN2".utf8)
            guard head.count >= 16 else { return false }
            for i in 0...(head.count - 16) {
                guard head[i] == 0xCB, head[i + 1] == 0xBC, head[i + 11] == 0 else { continue }
                if Array(head[(i + 12)..<(i + 16)]) == tag { return true }
            }
            return false
        }
        let customized = cp.modules.contains { module in
            if module.name == "fitc.cfg" { return !isEmpty(module) }
            if module.name == "oem.key", !isEmpty(module) {
                return !isPlaceholderKey(bytes(at: headerBase + module.offset, count: module.size))
            }
            return false
        }
        let partitionSize = cp.extensions?.compactMap(\.partitionInfo).first?.partitionSize

        // Stage 3, over every entry in offset order.
        let ordered = cp.modules.enumerated().sorted {
            ($0.element.offset, $0.offset) < ($1.element.offset, $1.offset)
        }.map(\.element)
        var calculated: [Int: Int] = [:]   // module id → compressed size
        for (index, module) in ordered.enumerated() where !isEmpty(module) && !customized {
            var size: Int?
            if index < ordered.count - 1 {
                size = ordered[index + 1].offset - module.offset
            } else if let partitionSize {
                size = partitionSize - module.offset
            } else {
                let rest = [UInt8](bytes(at: headerBase + module.offset, count: region.count))
                size = rest.indices.dropLast().first { rest[$0] == 0xFF && rest[$0 + 1] == 0xFF }
            }
            if let size, size >= 0, size <= module.size { calculated[module.id] = size }
        }

        var slices: [HuffmanSlice] = []
        for module in cp.modules where module.isHuffman && module.size > 0 && !isEmpty(module) {
            let met = cp.modules.first { $0.name == module.name + ".met" }
            if let met {
                guard let attrs = met.extensions?.compactMap(\.moduleAttributes).first,
                      attrs.compression == 1, attrs.encryption == 0,
                      attrs.compressedSize > 0, attrs.uncompressedSize > 0 else { continue }
                slices.append(HuffmanSlice(
                    module: module, offset: headerBase + module.offset,
                    compressedSize: attrs.compressedSize, uncompressedSize: attrs.uncompressedSize,
                    hash: attrs.moduleHash, fromMetadata: true))
            } else {
                slices.append(HuffmanSlice(
                    module: module, offset: headerBase + module.offset,
                    compressedSize: calculated[module.id] ?? module.size,
                    uncompressedSize: module.size, hash: nil, fromMetadata: false))
            }
        }
        return slices
    }

    /// True when a module can be decompressed and checked — the gate on the
    /// (relatively costly) Huffman.dat fetch.
    private static func hasHuffmanModuleToValidate(_ cp: CodePartition, in region: Data,
                                                   baseOffset: Int) -> Bool {
        !huffmanSlices(for: cp, in: region, baseOffset: baseOffset).isEmpty
    }

    /// Phase 8 cross-check (`mod_anl`'s Huffman branch, MEA.py 7178–7230): every
    /// Huffman module `huffmanSlices` can place is decompressed against the
    /// live dictionary for this identity.
    ///
    /// - A module with a `.met` must come out at the `.met`'s uncompressed size
    ///   and without unknown codewords.
    /// - A module without one is checked the way upstream checks it: its
    ///   decompressed bytes must hash to one of the hashes the `pm` / `rbe`
    ///   metadata table lists (`rbePmHashes`). With no such table there is only
    ///   the size and the codewords to go on.
    ///
    /// Never throws; a nil dictionary set skips everything.
    static func huffmanValidationIssues(
        for codePartition: CodePartition, in region: Data, baseOffset: Int,
        variant: String, major: Int, minor: Int,
        dictionaries: HuffmanDictionaries?, rbePmHashes: [String] = []) -> [Issue] {
        guard let dictionaries,
              let dictionary = dictionaries.dictionary(variant: variant,
                                                       major: major, minor: minor),
              major != 0, variant != "" else { return [] }
        var issues: [Issue] = []

        for slice in huffmanSlices(for: codePartition, in: region, baseOffset: baseOffset) {
            let name = slice.module.name
            guard slice.offset >= 0, slice.offset + slice.compressedSize <= region.count else {
                issues.append(Issue(id: 7, severity: .warning,
                    message: "Huffman module \"\(name)\" extends past the end of "
                        + "the region; cannot verify its decompression.", module: name))
                continue
            }
            let blob = region.subdata(in: (region.startIndex + slice.offset)
                                        ..< (region.startIndex + slice.offset + slice.compressedSize))
            let result = HuffmanDecoder.decompress(
                module: blob, compressedSize: slice.compressedSize,
                decompressedSize: slice.uncompressedSize, dictionary: dictionary)
            if result.output.count != slice.uncompressedSize {
                let source = slice.fromMetadata ? ".met-declared" : "$CPD"
                issues.append(Issue(id: 7, severity: .warning,
                    message: "Huffman module \"\(name)\" did not decompress to its "
                        + "\(source) size (got 0x\(String(result.output.count, radix: 16)) "
                        + "bytes, expected 0x\(String(slice.uncompressedSize, radix: 16))).",
                    module: name))
            } else if !slice.fromMetadata, let first = rbePmHashes.first {
                let digest = first.count == 96 ? Digest.sha384Hex(result.output)
                                               : Digest.sha256Hex(result.output)
                if !rbePmHashes.contains(digest) {
                    issues.append(Issue(id: 7, severity: .warning,
                        message: "Hash of Huffman module \"\(name)\" is invalid.", module: name))
                }
            } else if !result.clean {
                issues.append(Issue(id: 7, severity: .warning,
                    message: "Huffman module \"\(name)\" decompressed to the right "
                        + "size but hit unknown codewords / an early stream end.",
                    module: name))
            }
        }
        return issues
    }

    /// The `$CPD` at `offset` (region-relative) as a code partition: its
    /// directory, with every `.met` body read as the operational partition's
    /// are. Nil where no `$CPD` header is.
    static func codePartition(atCPD offset: Int, in region: Data, baseOffset: Int,
                              family: CPDExtensionParser.Family) -> CodePartition? {
        guard let header = CPDParser.decodeHeader(in: region, at: offset) else { return nil }
        let entries = CPDParser.entries(of: header, in: region, cpdBase: header.base)
        return CodePartition(
            name: header.partitionName, offset: baseOffset + header.base,
            headerVersion: header.headerVersion, headerLength: header.headerLength,
            entryCount: header.numModules, checksumValid: nil,
            modules: entries.enumerated().map { index, entry in
                let metadata = entry.name.hasSuffix(".met") && !entry.isHuffman && entry.size > 0
                    ? CPDExtensionParser.decodeMetBody(
                        in: region, contentBase: header.base + entry.offset,
                        bodySize: Int(entry.size), family: family, baseOffset: baseOffset)
                    : nil
                return CPDModule(id: index, name: entry.name, offset: entry.offset,
                                 isHuffman: entry.isHuffman, size: Int(entry.size),
                                 extensions: metadata)
            })
    }

    /// Region-relative offsets of every non-empty partition the `$FPT` and the
    /// boot BPDTs list, in that order, each once — the places a `$CPD` can be.
    private static func partitionOffsets(fpt: FPTParser.Result?, bootPartitions: [BPDT]?,
                                         baseOffset: Int) -> [Int] {
        var offsets: [Int] = []
        for part in fpt?.partitions ?? [] where !part.empty { offsets.append(part.offset) }
        for boot in bootPartitions ?? [] {
            for entry in boot.entries where !entry.empty { offsets.append(entry.offset - baseOffset) }
        }
        var seen = Set<Int>()
        return offsets.filter { seen.insert($0).inserted }
    }

    /// The hashes the `pm` / `rbe` metadata tables list that no module of the
    /// image hashes to — upstream's leftover report (MEA.py 5814–5817, printed
    /// under `-bypass`), which says what those tables name that the image does
    /// not account for: most often a module that is encrypted (NFTP `pavp`,
    /// PCOD), which cannot be hashed as it is loaded.
    ///
    /// Every module without metadata in `partitions` is hashed the way
    /// `mod_anl` hashes it against the tables: a Huffman one decompressed; an
    /// uncompressed one as stored; an LZMA one (its stream header says so) as
    /// stored, and else decompressed (MEA.py 7120–7140, 7300–7330). `pavp` is
    /// skipped, as upstream skips it. A module with a `.met` is checked against
    /// its own hash instead and matches no table row. In table order, each once.
    static func unmatchedMetadataHashes(
        _ tables: [String], among partitions: [CodePartition], in region: Data, baseOffset: Int,
        dictionary: HuffmanDictionary?
    ) -> [String] {
        guard let length = tables.first?.count else { return [] }
        let listed = Set(tables)
        func digest(_ data: Data) -> String {
            length == 96 ? Digest.sha384Hex(data) : Digest.sha256Hex(data)
        }
        var matched = Set<String>()
        for partition in partitions {
            if let dictionary {
                for slice in huffmanSlices(for: partition, in: region, baseOffset: baseOffset)
                where !slice.fromMetadata {
                    guard slice.offset >= 0, slice.offset + slice.compressedSize <= region.count else { continue }
                    let blob = region.subdata(in: (region.startIndex + slice.offset)
                                                ..< (region.startIndex + slice.offset + slice.compressedSize))
                    let result = HuffmanDecoder.decompress(
                        module: blob, compressedSize: slice.compressedSize,
                        decompressedSize: slice.uncompressedSize, dictionary: dictionary)
                    let hash = digest(result.output)
                    if listed.contains(hash) { matched.insert(hash) }
                }
            }
            let headerBase = partition.offset - baseOffset
            for module in partition.modules where !module.isHuffman && module.size > 0 {
                let name = module.name
                guard !name.hasSuffix(".met"), !name.hasSuffix(".man"), name != "pavp",
                      !partition.modules.contains(where: { $0.name == name + ".met" }) else { continue }
                let start = headerBase + module.offset
                guard start >= 0, start + module.size <= region.count else { continue }
                let stored = region.subdata(in: (region.startIndex + start)
                                              ..< (region.startIndex + start + module.size))
                let hash = digest(stored)
                if listed.contains(hash) {
                    matched.insert(hash)
                } else if let size = lzmaUncompressedSize(of: stored),
                          let decompressed = LZMAModule.decompress(module: stored, uncompressedSize: size) {
                    let unpacked = digest(decompressed)
                    if listed.contains(unpacked) { matched.insert(unpacked) }
                }
            }
        }
        var seen = Set<String>()
        return tables.filter { !matched.contains($0) && seen.insert($0).inserted }
    }

    /// The uncompressed size an LZMA module's stream header gives, when the
    /// bytes open with the header upstream recognises one by (`36 00 40 00 00`,
    /// and zeros at 0xE–0x10); nil for anything else.
    private static func lzmaUncompressedSize(of data: Data) -> Int? {
        let bytes = [UInt8](data.prefix(0x11))
        guard bytes.count == 0x11, bytes[0..<5] == [0x36, 0x00, 0x40, 0x00, 0x00][...],
              bytes[0xE..<0x11] == [0, 0, 0][...] else { return nil }
        var size: UInt64 = 0
        for index in 0..<8 { size |= UInt64(bytes[5 + index]) << (8 * UInt64(index)) }
        return size > 0 && size < UInt64(Int32.max) ? Int(size) : nil
    }

    /// Region-relative `$CPD` offsets of the image's RBEP partitions, from the
    /// `$FPT` and from every boot BPDT — each listed once.
    private static func rbepOffsets(fpt: FPTParser.Result?, bootPartitions: [BPDT]?,
                                    baseOffset: Int) -> [Int] {
        var offsets: [Int] = []
        for part in fpt?.partitions ?? [] where part.name == "RBEP" && !part.empty {
            offsets.append(part.offset)
        }
        for boot in bootPartitions ?? [] {
            for entry in boot.entries where entry.name == "RBEP" && !entry.empty {
                offsets.append(entry.offset - baseOffset)
            }
        }
        var seen = Set<Int>()
        return offsets.filter { seen.insert($0).inserted }
    }

    /// The hashes the `rbe` module's metadata table lists, in every RBEP
    /// partition at `offsets` (region-relative `$CPD` bases). The operational
    /// partition is FTPR, whose `pm` table lists only the modules `pm` loads;
    /// the ones the ROM boot extensions load — kernel, syslib, bup and the rest
    /// — are listed by `rbe`, and upstream checks a module without metadata
    /// against both (MEA.py 5623–5633). A Huffman `rbe` is sliced and
    /// decompressed like any other module; one that does not come out whole
    /// lists nothing.
    static func rbeMetadataHashes(
        atCPDs offsets: [Int], in region: Data, baseOffset: Int,
        family: CPDExtensionParser.Family,
        variant: String, major: Int, minor: Int, dictionaries: HuffmanDictionaries?
    ) -> [String] {
        var hashes: [String] = []
        for offset in offsets {
            // `rbe` has a `rbe.met` of its own, whose Module Attributes give
            // its sizes.
            guard let partition = codePartition(atCPD: offset, in: region, baseOffset: baseOffset,
                                                family: family),
                  let module = partition.modules.first(where: { $0.name == "rbe" }),
                  module.size > 0 else { continue }
            let header = (base: partition.offset - baseOffset, ())
            let body: Data
            if module.isHuffman {
                guard let dictionary = dictionaries?.dictionary(variant: variant, major: major,
                                                                minor: minor),
                      let slice = huffmanSlices(for: partition, in: region, baseOffset: baseOffset)
                        .first(where: { $0.module.id == module.id }),
                      slice.offset >= 0, slice.offset + slice.compressedSize <= region.count
                else { continue }
                let blob = region.subdata(in: (region.startIndex + slice.offset)
                                            ..< (region.startIndex + slice.offset + slice.compressedSize))
                let result = HuffmanDecoder.decompress(
                    module: blob, compressedSize: slice.compressedSize,
                    decompressedSize: slice.uncompressedSize, dictionary: dictionary)
                guard result.output.count == slice.uncompressedSize, result.clean else { continue }
                body = result.output
            } else {
                let start = header.base + module.offset
                guard start >= 0, start + module.size <= region.count else { continue }
                body = region.subdata(in: (region.startIndex + start)..<(region.startIndex + start + module.size))
            }
            hashes += (RBEPMMetadataParser.decode(in: body) ?? []).map(\.hash)
        }
        return hashes
    }

    /// Phase 8 cross-check, LZMA half (`cse_unpack`'s `mod_comp == 2` branch,
    /// MEA.py ~7245). A code module whose paired `.met` decodes a `CSE_Ext_0A`
    /// advertising LZMA and no encryption is sliced by that `.met`'s compressed
    /// size — the `$CPD` row's size is the uncompressed one — decompressed, and
    /// checked against the stored hash (`LZMAModule`). Never throws.
    static func lzmaValidationIssues(
        for codePartition: CodePartition, in region: Data, baseOffset: Int) -> [Issue] {
        let headerBase = codePartition.offset - baseOffset
        var issues: [Issue] = []

        for module in codePartition.modules
        where !module.name.hasSuffix(".met") && !module.name.hasSuffix(".man") {
            guard let attrs = codePartition.modules
                .first(where: { $0.name == module.name + ".met" })?
                .extensions?
                .compactMap({ $0.moduleAttributes })
                .first,
                attrs.compression == 2, attrs.encryption == 0,
                attrs.compressedSize > 0 else { continue }
            let moduleBase = headerBase + module.offset
            guard moduleBase >= 0, moduleBase + attrs.compressedSize <= region.count else {
                issues.append(Issue(id: 19, severity: .warning,
                    message: "LZMA module \"\(module.name)\" extends past the end of the "
                        + "region; cannot verify it.", module: module.name))
                continue
            }
            let stored = region.subdata(in: moduleBase..<(moduleBase + attrs.compressedSize))
            guard let decompressed = LZMAModule.decompress(
                module: stored, uncompressedSize: attrs.uncompressedSize) else {
                issues.append(Issue(id: 19, severity: .warning,
                    message: "LZMA module \"\(module.name)\" does not decompress.",
                    module: module.name))
                continue
            }
            if !attrs.moduleHash.isEmpty,
               !LZMAModule.hashMatches(storedHash: attrs.moduleHash,
                                       stored: stored, decompressed: decompressed) {
                issues.append(Issue(id: 19, severity: .warning,
                    message: "Hash of LZMA module \"\(module.name)\" is invalid.",
                    module: module.name))
            }
        }
        return issues
    }

    /// Phase 12 (upstream-map rows 54/55): decode the RBE/PM metadata table of
    /// the operational code partition — upstream `get_rbe_pm_met` (MEA.py 9711)
    /// over the body of its `pm`/`rbe` module. The `pm` module is found on the
    /// FTPR partition and the `rbe` module on an RBEP one; whichever the region
    /// carries, its body is sliced the same way the module row locates content.
    /// An uncompressed body (older layouts) is decoded directly; a Huffman body
    /// is decompressed against the `.met`-declared sizes and the live dictionary
    /// for the identity. Best-effort — any unreadable/short body returns nil.
    private static func rbePmMetadata(
        for codePartition: CodePartition, in region: Data, baseOffset: Int,
        variant: String, major: Int, minor: Int,
        dictionaries: HuffmanDictionaries?) -> [RBE_PMMetadata]? {
        guard let module = codePartition.modules
                .first(where: { $0.name == "pm" || $0.name == "rbe" }),
              module.size > 0 else { return nil }
        let moduleBase = codePartition.offset - baseOffset + module.offset
        guard moduleBase >= 0 else { return nil }
        guard !module.isHuffman else {
            // Huffman body: its slice — from the `.met`, or worked out from the
            // directory when there is none (upstream passes the same `mod[4]`,
            // `mod[5]`, MEA.py 5629) — and the variant/major/minor's codebook.
            guard let dictionaries,
                  let dictionary = dictionaries.dictionary(variant: variant,
                                                           major: major, minor: minor),
                  major != 0, variant != "" else { return nil }
            guard let slice = huffmanSlices(for: codePartition, in: region, baseOffset: baseOffset)
                    .first(where: { $0.module.id == module.id }),
                  slice.offset + slice.compressedSize <= region.count else { return nil }
            let blob = region.subdata(in: (region.startIndex + slice.offset)
                                        ..< (region.startIndex + slice.offset + slice.compressedSize))
            let result = HuffmanDecoder.decompress(
                module: blob, compressedSize: slice.compressedSize,
                decompressedSize: slice.uncompressedSize, dictionary: dictionary)
            guard result.output.count == slice.uncompressedSize, result.clean else { return nil }
            return RBEPMMetadataParser.decode(in: result.output)
        }
        guard moduleBase + module.size <= region.count else { return nil }
        let body = region.subdata(in: moduleBase..<(moduleBase + module.size))
        return RBEPMMetadataParser.decode(in: body)
    }

    /// Compose the manifest's Day/Month/Year into the top-level manufacture date
    /// (Gregorian, UTC). Returns nil when the fields do not form a valid date.
    private static func manufactureDate(day: Int, month: Int, year: Int) -> Date? {
        var components = DateComponents()
        components.calendar = Calendar(identifier: .gregorian)
        components.timeZone = TimeZone(secondsFromGMT: 0)
        components.year = year
        components.month = month
        components.day = day
        return components.date
    }

    /// The CSME 12+ `SKU` summary value (e.g. "Consumer H"), built from the
    /// decoded `CSE_Ext_0C`/`CSE_Ext_0F_R2` facts of the operational partition's
    /// manifest chain plus the matched MEA.dat row (see `Identify/SKU.swift`).
    /// Empty for any other family, an unrecognised manifest, or when the chain
    /// gives nothing determinate (no 0x0C/0x0F SKU source).
    private static func skuText(identity: Identifier.Identity,
                                codePartition: CodePartition?,
                                year: Int, month: Int) -> String {
        guard identity.identified, identity.family == .csme, identity.major >= 11,
              codePartition != nil else { return "" }
        // The walker surfaces one payload per tag; multiple 0x0C/0x0F blocks are
        // possible, and upstream keeps the last of each seen.
        var clientSystemInfo: ClientSystemInfoExtension?
        var fwSku: Int?
        for ext in codePartition?.extensions ?? [] {
            if let info = ext.clientSystemInfo { clientSystemInfo = info }
            if let f = ext.signedPackage?.fwSku { fwSku = f }
        }
        return SKU.csme(SKU.Facts(
            variant: identity.variant,
            major: identity.major, minor: identity.minor,
            hotfix: identity.hotfix, build: identity.build,
            year: year, month: month,
            skuType: clientSystemInfo?.skuType,
            skuCaps: clientSystemInfo?.skuCaps,
            skuPlatform: clientSystemInfo?.skuPlatform,
            fwSku: fwSku,
            databaseRow: identity.databaseName)) ?? ""
    }

    /// The bytes of one file the ME file system carries, by its path — the
    /// file itself, not a setting of a map. Nil where the volume has none, or
    /// the file table cannot name it.
    private static func fileBytes(path: String, volume: MFSVolumeInfo?,
                                  table: FileTable?) -> Data? {
        // Only an FTBL volume's file indices are FTBL's (the configuration
        // read above says why).
        guard let volume, let table, volume.usesFTBL, !volume.files.isEmpty else { return nil }
        let resolution = table.resolve(platform: volume.ftblPlatform,
                                       dictionary: volume.ftblDictionary)
        let naming = table.records(namingFileIndices: Set(volume.files.map(\.index)),
                                   platform: resolution.platform,
                                   dictionary: resolution.dictionary)
        for file in volume.files {
            guard let entry = naming[file.index],
                  let id = Int(entry.fileID, radix: 16),
                  table.record(withFileID: id, platform: resolution.platform,
                               dictionary: resolution.dictionary)?.path == path
            else { continue }
            // The file's own bytes; any integrity trailer follows them, and the
            // byte this is read for is the first one.
            return file.content
        }
        return nil
    }

    /// The bytes the OEM Configuration partition keeps of one file, by its
    /// path — the build's copy of the same file `fileBytes` reads from the
    /// volume.
    private static func recordBytes(path: String, fitc: OEMConfiguration?,
                                    table: FileTable?, mfsInfo: MFSVolumeInfo?,
                                    region: Data, baseOffset: Int) -> Data? {
        guard let fitc, let payload = fitc.payloadOffset,
              let records = fitc.recordsByID, let table else { return nil }
        let resolution = table.resolve(platform: mfsInfo?.ftblPlatform ?? -1,
                                       dictionary: mfsInfo?.ftblDictionary ?? -1)
        for record in records {
            guard table.record(withFileID: record.fileID, platform: resolution.platform,
                               dictionary: resolution.dictionary)?.path == path else { continue }
            let at = payload - baseOffset + record.offset
            guard at >= 0, record.size > 0, at + record.size <= region.count else { continue }
            let start = region.startIndex + at
            return region.subdata(in: start..<(start + record.size))
        }
        return nil
    }
}

// MARK: - The EFS step, as functions of its inputs

extension MEFirmwareAnalyzer {
    /// Where an EFS volume's files are, and what says so.
    struct EFSLocation {
        var entries: [FileTable.EFSEntry]
        /// The files whose FTBL row flags an Integrity table.
        var protected: Set<Int>
        /// The FTBL platform the Integrity table's size is chosen with.
        var platform: Int
        /// The Flash Image Tool table used (`MFITFileTable.id`); nil for
        /// `FileTable.dat`, and for a volume known empty without one.
        var table: String?
        /// No table was named, but every one that could have built the volume
        /// finds it empty, and its bytes hold nothing else
        /// (`MFITFileTables.noneFindsAFile`): `entries` is empty, and so are
        /// the files read through it.
        var emptyUnderEveryTable = false
    }

    /// The table that locates the volume's files: `FileTable.dat`'s `EFST`
    /// for the MFS volume's platform and dictionary (−1 where no MFS volume
    /// named them), and, where that names nothing or reaches the volume only
    /// through a platform it had to assume, a Flash Image Tool table that fits
    /// the data area (`MFITFileTables.choose`, CSME only). Nil when neither
    /// does — the volume is then left unnamed — unless every tool's table
    /// that could have built it finds it empty: then it is known to hold no
    /// file (`EFSLocation.emptyUnderEveryTable`).
    ///
    /// For a generation the tools' tables cover (CSME 18 and later), an
    /// assumed platform is another generation's table: when no tool's table
    /// is confirmed, that one is not used either, and the volume stays
    /// unnamed rather than read by a layout it does not have. A table found
    /// through the volume's own platform stands.
    static func locateEFSFiles(area: Data, volume: EFSVolume, fileTable: FileTable?,
                               mfsPlatform: Int, mfsDictionary: Int,
                               family: FirmwareFamily, firmware: FITVersion,
                               tables: [MFITFileTable] = MFITFileTables.all) -> EFSLocation? {
        var located: EFSLocation? = nil
        var assumedPlatform = true
        if let table = fileTable {
            let resolution = table.resolve(platform: mfsPlatform, dictionary: mfsDictionary)
            assumedPlatform = resolution.assumedPlatform
            if !resolution.missing,
               let entries = table.efsEntries(platform: resolution.platform,
                                              dictionary: resolution.dictionary,
                                              revision: Int(volume.dictionaryRevision)),
               !entries.isEmpty {
                let protected = Set(table.records(namingFileIndices: Set(entries.map(\.fileID)),
                                                  platform: resolution.platform,
                                                  dictionary: resolution.dictionary)
                    .filter { $0.value.integrity }.keys)
                located = EFSLocation(entries: entries, protected: protected,
                                      platform: resolution.platform, table: nil)
            }
        }
        guard located == nil || assumedPlatform, family == .csme else { return located }
        let dictionary = mfsDictionary >= 0 ? mfsDictionary : Int(volume.dictionary)
        if let chosen = MFITFileTables.choose(
               from: tables, dataArea: area, dictionary: dictionary,
               revision: Int(volume.dictionaryRevision),
               committedPages: Int(volume.dataPagesCommitted),
               reservedPages: Int(volume.dataPagesReserved),
               firmware: firmware) {
            return EFSLocation(entries: chosen.entries, protected: chosen.integrityFileIDs,
                               platform: mfsPlatform, table: chosen.id)
        }
        // Ours: a volume as the tool builds it, never booted, confirms no
        // table — but when every table that could have built it reads it as
        // empty, and its bytes hold nothing else, it is known to hold no file.
        // That is a fact, and the state rests on it: Configured, not
        // Undetermined.
        if MFITFileTables.noneFindsAFile(
               from: tables, dataArea: area, dictionary: dictionary,
               revision: Int(volume.dictionaryRevision),
               committedPages: Int(volume.dataPagesCommitted),
               reservedPages: Int(volume.dataPagesReserved),
               firmware: firmware) {
            return EFSLocation(entries: [], protected: [], platform: mfsPlatform,
                               table: nil, emptyUnderEveryTable: true)
        }
        if assumedPlatform, tables.contains(where: { $0.tool.major == firmware.major }) {
            return nil
        }
        return located
    }

    /// The structural findings an EFS volume raises, upstream's list (Issue
    /// 15) but for `Revision`, which counts the System page's moves.
    static func efsDefects(_ efs: EFSVolume) -> [String] {
        var defects: [String] = []
        if efs.systemPageCount != 1 {
            defects.append("detected \(efs.systemPageCount) System "
                + "page(s), expected 1")
        }
        if !efs.scratchPagesEmpty {
            defects.append("data in Empty/Scratch page(s)")
        }
        // Ours, past upstream (which expects Revision 1): Revision
        // counts the System page's moves between its two slots — 1 as
        // the tool builds the volume, and one more each time the
        // firmware starts the other slot (4 on a board whose page has
        // moved three times, and sits in the second slot). Only 0 is
        // not a value it takes.
        if efs.revision == 0 || efs.unknown1 != 2 {
            defects.append(String(format:
                "Revision,Unknown1 = 0x%X,0x%X, expected Revision ≥ 0x1 and 0x2",
                efs.revision, efs.unknown1))
        }
        if !efs.systemHeaderCRCValid {
            defects.append("System Page Header CRC-32 is INVALID")
        }
        if !efs.firstIndexPaddingEmpty {
            defects.append("data in System Page 1st Index Area Padding")
        }
        if !efs.indexesCRCValid {
            defects.append("System Page Indexes CRC-32 is INVALID")
        }
        if !efs.dataPageCountMatchesSystem {
            defects.append("detected \(efs.dataPageCount) Data Page(s), "
                + "expected \(efs.dataPagesCommitted + efs.dataPagesReserved)")
        }
        if !efs.dataPageHeaderCRCsValid {
            defects.append("a Data Page Header CRC-32 is INVALID")
        }
        if !efs.dataPageFooterCRCsValid {
            defects.append("a Data Page Footer CRC-32 is INVALID")
        }
        return defects
    }

    /// What step 2 of the File System State had to go on, said apart from the
    /// state: a volume that could not be read, or whose files no table names,
    /// leaves the state where the other steps put it, and the reader should
    /// know that. `partitionOffset` is the FPT's EFS partition, where one is
    /// listed with a size.
    static func efsEvidence(volume: EFSVolume?, partitionOffset: Int?) -> MFSStateBasis.EFS {
        if let efs = volume {
            guard let files = efs.files else { return .filesNotNamed }
            return (files.last.map { $0.storedSize > 0 } ?? false) ? .holdsFiles : .noFileContent
        }
        if let partitionOffset { return .unreadable(offset: partitionOffset) }
        return .noPartition
    }
}
