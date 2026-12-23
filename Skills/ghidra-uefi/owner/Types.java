import com.google.gson.JsonArray;
import com.google.gson.JsonElement;
import com.google.gson.JsonObject;
import com.google.gson.JsonPrimitive;
import ghidra.app.util.cparser.C.CParser;
import ghidra.program.model.address.Address;
import ghidra.program.model.data.Array;
import ghidra.program.model.data.BitFieldDataType;
import ghidra.program.model.data.BuiltInDataType;
import ghidra.program.model.data.CategoryPath;
import ghidra.program.model.data.Composite;
import ghidra.program.model.data.DataType;
import ghidra.program.model.data.DataTypeComponent;
import ghidra.program.model.data.DataTypeConflictHandler;
import ghidra.program.model.data.DataTypeManager;
import ghidra.program.model.data.Enum;
import ghidra.program.model.data.EnumDataType;
import ghidra.program.model.data.FunctionDefinition;
import ghidra.program.model.data.ParameterDefinition;
import ghidra.program.model.data.Pointer;
import ghidra.program.model.data.StandAloneDataTypeManager;
import ghidra.program.model.data.Structure;
import ghidra.program.model.data.StructureDataType;
import ghidra.program.model.data.TypeDef;
import ghidra.program.model.data.Union;
import ghidra.program.model.lang.CompilerSpec;
import ghidra.program.model.listing.Data;
import ghidra.program.model.listing.Function;
import ghidra.program.model.listing.Program;
import ghidra.program.model.listing.Variable;
import ghidra.program.model.symbol.Equate;
import ghidra.program.model.symbol.EquateReference;
import ghidra.program.model.symbol.EquateTable;
import ghidra.program.model.symbol.Symbol;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.HashSet;
import java.util.IdentityHashMap;
import java.util.Iterator;
import java.util.LinkedHashMap;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Map;
import java.util.Objects;
import java.util.Set;
import java.util.regex.Matcher;
import java.util.regex.Pattern;

/**
 * `ghidra_type`: the one writer of the program's types
 * (`Design/TOOL_CONTRACTS.md` §16). A definition is read into a set of types
 * of its own, finished there — names, comments, widths, the layout of bit
 * fields — and compared with what the program holds; the program is written
 * only then, and only with the types the text defines.
 */
final class Types {
    /** What Ghidra's parser calls a type the C gives no name, numbered from one in every text. */
    private static final Pattern MADE_UP = Pattern.compile("_(?:func|struct|union)_\\d+|_?enum_\\d+");

    /** A type that came along with another: the program's own stands. */
    static final DataTypeConflictHandler STANDS = DataTypeConflictHandler.KEEP_HANDLER;

    private final Owner owner;
    private final Program program;
    private final DataTypeManager manager;

    Types(Owner owner, Program program) {
        this.owner = owner;
        this.program = program;
        this.manager = program.getDataTypeManager();
    }

    private static boolean says(JsonObject body, String key) {
        return body.has(key) && !body.get(key).isJsonNull()
            && (!body.get(key).getAsJsonPrimitive().isBoolean() || body.get(key).getAsBoolean());
    }

    JsonObject write(JsonObject body) throws Exception {
        boolean delete = says(body, "delete"), take = says(body, "take_shared"), c = says(body, "c");
        if (delete && c || delete && take || take && c) {
            throw new Owner.Failure(400, "invalid", "one call defines (`c`), takes a shared type (`take_shared`) or deletes "
                + "(`delete`), not two of these");
        }
        String library = says(body, "library") ? body.get("library").getAsString().trim() : null;
        if (library != null && !Owner.typeLibrary(library)) {
            throw new Owner.Failure(400, "invalid", "`library` is one of " + String.join(", ", Owner.TYPE_LIBRARIES)
                + ", board:<board> for a type only one board's images share, or standard:<name> for a published standard's (standard:i8042); nothing was changed");
        }
        if (library != null && (delete || take)) {
            throw new Owner.Failure(400, "invalid", "`library` is said of a type this review defines or describes");
        }
        String revision = says(body, "revision") ? body.get("revision").getAsString().trim() : null;
        if (revision != null && (revision.isEmpty() || delete || !c && !take || c && library == null)) {
            throw new Owner.Failure(400, "invalid", "`revision` goes with `c` and `library` — a library's type as an "
                + "older revision of the library has it — or with `take_shared` and `name`; nothing was changed");
        }
        if (says(body, "size") && !c) {
            throw new Owner.Failure(400, "invalid", "`size` is the width of an enum this call defines with `c`");
        }
        if (delete) return says(body, "shared") ? owner.withdrawShared(body) : delete(body);
        return c ? define(body) : describe(body, take);
    }

    /**
     * A type a review no longer wants — a probe, a mistake — goes from the
     * program and from the review's list, so the next publish cannot carry it.
     * Ghidra removes a used type too, and every use turns to bytes: refused
     * while anything still names it.
     */
    private JsonObject delete(JsonObject body) throws Exception {
        String name = Owner.required(body, "name").trim();
        DataType found = Owner.find(manager, name);
        if (found == null || found.getDataTypeManager() != manager) {
            throw new Owner.Failure(404, "no type " + name + " of this program to delete; archives are read-only here");
        }
        List<String> uses = owner.typeUsedBy(found, 8);
        if (!uses.isEmpty()) {
            throw new Owner.Failure(409, found.getName() + " is still used — " + String.join("; ", uses)
                + " — retype those first; nothing was deleted");
        }
        // The structure or enum under a typedef, by its tag, is the same type to
        // a review: left behind it would hold its members' types in use.
        DataType tagged = found instanceof TypeDef typedef ? typedef.getDataType() : null;
        String deleted = found.getName();
        if (!manager.remove(found)) throw new Owner.Failure(409, deleted + " is still used and cannot be deleted");
        Harvest.forgetType(program, deleted);
        // A module that deletes a type no longer holds it, its own or taken (§16.1).
        Harvest.forgetTaken(program, deleted);
        if (tagged != null && tagged.getDataTypeManager() == manager && tagged.getName().equals("_" + deleted)
                && !Harvest.reviewTypes(program).containsKey("_" + deleted)
                && owner.typeUsedBy(tagged, 1).isEmpty() && manager.remove(tagged)) {
            Harvest.forgetType(program, "_" + deleted);
            Harvest.forgetTaken(program, "_" + deleted);
        }
        JsonObject answer = owner.identity();
        answer.addProperty("deleted", deleted);
        return answer;
    }

    /** What a type the program holds, or takes from the shared ones, is said to be. */
    private JsonObject describe(JsonObject body, boolean take) throws Exception {
        String name = Owner.required(body, "name").trim();
        boolean edits = false;
        for (String key : List.of("description", "comments", "display", "library")) {
            edits |= body.has(key) && !body.get(key).isJsonNull();
        }
        JsonObject answer = owner.identity();
        // A take with edits has no writer's way: the type is not yet held.
        if (edits && take) throw takenType(List.of(name), false);
        if (edits && Harvest.takenTypes(program).contains(name)) {
            mayEditHeld(List.of(name), body);
            heldEdited(name, answer, body);
        }
        DataType type;
        boolean shared = take;
        if (take) {
            Resized resized = new Resized(Set.of(name));
            type = says(body, "revision") ? takeShared(name, body.get("revision").getAsString().trim()) : takeShared(name);
            resized.settle(answer);
        } else {
            boolean held = Owner.find(manager, name) != null;
            owner.importTypes(name);
            type = Owner.find(manager, name);
            if (type == null) throw new Owner.Failure(404, "no type " + name + " in the program or its archives");
            // Taken from the shared archive by its name: the library's, as a
            // take is (§16.1 L2).
            shared = !held && owner.reviewImports() != null && Owner.find(owner.reviewImports(), name) != null
                && !Harvest.reviewTypes(program).containsKey(name);
            if (shared && edits) throw takenType(List.of(name), false);
        }
        if (shared) {
            Owner.efiApiFunctionTypes(program);
            Harvest.recordTaken(program, type.getName());
            if (Harvest.reviewTypes(program).containsKey("_" + type.getName())) Harvest.forgetType(program, "_" + type.getName());
            told(type, answer);
            if (take) answer.addProperty("taken_from_shared", true);
            return answer;
        }
        say(type, body, null);
        nameMembers(type);
        Owner.efiApiFunctionTypes(program);
        record(type);
        if (says(body, "library")) Harvest.recordLibrary(program, type.getName(), body.get("library").getAsString().trim());
        display(type, body, answer);
        told(type, answer);
        return answer;
    }

    /**
     * Whether a call may edit `held`, the types it takes from the archive: an
     * EC module's edit makes them its own (§16.1 L5); a UEFI module's only
     * those the server named in `writer_edit` after checking each (L2).
     * Refused otherwise, naming all of them, before anything changes.
     */
    private void mayEditHeld(List<String> held, JsonObject body) throws Owner.Failure {
        if (held.isEmpty() || owner.boardTypes()) return;
        java.util.Set<String> open = writerEdit(body);
        if (!open.containsAll(held)) throw takenType(held, true);
    }

    /**
     * An edit of the held types `names` by another call than `/v1/type`: the
     * same rule, the same answer. `edits` says what the call would change,
     * `way` whether the writer's way may open; `asks` only looks.
     */
    void editHeld(List<String> names, String edits, JsonObject body, JsonObject answer, boolean way, boolean asks)
            throws Owner.Failure {
        if (!owner.boardTypes() && !(way && writerEdit(body).containsAll(names))) throw takenType(names, way, edits);
        for (String name : names) {
            sayEdited(name, answer, body);
            if (!asks) Harvest.forgetTaken(program, name);
        }
    }

    /** The names the server opened the writer's way for. */
    private static java.util.Set<String> writerEdit(JsonObject body) {
        java.util.Set<String> names = new java.util.HashSet<>();
        if (body.has("writer_edit") && body.get("writer_edit").isJsonArray()) {
            for (JsonElement name : body.getAsJsonArray("writer_edit")) names.add(name.getAsString());
        }
        return names;
    }

    /**
     * An edit of a type the program holds from the shared archive: refused in
     * a UEFI module (§16.1 L2); in an EC module the type is the module's own
     * from now on, off the held types at once so no refresh puts the
     * archive's version back over the edit, and the answer says so (L5).
     * A name on `writer_edit` is the server's word that this module wrote
     * the archive's version and no other module of its width holds it: the edit
     * is its writer's change, which its next publish offers (L2).
     */
    private void heldEdited(String name, JsonObject answer, JsonObject body) throws Owner.Failure {
        sayEdited(name, answer, body);
        Harvest.forgetTaken(program, name);
    }

