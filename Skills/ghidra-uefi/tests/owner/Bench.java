import com.google.gson.JsonArray;
import com.google.gson.JsonElement;
import com.google.gson.JsonObject;
import com.google.gson.JsonParser;
import ghidra.GhidraApplicationLayout;
import ghidra.app.decompiler.DecompInterface;
import ghidra.framework.Application;
import ghidra.framework.HeadlessGhidraApplicationConfiguration;
import ghidra.program.database.ProgramDB;
import ghidra.program.model.data.FileDataTypeManager;
import ghidra.program.model.lang.LanguageID;
import ghidra.program.util.DefaultLanguageService;
import ghidra.util.task.TaskMonitor;

import java.io.File;
import java.lang.reflect.Field;
import java.lang.reflect.InvocationTargetException;
import java.lang.reflect.Method;
import java.nio.file.Files;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.List;
import java.util.Map;
import java.util.regex.Pattern;

/**
 * The contracts of the owner's writers, case by case (`Design/TOOL_CONTRACTS.md`
 * §10, §17), without a project, a server or a publish: Ghidra starts once, a
 * program is made in memory, and a case's writes are undone after it, so every
 * case sees the same program. `Scripts/owner-cases.sh` runs them.
 */
final class Bench {
    interface Case { void run(Bench bench) throws Exception; }
    interface Write { JsonObject apply(JsonObject body) throws Exception; }
    private record Named(String name, Case run) { }

    static final List<String> failures = new ArrayList<>();
    static int passed;

    final ProgramDB program;
    final Owner owner;
    private final List<Named> cases = new ArrayList<>();
    private final File folder;

    /** A program of `language` with `bytes` at `base` in one block that reads, writes and runs. */
    Bench(String language, long base, byte[] bytes, File types) throws Exception {
        var held = DefaultLanguageService.getLanguageService().getLanguage(new LanguageID(language));
        program = new ProgramDB("case", held, held.getDefaultCompilerSpec(), this);
        folder = Files.createTempDirectory("owner-cases-").toFile();
        Map<String, String> options = new HashMap<>(Map.of("module", "case", "project-id", "case"));
        owner = new Owner(options);
        int transaction = program.startTransaction("the program");
        var block = program.getMemory().createInitializedBlock("CODE",
            program.getAddressFactory().getDefaultAddressSpace().getAddress(base),
            new java.io.ByteArrayInputStream(bytes), bytes.length, TaskMonitor.DUMMY, false);
        block.setWrite(true);
        block.setExecute(true);
        set("program", program);
        ExportCode.addressMap = ExportCode.AddressMap.of(program);
        DecompInterface decompiler = new DecompInterface();
        decompiler.setOptions(ExportCode.decompileOptions(program));
        decompiler.openProgram(program);
        set("decompiler", decompiler);
        set("decompilers", new ExportCode.Decompilers(program, decompiler));
        // A module of no known board, until a case says its boards.
        set("boards", new java.util.TreeSet<String>());
        if (types != null) set("archive", FileDataTypeManager.openFileArchive(types, false));
        Harvest.recordBaseline(program);
        program.endTransaction(transaction, true);
        // Its own transaction, taken back when there is nothing to migrate.
        call("migrateLibraryStates");
        freshRecord();
        // A review's write is counted under its kind; without one nothing is.
        set("journalKind", "case");
        program.clearUndo();
    }

    /** An empty record of writes: the numbers go back with the program between two cases. */
    private void freshRecord() throws Exception {
        for (String name : new String[] { WriteRecord.RECORD, WriteRecord.COUNT, WriteRecord.JOURNAL, WriteRecord.LOSSES }) {
            new File(folder, name).delete();
        }
        WriteRecord record = new WriteRecord(folder);
        record.open(writes());
        set("record", record);
    }

    /** The host's word that a revision holds every write so far. */
    void published() throws Exception { call("published", body("through", writes())); }

    // MARK: - The owner's parts

