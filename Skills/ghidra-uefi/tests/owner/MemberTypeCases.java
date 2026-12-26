import com.google.gson.JsonObject;
import ghidra.app.cmd.disassemble.DisassembleCommand;
import ghidra.app.cmd.function.CreateFunctionCmd;
import ghidra.program.model.address.Address;
import ghidra.util.task.TaskMonitor;

import java.io.File;
import java.util.Map;

/**
 * `ghidra_type` (`Design/TOOL_CONTRACTS.md` §16) with a structure's function
 * members, spelled as EDK2 spells them, and an enum's width and values where
 * an instruction holds them. Each case is an issue a review reported.
 */
final class MemberTypeCases {
    private MemberTypeCases() { }

    /** Without EDK2's types there are none: every text here names one. */
    static Bench x64(File types) throws Exception {
        byte[] bytes = new byte[0x1000];
        WriterCases.put(bytes, 0x00, 0x31, 0xC0, 0x90, 0xC3);                              // xor eax,eax; nop; ret
        WriterCases.put(bytes, 0x10, 0x48, 0xB8, 2, 0, 0, 0, 0, 0, 0, 0xA0, 0xC3);         // mov rax,0xA000000000000002; ret
        WriterCases.put(bytes, 0x20, 0x48, 0xC7, 0xC1, 0xBB, 0xDC, 0xFE, 0xFF, 0xC3);      // mov rcx,-0x12345; ret
        WriterCases.put(bytes, 0x30, 0x48, 0x89, 0xC8, 0x48, 0x89, 0xC8, 0xC3);            // mov rax,rcx twice; ret
        Bench bench = new Bench("x86:LE:64:default", 0x1000, bytes, types);
        if (types == null) return bench;
        int transaction = bench.program.startTransaction("functions");
        for (long entry : new long[] {0x1000, 0x1010, 0x1020, 0x1030}) {
            Bench.check(new DisassembleCommand(at(bench, entry), null, true).applyTo(bench.program, TaskMonitor.DUMMY)
                && new CreateFunctionCmd(at(bench, entry)).applyTo(bench.program, TaskMonitor.DUMMY), Long.toHexString(entry));
        }
        bench.program.endTransaction(transaction, true);
        bench.program.clearUndo();
        members(bench);
        texts(bench);
        enums(bench);
        uses(bench);
        return bench;
    }