    /** What the answer says of it; refused where the edit is. */
    private void sayEdited(String name, JsonObject answer, JsonObject body) throws Owner.Failure {
        if (!owner.boardTypes() && writerEdit(body).contains(name)) {
            JsonArray names = answer.has("writer_edit") ? answer.getAsJsonArray("writer_edit") : new JsonArray();
            names.add(name);
            answer.add("writer_edit", names);
            answer.addProperty("writer_edit_note", "this module wrote the shared archive's version and no other module "
                + "of its width holds it: the change is its writer's, offered by the next publish (TOOL_CONTRACTS §16.1 L2)");
            return;
        }
        if (!owner.boardTypes()) throw takenType(List.of(name), true);
        JsonArray names = answer.has("no_longer_shared") ? answer.getAsJsonArray("no_longer_shared") : new JsonArray();
        names.add(name);
        answer.add("no_longer_shared", names);
        answer.addProperty("no_longer_shared_note", "the edited types are no longer the shared archive's but this "
            + "module's own (TOOL_CONTRACTS §16.1 L5): the next publish lists the ones that differ in `type_conflicts`, "
            + "and the archive's version stays as it is, unless this module wrote it and no other module of its width "
            + "holds it: then the publish takes the change into the archive (L2). A change that is true of the chip or "
            + "the standard, not of this board alone, belongs to every board: propose it with `ghidra_type_propose`");
    }

    /** An edit of a type the program took from the shared archive (§16.1 L2). */
    /**
     * `names`, the held types the call edits, go as a field too: the server
     * checks each for the writer's way when `way` (§16.1 L2).
     */
    private static Owner.Failure takenType(List<String> names, boolean way) { return takenType(names, way, null); }

    /** `edits`: what the call would change in them, when it says more than the names do. */
    private static Owner.Failure takenType(List<String> names, boolean way, String edits) {
        String said = String.join(", ", names);
        Owner.Failure failure = new Owner.Failure(409, "taken_type", said + (names.size() == 1 ? " is a shared type" : " are shared types")
            + " this module took from the archive, not this review's: its copy here is put back to the archive's at "
            + "every publish. Propose the change with `ghidra_type_propose`, where the modules that use it agree on "
            + "it; nothing was changed" + (edits == null ? "" : ". What the call would change: " + edits));
        JsonArray listed = new JsonArray();
        for (String name : names) listed.add(name);
        failure.with("names", listed);
        if (way) failure.with("writers_way", new com.google.gson.JsonPrimitive(true));
        return failure;
    }

    /**
     * The function members of a structure the program holds, named after it
     * where no review named them: the parser's numbers in a project older than
     * this writer, and the tag's names once a typedef names the structure.
     */
    private void nameMembers(DataType type) {
        List<DataType> left = new ArrayList<>();
        java.util.Set<String> taken = Harvest.takenTypes(program);
        for (DataType nested : Owner.programTypesWithin(type)) {
            if (!taken.contains(nested.getName())) Owner.nameFunctionPointerMembers(nested, left);
        }
        if (!Owner.ofTaken(type, taken)) Owner.nameFunctionPointerMembers(type, left);
        owner.removeUnusedParserTypes(left);
    }

    // MARK: - Defining

    /**
     * A change of types as `c` would make it, taken types too, read back and
     * never kept: the texts a proposal of a taken type keeps (§16.1 L2). The
     * caller rolls the transaction back.
     */
    JsonObject check(JsonObject body) throws Exception {
        if (!says(body, "c")) throw new Owner.Failure(400, "invalid", "give the types' C as `c`");
        checking = true;
        try {
            checked.clear();
            define(body);
            JsonObject texts = new JsonObject();
            for (String name : checked) {
                DataType type = Owner.find(manager, name);
                if (type != null) texts.addProperty(name, TypeText.c(type));
            }
            JsonObject answer = owner.identity();
            answer.add("texts", texts);
            return answer;
        } finally {
            checking = false;
        }
    }

    /** True while `check` runs: a taken type may be defined, and nothing is kept. */
    private boolean checking;
    /** The types the checked C defines, by name. */
    private final List<String> checked = new ArrayList<>();

    private JsonObject define(JsonObject body) throws Exception {
        int size = enumSize(body);
        owner.ecBaseTypes();
        JsonObject answer = owner.identity();
        try (Text text = new Text(body.get("c").getAsString())) {
            text.read();
            java.util.Set<String> taken = Harvest.takenTypes(program);
            // Every held type the C edits, before any changes (§16.1 L2).
            List<String> held = new ArrayList<>();
            for (Definition each : text.defined) {
                String name = each.type.getName();
                if (!each.inline && !checking && taken.contains(name) && !held.contains(name)) held.add(name);
            }
            mayEditHeld(held, body);
            for (Definition each : text.defined) {
                if (!each.inline && !checking && taken.contains(each.type.getName())) heldEdited(each.type.getName(), answer, body);
                if (checking && !each.inline && !each.named) checked.add(each.type.getName());
            }
            DataType last = text.last;
            text.finish(size, last);
            // The call's own words last, over the kept ones and over those in the C.
            say(last, body, text);
            for (Definition each : text.defined) each.unchanged = each.before != null && same(each.before, each.type);
            List<Definition> changed = new ArrayList<>();
            for (Definition each : text.defined) if (!each.unchanged) changed.add(each);
            if (!changed.isEmpty()) put(text, changed, answer);

            String library = says(body, "library") ? body.get("library").getAsString().trim() : null;
            String revision = says(body, "revision") ? body.get("revision").getAsString().trim() : null;
            if (revision != null) {
                // A library's older revision: kept in its revision's
                // category, so what is made of it points there and the
                // archive keeps it beside the current type (§16.1 L6).
                ghidra.program.model.data.CategoryPath category = Owner.revisionCategory(library, revision);
                for (Definition each : text.defined) {
                    if (each.inline || each.named) continue;
                    DataType now = standing(each.type);
                    if (now == null) continue;
                    if (!now.getCategoryPath().equals(category)) now.setCategoryPath(category);
                    // The typedef's tag goes with it: `_NAME` beside `NAME`.
                    if (now instanceof TypeDef def && def.getDataType() != null
                        && def.getDataType().getDataTypeManager() == manager
                        && !def.getDataType().getCategoryPath().equals(category)) {
                        def.getDataType().setCategoryPath(category);
                    }
                }
                answer.addProperty("revision", revision);
            } else {
                // Defined without a revision: the current type, out of any
                // revision's category it held (one type of a name, §16.1 L6).
                for (Definition each : text.defined) {
                    if (each.inline || each.named) continue;
                    DataType now = standing(each.type);
                    if (now == null || !Owner.isRevision(now)) continue;
                    now.setCategoryPath(CategoryPath.ROOT);
                    if (now instanceof TypeDef def && def.getDataType() != null
                        && def.getDataType().getDataTypeManager() == manager && Owner.isRevision(def.getDataType())) {
                        def.getDataType().setCategoryPath(CategoryPath.ROOT);
                    }
                }
            }
            DataType type = standing(last);
            for (Definition each : text.defined) {
                if (each.inline || each.named) continue;
                DataType now = standing(each.type);
                if (!each.unchanged && !checking) record(now);
                if (library != null && now != null) Harvest.recordLibrary(program, now.getName(), library);
            }
            display(type, body, answer);
            told(type, answer);
            answer.add("definitions", text.told());
            text.report(answer);
            answer.addProperty("unchanged", changed.isEmpty());
            return answer;
        }
    }

    /** Puts the definitions that are new or changed into the program, and nothing else. */
    private void put(Text text, List<Definition> changed, JsonObject answer) throws Exception {
        Set<String> paths = new HashSet<>(), names = new HashSet<>();
        for (Definition each : changed) {
            paths.add(each.type.getPathName());
            if (each.before != null && each.before.getLength() != each.type.getLength()) names.add(each.type.getName());
        }
        Resized resized = new Resized(names);
        List<BoundEquate> bound = boundEquates(changed);
        List<DataType> inline = new ArrayList<>();
        for (Definition each : changed) {
            if (each.before instanceof Composite held) inline.addAll(namedAfter(held));
        }
        JsonArray replaced = new JsonArray();
        DataTypeConflictHandler handler = new DataTypeConflictHandler() {
            @Override public ConflictResult resolveConflict(DataType added, DataType existing) {
                return paths.contains(added.getPathName()) ? ConflictResult.REPLACE_EXISTING : ConflictResult.USE_EXISTING;
            }
            @Override public boolean shouldUpdate(DataType source, DataType local) { return false; }
            @Override public DataTypeConflictHandler getSubsequentHandler() { return this; }
        };
        for (Definition each : changed) {
            boolean edk2 = each.before != null && !each.inline && !Owner.madeHere(each.before);
            DataType put = manager.resolve(each.type, handler);
            if (put.getName().contains(".conflict") && !each.type.getName().contains(".conflict")) {
                throw new Owner.Failure(500, "not_kept", "Ghidra keeps " + each.type.getName() + " beside another type of "
                    + "that name. Nothing was changed");
            }
            // An EDK2 type defined this review's way is the review's from here on.
            if (edk2) replaced.add(put.getName());
            if (!Owner.madeHere(put)) manager.disassociate(put);
            sayAlike(each.type, put);
            if (put instanceof FunctionDefinition function) dropWrappers(function);
            // A taken structure is the library's (TOOL_CONTRACTS §16.1 L2): a
            // typedef this module gives it leaves its members as they are.
            if (put instanceof TypeDef def && def.getDataType() instanceof Composite) nameMembers(put);
        }
        if (replaced.size() > 0) answer.add("edk2_replaced", replaced);
        // A member renamed or gone leaves the type that was named after it.
        Map<String, String> recorded = Harvest.reviewTypes(program);
        for (DataType each : inline) {
            if (manager.contains(each) && !recorded.containsKey(each.getName()) && Owner.madeHere(each)
                && owner.typeUsedBy(each, 1).isEmpty()) manager.remove(each);
        }
        resized.settle(answer);
        JsonArray orphaned = new JsonArray();
        int kept = rebindEquates(bound, orphaned);
        if (kept > 0) answer.addProperty("equates_kept", kept);
        // A member renamed or dropped leaves its operands with no name: listed,
        // so the review puts them right with `ghidra_equate`.
        if (orphaned.size() > 0) answer.add("equates_orphaned", orphaned);
    }

