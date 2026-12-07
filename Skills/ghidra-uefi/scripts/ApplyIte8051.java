// The EC pass for ITE's 8051-core ECs (module kind EC, family ite-8051):
// an IT85xx/IT557x image made ready for a review, before Ghidra's analysis.
//
//   analyzeHeadless <project> <name> -import <image> -processor 8051:BE:16:default
//       -loader BinaryLoader -loader-length <first_bank> -loader-blockName COMMON
//       -preScript ApplyIte8051.java <ec-layout.json>
//
// The server (GhidraHost.createEC) writes the JSON: the family's banking and
// address spaces, the image's path, and the register map of
// Skills/ghidra-ec/reference with linear addresses (XDATA at 0xF00000). The
// script applies it:
//
// - blocks: COMMON (CODE 0 up to the first bank, as imported), one overlay
//   of the CODE window per bank (BANK0, BANK1, …) with the bank's bytes,
//   `xram` (XDATA RAM) and `regs` (the EC domain registers, volatile);
// - the program's `addressMap` option, the rule by which an artifact, a
//   review and the app give every address as one number — a banked address
//   its offset in the image, XDATA at 0xF00000 (ExportCode.AddressMap);
// - the Keil C51 code banking: the bank-switch stubs (?B_SWITCH<n>), the
//   restore tails their return goes through (?B_RESTORE<n>), the byte that
//   keeps the caller's bank (?B_CURRENTBANK), and every far-call table entry
//   (`MOV DPTR,#target; LJMP ?B_SWITCH<n>`) as a thunk of its target in bank
//   n — so a call across banks decompiles as a call of the target, by its
//   name;
// - functions at the 8051 vectors: ResetEntry, Isr_Int0, Isr_Timer0, …;
// - labels: Signature, VersionString, the registers with data of their width
//   and the chip's bit types, and the base types (UINT8…) an EC review uses.
//
// Nothing semantic beyond that. The last line it prints, `ApplyIte8051
// done`, is what the server checks for.

import java.nio.file.Files;
import java.nio.file.Path;
import java.util.ArrayList;
import java.util.List;
import java.util.Map;
import java.util.TreeMap;

import com.google.gson.JsonArray;
import com.google.gson.JsonElement;
import com.google.gson.JsonObject;
import com.google.gson.JsonParser;

import ghidra.app.cmd.disassemble.DisassembleCommand;
import ghidra.app.script.GhidraScript;
import ghidra.program.model.address.Address;
import ghidra.program.model.address.AddressSet;
import ghidra.program.model.address.AddressSpace;
import ghidra.program.model.data.ArrayDataType;
import ghidra.program.model.data.ByteDataType;
import ghidra.program.model.data.DWordDataType;
import ghidra.program.model.data.DataType;
import ghidra.program.model.data.DataUtilities;
import ghidra.program.model.data.StringDataType;
import ghidra.program.model.data.WordDataType;
import ghidra.program.model.listing.CommentType;
import ghidra.program.model.listing.Function;
import ghidra.program.model.mem.Memory;
import ghidra.program.model.mem.MemoryBlock;
import ghidra.program.model.symbol.SourceType;

public class ApplyIte8051 extends GhidraScript {
    /** The 8051's interrupt vectors, by address. */
    private static final Map<Integer, String> VECTORS = new TreeMap<>(Map.of(
        0x00, "ResetEntry", 0x03, "Isr_Int0", 0x0B, "Isr_Timer0", 0x13, "Isr_Int1",
        0x1B, "Isr_Timer1", 0x23, "Isr_Serial", 0x2B, "Isr_Timer2"));

    private AddressSpace code;
    private AddressSpace xdata;
    private long xdataBase;
    private byte[] image;
    private int functions = 0;
    private int labels = 0;