    private static void members(Bench bench) {
        bench.test("T1 a function typedef defines again the definition a member was named into", b -> {
            Bench.has(Bench.text(b.define("typedef struct _PPI { EFI_STATUS (*Run)(void *Arg0); } PPI;"), "c"), "PPI_Run * Run");
            String said = Bench.text(b.define("typedef EFI_STATUS PPI_Run(void *Arg0, void *Arg1);"), "c");
            Bench.hasNot(said, "typedef PPI_Run PPI_Run");
            Bench.has(said, "Arg1");
            Bench.has(b.c("PPI_Run"), "Arg1");
            Bench.hasNot(b.c("PPI_Run"), "typedef PPI_Run PPI_Run");
            // A structure defined afterwards binds to the new signature, under its own field's name.
            Bench.has(Bench.text(b.define("typedef struct _PPI2 { PPI_Run *Run; } PPI2;"), "c"), "PPI2_Run * Run");
            Bench.has(b.c("PPI2_Run"), "Arg1");
            Bench.hasNot(b.definition("PPI").toString(), "BAD");
        });
        bench.test("T2 a structure a prototype only points at keeps its fields (9a4b1fa7)", b -> {
            b.define("typedef struct _LOG { EFI_STATUS (*AddLog)(struct _LOG *This, UINT32 Event); UINT32 Count; UINT32 Mode; UINT32 Last; } LOG;");
            int size = Bench.number(b.held("LOG"), "size");
            Bench.check(size >= 0x14, size);
            Bench.has(Bench.text(b.define("typedef EFI_STATUS LOG_AddLog(struct _LOG *This, UINT32 Event, UINT32 Data);"), "c"), "Data");
            for (String name : new String[] {"LOG", "_LOG"}) {
                Bench.same(Bench.number(b.held(name), "size"), size);
                Bench.has(b.c(name), "Count");
            }
        });
        bench.test("T1 a member declared again takes its new prototype, and no parser's name is left (85624707)", b -> {
            String before = parserTypes(b);
            b.define("typedef struct _ERR { void (*AddLog)(struct _ERR *This, UINT32 Event); UINT32 Count; } ERR;");
            Bench.has(b.c("ERR_AddLog"), "void");
            JsonObject again = b.define("typedef struct _ERR { EFI_STATUS (*AddLog)(struct _ERR *This, UINT32 Event); UINT32 Count; } ERR;");
            Bench.same(again.get("member_types_replaced"), "[\"ERR_AddLog\"]");
            Bench.has(b.c("ERR_AddLog"), "EFI_STATUS");
            Bench.hasNot(b.c("ERR_AddLog"), "void ERR_AddLog");
            Bench.same(parserTypes(b), before);
        });
        bench.test("T1 a structure defined by its tag keeps the member types it names", b -> {
            b.define("typedef EFI_STATUS (SMU_SmnRead)(UINT32 Address, UINT32 *Value);"
                + " typedef struct _SMU { SMU_SmnRead *SmnRead; UINT32 Revision; } SMU;");
            b.define("struct _SMU { SMU_SmnRead *SmnRead; EFI_STATUS (*SmnWrite)(UINT32 Address, UINT32 Value); UINT32 Revision; };");
            smu(b);
            // A publish names the members again, over what the review recorded.
            b.write("/v1/type", given -> { b.call("nameFunctionPointerMembers"); return new JsonObject(); }, new JsonObject());
            smu(b);
            Bench.same(listed(b, "_SMU_").size(), 0);
            // What the review recorded is the structure as the tag defined it last.
            Map<String, String> recorded = Harvest.reviewTypes(b.program);
            for (String name : new String[] {"SMU", "_SMU"}) {
                Bench.has(String.valueOf(recorded.get(name)), "SmnWrite");
                Bench.hasNot(recorded.get(name), "_SMU_Smn");
            }
        });
        bench.test("T1 a function type the review named keeps its name in a member", b -> {
            b.define("typedef UINT32 (EFIAPI HOOK_FN)(UINT32 HookId, UINT32 Reserved0, UINT32 Reserved1);");
            b.define("typedef struct _HOOK { UINT32 HookId; HOOK_FN *Hook; UINT32 (*Inline)(UINT32 Value); } HOOK;");
            Bench.has(b.c("HOOK"), "HOOK_FN * Hook");
            Bench.has(b.c("HOOK"), "HOOK_Inline * Inline");
        });
        bench.test("T1 a function typedef beside its structure is the definition itself (ddb578ae)", b -> {
            b.define("typedef UINT32 SAME_FN(UINT32 HookId, UINT32 Reserved0); typedef struct _SAME { UINT32 HookId; SAME_FN *Hook; } SAME;");
            Bench.same(Bench.text(b.held("SAME_FN"), "kind"), "function");
            Bench.hasNot(b.c("SAME_FN"), "typedef SAME_FN SAME_FN");
            Bench.has(b.c("SAME"), "SAME_FN * Hook");
        });
        bench.test("T1 a member's prototype takes EDK2's spelling, a comment keeps its words (bab008b6)", b -> {
            b.define("#pragma pack(1)\ntypedef struct _BLOCK {\n"
                + "  EFI_STATUS (EFIAPI *WriteBlocks)(IN EFI_PEI_SERVICES **PeiServices, IN VOID *This,\n"
                + "                                  IN UINTN DeviceIndex, IN OUT VOID *Buffer OPTIONAL);\n"
                + "  CONST VOID *Context; // IN VOID stays as written here\n} BLOCK;\n#pragma pack()\n");
            Bench.has(b.c("BLOCK"), "BLOCK_WriteBlocks * WriteBlocks");
            Bench.has(b.c("BLOCK"), "IN VOID stays as written here");
            Bench.has(b.c("BLOCK_WriteBlocks"), "void * Buffer");
        });
        bench.test("a function pointer written in a signature is named after the function and the parameter (25962cd2)", b -> {
            JsonObject answer = b.write("/v1/set/signature", ((Signatures) b.get("signatures"))::write, WriterCases.body(
                "{'address': '0x1000', 'signature': 'BOOLEAN CallTable(BOOLEAN (**Table)(void))', 'by': 'agent', 'reason': 'test'}"));
            Bench.has(Bench.text(answer.getAsJsonObject("after"), "signature"), "CallTable_Table * * Table");
            Bench.same(b.held("Table"), null);
        });
    }