    /** The types of a structure's members that are named after it and the member. */
    private List<DataType> namedAfter(Composite held) {
        List<DataType> found = new ArrayList<>();
        String stem = Owner.memberStem(held);
        for (DataTypeComponent component : held.getDefinedComponents()) {
            DataType type = pointee(component.getDataType());
            if (type != null && type.getName().equals(stem + "_" + part(component))) found.add(type);
        }
        return found;
    }

    /** What a member adds to the name of the type written in it. */
    private static String part(DataTypeComponent component) {
        String field = component.getFieldName();
        return field == null || field.isEmpty() ? String.format("Part%X", component.getOffset()) : field;
    }

    /** The program's type that a type of the text is, or becomes. */
    private DataType standing(DataType type) { return standing(type.getName(), type instanceof FunctionDefinition); }

    private DataType standing(String name, boolean function) {
        List<DataType> found = new ArrayList<>();
        Owner.findNamed(manager, name, found);
        DataType first = null;
        for (DataType each : found) {
            if (!each.getName().equals(name) || each instanceof BuiltInDataType
                || each instanceof FunctionDefinition != function) continue;
            // The program's own before one taken from an archive.
            if (Owner.madeHere(each)) return each;
            if (first == null) first = each;
        }
        return first;
    }

    /**
     * A wrapper `typedef X X;` over the function definition X, the parser's of
     * an older build or an archive's: the definition stands in its place
     * (issues ddb578ae, 78ba6eb8).
     */
    private void dropWrappers(FunctionDefinition function) throws Exception {
        List<DataType> named = new ArrayList<>();
        Owner.findNamed(manager, function.getName(), named);
        for (DataType type : named) {
            if (is(type, function) || !(type instanceof TypeDef def)
                || !(def.getBaseDataType() instanceof FunctionDefinition)
                || def.getDataType() instanceof Pointer) continue;
            manager.replaceDataType(type, function, false);
            if (manager.contains(type)) manager.remove(type);
        }
    }

    /** The comments and the description of `from` on `to`, where they differ. */
    private static void sayAlike(DataType from, DataType to) {
        DataType base = stripped(to);
        Map<String, String> wanted = fieldComments(from), held = fieldComments(to);
        Set<String> members = new LinkedHashSet<>(held.keySet());
        members.addAll(wanted.keySet());
        for (String member : members) {
            String text = wanted.getOrDefault(member, "");
            if (!text.equals(held.getOrDefault(member, ""))) comment(base, member, text);
        }
        if (!(from instanceof Composite) && !(from instanceof Enum)) return;
        String text = from.getDescription() == null ? "" : from.getDescription();
        if (!text.equals(to.getDescription() == null ? "" : to.getDescription())) to.setDescription(text.isEmpty() ? null : text);
    }

    /** One type of a text, and the program's it is or takes the place of. */
    private final class Definition {
        final DataType type;
        /** The program's, as it was before this call; null where there was none. */
        final DataType before;
        /** The C gives it a structure's or an enum's body. */
        final boolean body;
        /** Made of a member the C gives no type name of its own. */
        final boolean inline;
        /** A typedef of the same text names it: the answer tells of the typedef. */
        boolean named;

        Definition(DataType type, boolean body, boolean inline) {
            this.type = type;
            this.body = body;
            this.inline = inline;
            this.before = standing(type);
        }

        /** Compared once the text is finished, before anything is put: `before` is then the new type. */
        boolean unchanged;
    }

    /**
     * Whether two types are one, in what the C says and in what is said beside
     * it: the comparison the merge into the shared types makes.
     */
    static boolean same(DataType a, DataType b) {
        return a instanceof FunctionDefinition == b instanceof FunctionDefinition
            && a.getLength() == b.getLength() && Owner.sameShape(a, b, new HashSet<>())
            && Owner.sameTexts(a, b) && !Owner.memberTypesRenamed(a, b);
    }

    /** The same type of the same set, whichever object stands for it. */
    private static boolean is(DataType a, DataType b) {
        return a == b || a != null && b != null && a.getDataTypeManager() != null
            && a.getDataTypeManager() == b.getDataTypeManager()
            && a.getDataTypeManager().getID(a) == b.getDataTypeManager().getID(b);
    }

    /** Through typedefs, what a name stands for. */
    private static DataType stripped(DataType type) {
        return type instanceof TypeDef def && def.getBaseDataType() != null ? def.getBaseDataType() : type;
    }

    /** Through pointers and arrays, what they are made of. */
    private static DataType pointee(DataType type) {
        while (type instanceof Pointer || type instanceof Array) {
            type = type instanceof Pointer pointer ? pointer.getDataType() : ((Array) type).getDataType();
        }
        return type;
    }

    /** Whether a typedef comes to `name` through typedefs, pointers and arrays: `typedef X * X;` is no type (issue 07cb5e92). */
    private static boolean reaches(DataType type, String name) {
        DataType at = ((TypeDef) type).getDataType();
        for (int depth = 0; at != null && depth < 64; depth++) {
            if (at.getName().equals(name)) return true;
            if (at instanceof TypeDef next) at = next.getDataType();
            else if (at instanceof Pointer || at instanceof Array) at = pointee(at);
            else return false;
        }
        return false;
    }

    /** The types of one text, apart from the program's. */
    private final class Text implements AutoCloseable {
        private final String c;
        private final StandAloneDataTypeManager lone;
        private final int transaction;
        final List<Definition> defined = new ArrayList<>();
        DataType last;
        /** The function types the parser named after the parameter that points at them. */
        private final Set<String> callbacks = new HashSet<>();
        private int commentsKept, commentsFromC;
        private final JsonArray unplaced = new JsonArray(), notKept = new JsonArray(), fromLsb = new JsonArray(),
            membersReplaced = new JsonArray();

        Text(String given) {
            c = tagAnonymous(Owner.edk2C(given));
            lone = new StandAloneDataTypeManager("text", manager.getDataOrganization());
            transaction = lone.startTransaction("text");
        }

        @Override public void close() {
            lone.endTransaction(transaction, true);
            lone.close();
        }

        /** The text read, looking names up in the program, the shared types and EDK2. */
        void read() throws Exception {
            List<DataTypeManager> lookups = new ArrayList<>();
            lookups.add(manager);
            if (owner.reviewImports() != null) lookups.add(owner.reviewImports());
            if (owner.edk2Types() != null) lookups.add(owner.edk2Types());
            Set<String> bodies = new HashSet<>(declaredNames(c));
            Map<String, DataType> typedefs = new HashMap<>();
            Set<String> names = new LinkedHashSet<>(), mentioned = new LinkedHashSet<>();
            // A pointer that says its memory is a type the text before it
            // must have: such a text is read one declaration at a time.
            boolean memories = owner.memories.saysMemory(c);
            StringBuilder packing = new StringBuilder();
            for (String part : memories ? topLevelDeclarations(c) : List.of(c)) {
                if (memories) {
                    String before = packing.toString();
                    Matcher pack = Pattern.compile("(?m)^\\s*#\\s*pragma\\s+pack.*$").matcher(part);
                    while (pack.find()) packing.append(pack.group().trim()).append('\n');
                    part = owner.memories.readC(part, lone, name -> named(name, lookups));
                    String bare = part.replaceAll("(?s)/\\*.*?\\*/|//[^\\n]*", " ").replaceAll("(?m)^\\s*#.*$", " ");
                    Matcher itself = Pattern.compile("(?s)\\s*typedef\\s+([A-Za-z_][A-Za-z0-9_]*)\\s+\\1\\s*;\\s*")
                        .matcher(bare);
                    if (itself.matches() && lone.getDataType(CategoryPath.ROOT, itself.group(1)) != null) {
                        names.add(itself.group(1));
                        last = lone.getDataType(CategoryPath.ROOT, itself.group(1));
                        continue;
                    }
                    if (bare.isBlank()) continue;
                    part = before + part;
                }
                CParser parser = new CParser(lone, true, lookups.toArray(new DataTypeManager[0]));
                DataType parsed;
                try {
                    parsed = parser.parse(part);
                } catch (Exception error) {
                    throw refusal(error.getMessage());
                }
                if (parsed != null) last = parsed;
                for (String name : parser.getComposites().keySet()) (bodies.contains(name) ? names : mentioned).add(name);
                for (String name : parser.getEnums().keySet()) if (bodies.contains(name)) names.add(name);
                names.addAll(parser.getTypes().keySet());
                typedefs.putAll(parser.getTypes());
                callbacks.addAll(parser.getFunctions().keySet());
            }
            callbacks.removeAll(typedefs.keySet());
            if (last == null || names.isEmpty()) throw new Owner.Failure(400, "invalid", "the C declares no type; a function type is written "
                + "`typedef R NAME(…);`");
            String end = Owner.withoutConflictCopy(last.getName());
            mentioned.removeAll(names);
            List<DataType> types = new ArrayList<>();
            for (String name : names) {
                DataType type = lone.getDataType(CategoryPath.ROOT, name), typedef = typedefs.get(name);
                if (typedef != null && !typedef.getName().equals(name)) {
                    // The name was read as the program's type before the text
                    // gave it to a typedef, which Ghidra then set aside.
                    if (reaches(typedef, name)) {
                        throw new Owner.Failure(400, "invalid", name + " would be a typedef of itself; write `typedef R (*" + name
                            + ")(…);` for a function pointer. Nothing was changed");
                    }
                    if (type != null) lone.replaceDataType(type, typedef, false);
                    typedef.setName(name);
                    type = typedef;
                }
                if (type instanceof TypeDef def) {
                    DataType pointed = def.getDataType() instanceof Pointer pointer ? pointer.getDataType() : def.getDataType();
                    // `typedef R X(…)` is the function definition X, and
                    // `typedef R (*X)(…)` a pointer to one of the same name.
                    if (pointed instanceof FunctionDefinition function && function.getName().equals(name)) {
                        types.add(function);
                        if (!(def.getDataType() instanceof Pointer)) {
                            lone.replaceDataType(def, function, false);
                            if (lone.contains(def)) lone.remove(def);
                            continue;
                        }
                    }
                }
                if (type != null) types.add(type);
            }
            Set<DataType> inline = nameInline(types);
            for (DataType type : types) {
                defined.add(new Definition(type, bodies.contains(type.getName()), inline.stream().anyMatch(each -> is(each, type))));
            }
            boolean ended = false;
            for (Definition each : defined) {
                if (each.type.getName().equals(end) && (!ended || each.type instanceof TypeDef)) {
                    last = each.type;
                    ended = true;
                }
                if (each.type instanceof TypeDef def) {
                    DataType base = def.getDataType() instanceof Pointer pointer ? pointer.getDataType() : def.getDataType();
                    for (Definition other : defined) {
                        if (is(other.type, base) && (base instanceof FunctionDefinition ? base.getName().equals(def.getName())
                            : is(def.getDataType(), base) && !(base instanceof TypeDef))) other.named = true;
                    }
                }
                adoptPlace(each);
            }
            mentioned.forEach(name -> fillMentioned(name, lookups));
            // Two archives' types of one path: the copy Ghidra set aside is
            // the one the text has, so that no second one reaches the program.
            List<DataType> all = new ArrayList<>();
            lone.getAllDataTypes(all);
            for (DataType type : all) {
                if (type.isDeleted() || type instanceof Pointer || type instanceof Array
                    || !type.getName().matches(".*\\.conflict\\d*")) continue;
                DataType base = lone.getDataType(type.getCategoryPath(), Owner.withoutConflictCopy(type.getName()));
                if (base != null && !is(base, type)) lone.replaceDataType(type, base, false);
            }
        }

