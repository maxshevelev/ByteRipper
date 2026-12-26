import com.google.gson.JsonObject;
import ghidra.app.cmd.disassemble.DisassembleCommand;
import ghidra.app.cmd.function.CreateFunctionCmd;
import ghidra.program.model.address.Address;
import ghidra.program.model.listing.Function;
import ghidra.util.task.TaskMonitor;

import java.io.File;
import java.util.ArrayList;
import java.util.List;

/**
 * Signatures, data and equates in 32-bit code (`Design/TOOL_CONTRACTS.md` §18),
 * where a parameter is on the stack unless it is placed by hand and EFIAPI is
 * `__cdecl`: what a call does not say stays, what it clears is told, and a
 * refusal changes nothing.
 */
final class Ia32Cases {
    private Ia32Cases() { }

    /** Without EDK2's types there are none: the signatures name them. */
    static Bench all(File types) throws Exception {
        byte[] bytes = new byte[0x1000];
        WriterCases.put(bytes, 0x00, 0x31, 0xC0, 0xC3);                                    // xor eax,eax; ret
        // push ebp; mov ebp,esp; sub esp,8; mov eax,[ebp+8]; mov [ebp-4],eax; lea ecx,[ebp-4]; push ecx;
        // call 0x1000; add esp,4; mov eax,[ebp-4]; leave; ret
        WriterCases.put(bytes, 0x10, 0x55, 0x8B, 0xEC, 0x83, 0xEC, 0x08, 0x8B, 0x45, 0x08, 0x89, 0x45, 0xFC, 0x8D, 0x4D, 0xFC, 0x51,
            0xE8, 0xDB, 0xFF, 0xFF, 0xFF, 0x83, 0xC4, 0x04, 0x8B, 0x45, 0xFC, 0xC9, 0xC3);
        WriterCases.put(bytes, 0x40, 0xB8, 0x34, 0x12, 0, 0, 0xB9, 0x78, 0x56, 0, 0, 0xC3); // mov eax,0x1234; mov ecx,0x5678; ret
        Bench bench = new Bench("x86:LE:32:default", 0x1000, bytes, types);
        if (types == null) return bench;
        int transaction = bench.program.startTransaction("functions");
        for (long entry : new long[] {0x1000, 0x1010, 0x1040}) {
            Bench.check(new DisassembleCommand(at(bench, entry), null, true).applyTo(bench.program, TaskMonitor.DUMMY)
                && new CreateFunctionCmd(at(bench, entry)).applyTo(bench.program, TaskMonitor.DUMMY), Long.toHexString(entry));
        }
        bench.program.endTransaction(transaction, true);
        bench.program.clearUndo();
        signatures(bench);
        data(bench);
        texts(bench);
        return bench;
    }

