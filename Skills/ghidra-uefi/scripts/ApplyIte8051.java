// The EC pass for the 8051-core ECs (module kind EC): ITE's IT85xx/IT557x
// (family ite-8051) and ENE's KB9542 (family ene-8051, TOOL_CONTRACTS §18
// W13), an image made ready for a review, before Ghidra's analysis. What the
// two do differently is in the JSON: the calls across pages and the vectors
// `ECPageCalls` read from an ENE image (`page_calls`), the register blocks.
//
//   analyzeHeadless <project> <name> -import <image> -processor 8051:BE:16:default
//       -loader BinaryLoader -loader-length <first_bank> -loader-blockName COMMON
//       -preScript ApplyIte8051.java <ec-layout.json>
//       -postScript ApplyIte8051.java <ec-layout.json> post [<window-calls.json>]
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
//   ENE's stubs select a flash page through XDATA instead, and its table
//   reaches them by AJMP (BankCall_Page<p>, BankReturn);
// - functions at the 8051 vectors: ResetEntry, Isr_Int0, Isr_Timer0, …, or
//   Isr_Vector<k> where the JSON puts the vectors elsewhere;
// - labels: Signature, VersionString, the registers with data of their width
//   and the chip's bit types, and the base types (UINT8…) an EC review uses.
//
// After the analysis (`post`), every Keil C51 switch: a call of ?C?CCASE or
// ?C?ICASE followed by its table reads as a switch over the table's targets
// (keilCases; `ec/reapply` runs the same on a project made before).
//
// Nothing semantic beyond that. The last lines it prints, `ApplyIte8051
// done` and `ApplyIte8051 post done`, are what the server checks for.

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
import ghidra.program.model.listing.FlowOverride;
import ghidra.program.model.listing.Function;
import ghidra.program.model.listing.Instruction;
import ghidra.program.model.listing.Program;
import ghidra.program.model.mem.Memory;
import ghidra.program.model.mem.MemoryBlock;
import ghidra.program.model.symbol.RefType;
import ghidra.program.model.symbol.Reference;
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
        if (args.length > 1 && args[1].equals("post")) {
            // After the analysis: the Keil switches (keilCases).
            ExportCode.addressMap = ExportCode.AddressMap.of(currentProgram);
            JsonObject cases = keilCases(currentProgram, monitor);
            println("ApplyIte8051 post: " + cases);
            if (args.length > 2) {
                JsonObject given = JsonParser.parseString(Files.readString(Path.of(args[0]))).getAsJsonObject().getAsJsonObject("banking");
                JsonObject found = new JsonObject();
                found.add("window_calls", windowCalls(currentProgram, given.get("window_start").getAsLong(), given.get("window_end").getAsLong()));
                Files.writeString(Path.of(args[2]), found.toString());
            }
            println("ApplyIte8051 post done: " + (cases.has("keil_case_sites")
                ? cases.getAsJsonArray("keil_case_sites").size() : 0) + " case sites");
            return;
        }
        // Ghidra takes a routine for one that never returns when the code after
        // three of its calls reads oddly, and clears what follows every call.
        // After a call of a Keil helper stand operands, tables and overlapping
        // code, so it does so to C51's own runtime (§18 W14).
        setAnalysisOption(currentProgram, "Non-Returning Functions - Discovered", "false");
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
        int commonEnd = (int) Math.min(image.length, firstBank);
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
        MemoryBlock regBlock = registerBlock("regs", input.getAsJsonArray("regs"));
        if (input.has("further_regs")) {
            int number = 1;
            for (JsonElement each : input.getAsJsonArray("further_regs")) registerBlock("regs" + ++number, each.getAsJsonArray());
        }

        // The address rule (ExportCode.AddressMap).
        JsonObject map = new JsonObject();
        JsonObject bankRule = new JsonObject();
        bankRule.addProperty("window_start", windowStart);
        bankRule.addProperty("window_end", windowEnd);
        bankRule.addProperty("first_bank", firstBank);
        bankRule.add("overlays", overlays);
        map.add("banks", bankRule);
        map.add("spaces", spaces);
        // Which chip's image it is, for a rule that asks (LibraryIndex.foreign).
        if (input.has("family")) map.add("family", input.get("family"));
        currentProgram.getOptions("ByteRipper").setString("addressMap", map.toString());

        // The header.
        long signature = input.get("signature").getAsLong();
        long version = input.get("version").getAsLong();
        label(code.getAddress(signature), "Signature");
        if (signature != version) {
            int length = version > signature ? (int) Math.min(16, version - signature) : 16;
            data(code.getAddress(signature), new ArrayDataType(ByteDataType.dataType, length, 1), -1);
        }
        label(code.getAddress(version), input.has("version_label") ? input.get("version_label").getAsString() : "VersionString");
        int versionLength = input.has("version_length") ? input.get("version_length").getAsInt() : 0;
        if (versionLength > 0) data(code.getAddress(version), new StringDataType(), versionLength);

        // The vectors: an LJMP at each.
        Map<Long, List<String>> vectorTargets = new TreeMap<>();
        JsonObject pageCalls = input.has("page_calls") ? input.getAsJsonObject("page_calls") : null;
        if (pageCalls != null) {
            for (JsonElement each : pageCalls.getAsJsonArray("vectors")) {
                JsonObject vector = each.getAsJsonObject();
                label(code.getAddress(vector.get("at").getAsLong()), String.format("Vector_%02X", vector.get("at").getAsLong()));
                vectorTargets.computeIfAbsent(vector.get("target").getAsLong(), k -> new ArrayList<>()).add(vector.get("name").getAsString());
            }
        }
        for (Map.Entry<Integer, String> vector : pageCalls == null ? VECTORS.entrySet() : Map.<Integer, String>of().entrySet()) {
            int at = vector.getKey();
            if (at + 3 > commonEnd || (image[at] & 0xFF) != 0x02) continue;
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
        int thunks = 0;
        Map<Long, Integer> stubs = new TreeMap<>();
        if (pageCalls != null) thunks = pageCalls(pageCalls, windowStart, windowSize, firstBank, bankSpaces, stubs);
        int current = -1;
        for (int a = 0; pageCalls == null && a + 20 <= commonEnd; a++) {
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
        for (int a = 0; pageCalls == null && a + 6 <= commonEnd; a++) {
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
                    ApplyItEc.registerNote(register, ApplyItEc.moduleChip(input)));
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

    private MemoryBlock registerBlock(String name, JsonArray range) throws Exception {
        MemoryBlock block = currentProgram.getMemory().createUninitializedBlock(name,
            xdata.getAddress(range.get(0).getAsLong() - xdataBase), range.get(1).getAsLong() - range.get(0).getAsLong(), false);
        block.setRead(true);
        block.setWrite(true);
        block.setExecute(false);
        block.setVolatile(true);
        return block;
    }

    /**
     * ENE's calls across pages, as `ECPageCalls` read them: the stubs and the
     * routine they return through named, each table row a thunk of its target.
     */
    private int pageCalls(JsonObject calls, long windowStart, long windowSize, long firstBank,
                          Map<Integer, AddressSpace> bankSpaces, Map<Long, Integer> stubs) throws Exception {
        String register = String.format("XDATA 0x%04X", calls.get("register").getAsInt());
        String base = String.format("XDATA 0x%04X", calls.get("base").getAsInt());
        for (JsonElement each : calls.getAsJsonArray("stubs")) {
            JsonObject stub = each.getAsJsonObject();
            long at = stub.get("at").getAsLong(), tail = stub.get("returns_to").getAsLong();
            int page = stub.get("page").getAsInt();
            stubs.put(at, page);
            function(code.getAddress(at), "BankCall_Page" + page, String.format(
                "Selects flash page %d (the image's 0x%X) in the code window and jumps to DPTR there: %s takes the page "
                + "%s holds, changed by a constant. It pushes the page selected before and the address of BankReturn, so "
                + "the target's RET goes there.", page, page * windowSize, register, base));
            if (currentProgram.getMemory().contains(code.getAddress(tail))) {
                function(code.getAddress(tail), "BankReturn", "Selects the caller's flash page again (" + register
                    + ") and returns to it: where the target of a call across pages returns.");
            }
        }
        int thunks = 0;
        for (JsonElement each : calls.getAsJsonArray("rows")) {
            JsonObject row = each.getAsJsonObject();
            long target = row.get("target").getAsLong();
            // A page of the first four stands at its own address.
            Address to = target < firstBank ? code.getAddress(target)
                : bankSpaces.get((int) ((target - firstBank) / windowSize)).getAddress(windowStart + (target - firstBank) % windowSize);
            Function callee = ensureFunction(to);
            Function thunk = ensureFunction(code.getAddress(row.get("at").getAsLong()));
            // The reader checked the bytes: a row that makes no thunk is a fault of this pass.
            if (callee == null || thunk == null) {
                throw new IllegalStateException(String.format("no thunk at 0x%X of 0x%X", row.get("at").getAsLong(), target));
            }
            thunk.setThunkedFunction(callee);
            thunks++;
        }
        return thunks;
    }

    /**
     * The code of the common pages that goes straight into the window, whose
     * page there is not known: `from` and `to` of each such flow.
     */
    static JsonArray windowCalls(Program program, long windowStart, long windowEnd) {
        AddressSpace code = program.getAddressFactory().getAddressSpace("CODE");
        JsonArray calls = new JsonArray();
        for (Instruction each : program.getListing().getInstructions(true)) {
            Address at = each.getAddress();
            if (!at.getAddressSpace().equals(code) || at.getOffset() >= windowStart && at.getOffset() < windowEnd) continue;
            for (Address to : each.getFlows()) {
                if (!to.getAddressSpace().equals(code) || to.getOffset() < windowStart || to.getOffset() >= windowEnd) continue;
                JsonObject call = new JsonObject();
                call.addProperty("from", at.getOffset());
                call.addProperty("to", to.getOffset());
                calls.add(call);
            }
        }
        return calls;
    }

    // ---------------------------------------------------------------------
    // Keil C51's case helpers. A C `switch` that is no dense range compiles
    // to `LCALL ?C?CCASE` (an 8-bit value in A) or `LCALL ?C?ICASE` (a
    // 16-bit value in B:A) followed by a table in the code, not by code:
    //   ?C?CCASE  {target hi, target lo, value}…  {0x00, 0x00, default hi, default lo}
    //   ?C?ICASE  {target hi, target lo, value hi, value lo}…  {0x00, 0x00, default hi, default lo}
    // The helper pops the table's address (the return address), searches it
    // and jumps to the target with JMP @A+DPTR; it never returns to the call.
    // The targets are in the caller's bank. Ghidra decodes the table as
    // instructions and never reaches a case.

    /** A helper's body, from its first byte (POP DPH) to its last. */
    private static final int[] CCASE_BODY = {
        0xD0, 0x83, 0xD0, 0x82, 0xF8, 0xE4, 0x93, 0x70, 0x12, 0x74, 0x01, 0x93, 0x70, 0x0D, 0xA3, 0xA3,
        0x93, 0xF8, 0x74, 0x01, 0x93, 0xF5, 0x82, 0x88, 0x83, 0xE4, 0x73, 0x74, 0x02, 0x93, 0x68, 0x60,
        0xEF, 0xA3, 0xA3, 0xA3, 0x80, 0xDF};
    private static final int[] ICASE_BODY = {
        0xD0, 0x83, 0xD0, 0x82, 0xF8, 0xE4, 0x93, 0x70, 0x12, 0x74, 0x01, 0x93, 0x70, 0x0D, 0xA3, 0xA3,
        0x93, 0xF8, 0x74, 0x01, 0x93, 0xF5, 0x82, 0x88, 0x83, 0xE4, 0x73, 0x74, 0x02, 0x93, 0xB5, 0xF0,
        0x06, 0x74, 0x03, 0x93, 0x68, 0x60, 0xE9, 0xA3, 0xA3, 0xA3, 0xA3, 0x80, 0xD8};

    /** The p-code a call of a case helper reads as: a jump on the value, whose targets the override lists. */
    private static final String CCASE_FIXUP = "keil_ccase";
    private static final String ICASE_FIXUP = "keil_icase";

    private record CaseHelper(String name, String fixup, int[] body, int entrySize, String value) {}

    private static final CaseHelper[] CASE_HELPERS = {
        new CaseHelper("?C?CCASE", CCASE_FIXUP, CCASE_BODY, 3, "A"),
        new CaseHelper("?C?ICASE", ICASE_FIXUP, ICASE_BODY, 4, "B:A")};

    /**
     * Every call of a Keil case helper read as the switch it is: the table
     * after the call made a byte array, the call a call that does not
     * return, with a COMPUTED_JUMP reference to each target and a jump-table
     * override in the function around it, the targets decoded in the
     * caller's bank, and each target's values in a `pre` comment where it
     * has none. For a program after its analysis: creation runs it as the
     * pass's `post` step, `ec/reapply` on a project made before. What a
     * stock analysis decoded from a table's bytes is cleared first, and a
     * function it began there is removed when nobody named it. A second
     * run changes nothing.
     */
    public static JsonObject keilCases(ghidra.program.model.listing.Program program,
                                       ghidra.util.task.TaskMonitor monitor) throws Exception {
        JsonObject answer = keilCaseSites(program, monitor);
        JsonObject inline = keilInlineOperands(program, monitor);
        for (String key : inline.keySet()) answer.add(key, inline.get(key));
        return answer;
    }

    private static JsonObject keilCaseSites(ghidra.program.model.listing.Program program,
                                            ghidra.util.task.TaskMonitor monitor) throws Exception {
        var listing = program.getListing();
        var functions = program.getFunctionManager();
        var references = program.getReferenceManager();
        AddressSpace codeSpace = program.getAddressFactory().getAddressSpace("CODE");
        MemoryBlock common = program.getMemory().getBlock(codeSpace.getAddress(0));
        JsonObject answer = new JsonObject();
        JsonArray helpersFound = new JsonArray(), sitesFound = new JsonArray(), refused = new JsonArray(),
            removed = new JsonArray(), kept = new JsonArray(), conflicts = new JsonArray(), displaced = new JsonArray();
        if (common == null) {
            answer.addProperty("keil_cases", "no block at CODE 0");
            return answer;
        }
        byte[] commonBytes = new byte[(int) common.getSize()];
        common.getBytes(common.getStart(), commonBytes);

        // The helpers, by their bodies.
        Map<Long, CaseHelper> helpers = new TreeMap<>();
        for (CaseHelper helper : CASE_HELPERS) {
            for (int a = 0; a + helper.body().length <= commonBytes.length; a++) {
                if (matches(commonBytes, a, helper.body())) helpers.put(common.getStart().getOffset() + a, helper);
            }
        }
        if (helpers.isEmpty()) {
            answer.addProperty("keil_cases", "no Keil case helper in the common code");
            return answer;
        }
        StringBuilder fixups = new StringBuilder();
        for (CaseHelper helper : CASE_HELPERS) {
            if (!helpers.containsValue(helper)) continue;
            // The value the helper searches for: A, or B:A for ?C?ICASE.
            String body = helper.entrySize() == 3 ? "PC = zext(ACC);" : "PC = (zext(B) << 8) | zext(ACC);";
            String xml = "<callfixup name=\"" + helper.fixup() + "\"><pcode><body><![CDATA[\n  " + body
                + "\n  goto [PC];\n]]></body></pcode></callfixup>";
            if (program.getCompilerSpec().getPcodeInjectLibrary().getPayload(
                    ghidra.program.model.lang.InjectPayload.CALLFIXUP_TYPE, helper.fixup()) == null) {
                new ghidra.program.database.SpecExtension(program).addReplaceCompilerSpecExtension(xml, monitor);
                fixups.append(fixups.length() == 0 ? "" : ", ").append(helper.fixup());
            }
        }
        for (Map.Entry<Long, CaseHelper> each : helpers.entrySet()) {
            CaseHelper helper = each.getValue();
            Address entry = codeSpace.getAddress(each.getKey());
            if (listing.getInstructionAt(entry) == null) {
                new DisassembleCommand(new AddressSet(entry), null, true).applyTo(program, monitor);
            }
            Function function = functions.getFunctionAt(entry);
            if (function == null) {
                function = new ghidra.app.cmd.function.CreateFunctionCmd(entry).applyTo(program, monitor)
                    ? functions.getFunctionAt(entry) : null;
            }
            if (function == null) {
                refused.add(String.format("no function at the helper 0x%X", each.getKey()));
                continue;
            }
            if (function.getSymbol().getSource() == SourceType.DEFAULT) function.setName(helper.name(), SourceType.IMPORTED);
            if (function.getComment() == null) {
                function.setComment(String.format("Keil C51's case helper for a switch on %s: the table after the call "
                    + "holds {target, value} pairs and ends in {0, default target}; it jumps to the target of the "
                    + "value, or to the default, and never returns to the call. A call of it reads as a switch.",
                    helper.value().equals("A") ? "an 8-bit value in A" : "a 16-bit value in B:A"));
            }
            function.setCallFixup(helper.fixup());
            helpersFound.add(String.format("%s at 0x%X", helper.name(), each.getKey()));
        }

        // The calls, in the common code and every bank: an LCALL the
        // analysis decoded, or an undecoded one in a stretch no instruction holds.
        java.util.Set<Function> around = new java.util.LinkedHashSet<>();
        for (MemoryBlock block : program.getMemory().getBlocks()) {
            if (!block.isExecute() || !block.isInitialized()) continue;
            byte[] bytes = new byte[(int) block.getSize()];
            block.getBytes(block.getStart(), bytes);
            AddressSpace space = block.getStart().getAddressSpace();
            for (int i = 0; i + 3 <= bytes.length; i++) {
                if ((bytes[i] & 0xFF) != 0x12) continue;
                long callee = ((bytes[i + 1] & 0xFF) << 8) | (bytes[i + 2] & 0xFF);
                CaseHelper helper = helpers.get(callee);
                if (helper == null) continue;
                Address call = block.getStart().add(i);
                var instruction = listing.getInstructionAt(call);
                if (instruction == null) {
                    // Only a call the analysis reached is read; a match in
                    // bytes it never decoded may be data.
                    continue;
                }
                // The table.
                List<long[]> cases = new ArrayList<>(); // {target, value}
                long fallback = -1;
                int at = i + 3;
                while (at + 3 < bytes.length && cases.size() <= 256) {
                    int hi = bytes[at] & 0xFF, lo = bytes[at + 1] & 0xFF;
                    if (hi == 0 && lo == 0) {
                        fallback = ((bytes[at + 2] & 0xFF) << 8) | (bytes[at + 3] & 0xFF);
                        at += 4;
                        break;
                    }
                    if (at + helper.entrySize() > bytes.length) break;
                    long value = helper.entrySize() == 3 ? bytes[at + 2] & 0xFF
                        : ((bytes[at + 2] & 0xFF) << 8) | (bytes[at + 3] & 0xFF);
                    cases.add(new long[] {(hi << 8) | lo, value});
                    at += helper.entrySize();
                }
                Address tableStart = call.add(3), tableEnd = block.getStart().add(at);
                java.util.TreeMap<Long, List<String>> targets = new java.util.TreeMap<>();
                for (long[] each : cases) {
                    targets.computeIfAbsent(each[0], k -> new ArrayList<>())
                        .add(String.format(helper.entrySize() == 3 ? "0x%02X" : "0x%04X", each[1]));
                }
                if (fallback >= 0) targets.computeIfAbsent(fallback, k -> new ArrayList<>()).add("default");
                boolean inBlock = fallback >= 0 && !cases.isEmpty();
                for (long target : targets.keySet()) {
                    Address to = space.getAddress(target);
                    inBlock &= block.contains(to) && (to.compareTo(tableStart) < 0 || to.compareTo(tableEnd) >= 0);
                }
                if (!inBlock) {
                    refused.add(String.format("0x%X: no %s table after the call", ExportCode.addressMap.linear(call), helper.name()));
                    continue;
                }
                JsonObject site = new JsonObject();
                site.addProperty("call", ExportCode.addressMap.linear(call));
                site.addProperty("helper", helper.name());
                site.addProperty("cases", cases.size());

                // What the analysis decoded from the table: its instructions,
                // and those that go on from them past it, misaligned, up to
                // the first that starts at the table's end or at a target.
                java.util.Set<Address> starts = new java.util.HashSet<>();
                for (long target : targets.keySet()) starts.add(space.getAddress(target));
                Address clearEnd = tableEnd;
                var unit = listing.getInstructionContaining(tableStart);
                Address cursor = unit != null ? unit.getAddress() : tableStart;
                while (true) {
                    var garbage = listing.getInstructionContaining(cursor);
                    if (garbage == null) break;
                    Address start = garbage.getAddress();
                    if (start.compareTo(tableEnd) >= 0 && (start.equals(tableEnd) || starts.contains(start))) break;
                    if (start.compareTo(tableEnd) >= 0 && garbage.getFallFrom() == null) break;
                    if (garbage.getMaxAddress().compareTo(clearEnd) >= 0) clearEnd = garbage.getMaxAddress().next();
                    if (garbage.getFallThrough() == null || garbage.getMaxAddress().next() == null) break;
                    cursor = garbage.getMaxAddress().next();
                }
                // A function the analysis began in what is cleared: removed
                // when nobody named it, kept and reported when a review did.
                AddressSet cleared = new AddressSet(tableStart, clearEnd.previous());
                if (!clearEnd.equals(tableEnd)) {
                    site.addProperty("cleared_past_table", ExportCode.addressMap.linear(clearEnd) - ExportCode.addressMap.linear(tableEnd));
                }
                for (Function inside : functions.getFunctions(cleared, true)) {
                    if (inside.getSymbol().getSource() == SourceType.DEFAULT) {
                        removed.add(ExportCode.addressMap.linear(inside.getEntryPoint()));
                        functions.removeFunction(inside.getEntryPoint());
                    } else {
                        kept.add(ExportCode.addressMap.linear(inside.getEntryPoint()));
                    }
                }
                listing.clearCodeUnits(tableStart, clearEnd.previous(), false);
                DataUtilities.createData(program, tableStart,
                    new ArrayDataType(ByteDataType.dataType, (int) tableEnd.subtract(tableStart), 1), -1,
                    DataUtilities.ClearDataMode.CLEAR_ALL_UNDEFINED_CONFLICT_DATA);
                if (!clearEnd.equals(tableEnd) && listing.getInstructionAt(tableEnd) == null) {
                    new DisassembleCommand(new AddressSet(tableEnd), null, true).applyTo(program, monitor);
                }
                if (program.getSymbolTable().getPrimarySymbol(tableStart) == null
                    || program.getSymbolTable().getPrimarySymbol(tableStart).getSource() == SourceType.DEFAULT) {
                    program.getSymbolTable().createLabel(tableStart,
                        String.format("CaseTable_%X", ExportCode.addressMap.linear(call)), SourceType.ANALYSIS);
                }
                listing.setComment(tableStart, CommentType.EOL, String.format("%s table: %d cases and a default",
                    helper.name(), cases.size()));

                // The call: no return to it, a jump to each target.
                instruction = listing.getInstructionAt(call);
                if (instruction.getFlowOverride() != FlowOverride.CALL_RETURN) instruction.setFlowOverride(FlowOverride.CALL_RETURN);
                ArrayList<Address> destinations = new ArrayList<>();
                for (Map.Entry<Long, List<String>> target : targets.entrySet()) {
                    Address to = space.getAddress(target.getKey());
                    destinations.add(to);
                    references.addMemoryReference(call, to, RefType.COMPUTED_JUMP, SourceType.ANALYSIS, Reference.MNEMONIC);
                    if (listing.getInstructionAt(to) == null && !decodeTarget(program, to, monitor, displaced)) {
                        conflicts.add(ExportCode.addressMap.linear(to));
                    }
                    String note = (target.getValue().size() == 1 && target.getValue().get(0).equals("default")
                        ? "default" : "case " + String.join(", ", target.getValue()))
                        + String.format(" (%s at 0x%X)", helper.name(), ExportCode.addressMap.linear(call));
                    String before = listing.getComment(CommentType.PRE, to);
                    if (before == null || before.isBlank()) listing.setComment(to, CommentType.PRE, note);
                }
                site.addProperty("targets", destinations.size());
                Function function = functions.getFunctionContaining(call);
                if (function != null) {
                    ghidra.app.cmd.function.CreateFunctionCmd.fixupFunctionBody(program, listing.getInstructionAt(function.getEntryPoint()), monitor);
                    new ghidra.program.model.pcode.JumpTable(call, destinations, true, 0).writeOverride(function);
                    around.add(function);
                    site.addProperty("function", ExportCode.addressMap.linear(function.getEntryPoint()));
                }
                sitesFound.add(site);
            }
        }

        // The callees of the code decoded now that have no function yet.
        int callees = 0;
        for (Function function : around) {
            for (var instruction : listing.getInstructions(function.getBody(), true)) {
                if (!instruction.getFlowType().isCall()) continue;
                for (Reference reference : instruction.getReferencesFrom()) {
                    // A call's own target, never a case of a helper's call.
                    if (!reference.getReferenceType().isCall()) continue;
                    Address to = reference.getToAddress();
                    if (functions.getFunctionAt(to) != null || function.getBody().contains(to)) continue;
                    if (listing.getInstructionAt(to) == null) {
                        new DisassembleCommand(new AddressSet(to), null, true).applyTo(program, monitor);
                    }
                    if (listing.getInstructionAt(to) != null
                        && new ghidra.app.cmd.function.CreateFunctionCmd(to).applyTo(program, monitor)) callees++;
                }
            }
            ghidra.app.cmd.function.CreateFunctionCmd.fixupFunctionBody(program, listing.getInstructionAt(function.getEntryPoint()), monitor);
        }
        answer.add("keil_case_helpers", helpersFound);
        if (fixups.length() > 0) answer.addProperty("keil_case_fixups_added", fixups.toString());
        answer.add("keil_case_sites", sitesFound);
        if (!refused.isEmpty()) answer.add("keil_case_refused", refused);
        if (!removed.isEmpty()) answer.add("keil_case_functions_removed", removed);
        if (!kept.isEmpty()) answer.add("keil_case_functions_kept", kept);
        if (!displaced.isEmpty()) answer.add("keil_case_cleared_for_targets", displaced);
        if (!conflicts.isEmpty()) answer.add("keil_case_targets_not_decoded", conflicts);
        answer.addProperty("keil_case_callees_made", callees);
        return answer;
    }

    // Keil helpers whose operand follows the call in the code: the helper
    // pops the return address into DPTR, reads its bytes with a reader
    // (CLR A; MOVC A,@A+DPTR; INC DPTR), and returns past them with
    // CLR A; JMP @A+DPTR. ?C?LSTKXDATA stores the 4-byte constant after the
    // call at XDATA[DPTR]. Ghidra decodes the operand as instructions, and
    // the analysis, finding no RET in the helper, ends the caller at the call.

    /**
     * Every call of a Keil helper that takes its operand inline: the operand
     * bytes made a byte array with the value in an end-of-line comment, the
     * call's fall-through set past them, the code there decoded, the helper
     * a function that returns. A function the analysis began right after the
     * operand — the caller's own second half — is removed when nobody named
     * it, so the caller's body runs on; one a review named is kept and listed
     * in `keil_inline_split_kept`, for `ghidra_function_merge`. A second run
     * changes nothing.
     */
    public static JsonObject keilInlineOperands(ghidra.program.model.listing.Program program,
                                                ghidra.util.task.TaskMonitor monitor) throws Exception {
        var listing = program.getListing();
        var functions = program.getFunctionManager();
        AddressSpace codeSpace = program.getAddressFactory().getAddressSpace("CODE");
        MemoryBlock common = program.getMemory().getBlock(codeSpace.getAddress(0));
        JsonObject answer = new JsonObject();
        if (common == null) return answer;
        byte[] commonBytes = new byte[(int) common.getSize()];
        common.getBytes(common.getStart(), commonBytes);
        long base = common.getStart().getOffset();

        // The call targets that are such helpers, and how many bytes each reads.
        Map<Long, Integer> helpers = new TreeMap<>();
        Map<Long, Boolean> stores = new TreeMap<>();
        java.util.function.LongFunction<Integer> inlineCount = target -> {
            int t = (int) (target - base);
            for (int p = t; p <= t + 8 && p + 4 <= commonBytes.length; p++) {
                if (!matches(commonBytes, p, new int[] {0xD0, 0x83, 0xD0, 0x82})) continue;
                int at = p + 4, count = 0;
                while (at + 3 <= commonBytes.length && (commonBytes[at] & 0xFF) == 0x12) {
                    int reader = (((commonBytes[at + 1] & 0xFF) << 8) | (commonBytes[at + 2] & 0xFF)) - (int) base;
                    if (reader < 0 || reader + 3 > commonBytes.length
                        || !matches(commonBytes, reader, new int[] {0xE4, 0x93, 0xA3})) break;
                    count++;
                    at += 3;
                }
                return count > 0 && at + 2 <= commonBytes.length && matches(commonBytes, at, new int[] {0xE4, 0x73})
                    ? count : 0;
            }
            return 0;
        };
        JsonArray helpersFound = new JsonArray(), removed = new JsonArray(), kept = new JsonArray(),
            notDecoded = new JsonArray(), displaced = new JsonArray();
        int sites = 0, done = 0;
        java.util.Set<Address> callers = new java.util.LinkedHashSet<>();
        for (MemoryBlock block : program.getMemory().getBlocks()) {
            if (!block.isExecute() || !block.isInitialized()) continue;
            byte[] bytes = new byte[(int) block.getSize()];
            block.getBytes(block.getStart(), bytes);
            for (int i = 0; i + 3 <= bytes.length; i++) {
                if ((bytes[i] & 0xFF) != 0x12) continue;
                long callee = ((bytes[i + 1] & 0xFF) << 8) | (bytes[i + 2] & 0xFF);
                if (callee < base || callee >= base + commonBytes.length) continue;
                Integer count = helpers.get(callee);
                if (count == null) {
                    count = inlineCount.apply(callee);
                    helpers.put(callee, count);
                    if (count > 0) {
                        Address entry = codeSpace.getAddress(callee);
                        if (listing.getInstructionAt(entry) == null) {
                            new DisassembleCommand(new AddressSet(entry), null, true).applyTo(program, monitor);
                        }
                        Function helper = functions.getFunctionAt(entry);
                        if (helper == null && new ghidra.app.cmd.function.CreateFunctionCmd(entry).applyTo(program, monitor)) {
                            helper = functions.getFunctionAt(entry);
                        }
                        // The reader writes what it reads to XDATA: MOVX @DPTR,A.
                        boolean store = false;
                        for (int p = (int) (callee - base); p < (int) (callee - base) + 48 && p < commonBytes.length; p++) {
                            if (matches(commonBytes, p, new int[] {0xE4, 0x93, 0xA3})) {
                                for (int q = p; q < p + 24 && q < commonBytes.length; q++) store |= (commonBytes[q] & 0xFF) == 0xF0;
                                break;
                            }
                        }
                        stores.put(callee, store);
                        if (helper != null) {
                            if (helper.getSymbol().getSource() == SourceType.DEFAULT && store && count == 4) {
                                helper.setName("?C?LSTKXDATA", SourceType.IMPORTED);
                            }
                            if (helper.getComment() == null) {
                                helper.setComment(String.format("Keil C51 helper with its operand inline: the %d bytes after "
                                    + "the call are a constant it reads through the return address%s; it returns past them.",
                                    count, store ? " and stores at XDATA[DPTR] (high byte first)" : ""));
                            }
                            // No RET in its body: the analysis would end every caller at the call.
                            if (helper.hasNoReturn()) helper.setNoReturn(false);
                            helpersFound.add(String.format("%s at 0x%X (%d bytes)", helper.getName(), callee, count));
                        }
                    }
                }
                if (count == 0) continue;
                Address call = block.getStart().add(i);
                var instruction = listing.getInstructionAt(call);
                if (instruction == null || !instruction.getFlowType().isCall()) continue;
                if (i + 3 + count > bytes.length) continue;
                sites++;
                Address operand = call.add(3), next = call.add(3 + count);
                boolean already = next.equals(instruction.getFallThrough())
                    && listing.getDefinedDataAt(operand) != null && listing.getInstructionAt(next) != null;
                if (!already) {
                    // What the analysis decoded from the operand, and on from it misaligned.
                    Address clearEnd = next;
                    var unit = listing.getInstructionContaining(operand);
                    Address cursor = unit != null ? unit.getAddress() : operand;
                    while (true) {
                        var garbage = listing.getInstructionContaining(cursor);
                        if (garbage == null || garbage.getAddress().compareTo(next) >= 0) break;
                        if (garbage.getMaxAddress().compareTo(clearEnd) >= 0) clearEnd = garbage.getMaxAddress().next();
                        if (garbage.getFallThrough() == null || garbage.getMaxAddress().next() == null) break;
                        cursor = garbage.getMaxAddress().next();
                    }
                    AddressSet cleared = new AddressSet(operand, clearEnd.previous());
                    for (Function inside : functions.getFunctions(cleared, true)) {
                        if (inside.getSymbol().getSource() == SourceType.DEFAULT) {
                            removed.add(ExportCode.addressMap.linear(inside.getEntryPoint()));
                            functions.removeFunction(inside.getEntryPoint());
                        } else {
                            kept.add(ExportCode.addressMap.linear(inside.getEntryPoint()));
                        }
                    }
                    if (kept.size() > 0 && functions.getFunctionAt(operand) != null) continue;
                    listing.clearCodeUnits(operand, clearEnd.previous(), false);
                    DataUtilities.createData(program, operand, new ArrayDataType(ByteDataType.dataType, count, 1), -1,
                        DataUtilities.ClearDataMode.CLEAR_ALL_UNDEFINED_CONFLICT_DATA);
                    StringBuilder value = new StringBuilder("0x");
                    for (int k = 0; k < count; k++) value.append(String.format("%02X", bytes[i + 3 + k] & 0xFF));
                    if (listing.getComment(CommentType.EOL, operand) == null) {
                        listing.setComment(operand, CommentType.EOL, String.format("operand of the call at 0x%X: %s%s",
                            ExportCode.addressMap.linear(call), value, stores.get(callee) ? ", stored at XDATA[DPTR]" : ""));
                    }
                    instruction.setFallThrough(next);
                    if (listing.getInstructionAt(next) == null && !decodeTarget(program, next, monitor, displaced)) {
                        notDecoded.add(ExportCode.addressMap.linear(next));
                    }
                    done++;
                }
                // The caller's second half, made a function of its own.
                Function caller = functions.getFunctionContaining(call);
                Function half = functions.getFunctionAt(next);
                if (half != null && half != caller) {
                    boolean calledElsewhere = false;
                    for (Reference reference : program.getReferenceManager().getReferencesTo(next)) {
                        if (reference.getReferenceType().isFallthrough() || reference.getFromAddress().equals(call)) continue;
                        calledElsewhere |= reference.getReferenceType().isCall() || reference.getReferenceType().isJump();
                    }
                    if (calledElsewhere) {
                        // A function others call or jump to is one in its own right.
                    } else if (half.getSymbol().getSource() == SourceType.DEFAULT) {
                        removed.add(ExportCode.addressMap.linear(next));
                        functions.removeFunction(next);
                    } else {
                        JsonObject split = new JsonObject();
                        split.addProperty("function", ExportCode.addressMap.linear(next));
                        split.addProperty("name", half.getName());
                        if (caller != null) split.addProperty("into", ExportCode.addressMap.linear(caller.getEntryPoint()));
                        kept.add(split);
                    }
                }
                if (caller != null) {
                    ghidra.app.cmd.function.CreateFunctionCmd.fixupFunctionBody(program,
                        listing.getInstructionAt(caller.getEntryPoint()), monitor);
                    callers.add(caller.getEntryPoint());
                }
            }
        }
        if (helpersFound.isEmpty()) return answer;

        // The code the helper's old no-return cut off: a branch of the
        // callers' code to bytes nobody decoded (issue 9e6a5ea3). Decoded,
        // and the bodies grown, until no branch is left pointing at nothing.
        int decoded = 0;
        for (int round = 0; round < 64; round++) {
            boolean more = false;
            for (Address entry : callers) {
                Function caller = functions.getFunctionAt(entry);
                if (caller == null) continue;
                for (Address to : undecodedTargets(program, caller)) {
                    if (decodeTarget(program, to, monitor, displaced)) {
                        decoded++;
                        more = true;
                    } else if (!notDecoded.contains(new com.google.gson.JsonPrimitive(ExportCode.addressMap.linear(to)))) {
                        notDecoded.add(ExportCode.addressMap.linear(to));
                    }
                }
                ghidra.app.cmd.function.CreateFunctionCmd.fixupFunctionBody(program,
                    listing.getInstructionAt(entry), monitor);
            }
            if (!more) break;
        }
        if (decoded > 0) answer.addProperty("keil_inline_branches_decoded", decoded);
        answer.add("keil_inline_helpers", helpersFound);
        answer.addProperty("keil_inline_sites", sites);
        answer.addProperty("keil_inline_sites_changed", done);
        if (!removed.isEmpty()) answer.add("keil_inline_functions_removed", removed);
        if (!kept.isEmpty()) answer.add("keil_inline_split_kept", kept);
        if (!displaced.isEmpty()) answer.add("keil_inline_cleared", displaced);
        if (!notDecoded.isEmpty()) answer.add("keil_inline_not_decoded", notDecoded);
        return answer;
    }

    /** The places a function's own jumps and fall-throughs lead to that hold no instruction, in code. */
    static java.util.List<Address> undecodedTargets(ghidra.program.model.listing.Program program, Function function) {
        var listing = program.getListing();
        java.util.List<Address> targets = new ArrayList<>();
        for (var instruction : listing.getInstructions(function.getBody(), true)) {
            java.util.List<Address> flows = new ArrayList<>(java.util.Arrays.asList(instruction.getFlows()));
            if (instruction.getFallThrough() != null) flows.add(instruction.getFallThrough());
            if (instruction.getFlowType().isCall()) flows.removeIf(to -> !to.equals(instruction.getFallThrough()));
            for (Address to : flows) {
                MemoryBlock block = program.getMemory().getBlock(to);
                if (block == null || !block.isExecute() || !block.isInitialized()) continue;
                // Only bytes nothing decoded: a branch into an instruction is
                // not this pass's to settle.
                if (listing.getInstructionContaining(to) != null || targets.contains(to)) continue;
                var held = listing.getDefinedDataContaining(to);
                if (held != null) continue;
                targets.add(to);
            }
        }
        return targets;
    }

    /**
     * Decodes a case target, which is code. What the analysis decoded there
     * from a byte off the true boundary — data over its first byte, an
     * instruction its flow runs into — goes: Ghidra's "conflicting
     * instruction" bookmark names each one, and the decoding is tried again,
     * up to 32 times. An instruction at a function's entry a review named
     * stays, and the target stays undecoded.
     */
    private static boolean decodeTarget(ghidra.program.model.listing.Program program, Address to,
                                        ghidra.util.task.TaskMonitor monitor, JsonArray displaced) throws Exception {
        var listing = program.getListing();
        var bookmarks = program.getBookmarkManager();
        var holder = listing.getCodeUnitContaining(to);
        if (holder != null && !(holder instanceof ghidra.program.model.listing.Data data && !data.isDefined())) {
            if (!clearable(program, holder.getAddress())) return false;
            displaced.add(String.format("0x%X", ExportCode.addressMap.linear(holder.getAddress())));
            listing.clearCodeUnits(holder.getAddress(), holder.getMaxAddress(), false);
        }
        java.util.regex.Pattern conflict = java.util.regex.Pattern.compile("conflicting instruction at (\\S+)");
        for (int attempt = 0; attempt < 32; attempt++) {
            java.util.Set<Long> before = new java.util.HashSet<>();
            bookmarks.getBookmarksIterator(ghidra.program.model.listing.BookmarkType.ERROR)
                .forEachRemaining(mark -> before.add(mark.getId()));
            new DisassembleCommand(new AddressSet(to), null, true).applyTo(program, monitor);
            Address blocking = null;
            List<ghidra.program.model.listing.Bookmark> made = new ArrayList<>();
            var marks = bookmarks.getBookmarksIterator(ghidra.program.model.listing.BookmarkType.ERROR);
            while (marks.hasNext()) {
                var mark = marks.next();
                if (before.contains(mark.getId())) continue;
                made.add(mark);
                var found = conflict.matcher(mark.getComment());
                if (blocking == null && found.find()) blocking = program.getAddressFactory().getAddress(found.group(1));
            }
            if (blocking == null) return listing.getInstructionAt(to) != null;
            var garbage = listing.getInstructionAt(blocking);
            if (garbage == null || !clearable(program, blocking)) return listing.getInstructionAt(to) != null;
            for (var mark : made) bookmarks.removeBookmark(mark);
            displaced.add(String.format("0x%X", ExportCode.addressMap.linear(blocking)));
            listing.clearCodeUnits(blocking, garbage.getMaxAddress(), false);
        }
        return listing.getInstructionAt(to) != null;
    }

    /** What the analysis decoded at an address may go: no function a review named starts there. */
    private static boolean clearable(ghidra.program.model.listing.Program program, Address at) throws Exception {
        Function function = program.getFunctionManager().getFunctionAt(at);
        if (function == null) return true;
        if (function.getSymbol().getSource() != SourceType.DEFAULT) return false;
        program.getFunctionManager().removeFunction(at);
        return true;
    }

    private static boolean matches(byte[] bytes, int at, int[] pattern) {
        for (int k = 0; k < pattern.length; k++) if ((bytes[at + k] & 0xFF) != pattern[k]) return false;
        return true;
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