        private Owner.Failure refusal(String said) {
            Matcher missing = Pattern.compile("Undefined data type \"([A-Za-z_][A-Za-z0-9_]*)\"").matcher(String.valueOf(said));
            if (!missing.find()) return new Owner.Failure(400, "invalid", "the C does not parse: " + said);
            return new Owner.Failure(400, "unknown_type", "the C names a type nobody holds: " + missing.group(1) + " ("
                + said + "). " + owner.otherBoards(missing.group(1)) + "Nothing was changed");
        }

        /** A type by name as this text reads it: its own, then the program's, the shared, EDK2's. */
        private DataType named(String name, List<DataTypeManager> lookups) {
            List<DataTypeManager> all = new ArrayList<>(List.of(lone));
            all.addAll(lookups);
            for (DataTypeManager each : all) {
                DataType found = Owner.find(each, name);
                if (found != null && found.getName().equals(name)) return each == lone ? found : lone.resolve(found, STANDS);
            }
            // The structure this declaration is about to define, pointing at itself.
            if (Pattern.compile("\\bstruct\\s+" + Pattern.quote(name) + "\\s*\\{").matcher(c).find()) {
                return lone.resolve(new StructureDataType(CategoryPath.ROOT, name, 0, lone), STANDS);
            }
            return null;
        }

        /**
         * The types the C gives no name — a member's function type, a nested
         * structure, a prototype's callback — named after what holds them
         * (`STRUCT_Field`): the parser numbers them from one in every text, and
         * two texts' `_func_1` are two types. Adds them to `types`.
         */
        private Set<DataType> nameInline(List<DataType> types) throws Exception {
            Set<DataType> inline = java.util.Collections.newSetFromMap(new IdentityHashMap<>());
            for (int at = 0; at < types.size(); at++) {
                DataType type = types.get(at);
                String stem = stem(type, types);
                if (type instanceof Composite composite) {
                    for (DataTypeComponent component : composite.getDefinedComponents()) {
                        if (component.isBitFieldComponent()) continue;
                        String field = component.getFieldName();
                        boolean unnamed = field == null || field.isEmpty();
                        DataType held = pointee(component.getDataType());
                        if (nameOne(type, held, stem + "_" + part(component), types, inline)) continue;
                        // The function type of another structure's member of the
                        // same name is this member's own from here on.
                        if (!unnamed && held instanceof FunctionDefinition function
                            && !function.getName().equals(stem + "_" + field)
                            && Owner.madeUpMemberName(function.getName(), stem + "_" + field, field)
                            && (is(component.getDataType(), held)
                                || component.getDataType() instanceof Pointer pointer && is(pointer.getDataType(), held))) {
                            DataType own = function.copy(lone);
                            own.setName(stem + "_" + field);
                            own = lone.resolve(own, DataTypeConflictHandler.REPLACE_HANDLER);
                            Owner.setMemberType(composite, component, is(component.getDataType(), held) ? own : lone.getPointer(own));
                            types.add(own);
                            inline.add(own);
                        }
                    }
                } else if (type instanceof FunctionDefinition function) {
                    nameOne(type, pointee(function.getReturnType()), stem + "_Result", types, inline);
                    for (ParameterDefinition each : function.getArguments()) {
                        String name = Owner.placeholderParameter(each.getName()) ? "Param" + each.getOrdinal() : each.getName();
                        nameOne(type, pointee(each.getDataType()), stem + "_" + name, types, inline);
                    }
                } else if (type instanceof TypeDef def) {
                    nameOne(type, pointee(def.getDataType()), stem + "_Target", types, inline);
                }
            }
            return inline;
        }

        private boolean nameOne(DataType holder, DataType held, String wanted, List<DataType> types, Set<DataType> inline) throws Exception {
            if (held == null || !MADE_UP.matcher(held.getName()).matches()
                && !(held instanceof FunctionDefinition && callbacks.contains(held.getName()))) return false;
            for (DataType each : types) if (is(each, held)) return true;
            String free = wanted;
            for (int at = 2; taken(holder, held, free, types); at++) free = wanted + "_" + at;
            DataType there = lone.getDataType(held.getCategoryPath(), free);
            if (there != null && !is(there, held)) lone.replaceDataType(there, held, false);
            held.setName(free);
            types.add(held);
            inline.add(held);
            return true;
        }

        /**
         * Whether another type has the name: `A_B_C` is member `C` of `A_B` as
         * well as `B_C` of `A`. The program's own of that name is taken over
         * where the holder has it already, or where nothing uses it.
         */
        private boolean taken(DataType holder, DataType held, String name, List<DataType> types) {
            for (DataType each : types) {
                if (each.getName().equals(name) && each instanceof FunctionDefinition == held instanceof FunctionDefinition) return true;
            }
            DataType prior = standing(name, held instanceof FunctionDefinition);
            if (prior == null) return false;
            DataType before = standing(holder);
            if (before instanceof Composite composite) {
                for (DataTypeComponent each : composite.getDefinedComponents()) if (is(pointee(each.getDataType()), prior)) return false;
            } else if (before != null && owner.typeUsedBy(prior, 8).stream().anyMatch(use -> use.equals("type " + before.getName()))) {
                return false;
            }
            return !owner.typeUsedBy(prior, 1).isEmpty();
        }

        /** What the types inside `type` are named after: the typedef that names the structure, where one does. */
        private String stem(DataType type, List<DataType> types) {
            String name = type.getName();
            if (!(type instanceof Composite) || !name.startsWith("_")) return name;
            for (DataType each : types) if (each instanceof TypeDef def && is(def.getDataType(), type)) return def.getName();
            DataType held = standing(type);
            return held == null ? name : Owner.memberStem(held);
        }

        /**
         * The place of the program's type of that name for the text's: the
         * shared types live in a category of their own, and a type defined
         * again stays where it was (issue 0718ba54). A copy of the old one that
         * came along inside another type becomes the new.
         */
        private void adoptPlace(Definition each) throws Exception {
            List<DataType> copies = new ArrayList<>();
            Owner.findNamed(lone, each.type.getName(), copies);
            for (DataType copy : copies) {
                if (is(copy, each.type) || !copy.getName().equals(each.type.getName())
                    || copy instanceof FunctionDefinition != each.type instanceof FunctionDefinition) continue;
                lone.replaceDataType(copy, each.type, false);
            }
            if (each.before != null && !each.before.getCategoryPath().equals(each.type.getCategoryPath())) {
                each.type.setCategoryPath(each.before.getCategoryPath());
            }
            if (each.inline && each.type instanceof FunctionDefinition fresh && each.before instanceof FunctionDefinition old
                && !Owner.sameSignature(fresh, old)) membersReplaced.add(fresh.getName());
        }

        /** A structure the text only points at, `struct _X *`: the one the program or an archive holds. */
        private void fillMentioned(String name, List<DataTypeManager> lookups) {
            DataType empty = lone.getDataType(CategoryPath.ROOT, name);
            if (!(empty instanceof Composite composite) || composite.getNumComponents() > 0) return;
            for (DataTypeManager each : lookups) {
                List<DataType> found = new ArrayList<>();
                Owner.findNamed(each, name, found);
                for (DataType type : found) {
                    if (!(type instanceof Composite) || !type.getName().equals(name)) continue;
                    DataType copy = type.getCategoryPath().equals(CategoryPath.ROOT) && each == manager
                        ? empty : lone.resolve(type, STANDS);
                    if (is(copy, empty)) return;
                    try {
                        lone.replaceDataType(empty, copy, false);
                    } catch (Exception refused) {
                        throw new IllegalStateException(name + ": " + refused.getMessage(), refused);
                    }
                    return;
                }
            }
        }

        /** What the C does not say: kept from the program's type, or read beside the members. */
        void finish(int size, DataType last) throws Exception {
            DataType end = stripped(last);
            if (size != 0 && !(end instanceof Enum)) {
                throw new Owner.Failure(400, "invalid", "`size` is for an enum; " + last.getName() + " is not one");
            }
            // The enums' widths first: a structure is laid out over them.
            for (Definition each : defined) {
                if (!(each.type instanceof Enum values)) continue;
                unsignedEnumMembers(values, c);
                width(values, previous(each) instanceof Enum old ? old.getLength() : 0, is(values, end) ? size : 0);
            }
            for (Definition each : defined) {
                DataType before = previous(each);
                if (each.type instanceof FunctionDefinition fresh) convention(fresh, before);
                if (each.type instanceof Union union && owner.memories.several()) noBitFieldsOf(union);
                if (each.type instanceof Structure structure && owner.memories.several() && lsbFirstBitFields(structure)) {
                    fromLsb.add(structure.getName());
                }
                if (before != null) keepTexts(each.type, before);
            }
            for (String declaration : topLevelDeclarations(c)) {
                Map<String, String> comments = memberComments(declaration);
                if (comments.isEmpty()) continue;
                DataType commented = null;
                List<String> names = declaredNames(declaration);
                for (Definition each : defined) if (names.contains(each.type.getName())) commented = stripped(each.type);
                if (commented == null) commented = end;
                for (Map.Entry<String, String> member : comments.entrySet()) {
                    if (member.getKey().startsWith("\u0000") || !comment(commented, member.getKey(), member.getValue())) {
                        unplaced.add(member.getValue());
                    } else {
                        commentsFromC++;
                    }
                }
            }
        }

        /** The structure or enum the program had for this one, also where one of the two is under its typedef's name alone. */
        private DataType previous(Definition each) {
            if (each.before != null) return each.type instanceof TypeDef ? each.before : stripped(each.before);
            for (Definition other : defined) {
                if (other.type instanceof TypeDef def && is(def.getDataType(), each.type) && other.before != null) {
                    return stripped(other.before);
                }
            }
            return null;
        }

