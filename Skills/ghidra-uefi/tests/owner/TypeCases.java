import com.google.gson.JsonObject;

import java.io.File;

/** `ghidra_type` (`Design/TOOL_CONTRACTS.md` §16): T1–T7, and the bit fields of each processor. */
final class TypeCases {
    private TypeCases() { }

    static Bench x64(File types) throws Exception {
        Bench bench = new Bench("x86:LE:64:default", 0x1000, new byte[0x1000], types);
        bench.test("T1 a text of several types is told one by one", b -> {
            Bench.same(Bench.states(b.define("typedef enum _K { KA = 1 } K; typedef struct _H { unsigned int Size; K Kind; } H;"
                + " typedef struct _A { H Head; struct _A *Next; unsigned int (*Call)(H *Head); } A;")),
                "A new, A_Call new, H new, K new");
        });
        bench.test("L4 a function-pointer typedef a field is declared with is exported with the structure", b -> {
            b.define("typedef unsigned int (*READ_FN)(void *Handle, unsigned int Offset);"
                + " typedef struct _CTX { READ_FN ImageRead; READ_FN *Table; unsigned int Size; } CTX;");
            ghidra.program.model.data.DataType ctx = Owner.find(b.program.getDataTypeManager(), "CTX");
            ghidra.program.model.data.Composite body = (ghidra.program.model.data.Composite)
                (ctx instanceof ghidra.program.model.data.TypeDef def ? def.getBaseDataType() : ctx);
            ghidra.program.model.data.DataType read = ExportCode.fieldType(body.getComponent(0).getDataType());
            Bench.same(read == null ? null : read.getName(), "READ_FN");
            // Through a pointer it stays out, as every type reached through one.
            Bench.same(ExportCode.fieldType(body.getComponent(1).getDataType()), null);
        });
        bench.test("T4 the same text again is no write", b -> {
            String c = "typedef struct _A { unsigned int X; unsigned int (*Call)(int Y); struct { int Z; } In; } A;";
            b.define(c);
            long before = b.writes();
            JsonObject again = b.define(c);
            Bench.check(again.get("unchanged").getAsBoolean(), again);
            Bench.same(Bench.states(again), "A unchanged, A_Call unchanged, A_In unchanged");
            Bench.same(b.writes(), before);
        });
        bench.test("T1 an error after a good type leaves nothing", b -> {
            b.refused("invalid", x -> x.define("typedef struct _G { int A; } G; this is not C"));
            Bench.has(b.refused("unknown_type", x -> x.define("typedef struct _G { int A; } G; typedef struct _B { NO_SUCH B; } B;")), "NO_SUCH");
            Bench.same(b.held("G"), null);
        });
        bench.test("T1 a typedef of itself is refused", b -> {
            // Also where nobody holds the name.
            b.refused("invalid", x -> x.define("typedef G * G;"));
            b.define("typedef struct _G { int A; } G;");
            Bench.has(b.refused("invalid", x -> x.define("typedef G * G;")), "itself");
        });
        bench.test("two verbs in one call are refused", b -> {
            b.refused("invalid", x -> x.type("{\"c\": \"typedef int X;\", \"name\": \"X\", \"take_shared\": true}"));
            b.refused("invalid", x -> x.type("{\"c\": \"typedef int X;\", \"name\": \"X\", \"delete\": true}"));
        });
        bench.test("T2 a type the text only names stays, with its comments", b -> {
            b.type("{\"c\": \"typedef struct _N { int A; int B; } N;\", \"description\": \"Named.\", \"comments\": {\"A\": \"of A\"}}");
            String before = String.valueOf(b.held("N"));
            Bench.same(Bench.states(b.define("typedef struct _O { N In; struct _N *By; } O;")), "O new");
            Bench.same(b.held("N"), before);
            Bench.same(b.named(".conflict"), "[]");
        });
        bench.test("T3 a comment after a function pointer is that member's, however many parameters it has (a932e460)", b -> {
            b.define("typedef struct _FP { int (*None)(void); // of None\n"
                + " int (*Four)(int One, int Two, int Three, int Last); // of Four\n"
                + " int (EFIAPI *Edk)(int One, int Two); // of Edk\n"
                + " int (*Many[2])(int One, int Two); // of Many\n"
                + " int (*Row)[4]; // of Row\n"
                + " char Data[(2 * sizeof(int))]; // of Data\n"
                + " int A, B; // of B\n } FP;"
                + " typedef enum _FE { FE_A = 2, FE_C = (FE_A * FE_A), // of C\n FE_D = 5 } FE;");
            Bench.has(b.c("FE"), ", // of C\n    FE_D");
            String c = b.c("FP");
            for (String each : new String[] {"None; // of None", "Four; // of Four", "Edk; // of Edk", "Many[2]; // of Many", "// of Row",
                    "// of Data", "B; // of B"}) {
                Bench.has(c, each);
            }
        });
        bench.test("T3 comments and the description are kept, what is gone is told", b -> {
            b.type("{\"c\": \"typedef struct _N { int A; int Gone; } N;\", \"description\": \"What.\","
                + " \"comments\": {\"A\": \"of A\", \"Gone\": \"of Gone\"}}");
            JsonObject grown = b.define("typedef struct _N { int A; int C; } N;");
            Bench.same(Bench.number(grown, "comments_kept"), 1);
            Bench.same(Bench.text(grown.getAsJsonArray("not_kept").get(0).getAsJsonObject(), "member"), "Gone");
            Bench.same(Bench.text(b.held("N"), "description"), "What.");
            Bench.has(b.c("N"), "of A");
        });
        bench.test("T3 an enum keeps its width while its values fit", b -> {
            b.type("{\"c\": \"typedef enum _E { EA = 1 } E;\", \"size\": 1}");
            b.define("typedef enum _E { EA = 1, EB = 2 } E;");
            Bench.same(Bench.number(b.held("E"), "size"), 1);
            b.refused("invalid", x -> x.define("typedef enum _E { EA = 1, EB = 0x1234 } E;"));
            Bench.hasNot(b.c("E"), "1234");
        });
        bench.test("T8 size and group are said of every type the text defines (5e9833a2)", b -> {
            JsonObject answer = b.typeGrouped(Bench.body("c", "typedef enum _E1 { E1A = 1 } E1; typedef enum _E2 { E2A = 2 } E2;"
                + " typedef struct _S8 { E1 A; struct { int F; } In; } S8;", "size", 1, "group", "Flash"));
            Bench.same(Bench.number(b.held("E1"), "size") + " " + Bench.number(b.held("E2"), "size"), "1 1");
            String groups = b.call("groups").toString();
            for (String name : new String[] {"\"E1\"", "\"E2\"", "\"S8\""}) Bench.has(groups, name);
            Bench.hasNot(groups, "S8_In");
            Bench.has(answer.get("definitions").toString(), "\"inline\":true");
        });
        bench.test("T8 a size one of the enums does not fit, or with no enum, refuses the call", b -> {
            b.refused("invalid", x -> x.type(Bench.body("c", "typedef enum _E1 { E1A = 0x1234 } E1; typedef enum _E2 { E2A = 2 } E2;", "size", 1)));
            Bench.same(b.held("E2"), null);
            b.refused("invalid", x -> x.type(Bench.body("c", "typedef struct _S { int A; } S;", "size", 1)));
        });
        bench.test("T8 a second name of a type takes no description or comments of its own (ea8452c5)", b -> {
            b.type("{\"c\": \"typedef struct _N { int A; } N;\", \"description\": \"What.\", \"comments\": {\"A\": \"of A\"}}");
            Bench.has(b.refused("invalid", x -> x.type("{\"c\": \"typedef unsigned int GROUP;\", \"description\": \"A group.\"}")), "GROUP");
            Bench.same(b.held("GROUP"), null);
            Bench.has(b.refused("invalid", x -> x.type("{\"c\": \"typedef N M;\", \"description\": \"Another.\"}")), "N");
            b.refused("invalid", x -> x.type("{\"c\": \"typedef N M;\", \"comments\": {\"A\": \"other\"}}"));
            b.define("typedef unsigned int GROUP; typedef N M;");
            b.refused("invalid", x -> x.type("{\"name\": \"GROUP\", \"description\": \"A group.\"}"));
            b.refused("invalid", x -> x.type("{\"name\": \"M\", \"description\": \"Another.\"}"));
            b.refused("invalid", x -> x.type("{\"name\": \"M\", \"description\": \"\"}"));
            b.refused("invalid", x -> x.type("{\"c\": \"typedef N M;\", \"description\": \"\"}"));
            Bench.same(Bench.text(b.held("N"), "description"), "What.");
            Bench.has(b.c("N"), "of A");
            Bench.same(b.definition("M").getAsJsonObject("program").has("described_on"), false);
            Bench.same(b.definition("GROUP").getAsJsonObject("program").has("described_on"), false);
            Bench.same(Bench.text(b.definition("N").getAsJsonObject("program"), "described_on"), "_N");
            // Under its own tag, and a function type, as before.
            b.type("{\"name\": \"N\", \"description\": \"What else.\"}");
            Bench.same(Bench.text(b.held("N"), "description"), "What else.");
            b.define("struct _TG { int A; };");
            b.type("{\"c\": \"typedef struct _TG TG;\", \"description\": \"By its tag.\"}");
            Bench.same(Bench.text(b.held("TG"), "description"), "By its tag.");
            String again = "{\"c\": \"typedef struct _TG TG;\", \"description\": \"Anew.\", \"comments\": {\"A\": \"of A\"}}";
            Bench.same(b.type(again).get("unchanged").getAsBoolean(), false);
            Bench.same(b.type(again).get("unchanged").getAsBoolean(), true);
            Bench.same(Bench.text(b.held("TG"), "description"), "Anew.");
            b.type("{\"c\": \"typedef struct _TG TG;\", \"description\": \"\"}");
            Bench.same(Bench.text(b.held("TG"), "description"), "");
            b.refused("invalid", x -> x.type("{\"c\": \"typedef N *PN;\", \"description\": \"A pointer.\"}"));
            b.type("{\"c\": \"typedef int (*CALL)(int A);\", \"description\": \"A call.\"}");
        });
        bench.test("T8 the only name of a structure or an enum is its own, however its tag is spelled", b -> {
            b.type("{\"c\": \"typedef struct _FOO { int A; } BAR;\", \"description\": \"What.\", \"comments\": {\"A\": \"of A\"}}");
            JsonObject bar = b.definition("BAR").getAsJsonObject("program");
            Bench.same(Bench.text(bar, "description") + Bench.text(bar, "described_on"), "What._FOO");
            Bench.has(b.c("BAR"), "of A");
            b.type("{\"name\": \"BAR\", \"description\": \"Else.\"}");
            Bench.same(Bench.text(b.held("BAR"), "description"), "Else.");
            b.type("{\"c\": \"typedef enum _EFOO { EF_A = 1 } EBAR;\", \"description\": \"Values.\"}");
            Bench.same(Bench.text(b.held("EBAR"), "description"), "Values.");
            // A structure a review named by itself: the typedef is its second name.
            b.type("{\"c\": \"struct BARE { int A; };\", \"description\": \"Bare.\"}");
            b.refused("invalid", x -> x.type("{\"c\": \"typedef struct BARE OTHER;\", \"description\": \"Other.\"}"));
            b.define("typedef struct BARE OTHER;");
            b.refused("invalid", x -> x.type("{\"name\": \"OTHER\", \"description\": \"Other.\"}"));
            Bench.same(Bench.text(b.held("BARE"), "description"), "Bare.");
        });
        bench.test("T8 a raw value that means nothing is exact, or refused", b -> {
            b.define("typedef struct _D { unsigned long long A; } D;");
            JsonObject answer = b.type("{\"name\": \"D\", \"display\": {\"A\": {\"kind\": \"hex\", \"none\": [0, -1, \"0xFFFFFFFFFFFFFFFE\"]}}}");
            Bench.has(answer.get("display").toString(), "[0,-1,-2]");
            for (String bad : new String[] {"1.8446744073709552e+19", "18446744073709551615", "1.5", "\"FF\"", "\"0x10000000000000000\""}) {
                b.refused("invalid", x -> x.type("{\"name\": \"D\", \"display\": {\"A\": {\"kind\": \"hex\", \"none\": [" + bad + "]}}}"));
            }
            Bench.has(b.type("{\"name\": \"D\"}").toString(), "[0,-1,-2]");
        });
        bench.test("T1 inline types of two texts are two types", b -> {
            b.define("typedef struct _ONE { struct { int F; } In; int (*Call)(int A); } ONE;");
            String one = b.c("ONE");
            b.define("typedef struct _TWO { struct { long long F; long long G; } In; long long (*Call)(long long A); } TWO;");
            Bench.same(b.c("ONE"), one);
            Bench.same(Bench.number(b.held("ONE_In"), "size") + " " + Bench.number(b.held("TWO_In"), "size"), "4 16");
        });
        bench.test("T1 a member renamed takes its type with it", b -> {
            b.define("typedef struct _R { int (*Old)(int X); } R;");
            b.define("typedef struct _R { int (*Fresh)(int X); } R;");
            Bench.check(b.held("R_Fresh") != null && b.held("R_Old") == null, b.held("R_Old"));
        });
        bench.test("T5 what holds a type by value follows its size", b -> {
            b.define("typedef struct _S { int A; } S; typedef struct _W { S In; int After; } W;");
            JsonObject grown = b.define("typedef struct _S { int A; int B; } S;");
            Bench.check(Bench.row(grown.getAsJsonObject("resized"), "structures", "W") != null, grown);
            Bench.same(Bench.number(b.held("W"), "size"), 12);
        });
        bench.test("T5 a name may become another kind", b -> {
            b.define("typedef struct S { int A; } S; typedef struct _W { S In; } W;");
            b.define("typedef long long S;");
            Bench.same(Bench.number(b.held("W"), "size"), 8);
            Bench.has(b.c("W"), "S In;");
        });
        bench.test("T6 a type in use is not deleted, one out of use is", b -> {
            b.define("typedef struct _S { int A; } S; typedef struct _WHO_HOLDS { S In; } WHO_HOLDS;");
            try {
                b.type("{\"name\": \"S\", \"delete\": true}");
                throw new AssertionError("deleted in use");
            } catch (Owner.Failure failure) { Bench.has(failure.getMessage(), "still used"); Bench.has(failure.getMessage(), "WHO_HOLDS"); }
            b.type("{\"name\": \"WHO_HOLDS\", \"delete\": true}");
            b.type("{\"name\": \"S\", \"delete\": true}");
            Bench.same(b.held("S"), null);
        });
        bench.test("T1 a first definition takes comments with an inline function pointer (f15e10c9)", b -> {
            b.type(Bench.body("c", "#pragma pack(1)\ntypedef struct _SCAN {\n  unsigned int (*Callback)(unsigned int Device, void *Data);\n"
                + "  void *Std;\n  unsigned char Found;\n  unsigned char Reserved[2];\n} SCAN;", "description", "A scan.",
                "comments", Bench.object("{\"Callback\": \"called\", \"Std\": \"of Std\", \"Found\": \"one\", \"Reserved\": \"none\"}")));
            for (String each : new String[] {"SCAN_Callback * Callback", "called", "of Std", "// one"}) Bench.has(b.c("SCAN"), each);
        });
        unnamed(bench, "unsigned int F:3; unsigned int :10; unsigned int G:3;", 13);
        unnamed(bench, "unsigned char F:3; unsigned char :0; unsigned char G:4;", -1);
        unnamed(bench, "unsigned short :9; unsigned short G:3;", 9);
        if (types != null) {
            bench.test("T1 EDK2's type defined again is replaced in its place", b -> {
                b.define("typedef struct _HOB { EFI_HOB_GENERIC_HEADER Header; } HOB;");
                JsonObject answer = b.define("typedef struct _EFI_HOB_GENERIC_HEADER { UINT32 Own; UINT32 Two; UINT32 More; } EFI_HOB_GENERIC_HEADER;");
                Bench.same(answer.get("edk2_replaced"), "[\"EFI_HOB_GENERIC_HEADER\"]");
                Bench.same(Bench.states(answer), "EFI_HOB_GENERIC_HEADER changed");
                // In its place: no second one beside it, in any category.
                Bench.same(b.named("EFI_HOB_GENERIC_HEADER"), "[EFI_HOB_GENERIC_HEADER]");
                Bench.same(Bench.number(b.held("HOB"), "size"), 12);
            });
        }
        return bench;
    }