    private static void smu(Bench b) throws Exception {
        Bench.has(b.c("_SMU"), "SMU_SmnRead * SmnRead");
        Bench.has(b.c("_SMU"), "SMU_SmnWrite * SmnWrite");
        Bench.hasNot(b.c("_SMU"), "_SMU_Smn");
    }

    private static void texts(Bench bench) {
        bench.test("T1 one text names the function members of every structure it defines (7f2d75ae)", b -> {
            b.define("#pragma pack(1)\ntypedef struct {\n  EFI_GUID HashGuid;\n  EFI_STATUS (*HashInit)(UINTN *HashHandle);\n"
                + "  EFI_STATUS (*HashUpdate)(UINTN HashHandle, void *DataToHash, UINTN DataToHashLen);\n} HASH;\n"
                + "typedef struct {\n  EFI_GUID Identifier;\n  UINTN Count;\n  HASH HashInterface[5];\n  UINT32 Mask;\n} HASH_HOB;\n#pragma pack()\n");
            Bench.hasNot(b.c("HASH"), "_func_");
            Bench.has(b.c("HASH"), "HASH_HashInit * HashInit");
        });
        bench.test("T1 a text of two structures leaves another structure's member type alone (4a95c0c1)", b -> {
            b.define("typedef struct _THIRD { EFI_STATUS (**Decode)(UINTN Format, UINTN Image); } THIRD;");
            String held = b.c("THIRD_Decode");
            Bench.has(held, "Image");
            b.define("typedef struct _CONSOLE { EFI_STATUS (*SetMode)(void *This, UINT32 Mode); } CONSOLE;"
                + " typedef struct _DECODER { EFI_STATUS (*DecodeImage)(UINTN Size); } DECODER;");
            Bench.has(b.c("CONSOLE"), "CONSOLE_SetMode");
            Bench.has(b.c("DECODER"), "DECODER_DecodeImage");
            Bench.same(b.c("THIRD_Decode"), held);
        });
        bench.test("T3 an inline comment stays with the structure that writes it (ef6db511)", b -> {
            JsonObject made = b.define("#pragma pack(1)\ntypedef struct _OUTER {\n  UINT32 Signature; /* outer signature */\n"
                + "  LIST_ENTRY Link; /* outer link */\n  UINT64 Signalled; /* outer only */\n} OUTER;\n"
                + "typedef struct _INNER {\n  UINT32 Signature; /* inner signature */\n  LIST_ENTRY Link; /* inner link */\n"
                + "  VOID *Function; /* inner only */\n} INNER;\n#pragma pack()\n");
            Bench.check(!made.has("comments_not_placed"), made);
            for (String part : new String[] {" signature", " link", " only"}) {
                Bench.has(b.c("OUTER"), "outer" + part);
                Bench.hasNot(b.c("OUTER"), "inner" + part);
                Bench.has(b.c("INNER"), "inner" + part);
                Bench.hasNot(b.c("INNER"), "outer" + part);
            }
        });
    }