        private void keepTexts(DataType type, DataType before) {
            if (!(type instanceof Composite) && !(type instanceof Enum)) return;
            Map<String, String> now = fieldComments(type);
            for (Map.Entry<String, String> kept : fieldComments(before).entrySet()) {
                if (now.containsKey(kept.getKey())) continue;
                if (comment(type, kept.getKey(), kept.getValue())) { commentsKept++; continue; }
                JsonObject lost = new JsonObject();
                lost.addProperty("type", type.getName());
                lost.addProperty("member", kept.getKey());
                lost.addProperty("comment", kept.getValue());
                lost.addProperty("why", "the new definition has no such member");
                notKept.add(lost);
            }
            String description = before.getDescription();
            if (description != null && !description.isEmpty()) type.setDescription(description);
        }

        /** The convention the C cannot say, EFIAPI: the program's type's, or the 32-bit default. */
        private void convention(FunctionDefinition fresh, DataType before) throws Exception {
            if (!CompilerSpec.CALLING_CONVENTION_unknown.equals(fresh.getCallingConventionName())) return;
            String held = before instanceof FunctionDefinition old ? old.getCallingConventionName() : null;
            if (held != null && !CompilerSpec.CALLING_CONVENTION_unknown.equals(held)) fresh.setCallingConvention(held);
            else if (program.getDefaultPointerSize() == 4
                     && program.getCompilerSpec().getCallingConvention("__cdecl") != null) fresh.setCallingConvention("__cdecl");
        }

        JsonArray told() {
            JsonArray told = new JsonArray();
            for (Definition each : defined) {
                if (each.named) continue;
                DataType now = standing(each.type);
                JsonObject item = new JsonObject();
                item.addProperty("name", each.type.getName());
                item.addProperty("state", each.before == null ? "new" : each.unchanged ? "unchanged" : "changed");
                if (now != null) {
                    item.addProperty("path", now.getPathName());
                    item.addProperty("size", now.getLength());
                }
                told.add(item);
            }
            return told;
        }

        void report(JsonObject answer) {
            // Always there, zero included: a reader can tell "nothing came
            // back" from a build without the field.
            answer.addProperty("comments_kept", commentsKept);
            if (commentsFromC > 0) answer.addProperty("comments_from_c", commentsFromC);
            if (unplaced.size() > 0) answer.add("comments_not_placed", unplaced);
            if (notKept.size() > 0) answer.add("not_kept", notKept);
            if (fromLsb.size() > 0) answer.add("bit_fields_from_lsb", fromLsb);
            if (membersReplaced.size() > 0) answer.add("member_types_replaced", membersReplaced);
        }
    }

    // MARK: - What a type is said to be

    /** The call's description and comments, on a type of a text or of the program; written where they differ. */
    private static void say(DataType type, JsonObject body, Text text) throws Exception {
        DataType base = stripped(type);
        if (body.has("description") && !body.get("description").isJsonNull()) {
            String description = body.get("description").getAsString();
            if (description.isBlank()) description = "";
            // A typedef keeps no description of its own in Ghidra: the type it names does.
            if (!description.equals(base.getDescription() == null ? "" : base.getDescription())) {
                base.setDescription(description.isEmpty() ? null : description);
            }
        }
        if (!body.has("comments") || !body.get("comments").isJsonObject()) return;
        JsonObject comments = body.getAsJsonObject("comments");
        Map<String, String> held = fieldComments(base);
        List<String> missing = new ArrayList<>();
        for (String member : comments.keySet()) {
            String said = comments.get(member).isJsonNull() ? "" : comments.get(member).getAsString();
            if (said.isBlank()) said = "";
            if (!said.isEmpty() && said.equals(held.get(member))) continue;
            if (said.isEmpty() && !held.containsKey(member) && hasMember(base, member)) continue;
            if (!comment(base, member, said)) missing.add(member);
        }
        if (!missing.isEmpty()) throw new Owner.Failure(404, type.getName() + " has no " + String.join(", ", missing));
    }

    private static boolean hasMember(DataType type, String member) {
        if (type instanceof Enum values) return values.contains(member);
        if (!(type instanceof Composite composite)) return false;
        for (DataTypeComponent each : composite.getDefinedComponents()) {
            if (member.equals(ExportCode.fieldName(each))) return true;
        }
        return false;
    }

    /** How each field's value is shown: checked whole before any of it is written. */
    private void display(DataType type, JsonObject body, JsonObject answer) throws Exception {
        JsonObject held = Harvest.displays(program).get(type.getName());
        if (body.has("display") && !body.get("display").isJsonNull()) {
            if (!body.get("display").isJsonObject()) throw new Owner.Failure(400, "display is an object: field -> display");
            Map<String, JsonObject> displays = new LinkedHashMap<>();
            JsonObject given = body.getAsJsonObject("display");
            for (String field : given.keySet()) {
                if (!(stripped(type) instanceof Composite composite) || java.util.Arrays.stream(composite.getDefinedComponents())
                        .noneMatch(component -> field.equals(component.getFieldName()))) {
                    throw new Owner.Failure(404, type.getName() + " has no field " + field);
                }
                displays.put(field, given.get(field).isJsonNull() ? null : checkedDisplay(field, given.get(field)));
            }
            for (Map.Entry<String, JsonObject> each : displays.entrySet()) {
                if (Objects.equals(held == null ? null : held.get(each.getKey()), each.getValue())) continue;
                Harvest.recordDisplay(program, type.getName(), each.getKey(), each.getValue());
            }
            if (!displays.isEmpty()) answer.addProperty("display_set", displays.size());
            held = Harvest.displays(program).get(type.getName());
        }
        if (held != null) answer.add("display", held);
    }

    /** The type in the review's list, in its C as the program holds it now: two equal definitions leave one text. */
    private void record(DataType type) {
        Harvest.recordType(program, type.getName(), ExportCode.typeC(type));
        owner.noteTypeWritten(type.getName());
        owner.recordOtherName(type);
    }

    private void told(DataType type, JsonObject answer) {
        answer.addProperty("name", type.getName());
        answer.addProperty("path", type.getPathName());
        answer.addProperty("size", type.getLength());
        if (stripped(type) instanceof Composite composite) answer.addProperty("alignment", composite.getAlignment());
        String into = owner.memories.pointsInto(type);
        if (into != null) answer.addProperty("points_into", into);
        answer.addProperty("c", ExportCode.typeC(type));
    }

    // MARK: - What follows a change of size

    /**
     * The places that hold a type by value, read before its size changes and
     * settled after: a datum is laid out again, one that has no room is
     * refused with what stands there, and the rest — locals, whose storage is
     * the function's, and the structures around it — is listed.
     */
    private final class Resized {
        private record Datum(Address at, int length) {}
        private record Local(Function function, String name, String storage, int length) {}

        private final Set<String> names;
        private final Map<String, Integer> types = new LinkedHashMap<>(), around = new LinkedHashMap<>();
        private final List<Datum> data = new ArrayList<>();
        private final List<Local> locals = new ArrayList<>();

        Resized(Set<String> names) {
            this.names = names;
            Map<DataType, Boolean> memo = new IdentityHashMap<>();
            Iterator<DataType> all = manager.getAllDataTypes();
            while (all.hasNext()) {
                DataType type = all.next();
                if (type instanceof Pointer || type instanceof Array || type instanceof FunctionDefinition
                    || type instanceof BuiltInDataType) continue;
                if (names.contains(type.getName())) types.put(type.getPathName(), type.getLength());
                else if (holds(type, memo)) around.put(type.getPathName(), type.getLength());
            }
            if (types.isEmpty()) return;
            for (Data datum : program.getListing().getDefinedData(true)) {
                if (holds(datum.getDataType(), memo)) data.add(new Datum(datum.getMinAddress(), datum.getLength()));
            }
            for (Function function : program.getFunctionManager().getFunctions(true)) {
                for (Variable variable : function.getAllVariables()) {
                    if (holds(variable.getDataType(), memo)) {
                        locals.add(new Local(function, variable.getName(), String.valueOf(variable.getVariableStorage()),
                                             variable.getDataType().getLength()));
                    }
                }
            }
        }

        private boolean holds(DataType type, Map<DataType, Boolean> memo) {
            if (type == null || type instanceof Pointer || type instanceof FunctionDefinition) return false;
            if (names.contains(type.getName())) return true;
            Boolean known = memo.get(type);
            if (known != null) return known;
            memo.put(type, false);
            boolean found = false;
            if (type instanceof Array array) found = holds(array.getDataType(), memo);
            else if (type instanceof TypeDef def) found = holds(def.getDataType(), memo);
            else if (type instanceof Composite composite) {
                for (DataTypeComponent each : composite.getDefinedComponents()) {
                    if (holds(each.getDataType(), memo)) { found = true; break; }
                }
            }
            memo.put(type, found);
            return found;
        }

        void settle(JsonObject answer) throws Exception {
            JsonArray sizes = sizes(types);
            if (sizes.size() == 0) return;
            JsonArray moved = new JsonArray(), inWay = new JsonArray(), held = new JsonArray();
            for (Datum datum : data) {
                Data now = program.getListing().getDefinedDataAt(datum.at());
                if (now == null) continue;
                int size = now.getDataType().getLength();
                if (size <= 0 || size == datum.length()) continue;
                if (size > datum.length()) inTheWay(datum, size, inWay);
                if (inWay.size() > 0) continue;
                if (now.getLength() != size) {
                    ghidra.program.model.data.DataUtilities.createData(program, datum.at(), now.getDataType(), -1,
                        ghidra.program.model.data.DataUtilities.ClearDataMode.CLEAR_ALL_CONFLICT_DATA);
                }
                JsonObject item = new JsonObject();
                item.addProperty("address", Owner.hex(datum.at()));
                Symbol symbol = program.getSymbolTable().getPrimarySymbol(datum.at());
                if (symbol != null) item.addProperty("name", symbol.getName());
                item.addProperty("was", datum.length());
                item.addProperty("now", size);
                moved.add(item);
            }
            if (inWay.size() > 0) {
                throw new Owner.Failure(409, "overlap", "the new size lays a datum of the type over what stands after it: "
                    + inWay + ". Nothing was changed");
            }
            for (Local local : locals) {
                Variable now = null;
                for (Variable each : local.function().getAllVariables()) {
                    if (each.getName().equals(local.name())) now = each;
                }
                if (now == null || now.getDataType().getLength() == local.length()) continue;
                JsonObject item = new JsonObject();
                item.addProperty("entry", Owner.hex(local.function().getEntryPoint()));
                item.addProperty("function", local.function().getName());
                item.addProperty("name", local.name());
                item.addProperty("storage", local.storage());
                item.addProperty("was", local.length());
                item.addProperty("now", now.getDataType().getLength());
                held.add(item);
            }
            JsonObject resized = new JsonObject();
            resized.add("types", sizes);
            JsonArray structures = sizes(around);
            if (structures.size() > 0) resized.add("structures", structures);
            if (moved.size() > 0) resized.add("data", moved);
            if (held.size() > 0) resized.add("locals", held);
            answer.add("resized", resized);
        }

