import Foundation

extension CodeArtifact {
    /// Where an instruction refers to in memory. The export gives every
    /// reference by its offset alone, one to a register or a stack slot too:
    /// `MOV RCX,RBX` reads as a write of 0x8, `[EBP - 0x14]` as a use of
    /// 0xFFFFFFFFFFFFFFEC (issue f441e71e). They stay in what is stored, because
    /// a function and its registry entry line up by their references, and are
    /// left out here, for whoever shows them. Should the export's format ever
    /// change, a mark on such a reference would replace this rule.
    public func memoryReferences(of instruction: Instruction) -> [Reference] {
        guard !instruction.references.isEmpty else { return [] }
        let language = program?.language ?? ""
        let isNDS32 = language.hasPrefix("NDS32")
        // An 8051's registers and its RAM are memory at those addresses.
        guard isNDS32 || language.hasPrefix("x86") else { return instruction.references }
        let mnemonic = (instruction.mnemonic ?? "").lowercased()
        let readsSystemRegister = isNDS32 && (mnemonic == "mfsr" || mnemonic == "mtsr")
        return instruction.references.filter { reference in
            if reference.type.contains("CALL") || reference.type.contains("JUMP") { return true }
            if readsSystemRegister { return false }
            let to = reference.to.value
            if to >= 0xFFFF_FFFF_0000_0000 { return false }
            return !isGeneralRegister(to, isNDS32: isNDS32) || names(to, in: instruction.text)
        }
    }

    /// Whether a general register starts at this offset of Ghidra's register
    /// space (nds32.sinc, ia.sinc). Other low addresses are the module's: an
    /// EC's flash and a PE header read through a base begin at 0. The flags
    /// (0x200) and XMM registers (0x1200) of an x86 are not told from data.
    private func isGeneralRegister(_ offset: UInt64, isNDS32: Bool) -> Bool {
        if isNDS32 { return offset < 0x80 && offset % 4 == 0 }
        if program?.is64Bit == true {
            return offset % 8 == 0 && (offset < 0x40 || (0x80..<0xC0).contains(offset))
                || [0x01, 0x09, 0x11, 0x19].contains(offset)
        }
        return offset < 0x20 && offset % 4 == 0 || [0x01, 0x05, 0x09, 0x0D].contains(offset)
    }

    /// Whether the text has `address` alone in brackets: `[0x0000003c]`.
    private func names(_ address: UInt64, in text: String) -> Bool {
        var rest = Substring(text)
        while let open = rest.range(of: "[0x") {
            let digits = rest[open.upperBound...].prefix { $0.isHexDigit }
            if rest[digits.endIndex...].first == "]", UInt64(digits, radix: 16) == address { return true }
            rest = rest[digits.endIndex...]
        }
        return false
    }
}
