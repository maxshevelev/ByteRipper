import com.google.gson.Gson;
import com.google.gson.GsonBuilder;
import com.google.gson.JsonObject;
import com.google.gson.JsonParser;
import ghidra.program.model.address.Address;
import ghidra.program.model.listing.Function;
import ghidra.program.model.listing.Program;
import ghidra.program.model.util.LongPropertyMap;
import ghidra.program.model.util.PropertyMapManager;
import ghidra.program.model.util.StringPropertyMap;
import java.util.ArrayList;
import java.util.List;

/**
 * How each function stands to the library registry, and the only code that
 * changes it (`Design/TOOL_CONTRACTS.md` §2.3). A function is in exactly one
 * state; beside it stand the entries its review declined. Every change is made
 * in the caller's transaction, so a refused call leaves the state as it was.
 */
final class LibraryStates {
    enum State { OWN, CANDIDATE, LINKED, EDITED }

    /** The entry a function is linked to: `{id, version, kind, codes?, text?, edited?}`. */
    private static final String LINK = "ByteRipper.libraryEntry";
    /** A function offered as a new entry: `{kind, assert_routine?}`. */
    private static final String CANDIDATE = "ByteRipper.libraryCandidate";
    /** The entries a review declined, by id, comma-separated. */
    private static final String DECLINED = "ByteRipper.libraryDeclined";
    /** The module's write number of the last write on a function (§2.2). */
    private static final String WRITTEN = "ByteRipper.functionWrites";
    private static final Gson COMPACT = new GsonBuilder().disableHtmlEscaping().create();

    private final Program program;

    LibraryStates(Program program) { this.program = program; }

    // MARK: - Reading

    State of(Function function) {
        JsonObject link = link(function);
        if (link != null) return link.has("edited") ? State.EDITED : State.LINKED;
        return candidate(function) != null ? State.CANDIDATE : State.OWN;
    }

    /** The link of a `linked` or `edited` function, or null. */
    JsonObject link(Function function) { return object(LINK, function.getEntryPoint()); }

    JsonObject candidate(Function function) { return object(CANDIDATE, function.getEntryPoint()); }

    List<String> declined(Function function) {
        List<String> ids = new ArrayList<>();
        String text = text(DECLINED, function.getEntryPoint());
        if (text != null) for (String id : text.split(",")) if (!id.isBlank()) ids.add(id.trim());
        return ids;
    }

    /** The number of the last write on the function; 0 when no review wrote on it. */
    long written(Function function) {
        LongPropertyMap map = manager().getLongPropertyMap(WRITTEN);
        try {
            return map != null && map.hasProperty(function.getEntryPoint()) ? map.getLong(function.getEntryPoint()) : 0;
        } catch (ghidra.util.exception.NoValueException none) {
            return 0;
        }
    }

    /** Whether the program holds the entry's text, not only the link: what a write needs under it (F4). */
    boolean holdsText(Function function) {
        JsonObject link = link(function);
        return link == null || link.has("text") || link.has("edited");
    }

    // MARK: - Transitions

    /**
     * F3, F5, F7: linked to an entry. No candidate any more, no edit, and the
     * entry is not declined (M3). Answers whether a decline was lifted.
     */
    boolean link(Function function, JsonObject link) throws Exception {
        JsonObject kept = link.deepCopy();
        kept.remove("edited");
        Address at = function.getEntryPoint();
        remove(CANDIDATE, at);
        List<String> ids = declined(function);
        boolean lifted = ids.remove(kept.get("id").getAsString());
        if (lifted) setDeclined(at, ids);
        strings(LINK).add(at, COMPACT.toJson(kept));
        return lifted;
    }

    /** F4: a review's write on the function, with the module's write number. A linked one is edited from here on. */
    void wrote(Function function, long number) throws Exception {
        Address at = function.getEntryPoint();
        LongPropertyMap map = manager().getLongPropertyMap(WRITTEN);
        if (map == null) map = manager().createLongPropertyMap(WRITTEN);
        map.add(at, number);
        JsonObject link = link(function);
        if (link == null || link.has("edited")) return;
        link.addProperty("edited", true);
        strings(LINK).add(at, COMPACT.toJson(link));
    }