        private JsonArray sizes(Map<String, Integer> was) {
            JsonArray changed = new JsonArray();
            for (Map.Entry<String, Integer> each : was.entrySet()) {
                DataType now = manager.getDataType(each.getKey());
                if (now == null || now.getLength() == each.getValue()) continue;
                JsonObject item = new JsonObject();
                item.addProperty("name", now.getName());
                item.addProperty("was", each.getValue());
                item.addProperty("now", now.getLength());
                changed.add(item);
            }
            return changed;
        }

        /** What stands where a datum would grow: an instruction, another datum, a name, the end of the memory. */
        private void inTheWay(Datum datum, int size, JsonArray found) throws Exception {
            Address from = datum.at().add(datum.length()), last;
            try {
                last = datum.at().addNoWrap(size - 1);
            } catch (ghidra.program.model.address.AddressOverflowException error) {
                last = null;
            }
            JsonObject item = new JsonObject();
            item.addProperty("datum", Owner.hex(datum.at()));
            if (last == null || !program.getMemory().contains(datum.at(), last)) {
                item.addProperty("at", Owner.hex(from));
                item.addProperty("is", "the end of the memory block");
                found.add(item);
                return;
            }
            ghidra.program.model.listing.CodeUnit unit = program.getListing().getDefinedCodeUnitAfter(from.previous());
            while (unit != null && unit.getMinAddress().compareTo(from) < 0) {
                unit = program.getListing().getDefinedCodeUnitAfter(unit.getMaxAddress());
            }
            if (unit != null && unit.getMinAddress().compareTo(last) <= 0) {
                item.addProperty("at", Owner.hex(unit.getMinAddress()));
                Symbol symbol = program.getSymbolTable().getPrimarySymbol(unit.getMinAddress());
                item.addProperty("is", unit instanceof Data data
                    ? data.getDataType().getDisplayName() + (symbol == null ? "" : " " + symbol.getName()) : "code");
                found.add(item);
                return;
            }
            for (Symbol symbol : program.getSymbolTable().getSymbols(
                    new ghidra.program.model.address.AddressSet(from, last), ghidra.program.model.symbol.SymbolType.LABEL, true)) {
                if (symbol.getSource() == ghidra.program.model.symbol.SourceType.DEFAULT) continue;
                item.addProperty("at", Owner.hex(symbol.getAddress()));
                item.addProperty("is", symbol.getName());
                found.add(item);
                return;
            }
        }
    }

    // MARK: - Equates

    /** An equate bound to a member of an enum, as it was before the enum was defined again. */
    private record BoundEquate(String enumName, String member, long value, String equateName) {}

    private List<BoundEquate> boundEquates(List<Definition> changed) {
        Map<Long, String> byId = new HashMap<>();
        for (Definition each : changed) {
            DataType before = each.before == null ? null : stripped(each.before);
            if (before instanceof Enum e && e.getUniversalID() != null) byId.put(e.getUniversalID().getValue(), each.type.getName());
        }
        List<BoundEquate> bound = new ArrayList<>();
        if (byId.isEmpty()) return bound;
        Iterator<Equate> all = program.getEquateTable().getEquates();
        while (all.hasNext()) {
            Equate equate = all.next();
            if (!equate.isEnumBased() || !equate.isValidUUID() || equate.getEnumUUID() == null) continue;
            String name = byId.get(equate.getEnumUUID().getValue());
            if (name == null) continue;
            DataType held = manager.findDataTypeForID(equate.getEnumUUID());
            bound.add(new BoundEquate(name, held instanceof Enum e ? e.getName(equate.getValue()) : null, equate.getValue(),
                                      equate.getName()));
        }
        return bound;
    }

    /**
     * Each bound equate moved to the enum of the same name as it is now: its
     * operands keep the member where the member keeps its name and value.
     * The rest are listed in `orphaned`, by operand address.
     */
    private int rebindEquates(List<BoundEquate> bound, JsonArray orphaned) {
        int kept = 0;
        EquateTable table = program.getEquateTable();
        for (BoundEquate was : bound) {
            Equate old = table.getEquate(was.equateName());
            if (old == null) continue;
            DataType now = Owner.find(manager, was.enumName());
            if (now instanceof TypeDef def) now = def.getBaseDataType();
            Enum e = now instanceof Enum found ? found : null;
            boolean same = e != null && was.member() != null && e.contains(was.member())
                && e.getValue(was.member()) == was.value();
            if (!same) {
                for (EquateReference reference : old.getReferences()) {
                    JsonObject place = new JsonObject();
                    place.addProperty("address", Owner.hex(reference.getAddress()));
                    place.addProperty("value", "0x" + Long.toHexString(was.value()).toUpperCase());
                    if (was.member() != null) place.addProperty("member", was.member());
                    place.addProperty("enum", was.enumName());
                    orphaned.add(place);
                }
                continue;
            }
            String formatted = ghidra.program.database.symbol.EquateManager
                .formatNameForEquate(e.getUniversalID(), was.value());
            if (formatted.equals(old.getName())) { kept += old.getReferenceCount(); continue; }
            Equate moved = table.getEquate(formatted);
            try {
                if (moved == null) moved = table.createEquate(formatted, was.value());
            } catch (Exception error) {
                continue;
            }
            for (EquateReference reference : old.getReferences()) {
                if (reference.getDynamicHashValue() != 0) {
                    moved.addReference(reference.getDynamicHashValue(), reference.getAddress());
                } else {
                    moved.addReference(reference.getAddress(), reference.getOpIndex());
                }
                kept++;
            }
            table.removeEquate(old.getName());
        }
        return kept;
    }

    // MARK: - The C

    /** The `size` of a type call: 0 when absent; 1 to 8 bytes, or refused. */
    private static int enumSize(JsonObject body) throws Owner.Failure {
        if (!body.has("size") || body.get("size").isJsonNull()) return 0;
        try {
            int size = body.get("size").getAsInt();
            if (size >= 1 && size <= 8) return size;
        } catch (RuntimeException notANumber) {
            // Said below.
        }
        throw new Owner.Failure(400, "invalid", "size is an enum's width in bytes, 1 to 8, not " + body.get("size"));
    }

    /**
     * An enum's width: the one the call gives, or the one it had — the parser
     * makes every enum four bytes, and C cannot say three, which a 24-bit
     * value passed in three byte registers needs. A width a member no longer
     * fits is refused rather than widened silently: a parameter typed with the
     * enum would no longer match its storage.
     */
    private static void width(Enum values, int was, int size) throws Exception {
        int width = size != 0 ? size : was;
        if (width == 0 || width == values.getLength()) return;
        // Built at the width and filled member by member: Ghidra's setLength
        // takes only the power of two its values need, so 0x2BC00 would be
        // refused three bytes it fits.
        EnumDataType resized = new EnumDataType(values.getCategoryPath(), values.getName(), width);
        try {
            for (String member : values.getNames()) resized.add(member, values.getValue(member), values.getComment(member));
        } catch (IllegalArgumentException tooNarrow) {
            throw new Owner.Failure(400, "invalid", size != 0
                ? values.getName() + " has a member that does not fit " + width + " byte(s)"
                : values.getName() + " was " + width + " byte(s) wide and a member no longer fits;"
                  + " define it alone with `size` for its new width");
        }
        values.replaceWith(resized);
    }

    /**
     * The members of an enum narrower than eight bytes as the C wrote them.
     * Ghidra's C parser reads `0xC0010063` as an int and stores it as
     * -1073676189, so the type printed back `0xFFFFFFFFC0010063` and differed
     * from the shared copy that holds it positive (issue d8b45e1d). A member
     * the C did not write negative is stored unsigned; one written `-1` stays.
     */
    static void unsignedEnumMembers(Enum values, String c) {
        if (values.getLength() >= 8) return;
        Set<String> negative = negativeEnumLiterals(c);
        long mask = (1L << (values.getLength() * 8)) - 1;
        // Ghidra reads an enum holding any negative member as signed, and then
        // refuses 0xC0010063: every member goes out before any comes back. A
        // member the C wrote negative keeps the enum signed, and all as parsed.
        Map<String, Long> unsigned = new LinkedHashMap<>();
        Map<String, String> comments = new HashMap<>();
        for (String name : values.getNames()) {
            long value = values.getValue(name);
            if (value >= 0) continue;
            if (negative.contains(name)) return;
            unsigned.put(name, value & mask);
            comments.put(name, values.getComment(name));
        }
        if (unsigned.isEmpty()) return;
        for (String name : unsigned.keySet()) values.remove(name);
        for (Map.Entry<String, Long> member : unsigned.entrySet()) {
            String comment = comments.get(member.getKey());
            values.add(member.getKey(), member.getValue(), comment == null ? "" : comment);
        }
    }

    /** The members of the C's enum bodies written with a minus: `Name = -1`, `Name = -(2)`. */
    static Set<String> negativeEnumLiterals(String c) {
        Set<String> names = new HashSet<>();
        Matcher matcher = Pattern
            .compile("([A-Za-z_][A-Za-z0-9_]*)\\s*=\\s*\\(?\\s*-").matcher(c);
        while (matcher.find()) names.add(matcher.group(1));
        return names;
    }