    void set(String name, Object value) throws Exception {
        Field field = Owner.class.getDeclaredField(name);
        field.setAccessible(true);
        field.set(owner, value);
    }

    Object get(String name) throws Exception {
        Field field = Owner.class.getDeclaredField(name);
        field.setAccessible(true);
        return field.get(owner);
    }

    Object call(String name, Object... arguments) throws Exception {
        for (Method method : Owner.class.getDeclaredMethods()) {
            if (!method.getName().equals(name) || method.getParameterCount() != arguments.length) continue;
            method.setAccessible(true);
            try {
                return method.invoke(owner, arguments);
            } catch (InvocationTargetException error) {
                if (error.getCause() instanceof Exception cause) throw cause;
                throw error;
            }
        }
        throw new NoSuchMethodException(name);
    }

    /** One write, the owner's own way: `Owner.changed`. */
    JsonObject write(String path, Write write, JsonObject body) throws Exception {
        Class<?> change = Class.forName("Owner$Change");
        Object asked = java.lang.reflect.Proxy.newProxyInstance(change.getClassLoader(), new Class<?>[] {change}, (self, method, given) -> {
            return write.apply((JsonObject) given[0]);
        });
        return (JsonObject) call("changed", path, body, asked);
    }

    /** `/v1/type` as the router gives it, with the `group` a write may name. */
    JsonObject typeGrouped(JsonObject body) throws Exception {
        Class<?> change = Class.forName("Owner$Change");
        Types types = (Types) get("types");
        Object plain = java.lang.reflect.Proxy.newProxyInstance(change.getClassLoader(), new Class<?>[] {change},
            (self, method, given) -> types.write((JsonObject) given[0]));
        return (JsonObject) call("changed", "/v1/type", body, call("grouped", plain, "types"));
    }

    /** A writer of `Owner` by its method's name. */
    JsonObject owner(String path, String method, JsonObject body) throws Exception {
        // Counted, or not, under the kind the router gives the path.
        set("journalKind", call("journalKindOf", path, Map.of()));
        try {
            return write(path, given -> (JsonObject) call(method, given), body);
        } finally {
            set("journalKind", "case");
        }
    }

    JsonObject type(String json) throws Exception { return type(object(json)); }
    JsonObject type(JsonObject body) throws Exception { return write("/v1/type", ((Types) get("types"))::write, body); }
    JsonObject define(String c) throws Exception { return type(body("c", c)); }

    /** The type as the program holds it, or null. */
    JsonObject held(String name) throws Exception {
        JsonObject answer = (JsonObject) call("readType", Map.of("name", name));
        return answer.has("program") && answer.get("program").isJsonObject() ? answer.getAsJsonObject("program") : null;
    }

    String c(String name) throws Exception { return text(held(name), "c"); }

    /** The names of the program's own types that hold `part`, tags aside, one for each type. */
    String named(String part) throws Exception {
        List<String> names = new ArrayList<>();
        for (JsonElement each : ((JsonObject) call("types", Map.of("contains", part, "limit", "5000"))).getAsJsonArray("types")) {
            String name = text(each.getAsJsonObject(), "name");
            if (text(each.getAsJsonObject(), "source").equals("program") && !name.startsWith("_")) names.add(name);
        }
        return names.toString();
    }

    /** The type three ways, as `ghidra_type_definition` answers. */
    JsonObject definition(String name) throws Exception { return (JsonObject) call("readType", Map.of("name", name)); }

    // MARK: - The shared review types

    private int archives;

    /** The module this owner publishes as: the origin it leaves on a shared type. */
    @SuppressWarnings("unchecked")
    void module(String module) throws Exception { ((Map<String, String>) get("options")).put("module", module); }

    /** A file for a case's own shared archive, not made yet. */
    // Named as the host names one, with a capital: Ghidra locks an archive by
    // its name with each capital written `_x`. A name without one gives its
    // lock the name of the owner's own (`Owner.lockChannel`), and Ghidra then
    // waits 15 seconds for that to expire.
    File newArchive() { return new File(folder, "review-types-X64-" + (++archives) + ".gdt"); }

