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

    private static final StackWalker ASKED_BY = StackWalker.getInstance(StackWalker.Option.RETAIN_CLASS_REFERENCE);

    /**
     * A type that came along with another: the program's own stands. Not
     * Ghidra's `KEEP_HANDLER`: a type asks the handler too whether an archive's
     * one is equal to it, reads "the existing one is used" as yes, and Ghidra
     * then gives the program's own type the archive's content. So the answer
     * to a type is that they are to be compared. A new Ghidra may ask from
     * elsewhere: the EM/EH case of `SharedTypeCases` guards it.
     */
    static final DataTypeConflictHandler STANDS = new DataTypeConflictHandler() {
        @Override public ConflictResult resolveConflict(DataType added, DataType existing) {
            return DataTypeManager.class.isAssignableFrom(ASKED_BY.getCallerClass())
                ? ConflictResult.USE_EXISTING : ConflictResult.RENAME_AND_ADD;
        }
        @Override public boolean shouldUpdate(DataType source, DataType local) { return false; }
        @Override public DataTypeConflictHandler getSubsequentHandler() { return this; }
    };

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
        if (edits) {
            // Said of one name, it is said of the type: under its other name too.
            List<String> held = owner.heldNames(name);
            mayEditHeld(held, body);
            for (String each : held) heldEdited(each, answer, body);
        }
        DataType type;
        boolean shared = take;
        if (take) {
            JsonObject renamed = underItsName(name, false);
            if (renamed != null) answer.add("renamed", renamed);
            else if (ownCopy(name) != null) refuseSetAside(Owner.withoutConflictCopy(name));
            Resized resized = new Resized(Set.of(name));
            String revision = says(body, "revision") ? body.get("revision").getAsString().trim() : null;
            DataType own = ownCopy(name);
            if (own != null) {
                // What the module's own type loses by it, as a refresh says it (§16.1 L3).
                JsonObject row = owner.takeSharedRow(name, own, revision);
                row.remove("name");
                answer.add("taken", row);
            } else {
                JsonObject row = new JsonObject();
                takeShared(name, revision, row);
                if (row.size() > 0) answer.add("taken", row);
            }
            type = Owner.find(manager, name);
            resized.settle(answer);
        } else {
            boolean held = Owner.find(manager, name) != null;
            owner.importTypes(name);
            type = Owner.find(manager, name);
            if (type == null) {
                owner.refuseOtherBoards(name);
                throw new Owner.Failure(404, "no type " + name + " in the program or its archives");
            }
            // Taken from the shared archive by its name: the library's, as a
            // take is (§16.1 L2).
            DataTypeManager lookup = held ? null : owner.sharedLookup();
            shared = lookup != null && Owner.find(lookup, name) != null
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
        refuseSecondName(type, body, null);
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
        // The module's own under this name too, though the call may say the
        // other: `record` writes its new text where the name is on the list.
        DataType own = Owner.find(manager, name);
        if (own != null) Harvest.recordType(program, name, ExportCode.typeC(own));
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
        // What the C leaves out is told by the host, which compares it with the archive's.
        boolean given = commentsAsGiven;
        commentsAsGiven = true;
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
            commentsAsGiven = given;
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
            // Every held type the C edits, under each of its names, before any changes (§16.1 L2).
            java.util.Set<String> held = new java.util.LinkedHashSet<>();
            for (Definition each : text.defined) {
                if (!each.inline && !checking) held.addAll(owner.heldNames(each.type.getName()));
            }
            mayEditHeld(List.copyOf(held), body);
            for (String each : held) heldEdited(each, answer, body);
            for (Definition each : text.defined) {
                if (checking && !each.inline && !each.named) checked.add(each.type.getName());
            }
            DataType last = text.last;
            text.finish(size, last);
            // The call's own words last, over the kept ones and over those in the C.
            refuseSecondName(last, body, text);
            // A name given to a tag the program holds (`typedef struct _X X;`):
            // the words are the held tag's, said of it once the name stands.
            DataType inside = last instanceof TypeDef ? content(last) : null;
            boolean ofHeldTag = inside != null && !(inside instanceof FunctionDefinition)
                && text.defined.stream().noneMatch(each -> is(each.type, inside));
            boolean saysOfTag = ofHeldTag && (body.has("description") && !body.get("description").isJsonNull()
                || body.has("comments") && !body.get("comments").isJsonNull()), wrote = false;
            if (saysOfTag && !checking && standing(inside) == null) {
                // The library's tag would come along with the name: its words are the library's (§16.1 L2).
                DataTypeManager lookup = owner.sharedLookup();
                if (lookup != null && Owner.find(lookup, inside.getName()) != null) {
                    throw takenType(List.of(inside.getName()), false);
                }
            }
            if (!ofHeldTag) say(last, body, text);
            for (Definition each : text.defined) {
                each.unchanged = each.before != null && (same(each.before, each.type) || namesHeldTag(each, text));
            }
            List<Definition> changed = new ArrayList<>();
            for (Definition each : text.defined) if (!each.unchanged) changed.add(each);
            if (!changed.isEmpty()) put(text, changed, answer);
            if (saysOfTag) {
                DataType tag = content(standing(last));
                if (tag == null) throw new Owner.Failure(404, "no type " + inside.getName() + " in the program to describe");
                if (!checking) {
                    List<String> tagHeld = owner.heldNames(tag.getName());
                    mayEditHeld(tagHeld, body);
                    for (String each : tagHeld) if (!held.contains(each)) heldEdited(each, answer, body);
                }
                String before = tag.getDescription() + fieldComments(tag);
                say(tag, body, null);
                wrote = !before.equals(tag.getDescription() + fieldComments(tag));
                if (!checking) record(standing(last));
            }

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
            answer.addProperty("unchanged", changed.isEmpty() && !wrote);
            return answer;
        }
    }

    /**
     * `typedef struct _X X;` where the program's X names its `_X` already: the
     * text's own `_X` is an empty stand-in and not what X is compared by.
     */
    private boolean namesHeldTag(Definition each, Text text) {
        if (!(each.type instanceof TypeDef now) || !(each.before instanceof TypeDef held)) return false;
        DataType tag = now.getDataType();
        DataType standing = standing(tag);
        return (tag instanceof Composite || tag instanceof Enum)
            && tag instanceof Union == standing instanceof Union && tag instanceof Enum == standing instanceof Enum
            && text.defined.stream().noneMatch(other -> is(other.type, tag))
            && is(held.getDataType(), standing);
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
                if (paths.contains(added.getPathName())) return ConflictResult.REPLACE_EXISTING;
                // As in `STANDS`: a type that asks is told to compare.
                return DataTypeManager.class.isAssignableFrom(ASKED_BY.getCallerClass())
                    ? ConflictResult.USE_EXISTING : ConflictResult.RENAME_AND_ADD;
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
            nameParameters(each.type, put);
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

    /**
     * The parameters' names of `from` on `to`, two signatures otherwise one:
     * Ghidra reads them as equal and would keep the old names. Whether they
     * were two such.
     */
    static boolean nameParameters(DataType from, DataType to) throws Exception {
        if (!(content(from) instanceof FunctionDefinition given) || !(content(to) instanceof FunctionDefinition held) || !held.isEquivalent(given)) return false;
        ghidra.program.model.data.ParameterDefinition[] named = given.getArguments();
        if (java.util.Arrays.stream(named).map(ghidra.program.model.data.ParameterDefinition::getName).toList()
            .equals(java.util.Arrays.stream(held.getArguments()).map(ghidra.program.model.data.ParameterDefinition::getName).toList())) return false;
        ghidra.program.model.data.ParameterDefinition[] renamed = new ghidra.program.model.data.ParameterDefinition[named.length];
        for (int i = 0; i < named.length; i++) {
            renamed[i] = new ghidra.program.model.data.ParameterDefinitionImpl(named[i].getName(),
                held.getArguments()[i].getDataType(), named[i].getComment());
        }
        held.setArguments(renamed);
        return true;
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

        /** What a function type of the text is called while it is read, before its name. */
        private static final String STAND_IN = "__byteripper_text_";
        /** The function types the text defines that the program or an archive has too. */
        private final Set<String> stoodIn = new LinkedHashSet<>();

        /**
         * The text with its known function types under other names. A parameter's
         * type can hold a slot of the very function the text defines: the old one
         * comes along with it, and Ghidra's parser then keeps the old one and
         * drops the text's without a word (issue 9f64db3d).
         */
        private String standIn(String part) {
            for (String name : stoodIn) part = part.replaceAll("\\b" + name + "\\b", STAND_IN + name);
            return part;
        }

        private void findStandIns(List<DataTypeManager> lookups) {
            String bare = c.replaceAll("(?s)/\\*.*?\\*/|//[^\\n]*", " ");
            // `R (EFIAPI *X)(` or `R X(`: a parameter that is a function pointer is neither.
            String bracketed = "\\(\\s*(?:[A-Za-z_]\\w*\\s+)*\\*?\\s*(?:const\\s+)?";
            Matcher typedef = Pattern.compile("\\btypedef\\b[^;{}()]*?(?:" + bracketed + "([A-Za-z_]\\w*)\\s*\\)\\s*\\("
                + "|\\b([A-Za-z_]\\w*)\\s*\\((?!" + bracketed.substring("\\(".length()) + "[A-Za-z_]\\w*\\s*\\)\\s*\\())").matcher(bare);
            while (typedef.find()) {
                String name = typedef.group(1) != null ? typedef.group(1) : typedef.group(2);
                for (DataTypeManager each : lookups) {
                    List<DataType> found = new ArrayList<>();
                    Owner.findNamed(each, name, found);
                    if (found.stream().anyMatch(one -> one.getName().equals(name) && content(one) instanceof FunctionDefinition)) stoodIn.add(name);
                }
            }
        }

        /** The names the text gave, on its own types: what came along under one gives way. */
        private void giveNamesBack() throws Exception {
            if (stoodIn.isEmpty()) return;
            for (String name : stoodIn) {
                List<DataType> all = new ArrayList<>();
                lone.getAllDataTypes(all);
                for (DataType each : all) {
                    if (each.isDeleted() || !each.getName().equals(STAND_IN + name)) continue;
                    DataType came = lone.getDataType(each.getCategoryPath(), name);
                    if (came != null) {
                        lone.replaceDataType(came, each, false);
                        if (lone.contains(came)) lone.remove(came);
                    }
                    each.setName(name);
                }
            }
            // A field or a parameter may be called as its type is.
            List<DataType> all = new ArrayList<>();
            lone.getAllDataTypes(all);
            for (DataType each : all) {
                if (each instanceof Composite composite) {
                    for (DataTypeComponent field : composite.getDefinedComponents()) {
                        String called = field.getFieldName();
                        if (called != null && called.startsWith(STAND_IN)) field.setFieldName(called.substring(STAND_IN.length()));
                    }
                } else if (each instanceof FunctionDefinition function) {
                    ghidra.program.model.data.ParameterDefinition[] arguments = function.getArguments();
                    boolean any = false;
                    for (ghidra.program.model.data.ParameterDefinition argument : arguments) {
                        if (argument.getName() == null || !argument.getName().startsWith(STAND_IN)) continue;
                        argument.setName(argument.getName().substring(STAND_IN.length()));
                        any = true;
                    }
                    if (any) function.setArguments(arguments);
                }
            }
            // None may reach the program: one left is a defect of ours, said and not written.
            for (DataType each : all) {
                boolean left = !each.isDeleted() && !(each instanceof Pointer) && !(each instanceof Array) && each.getName().contains(STAND_IN);
                if (!each.isDeleted() && each instanceof Composite composite) {
                    for (DataTypeComponent field : composite.getDefinedComponents()) {
                        left |= field.getFieldName() != null && field.getFieldName().contains(STAND_IN);
                    }
                }
                if (each instanceof Enum values) for (String member : values.getNames()) left |= member.contains(STAND_IN);
                if (left) throw new IllegalStateException("the text's name was not given back to " + each.getPathName().replace(STAND_IN, ""));
            }
        }

        /** The text read, looking names up in the program, the shared types and EDK2. */
        void read() throws Exception {
            List<DataTypeManager> lookups = new ArrayList<>();
            lookups.add(manager);
            DataTypeManager shared = owner.sharedLookup();
            if (shared != null) lookups.add(shared);
            if (owner.edk2Types() != null) lookups.add(owner.edk2Types());
            findStandIns(lookups);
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
                    parsed = parser.parse(standIn(part));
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
            for (String name : stoodIn) {
                if (names.remove(STAND_IN + name)) names.add(name);
                DataType typedef = typedefs.remove(STAND_IN + name);
                if (typedef != null) typedefs.put(name, typedef);
                if (callbacks.remove(STAND_IN + name)) callbacks.add(name);
            }
            giveNamesBack();
            callbacks.removeAll(typedefs.keySet());
            if (last == null || names.isEmpty()) throw new Owner.Failure(400, "invalid", "the C declares no type; a function type is written "
                + "`typedef R NAME(…);`");
            String end = Owner.withoutConflictCopy(last.getName()).replace(STAND_IN, "");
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
            for (String name : mentioned) fillMentioned(name, lookups);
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

        private Owner.Failure refusal(String message) throws Owner.Failure {
            String said = String.valueOf(message).replace(STAND_IN, "");
            Matcher missing = Pattern.compile("Undefined data type \"([A-Za-z_][A-Za-z0-9_]*)\"").matcher(String.valueOf(said));
            if (missing.find()) owner.refuseOtherBoards(missing.group(1));
            else return new Owner.Failure(400, "invalid", "the C does not parse: " + said);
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
        private void fillMentioned(String name, List<DataTypeManager> lookups) throws Owner.Failure {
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
            // Left empty it would stand for the type the program may not take.
            owner.refuseOtherBoards(name);
        }

        /** What the C does not say: kept from the program's type, or read beside the members. */
        void finish(int size, DataType last) throws Exception {
            DataType end = stripped(last);
            // Said of every enum the text defines (§16 T8), those written inside another type apart.
            if (size != 0 && defined.stream().noneMatch(each -> !each.inline && each.type instanceof Enum)) {
                throw new Owner.Failure(400, "invalid", "`size` is for an enum; the text defines none");
            }
            // The enums' widths first: a structure is laid out over them.
            for (Definition each : defined) {
                if (!(each.type instanceof Enum values)) continue;
                unsignedEnumMembers(values, c);
                width(values, previous(each) instanceof Enum old ? old.getLength() : 0, each.inline ? 0 : size);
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
                if (commentsAsGiven) break;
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
                if (each.inline) item.addProperty("inline", true);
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

    /**
     * The type that keeps what a call says of `type`, null for a second name:
     * its content, or the structure or enum under a tag spelled otherwise
     * (`typedef struct _FOO { … } BAR;`) where BAR is the only name a review
     * gave it. With `text`, the type is of that text.
     */
    private DataType keeper(DataType type, Text text) {
        DataType own = content(type);
        if (own != null || !(type instanceof TypeDef def)) return own;
        DataType tag = def.getDataType();
        if (!(tag instanceof Composite || tag instanceof Enum)) return null;
        DataType there = tag;
        if (text != null) {
            if (text.defined.stream().noneMatch(each -> each.body && is(each.type, tag))) return null;
            for (Definition each : text.defined) if (otherName(each.type, tag, type)) return null;
            there = standing(tag);
            if (there == null) return tag;
        } else if (!Owner.madeHere(tag)) return null;
        if (Harvest.reviewTypes(program).containsKey(there.getName())
            || Harvest.takenTypes(program).contains(there.getName())) return null;
        Iterator<DataType> all = manager.getAllDataTypes();
        while (all.hasNext()) if (otherName(all.next(), there, type)) return null;
        return tag;
    }

    /** Whether `each` is a typedef of `tag` under another name than `type`'s. */
    private static boolean otherName(DataType each, DataType tag, DataType type) {
        return each instanceof TypeDef def && is(def.getDataType(), tag) && !each.getName().equals(type.getName());
    }

    /** The type of the program a description of `type` is kept on, as `described` says it of an archive's. */
    DataType describedHere(DataType type) {
        DataType own = keeper(type, null);
        return own instanceof FunctionDefinition ? null : own;
    }

    /**
     * A typedef that only gives another type a second name keeps no texts: put
     * on what it names, they would be that type's in every place it stands,
     * and an empty one would take that type's away (§16 T8, issue ea8452c5).
     */
    private void refuseSecondName(DataType type, JsonObject body, Text text) throws Owner.Failure {
        boolean described = body.has("description") && !body.get("description").isJsonNull();
        boolean commented = body.has("comments") && body.get("comments").isJsonObject()
            && body.getAsJsonObject("comments").size() > 0;
        if (!described && !commented || !(type instanceof TypeDef def) || keeper(type, text) != null) return;
        String named = def.getDataType().getName();
        throw new Owner.Failure(400, "invalid", type.getName() + " is only another name for " + named + " and keeps no "
            + (described ? "description" : "comments") + " of its own; make the call without it, and say it of "
            + named + " if it is true of that type everywhere, or else where the value is used");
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
        Pattern pointer = Pattern.compile(
            "\\(\\s*(?:[A-Za-z_][A-Za-z0-9_]*\\s+)*(?:[A-Za-z_][A-Za-z0-9_]*)?\\*\\s*([A-Za-z_][A-Za-z0-9_]*)\\s*(?:\\[[^\\]]*\\]\\s*)*\\)\\s*[(\\[]");
        Pattern last = Pattern.compile("([A-Za-z_][A-Za-z0-9_]*)\\s*$");
        int depth = 0;
        int within = 0;             // the parentheses open: a parameter list's commas end no member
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
            if (ch == '(') within++;
            if (ch == ')' && within > 0) within--;
            if (depth == 1 && (ch == ';' || ch == ',' && within == 0)) {
                within = 0;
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

    /**
     * While an agreed text is made the module's own again: its comments are all
     * it has, so one the program's copy still holds and the text does not is not
     * put back (§16.1 L2). A `ghidra_type` call keeps what its C leaves out.
     */
    boolean commentsAsGiven;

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
     * signed boolean; base 10 or 16; none a list of 64-bit integers, past the
     * signed range as hex text (§16 T8).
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
                    if (!value.isJsonArray()) throw new Owner.Failure(400, "invalid", where + " is a list of integers");
                    JsonArray list = new JsonArray();
                    for (JsonElement item : value.getAsJsonArray()) list.add(rawValue(where, item));
                    out.add(key, list);
                }
                default -> throw new Owner.Failure(400, "display of " + field + " has no key " + key
                    + " (kind, unit, scale, offset, signed, base, none)");
            }
        }
        if (!out.has("kind")) throw new Owner.Failure(400, "display of " + field + " needs kind");
        return out;
    }

    /** One raw value of `none`: its 64 bits, from a whole number of the signed range or from hex text. */
    private static long rawValue(String where, JsonElement item) throws Owner.Failure {
        if (item.isJsonPrimitive()) {
            JsonPrimitive given = item.getAsJsonPrimitive();
            try {
                if (given.isNumber()) return given.getAsBigDecimal().longValueExact();
                String text = given.isString() ? given.getAsString().trim() : "";
                if (text.matches("0[xX][0-9A-Fa-f]{1,16}")) return Long.parseUnsignedLong(text.substring(2), 16);
            } catch (ArithmeticException | NumberFormatException notExact) {
                // Said below.
            }
        }
        throw new Owner.Failure(400, "invalid", where + " takes whole numbers of 64 bits, not " + item
            + "; one past 0x7FFFFFFFFFFFFFFF is given as hex text (\"0xFFFFFFFFFFFFFFFF\")");
    }

    // MARK: - Taking a shared type

    /**
     * The shared review types' copy of `name` into the program, in place of
     * the program's own wherever that is used: how a module takes a shared
     * type another module's publish replaced (an applied proposal), since a
     * program that holds a type never takes the shared one by name. The
     * typedef and the type it names go together.
     */
    DataType takeShared(String name, String revision, JsonObject said) throws Exception {
        DataType theirs = sharedNamed(name, revision), own = ownTaken(theirs);
        checked(own, theirs);
        com.google.gson.JsonArray came = owner.comingAlong(theirs);
        if (came.size() > 0) said.add("came_along", came);
        toCome.clear();
        along.clear();
        parts.clear();
        taking.clear();
        taking.add(theirs.getName());
        DataType taken = give(own, theirs, said);
        comeAlong(said);
        // What came along is the library's as well: held, so the next refresh
        // looks at it too. A part is its structure's.
        along.removeAll(parts);
        for (String each : along) Harvest.recordTaken(program, each);
        return taken;
    }

    /**
     * A type held only as `X.conflict`, as an earlier build's merge left it, is
     * X again before it is taken or refreshed: the archive knows no such name,
     * and a take keeps the one it finds. Its tag or signature likewise. Where
     * the program has another type of the plain name, both stay as they are:
     * which of the two is meant is the review's to say. The answer is what was
     * renamed — the name, the one it had and how many places use it — or null;
     * `dry` writes nothing.
     */
    JsonObject underItsName(String name, boolean dry) throws Exception {
        DataType own = ownCopy(Owner.withoutConflictCopy(name));
        if (own == null) return null;
        List<DataType> named = copiesAndAll(plainName(own));
        // The signature may have its name and only the typedef over it the suffix.
        for (DataType each : named) {
            if (!is(each, own) && is(content(each), own)) {
                own = each;
                break;
            }
        }
        DataType held = own, inside = content(own);
        named.removeIf(each -> is(each, held) || is(each, inside));
        if (!named.isEmpty()) return null;
        // Its own content under the name it is to have, in its category: the
        // content steps aside, a signature to where Ghidra keeps them, a
        // structure or an enum to its tag.
        CategoryPath functions = new CategoryPath("/functions");
        boolean blocked = inside != null && !plainName(own).equals(own.getName()) && inside.getName().equals(plainName(own))
            && inside.getCategoryPath().equals(own.getCategoryPath());
        boolean aside = blocked && (inside instanceof FunctionDefinition
            ? !own.getCategoryPath().equals(functions) && manager.getDataType(functions, inside.getName()) == null
            : copiesAndAll("_" + inside.getName()).isEmpty());
        DataType told = aside || plainNameFree(own) ? own : plainNameFree(inside) ? inside : null;
        if (told == null) return null;
        JsonObject row = new JsonObject();
        row.addProperty("name", plainName(told));
        row.addProperty("was", told.getName());
        row.addProperty("uses", owner.typeUsedBy(told, Integer.MAX_VALUE).size());
        // What names the structure itself prints its tag from now on.
        if (aside && !(inside instanceof FunctionDefinition)) row.addProperty("content", "_" + inside.getName());
        if (dry) return row;
        if (aside && inside instanceof FunctionDefinition) inside.setCategoryPath(functions);
        else if (aside) inside.setName("_" + inside.getName());
        plainly(own);
        plainly(inside);
        return row;
    }

    /** The plain names of every copy the program holds: almost always none, and then nothing is to be given back. */
    java.util.Set<String> copied() {
        java.util.Set<String> names = new HashSet<>();
        for (Iterator<DataType> all = manager.getAllDataTypes(); all.hasNext(); ) {
            DataType each = all.next();
            if (each instanceof Pointer || each instanceof Array) continue;
            if (each.getName().contains(".conflict")) names.add(plainName(each));
            // Only the tag may have the suffix; the typedef over it is what is held.
            if (each instanceof TypeDef && content(each) instanceof DataType inside && inside.getName().contains(".conflict")) names.add(plainName(each));
        }
        return names;
    }

    /** Refused where the program has only copies of the type, or one whose name its own content keeps: which is meant is the review's to say. */
    private void refuseSetAside(String name) throws Owner.Failure {
        List<DataType> all = copiesAndAll(name);
        DataType own = ownCopy(name);
        List<String> copies = new ArrayList<>();
        for (DataType each : all) {
            if (!each.getName().equals(name) && (!own.getName().equals(name) || is(content(each), own))
                && all.stream().noneMatch(other -> !is(other, each) && is(content(other), each))) copies.add(each.getPathName());
        }
        if (copies.isEmpty()) return;
        throw new Owner.Failure(409, "set_aside", "the program holds " + name + " only as " + String.join(" and ", copies)
            + (copies.size() > 1 ? ": rename the ones that are not it, or give what uses them another type and delete them, and take it then"
                                 : ", and its name cannot be given back: report it (`ghidra_report_issue`)") + "; nothing was changed");
    }

    /**
     * The program's types of a name and the copies of it Ghidra set aside, in
     * any category. Looked through one by one: Ghidra sorts `X`, `X *`,
     * `X.conflict`, and its lookup of X ends at the pointer.
     */
    private List<DataType> copiesAndAll(String name) {
        List<DataType> found = new ArrayList<>();
        for (Iterator<DataType> all = manager.getAllDataTypes(); all.hasNext(); ) {
            DataType each = all.next();
            if (each instanceof Pointer || each instanceof Array || !each.getName().startsWith(name)) continue;
            if (plainName(each).equals(name)) found.add(each);
        }
        return found;
    }

    /**
     * A held copy that keeps the name Ghidra gave it, for the review: the types
     * of its plain name beside it, and how many places use each.
     */
    JsonObject setAside(DataType copy) {
        DataType inside = content(copy);
        List<DataType> named = copiesAndAll(plainName(copy));
        named.removeIf(each -> is(each, copy) || is(each, inside));
        JsonObject row = new JsonObject(), beside = new JsonObject();
        for (DataType each : named) {
            if (named.stream().anyMatch(other -> is(content(other), each) && !is(other, each))) continue;
            beside.addProperty(each.getPathName(), owner.typeUsedBy(each, Integer.MAX_VALUE).size());
        }
        row.addProperty("name", copy.getName());
        row.addProperty("uses", owner.typeUsedBy(copy, Integer.MAX_VALUE).size());
        row.add("beside", beside);
        return row;
    }

    /** A copy Ghidra set aside whose own name no other type has: a signature and its typedef may share one, in two categories. */
    private boolean plainNameFree(DataType type) {
        if (type == null || plainName(type).equals(type.getName())) return false;
        for (DataType each : copiesAndAll(plainName(type))) {
            if (!each.getName().equals(plainName(type))) continue;
            boolean pair = each instanceof TypeDef && type instanceof FunctionDefinition
                || each instanceof FunctionDefinition && type instanceof TypeDef;
            if (!pair || each.getCategoryPath().equals(type.getCategoryPath())) return false;
        }
        return true;
    }

    /** The type under its plain name, where that is free, and with it what the review recorded of it. */
    private void plainly(DataType type) throws Exception {
        if (!plainNameFree(type)) return;
        String left = type.getName(), name = plainName(type);
        type.setName(name);
        if (Harvest.reviewTypes(program).containsKey(left)) {
            Harvest.forgetType(program, left);
            Harvest.recordType(program, name, ExportCode.typeC(type));
        }
        if (Harvest.takenTypes(program).contains(left)) {
            Harvest.forgetTaken(program, left);
            Harvest.recordTaken(program, name);
        }
        String library = Harvest.typeLibraries(program).get(left);
        if (library != null) {
            if (!Harvest.typeLibraries(program).containsKey(name)) Harvest.recordLibrary(program, name, library);
            Harvest.recordLibrary(program, left, null);
        }
        JsonObject shown = Harvest.displays(program).get(left);
        if (shown != null) {
            for (String field : shown.keySet()) {
                Harvest.recordDisplay(program, name, field, shown.getAsJsonObject(field));
                Harvest.recordDisplay(program, left, field, null);
            }
        }
    }

    /** Whether the archive's type of that name can be taken: refused if not, with nothing written either way. */
    void checkTake(String name, String revision) throws Exception {
        DataType theirs = sharedNamed(name, revision);
        checked(ownTaken(theirs), theirs);
    }

    /** The whole tree looked at first: every member of another size is named, since each has to be settled. */
    private void checked(DataType own, DataType theirs) throws Owner.Failure {
        // Before the members: one of another board is not to be taken first.
        List<JsonObject> others = owner.otherBoardsIn(theirs, own != null && isTaken(own));
        if (!others.isEmpty()) throw owner.otherBoardRefusal(others);
        JsonArray members = new JsonArray();
        List<String> reasons = new ArrayList<>();
        check(own, theirs, new HashSet<>(), members, reasons);
        if (members.isEmpty()) return;
        Owner.Failure failure = new Owner.Failure(409, String.join("; ", reasons)
            + (members.size() > 1 ? ": take them" : ": take " + members.get(0).getAsString())
            + " first, or settle which is right; nothing was changed").with("member", members.get(0));
        throw members.size() > 1 ? failure.with("members", members) : failure;
    }

    static boolean madeUp(String name) { return MADE_UP.matcher(name).matches(); }

    /** Whether the program holds the type as the shared archive's, by its name or its tag's. */
    private boolean isTaken(DataType own) {
        java.util.Set<String> taken = Harvest.takenTypes(program);
        String name = own.getName();
        return taken.contains(name) || taken.contains(name.startsWith("_") ? name.substring(1) : "_" + name);
    }

    private DataType sharedNamed(String name, String revision) throws Exception {
        ghidra.program.model.data.FileDataTypeManager archive = owner.currentReviewArchive();
        if (archive == null) throw new Owner.Failure(409, "this owner has no shared review types");
        DataType theirs = revision == null ? Owner.find(archive, name)
            : archive.getDataType(new CategoryPath(Owner.REVISIONS + "/" + revision.replace('/', '-')), name);
        if (theirs == null) {
            throw new Owner.Failure(404, "the shared review types hold no " + name
                + (revision == null ? "" : " of the revision " + revision + " (`ghidra_type_definition` lists its revisions)"));
        }
        return theirs;
    }

    /** The program's `own` made the archive's `theirs`, checked before; `own` null where the program has none. */
    private DataType give(DataType own, DataType theirs, JsonObject said) throws Exception {
        if (own == null) return ours(theirs, said);
        // A program holds one type of a name, and its category says which
        // revision it is (§16.1 L6): taking a revision puts it there, taking
        // the current type takes it out again. Before the content, which may
        // point back to the type.
        DataType mine = content(own), target = content(theirs);
        if (Owner.isRevision(theirs) || Owner.isRevision(own)) {
            CategoryPath category = Owner.isRevision(theirs) ? theirs.getCategoryPath() : CategoryPath.ROOT;
            for (DataType each : new DataType[] {own, mine}) {
                if (each != null && !each.getCategoryPath().equals(category)) each.setCategoryPath(category);
            }
        }
        if (theirs instanceof FunctionDefinition && own instanceof TypeDef def && mine instanceof FunctionDefinition signature
            && throughPointer(own)) return takeSharedSignature(manager, def, signature, theirs, said);
        if (inPlace(own, theirs)) {
            replaceInPlace(mine, target, said);
            return own;
        }
        // A typedef has its target and nothing else, and a placeholder has
        // nothing: a new type goes in its place, every use with it. It is
        // empty when it goes, since it may point back to what it replaces.
        if (theirs instanceof TypeDef def) {
            DataType put = manager.replaceDataType(own, typedefOf(def, own.getCategoryPath(), own.getName(), said), true);
            put.setDescription(theirs.getDescription());
            return put;
        }
        DataType empty = manager.resolve(emptyLike(theirs, own.getCategoryPath()), null);
        if (empty instanceof FunctionDefinition signature) return takeSharedSignature(manager, (TypeDef) own, signature, theirs, said);
        String name = own.getName();
        manager.replaceDataType(own, empty, true);
        if (!empty.getName().equals(name)) empty.setName(name);
        replaceInPlace(empty, theirs, said);
        return empty;
    }

    /** Whether the archive's content goes into the program's type where it stands. */
    private static boolean inPlace(DataType own, DataType theirs) {
        DataType mine = content(own), target = content(theirs);
        return mine != null && target != null && sameKind(mine, target) && throughPointer(own) == throughPointer(theirs);
    }

    private static boolean throughPointer(DataType type) {
        return type instanceof TypeDef def && def.getDataType() instanceof Pointer;
    }

    /**
     * What a name says itself: the structure, the enum or the signature that
     * is its own, under its tag or directly. Null for a name of another type —
     * `typedef EFI_GUID X`, `typedef OTHER_FN *X`, a number, a pointer — which
     * says only what it stands for: that type is not X's to change.
     */
    static DataType content(DataType type) {
        if (!(type instanceof TypeDef def)) return contentful(type) ? type : null;
        DataType target = def.getDataType();
        if (target instanceof Pointer pointer) {
            if (!(pointer.getDataType() instanceof FunctionDefinition)) return null;
            target = pointer.getDataType();
        }
        return contentful(target) && isTagOf(plainName(target), plainName(type)) ? target : null;
    }

    /**
     * The type a description of `type` is kept on: its own structure or enum.
     * Null for another name of a type, and for a function type: Ghidra keeps
     * no description on one and answers with a text of its own.
     */
    static DataType described(DataType type) {
        DataType own = content(type);
        return own instanceof FunctionDefinition ? null : own;
    }

    private static final Pattern TAG = Pattern.compile("^(?:_+|tag_?)|(?:_+|_?(?:tag|TAG))$");

    private static boolean isTagOf(String tag, String name) {
        return tag.equals(name) || MADE_UP.matcher(tag).matches()
            || TAG.matcher(tag).replaceAll("").equals(TAG.matcher(name).replaceAll(""));
    }

    /** One type another names: by value or behind a pointer, and whether it is part of that type's own text. */
    private record Named(DataType type, boolean byValue, boolean part) {}

    private static List<Named> namedIn(DataType theirs) {
        List<Named> found = new ArrayList<>();
        DataType base = content(theirs);
        if (base instanceof Composite composite) {
            String stem = Owner.memberStem(composite);
            for (DataTypeComponent each : composite.getDefinedComponents()) {
                if (each.getDataType() instanceof ghidra.program.model.data.BitFieldDataType bits) {
                    addNamed(found, bits.getBaseDataType(), false);
                    continue;
                }
                DataType target = pointee(each.getDataType());
                addNamed(found, each.getDataType(), target != null && target.getName().equals(stem + "_" + part(each)));
            }
        } else if (base instanceof FunctionDefinition function) {
            addNamed(found, function.getReturnType(), false);
            for (ghidra.program.model.data.ParameterDefinition each : function.getArguments()) addNamed(found, each.getDataType(), false);
        } else if (base == null && theirs instanceof TypeDef def) {
            addNamed(found, def.getDataType(), false);
        }
        return found;
    }

    private static void addNamed(List<Named> found, DataType type, boolean part) {
        boolean byValue = true;
        while (type instanceof Pointer || type instanceof Array) {
            byValue &= type instanceof Array;
            type = type instanceof Pointer pointer ? pointer.getDataType() : ((Array) type).getDataType();
        }
        if (type != null && type != DataType.DEFAULT && !(type instanceof BuiltInDataType)) found.add(new Named(type, byValue, part));
    }

    /**
     * Refuses a take that cannot be done, before anything is written: the type
     * itself, the parts that come with it and every type that comes along.
     */
    private void check(DataType own, DataType theirs, Set<String> seen, JsonArray members, List<String> reasons) throws Owner.Failure {
        if (!seen.add(theirs.getPathName())) return;
        if (own == null && manager.getDataType(theirs.getPathName()) != null) {
            throw new Owner.Failure(409, "the shared types bring along a " + TypeText.kind(theirs) + " " + theirs.getName()
                + ", and this program has another type of that name in its place; nothing was changed");
        }
        if (own != null && !canGive(own, theirs)) {
            throw new Owner.Failure(409, "the program's " + own.getName() + " is a " + TypeText.kind(stripped(own))
                + " and the shared one a " + TypeText.kind(stripped(theirs)) + ": give what uses the program's (`ghidra_type_uses`) "
                + "another type, delete it (`ghidra_type` with `delete`) and take the shared one; nothing was changed");
        }
        Set<String> written = Harvest.reviewTypes(program).keySet();
        for (Named each : namedIn(theirs)) {
            DataType member = each.type(), held = ownCopy(member);
            if (held == null || each.part() && !written.contains(member.getName())) {
                check(held, member, seen, members, reasons);
                continue;
            }
            if (!each.byValue() || held.getLength() == member.getLength()) continue;
            String sizes = "the shared " + theirs.getName() + " is made of " + member.getName() + ", which is " + held.getLength()
                + " bytes in this program and " + member.getLength() + " in the shared types";
            com.google.gson.JsonPrimitive named = new com.google.gson.JsonPrimitive(member.getName());
            if (Owner.isRevision(held)) {
                throw new Owner.Failure(409, sizes + ": this program holds " + member.getName() + " at the revision "
                    + Owner.revisionOf(held) + ", so take " + theirs.getName()
                    + " at that revision too (`revision`); nothing was changed").with("member", named);
            }
            if (members.contains(named)) continue;
            members.add(named);
            reasons.add(sizes);
        }
    }

    private static boolean canGive(DataType own, DataType theirs) {
        if (inPlace(own, theirs)) return true;
        if (theirs instanceof FunctionDefinition) {
            return own instanceof TypeDef && throughPointer(own) && (content(own) instanceof FunctionDefinition || placeholder(own));
        }
        if (placeholder(own)) return true;
        if (!(own instanceof TypeDef) || !(theirs instanceof TypeDef)) return false;
        DataType mine = stripped(own), target = stripped(theirs);
        return !contentful(mine) && !contentful(target) || sameKind(mine, target);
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
                                         DataType theirs, JsonObject said) throws Exception {
        replaceInPlace(pointed, theirs, said);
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

    /** A type with something of its own to say; a pointer, an array or a number has not. */
    static boolean contentful(DataType type) {
        return type instanceof Composite || type instanceof Enum || type instanceof FunctionDefinition;
    }

    /** A name the module has given nothing yet: a structure without a field, a typedef of `void *`. */
    private static boolean placeholder(DataType type) {
        DataType base = stripped(type);
        if (base instanceof Composite composite) return composite.getNumDefinedComponents() == 0;
        return type instanceof TypeDef && base instanceof Pointer pointer
            && (pointer.getDataType() == null || pointer.getDataType() instanceof ghidra.program.model.data.VoidDataType);
    }

    /** Whether Ghidra can give the one the other's content. */
    private static boolean sameKind(DataType own, DataType theirs) {
        return own instanceof ghidra.program.model.data.Structure && theirs instanceof ghidra.program.model.data.Structure
            || own instanceof ghidra.program.model.data.Union && theirs instanceof ghidra.program.model.data.Union
            || own instanceof Enum && theirs instanceof Enum
            || own instanceof FunctionDefinition && theirs instanceof FunctionDefinition;
    }

    /**
     * The program's type given the shared one's content where it stands: every
     * use, its name and its category stay. The content is made of the
     * program's types first (`fresh`), so Ghidra has nothing left to compare
     * or to set a `.conflict` copy beside. `said` gets what the reviewer has
     * to know: the types it is made of that differ from the archive's, and
     * the operands whose enum member is gone.
     */
    private void replaceInPlace(DataType own, DataType theirs, JsonObject said) throws Exception {
        List<EnumUse> uses = own instanceof Enum e ? enumUses(e) : List.of();
        taking.add(own.getName());
        own.replaceWith(theirs instanceof Enum ? theirs : fresh(theirs, own, said));
        sayAlike(theirs, own);
        own.setDescription(theirs.getDescription());
        for (EnumUse use : uses) {
            if (((Enum) own).getName(use.value()) != null) continue;
            for (EquateReference reference : use.equate().getReferences()) {
                JsonObject place = new JsonObject();
                place.addProperty("address", Owner.hex(reference.getAddress()));
                place.addProperty("value", "0x" + Long.toHexString(use.value()).toUpperCase());
                place.addProperty("member", use.member());
                place.addProperty("enum", own.getName());
                list(said, "equates_orphaned").add(place);
            }
        }
    }

    private record EnumUse(Equate equate, String member, long value) {}

    /** The operands' names that are members of `held`. */
    private List<EnumUse> enumUses(Enum held) {
        List<EnumUse> uses = new ArrayList<>();
        Iterator<Equate> all = program.getEquateTable().getEquates();
        while (all.hasNext()) {
            Equate equate = all.next();
            if (!equate.isEnumBased() || !equate.isValidUUID() || !held.getUniversalID().equals(equate.getEnumUUID())) continue;
            String member = held.getName(equate.getValue());
            if (member != null) uses.add(new EnumUse(equate, member, equate.getValue()));
        }
        return uses;
    }

    private static JsonArray list(JsonObject said, String key) {
        if (!said.has(key)) said.add(key, new JsonArray());
        return said.getAsJsonArray(key);
    }

    /**
     * A shared type's content under the name and category of `own`, made of
     * the program's types.
     */
    private DataType fresh(DataType theirs, DataType own, JsonObject said) throws Exception {
        if (theirs instanceof FunctionDefinition function) {
            ghidra.program.model.data.FunctionDefinitionDataType copy =
                (ghidra.program.model.data.FunctionDefinitionDataType) function.copy(manager);
            copy.setNameAndCategory(own.getCategoryPath(), own.getName());
            copy.setReturnType(ours(function.getReturnType(), said));
            for (ghidra.program.model.data.ParameterDefinition each : copy.getArguments()) {
                each.setDataType(ours(each.getDataType(), said));
            }
            return copy;
        }
        // A member type named after the structure and the member is the
        // structure's own text, and comes with it — unless this review has
        // written its own version: that is the review's, and is named instead.
        Set<String> written = Harvest.reviewTypes(program).keySet(), given = new HashSet<>();
        for (Named each : namedIn(theirs)) {
            if (each.part()) {
                parts.add(each.type().getName());
                DataType itsOwn = content(each.type());
                if (itsOwn != null) parts.add(itsOwn.getName());
            }
            DataType held = each.part() && given.add(each.type().getName()) ? ownCopy(each.type()) : null;
            if (held != null && !written.contains(each.type().getName()) && !isTheirs(held, each.type())) give(held, each.type(), said);
        }
        Composite copy = (Composite) theirs.copy(manager);
        copy.setNameAndCategory(own.getCategoryPath(), own.getName());
        for (DataTypeComponent each : copy.getDefinedComponents()) {
            DataType was = each.getDataType();
            if (was instanceof ghidra.program.model.data.BitFieldDataType bits) was = bits.getBaseDataType();
            DataType now = ours(was, said);
            // A structure held by value has its size before what holds it.
            DataType value = now;
            while (value instanceof Array || value instanceof TypeDef) {
                value = value instanceof Array array ? array.getDataType() : ((TypeDef) value).getDataType();
            }
            if (toCome.containsKey(manager.getID(value))) {
                fill(value, said);
                // An array made before has the length its element had then.
                now = ours(was, said);
            }
            if (now != was) copy.dataTypeReplaced(was, now);
        }
        if (!Owner.layoutOf(copy).equals(Owner.layoutOf(theirs))) {
            throw new Owner.Failure(500, "not_kept", "Ghidra lays the shared " + own.getName() + " out otherwise with this program's types: "
                + Owner.layoutOf(copy) + " where the archive has " + Owner.layoutOf(theirs));
        }
        return copy;
    }

    /**
     * The shared types that came along and are still empty, by the id of the
     * program's: they may name each other in a ring, so each gets its place
     * first and its content after.
     */
    private final Map<Long, DataType> toCome = new LinkedHashMap<>();

    private void comeAlong(JsonObject said) throws Exception {
        while (!toCome.isEmpty()) fill(manager.getDataType(toCome.keySet().iterator().next()), said);
    }

    private void fill(DataType empty, JsonObject said) throws Exception {
        DataType theirs = toCome.remove(manager.getID(empty));
        replaceInPlace(empty, theirs, said);
        sourced(empty, theirs);
    }

    /** A type of the same kind and name with nothing in it. */
    private DataType emptyLike(DataType theirs, CategoryPath category) {
        String name = theirs.getName();
        if (theirs instanceof FunctionDefinition) return new ghidra.program.model.data.FunctionDefinitionDataType(category, name, manager);
        if (theirs instanceof ghidra.program.model.data.Union) return new ghidra.program.model.data.UnionDataType(category, name, manager);
        if (theirs instanceof Enum held) return new ghidra.program.model.data.EnumDataType(category, name, held.getLength(), manager);
        return new StructureDataType(category, name, 0, manager);
    }

    /** What came from the archive says so, as Ghidra's own copies do: no review's, and left alone by what tidies a review's types. */
    private DataType sourced(DataType came, DataType theirs) {
        ghidra.program.model.data.SourceArchive source = theirs.getSourceArchive();
        if (source != null && source.getSourceArchiveID() != null) came.setSourceArchive(manager.resolveSourceArchive(source));
        return came;
    }

    /**
     * The program's type for a shared one: the program's own of that name,
     * wherever it stands, and where it has none a new one made of the
     * program's types in turn.
     */
    private DataType ours(DataType part, JsonObject said) throws Exception {
        if (part == null || part == DataType.DEFAULT) return part;
        if (part instanceof Pointer pointer) {
            if (pointer.getDataType() == null) return part.clone(manager);
            return new ghidra.program.model.data.PointerDataType(ours(pointer.getDataType(), said),
                pointer.hasLanguageDependantLength() ? -1 : pointer.getLength(), manager);
        }
        if (part instanceof Array array) {
            return new ghidra.program.model.data.ArrayDataType(ours(array.getDataType(), said),
                array.getNumElements(), array.getElementLength(), manager);
        }
        if (part instanceof BuiltInDataType) return part.clone(manager);
        // Not by its manager: a copy made for the program is of it, and not in it.
        if (manager.contains(part)) return part;
        DataType held = ownCopy(part);
        if (held != null) {
            if (!inHand(held) && !isTheirs(held, part)) {
                JsonArray differing = list(said, "members_differ");
                com.google.gson.JsonPrimitive named = new com.google.gson.JsonPrimitive(held.getName());
                if (!differing.contains(named)) differing.add(named);
            }
            return held;
        }
        DataType made;
        if (part instanceof TypeDef def && !def.isAutoNamed()) {
            made = typedefOf(def, part.getCategoryPath(), part.getName(), said);
        } else if (part instanceof Composite || part instanceof FunctionDefinition) {
            made = emptyLike(part, part.getCategoryPath());
        } else {
            if (part instanceof Enum) along.add(part.getName());
            return manager.resolve(part, STANDS);
        }
        DataType came = manager.resolve(made, STANDS);
        // Its name was free: a copy Ghidra once set aside, the same, gets it.
        if (!came.getName().equals(part.getName())) came.setName(part.getName());
        if (made instanceof TypeDef) {
            // One type under two names is held under the typedef's.
            DataType named = content(came);
            if (named != null && along.remove(named.getName())) along.add(came.getName());
            return sourced(came, part);
        }
        toCome.put(manager.getID(came), part);
        if (!MADE_UP.matcher(came.getName()).matches()) along.add(came.getName());
        return came;
    }

    /** A shared typedef over the program's types, with its settings: the memory an 8051's pointer points into is one. */
    private TypeDef typedefOf(TypeDef theirs, CategoryPath category, String name, JsonObject said) throws Exception {
        TypeDef made = new ghidra.program.model.data.TypedefDataType(category, name, ours(theirs.getDataType(), said), manager);
        ghidra.docking.settings.Settings settings = ((TypeDef) theirs.copy(manager)).getDefaultSettings();
        for (String setting : settings.getNames()) made.getDefaultSettings().setValue(setting, settings.getValue(setting));
        return made;
    }

    /** What this take brought of the archive's, by the name it is held under; and the parts, which are their structure's. */
    private final Set<String> along = new java.util.LinkedHashSet<>(), parts = new HashSet<>();

    /** The names whose content is being put, which differ from the archive's until it is. */
    private final Set<String> taking = new HashSet<>();

    /** A type this take has given, or is still to give, its content. */
    private boolean inHand(DataType held) {
        DataType own = content(held);
        return taking.contains(held.getName()) || own != null && (taking.contains(own.getName()) || toCome.containsKey(manager.getID(own)));
    }

    /**
     * Whether a type says the same as the archive's, itself: its fields,
     * their places, names, comments and the names of their types — not what
     * those types say in turn, which is theirs (TOOL_CONTRACTS §16.1 L2). A
     * member type named after the structure and the member is its own text.
     */
    static boolean itself(DataType a, DataType b) { return itself(a, b, Set.of()); }

    /** The same, for a program's own type against the archive's: a member's type this review has written is the review's. */
    boolean isTheirs(DataType own, DataType theirs) { return itself(own, theirs, Harvest.reviewTypes(program).keySet()); }

    private static boolean itself(DataType a, DataType b, Set<String> written) {
        if (a.getLength() != b.getLength() || !Owner.sameTexts(a, b) || throughPointer(a) != throughPointer(b)) return false;
        DataType mine = content(a), theirs = content(b);
        if (mine == null && theirs == null) {
            if (!(a instanceof TypeDef one) || !(b instanceof TypeDef two)) return same(a, b);
            return Objects.equals(ExportCode.dataMemory(one), ExportCode.dataMemory(two))
                && plainName(one.getDataType()).equals(plainName(two.getDataType()));
        }
        if (mine == null || theirs == null || !sameKind(mine, theirs)) return false;
        if (!(mine instanceof Composite here) || !(theirs instanceof Composite there)) return same(mine, theirs);
        if (here.getLength() != there.getLength() || !Owner.sameTexts(here, there) || Owner.memberTypesRenamed(here, there)) return false;
        DataTypeComponent[] left = here.getDefinedComponents(), right = there.getDefinedComponents();
        if (left.length != right.length) return false;
        String stem = Owner.memberStem(there);
        for (int i = 0; i < left.length; i++) {
            if (left[i].getOffset() != right[i].getOffset() || left[i].getLength() != right[i].getLength()
                || !Objects.equals(left[i].getFieldName(), right[i].getFieldName())) return false;
            if (left[i].getDataType() instanceof ghidra.program.model.data.BitFieldDataType one
                && right[i].getDataType() instanceof ghidra.program.model.data.BitFieldDataType two
                && one.getBitOffset() != two.getBitOffset()) return false;
            DataType part = pointee(right[i].getDataType()), held = pointee(left[i].getDataType());
            if (part != null && held != null && !is(part, there) && part.getName().equals(stem + "_" + part(right[i]))
                && !written.contains(part.getName()) && !itself(held, part, written)) return false;
        }
        return true;
    }

    /** The types the shared type is made of that this program has otherwise. */
    JsonArray membersDiffer(DataType shared) {
        Set<String> names = new java.util.TreeSet<>();
        for (Named each : namedIn(shared)) {
            if (is(each.type(), shared) || is(each.type(), content(shared))) continue;
            DataType held = ownCopy(each.type());
            if (held != null && !isTheirs(held, each.type())) names.add(held.getName());
        }
        JsonArray found = new JsonArray();
        names.forEach(found::add);
        return found;
    }

    private static String plainName(DataType type) {
        return type == null ? "" : Owner.withoutConflictCopy(type.getName());
    }

    /**
     * The program's type for a shared one, by name. A signature is asked for
     * as a signature: a typedef of its name that points to one stands for it,
     * and any other type of that name is another type.
     */
    private DataType ownCopy(DataType theirs) {
        if (!(theirs instanceof FunctionDefinition)) return ownCopy(theirs.getName());
        List<DataType> held = new ArrayList<>();
        Owner.findNamed(manager, theirs.getName(), held);
        for (DataType each : held) if (each instanceof FunctionDefinition && each.getName().equals(theirs.getName())) return each;
        for (DataType each : held) if (throughPointer(each) && content(each) != null) return content(each);
        return null;
    }

    /**
     * The program's type a take by name replaces. A typedef of a pointer to
     * the signature goes with it (`takeSharedSignature`), where one that only
     * comes along finds the signature it needs under the typedef.
     */
    private DataType ownTaken(DataType theirs) {
        DataType own = ownCopy(theirs), named = ownCopy(theirs.getName());
        return theirs instanceof FunctionDefinition && throughPointer(named) && is(content(named), own) ? named : own;
    }

    /** The program's own type of that name, in any category; null when it holds none. */
    private DataType ownCopy(String name) { return Owner.find(manager, name); }
}