    /**
     * A structure's bit fields laid out from the least significant bit of
     * their unit, as Keil C51 lays them out (issue 9e81ef11). Ghidra's parser
     * follows the big-endian data organization of an 8051 program and gives
     * the first field declared the most significant bit, so PSW's carry,
     * declared last, read as its parity bit. Each field keeps its unit — the
     * bytes its declared type covers — and its place from the unit's other
     * end; the structure is no longer packed, so the layout stays as set.
     */
    private static boolean lsbFirstBitFields(Structure structure) throws Exception {
        boolean any = false;
        for (DataTypeComponent each : structure.getDefinedComponents()) {
            any |= each.isBitFieldComponent();
        }
        if (!any) return false;
        StructureDataType laid = new StructureDataType(
            structure.getCategoryPath(), structure.getName(), structure.getLength(), structure.getDataTypeManager());
        DataTypeComponent[] members = structure.getDefinedComponents();
        int expected = 0;
        for (int at = 0; at < members.length;) {
            DataTypeComponent first = members[at];
            if (bits(first) == 0) { at++; continue; }
            if (!first.isBitFieldComponent()) {
                laid.replaceAtOffset(first.getOffset(), first.getDataType(), first.getLength(), first.getFieldName(),
                                     first.getComment());
                expected++;
                at++;
                continue;
            }
            // The unit starts at its first field, which the parser put at its
            // top: an offset does not tell it, since an 8051 aligns nothing.
            // A packed unit not filled is as long as its fields, no longer.
            int size = bitUnit(first), start = first.getOffset(), next = at + 1;
            while (next < members.length && members[next].isBitFieldComponent() && bitUnit(members[next]) == size && bits(members[next]) > 0
                   && members[next].getOffset() + members[next].getLength() <= start + size) next++;
            int end = members[next - 1].getOffset() + members[next - 1].getLength();
            if (next < members.length && bits(members[next]) > 0 && bitUnit(members[next]) != size
                && members[next].getOffset() < end) {
                throw new Owner.Failure(400, "invalid", "the bit fields " + ExportCode.fieldName(members[next - 1]) + " and "
                    + ExportCode.fieldName(members[next]) + " of " + structure.getName() + " share a byte but are declared with "
                    + "types of different sizes: declare one unit's fields with one type. Nothing was changed");
            }
            int limit = next < members.length ? members[next].getOffset() : structure.getLength();
            int span = Math.max(end, Math.min(start + size, limit)) - start;
            int used = 0;
            expected += next - at;
            for (; at < next; at++) {
                DataTypeComponent each = members[at];
                BitFieldDataType field = (BitFieldDataType) each.getDataType();
                // From the most significant bit of the unit, as the parser placed it.
                int fromTop = (each.getOffset() - start + each.getLength()) * 8 - field.getBitOffset() - field.getBitSize();
                laid.insertBitFieldAt(start, span, fromTop, field.getBaseDataType(), field.getDeclaredBitSize(),
                                      each.getFieldName(), each.getComment());
                used = Math.max(used, fromTop + field.getBitSize());
            }
            // `: 0` ends the unit. Nothing of it stays in a layout, so it is
            // said as the bits it leaves unused, and the C reads back the same.
            if (next + 1 < members.length && bits(members[next]) == 0 && members[next + 1].isBitFieldComponent()
                && used < span * 8) {
                laid.insertBitFieldAt(start, span, used, ((BitFieldDataType) first.getDataType()).getBaseDataType(),
                                      span * 8 - used, null, null);
                expected++;
            }
        }
        if (laid.getLength() != structure.getLength() || laid.getDefinedComponents().length != expected) {
            throw new Owner.Failure(400, "invalid", "the bit fields of " + structure.getName() + " cannot be laid out from "
                + "the least significant bit: a field crosses its unit. Nothing was changed");
        }
        laid.setDescription(structure.getDescription());
        // A packed structure lays its fields out again by the data
        // organization, whatever the replacement says.
        structure.setPackingEnabled(false);
        structure.replaceWith(laid);
        for (DataTypeComponent each : structure.getDefinedComponents()) {
            if (each.isBitFieldComponent() && structure.isPackingEnabled()) {
                throw new Owner.Failure(500, structure.getName() + " stayed packed: its bit fields would read from the top");
            }
        }
        return true;
    }

    /**
     * A union gives its bit fields no place of their own: on an 8051 Ghidra
     * puts them at the byte's top, and nothing can move them to its bottom.
     */
    private static void noBitFieldsOf(Union union) throws Owner.Failure {
        for (DataTypeComponent each : union.getDefinedComponents()) {
            if (!each.isBitFieldComponent()) continue;
            throw new Owner.Failure(400, "invalid", "the bit field " + ExportCode.fieldName(each) + " stands directly in the "
                + "union " + union.getName() + ", where it cannot be placed from the least significant bit: put it in a "
                + "structure inside the union. Nothing was changed");
        }
    }

    /** A bit field's bits, none for `: 0`; -1 for any other member. */
    private static int bits(DataTypeComponent component) {
        return component.isBitFieldComponent() ? ((BitFieldDataType) component.getDataType()).getBitSize() : -1;
    }

    private static int bitUnit(DataTypeComponent component) {
        return Math.max(1, ((BitFieldDataType) component.getDataType()).getBaseDataType().getLength());
    }

    /**
     * `typedef enum { … } NAME;` with the tag `_NAME` written in. Ghidra's C
     * parser names an anonymous enum by where it starts in the text, so two
     * of them, each first in its own call, are the same type to the program:
     * the second replaced the first's values, and the decompiler wrote an
     * EFI_STATUS as DEBUG_* flags. A structure or union is tagged the same.
     */
    static String tagAnonymous(String c) {
        Matcher open = Pattern
            .compile("\\btypedef\\s+(struct|union|enum)\\s*\\{").matcher(c);
        Pattern name = Pattern.compile("\\s*([A-Za-z_][A-Za-z0-9_]*)");
        StringBuilder out = new StringBuilder();
        int from = 0;
        while (open.find(from)) {
            int brace = open.end() - 1;
            int depth = 0, close = -1;
            for (int i = brace; i < c.length() && close < 0; i++) {
                if (c.charAt(i) == '{') depth++;
                else if (c.charAt(i) == '}' && --depth == 0) close = i;
            }
            if (close < 0) break;
            Matcher named = name.matcher(c).region(close + 1, c.length());
            out.append(c, from, brace);
            if (named.lookingAt()) out.append('_').append(named.group(1)).append(' ');
            out.append(c, brace, close + 1);
            from = close + 1;
        }
        out.append(c.substring(from));
        return out.toString();
    }

    /**
     * The C split at the semicolons outside any body: one declaration each, a
     * structure with its typedef name together. Comments and preprocessor
     * lines are carried along; a brace or a semicolon inside a comment does
     * not count.
     */
    static List<String> topLevelDeclarations(String c) {
        List<String> declarations = new ArrayList<>();
        int depth = 0;
        int start = 0;
        for (int i = 0; i < c.length(); i++) {
            char ch = c.charAt(i);
            if (ch == '/' && i + 1 < c.length() && (c.charAt(i + 1) == '*' || c.charAt(i + 1) == '/')) {
                int end = c.charAt(i + 1) == '*' ? c.indexOf("*/", i + 2) : c.indexOf('\n', i + 2);
                if (end < 0) end = c.length();
                i = c.charAt(i + 1) == '*' ? end + 1 : end - 1;
                continue;
            }
            if (ch == '{') depth++;
            else if (ch == '}') depth = Math.max(0, depth - 1);
            else if (ch == ';' && depth == 0) {
                declarations.add(c.substring(start, i + 1));
                start = i + 1;
            }
        }
        if (start < c.length() && !c.substring(start).isBlank()) declarations.add(c.substring(start));
        return declarations;
    }

    /**
     * The comments written beside the members of the types a C declares, by
     * member: one after a member on the line that ends it, or one on the lines
     * before a member. A comment no member takes is keyed by a NUL and its
     * order, which no member name can be.
     */
    static LinkedHashMap<String, String> memberComments(String c) {
        LinkedHashMap<String, String> found = new LinkedHashMap<>();
        Pattern pointer = Pattern.compile("\\(\\s*\\*\\s*([A-Za-z_][A-Za-z0-9_]*)\\s*\\)");
        Pattern last = Pattern.compile("([A-Za-z_][A-Za-z0-9_]*)\\s*$");
        int depth = 0;
        int line = 0;
        StringBuilder member = new StringBuilder();
        String previous = null;     // the member last ended
        int previousLine = -1;      // the line its separator is on
        List<String> waiting = new ArrayList<>();
        int unplaced = 0;
        for (int i = 0; i < c.length(); i++) {
            char ch = c.charAt(i);
            if (ch == '\n') { line++; if (depth == 1) member.append(' '); continue; }
            if (ch == '/' && i + 1 < c.length() && (c.charAt(i + 1) == '*' || c.charAt(i + 1) == '/')) {
                boolean block = c.charAt(i + 1) == '*';
                int end = block ? c.indexOf("*/", i + 2) : c.indexOf('\n', i + 2);
                if (end < 0) end = c.length();
                String text = c.substring(i + 2, end).trim();
                int startLine = line;
                for (int k = i; k < end; k++) if (c.charAt(k) == '\n') line++;
                i = block ? end + 1 : end - 1;
                // `/* 0x08 */` before a member is the offset the printed C
                // marks it with, not its comment: C read back from
                // ghidra_type_definition is sent as it is (issue 2e20705f).
                if (depth != 1 || text.isEmpty() || text.matches("\\+?0[xX][0-9A-Fa-f]+")) continue;
                if (previous != null && previousLine == startLine && member.toString().isBlank()) {
                    found.merge(previous, text, (a, b) -> a + " " + b);
                } else {
                    waiting.add(text);
                }
                continue;
            }
            if (ch == '{') { depth++; if (depth == 1) { member.setLength(0); previous = null; } else member.append(ch); continue; }
            if (ch == '}') {
                depth--;
                if (depth == 0) {
                    String name = memberName(member.toString(), pointer, last);
                    if (name != null) for (String text : waiting) found.merge(name, text, (a, b) -> a + " " + b);
                    else for (String text : waiting) found.put("\u0000" + (unplaced++), text);
                    waiting.clear();
                    member.setLength(0);
                    previous = null;
                } else member.append(ch);
                continue;
            }
            if (depth == 1 && (ch == ',' || ch == ';')) {
                String name = memberName(member.toString(), pointer, last);
                if (name != null) {
                    for (String text : waiting) found.merge(name, text, (a, b) -> a + " " + b);
                    waiting.clear();
                    previous = name;
                    previousLine = line;
                }
                member.setLength(0);
                continue;
            }
            if (depth >= 1) member.append(ch);
        }
        for (String text : waiting) found.put("\u0000" + (unplaced++), text);
        return found;
    }

    private static String memberName(String text, Pattern pointer, Pattern last) {
        String member = text.trim();
        if (member.isEmpty()) return null;
        Matcher function = pointer.matcher(member);
        if (function.find()) return function.group(1);
        int equals = member.indexOf('=');
        if (equals >= 0) member = member.substring(0, equals);
        member = member.replaceAll("\\[[^\\]]*\\]", "").replaceAll(":\\s*\\d+\\s*$", "").trim();
        Matcher name = last.matcher(member);
        return name.find() ? name.group(1) : null;
    }