    private static void enums(Bench bench) {
        bench.test("a 64-bit status code gets an eight-byte enum, and is refused by one of four (fee4157c)", b -> {
            JsonObject named = equate(b, "{'address': '0x1010', 'value': '0xA000000000000002', 'name': 'NOT_YET', 'enum': 'DXE_STATUS', 'comment': 'DXE_ERROR (2)'}");
            Bench.same(Bench.text(named, "enum"), "DXE_STATUS");
            Bench.same(Bench.text(named, "value"), "0xA000000000000002");
            Bench.same(Bench.number(b.held("DXE_STATUS"), "size"), 8);
            b.define("typedef enum _SMALL { SMALL_ONE = 1 } SMALL;");
            Owner.Failure failure = b.failure(null, x -> equate(x,
                "{'address': '0x1010', 'value': '0xA000000000000002', 'name': 'TOO_BIG', 'enum': 'SMALL'}"));
            Bench.same(failure.status, 409);
            Bench.has(failure.getMessage(), "does not fit");
        });
        bench.test("T8 a four-byte enum keeps a value with its top bit as written (d8b45e1d)", b -> {
            JsonObject made = b.define("typedef enum _MSR { MSR_STATUS = 0xC0010063, MSR_DEF_0 = 0xC0010064 } MSR;");
            Bench.same(Bench.number(made, "size"), 4);
            Bench.has(Bench.text(made, "c"), "MSR_STATUS = 0xC0010063");
            Bench.has(Bench.text(made, "c"), "MSR_DEF_0 = 0xC0010064");
            Bench.hasNot(made.toString(), "0xFFFFFFFFC001");
            Bench.hasNot(b.definition("MSR").toString(), "-1073676189");
        });
        bench.test("a sign-extended immediate is a member of four bytes, found again by the same value", b -> {
            // Too large for a byte or a halfword, which an enum of small values narrows to (c81f9348).
            b.define("typedef enum _NARROW { NARROW_ONE = 1 } NARROW;");
            String given = "{'address': '0x1020', 'value': '0xFFFEDCBB', 'name': 'NARROW_NEGATIVE', 'enum': 'NARROW'}";
            Bench.has(Bench.text(equate(b, given), "enum"), "NARROW");
            JsonObject values = b.held("NARROW").getAsJsonObject("values");
            Bench.same(Bench.text(values, "NARROW_NEGATIVE"), "0xFFFEDCBB");
            Bench.same(Bench.text(values, "NARROW_ONE"), "0x1");
            Bench.has(Bench.text(equate(b, given), "enum"), "NARROW");
        });
        bench.test("an eight-byte enum's values are answered in hex", b -> {
            JsonObject type = b.definition("EFI_STATUS");
            JsonObject held = type.has("program") && type.get("program").isJsonObject() ? type.getAsJsonObject("program") : type.getAsJsonObject("edk2");
            Bench.same(Bench.text(held.getAsJsonObject("values"), "EFI_NOT_FOUND"), "0x800000000000000E");
        });
        bench.test("/v1/set/code-mode leaves long mode and enters it again", b -> {
            JsonObject answer = b.owner("/v1/set/code-mode", "setCodeMode", WriterCases.body("{'start': '0x1030', 'end': '0x1036', 'bits': 32}"));
            Bench.same(Bench.number(answer, "bits"), 32);
            JsonObject first = first(b, "0x1030");
            Bench.same(Bench.text(first, "text"), "DEC EAX");
            Bench.same(Bench.number(first, "bits"), 32);
            b.owner("/v1/set/code-mode", "setCodeMode", WriterCases.body("{'start': '0x1030', 'end': '0x1036', 'bits': 64}"));
            first = first(b, "0x1030");
            Bench.has(Bench.text(first, "text"), "MOV RAX");
            Bench.check(!first.has("bits"), first);
        });
    }