    /** A new shared archive that holds no type: one every type was withdrawn from. */
    File emptyArchive() throws Exception {
        File file = newArchive();
        FileDataTypeManager archive = FileDataTypeManager.createFileArchive(file, program.getLanguageID(),
            program.getCompilerSpec().getCompilerSpecID());
        archive.save();
        archive.close();
        return file;
    }

    /** The shared archive this owner reads and merges into. */
    void shareIn(File archive) throws Exception {
        set("reviewTypes", archive);
        set("reviewArchive", null);
        if (archive.isFile()) call("refreshReviewArchive");
    }

    /** A publish's merge of the review's types, `take` as an agreed replacement. */
    Object mergeTypes(boolean take) throws Exception {
        Object merge = call("mergeReviewTypes", true, take);
        call("refreshReviewArchive");
        return merge;
    }

    /** A list of a merge by its field: `added`, `conflicts`, `unlabelled`. */
    static String list(Object merge, String field) throws Exception {
        Field held = merge.getClass().getDeclaredField(field);
        held.setAccessible(true);
        return String.valueOf(held.get(merge));
    }

    /** The library the archive's sidecar records for `name`, or "". */
    static String library(File archive, String name) throws Exception {
        File origins = new File(archive.getPath() + ".origin.json");
        if (!origins.isFile()) return "";
        JsonObject all = JsonParser.parseString(Files.readString(origins.toPath())).getAsJsonObject();
        JsonElement entry = all.get(name);
        return entry != null && entry.isJsonObject() ? text(entry.getAsJsonObject(), "library") : "";
    }

    /** The review's own types, as a publish offers them. */
    String own() throws Exception { return String.valueOf(Harvest.reviewTypes(program).keySet()); }

    /** The types the program took from the shared archive. */
    String taken() throws Exception { return String.valueOf(Harvest.takenTypes(program)); }
    long writes() throws Exception { return (Long) call("writes"); }

    // MARK: - JSON

    static JsonObject object(String json) { return JsonParser.parseString(json).getAsJsonObject(); }

    static JsonArray array(String... values) {
        JsonArray out = new JsonArray();
        for (String value : values) out.add(value);
        return out;
    }

    static JsonObject body(Object... pairs) {
        JsonObject body = new JsonObject();
        for (int i = 0; i < pairs.length; i += 2) {
            Object value = pairs[i + 1];
            if (value instanceof JsonElement element) body.add((String) pairs[i], element);
            else if (value instanceof Number number) body.addProperty((String) pairs[i], number);
            else if (value instanceof Boolean flag) body.addProperty((String) pairs[i], flag);
            else body.addProperty((String) pairs[i], (String) value);
        }
        return body;
    }

    static com.google.gson.JsonArray names(String... names) {
        com.google.gson.JsonArray array = new com.google.gson.JsonArray();
        for (String name : names) array.add(name);
        return array;
    }

    static String text(JsonObject object, String key) {
        return object == null || !object.has(key) || object.get(key).isJsonNull() ? "" : object.get(key).getAsString();
    }

    static int number(JsonObject object, String key) {
        return object == null || !object.has(key) ? -1 : object.get(key).getAsInt();
    }

    static JsonObject row(JsonObject object, String list, String name) {
        if (object == null || !object.has(list)) return null;
        for (JsonElement each : object.getAsJsonArray(list)) {
            if (text(each.getAsJsonObject(), "name").equals(name)) return each.getAsJsonObject();
        }
        return null;
    }

    /** `A new, B changed`: what a definition says of each type, by name. */
    static String states(JsonObject answer) {
        java.util.TreeSet<String> said = new java.util.TreeSet<>();
        for (JsonElement each : answer.has("definitions") ? answer.getAsJsonArray("definitions") : new JsonArray()) {
            said.add(text(each.getAsJsonObject(), "name") + " " + text(each.getAsJsonObject(), "state"));
        }
        return String.join(", ", said);
    }

