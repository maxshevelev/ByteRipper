import com.google.gson.JsonObject;

import java.io.File;

/**
 * A shared type is a library's (`Design/TOOL_CONTRACTS.md` §16.1): L1–L3
 * between two owners and one shared archive. The writer is another module,
 * whose program the cases leave as they find it by using a name of their own.
 */
final class SharedTypeCases {
    private SharedTypeCases() { }

    private static final String WRITER = "aa".repeat(32), MODULE = "bb".repeat(32);

    static Bench x64(File types) throws Exception {
        Bench writer = new Bench("x86:LE:64:default", 0x1000, new byte[0x1000], types);
        writer.module(WRITER);
        byte[] code = new byte[0x1000];
        // MOV ECX,0x1c2 at 0x1000, for the equates.
        code[0] = (byte) 0xB9; code[1] = (byte) 0xC2; code[2] = 0x01;
        Bench bench = new Bench("x86:LE:64:default", 0x1000, code, types);
        bench.module(MODULE);

        bench.test("L1 a type without a library is not shared", b -> {
            File archive = b.newArchive();
            b.shareIn(archive);
            b.define("typedef struct _LA { int A; } LA;");
            Object merge = b.mergeTypes(false);
            Bench.same(Bench.list(merge, "unlabelled"), "[LA, _LA]");
            Bench.same(Bench.list(merge, "added"), "[]");
        });
        bench.test("L1 a type shared with its library keeps it", b -> {
            File archive = b.newArchive();
            b.shareIn(archive);
            b.type("{\"c\": \"typedef struct _LB { int A; } LB;\", \"library\": \"amd\"}");
            Object merge = b.mergeTypes(false);
            Bench.same(Bench.list(merge, "unlabelled"), "[]");
            Bench.has(Bench.list(merge, "added"), "LB");
            Bench.same(Bench.library(archive, "LB"), "amd");
        });
        bench.test("L1 a library is one of the list or a board", b -> {
            b.refused("invalid", x -> x.type("{\"c\": \"typedef struct _LC { int A; } LC;\", \"library\": \"acme\"}"));
            b.type("{\"c\": \"typedef struct _LC { int A; } LC;\", \"library\": \"board:NM-D562\"}");
        });
        bench.test("L1 a standard's and a core vendor's types have libraries of their own", b -> {
            b.type("{\"c\": \"typedef struct _LK { int A; } LK;\", \"library\": \"andes\"}");
            b.type("{\"c\": \"typedef struct _LJ { int A; } LJ;\", \"library\": \"standard:i8042\"}");
            b.refused("invalid", x -> x.type("{\"c\": \"typedef struct _LH { int A; } LH;\", \"library\": \"standard:\"}"));
        });
        if (types != null) bench.test("L1 an EDK2 header's name with another layout is not shared as EDK2's", b -> {
            File archive = b.newArchive();
            b.shareIn(archive);
            b.type("{\"c\": \"typedef struct _EFI_PEI_NOTIFY_DESCRIPTOR { int Wrong; } EFI_PEI_NOTIFY_DESCRIPTOR;\", "
                + "\"library\": \"amd\"}");
            Object merge = b.mergeTypes(false);
            Bench.has(Bench.list(merge, "layoutRefused"), "EFI_PEI_NOTIFY_DESCRIPTOR");
            Bench.hasNot(Bench.list(merge, "added"), "EFI_PEI_NOTIFY_DESCRIPTOR");
        });
        bench.test("L1 a type the archive holds with no record takes the library a publish names", b -> {
            File archive = shared(writer, b, "typedef struct _LM { int A; } LM;");
            File origins = new File(archive.getPath() + ".origin.json");
            JsonObject all = com.google.gson.JsonParser.parseString(
                java.nio.file.Files.readString(origins.toPath())).getAsJsonObject();
            all.remove("LM");
            all.remove("_LM");
            java.nio.file.Files.writeString(origins.toPath(), all.toString());
            b.define("typedef struct _LM { int A; } LM;");
            b.type(Bench.body("name", "LM", "library", "edk2"));
            Object merge = b.mergeTypes(false);
            Bench.same(Bench.list(merge, "conflicts"), "[]");
            Bench.same(Bench.library(archive, "LM"), "edk2");
        });
        bench.test("L1 an unrecorded type is named only by a copy the same as the archive's, and recorded", b -> {
            File archive = shared(writer, b, "typedef struct _LN { int A; } LN;");
            File origins = new File(archive.getPath() + ".origin.json");
            JsonObject all = com.google.gson.JsonParser.parseString(
                java.nio.file.Files.readString(origins.toPath())).getAsJsonObject();
            all.remove("LN");
            all.remove("_LN");
            java.nio.file.Files.writeString(origins.toPath(), all.toString());
            b.define("typedef struct _LN { int A; } LN;");
            b.type("{\"name\": \"LN\", \"library\": \"edk2\", \"comments\": {\"A\": \"another text\"}}");
            b.mergeTypes(false);
            Bench.same(Bench.library(archive, "LN"), "");
            all = com.google.gson.JsonParser.parseString(
                java.nio.file.Files.readString(origins.toPath())).getAsJsonObject();
            Bench.check(all.has("_LN") && !all.getAsJsonObject("_LN").has("module"), all);
        });
        bench.test("L6 an unrecorded EDK2 header's type is edk2's, and a scalar gets no record", b -> {
            File archive = shared(writer, b, "typedef struct _LO { EFI_GUID Guid; UINT32 Count; } LO;");
            File origins = new File(archive.getPath() + ".origin.json");
            JsonObject all = com.google.gson.JsonParser.parseString(
                java.nio.file.Files.readString(origins.toPath())).getAsJsonObject();
            for (String name : new java.util.ArrayList<>(all.keySet())) {
                if (!name.equals("LO") && !name.equals("_LO")) all.remove(name);
            }
            JsonObject stale = new JsonObject();
            stale.addProperty("at", "2026-12-21T00:00:00Z");
            all.add("UINT32", stale);
            java.nio.file.Files.writeString(origins.toPath(), all.toString());
            b.type("{\"c\": \"typedef struct _LP { int A; } LP;\", \"library\": \"amd\"}");
            b.mergeTypes(false);
            Bench.same(Bench.library(archive, "EFI_GUID"), "edk2");
            all = com.google.gson.JsonParser.parseString(
                java.nio.file.Files.readString(origins.toPath())).getAsJsonObject();
            Bench.check(!all.has("UINT32"), all);
        });
        bench.test("L6 a revision needs its library", b -> {
            b.refused("invalid", x -> x.type("{\"c\": \"typedef struct _LQ { int A; } LQ;\", \"revision\": \"r1\"}"));
        });
        bench.test("L6 a library's older revision is kept beside the current one; a name alone never finds it", b -> {
            File archive = shared(writer, b, "typedef struct _LR { int A; int B; } LR;");
            JsonObject old = b.type("{\"c\": \"typedef struct _LR { int A; } LR;\", \"library\": \"intel\", "
                + "\"revision\": \"before B\"}");
            Bench.same(old.get("revision").getAsString(), "before B");
            Bench.has(old.get("path").getAsString(), "/revisions/intel before B/");
            Object merge = b.mergeTypes(false);
            Bench.same(Bench.list(merge, "conflicts"), "[]");
            Bench.has(Bench.list(merge, "added"), "LR @intel before B");
            Bench.same(Bench.library(archive, "LR @intel before B"), "intel");
            writer.shareIn(archive);
            JsonObject seen = writer.definition("LR");
            Bench.has(seen.get("shared").toString(), "\"B\"");
            Bench.has(seen.get("revisions").toString(), "intel before B");
        });
        bench.test("L6 a revision is taken only by asking for it", b -> {
            File archive = shared(writer, b, "typedef struct _LS { int A; int B; } LS;");
            Bench bench2 = b;
            bench2.type("{\"c\": \"typedef struct _LS { int A; } LS;\", \"library\": \"intel\", \"revision\": \"r1\"}");
            bench2.mergeTypes(false);
            writer.shareIn(archive);
            writer.type(Bench.body("name", "LS", "take_shared", true));
            Bench.has(writer.c("LS"), "B;");
            writer.type(Bench.body("name", "LS", "take_shared", true, "revision", "intel r1"));
            Bench.hasNot(writer.c("LS"), "B;");
            // The definition says the revision held (§16.1 L6), which a proposal is compared with.
            Bench.same(Bench.text(writer.definition("LS").getAsJsonObject("program"), "revision"), "intel r1");
            writer.type(Bench.body("name", "LS", "take_shared", true));
            Bench.same(Bench.text(writer.definition("LS").getAsJsonObject("program"), "revision"), "");
        });
        bench.test("L2 a change of a taken type is checked and its text answered, and the program is left as it was", b -> {
            shared(writer, b, "typedef struct _LT { int A; } LT;");
            b.type(Bench.body("name", "LT", "take_shared", true));
            String before = b.c("LT");
            JsonObject checked = b.owner("/v1/type/check", "checkType",
                Bench.body("c", "typedef struct _LT { int Count; // how many entries follow\n} LT;"));
            Bench.has(checked.getAsJsonObject("texts").get("LT").getAsString(), "Count; // how many entries follow");
            Bench.same(b.c("LT"), before);
            b.refused("unknown_type", x -> b.owner("/v1/type/check", "checkType",
                Bench.body("c", "typedef struct _LT { NO_SUCH_TYPE A; } LT;")));
        });
        bench.test("L6 a type taken at a revision stays that revision when the module refreshes its taken types", b -> {
            File archive = shared(writer, b, "typedef struct _LU { int A; int B; } LU;");
            writer.type("{\"c\": \"typedef struct _LU { int A; } LU;\", \"library\": \"intel\", \"revision\": \"r1\"}");
            writer.mergeTypes(false);
            b.shareIn(archive);
            b.type(Bench.body("name", "LU", "take_shared", true));
            Bench.has(b.c("LU"), "B;");
            b.type(Bench.body("name", "LU", "take_shared", true, "revision", "intel r1"));
            Bench.hasNot(b.c("LU"), "B;");
            JsonObject refreshed = b.owner("/v1/types/refresh", "refreshTaken", new JsonObject());
            Bench.check(!refreshed.has("updated"), "the revision is not put back to the current type: " + refreshed);
            Bench.hasNot(b.c("LU"), "B;");
            b.type(Bench.body("name", "LU", "take_shared", true));
            Bench.has(b.c("LU"), "B;");
            refreshed = b.owner("/v1/types/refresh", "refreshTaken", new JsonObject());
            Bench.check(!refreshed.has("updated"), "the current type taken back stays current: " + refreshed);
        });
        bench.test("L2 an agreed change of a taken type is the module's again, offered with its structure's tag", b -> {
            shared(writer, b, "typedef struct _LY { int A; } LY;");
            b.type(Bench.body("name", "LY", "take_shared", true));
            JsonObject texts = new JsonObject();
            texts.addProperty("LY", "typedef struct _LY { int Count; } LY;");
            JsonObject body = new JsonObject();
            body.add("types", texts);
            b.owner("/v1/types/restore", "restoreOwn", body);
            Bench.has(b.c("LY"), "Count");
            Object merge = b.mergeTypes(false);
            Bench.same(Bench.list(merge, "conflicts"), "[LY, _LY]");
            Bench.has(b.own(), "LY");
            Bench.hasNot(b.taken(), "LY");
        });
        bench.test("L2 a type an applied change of a taken type made the module's is taken again", b -> {
            shared(writer, b, "typedef struct _LV { int A; } LV;");
            b.define("typedef struct _LV { int A; } LV;");
            JsonObject refreshed = b.owner("/v1/types/refresh", "refreshTaken", Bench.body("retake", Bench.array("LV")));
            Bench.check(refreshed.has("retaken") && refreshed.get("retaken").toString().contains("LV"), "taken again: " + refreshed);
            b.refused("taken_type", x -> x.define("typedef struct _LV { int Other; } LV;"));
        });
        bench.test("L2 a type the module wrote is held once the archive holds it as written", b -> {
            File archive = b.newArchive();
            b.shareIn(archive);
            b.type("{\"c\": \"typedef struct _LW { int A; } LW;\", \"library\": \"amd\"}");
            b.mergeTypes(false);
            b.shareIn(archive);
            JsonObject refreshed = b.owner("/v1/types/refresh", "refreshTaken", new JsonObject());
            Bench.check(refreshed.has("held") && refreshed.get("held").toString().contains("LW"), "held: " + refreshed);
            Bench.has(b.taken(), "LW");
            Bench.hasNot(b.own(), "LW");
            Bench.has(b.refused("taken_type", x -> x.define("typedef struct _LW { int A; int B; } LW;")), "ghidra_type_propose");
        });
        bench.test("L2 a type the module wrote and changed since stays its own, for its writer's change", b -> {
            File archive = b.newArchive();
            b.shareIn(archive);
            b.type("{\"c\": \"typedef struct _LX { int A; } LX;\", \"library\": \"amd\"}");
            b.mergeTypes(false);
            b.define("typedef struct _LX { int A; int B; } LX;");
            b.shareIn(archive);
            JsonObject refreshed = b.owner("/v1/types/refresh", "refreshTaken", new JsonObject());
            Bench.check(!refreshed.toString().contains("\"LX\""), "not held: " + refreshed);
            Bench.has(b.own(), "LX");
            Bench.has(b.c("LX"), "B;");
        });
        bench.test("L2 a held type's writer changes it alone when the server says the way is open", b -> {
            File archive = b.newArchive();
            b.shareIn(archive);
            b.type("{\"c\": \"typedef struct _LZ { int A; } LZ;\", \"library\": \"amd\"}");
            b.mergeTypes(false);
            b.shareIn(archive);
            b.owner("/v1/types/refresh", "refreshTaken", new JsonObject());
            Bench.has(b.taken(), "LZ");
            JsonObject edited = b.type(Bench.body("c", "typedef struct _LZ { int A; int B; } LZ;", "writer_edit", Bench.names("LZ")));
            Bench.has(edited.toString(), "writer_edit");
            Bench.hasNot(b.taken(), "LZ");
            Bench.has(b.own(), "LZ");
        });
        bench.test("L2 the writer's way is open only for the types the server checked", b -> {
            File archive = shared(writer, b, "typedef struct _LY { int A; } LY;");
            b.type(Bench.body("name", "LY", "take_shared", true));
            b.shareIn(archive);
            b.type("{\"c\": \"typedef struct _LX { int A; } LX;\", \"library\": \"amd\"}");
            b.mergeTypes(false);
            b.shareIn(archive);
            b.owner("/v1/types/refresh", "refreshTaken", new JsonObject());
            Bench.has(b.taken(), "LX");
            Bench.has(b.taken(), "LY");
            String c = "typedef struct _LX { int A; int B; } LX; typedef struct _LY { int A; int B; } LY;";
            // Refused before anything changes, naming every held type the C edits.
            Owner.Failure first = null;
            try { b.type(Bench.body("c", c)); } catch (Owner.Failure failure) { first = failure; }
            Bench.check(first != null && "taken_type".equals(first.code), "the edit was not refused");
            Bench.same(String.valueOf(first.extra.get("names")), "[\"LX\",\"LY\"]");
            // The server opened the way for LX only: LY is still another's.
            Bench.has(b.refused("taken_type", x -> x.type(Bench.body("c", c, "writer_edit", Bench.names("LX")))), "LY");
            Bench.has(b.taken(), "LX");
            Bench.has(b.taken(), "LY");
        });
        bench.test("L2 a taken type is not the module's", b -> {
            File archive = shared(writer, b, "typedef struct _LD { int A; } LD;");
            JsonObject took = b.type(Bench.body("name", "LD", "take_shared", true));
            Bench.check(took.has("taken_from_shared"), took);
            Bench.hasNot(b.own(), "LD");
            Bench.has(b.taken(), "LD");
            Object merge = b.mergeTypes(false);
            Bench.same(Bench.list(merge, "conflicts"), "[]");
            Bench.same(Bench.list(merge, "amended"), "[]");
            Bench.same(Bench.library(archive, "LD"), "intel");
        });
        bench.test("L2 a taken type is changed through a proposal, not here", b -> {
            shared(writer, b, "typedef struct _LE { int A; } LE;");
            b.type(Bench.body("name", "LE", "take_shared", true));
            Bench.has(b.refused("taken_type", x -> x.define("typedef struct _LE { int A; int B; } LE;")), "ghidra_type_propose");
            b.refused("taken_type", x -> x.type("{\"name\": \"LE\", \"comments\": {\"A\": \"of A\"}}"));
        });
        bench.test("L2 an equate adds no member to a held enum, and names the one it has", b -> {
            decode(b);
            shared(writer, b, "typedef enum _LQ { LQ_ONE = 1, LQ_MSR = 0x1c2 } LQ;");
            b.type(Bench.body("name", "LQ", "take_shared", true));
            String before = b.c("LQ");
            for (String edit : new String[] {
                "{\"address\": \"0x1000\", \"name\": \"LQ_NEW\", \"enum\": \"LQ\"}",
                "{\"address\": \"0x1000\", \"name\": \"LQ_MSR\", \"enum\": \"LQ\", \"comment\": \"Mine.\"}",
                "{\"address\": \"0x1000\", \"name\": \"LQ_MSR\", \"enum\": \"LQ\", \"enum_comment\": \"Mine.\"}",
                "{\"items\": [{\"address\": \"0x1000\", \"name\": \"LQ_NEW\", \"enum\": \"LQ\"}]}"}) {
                Bench.has(b.refused("taken_type", x -> equate(x, edit)), "ghidra_type_propose");
            }
            Bench.same(b.c("LQ"), before);
            JsonObject named = equate(b, "{\"address\": \"0x1000\", \"name\": \"LQ_MSR\", \"enum\": \"LQ\"}");
            Bench.has(named.toString(), "LQ_MSR");
            listed(b.taken(), "LQ", true);
            listed(b.own(), "LQ", false);
        });
        bench.test("L2 an equate that takes an enum from the archive by its name may not add to it either", b -> {
            decode(b);
            shared(writer, b, "typedef enum _LR { LR_MSR = 0x1c2 } LR;");
            b.refused("taken_type", x -> equate(x, "{\"address\": \"0x1000\", \"name\": \"LR_NEW\", \"enum\": \"LR\"}"));
            listed(b.taken(), "LR", false);
            equate(b, "{\"address\": \"0x1000\", \"name\": \"LR_MSR\", \"enum\": \"LR\"}");
            listed(b.taken(), "LR", true);
        });
        bench.test("L2 the writer's way is open to an equate too", b -> {
            decode(b);
            shared(writer, b, "typedef enum _LWE { LWE_ONE = 1 } LWE;");
            b.type(Bench.body("name", "LWE", "take_shared", true));
            JsonObject edited = equate(b, "{\"address\": \"0x1000\", \"name\": \"LWE_MSR\", \"enum\": \"LWE\", \"writer_edit\": [\"LWE\"]}");
            Bench.has(edited.toString(), "writer_edit_note");
            listed(b.own(), "LWE", true);
            listed(b.taken(), "LWE", false);
        });
        bench.test("L2 an equate's writer edit takes a typedef and its tag off the held list together", b -> {
            decode(b);
            shared(writer, b, "typedef enum _LT { LT_ONE = 1 } LT;");
            b.type(Bench.body("name", "LT", "take_shared", true));
            hold(b, "_LT");
            listed(b.taken(), "_LT", true);
            JsonObject edited = equate(b, "{\"address\": \"0x1000\", \"name\": \"LT_MSR\", \"enum\": \"LT\", \"writer_edit\": [\"LT\", \"_LT\"]}");
            Bench.has(edited.toString(), "writer_edit_note");
            for (String name : new String[] {"LT", "_LT"}) {
                listed(b.own(), name, true);
                listed(b.taken(), name, false);
                Bench.has(b.c(name), "LT_MSR");
            }
        });
        bench.test("L2 the dry run of an equate refuses as the call does, and changes nothing", b -> {
            decode(b);
            shared(writer, b, "typedef enum _LU { LU_ONE = 1 } LU;");
            b.type(Bench.body("name", "LU", "take_shared", true));
            make(b);
            String call = "\"functions\": [\"0x1000\"], \"value\": \"0x1c2\", \"name\": \"LU_MSR\", \"enum\": \"LU\"";
            for (String dry : new String[] {"", ", \"dry_run\": true"}) {
                Bench.has(b.refused("taken_type", x -> equate(x, "{" + call + dry + "}")), "LU_MSR is new");
            }
            JsonObject open = equate(b, "{" + call + ", \"dry_run\": true, \"writer_edit\": [\"LU\"]}");
            Bench.has(open.toString(), "writer_edit_note");
            listed(b.taken(), "LU", true);
        });
        bench.test("L2 a registry entry's equate names a held enum's member and edits nothing", b -> {
            decode(b);
            shared(writer, b, "typedef enum _LO { LO_MSR = 0x1c2 } LO;");
            b.type(Bench.body("name", "LO", "take_shared", true));
            make(b);
            String before = b.c("LO");
            Bench.same(entry(b, "LO_MSR"), "[]");
            Bench.same(b.c("LO"), before);
            listed(b.taken(), "LO", true);
            JsonObject gone = equate(b, "{\"address\": \"0x1000\", \"name\": \"\"}");
            Bench.check(gone.get("removed").getAsBoolean(), "the entry named the constant: " + gone);
            Bench.has(entry(b, "LO_NEW"), "no such member");
            listed(b.taken(), "LO", true);
        });
        bench.test("L3 a publish takes the archive's newer version and says what moved", b -> {
            File archive = shared(writer, b, "typedef struct _LF { int A; } LF;");
            b.type(Bench.body("name", "LF", "take_shared", true));
            writer.define("typedef struct _LF { int A; int B; } LF;");
            writer.mergeTypes(true);
            b.shareIn(archive);
            JsonObject refreshed = b.owner("/v1/types/refresh", "refreshTaken", new JsonObject());
            JsonObject row = Bench.row(refreshed, "updated", "LF");
            Bench.check(row != null && row.get("layout_changed").getAsBoolean(), refreshed);
            Bench.has(b.c("LF"), "B;");
            Bench.has(b.taken(), "LF");
        });
        bench.test("L3 a name withdrawn as a library's type says which, to the module that held it", b -> {
            File archive = shared(writer, b, "typedef struct _LQ { int A; } LQ;");
            b.type(Bench.body("name", "LQ", "take_shared", true));
            writer.shareIn(archive);
            writer.type(Bench.body("name", "LQ", "delete", true, "shared", true, "reason",
                "EDK2's PEI_CORE_FV_HANDLE, MdeModulePkg/Core/Pei/PeiMain.h", "is", "PEI_CORE_FV_HANDLE"));
            b.shareIn(archive);
            JsonObject refreshed = b.owner("/v1/types/refresh", "refreshTaken", new JsonObject());
            Bench.has(refreshed.get("returned").toString(), "LQ");
            Bench.check(refreshed.has("returned_as")
                && refreshed.getAsJsonObject("returned_as").get("LQ").getAsString().equals("PEI_CORE_FV_HANDLE"), refreshed);
            Bench.has(b.own(), "LQ");
            Object merge = b.mergeTypes(false);
            Bench.hasNot(Bench.list(merge, "added"), "LQ");
        });
        bench.test("L3 a newer version that renames a field says old and new", b -> {
            File archive = shared(writer, b, "typedef struct _LL { int A; } LL;");
            b.type(Bench.body("name", "LL", "take_shared", true));
            writer.define("typedef struct _LL { int Count; } LL;");
            writer.mergeTypes(true);
            b.shareIn(archive);
            JsonObject refreshed = b.owner("/v1/types/refresh", "refreshTaken", new JsonObject());
            JsonObject row = Bench.row(refreshed, "updated", "LL");
            Bench.check(row != null && row.has("renamed_fields")
                && row.get("renamed_fields").toString().contains("A -> Count"), refreshed);
        });
        bench.test("L3 the same version is no write", b -> {
            shared(writer, b, "typedef struct _LG { int A; } LG;");
            b.type(Bench.body("name", "LG", "take_shared", true));
            long before = b.writes();
            JsonObject refreshed = b.owner("/v1/types/refresh", "refreshTaken", new JsonObject());
            Bench.check(!refreshed.has("updated"), refreshed);
            Bench.same(b.writes(), before);
        });
        bench.test("L3 a taken type the archive no longer holds is the module's again", b -> {
            shared(writer, b, "typedef struct _LH { int A; } LH;");
            b.type(Bench.body("name", "LH", "take_shared", true));
            b.shareIn(b.emptyArchive());
            JsonObject refreshed = b.owner("/v1/types/refresh", "refreshTaken", new JsonObject());
            Bench.has(String.valueOf(refreshed.get("returned")), "LH");
            Bench.has(b.own(), "LH");
            Bench.hasNot(b.taken(), "LH");
        });
        bench.test("L5 an own type the archive holds as another's, the same, is taken", b -> {
            shared(writer, b, "typedef struct _LI { int A; } LI;");
            b.define("typedef struct _LI { int A; } LI;");
            b.call("published");  // held before L2: published since
            Bench.has(b.own(), "LI");
            JsonObject refreshed = b.owner("/v1/types/refresh", "refreshTaken", new JsonObject());
            Bench.has(String.valueOf(refreshed.get("adopted")), "LI");
            Bench.check(!refreshed.has("diverged"), refreshed);
            Bench.hasNot(b.own(), "LI");
            Bench.has(b.taken(), "LI");
        });
        bench.test("L5 a dry run says what the refresh would do and writes nothing; migrate false leaves own copies", b -> {
            shared(writer, b, "typedef struct _LL { int A; } LL;");
            b.define("typedef struct _LL { int A; int B; } LL;");
            b.call("published");
            long before = b.writes();
            JsonObject dry = Bench.body("dry_run", true);
            JsonObject seen = b.owner("/v1/types/refresh", "refreshTaken", dry);
            JsonObject row = Bench.row(seen, "diverged", "LL");
            Bench.check(row != null, seen);
            Bench.has(row.get("module_c").getAsString(), "B;");
            Bench.has(b.own(), "LL");
            Bench.hasNot(b.taken(), "LL");
            Bench.same(b.writes(), before);
            JsonObject kept = b.owner("/v1/types/refresh", "refreshTaken", Bench.body("migrate", false));
            Bench.check(!kept.has("diverged") && !kept.has("adopted"), kept);
            Bench.has(b.own(), "LL");
        });
        bench.test("L5 a type the review defined since its last publish is not migrated", b -> {
            shared(writer, b, "typedef struct _LK { int A; } LK;");
            b.define("typedef struct _LK { int A; int B; } LK;");
            JsonObject refreshed = b.owner("/v1/types/refresh", "refreshTaken", new JsonObject());
            Bench.check(!refreshed.has("diverged") && !refreshed.has("adopted"), refreshed);
            Bench.has(b.own(), "LK");
            Bench.has(b.c("LK"), "B;");
            b.call("published");
            refreshed = b.owner("/v1/types/refresh", "refreshTaken", new JsonObject());
            Bench.check(Bench.row(refreshed, "diverged", "LK") != null, refreshed);
        });
        bench.test("L5 another text is answered unchanged, taken by adopt, the module's again by restore", b -> {
            shared(writer, b, "typedef struct _LJ { int A; } LJ;");
            b.define("typedef struct _LJ { int A; int B; } LJ;");
            b.call("published");
            JsonObject refreshed = b.owner("/v1/types/refresh", "refreshTaken", new JsonObject());
            JsonObject row = Bench.row(refreshed, "diverged", "LJ");
            Bench.check(row != null && row.get("origin").getAsString().equals(WRITER), refreshed);
            Bench.has(row.get("module_c").getAsString(), "B;");
            Bench.hasNot(row.get("shared_c").getAsString(), "B;");
            Bench.has(b.own(), "LJ");
            Bench.has(b.c("LJ"), "B;");

            JsonObject names = new JsonObject();
            com.google.gson.JsonArray list = new com.google.gson.JsonArray();
            list.add("LJ");
            list.add("_LJ");
            names.add("names", list);
            // A publish's own steps: a publish refused after them leaves no
            // write the review did not make (Coder2's review, MEDIUM-1).
            long before = b.writes();
            b.owner("/v1/types/adopt", "adoptShared", names);
            Bench.same(b.writes(), before);
            Bench.has(b.taken(), "LJ");
            Bench.hasNot(b.own(), "LJ");
            Bench.hasNot(b.c("LJ"), "B;");

            JsonObject texts = new JsonObject();
            texts.addProperty("LJ", row.get("module_c").getAsString());
            JsonObject restore = new JsonObject();
            restore.add("types", texts);
            b.owner("/v1/types/restore", "restoreOwn", restore);
            Bench.same(b.writes(), before);
            Bench.hasNot(b.taken(), "LJ");
            Bench.has(b.own(), "LJ");
            Bench.has(b.c("LJ"), "B;");
        });
        return bench;
    }