    @Override
    public void run() throws Exception {
        String[] args = getScriptArgs();
        if (args.length < 1) throw new IllegalArgumentException("ApplyIte8051.java <ec-layout.json>");
        JsonObject input = JsonParser.parseString(Files.readString(Path.of(args[0]))).getAsJsonObject();
        image = Files.readAllBytes(Path.of(input.get("image").getAsString()));
        Memory memory = currentProgram.getMemory();
        code = currentProgram.getAddressFactory().getAddressSpace("CODE");
        xdata = currentProgram.getAddressFactory().getAddressSpace("EXTMEM");
        JsonObject banking = input.getAsJsonObject("banking");
        long windowStart = banking.get("window_start").getAsLong();
        long windowEnd = banking.get("window_end").getAsLong();
        long firstBank = banking.get("first_bank").getAsLong();
        long windowSize = windowEnd - windowStart;
        JsonObject spaces = input.getAsJsonObject("linear_spaces");
        xdataBase = spaces.get("EXTMEM").getAsLong();

        // The blocks: the common code as imported, then a CODE overlay per bank.
        MemoryBlock common = memory.getBlock(code.getAddress(0));
        if (common == null) throw new IllegalStateException("no block at CODE 0");
        common.setName("COMMON");
        common.setRead(true);
        common.setWrite(false);
        common.setExecute(true);
        int banks = (int) ((image.length - firstBank + windowSize - 1) / windowSize);
        Map<Integer, AddressSpace> bankSpaces = new TreeMap<>();
        JsonObject overlays = new JsonObject();
        for (int bank = 0; bank < Math.max(banks, 0); bank++) {
            int from = (int) (firstBank + bank * windowSize);
            int to = (int) Math.min(image.length, from + windowSize);
            byte[] bytes = java.util.Arrays.copyOfRange(image, from, to);
            MemoryBlock block = memory.createInitializedBlock("BANK" + bank, code.getAddress(windowStart),
                new java.io.ByteArrayInputStream(bytes), bytes.length, monitor, true);
            block.setRead(true);
            block.setWrite(false);
            block.setExecute(true);
            block.setComment(String.format("Code bank %d: the window 0x%X-0x%X with the image's bytes 0x%X-0x%X",
                                           bank, windowStart, windowStart + bytes.length - 1, from, to - 1));
            bankSpaces.put(bank, block.getStart().getAddressSpace());
            overlays.addProperty(block.getStart().getAddressSpace().getName(), bank);
        }
        JsonArray ram = input.getAsJsonArray("ram");
        MemoryBlock xram = memory.createUninitializedBlock("xram", xdata.getAddress(ram.get(0).getAsLong() - xdataBase),
            ram.get(1).getAsLong() - ram.get(0).getAsLong(), false);
        xram.setRead(true);
        xram.setWrite(true);
        xram.setExecute(false);
        JsonArray regs = input.getAsJsonArray("regs");
        MemoryBlock regBlock = memory.createUninitializedBlock("regs", xdata.getAddress(regs.get(0).getAsLong() - xdataBase),
            regs.get(1).getAsLong() - regs.get(0).getAsLong(), false);
        regBlock.setRead(true);
        regBlock.setWrite(true);
        regBlock.setExecute(false);
        regBlock.setVolatile(true);

        // The address rule (ExportCode.AddressMap).
        JsonObject map = new JsonObject();
        JsonObject bankRule = new JsonObject();
        bankRule.addProperty("window_start", windowStart);
        bankRule.addProperty("window_end", windowEnd);
        bankRule.addProperty("first_bank", firstBank);
        bankRule.add("overlays", overlays);
        map.add("banks", bankRule);
        map.add("spaces", spaces);
        currentProgram.getOptions("ByteRipper").setString("addressMap", map.toString());

        // The header.
        long signature = input.get("signature").getAsLong();
        long version = input.get("version").getAsLong();
        label(code.getAddress(signature), "Signature");
        if (signature != version) data(code.getAddress(signature), new ArrayDataType(ByteDataType.dataType, 16, 1), -1);
        label(code.getAddress(version), "VersionString");
        int versionLength = input.has("version_length") ? input.get("version_length").getAsInt() : 0;
        if (versionLength > 0) data(code.getAddress(version), new StringDataType(), versionLength);

        // The vectors: an LJMP at each.
        Map<Long, List<String>> vectorTargets = new TreeMap<>();
        for (Map.Entry<Integer, String> vector : VECTORS.entrySet()) {
            int at = vector.getKey();
            if (at + 3 > firstBank || (image[at] & 0xFF) != 0x02) continue;
            long target = ((image[at + 1] & 0xFF) << 8) | (image[at + 2] & 0xFF);
            if (target >= firstBank) continue;
            label(code.getAddress(at), String.format("Vector_%02X", at));
            vectorTargets.computeIfAbsent(target, k -> new ArrayList<>()).add(vector.getValue());
        }
        for (Map.Entry<Long, List<String>> each : vectorTargets.entrySet()) {
            List<String> names = each.getValue();
            String plate = names.size() == 1 ? null
                : "The target of the vectors " + String.join(", ", names) + " (named after the first).";
            function(code.getAddress(each.getKey()), names.get(0), plate);
        }

        // The code banking (Keil C51, port mode): the switch stubs
        //   PUSH rr; MOV A,#page; PUSH ACC; PUSH DPL; PUSH DPH; MOV rr,#tail;
        //   {SETB|CLR} P1.0; {SETB|CLR} P1.1; [{SETB|CLR} P1.2;] RET
        // jump to DPTR in bank (P1.1, P1.0); the target's RET comes back to
        // page:old(rr) — the restore tail of the caller's bank.
        Map<Long, Integer> stubs = new TreeMap<>();
        int current = -1;
        for (int a = 0; a + 20 <= firstBank; a++) {
            if ((image[a] & 0xFF) != 0xC0 || (image[a + 2] & 0xFF) != 0x74 || (image[a + 4] & 0xFF) != 0xC0
                || (image[a + 5] & 0xFF) != 0xE0 || (image[a + 6] & 0xFF) != 0xC0 || (image[a + 7] & 0xFF) != 0x82
                || (image[a + 8] & 0xFF) != 0xC0 || (image[a + 9] & 0xFF) != 0x83 || (image[a + 10] & 0xFF) != 0x75
                || image[a + 11] != image[a + 1]) continue;
            int p10 = bitOp(a + 13, 0x90), p11 = bitOp(a + 15, 0x91);
            if (p10 < 0 || p11 < 0) continue;
            int bank = p10 | (p11 << 1);
            int page = image[a + 3] & 0xFF;
            int tail = image[a + 12] & 0xFF;
            current = image[a + 1] & 0xFF;
            stubs.put((long) a, bank);
            function(code.getAddress(a), "?B_SWITCH" + bank,
                String.format("Switches the code window to bank %d and jumps to DPTR there (Keil C51 code banking, "
                    + "P1.0/P1.1 select the bank). It pushes ?B_CURRENTBANK and the page 0x%02X as a return "
                    + "address, so the target's RET goes to ?B_RESTORE of the caller's bank; it then sets "
                    + "?B_CURRENTBANK to 0x%02X, the offset of ?B_RESTORE%d.", bank, page, tail, bank));
            function(code.getAddress((page << 8) | tail), "?B_RESTORE" + bank,
                String.format("Selects bank %d again (P1.0/P1.1) and returns to the caller a far call came from: "
                    + "the return path of ?B_SWITCH%d's callers in bank %d.", bank, bank, bank));
        }
        if (current >= 0) {
            AddressSpace internal = currentProgram.getAddressFactory().getAddressSpace("INTMEM");
            if (internal != null) label(internal.getAddress(current), "?B_CURRENTBANK");
        }

        // The far-call table: MOV DPTR,#target; LJMP ?B_SWITCH<n>, each
        // entry a thunk of its target in bank n.
        int thunks = 0;
        for (int a = 0; a + 6 <= firstBank; a++) {
            if ((image[a] & 0xFF) != 0x90 || (image[a + 3] & 0xFF) != 0x02) continue;
            long stub = ((image[a + 4] & 0xFF) << 8) | (image[a + 5] & 0xFF);
            Integer bank = stubs.get(stub);
            if (bank == null || !bankSpaces.containsKey(bank)) continue;
            long target = ((image[a + 1] & 0xFF) << 8) | (image[a + 2] & 0xFF);
            if (target < windowStart || target >= windowEnd) continue;
            Address to = bankSpaces.get(bank).getAddress(target);
            Address entry = code.getAddress(a);
            Function callee = ensureFunction(to);
            Function thunk = ensureFunction(entry);
            if (callee == null || thunk == null) {
                println(String.format("ApplyIte8051: no thunk at 0x%X for bank %d 0x%X", a, bank, target));
                continue;
            }
            thunk.setThunkedFunction(callee);
            thunks++;
        }

        // The registers.
        int registers = 0;
        if (input.has("registers")) {
            for (JsonElement each : input.getAsJsonArray("registers")) {
                JsonObject register = each.getAsJsonObject();
                long linear = register.get("address").getAsLong();
                if (linear < xdataBase) continue;
                Address at = xdata.getAddress(linear - xdataBase);
                if (!regBlock.contains(at)) continue;
                label(at, register.get("name").getAsString());
                int width = register.get("width").getAsInt();
                DataType type = width == 4 ? DWordDataType.dataType : width == 2 ? WordDataType.dataType : ByteDataType.dataType;
                data(at, type, -1);
                currentProgram.getListing().setComment(at, CommentType.EOL,
                    ApplyItEc.registerNote(register) + " — the IT83xx map, not verified for this part");
                registers++;
            }
        }
        JsonObject chipTyped = ApplyItEc.chipTypes(currentProgram, input,
            linear -> xdata.getAddress(linear - xdataBase));
        println("ApplyIte8051 chip types: " + chipTyped);
        int based = ApplyItEc.baseTypes(currentProgram);
        println("ApplyIte8051: " + based + " base types");
        println("ApplyIte8051 done: " + banks + " banks, " + stubs.size() + " bank stubs, " + thunks + " far-call thunks, "
                + functions + " functions, " + labels + " labels, " + registers + " registers");
    }