    // MARK: - Checks

    static void check(boolean holds, Object said) {
        if (!holds) throw new AssertionError(String.valueOf(said));
    }

    static void same(Object found, Object wanted) {
        if (!String.valueOf(found).equals(String.valueOf(wanted))) {
            throw new AssertionError("found " + found + "\n        wanted " + wanted);
        }
    }

    static void has(String text, String part) { check(text.contains(part), "no \"" + part + "\" in: " + text); }
    static void hasNot(String text, String part) { check(!text.contains(part), "\"" + part + "\" in: " + text); }

    /** The write is refused by `code`, counts as no write and leaves the program as it was; what it said. */
    String refused(String code, Case write) throws Exception { return failure(code, write).getMessage(); }

    /** The refusal itself, for its fields; `code` null where it has none of its own. */
    Owner.Failure failure(String code, Case write) throws Exception {
        long writes = writes();
        try {
            write.run(this);
        } catch (Owner.Failure failure) {
            if (code != null) same(failure.code + ": " + failure.getMessage(), code + ": " + failure.getMessage());
            same(writes(), writes);
            return failure;
        }
        throw new AssertionError("taken, where " + (code == null ? "a refusal" : code) + " was expected");
    }

    // MARK: - Running

    void test(String name, Case run) { cases.add(new Named(name, run)); }

    void run(Pattern only) throws Exception {
        for (Named each : cases) {
            if (only != null && !only.matcher(each.name()).find()) continue;
            if (met++ % parts != part) continue;
            long began = System.nanoTime();
            String wrong = null;
            Object edk2 = get("archive");
            try {
                each.run().run(this);
            } catch (AssertionError error) {
                wrong = error.getMessage();
            } catch (Throwable error) {
                wrong = error + "\n        at " + error.getStackTrace()[0];
            }
            while (program.canUndo()) program.undo();
            freshRecord();
            // One a case put in its place would answer the next case.
            set("archive", edk2);
            System.out.printf("%s %s (%d ms)%n", wrong == null ? "ok  " : "FAIL", each.name(), (System.nanoTime() - began) / 1_000_000);
            if (wrong == null) { passed++; continue; }
            System.out.println("        " + wrong);
            failures.add(each.name());
        }
        File[] left = folder.listFiles();
        for (File each : left == null ? new File[0] : left) each.delete();
        folder.delete();
    }

    /** This process runs each case whose number among the chosen leaves `part` by `parts`. */
    private static int part = 0, parts = 1, met = 0;

    public static void main(String[] args) throws Exception {
        if (args.length > 3) {
            part = Integer.parseInt(args[2]);
            parts = Integer.parseInt(args[3]);
        }
        long began = System.nanoTime();
        Application.initializeApplication(new GhidraApplicationLayout(), new HeadlessGhidraApplicationConfiguration());
        File types = args.length > 0 && !args[0].isEmpty() ? new File(args[0]) : null;
        Pattern only = args.length > 1 && !args[1].isEmpty() ? Pattern.compile(args[1]) : null;
        RecordCases.cases().run(only);
        TypeCases.x64(types).run(only);
        TypeCases.keil().run(only);
        MemberTypeCases.x64(types).run(only);
        Ia32Cases.all(types).run(only);
        WriterCases.x64().run(only);
        WriterCases.nds32().run(only);
        GpCases.nds32().run(only);
        TailCases.x64().run(only);
        SharedTypeCases.x64(types).run(only);
        SharedTypeCases.nds32().run(only);
        SharedTypeCases.keil().run(only);
        System.out.printf("%d passed, %d failed in %.1f s%n", passed, failures.size(), (System.nanoTime() - began) / 1e9);
        System.out.println("CASES " + part + " " + met + " " + passed + " " + failures.size());
        for (String name : failures) System.out.println("FAILED " + name);
        System.exit(failures.isEmpty() ? 0 : 1);
    }
}