    /**
     * An EC group's archive (§16.1 L5): a board's type that differs is the
     * module's own, an edit of a held one included, never refused.
     */
    static Bench nds32() throws Exception {
        Bench writer = new Bench("NDS32:LE:32:default", 0x1000, new byte[0x1000], null);
        writer.module(WRITER);
        byte[] code = new byte[0x1000];
        // movi55 a0,1 at 0x1000, for the equates.
        code[0] = (byte) 0x84; code[1] = 0x01;
        Bench bench = new Bench("NDS32:LE:32:default", 0x1000, code, null);
        bench.module(MODULE);

        bench.test("L5 an equate that adds to a held enum makes it the EC module's own, one that names does not", b -> {
            decode(b);
            shared(writer, b, "typedef enum _EQ { EQ_ONE = 1, EQ_TWO = 2 } EQ;");
            b.type(Bench.body("name", "EQ", "take_shared", true));
            JsonObject named = equate(b, "{\"address\": \"0x1000\", \"name\": \"EQ_ONE\", \"enum\": \"EQ\"}");
            Bench.hasNot(named.toString(), "no_longer_shared");
            listed(b.taken(), "EQ", true);
            JsonObject edited = equate(b, "{\"address\": \"0x1000\", \"name\": \"EQ_ONE\", \"enum\": \"EQ\", \"comment\": \"This board's.\"}");
            Bench.has(edited.toString(), "no_longer_shared");
            Bench.has(edited.toString(), "ghidra_type_propose");
            listed(b.taken(), "EQ", false);
            listed(b.own(), "EQ", true);
            JsonObject refreshed = b.owner("/v1/types/refresh", "refreshTaken", new JsonObject());
            // `diverged` names it, as any own type the archive holds otherwise.
            Bench.check(!String.valueOf(refreshed.get("updated")).contains("\"EQ\""), "the edit is put back: " + refreshed);
            Bench.has(b.c("EQ"), "This board's.");
        });
        bench.test("L5 an EC module's edit of a held type makes it its own, and says so", b -> {
            File archive = shared(writer, b, "typedef struct _EA { int A; } EA;");
            b.type(Bench.body("name", "EA", "take_shared", true));
            Bench.has(b.taken(), "EA");
            JsonObject edited = b.define("typedef struct _EA { int A; int B; } EA;");
            Bench.has(edited.toString(), "no_longer_shared");
            Bench.hasNot(b.taken(), "EA");
            Bench.has(b.own(), "EA");
            JsonObject refreshed = b.owner("/v1/types/refresh", "refreshTaken", new JsonObject());
            Bench.check(!refreshed.toString().contains("\"EA\""), "the edit is not put back: " + refreshed);
            Bench.has(b.c("EA"), "B;");
            Object merge = b.mergeTypes(false);
            Bench.has(Bench.list(merge, "conflicts"), "EA");
            writer.shareIn(archive);
            Bench.hasNot(writer.definition("EA").get("shared").toString(), "\"B\"");
        });
        bench.test("L5 an EC module's comment on a held type makes it its own", b -> {
            shared(writer, b, "typedef struct _EB { int A; } EB;");
            b.type(Bench.body("name", "EB", "take_shared", true));
            JsonObject edited = b.type("{\"name\": \"EB\", \"comments\": {\"A\": \"the chip's status\"}}");
            Bench.has(edited.toString(), "no_longer_shared");
            Bench.hasNot(b.taken(), "EB");
        });
        return bench;
    }