    /** 1 for `SETB bit`, 0 for `CLR bit` at `at`, -1 for anything else. */
    private int bitOp(int at, int bit) {
        if ((image[at + 1] & 0xFF) != bit) return -1;
        int op = image[at] & 0xFF;
        return op == 0xD2 ? 1 : op == 0xC2 ? 0 : -1;
    }

    private Function ensureFunction(Address entry) throws Exception {
        if (getInstructionAt(entry) == null) {
            new DisassembleCommand(new AddressSet(entry), null, true).applyTo(currentProgram, monitor);
        }
        Function function = getFunctionAt(entry);
        return function != null ? function : createFunction(entry, null);
    }

    private void label(Address at, String name) throws Exception {
        currentProgram.getSymbolTable().createLabel(at, name, SourceType.IMPORTED).setPrimary();
        labels++;
    }

    private void data(Address at, DataType type, int length) {
        try {
            DataUtilities.createData(currentProgram, at, type, length,
                DataUtilities.ClearDataMode.CLEAR_ALL_UNDEFINED_CONFLICT_DATA);
        } catch (Exception e) {
            println("ApplyIte8051: no " + type.getName() + " at " + at + ": " + e.getMessage());
        }
    }

    private void function(Address entry, String name, String plate) throws Exception {
        Function function = ensureFunction(entry);
        if (function == null) {
            label(entry, name);
            println("ApplyIte8051: no function at " + entry + " (" + name + ")");
            return;
        }
        function.setName(name, SourceType.IMPORTED);
        if (plate != null) function.setComment(plate);
        functions++;
    }
}