    /** F1, F14. The caller has refused a function that is linked. */
    void candidate(Function function, JsonObject candidate) throws Exception {
        if (link(function) != null) throw new IllegalStateException("a linked function is no candidate");
        strings(CANDIDATE).add(function.getEntryPoint(), COMPACT.toJson(candidate));
    }

    /** F2: offered no more. */
    void withdraw(Function function) { remove(CANDIDATE, function.getEntryPoint()); }

    /**
     * F6: the entry declined. Linked or edited to it, the function is the
     * module's own; the caller has put the entry's text in the program first
     * where it held none (M4). Answers whether a link went.
     */
    boolean decline(Function function, String id) throws Exception {
        List<String> ids = declined(function);
        if (!ids.contains(id)) ids.add(id);
        setDeclined(function.getEntryPoint(), ids);
        JsonObject link = link(function);
        if (link == null || !id.equals(link.get("id").getAsString())) return false;
        own(function);
        return true;
    }

    /** F8, F9, F13: the module's own again. M4 is the caller's, as in `decline`. */
    void own(Function function) { remove(LINK, function.getEntryPoint()); }

    /** F11: nothing is left of a function that was deleted. */
    void deleted(Address entry) {
        remove(LINK, entry);
        remove(CANDIDATE, entry);
        remove(DECLINED, entry);
        LongPropertyMap map = manager().getLongPropertyMap(WRITTEN);
        if (map != null) map.remove(entry);
    }

    // MARK: - A project of an older build

    /** A link from before the kind was on it takes the one its tag held. */
    void kind(Function function, String kind) throws Exception {
        JsonObject link = link(function);
        if (link == null || link.has("kind")) return;
        link.addProperty("kind", kind);
        strings(LINK).add(function.getEntryPoint(), COMPACT.toJson(link));
    }

    interface Unchanged { boolean test(Function function, JsonObject link) throws Exception; }

    /**
     * An older build told an edit from the digest of the review, beside a flag
     * for what the digest did not see. Each link is asked once, with the old
     * rule, and keeps the answer. A link its own review declined is none (issue
     * 93d59e47). Answers how many links changed their form.
     */
    int migrate(Unchanged unchanged) throws Exception {
        int changed = 0;
        for (Function function : program.getFunctionManager().getFunctions(true)) {
            JsonObject link = link(function);
            if (link == null) continue;
            if (declined(function).contains(link.get("id").getAsString())) {
                own(function);
                changed++;
                continue;
            }
            if (!link.has("digest") && !link.has("dirty") && !link.has("written")) continue;
            boolean same = unchanged.test(function, link);
            for (String old : new String[] {"digest", "dirty", "written"}) link.remove(old);
            if (!same) link.addProperty("edited", true);
            strings(LINK).add(function.getEntryPoint(), COMPACT.toJson(link));
            remove(CANDIDATE, function.getEntryPoint());
            changed++;
        }
        return changed;
    }

    // MARK: - The maps

    private PropertyMapManager manager() { return program.getUsrPropertyManager(); }

    private StringPropertyMap strings(String name) throws Exception {
        StringPropertyMap map = manager().getStringPropertyMap(name);
        return map != null ? map : manager().createStringPropertyMap(name);
    }

    private String text(String name, Address at) {
        StringPropertyMap map = manager().getStringPropertyMap(name);
        return map == null ? null : map.getString(at);
    }

    private JsonObject object(String name, Address at) {
        String text = text(name, at);
        if (text == null || text.isBlank()) return null;
        try {
            JsonObject read = JsonParser.parseString(text).getAsJsonObject();
            return name.equals(LINK) && !read.has("id") ? null : read;
        } catch (RuntimeException unreadable) {
            return null;
        }
    }

    private void remove(String name, Address at) {
        StringPropertyMap map = manager().getStringPropertyMap(name);
        if (map != null) map.remove(at);
    }

    private void setDeclined(Address at, List<String> ids) throws Exception {
        if (ids.isEmpty()) remove(DECLINED, at); else strings(DECLINED).add(at, String.join(",", ids));
    }
}