    /** The structures, unions, enums and typedefs a C gives a body or a name to. */
    private static List<String> declaredNames(String c) {
        List<String> names = new ArrayList<>();
        String text = c.replaceAll("(?s)/\\*.*?\\*/", " ").replaceAll("//[^\\n]*", " ");
        Matcher tags = Pattern
            .compile("\\b(?:struct|union|enum)\\s+(?:__attribute__\\s*\\(\\(.*?\\)\\)\\s*)*([A-Za-z_][A-Za-z0-9_]*)\\s*\\{").matcher(text);
        while (tags.find()) if (!names.contains(tags.group(1))) names.add(tags.group(1));
        Matcher typedefs = Pattern
            .compile("\\}\\s*(?:__attribute__\\s*\\(\\(.*?\\)\\)\\s*)*([A-Za-z_][A-Za-z0-9_]*)\\s*[;,]").matcher(text);
        while (typedefs.find()) if (!names.contains(typedefs.group(1))) names.add(typedefs.group(1));
        return names;
    }

    // MARK: - Comments and displays

    /** The comments a structure's fields, or an enum's members, hold, by name. */
    private static Map<String, String> fieldComments(DataType type) {
        DataType base = type instanceof TypeDef def ? def.getBaseDataType() : type;
        Map<String, String> comments = new LinkedHashMap<>();
        if (base instanceof Composite composite) {
            for (DataTypeComponent component : composite.getDefinedComponents()) {
                String comment = component.getComment();
                if (comment != null && !comment.isEmpty()) comments.put(ExportCode.fieldName(component), comment);
            }
        } else if (base instanceof Enum values) {
            for (String member : values.getNames()) {
                String comment = values.getComment(member);
                if (comment != null && !comment.isEmpty()) comments.put(member, comment);
            }
        }
        return comments;
    }

    /** A field's or an enum member's comment; false when the type has no such member. */
    private static boolean comment(DataType type, String member, String text) {
        String value = text.isBlank() ? null : text;
        if (type instanceof Composite composite) {
            for (DataTypeComponent component : composite.getDefinedComponents()) {
                if (member.equals(ExportCode.fieldName(component))) {
                    component.setComment(value);
                    return true;
                }
            }
            return false;
        }
        if (type instanceof Enum values && values.contains(member)) {
            long number = values.getValue(member);
            values.remove(member);
            values.add(member, number, value == null ? "" : value);
            return true;
        }
        return false;
    }

    /**
     * A field's display, strictly: only the known keys, each of its type.
     * kind number|enum|hex|text; unit text; scale and offset numbers;
     * signed boolean; base 10 or 16; none a list of integers.
     */
    static JsonObject checkedDisplay(String field, JsonElement element) throws Owner.Failure {
        if (!element.isJsonObject()) throw new Owner.Failure(400, "display of " + field + " is an object");
        JsonObject display = element.getAsJsonObject();
        JsonObject out = new JsonObject();
        for (String key : display.keySet()) {
            JsonElement value = display.get(key);
            String where = "display of " + field + ": " + key;
            switch (key) {
                case "kind" -> {
                    String kind = value.isJsonPrimitive() && value.getAsJsonPrimitive().isString() ? value.getAsString() : "";
                    if (!Set.of("number", "enum", "hex", "text").contains(kind)) {
                        throw new Owner.Failure(400, where + " is number, enum, hex or text");
                    }
                    out.addProperty(key, kind);
                }
                case "unit" -> {
                    if (!value.isJsonPrimitive() || !value.getAsJsonPrimitive().isString()) throw new Owner.Failure(400, where + " is text");
                    out.addProperty(key, value.getAsString());
                }
                case "scale", "offset" -> {
                    if (!value.isJsonPrimitive() || !value.getAsJsonPrimitive().isNumber()) throw new Owner.Failure(400, where + " is a number");
                    out.add(key, value);
                }
                case "signed" -> {
                    if (!value.isJsonPrimitive() || !value.getAsJsonPrimitive().isBoolean()) throw new Owner.Failure(400, where + " is true or false");
                    out.add(key, value);
                }
                case "base" -> {
                    if (!value.isJsonPrimitive() || !value.getAsJsonPrimitive().isNumber()
                            || (value.getAsInt() != 10 && value.getAsInt() != 16) || value.getAsDouble() != value.getAsInt()) {
                        throw new Owner.Failure(400, where + " is 10 or 16");
                    }
                    out.addProperty(key, value.getAsInt());
                }
                case "none" -> {
                    if (!value.isJsonArray()) throw new Owner.Failure(400, where + " is a list of integers");
                    JsonArray list = new JsonArray();
                    for (JsonElement item : value.getAsJsonArray()) {
                        if (!item.isJsonPrimitive() || !item.getAsJsonPrimitive().isNumber()
                                || item.getAsDouble() != Math.rint(item.getAsDouble())) {
                            throw new Owner.Failure(400, where + " is a list of integers");
                        }
                        list.add(item.getAsLong());
                    }
                    out.add(key, list);
                }
                default -> throw new Owner.Failure(400, "display of " + field + " has no key " + key
                    + " (kind, unit, scale, offset, signed, base, none)");
            }
        }
        if (!out.has("kind")) throw new Owner.Failure(400, "display of " + field + " needs kind");
        return out;
    }

    // MARK: - Taking a shared type

    /**
     * The shared review types' copy of `name` into the program, in place of
     * the program's own wherever that is used: how a module takes a shared
     * type another module's publish replaced (an applied proposal), since a
     * program that holds a type never takes the shared one by name. The
     * typedef and the type it names go together.
     */
    DataType takeShared(String name) throws Exception {
        return takeShared(name, null);
    }

    /** With `revision` (`<library> <revision>`): that revision of the type, not the current one (§16.1 L6). */
    DataType takeShared(String name, String revision) throws Exception {
        ghidra.program.model.data.FileDataTypeManager archive = owner.currentReviewArchive();
        if (archive == null) throw new Owner.Failure(409, "this owner has no shared review types");
        DataType theirs = revision == null ? Owner.find(archive, name)
            : archive.getDataType(new ghidra.program.model.data.CategoryPath(Owner.REVISIONS + "/" + revision.replace('/', '-')), name);
        if (theirs == null) {
            throw new Owner.Failure(404, "the shared review types hold no " + name
                + (revision == null ? "" : " of the revision " + revision + " (`ghidra_type_definition` lists its revisions)"));
        }
        DataType own = ownCopy(theirs.getName());
        if (own == null) return manager.resolve(theirs, STANDS);
        if (theirs instanceof FunctionDefinition
            && own instanceof TypeDef def
            && def.getBaseDataType() instanceof Pointer pointer
            && pointer.getDataType() instanceof FunctionDefinition pointed
            && pointed.getDataTypeManager() == manager) {
            return takeSharedSignature(manager, def, pointed, theirs);
        }
        // The content is replaced in place, not resolved beside it: a copy
        // taken from the shared types keeps their identity, and Ghidra then
        // reads the shared one as held already. In place, every use and the
        // category stay.
        DataType target = theirs instanceof TypeDef def && def.getBaseDataType() != null
            ? def.getBaseDataType() : theirs;
        DataType ownTarget = own instanceof TypeDef def && def.getBaseDataType() != null
            && def.getBaseDataType().getDataTypeManager() == manager ? def.getBaseDataType() : own;
        try {
            ownTarget.replaceWith(target);
        } catch (IllegalArgumentException error) {
            throw new Owner.Failure(409, "the program's " + own.getName() + " is a " + TypeText.kind(ownTarget)
                + " and the shared one a " + TypeText.kind(target) + "; nothing was changed");
        }
        ownTarget.setDescription(target.getDescription());
        // A program holds one type of a name, and its category says which
        // revision it is (§16.1 L6): taking a revision puts it there, taking
        // the current type takes it out again.
        boolean wantRevision = Owner.isRevision(theirs);
        if (wantRevision || Owner.isRevision(own)) {
            CategoryPath category = wantRevision ? theirs.getCategoryPath() : CategoryPath.ROOT;
            if (!own.getCategoryPath().equals(category)) own.setCategoryPath(category);
            if (ownTarget != own && ownTarget.getDataTypeManager() == manager
                && !ownTarget.getCategoryPath().equals(category)) ownTarget.setCategoryPath(category);
        }
        return own;
    }

    /**
     * The shared signature `X` taken by a program that holds `X` as a
     * function-pointer typedef, `typedef R (*X)(...)`: Ghidra's typedef of
     * `/functions/X *` (issue d4011ad4). A pointer cannot take a signature's
     * content, so the signature the typedef points at takes the shared one's,
     * and then stands in for the typedef at its every use and in its place:
     * a member declared `X *` becomes one pointer to the signature, which is
     * what the shared C means. A member that held the typedef by value held a
     * pointer, and keeps one.
     */
    private DataType takeSharedSignature(DataTypeManager manager,
                                         TypeDef own,
                                         FunctionDefinition pointed,
                                         DataType theirs) throws Exception {
        pointed.replaceWith(theirs);
        pointed.setDescription(theirs.getDescription());
        CategoryPath category = own.getCategoryPath();
        String name = own.getName();
        // Ghidra will not put a signature where a typedef was, since a use by
        // value cannot hold one. A pointer to the typedef becomes a pointer to
        // the signature; then the typedef itself, at a use by value, becomes
        // the pointer it was.
        long ownId = manager.getID(own);
        List<Pointer> pointers = new ArrayList<>();
        Iterator<DataType> all = manager.getAllDataTypes();
        while (all.hasNext()) {
            if (all.next() instanceof Pointer held && held.getDataType() != null
                && manager.getID(held.getDataType()) == ownId) pointers.add(held);
        }
        for (Pointer held : pointers) {
            manager.replaceDataType(held, held.hasLanguageDependantLength()
                ? manager.getPointer(pointed) : manager.getPointer(pointed, held.getLength()), true);
        }
        manager.replaceDataType(own, manager.getPointer(pointed), true);
        DataType placed = pointed;
        if (!placed.getCategoryPath().equals(category) || !placed.getName().equals(name)) {
            placed.setNameAndCategory(category, name);
        }
        return placed;
    }

    /** The program's own type of that name, in any category; null when it holds none. */
    private DataType ownCopy(String name) {
        List<DataType> held = new ArrayList<>();
        Owner.findNamed(manager, name, held);
        return held.isEmpty() ? null : held.get(0);
    }
}