    private static ghidra.program.model.listing.Function make(Bench b) throws Exception {
        ghidra.program.model.listing.Program program = (ghidra.program.model.listing.Program) b.get("program");
        ghidra.program.model.address.Address at = program.getAddressFactory().getDefaultAddressSpace().getAddress(0x1000);
        int change = program.startTransaction("case");
        new ghidra.app.cmd.function.CreateFunctionCmd(at).applyTo(program);
        program.endTransaction(change, true);
        return program.getFunctionManager().getFunctionAt(at);
    }

    /** Whether the list, as Bench prints it, has that name whole: `LT` is no part of `_LT`. */
    private static void listed(String list, String name, boolean there) {
        boolean has = java.util.Arrays.asList(list.replaceAll("[\\[\\]]", "").split(", ")).contains(name);
        Bench.check(has == there, name + (there ? " is not in " : " is in ") + list);
    }

    private static void hold(Bench b, String name) throws Exception {
        ghidra.program.model.listing.Program program = (ghidra.program.model.listing.Program) b.get("program");
        int change = program.startTransaction("case");
        Harvest.recordTaken(program, name);
        program.endTransaction(change, true);
    }

    /** A registry entry's equate, with a comment that is not the enum's, applied; its differences. */
    private static String entry(Bench b, String member) throws Exception {
        ghidra.program.model.listing.Program program = (ghidra.program.model.listing.Program) b.get("program");
        JsonObject entry = com.google.gson.JsonParser.parseString("{\"equates\": [{\"name\": \"" + member
            + "\", \"value\": \"0x1c2\", \"enum\": \"LO\", \"comment\": \"The entry's.\", \"uses\": [[\"+0x0\", 1]]}]}").getAsJsonObject();
        com.google.gson.JsonArray differences = new com.google.gson.JsonArray();
        int change = program.startTransaction("case");
        b.call("applyEntryEquates", make(b), entry, differences);
        program.endTransaction(change, true);
        return differences.toString();
    }

    /** The instruction at 0x1000, which the equates name. */
    private static void decode(Bench b) throws Exception {
        ghidra.program.model.listing.Program program = (ghidra.program.model.listing.Program) b.get("program");
        int change = program.startTransaction("case");
        new ghidra.app.cmd.disassemble.DisassembleCommand(program.getAddressFactory().getDefaultAddressSpace()
            .getAddress(0x1000), null, true).applyTo(program);
        program.endTransaction(change, true);
    }

    private static JsonObject equate(Bench b, String json) throws Exception {
        return b.owner("/v1/set/equate", "setEquate", com.google.gson.JsonParser.parseString(json).getAsJsonObject());
    }

    /** A new archive holding `c` as the writer's, of the library intel, that `bench` reads. */
    private static File shared(Bench writer, Bench bench, String c) throws Exception {
        File archive = bench.newArchive();
        writer.shareIn(archive);
        JsonObject body = Bench.body("c", c, "library", "intel");
        writer.type(body);
        Object merge = writer.mergeTypes(false);
        Bench.check(Bench.list(merge, "unlabelled").equals("[]"), "the writer's type has no library");
        bench.shareIn(archive);
        return archive;
    }
}