    private static void signatures(Bench bench) {
        bench.test("Ia32 a signature's answer holds the prototype before and after", b -> {
            sign(b, "UINT32 __cdecl First(UINT32 One)", "");
            JsonObject answer = sign(b, "VOID * __cdecl Second(UINT32 One, UINT16 Two)", "");
            JsonObject before = answer.getAsJsonObject("before"), after = answer.getAsJsonObject("after");
            Bench.same(Bench.text(before, "name") + " " + Bench.text(after, "name"), "First Second");
            Bench.same(places(before).size() + " " + places(after).size(), "1 2");
            Bench.same(Bench.text(after, "return_type"), "void *");
            Bench.same(before.keySet(), after.keySet());
        });
        bench.test("Ia32 the same signature again writes nothing", b -> {
            String text = "EFI_STATUS EFIAPI Same(IN CONST EFI_PEI_SERVICES **PeiServices, UINT64 Wide, UINT8 Last)";
            sign(b, text, "");
            String before = state(b);
            Bench.check(sign(b, text, "").get("unchanged").getAsBoolean(), text);
            Bench.same(state(b), before);
        });
        bench.test("Ia32 what a signature's call does not say stays", b -> {
            sign(b, "UINT32 __fastcall Kept(UINT32 One)", "'unaffected': ['edx'], 'no_return': true");
            JsonObject after = sign(b, "UINT32 Kept(UINT32 Renamed)", "").getAsJsonObject("after");
            Bench.same(Bench.text(after, "calling_convention"), "__fastcall_keeps_EDX");
            Bench.same(after.get("unaffected"), "[\"EDX\"]");
            Bench.same(after.get("no_return"), "true");
            // Another convention said: the registers kept were not said, so they stay.
            after = sign(b, "UINT32 EFIAPI Kept(UINT32 Renamed)", "'no_return': false").getAsJsonObject("after");
            Bench.same(Bench.text(after, "calling_convention"), "__cdecl_keeps_EDX");
            Bench.same(after.get("no_return"), "false");
        });
        bench.test("Ia32 places given by hand stay while the shape does", b -> {
            Bench.same(places(sign(b, "UINT32 Placed(UINT32 One, UINT32 Two)", "'storage': ['ECX:4', 'Stack[0x4]:4']").getAsJsonObject("after")),
                "[ECX:4, Stack[0x4]:4]");
            JsonObject same = sign(b, "VOID * Placed(VOID *Pointer, UINT32 Count)", "");
            Bench.same(places(same.getAsJsonObject("after")), "[ECX:4, Stack[0x4]:4]");
            Bench.check(!same.has("storage_reset"), same);
            JsonObject shaped = sign(b, "VOID * Placed(VOID *Pointer, UINT32 Count, UINT32 More)", "");
            Bench.same(places(shaped.getAsJsonObject("after")), "[Stack[0x4]:4, Stack[0x8]:4, Stack[0xc]:4]");
            Bench.same(shaped.get("storage_reset"), "[\"parameters\"]");
            Bench.has(Bench.text(sign(b, "VOID * __stdcall Placed(VOID *Pointer, UINT32 Count)", "'storage': ['EDX:4', 'ECX:4']"),
                "convention_dropped"), "__stdcall");
            // The result alone by hand: the parameters are still the rule's.
            JsonObject result = sign(b, "UINT32 Placed(UINT32 One)", "'return_storage': 'EDX:4'").getAsJsonObject("after");
            Bench.same(Bench.text(result, "return_storage"), "EDX:4");
            Bench.same(places(result), "[Stack[0x4]:4]");
            Bench.same(Bench.text(sign(b, "UINT32 Placed(UINT32 One, UINT32 Two)", "").getAsJsonObject("after"), "return_storage"), "EDX:4");
        });
        bench.test("Ia32 each refusal of a signature has its code and changes nothing", b -> {
            sign(b, "UINT32 __cdecl Refused(UINT32 One)", "");
            String two = "UINT32 Refused(UINT32 One, UINT32 Two)";
            for (String[] each : new String[][] {
                {two, "'storage': ['ECX:4']", "wrong_storage", "One, Two"}, {two, "'storage': ['ECX:4', 'DL:1']", "wrong_storage", "Two"},
                {two, "'storage': ['ECX:4', 'CX:2,DX:2']", "wrong_storage", "also that of One"},
                {two, "'storage': ['ECX:4', 'NOPE:4']", "wrong_storage", "NOPE"}, {two, "'return_storage': 'AL:1'", "wrong_storage", "the result"},
                {"UINT32 Refused(NoSuchType One)", "", "invalid", "NoSuchType"}, {"UINT32 Refused(UINT8 xdata *One)", "", "no_such_memory", "xdata"},
                {"UINT32", "", "invalid", "names no function"}}) {
                String before = state(b);
                Bench.has(b.refused(each[2], x -> sign(x, each[0], each[1])), each[3]);
                Bench.same(state(b), before);
            }
        });
        bench.test("Ia32 a parameter takes no name a local holds", b -> {
            b.write("/v1/rename/variable", ((Variables) b.get("variables"))::write,
                WriterCases.body("{'function': '0x1010', 'storage': 'Stack[-0x8]:4', 'name': 'HeldName'}"));
            Bench.has(b.refused("name_taken", x -> sign(x, "UINT32 Taken(UINT32 HeldName)", "")), "HeldName");
        });
        bench.test("Ia32 EFIAPI is __cdecl, and a function that purges nothing says no purge (4d07e597)", b -> {
            Bench.same(Bench.text(sign(b, "UINTN __stdcall Purged(UINTN Value)", "").getAsJsonObject("after"), "calling_convention"), "__stdcall");
            Bench.same(Bench.text(sign(b, "UINTN EFIAPI Purged(IN UINTN Value)", "").getAsJsonObject("after"), "calling_convention"), "__cdecl");
            Bench.same(function(b).getStackPurgeSize(), 0);
        });
    }