    private static JsonObject create(Bench b, String address) throws Exception {
        return b.owner("/v1/create/function", "createFunction", Bench.body("address", address));
    }

    /** The 8051: pointers say their memory, and bit fields lie as Keil lays them out. */
    static Bench keil() throws Exception {
        Bench bench = new Bench("8051:BE:16:default", 0, new byte[0x1000], null);
        unnamed(bench, "unsigned char F:3; unsigned char :2; unsigned char G:3;", 5);
        unnamed(bench, "unsigned char F:3; unsigned char :0; unsigned char G:4;", -1);
        bench.test("8051 a pointer says its memory, and its C defines it again", b -> {
            b.define("typedef struct _Q { byte xdata *Slot; byte code *Table; } Q;");
            String printed = b.c("Q");
            Bench.check(b.define(printed).get("unchanged").getAsBoolean(), printed);
        });
        bench.test("8051 a review keeps the functions, data and equates of each bank apart", b -> {
            int transaction = b.program.startTransaction("banks");
            try {
                b.program.getOptions("ByteRipper").setString("addressMap", "{\"banks\": {\"window_start\": 2048, "
                    + "\"window_end\": 3072, \"first_bank\": 4096, \"overlays\": {\"BANK0\": 0, \"BANK1\": 1}}}");
                var window = b.program.getAddressFactory().getDefaultAddressSpace().getAddress(0x800);
                for (String name : new String[] { "BANK0", "BANK1" }) {
                    b.program.getMemory().createInitializedBlock(name, window, new java.io.ByteArrayInputStream(new byte[0x400]),
                        0x400, ghidra.util.task.TaskMonitor.DUMMY, true);
                }
                ExportCode.addressMap = ExportCode.AddressMap.of(b.program);
                var user = ghidra.program.model.symbol.SourceType.USER_DEFINED;
                long[] places = { 0x810, 0x1010, 0x1410 };
                for (long place : places) {
                    var at = ExportCode.addressMap.at(b.program, place);
                    b.program.getListing().createFunction("At" + Long.toHexString(place), at,
                        new ghidra.program.model.address.AddressSet(at), user);
                    b.program.getSymbolTable().createLabel(at.add(0x20), "Data" + Long.toHexString(place), user);
                    b.program.getEquateTable().createEquate("Eq" + Long.toHexString(place), place).addReference(at.add(0x40), 0);
                    b.program.getListing().setComment(at, ghidra.program.model.listing.CommentType.PLATE, "analysis");
                }
                // As a program kept before holds it: keyed by the offset, and
                // the last bank's function over the others'.
                b.program.getOptions(Harvest.OPTIONS).setString(Harvest.BASELINE, "{\"comments\": [{\"address\": \"0x1410\", "
                    + "\"kind\": \"plate\", \"text\": \"analysis\"}], \"data\": {}, \"types\": [], \"functions\": "
                    + "{\"0x810\": {\"name\": \"At1410\"}}}");
                var review = com.google.gson.JsonParser.parseString(new String(Harvest.of(b.program, "case", "case").bytes,
                    java.nio.charset.StandardCharsets.UTF_8)).getAsJsonObject();
                Bench.same(review.getAsJsonObject("functions").keySet(), "[0x810, 0x1010]");
                Bench.same(review.getAsJsonObject("data").keySet(), "[0x830, 0x1030, 0x1430]");
                Bench.same(review.getAsJsonObject("equates").keySet(), "[0x850, 0x1050, 0x1450]");
                Bench.same(Bench.text(review, "addresses"), "linear");
                // A range of one bank lists that bank's functions alone.
                var listed = (JsonObject) b.call("functions", java.util.Map.of("address_from", "0x1400", "address_to", "0x17FF"));
                Bench.same(listed.getAsJsonArray("functions").size(), 1);
                Bench.same(Bench.text(listed.getAsJsonArray("functions").get(0).getAsJsonObject(), "entry"), "0x1410");
                ExportCode.analysisComments = Harvest.baselineComments(b.program);
                Bench.check(ExportCode.writtenByAnalysis(ExportCode.addressMap.at(b.program, 0x1410), "plate", "analysis"), "a bank's comment");
                Bench.check(!ExportCode.writtenByAnalysis(ExportCode.addressMap.at(b.program, 0x810), "plate", "analysis"), "another place's");
            } finally {
                ExportCode.analysisComments = java.util.Set.of();
                ExportCode.addressMap = ExportCode.AddressMap.IDENTITY;
                b.program.endTransaction(transaction, true);
            }
        });
        bench.test("W13 a far-call row made again is its target's thunk again (cbdc7bda)", b -> {
            int transaction = b.program.startTransaction("rows");
            try {
                b.program.getOptions("ByteRipper").setString("addressMap", "{\"banks\": {\"window_start\": 2048, "
                    + "\"window_end\": 3072, \"first_bank\": 4096, \"overlays\": {\"BANK0\": 0, \"BANK1\": 1}}}");
                var code = b.program.getAddressFactory().getDefaultAddressSpace();
                byte[] returns = new byte[0x400];
                java.util.Arrays.fill(returns, (byte) 0x22);
                for (String name : new String[] { "BANK0", "BANK1" }) {
                    if (b.program.getMemory().getBlock(name) == null) {
                        b.program.getMemory().createInitializedBlock(name, code.getAddress(0x800),
                            new java.io.ByteArrayInputStream(returns), 0x400, ghidra.util.task.TaskMonitor.DUMMY, true);
                    } else {
                        var block = b.program.getMemory().getBlock(name);
                        b.program.getMemory().setBytes(block.getStart(), returns);
                    }
                }
                ExportCode.addressMap = ExportCode.AddressMap.of(b.program);
                // The stub at 0x200; rows of bank 1 at 0x100 (LJMP), 0x106 (AJMP), 0x10B; code that is no row at 0x120.
                b.program.getMemory().setBytes(code.getAddress(0x200), new byte[] { 0x22 });
                b.program.getMemory().setBytes(code.getAddress(0x100), new byte[] { (byte) 0x90, 0x08, 0x10, 0x02, 0x02, 0x00 });
                b.program.getMemory().setBytes(code.getAddress(0x106), new byte[] { (byte) 0x90, 0x08, 0x20, 0x41, 0x00 });
                b.program.getMemory().setBytes(code.getAddress(0x10B), new byte[] { (byte) 0x90, 0x08, 0x30, 0x41, 0x00 });
                b.program.getMemory().setBytes(code.getAddress(0x120), new byte[] { (byte) 0x90, 0x08, 0x20, 0x22 });
                JsonObject alone = create(b, "0x106");
                Bench.same(alone.has("thunk_of"), false);
                create(b, "0x1410");
                create(b, "0x1420");
                var functions = b.program.getFunctionManager();
                var first = create(b, "0x100");
                Bench.same(first.has("thunk_of"), false);
                functions.getFunctionAt(code.getAddress(0x100)).setThunkedFunction(
                    functions.getFunctionAt(ExportCode.addressMap.at(b.program, 0x1410)));
                // One already there and unnamed is put right too.
                Bench.same(Bench.text(create(b, "0x106").getAsJsonObject("thunk_of"), "entry"), "0x1420");
                b.owner("/v1/delete/function", "deleteFunction", Bench.body("address", "0x106"));
                Bench.same(Bench.text(create(b, "0x106").getAsJsonObject("thunk_of"), "entry"), "0x1420");
                Bench.check(functions.getFunctionAt(code.getAddress(0x106)).isThunk(), "a plain function");
                // A target that is no function is made one.
                Bench.same(create(b, "0x10B").getAsJsonObject("thunk_of").toString().contains("\"created\":true"), true);
                Bench.same(create(b, "0x120").has("thunk_of"), false);
                // With a name the thunk is made first; a target past the page, and one inside a body.
                b.program.getMemory().setBytes(code.getAddress(0x130), new byte[] { (byte) 0x90, 0x08, 0x50, 0x41, 0x00 });
                b.program.getMemory().setBytes(code.getAddress(0x138), new byte[] { (byte) 0x90, 0x7F, 0x00, 0x41, 0x00 });
                b.program.getMemory().setBytes(code.getAddress(0x140), new byte[] { (byte) 0x90, 0x08, 0x41, 0x41, 0x00 });
                b.program.getMemory().setBytes(ExportCode.addressMap.at(b.program, 0x1440), new byte[] { 0x00, 0x00, 0x22 });
                create(b, "0x1440");
                JsonObject named = b.owner("/v1/create/function", "createFunction", Bench.body("address", "0x130", "name", "ByName", "reason", "a row's own"));
                Bench.same(Bench.text(named.getAsJsonObject("thunk_of"), "entry"), "0x1450");
                Bench.has(Bench.text(create(b, "0x138"), "row_left_plain"), "outside");
                // Deleted with its target, both come back; a name left at a row goes with the function.
                b.owner("/v1/delete/function", "deleteFunction", Bench.body("address", "0x1420"));
                Bench.check(functions.getFunctionAt(code.getAddress(0x106)) == null, "the row outlived its target");
                Bench.has(create(b, "0x106").getAsJsonObject("thunk_of").toString(), "\"created\":true");
                b.owner("/v1/delete/function", "deleteFunction", Bench.body("address", "0x130"));
                Bench.has(create(b, "0x130").toString(), "thunk_of");
                Bench.hasNot(functions.getFunctionAt(code.getAddress(0x130)).getName(), "ByName");
                var reasons = b.program.getUsrPropertyManager().getStringPropertyMap(Harvest.REASON);
                Bench.check(reasons == null || reasons.getString(code.getAddress(0x130)) == null, "the dropped name's reason stayed");
                b.program.getMemory().setBytes(code.getAddress(0x148), new byte[] { (byte) 0x90, 0x08, 0x60, 0x41, 0x00 });
                new ghidra.app.cmd.disassemble.DisassembleCommand(code.getAddress(0x148), null, true).applyTo(b.program);
                b.program.getListing().createFunction("Mine", code.getAddress(0x148), new ghidra.program.model.address.AddressSet(
                    code.getAddress(0x148), code.getAddress(0x14C)), ghidra.program.model.symbol.SourceType.USER_DEFINED);
                Bench.has(Bench.text(create(b, "0x148"), "row_left_plain"), "Mine");
                b.owner("/v1/delete/function", "deleteFunction", Bench.body("address", "0x148"));
                Bench.same(Bench.text(create(b, "0x148").getAsJsonObject("thunk_of"), "entry"), "0x1460");
                // A page at its own address, seen through the window at a shift: DPTR past the window is no target.
                b.program.getMemory().setBytes(code.getAddress(0x210), new byte[] { 0x22 });
                b.program.getMemory().setBytes(code.getAddress(0xC00), returns);
                b.program.getMemory().setBytes(code.getAddress(0x150), new byte[] { (byte) 0x90, 0x08, 0x10, 0x02, 0x02, 0x10 });
                b.program.getMemory().setBytes(code.getAddress(0x158), new byte[] { (byte) 0x90, 0x08, 0x20, 0x02, 0x02, 0x10 });
                b.program.getMemory().setBytes(code.getAddress(0x160), new byte[] { (byte) 0x90, 0x0C, 0x20, 0x02, 0x02, 0x10 });
                create(b, "0xC10");
                create(b, "0x150");
                functions.getFunctionAt(code.getAddress(0x150)).setThunkedFunction(functions.getFunctionAt(code.getAddress(0xC10)));
                Bench.same(Bench.text(create(b, "0x158").getAsJsonObject("thunk_of"), "entry"), "0xC20");
                Bench.has(Bench.text(create(b, "0x160"), "row_left_plain"), "outside");
                Bench.has(b.refused(null, x -> create(x, "0x140")), "row at 0x140");
            } finally {
                ExportCode.addressMap = ExportCode.AddressMap.IDENTITY;
                b.program.endTransaction(transaction, true);
            }
        });
        bench.test("8051 fields the two compilers place apart are refused", b -> {
            b.refused("invalid", x -> x.define("typedef struct _M { unsigned char A:3; unsigned short B:3; } M;"));
            b.refused("invalid", x -> x.define("typedef union _U { unsigned char A:3; unsigned char All; } U;"));
        });
        return bench;
    }

    /** Bits without a name print without one, `G` stands at `bit` (-1: not asked), and the printed C is the same type. */
    private static void unnamed(Bench bench, String members, int bit) {
        bench.test(bench.program.getLanguageID() + " unnamed bits: " + members, b -> {
            b.define("typedef struct _UN { " + members + " } UN;");
            JsonObject held = b.held("UN"), field = Bench.row(held, "fields", "G");
            int at = Integer.decode(Bench.text(field, "offset")) * 8 + Bench.number(field, "bit_offset");
            if (bit >= 0) Bench.same(at, bit);
            String printed = Bench.text(held, "c");
            Bench.hasNot(printed, "field");
            JsonObject back = b.define(printed);
            Bench.check(back.get("unchanged").getAsBoolean(), printed + " " + back);
        });
    }
}
