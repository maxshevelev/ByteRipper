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
        for (String c : new String[] {"typedef enum _LTD { LTD_A = 1 } LTD;", "typedef struct _LTD { int A; } LTD;"}) {
            String kind = c.contains("enum") ? "an enum" : "a structure";
            for (String called : new String[] {"LTD", "_LTD"}) {
                bench.test("L2 a writer's description of " + kind + " held under both names stays, said of " + called, b -> {
                    heldTwice(writer, b, c);
                    Bench.same(String.valueOf(b.failure("taken_type", x -> x.type(Bench.body("name", called,
                        "description", "Mine."))).extra.get("names")), called.equals("LTD") ? "[\"LTD\",\"_LTD\"]" : "[\"_LTD\",\"LTD\"]");
                    b.type(Bench.body("name", called, "description", "Mine.", "writer_edit", Bench.names("LTD", "_LTD")));
                    stays(b, "Mine.");
                });
            }
            bench.test("L2 a writer's new text of " + kind + " held under both names stays, defined by its tag alone", b -> {
                heldTwice(writer, b, c);
                b.type(Bench.body("c", c.contains("enum") ? "enum _LTD { LTD_A = 1, LTD_B = 2 };" : "struct _LTD { int A; int LTD_B; };",
                    "writer_edit", Bench.names("LTD", "_LTD")));
                stays(b, "LTD_B");
            });
        }
        bench.test("L2 a type whose name is another's with an underline is not held with it", b -> {
            shared(writer, b, "typedef struct _LTE { int A; } LTE;");
            b.type(Bench.body("name", "LTE", "take_shared", true));
            b.define("struct _LTF { int Other; };");
            shared(writer, b, "typedef int LTF;");
            hold(b, "_LTF");
            b.define("typedef int LTF;");
            listed(b.taken(), "_LTF", true);
        });
        bench.test("L2 a function pointer's typedef is taken in the place of the program's own", b -> {
            File archive = shared(writer, b, "typedef int (*LFP)(int A);");
            b.shareIn(b.emptyArchive());
            b.define("typedef int (*LFP)(int A, int Wrong);");
            b.define("typedef struct _LFU { LFP Call; } LFU;");
            b.shareIn(archive);
            b.type(Bench.body("name", "LFP", "take_shared", true));
            Bench.hasNot(b.c("LFP"), "Wrong");
            alone(b, "LFP");
            Bench.has(b.c("LFU"), "LFP");
        });
        bench.test("L2 a type of another kind than the program's own is refused by name", b -> {
            File archive = shared(writer, b, "typedef int (*LFK)(int A);");
            b.shareIn(b.emptyArchive());
            b.define("typedef struct _LFK { int Mine; } LFK;");
            b.shareIn(archive);
            String before = b.c("LFK");
            Bench.check(b.failure(null, x -> x.type(Bench.body("name", "LFK", "take_shared", true))).status == 409, "not a refusal");
            Bench.same(b.c("LFK"), before);
        });
        bench.test("L2 a type taken over the program's own leaves the types it is made of", b -> {
            File archive = shared(writer, b, "typedef int (*LFM)(int A); typedef struct _LFS { LFM Call; int More; struct _LFS *Next; } LFS;");
            b.shareIn(b.emptyArchive());
            b.define("typedef int (*LFM)(int A, int Mine); typedef struct _LFS { LFM Call; } LFS;");
            b.shareIn(archive);
            b.type(Bench.body("name", "LFS", "take_shared", true));
            Bench.has(b.c("LFS"), "More");
            Bench.has(b.c("LFM"), "Mine");
            alone(b, "LFM");
            alone(b, "LFS");
            alone(b, "_LFS");
        });
        bench.test("L3 a function pointer's newer version comes with the others", b -> {
            File archive = shared(writer, b, "typedef int (*LFR)(int A); typedef struct _LFT { int A; } LFT;");
            b.type(Bench.body("name", "LFR", "take_shared", true));
            b.type(Bench.body("name", "LFT", "take_shared", true));
            writer.define("typedef int (*LFR)(int A, int Newer); typedef struct _LFT { int A; int Newer; } LFT;");
            writer.mergeTypes(true);
            b.shareIn(archive);
            JsonObject refreshed = b.owner("/v1/types/refresh", "refreshTaken", new JsonObject());
            Bench.check(Bench.row(refreshed, "updated", "LFR") != null, refreshed);
            Bench.has(b.c("LFR"), "Newer");
            Bench.has(b.c("LFT"), "Newer");
            alone(b, "LFR");
        });
        bench.test("L2 a type is taken where a copy Ghidra set aside is the archive's already", b -> {
            File archive = shared(writer, b, "typedef struct _KA { int A; int B; } KA;");
            b.shareIn(b.emptyArchive());
            b.define("typedef struct _KA { int Mine; } KA;");
            aside(b, writer, "_KA");
            b.shareIn(archive);
            b.type(Bench.body("name", "KA", "take_shared", true));
            Bench.has(b.c("KA"), "B;");
            Bench.check(b.definition("KA").get("same").getAsBoolean(), b.definition("KA"));
        });
        bench.test("L3 a typedef of a pointer is not taken again when its structure changes", b -> {
            File archive = shared(writer, b, "typedef struct _KB { int A; } KB; typedef struct _KB *PKB;");
            for (String name : new String[] {"KB", "PKB"}) b.type(Bench.body("name", name, "take_shared", true));
            writer.define("typedef struct _KB { int A; int B; } KB;");
            writer.mergeTypes(true);
            b.shareIn(archive);
            JsonObject refreshed = b.owner("/v1/types/refresh", "refreshTaken", new JsonObject());
            Bench.check(Bench.row(refreshed, "updated", "KB") != null && Bench.row(refreshed, "updated", "PKB") == null
                && !refreshed.has("not_taken"), refreshed);
        });
        bench.test("L2 a typedef takes the archive's target", b -> {
            File archive = shared(writer, b, "typedef unsigned short KT; typedef unsigned char KY[16];");
            b.shareIn(b.emptyArchive());
            b.define("typedef unsigned int KT; typedef unsigned char KY[8]; typedef struct _KU { KT One; } KU;");
            b.shareIn(archive);
            for (String name : new String[] {"KT", "KY"}) {
                b.type(Bench.body("name", name, "take_shared", true));
                Bench.check(b.definition(name).get("same").getAsBoolean(), b.definition(name));
                alone(b, name);
            }
            Bench.has(b.c("KU"), "KT One");
        });
        bench.test("L3 a type that cannot be taken is named, and the others are", b -> {
            File archive = shared(writer, b, "typedef struct _KM { int A; } KM; typedef struct _KN { KM Part; } KN; typedef struct _KO { int A; } KO;");
            b.shareIn(b.emptyArchive());
            b.define("typedef struct _KM { int Mine; } KM;");
            b.shareIn(archive);
            for (String name : new String[] {"KN", "KO"}) b.type(Bench.body("name", name, "take_shared", true));
            writer.define("typedef struct _KM { int A; int B; } KM; typedef struct _KN { KM Part; int C; } KN; typedef struct _KO { int A; int D; } KO;");
            writer.mergeTypes(true);
            b.shareIn(archive);
            String before = b.c("KN");
            JsonObject refreshed = b.owner("/v1/types/refresh", "refreshTaken", new JsonObject());
            Bench.same(Bench.text(Bench.row(refreshed, "not_taken", "KN"), "member"), "KM");
            Bench.check(Bench.row(refreshed, "updated", "KO") != null, refreshed);
            Bench.same(b.c("KN"), before);
        });
        bench.test("L3 a structure waits for the member it holds, held too", b -> {
            File archive = shared(writer, b, "typedef struct _KP { int A; } KP; typedef struct _KH { KP Part; } KH;");
            for (String name : new String[] {"KH", "KP"}) b.type(Bench.body("name", name, "take_shared", true));
            writer.define("typedef struct _KP { int A; int B; } KP; typedef struct _KH { KP Part; int C; } KH;");
            writer.mergeTypes(true);
            b.shareIn(archive);
            JsonObject refreshed = b.owner("/v1/types/refresh", "refreshTaken", new JsonObject());
            Bench.check(!refreshed.has("not_taken"), refreshed);
            Bench.check(b.definition("KH").get("same").getAsBoolean() && b.definition("KP").get("same").getAsBoolean(), refreshed);
        });
        bench.test("L3 a version that renames parameters only is taken, once", b -> {
            File archive = shared(writer, b, "typedef int (*KQ)(int First);");
            b.type(Bench.body("name", "KQ", "take_shared", true));
            renameParameter(archive, "KQ", "Count");
            b.shareIn(archive);
            Bench.has(b.definition("KQ").get("shared").toString(), "Count");
            b.owner("/v1/types/refresh", "refreshTaken", new JsonObject());
            Bench.has(b.c("KQ"), "Count");
            Bench.check(!b.owner("/v1/types/refresh", "refreshTaken", new JsonObject()).has("updated"), "taken twice");
        });
        bench.test("L2 the module's own structure and enum stand by value under a type taken", b -> {
            File archive = shared(writer, b, "typedef struct _KV { int A; } KV; typedef enum _KE { KE_A = 1 } KE;"
                + " typedef struct _KW { KV One; KE Two; int More; } KW;");
            b.shareIn(b.emptyArchive());
            b.define("typedef struct _KV { int Mine; } KV; typedef enum _KE { KE_MINE = 1 } KE; typedef struct _KW { KV One; } KW;");
            b.shareIn(archive);
            JsonObject took = b.type(Bench.body("name", "KW", "take_shared", true));
            Bench.has(b.c("KV"), "Mine");
            Bench.has(b.c("KE"), "KE_MINE");
            Bench.has(took.toString(), "\"members_differ\":[\"KV\",\"KE\"]");
            JsonObject now = b.definition("KW");
            Bench.check(now.get("same").getAsBoolean() && now.has("members_differ"), now);
        });
        bench.test("L2 a taken structure keeps its bit fields and its padding", b -> {
            String c = "typedef enum _KI { KI_OFF = 0, KI_ON = 1 } KI;"
                + " typedef struct _KX { unsigned int Low:3; unsigned int High:5; unsigned char Tail; unsigned int Far; struct _KX *Next; } KX;";
            File archive = shared(writer, b, c);
            b.shareIn(b.emptyArchive());
            b.define("typedef struct _KX { int Mine; } KX;");
            b.shareIn(archive);
            b.type(Bench.body("name", "KX", "take_shared", true));
            Bench.same(b.c("KX"), writer.c("KX"));
        });
        bench.test("L2 a placeholder takes the archive's type, whatever kind it is", b -> {
            File archive = shared(writer, b, "typedef struct _KR { int A; } KR; typedef int (*KS)(int A);");
            b.shareIn(b.emptyArchive());
            b.define("typedef void *KR; typedef void *KS; typedef struct _KZ { KS Call; } KZ;");
            b.shareIn(archive);
            for (String name : new String[] {"KR", "KS"}) {
                b.type(Bench.body("name", name, "take_shared", true));
                Bench.check(b.definition(name).get("same").getAsBoolean(), b.definition(name));
                alone(b, name);
            }
            Bench.has(b.c("KZ"), "KS Call");
        });
        bench.test("L2 a structure taken leaves the member type this review has written, and names it", b -> {
            File archive = shared(writer, b, "typedef int JA_Call(int A); typedef struct _JA { JA_Call *Call; int More; } JA;");
            b.shareIn(b.emptyArchive());
            b.define("typedef int JA_Call(int A, int Mine); typedef struct _JA { JA_Call *Call; } JA;");
            b.shareIn(archive);
            listed(b.own(), "JA_Call", true);
            JsonObject took = b.type(Bench.body("name", "JA", "take_shared", true));
            Bench.has(b.c("JA"), "More");
            Bench.has(b.c("JA_Call"), "Mine");
            Bench.has(took.toString(), "\"members_differ\":[\"JA_Call\"]");
            Bench.check(b.definition("JA").get("same").getAsBoolean(), b.definition("JA"));
        });
        bench.test("L2 a structure taken brings its member's type along where this review has not written it", b -> {
            File archive = shared(writer, b, "typedef struct _JB { int (*Call)(int A); int More; } JB;");
            b.type(Bench.body("name", "JB", "take_shared", true));
            writer.define("typedef struct _JB { int (*Call)(int A, int Newer); int More; } JB;");
            writer.mergeTypes(true);
            b.shareIn(archive);
            b.owner("/v1/types/refresh", "refreshTaken", new JsonObject());
            Bench.has(b.c("JB_Call"), "Newer");
        });
        bench.test("L3 a part of a structure changed alone comes with the structure, once", b -> {
            File archive = shared(writer, b, "typedef int BH_Call(int A); typedef struct _BH { BH_Call *Call; } BH;");
            b.type(Bench.body("name", "BH", "take_shared", true));
            Bench.hasNot(b.taken(), "BH_Call");
            writer.define("typedef int BH_Call(int A, int Newer);");
            writer.mergeTypes(true);
            b.shareIn(archive);
            Bench.check(!b.definition("BH").get("same").getAsBoolean(), "the part moved, and the structure says the same");
            JsonObject refreshed = b.owner("/v1/types/refresh", "refreshTaken", new JsonObject());
            Bench.check(Bench.row(refreshed, "updated", "BH") != null, refreshed);
            Bench.has(b.c("BH_Call"), "Newer");
            Bench.check(!b.owner("/v1/types/refresh", "refreshTaken", new JsonObject()).has("updated"), "taken twice");
        });
        bench.test("L6 a structure taken at a revision brings the member of that revision, held at it", b -> {
            writer.type("{\"c\": \"typedef struct _BI { int Old; } BI; typedef struct _BJ { BI In; } BJ;\", \"library\": \"edk2\", \"revision\": \"stable202011\"}");
            writer.mergeTypes(true);
            writer.type("{\"c\": \"typedef struct _BI { int New; int More; } BI; typedef struct _BJ { BI In; int Last; } BJ;\", \"library\": \"edk2\"}");
            writer.mergeTypes(true);
            b.shareIn((File) writer.get("reviewTypes"));
            b.type(Bench.body("name", "BJ", "take_shared", true, "revision", "edk2 stable202011"));
            Bench.has(b.c("BI"), "Old");
            Bench.has(b.taken(), "BI");
            JsonObject refreshed = b.owner("/v1/types/refresh", "refreshTaken", new JsonObject());
            Bench.check(!refreshed.has("updated") && !refreshed.has("not_taken"), refreshed);
            Bench.has(b.c("BI"), "Old");
        });
        bench.test("L6 a member held at a revision refuses the current structure, and says the revision", b -> {
            writer.type("{\"c\": \"typedef struct _JC { int Old; } JC;\", \"library\": \"edk2\", \"revision\": \"stable202011\"}");
            writer.mergeTypes(true);
            writer.type("{\"c\": \"typedef struct _JC { int New; int More; } JC; typedef struct _JD { JC Part; } JD;\", \"library\": \"edk2\"}");
            writer.mergeTypes(true);
            b.shareIn((File) writer.get("reviewTypes"));
            b.type(Bench.body("name", "JC", "take_shared", true, "revision", "edk2 stable202011"));
            b.define("typedef struct _JD { int Mine; } JD;");
            Bench.has(b.failure(null, x -> x.type(Bench.body("name", "JD", "take_shared", true))).getMessage(), "at the revision edk2 stable202011");
        });
        bench.test("L2 a type named in a prototype leaves the module's own of the names it is made of", b -> {
            File archive = shared(writer, b, "typedef struct _EP { int A; } EP; typedef enum _EQ { EQ_A = 1 } EQ; typedef union _EV { int A; } EV;"
                + " typedef struct _ER { EP Part; EQ Kind; EV Any; } ER;");
            b.shareIn(b.emptyArchive());
            b.define("typedef struct _EP { int Mine; } EP; typedef enum _EQ { EQ_MINE = 1 } EQ; typedef union _EV { int Mine; } EV;");
            b.shareIn(archive);
            b.define("typedef struct _ES { ER *Named; } ES;");
            Bench.has(b.c("ER"), "EQ Kind");
            for (String name : new String[] {"EP", "EV"}) Bench.has(b.c(name), "Mine");
            Bench.has(b.c("EQ"), "EQ_MINE");
        });
        bench.test("L2 an alias takes its target's name and leaves both structures as they are", b -> {
            String two = "typedef struct _HA { int A; } HA; typedef struct _HB { int B; int C; } HB; typedef int (*HF)(int A); typedef int (*HG)(int B, int C);";
            File archive = shared(writer, b, two + " typedef HB HX; typedef HG HY;");
            b.shareIn(b.emptyArchive());
            b.define(two + " typedef HA HX; typedef HF HY;");
            b.shareIn(archive);
            for (String name : new String[] {"HX", "HY"}) {
                b.type(Bench.body("name", name, "take_shared", true));
                Bench.check(b.definition(name).get("same").getAsBoolean(), b.definition(name));
            }
            Bench.hasNot(b.c("HA"), "C;");
            Bench.hasNot(b.c("HF"), "int C");
            Bench.has(b.c("HB"), "C;");
        });
        bench.test("L3 an alias is not taken again when its target changes, and the module's own target stays", b -> {
            File archive = shared(writer, b, "typedef struct _HC { int A; } HC; typedef HC HD;");
            b.shareIn(b.emptyArchive());
            b.define("typedef struct _HC { int A; } HC;");
            b.shareIn(archive);
            b.type(Bench.body("name", "HD", "take_shared", true));
            writer.define("typedef struct _HC { int A; int B; } HC;");
            writer.mergeTypes(true);
            b.shareIn(archive);
            JsonObject refreshed = b.owner("/v1/types/refresh", "refreshTaken", new JsonObject());
            Bench.check(Bench.row(refreshed, "updated", "HD") == null, refreshed);
            Bench.hasNot(b.c("HC"), "B;");
        });
        bench.test("L3 a type refused for one part leaves the other part as it was, and the preview says the same", b -> {
            File archive = shared(writer, b, "typedef struct _HM { int A; } HM; typedef struct _HS_Pa { int A; } HS_Pa; typedef struct _HS_Pb { HM In; } HS_Pb;"
                + " typedef struct _HS { HS_Pa *Pa; HS_Pb *Pb; } HS;");
            b.shareIn(b.emptyArchive());
            b.define("typedef struct _HM { int Mine; } HM;");
            b.shareIn(archive);
            b.type(Bench.body("name", "HS", "take_shared", true));
            writer.define("typedef struct _HM { int A; int B; } HM; typedef struct _HS_Pa { int A; int New; } HS_Pa;"
                + " typedef struct _HS_Pb { HM In; int New; } HS_Pb; typedef struct _HS { HS_Pa *Pa; HS_Pb *Pb; int New; } HS;");
            writer.mergeTypes(true);
            b.shareIn(archive);
            JsonObject preview = b.owner("/v1/types/refresh", "refreshTaken", Bench.body("dry_run", true));
            Bench.same(Bench.text(Bench.row(preview, "not_taken", "HS"), "member"), "HM");
            Bench.check(Bench.row(preview, "updated", "HS") == null, preview);
            JsonObject refreshed = b.owner("/v1/types/refresh", "refreshTaken", new JsonObject());
            Bench.same(Bench.text(Bench.row(refreshed, "not_taken", "HS"), "member"), "HM");
            for (String name : new String[] {"HS", "HS_Pa", "HS_Pb"}) Bench.hasNot(b.c(name), "New");
        });
        bench.test("L3 a part of the structure comes with it by value, grown, under a typedef too, once", b -> {
            File archive = shared(writer, b, "typedef struct _HT_Part { int A; } HT_Part; typedef struct _HT { HT_Part Part; int More; } HT;");
            b.type(Bench.body("name", "HT", "take_shared", true));
            writer.define("typedef struct _HT_Part { int A; int B; } HT_Part; typedef struct _HT { HT_Part Part; int More; } HT;");
            writer.mergeTypes(true);
            b.shareIn(archive);
            JsonObject refreshed = b.owner("/v1/types/refresh", "refreshTaken", new JsonObject());
            Bench.check(!refreshed.has("not_taken") && Bench.row(refreshed, "updated", "HT") != null, refreshed);
            Bench.has(b.c("HT_Part"), "B;");
            Bench.check(b.definition("HT").get("same").getAsBoolean(), b.definition("HT"));
            Bench.check(!b.owner("/v1/types/refresh", "refreshTaken", new JsonObject()).has("updated"), "taken twice");
        });
        bench.test("L2 a first take finds the program's member in any category, and a ring of types comes whole", b -> {
            String ring = "typedef struct _HH HH; typedef struct _HI HI; typedef int (*HJ)(HH *This, HI *Other);"
                + " struct _HH { HJ Call; HI *Next; }; struct _HI { HH Held; HK In; HJ Back; };";
            File archive = shared(writer, b, "typedef struct _HK { int A; } HK; " + ring);
            b.shareIn(b.emptyArchive());
            b.define("typedef struct _HK { int Mine; } HK;");
            move(b, "/_HK", "/elsewhere");
            move(b, "/HK", "/elsewhere");
            b.shareIn(archive);
            JsonObject took = b.type(Bench.body("name", "HI", "take_shared", true));
            Bench.has(took.toString(), "members_differ\":[\"HK\"]");
            for (String name : new String[] {"HH", "HI", "HJ"}) {
                Bench.same(b.c(name), writer.c(name));
                Bench.check(b.definition(name).get("same").getAsBoolean(), b.definition(name));
                alone(b, name);
            }
            Bench.has(b.c("HK"), "Mine");
            alone(b, "HK");
        });
        bench.test("L2 types that come along inside arrays have their size, and are held", b -> {
            shared(writer, b, "typedef struct _AE { int A; int B; } AE; typedef enum _AN { AN_A = 1 } AN; typedef AE AES[3];"
                + " typedef struct _AR AR; typedef union _AU { AE One[2]; AR *Up; } AU;"
                + " struct _AR { AE Items[4]; AE Grid[2][3]; AES Named; AU Any[2]; AN Kind; int N; };");
            b.type(Bench.body("name", "AR", "take_shared", true));
            for (String name : new String[] {"AR", "AE", "AU", "AN"}) {
                Bench.same(b.c(name), writer.c(name));
                Bench.has(b.taken(), name);
                alone(b, name);
            }
            Bench.check(b.definition("AR").get("same").getAsBoolean(), b.definition("AR"));
            Bench.check(!b.owner("/v1/types/refresh", "refreshTaken", new JsonObject()).has("updated"), "taken twice");
        });
        bench.test("L3 a type that came along is brought up to date, and what holds it by value after it", b -> {
            File archive = shared(writer, b, "typedef struct _AMD_BA { int A; } BA; typedef struct _BB { BA In; } BB;");
            b.type(Bench.body("name", "BB", "take_shared", true));
            writer.define("typedef struct _AMD_BA { int A; int B; } BA; typedef struct _BB { BA In; int C; } BB;");
            writer.mergeTypes(true);
            b.shareIn(archive);
            JsonObject refreshed = b.owner("/v1/types/refresh", "refreshTaken", new JsonObject());
            Bench.check(!refreshed.has("not_taken"), refreshed);
            Bench.has(b.c("BB"), "C;");
            Bench.same(String.valueOf(Bench.number(b.held("BB"), "size")), "12");
        });
        bench.test("M6 the preview names a type that waits for two members when one of them will not come", b -> {
            File archive = shared(writer, b, "typedef struct _BC { int A; } BC; typedef struct _BD { int A; } BD; typedef struct _BE { struct _BC One; BD Two; } BE;");
            b.shareIn(b.emptyArchive());
            b.define("typedef struct _BD { int Mine; } BD;");
            b.shareIn(archive);
            b.type(Bench.body("name", "BE", "take_shared", true));
            writer.define("typedef struct _BC { int A; int B; } BC; typedef struct _BD { int A; int B; } BD; typedef struct _BE { struct _BC One; BD Two; int C; } BE;");
            writer.mergeTypes(true);
            b.shareIn(archive);
            JsonObject preview = b.owner("/v1/types/refresh", "refreshTaken", Bench.body("dry_run", true));
            JsonObject call = b.owner("/v1/types/refresh", "refreshTaken", new JsonObject());
            for (JsonObject each : new JsonObject[] {preview, call}) {
                Bench.check(Bench.row(each, "not_taken", "BE") != null && Bench.row(each, "updated", "BE") == null, each);
                Bench.has(Bench.row(each, "not_taken", "BE").toString(), "BD");
            }
        });
        bench.test("M6 the preview lets a type wait for a member it names by its tag", b -> {
            File archive = shared(writer, b, "typedef struct _BF { int A; } BF; typedef struct _BG { struct _BF In; } BG;");
            for (String name : new String[] {"BF", "BG"}) b.type(Bench.body("name", name, "take_shared", true));
            writer.define("typedef struct _BF { int A; int B; } BF; typedef struct _BG { struct _BF In; int C; } BG;");
            writer.mergeTypes(true);
            b.shareIn(archive);
            JsonObject preview = b.owner("/v1/types/refresh", "refreshTaken", Bench.body("dry_run", true));
            Bench.check(!preview.has("not_taken") && Bench.row(preview, "updated", "BG") != null, preview);
            Bench.check(!b.owner("/v1/types/refresh", "refreshTaken", new JsonObject()).has("not_taken"), "the call says otherwise");
        });
        bench.test("L6 a plain typedef taken at a revision stays at it", b -> {
            writer.type("{\"c\": \"typedef unsigned short HR;\", \"library\": \"edk2\", \"revision\": \"stable202011\"}");
            writer.mergeTypes(true);
            writer.type("{\"c\": \"typedef unsigned int HR;\", \"library\": \"edk2\"}");
            writer.mergeTypes(true);
            b.shareIn((File) writer.get("reviewTypes"));
            b.define("typedef unsigned char HR;");
            b.type(Bench.body("name", "HR", "take_shared", true, "revision", "edk2 stable202011"));
            JsonObject refreshed = b.owner("/v1/types/refresh", "refreshTaken", new JsonObject());
            Bench.check(!refreshed.has("updated") && !refreshed.has("not_taken"), refreshed);
            Bench.same(String.valueOf(Bench.number(b.held("HR"), "size")), "2");
        });
        bench.test("L6 a ring of types is taken at a revision and back", b -> {
            writer.type("{\"c\": \"typedef struct _HV HV; typedef struct _HW { HV *Up; } HW; struct _HV { HW *Down; int Old; };\", \"library\": \"edk2\", \"revision\": \"stable202011\"}");
            writer.mergeTypes(true);
            writer.type("{\"c\": \"typedef struct _HV HV; typedef struct _HW { HV *Up; } HW; struct _HV { HW *Down; int New; int More; };\", \"library\": \"edk2\"}");
            writer.mergeTypes(true);
            b.shareIn((File) writer.get("reviewTypes"));
            b.type(Bench.body("name", "HV", "take_shared", true));
            b.type(Bench.body("name", "HV", "take_shared", true, "revision", "edk2 stable202011"));
            Bench.has(b.c("HV"), "Old");
            b.type(Bench.body("name", "HV", "take_shared", true));
            Bench.has(b.c("HV"), "More");
            for (String name : new String[] {"HV", "_HV", "HW", "_HW"}) alone(b, name);
        });
        bench.test("L6 a type that points to itself is taken at a revision and back", b -> {
            writer.type("{\"c\": \"typedef struct _KG { int Old; struct _KG *Next; } KG;\", \"library\": \"edk2\", \"revision\": \"stable202011\"}");
            writer.mergeTypes(true);
            writer.type("{\"c\": \"typedef struct _KG { int New; int More; struct _KG *Next; } KG;\", \"library\": \"edk2\"}");
            writer.mergeTypes(true);
            File archive = (File) writer.get("reviewTypes");
            b.shareIn(archive);
            b.type(Bench.body("name", "KG", "take_shared", true));
            b.type(Bench.body("name", "KG", "take_shared", true, "revision", "edk2 stable202011"));
            Bench.has(b.c("KG"), "Old");
            b.type(Bench.body("name", "KG", "take_shared", true));
            Bench.has(b.c("KG"), "More");
            alone(b, "KG");
            alone(b, "_KG");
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
        bench.test("L2 an enum taken over the module's own keeps its equates by name, and names those it lost", b -> {
            decode(b);
            File archive = shared(writer, b, "typedef enum _EK { EK_ONE = 1, EK_NEW = 2 } EK;");
            b.shareIn(b.emptyArchive());
            b.type("{\"c\": \"typedef enum _EK { EK_ONE = 1 } EK;\"}");
            equate(b, "{\"address\": \"0x1000\", \"name\": \"EK_ONE\", \"enum\": \"EK\"}");
            b.shareIn(archive);
            JsonObject took = b.type(Bench.body("name", "EK", "take_shared", true));
            Bench.check(!took.has("equates_orphaned"), took);
            Bench.same(equates(b), "[EK_ONE]");
            writer.type("{\"c\": \"typedef enum _EK { EK_UNO = 1, EK_NEW = 2 } EK;\", \"library\": \"intel\"}");
            writer.call("mergeReviewTypes", true, true, archive, java.util.Set.of("EK", "_EK"));
            b.shareIn(archive);
            JsonObject refreshed = b.owner("/v1/types/refresh", "refreshTaken", new JsonObject());
            Bench.check(!refreshed.toString().contains("equates_orphaned"), refreshed);
            Bench.same(equates(b), "[EK_UNO]");
            // The one member gone: another module's enum of that name.
            b.type("{\"c\": \"typedef enum _EK { EK_MINE = 1, EK_LOST = 9 } EK;\"}");
            equate(b, "{\"address\": \"0x1000\", \"name\": \"EK_MINE\", \"enum\": \"EK\"}");
            File other = b.newArchive();
            writer.shareIn(other);
            writer.type("{\"c\": \"typedef enum _EK { EK_NEW = 2 } EK;\", \"library\": \"intel\"}");
            writer.mergeTypes(false);
            b.shareIn(other);
            took = b.type(Bench.body("name", "EK", "take_shared", true));
            Bench.has(took.toString(), "\"equates_orphaned\":[{\"address\":\"0x1000\",\"value\":\"0x1\",\"member\":\"EK_MINE\"");
        });
        bench.test("L2 a taken type with a member type of the module's own is held, and brought up to date once", b -> {
            File archive = shared(writer, b, "typedef struct _EM { int A; } EM; typedef enum _EN { EN_A = 1 } EN; typedef union _EU { int A; } EU;"
                + " typedef struct _EH { EM Part; EN Kind; EU Any; int More; } EH;");
            b.shareIn(b.emptyArchive());
            b.define("typedef struct _EM { int Mine; } EM; typedef enum _EN { EN_MINE = 1 } EN; typedef union _EU { int Mine; } EU;");
            b.shareIn(archive);
            JsonObject took = b.type(Bench.body("name", "EH", "take_shared", true));
            Bench.has(took.toString(), "\"members_differ\":[\"EM\",\"EN\",\"EU\"]");
            Bench.has(b.taken(), "EH");
            JsonObject refreshed = b.owner("/v1/types/refresh", "refreshTaken", new JsonObject());
            Bench.check(Bench.row(refreshed, "updated", "EH") == null, "taken again at every publish: " + refreshed);
            for (String name : new String[] {"EM", "EU"}) Bench.has(b.c(name), "Mine");
            Bench.has(b.c("EN"), "EN_MINE");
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

    /** The 8051: a pointer's typedef says the memory it points into. */
    static Bench keil() throws Exception {
        Bench writer = new Bench("8051:BE:16:default", 0, new byte[0x1000], null);
        Bench bench = new Bench("8051:BE:16:default", 0, new byte[0x1000], null);
        bench.test("L2 an 8051 pointer is taken with its memory, once", b -> {
            File archive = merged(writer, b, "typedef unsigned char xdata *XP; typedef struct _XQ { XP Slot; } XQ;");
            b.shareIn(b.emptyArchive());
            b.define("typedef unsigned char *XP;");
            b.shareIn(archive);
            b.type(Bench.body("name", "XP", "take_shared", true));
            Bench.has(b.c("XP"), "xdata");
            Bench.check(b.definition("XP").get("same").getAsBoolean(), b.definition("XP"));
            Bench.check(!b.owner("/v1/types/refresh", "refreshTaken", new JsonObject()).has("updated"), "taken twice");
        });
        bench.test("L2 an 8051 pointer that comes along keeps its memory", b -> {
            merged(writer, b, "typedef unsigned char xdata *XR; typedef struct _XS { XR Slot; } XS;");
            b.type(Bench.body("name", "XS", "take_shared", true));
            Bench.has(b.c("XR"), "xdata");
        });
        return bench;
    }

    /** `c`, which names LTD and its tag, held under both names, as a project whose review took it so. */
    private static void heldTwice(Bench writer, Bench b, String c) throws Exception {
        shared(writer, b, c);
        b.type(Bench.body("name", "LTD", "take_shared", true));
        hold(b, "LTD");
        hold(b, "_LTD");
    }

    /** The edit of LTD is the module's own, and a refresh does not put the archive's text back over it. */
    private static void stays(Bench b, String said) throws Exception {
        for (String name : new String[] {"LTD", "_LTD"}) {
            listed(b.taken(), name, false);
            listed(b.own(), name, true);
        }
        JsonObject refreshed = b.owner("/v1/types/refresh", "refreshTaken", new JsonObject());
        Bench.check(!refreshed.has("updated"), "put back: " + refreshed);
        Bench.has(b.definition("LTD").get("program").toString() + b.definition("_LTD").get("program"), said);
    }

    private static void move(Bench b, String path, String category) throws Exception {
        ghidra.program.model.listing.Program program = (ghidra.program.model.listing.Program) b.get("program");
        int transaction = program.startTransaction("move");
        program.getDataTypeManager().getDataType(path).setCategoryPath(new ghidra.program.model.data.CategoryPath(category));
        program.endTransaction(transaction, true);
    }

    /** `name` as the writer has it, beside the program's own, as an earlier take left it. */
    private static void aside(Bench b, Bench writer, String name) throws Exception {
        ghidra.program.model.listing.Program to = (ghidra.program.model.listing.Program) b.get("program");
        ghidra.program.model.listing.Program from = (ghidra.program.model.listing.Program) writer.get("program");
        ghidra.program.model.data.DataType copy = from.getDataTypeManager().getDataType("/" + name).copy(to.getDataTypeManager());
        int transaction = to.startTransaction("aside");
        ghidra.program.model.data.DataType put = to.getDataTypeManager().resolve(copy, null);
        to.endTransaction(transaction, true);
        Bench.has(put.getName(), ".conflict");
    }

    /** The archive's version of a function pointer with its first parameter named otherwise, and nothing else. */
    private static void renameParameter(File archive, String name, String to) throws Exception {
        ghidra.program.model.data.FileDataTypeManager shared = ghidra.program.model.data.FileDataTypeManager.openFileArchive(archive, true);
        try {
            int transaction = shared.startTransaction("rename");
            ghidra.program.model.data.DataType type = shared.getDataType("/" + name);
            ghidra.program.model.data.FunctionDefinition function = (ghidra.program.model.data.FunctionDefinition)
                ((ghidra.program.model.data.Pointer) ((ghidra.program.model.data.TypeDef) type).getBaseDataType()).getDataType();
            function.setArguments(new ghidra.program.model.data.ParameterDefinitionImpl(to, function.getArguments()[0].getDataType(), null));
            shared.endTransaction(transaction, true);
            shared.save();
        } finally {
            shared.close();
        }
    }

    /** One type of that name, and no copy of it that Ghidra set aside. */
    private static void alone(Bench b, String name) throws Exception {
        ghidra.program.model.listing.Program program = (ghidra.program.model.listing.Program) b.get("program");
        java.util.List<ghidra.program.model.data.DataType> all = new java.util.ArrayList<>();
        program.getDataTypeManager().getAllDataTypes(all);
        java.util.List<String> named = new java.util.ArrayList<>();
        for (ghidra.program.model.data.DataType each : all) {
            Bench.check(!each.getName().startsWith(name + ".conflict"), each.getPathName() + " was made");
            if (each.getName().equals(name) && !(each instanceof ghidra.program.model.data.FunctionDefinition)) named.add(each.getPathName());
        }
        Bench.check(named.size() == 1, "one " + name + " expected: " + named);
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

    /** What each operand's equate prints. */
    private static String equates(Bench b) throws Exception {
        java.util.List<String> all = new java.util.ArrayList<>();
        ((ghidra.program.model.listing.Program) b.get("program")).getEquateTable().getEquates()
            .forEachRemaining(each -> { if (each.getReferenceCount() > 0) all.add(each.getDisplayName()); });
        return all.toString();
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
    /** `shared` without its look at the libraries: the 8051's `uchar_xdata_ptr` has none. */
    private static File merged(Bench writer, Bench bench, String c) throws Exception {
        File archive = bench.newArchive();
        writer.shareIn(archive);
        writer.type(Bench.body("c", c, "library", "ite"));
        writer.mergeTypes(false);
        bench.shareIn(archive);
        return archive;
    }

    private static File shared(Bench writer, Bench bench, String c) throws Exception {
        File archive = bench.newArchive();
        writer.shareIn(archive);
        JsonObject body = Bench.body("c", c, "library", "intel");
        writer.type(body);
        Object merge = writer.mergeTypes(false);
        Bench.check(Bench.list(merge, "unlabelled").equals("[]"), "the writer's type has no library: " + Bench.list(merge, "unlabelled"));
        bench.shareIn(archive);
        return archive;
    }
}