    private static void data(Bench bench) {
        bench.test("Ia32 a redecode keeps the equates of the instructions it decodes again", b -> {
            equate(b, "{'address': '0x1040', 'operand': 1, 'name': 'KEPT'}");
            Bench.same(equates(b, 0x1040), "[KEPT]");
            JsonObject answer = b.owner("/v1/redecode", "redecode", WriterCases.body("{'start': '0x1040', 'end': '0x1045'}"));
            Bench.check(!answer.has("marks_lost"), answer);
            Bench.same(equates(b, 0x1040), "[KEPT]");
        });
        bench.test("Ia32 an enum's member does not take over a plain equate of another value", b -> {
            equate(b, "{'address': '0x1040', 'operand': 1, 'name': 'PLAIN'}");
            Bench.has(b.refused(null, x -> equate(x, "{'address': '0x1045', 'operand': 1, 'name': 'PLAIN', 'enum': 'SOME'}")), "already stands for");
            Bench.same(equates(b, 0x1040), "[PLAIN]");
        });
        bench.test("Ia32 /v1/set/data refuses a function's entry and says what it clears", b -> {
            String name = function(b).getName();
            Bench.has(b.refused(null, x -> put(x, "{'address': '0x1010', 'name': 'Label'}")), "ghidra_rename");
            Bench.same(function(b).getName(), name);
            put(b, "{'address': '0x1800', 'type': 'UINT8[8]'}");
            JsonObject cleared = put(b, "{'address': '0x1802', 'type': 'UINT16'}").getAsJsonArray("data_cleared").get(0).getAsJsonObject();
            Bench.same(Bench.text(cleared, "address") + " " + Bench.text(cleared, "type"), "0x1800 UINT8[8]");
        });
        bench.test("Ia32 an empty type removes the datum around the address and leaves no byte defined (ed532d1b)", b -> {
            put(b, "{'address': '0x1800', 'type': 'UINT32'}");
            JsonObject answer = put(b, "{'address': '0x1801', 'type': ''}");
            Bench.same(Bench.text(answer.getAsJsonArray("data_cleared").get(0).getAsJsonObject(), "address"), "0x1800");
            Bench.check(!answer.has("type"), answer);
            for (int each = 0; each < 4; each++) Bench.check(!b.program.getListing().getDataAt(at(b, 0x1800 + each)).isDefined(), each);
        });
    }

    private static void texts(Bench bench) {
        bench.test("T3 an enum an equate made keeps its category and comment, and takes those of the C (0718ba54)", b -> {
            equate(b, "{'address': '0x1040', 'operand': 1, 'name': 'KIND_FIRST', 'enum': 'KIND', 'comment': 'kept from before'}");
            JsonObject answer = b.define("typedef enum _KIND {\n    KIND_FIRST = 0x1234,\n    KIND_NEXT = 0x1235, /* added beside the member */\n"
                + "    // on the line before\n    KIND_LAST = 0x1236\n} KIND;");
            Bench.same(Bench.text(answer, "path"), "/ByteRipper/KIND");
            Bench.same(Bench.number(answer, "comments_from_c"), 2);
            Bench.check(!answer.has("comments_not_placed"), answer);
            for (String each : new String[] {"added beside the member", "on the line before", "kept from before"}) Bench.has(Bench.text(answer, "c"), each);
        });
        bench.test("T4 the C a type is printed as is sent back unchanged: an offset's mark is no comment (2e20705f)", b -> {
            b.define("typedef struct _RECORD {\n    UINT32 Signature; /* the record's tag */\n    UINT32 Size;\n"
                + "    // what follows the header\n    UINT16 Count;\n} RECORD;");
            String before = comments(b), printed = b.c("RECORD");
            Bench.same(before, "[the record's tag, , what follows the header]");
            Bench.has(printed, "/* 0x04 */");
            Bench.check(!b.define(printed).has("comments_not_placed"), printed);
            Bench.same(comments(b), before);
        });
    }

    private static String comments(Bench b) throws Exception {
        List<String> all = new ArrayList<>();
        for (var each : b.held("RECORD").getAsJsonArray("fields")) all.add(Bench.text(each.getAsJsonObject(), "comment"));
        return all.toString();
    }

    /** The function at 0x1010, signed. */
    private static JsonObject sign(Bench b, String signature, String more) throws Exception {
        return b.write("/v1/set/signature", ((Signatures) b.get("signatures"))::write,
            WriterCases.body("{'address': '0x1010', 'signature': '" + signature + "'" + (more.isEmpty() ? "" : ", " + more) + "}"));
    }

    private static List<String> places(JsonObject prototype) {
        List<String> all = new ArrayList<>();
        for (var each : prototype.getAsJsonArray("parameters")) all.add(Bench.text(each.getAsJsonObject(), "storage"));
        return all;
    }

    private static Function function(Bench b) { return b.program.getFunctionManager().getFunctionAt(at(b, 0x1010)); }

    private static String state(Bench b) throws Exception {
        return b.writes() + " " + function(b).getPrototypeString(true, true) + " " + List.of(function(b).getParameters());
    }

    private static JsonObject equate(Bench b, String body) throws Exception {
        return b.owner("/v1/set/equate", "setEquate", WriterCases.body(body));
    }

    private static JsonObject put(Bench b, String body) throws Exception {
        return b.owner("/v1/set/data", "setData", WriterCases.body(body));
    }

    private static String equates(Bench b, long address) {
        List<String> all = new ArrayList<>();
        for (var each : b.program.getEquateTable().getEquates(at(b, address))) all.add(each.getDisplayName());
        return all.toString();
    }

    private static Address at(Bench b, long offset) {
        return b.program.getAddressFactory().getDefaultAddressSpace().getAddress(offset);
    }
}