    private static void uses(Bench bench) {
        bench.test("T4 one type of a text changed: that one and what it is laid out in, no copy set aside", b -> {
            String text = "typedef enum _KIND { KA = 1, KB = 2 } KIND; typedef struct _HEAD { UINT32 Size; KIND Kind; } HEAD;"
                + " typedef UINT32 WORD_T; typedef UINT32 CALL_T(HEAD *Head);"
                + " typedef struct _ALL { HEAD Head; /* what it starts with */ CALL_T *Call; UINT32 (*Inline)(WORD_T Word); struct _ALL *Next; } ALL;";
            JsonObject first = b.define(text);
            Bench.same(Bench.states(first), "ALL new, ALL_Inline new, CALL_T new, HEAD new, KIND new, WORD_T new");
            Bench.same(Bench.text(first, "name"), "ALL");
            Bench.same(Bench.number(first, "comments_from_c"), 1);
            String wider = Bench.states(b.define(text.replace("typedef UINT32 WORD_T;", "typedef UINT64 WORD_T;")));
            Bench.has(wider, "WORD_T changed");
            Bench.has(wider, "HEAD unchanged");
            b.define("typedef struct _HOB { EFI_HOB_GENERIC_HEADER Header; } HOB;");
            b.define("typedef struct _EFI_HOB_GENERIC_HEADER { UINT16 Kind; UINT16 Length; UINT32 Own; UINT32 More; } EFI_HOB_GENERIC_HEADER;");
            // A type EDK2 makes of it comes in over the review's.
            b.define("typedef struct _HOB2 { EFI_HOB_GUID_TYPE Guid; } HOB2;");
            Bench.same(b.named(".conflict"), "[]");
            Bench.same(b.named("EFI_HOB_GENERIC_HEADER"), "[EFI_HOB_GENERIC_HEADER]");
        });
        bench.test("T3 an empty comment takes one away, again it is no write; an enum's width refuses what does not fit", b -> {
            b.type("{\"c\": \"typedef struct _K { UINT32 A; UINT32 B; } K;\", \"description\": \"What.\", \"comments\": {\"A\": \"of A\"}}");
            b.type("{\"name\": \"K\", \"comments\": {\"A\": \"\"}}");
            Bench.hasNot(b.c("K"), "of A");
            long before = b.writes();
            b.type("{\"name\": \"K\", \"description\": \"What.\", \"comments\": {\"A\": \"\"}}");
            Bench.same(b.writes(), before);
            b.type("{\"c\": \"typedef enum _N { NA = 1 } N;\", \"size\": 1}");
            b.refused("invalid", x -> x.define("typedef enum _N { NA = 1, NB = 0x1234 } N;"));
            Bench.hasNot(b.c("N"), "1234");
        });
        bench.test("T1 two members whose names come out alike are two types; a prototype within a prototype has its own", b -> {
            b.define("typedef struct _N { struct { UINT32 A; } B_C; } N;");
            b.define("typedef struct _N_B { struct { UINT64 Z; } C; } N_B;");
            Bench.same(Bench.number(b.held("N"), "size") + " " + Bench.number(b.held("N_B"), "size"), "4 8");
            Bench.check(b.define("typedef struct _N_B { struct { UINT64 Z; } C; } N_B;").get("unchanged").getAsBoolean(), "N_B");
            b.define("typedef struct _ONE { union { UINT32 Word; UINT8 Byte; }; UINT32 (*Table[2])(UINT32 One); enum { OneA = 1 } Mode; } ONE;");
            String one = b.c("ONE");
            b.define("typedef struct _TWO { union { UINT64 Wide; }; UINT64 (*Table[2])(UINT64 Two, UINT32 (*Back)(UINT8 X)); enum { TwoA = 2 } Mode; } TWO;");
            Bench.same(b.c("ONE"), one);
            Bench.has(b.c("TWO_Table"), "TWO_Table_Back");
            for (String made : new String[] {"_struct_", "_union_", "_func_"}) Bench.hasNot(one, made);
        });
        bench.test("T5 a datum follows its type's size, and one with no room refuses it and says what stands there", b -> {
            b.define("typedef struct _SIZED { UINT32 A; UINT32 B; } SIZED; typedef struct _AROUND { SIZED In; UINT32 After; } AROUND;");
            b.owner("/v1/set/data", "setData", WriterCases.body("{'address': '0x1800', 'type': 'SIZED', 'name': 'gSized'}"));
            b.owner("/v1/set/data", "setData", WriterCases.body("{'address': '0x1810', 'type': 'UINT32', 'name': 'gNext'}"));
            JsonObject resized = b.define("typedef struct _SIZED { UINT32 A; UINT32 B; UINT32 C; } SIZED;").getAsJsonObject("resized");
            Bench.same(Bench.number(Bench.row(resized, "data", "gSized"), "now"), 12);
            Bench.check(Bench.row(resized, "structures", "AROUND") != null, resized);
            Bench.has(b.refused("overlap", x -> x.define("typedef struct _SIZED { UINT32 A[8]; } SIZED;")), "gNext");
            Bench.same(Bench.number(b.held("SIZED"), "size"), 12);
            Bench.check(b.define("typedef struct _SIZED { UINT32 A; } SIZED;").has("resized"), "smaller");
            Bench.has(b.failure(null, x -> x.type("{\"name\": \"SIZED\", \"delete\": true}")).getMessage(), "AROUND");
        });
    }

    private static JsonObject equate(Bench b, String body) throws Exception {
        return b.owner("/v1/set/equate", "setEquate", WriterCases.body(body));
    }

    private static JsonObject first(Bench b, String address) throws Exception {
        return ((JsonObject) b.call("disassembly", address, Map.of())).getAsJsonArray("instructions").get(0).getAsJsonObject();
    }

    /** The program's own function types whose names hold `part`. */
    private static com.google.gson.JsonArray listed(Bench b, String part) throws Exception {
        com.google.gson.JsonArray own = new com.google.gson.JsonArray();
        for (var each : ((JsonObject) b.call("types", Map.of("contains", part, "kind", "function", "limit", "5000"))).getAsJsonArray("types")) {
            if (Bench.text(each.getAsJsonObject(), "source").equals("program")) own.add(each);
        }
        return own;
    }

    /** The names the parser gives a member's prototype, `_func_N`. */
    private static String parserTypes(Bench b) throws Exception { return listed(b, "_func_").toString(); }

    private static Address at(Bench b, long offset) {
        return b.program.getAddressFactory().getDefaultAddressSpace().getAddress(offset);
    }
}
