import com.google.gson.JsonArray;
import com.google.gson.JsonObject;
import ghidra.app.decompiler.DecompileResults;
import ghidra.program.model.address.Address;
import ghidra.program.model.address.AddressSpace;
import ghidra.program.model.data.DataType;
import ghidra.program.model.data.TypeDef;
import ghidra.program.model.data.Undefined;
import ghidra.program.model.listing.Function;
import ghidra.program.model.listing.LocalVariableImpl;
import ghidra.program.model.listing.Parameter;
import ghidra.program.model.listing.Program;
import ghidra.program.model.listing.Variable;
import ghidra.program.model.listing.VariableStorage;
import ghidra.program.model.pcode.DynamicHash;
import ghidra.program.model.pcode.EquateSymbol;
import ghidra.program.model.pcode.HighFunction;
import ghidra.program.model.pcode.HighFunctionDBUtil;
import ghidra.program.model.pcode.HighSymbol;
import ghidra.program.model.pcode.HighVariable;
import ghidra.program.model.pcode.PcodeOp;
import ghidra.program.model.pcode.Varnode;
import ghidra.program.model.symbol.SourceType;
import ghidra.program.model.symbol.Symbol;
import java.util.ArrayList;
import java.util.Collections;
import java.util.HashMap;
import java.util.HashSet;
import java.util.IdentityHashMap;
import java.util.Iterator;
import java.util.LinkedHashMap;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Map;
import java.util.Set;
import java.util.TreeMap;
import java.util.function.IntUnaryOperator;
import java.util.regex.Matcher;
import java.util.regex.Pattern;

/**
 * A function's variables, and the only code that names or types one
 * (`Design/TOOL_CONTRACTS.md` §14). A call names a place; one resolver finds it,
 * what gives way to it is decided before anything is written, and what the
 * decompiler made of the write is read back. Every change is made in the
 * caller's transaction, so a refusal leaves the function as it was.
 */
final class Variables {
    /** What a call can name (§14.1). */
    enum Kind { PARAMETER, SLOT, REGISTER, VALUE, STORAGE, LEFTOVER }

    /**
     * One place. `symbol` is the decompiler's, null for a leftover, which is
     * `variable` of the function's table. `piece` is the one value asked for of
     * a temporary that holds several, written at `pieceAt`; `apart`, when a
     * named variable had taken that value in, so that one keeps its name.
     * `joined`: the value asked for is part of this named variable.
     */
    private record Place(Kind kind, HighSymbol symbol, Variable variable, Varnode piece, Address pieceAt,
                         boolean apart, boolean joined, VariableStorage storage, Address firstUse, boolean part) {
        /**
         * Where the variable is as the caller asked for it, read once: a write
         * moves Ghidra's own symbol, a slot's to the temporary it committed.
         */
        Place(Kind kind, HighSymbol symbol, Variable variable, Varnode piece, Address pieceAt, boolean apart, boolean joined) {
            this(kind, symbol, variable, piece, pieceAt, apart, joined,
                symbol != null ? symbol.getStorage() : variable.getVariableStorage(),
                piece != null ? pieceAt : symbol != null ? symbol.getPCAddress() : null, false);
        }
        /** The same place, found by the bytes the call's type is to have: a part of the new variable (V1). */
        Place asPart() { return new Place(kind, symbol, variable, piece, pieceAt, apart, joined, storage, firstUse, true); }
        String name() { return symbol != null ? symbol.getName() : variable.getName(); }
        DataType type() { return symbol != null ? symbol.getDataType() : variable.getDataType(); }
    }

    /** A local of the function's table as it stood before the write. */
    record Held(Variable variable, String name, String storage, String firstUse, String type, boolean named) {
        JsonObject row(String why) {
            JsonObject row = new JsonObject();
            row.addProperty("name", name);
            row.addProperty("storage", storage);
            row.addProperty("first_use", firstUse);
            row.addProperty("type", type);
            row.addProperty("named", named);
            if (why != null) row.addProperty("why", why);
            return row;
        }
        VariableStorage place() { return variable.getVariableStorage(); }
        boolean typed() { return variable.getSource() == SourceType.USER_DEFINED && !Owner.undefined(variable.getDataType()); }
        String said() { return name + " (" + storage + " @ " + firstUse + ")"; }
    }

    private final Owner owner;
    private final Program program;

    Variables(Owner owner, Program program) {
        this.owner = owner;
        this.program = program;
    }

    // MARK: - The write

    JsonObject write(JsonObject body) throws Exception {
        Function function = owner.functionAt(Owner.required(body, "function"));
        owner.refuseThunkVariables(function, "named");
        String name = Owner.string(body, "name", null);
        DataType type = body.has("type") && !body.get("type").isJsonNull() ? owner.type(body.get("type").getAsString()) : null;
        if (name == null && type == null) throw new Owner.Failure(400, "give a name, a type, or both");
        // Ghidra would make an empty or odd name into one of its own
        // (`local_RAX_-1`), so a name that is not a C identifier is refused.
        if (name != null && !name.matches("[A-Za-z_][A-Za-z0-9_]*")) {
            throw new Owner.Failure(400, "\"" + name + "\" is not a C identifier: leave `name` out to set only the type");
        }

        DecompileResults results = owner.decompile(function);
        HighFunction high = results == null ? null : results.getHighFunction();
        Place place = resolve(function, high, results, body, type);
        String asked = place.name();
        String applied = name != null ? name : asked;
        boolean onlyUnnamed = body.has("only_unnamed") && body.get("only_unnamed").getAsBoolean();
        if (place.part() && onlyUnnamed && typedByReview(function, place)
                && !(Owner.placeholder(asked) && Owner.undefined(place.type()))) {
            throw takesIn(place, asked, place.storage().toString(), place.type().getDisplayName(), !Owner.placeholder(asked));
        }
        // A type a review set there stays as its name would: the name alone is carried (§14.4 V9).
        boolean typeKept = onlyUnnamed && !place.apart() && name != null && type != null && !sameHeldType(place.type(), type)
            && typedByReview(function, place);
        if (typeKept) type = null;

        // The type it holds already is not written again: given anyway, it
        // locks the type on one piece of a register the decompiler had merged,
        // and with a tail call's status also in EAX the name then lands on the
        // status (issue 537ef101). The same type is the same one of the
        // program: UINT64 over Ghidra's ulonglong is a change the C prints
        // (issue 57972088).
        boolean typeUnchanged = type != null && place.type() != null && sameHeldType(place.type(), type);
        if (typeUnchanged) {
            // Recorded is not used: the program can hold a type the decompiler
            // prints with a placeholder and a warning.
            if (typeWarning(results, asked)) {
                throw new Owner.Failure(409, "not_kept", "the program records the type " + type.getDisplayName() + " for "
                    + asked + ", but the decompiler does not use it: its C says \"WARNING: Unable to use type for symbol "
                    + asked + "\" and keeps a placeholder type. Nothing was changed; ghidra_function_locals_reset with"
                    + " `names` lets the variable go, then type the value it comes from");
            }
        }
        boolean nameStands = name == null || (name.equals(asked) && (place.symbol() == null || place.symbol().isNameLocked())
            && place.kind() != Kind.STORAGE);
        if (nameStands && (type == null || typeUnchanged)) {
            JsonObject answer = answer(function, place, asked, high, results);
            answer.addProperty("unchanged", true);
            if (place.joined()) answer.addProperty("joined", true);
            return answer;
        }
        // A transfer that found no name here changes none (§14.4 V9): the
        // decompiler may have joined the value to one a review named. A stack
        // name of Ghidra's own (`auStack_8`, `SStack_28`) is none, typed or not.
        if (onlyUnnamed && !place.apart() && !Owner.placeholder(asked)
                && (typedByReview(function, place) || namedByReview(function, asked))) {
            throw new Owner.Failure(409, "named_already", where(place) + " has the name " + asked
                + " already, which a review gave. Nothing was changed").with("held", new com.google.gson.JsonPrimitive(asked));
        }
        DataType written = typeUnchanged ? null : type;
        String unnameable = place.symbol() == null ? null : unnameableReason(place.symbol());
        if (unnameable != null) {
            throw new Owner.Failure(409, "not_nameable", where(place) + " cannot be named: " + unnameable
                + ". Nothing was changed");
        }

        List<Held> before = held(function);
        List<String> parameters = parameterPlaces(function);
        Map<String, String> gone = givesWay(function, high, place, applied, written, before);
        if (onlyUnnamed) {
            // A type is a review's work as a name is.
            for (Held each : before) {
                if (!gone.containsKey(each.name()) || !(each.named() || each.typed())) continue;
                throw takesIn(place, each.name(), each.storage(), each.type(), each.named());
            }
        }
        // Counted before the write: it gives the symbol its new key in place.
        boolean byPlace = place.symbol() != null && place.firstUse() != null && !place.symbol().isNameLocked();
        int unnamed = byPlace ? unnamedAt(high, place.storage().toString(), place.firstUse(), applied) : 0;

        for (Held each : before) if (gone.containsKey(each.name())) function.removeVariable(each.variable());
        // A name a review gave the part goes with it, and is said.
        if (place.part() && before.stream().anyMatch(each -> each.named() && each.name().equals(asked))) gone.put(asked, "inside");
        String storage = commit(function, high, place, applied, written);
        owner.forget(function);
        try {
            JsonObject answer = check(function, place, asked, applied, written, results, before, parameters, gone,
                                      byPlace, unnamed, storage);
            if (typeKept) answer.addProperty("type_kept", true);
            return answer;
        } catch (Owner.Failure refused) {
            // What was just decompiled is of the program as it will no longer be.
            owner.forget(function);
            throw refused;
        }
    }

    /** A transfer's variable that would take in one a review named or typed (V9). */
    private static Owner.Failure takesIn(Place place, String name, String storage, String type, boolean named) {
        Owner.Failure failure = new Owner.Failure(409, "named_already", "the new variable at " + where(place) + " would take in "
            + storage + (named ? ", which a review named " + name : ", which a review gave the type " + type) + ". Nothing was changed")
            .with("storage", new com.google.gson.JsonPrimitive(storage)).with("type", new com.google.gson.JsonPrimitive(type));
        return named ? failure.with("held", new com.google.gson.JsonPrimitive(name)) : failure;
    }

    private static boolean namedByReview(Function function, String name) {
        for (Variable each : function.getLocalVariables()) {
            if (each.getSource() == SourceType.USER_DEFINED && name.equals(each.getName())) return true;
        }
        return false;
    }

    /** Whether the function's table has the place's variable from a review, whatever its name. */
    private static boolean typedByReview(Function function, Place place) {
        if (place.variable() != null) return place.variable().getSource() == SourceType.USER_DEFINED;
        for (Variable each : function.getLocalVariables()) {
            if (each.getSource() != SourceType.USER_DEFINED || !each.getVariableStorage().equals(place.storage())) continue;
            Address use = function.getEntryPoint().add(each.getFirstUseOffset());
            if (place.storage().isStackStorage() || place.firstUse() == null || use.equals(place.firstUse())) return true;
        }
        return false;
    }

    // MARK: - V1. The one resolver

    private Place resolve(Function function, HighFunction high, DecompileResults results, JsonObject body, DataType type)
            throws Owner.Failure {
        String storage = Owner.string(body, "storage", null);
        String firstUse = Owner.string(body, "first_use", null);
        Integer ordinal = body.has("ordinal") && !body.get("ordinal").isJsonNull() ? body.get("ordinal").getAsInt() : null;
        boolean shared = body.has("shared") && body.get("shared").getAsBoolean();
        if (storage == null && ordinal == null) {
            throw new Owner.Failure(400, "name the variable by storage (and first_use) or ordinal");
        }
        if (shared && body.has("only_unnamed") && body.get("only_unnamed").getAsBoolean()) {
            throw new Owner.Failure(400, "invalid", "`only_unnamed` is about one place, `shared` about every symbol of a storage");
        }
        if (shared && ordinal != null) throw new Owner.Failure(400, "`shared` names a storage; a parameter is named by ordinal");
        if (high == null) {
            // Only what the table holds can be told apart without the C.
            Place leftover = ordinal == null && !shared ? leftover(function, storage, firstUse) : null;
            if (leftover != null) return leftover;
            String why = results == null ? null : results.getErrorMessage();
            throw new Owner.Failure(409, "not_nameable", "the function does not decompile"
                + (why == null || why.isBlank() ? "" : ": " + why.trim())
                + "; ghidra_function_locals_reset with `names` lets the locals in the way go and keeps the rest");
        }
        if (shared) return wholeStorage(function, high, storage);
        if (ordinal != null) {
            for (HighSymbol symbol : symbols(high)) {
                if (symbol.isParameter() && symbol.getCategoryIndex() == ordinal) return shown(symbol);
            }
            throw new Owner.Failure(404, "no_variable", "no parameter " + ordinal + " in " + function.getName() + ": it has "
                + function.getParameterCount());
        }

        Place found = null;
        for (HighSymbol symbol : symbols(high)) {
            if (!symbol.getStorage().toString().equals(storage)) continue;
            // A first use, when given, has to match whatever the variable is:
            // a parameter shares its register with locals of the body.
            boolean fits = firstUse == null
                || (symbol.getPCAddress() != null && Owner.hex(symbol.getPCAddress()).equalsIgnoreCase(firstUse));
            Varnode piece = null;
            Address pieceAt = null;
            // A temporary holding several values is asked for by one of them,
            // its own start included: that value is the one named. Any value
            // of a web (joined values) asks for the web.
            Webs webs = firstUse == null ? null : tempWebs(high, symbol);
            if (webs != null && !webs.startOf().isEmpty()) {
                Address start = webs.startAt(firstUse);
                if (webs.starts().size() >= 2) {
                    fits = start != null;
                    piece = start == null ? null : webs.starts().get(start);
                    pieceAt = start;
                } else if (start != null) {
                    fits = true;
                }
            }
            if (!fits) continue;
            if (found != null) {
                throw new Owner.Failure(409, "ambiguous", firstUse == null
                    ? "several variables are stored in " + storage + "; give first_use: " + candidates(function, high, storage)
                    : "several variables in " + function.getName() + " share the storage " + storage + " and the first use "
                        + firstUse + "; Ghidra holds one variable per storage, so they cannot be named apart — say what"
                        + " each is in the plate comment");
            }
            found = new Place(kindOf(symbol), symbol, null, piece, pieceAt, false, false);
        }
        if (found == null && storage.startsWith("HASH:") && firstUse != null) {
            found = valueOfNamed(high, storage, firstUse, Owner.string(body, "name", null));
        }
        if (found == null) found = leftover(function, storage, firstUse);
        if (found == null && type != null) found = startOfSlot(function, high, storage, firstUse, type);
        if (found == null) {
            throw new Owner.Failure(404, "no_variable", "no variable in " + function.getName() + " is stored in " + storage
                + (firstUse == null ? "" : " with the first use " + firstUse)
                + "; nothing was changed. A retype can merge or move locals: " + candidates(function, high, storage));
        }
        return found;
    }

    /** The shorter slot at the offset of `Stack[-0x24]:3`, for a type that is that long (V1). */
    private static Place startOfSlot(Function function, HighFunction high, String storage, String firstUse, DataType type)
            throws Owner.Failure {
        Matcher asked = STACK_SLOT.matcher(storage);
        if (!asked.matches() || Integer.parseInt(asked.group(2)) != type.getLength()) return null;
        List<HighSymbol> found = new ArrayList<>();
        for (HighSymbol symbol : symbols(high)) {
            if (symbol.isParameter()) continue;
            if (firstUse != null && (symbol.getPCAddress() == null
                || !Owner.hex(symbol.getPCAddress()).equalsIgnoreCase(firstUse))) continue;
            Matcher held = STACK_SLOT.matcher(symbol.getStorage().toString());
            if (held.matches() && held.group(1).equals(asked.group(1))
                && Integer.parseInt(held.group(2)) < type.getLength()) found.add(symbol);
        }
        if (found.size() > 1) {
            throw new Owner.Failure(409, "ambiguous", "several variables in " + function.getName() + " start where " + storage
                + " does: " + String.join(", ", found.stream().map(each -> each.getName() + " (" + each.getStorage() + ", first_use "
                    + (each.getPCAddress() == null ? "none" : Owner.hex(each.getPCAddress())) + ")").toList())
                + "; name one by its own storage and first_use");
        }
        return found.isEmpty() ? null : shown(found.get(0)).asPart();
    }

    private static final Pattern STACK_SLOT = Pattern.compile("Stack\\[(-?0x[0-9a-f]+)\\]:(\\d{1,9})");

    private static Place shown(HighSymbol symbol) {
        return new Place(kindOf(symbol), symbol, null, null, null, false, false);
    }

    private static Kind kindOf(HighSymbol symbol) {
        if (symbol.isParameter()) return Kind.PARAMETER;
        VariableStorage storage = symbol.getStorage();
        if (storage.isStackStorage()) return Kind.SLOT;
        return storage.isHashStorage() || storage.isUniqueStorage() ? Kind.VALUE : Kind.REGISTER;
    }

    private Place wholeStorage(Function function, HighFunction high, String storage) throws Owner.Failure {
        if (storage == null) throw new Owner.Failure(400, "`shared` needs a storage");
        // A temporary is made afresh by each decompile and shared by whatever
        // values it could not place: it is not a slot the module holds.
        if (storage.startsWith("HASH:") || storage.startsWith("unique:")) {
            throw new Owner.Failure(409, "not_nameable", storage + " is the decompiler's own temporary, not a slot the module"
                + " holds: it is made afresh by each decompile and cannot be named as one — name the stack variable"
                + " it is a split of, or say in the plate what the value is");
        }
        HighSymbol first = null;
        for (HighSymbol symbol : symbols(high)) {
            if (!symbol.getStorage().toString().equals(storage)) continue;
            if (symbol.isParameter()) {
                throw new Owner.Failure(409, "ambiguous", storage + " also carries the parameter " + symbol.getName()
                    + "; name the parameter by ordinal — a register the caller passes is not the slot's");
            }
            if (first == null) first = symbol;
        }
        if (first == null) {
            throw new Owner.Failure(404, "no_variable", "no such variable in " + function.getName() + ": "
                + candidates(function, high, storage));
        }
        return new Place(Kind.STORAGE, first, null, null, null, false, false);
    }

    /**
     * A value of a temporary that the decompiler joined to one named earlier:
     * it is that variable now. A value it only merged by type is not bound to
     * the holder: a name of its own sets it apart on its own hash, as a listed
     * value of an unnamed temporary is (issue d132224e). A value of the
     * holder's own web is the holder, and its name is the holder's to change.
     */
    private static Place valueOfNamed(HighFunction high, String storage, String firstUse, String name) throws Owner.Failure {
        HighSymbol holder = valueHolder(high, storage, firstUse);
        if (holder == null || Owner.placeholder(holder.getName())) return null;
        Webs webs = valueWebs(high, holder.getHighVariable());
        Address start = webs.startAt(firstUse);
        Address own = holder.getPCAddress() == null ? null : webs.startOf().get(holder.getPCAddress());
        if (name != null && !name.equals(holder.getName())) {
            if (start == null) {
                throw new Owner.Failure(409, "not_nameable", "the value written at " + firstUse + " is part of "
                    + holder.getName() + " (" + holder.getStorage() + ") now: the decompiler joined it to that variable when"
                    + " it was named, so it cannot take a name of its own. Nothing was changed");
            }
            if (own != null && !own.equals(start)) {
                return new Place(Kind.VALUE, holder, null, webs.starts().get(start), start, true, false);
            }
            return shown(holder);
        }
        return new Place(Kind.VALUE, holder, null, null, null, false, true);
    }

    /**
     * A variable of the table the decompiler does not show — left behind by a
     * retype — still holds its name. A `first_use` has to be its own: a storage
     * alone would hand a register's name to whichever local comes first.
     */
    private static Place leftover(Function function, String storage, String firstUse) throws Owner.Failure {
        List<Variable> there = new ArrayList<>();
        for (Variable variable : function.getLocalVariables()) {
            if (!variable.getVariableStorage().toString().equals(storage)) continue;
            if (firstUse == null || firstUseOf(function, variable).equalsIgnoreCase(firstUse)) there.add(variable);
        }
        if (there.isEmpty() && firstUse == null) {
            for (Parameter parameter : function.getParameters()) {
                if (parameter.getVariableStorage().toString().equals(storage)) { there.add(parameter); break; }
            }
        }
        if (there.size() > 1) {
            List<String> uses = new ArrayList<>();
            for (Variable variable : there) uses.add(variable.getName() + " (first_use " + firstUseOf(function, variable) + ")");
            throw new Owner.Failure(409, "ambiguous", "several variables are stored in " + storage + "; give first_use: "
                + String.join(", ", uses));
        }
        return there.isEmpty() ? null : new Place(Kind.LEFTOVER, null, there.get(0), null, null, false, false);
    }

    // MARK: - V3. What gives way

    /**
     * The locals that go for this write, each with why, decided from the places
     * and sizes alone: Ghidra is never asked to find out what is in the way.
     */
    private Map<String, String> givesWay(Function function, HighFunction high, Place place, String applied, DataType type,
                                         List<Held> locals) throws Owner.Failure {
        Map<String, String> gone = new LinkedHashMap<>();
        VariableStorage storage = place.storage();
        int size = type == null ? storage.size() : type.getLength();
        if (type != null && size <= 0) {
            throw new Owner.Failure(400, type.getDisplayName() + " has no size, so no variable can hold it");
        }
        if ((place.kind() == Kind.VALUE || place.kind() == Kind.STORAGE) && type != null && size != storage.size()) {
            throw new Owner.Failure(400, "wrong_size", "the value is " + storage.size() + " bytes and " + type.getDisplayName()
                + " is " + size + ": " + (place.kind() == Kind.VALUE ? "a temporary's" : "a whole storage's")
                + " size cannot change. Nothing was changed");
        }
        if (place.kind() == Kind.PARAMETER || place.variable() instanceof Parameter) return gone;
        if (storage.isStackStorage()) {
            long start = storage.getStackOffset(), end = start + size;
            if (start < 0 && end > 0 && function.getStackFrame().growsNegative()) {
                throw new Owner.Failure(409, "overlap", "the new extent [" + signedHex(start) + ", " + signedHex(end)
                    + ") of " + storage + " runs over the return address at 0x0. Nothing was changed");
            }
            for (Parameter parameter : function.getParameters()) {
                VariableStorage other = parameter.getVariableStorage();
                if (!other.isStackStorage()) continue;
                long from = other.getStackOffset(), to = from + other.size();
                if (to <= start || from >= end) continue;
                throw new Owner.Failure(409, "overlap", "the new extent [" + signedHex(start) + ", " + signedHex(end) + ") of "
                    + storage + " runs into the parameter " + parameter.getName() + " (" + other + "). Nothing was changed");
            }
            List<String> cut = new ArrayList<>();
            for (Held each : locals) {
                VariableStorage other = each.variable().getVariableStorage();
                if (!other.isStackStorage() || isTarget(place, each)) continue;
                long from = other.getStackOffset(), to = from + other.size();
                if (to <= start || from >= end) continue;
                if (from >= start && to <= end) gone.put(each.name(), "inside");
                // An analysis's own slot holds no work: the decompiler makes
                // what is left of it anew.
                else if (!each.named()) gone.put(each.name(), "edge");
                else cut.add(each.said());
            }
            if (!cut.isEmpty()) {
                throw new Owner.Failure(409, "overlap", "naming " + storage + " would drop " + String.join(", ", cut)
                    + ": the new extent [" + signedHex(start) + ", " + signedHex(end) + ") covers these stack slots only in"
                    + " part, so they cannot stay and cannot become its fields. Nothing was changed; give the buffer a type"
                    + " that ends where a slot ends, or let the slot go with ghidra_function_locals_reset first");
            }
            return gone;
        }
        if (place.kind() != Kind.REGISTER || high == null || !(storage.isRegisterStorage() || storage.isCompoundStorage())) return gone;
        // One variable per register at a first use: a pair and its part there
        // cannot both be held.
        Set<String> printed = new HashSet<>();
        for (HighSymbol symbol : symbols(high)) printed.add(symbol.getName());
        Address first = place.firstUse();
        List<String> both = new ArrayList<>();
        for (Held each : locals) {
            if (isTarget(place, each) || !each.variable().getVariableStorage().intersects(storage)) continue;
            if (first == null || !each.firstUse().equalsIgnoreCase(Owner.hex(first))) continue;
            if (!printed.contains(each.name())) gone.put(each.name(), "leftover");
            else if (each.named()) both.add(each.said());
        }
        if (!both.isEmpty()) {
            throw new Owner.Failure(409, "overlap", "naming " + storage + (first == null ? "" : " at " + Owner.hex(first))
                + " would drop " + String.join(", ", both) + ": Ghidra holds one variable per register at a first use, so a"
                + " register pair and its piece there cannot both be named. Nothing was changed; name one of them and say"
                + " what the other is in an eol comment");
        }
        return gone;
    }

    private static boolean isTarget(Place place, Held held) {
        if (place.variable() != null) return held.variable() == place.variable() || held.name().equals(place.name());
        return held.name().equals(place.name());
    }

    // MARK: - The write itself

    /** Writes, and answers the storage the place has now when it moved. */
    private String commit(Function function, HighFunction high, Place place, String applied, DataType type)
            throws Exception {
        try {
            switch (place.kind()) {
                case LEFTOVER -> {
                    if (!applied.equals(place.variable().getName())) place.variable().setName(applied, SourceType.USER_DEFINED);
                    if (type != null) place.variable().setDataType(type, SourceType.USER_DEFINED);
                }
                case STORAGE -> { return commitWhole(function, place.storage().toString(), applied, type); }
                default -> {
                    // A value's own type goes with a name alone: unlocked, the
                    // decompiler merges it by type with the values it was listed
                    // apart from, under whichever name it meets first (issue d132224e).
                    if (place.piece() != null) namePiece(function, high, place.piece(), applied, type != null ? type : place.type());
                    else if (!nameInsideParameter(function, high, place.symbol(), applied, type)) {
                        HighFunctionDBUtil.updateDBVariable(place.symbol(), applied, type, SourceType.USER_DEFINED);
                    }
                }
            }
            return place.storage().toString();
        } catch (Owner.Failure refused) {
            throw refused;
        } catch (NullPointerException error) {
            // Ghidra's own state, not the request: never a Java message for
            // the caller (issue 29280951).
            throw new Owner.Failure(409, "not_nameable", "Ghidra could not name " + where(place) + ": the decompiler holds no"
                + " variable it can keep the name on. Nothing was changed; say what it is in an eol comment");
        } catch (ghidra.util.exception.DuplicateNameException error) {
            throw new Owner.Failure(409, "name_taken", error.getMessage() + holderOf(applied, function));
        } catch (ghidra.util.exception.InvalidInputException | IllegalArgumentException error) {
            throw new Owner.Failure(409, "overlap", "Ghidra does not take this for " + where(place) + ": " + error.getMessage()
                + holderOf(applied, function) + ". Nothing was changed");
        }
    }

    /**
     * Every symbol on one storage under one name. Ghidra holds one variable per
     * storage and the decompiler can show several symbols on it: each rename can
     * move the slot to a hash of its own, and what is left on the old one is
     * read again and named in the next round.
     */
    private String commitWhole(Function function, String storage, String applied, DataType type) throws Exception {
        String now = storage;
        for (int round = 0; round < 6; round++) {
            owner.forget(function);
            HighFunction high = highFunction(function);
            HighSymbol goal = null;
            if (high != null) {
                for (HighSymbol symbol : symbols(high)) {
                    String at = symbol.getStorage().toString();
                    if (symbol.isParameter() || (!at.equals(now) && !at.equals(storage))) continue;
                    if (symbol.getName().equals(applied) && (round > 0 || type == null)) continue;
                    goal = symbol;
                    break;
                }
            }
            if (goal == null) break;
            HighFunctionDBUtil.updateDBVariable(goal, applied, type, SourceType.USER_DEFINED);
            owner.forget(function);
            high = highFunction(function);
            if (high == null) break;
            for (HighSymbol symbol : symbols(high)) {
                if (symbol.isParameter() || !symbol.getName().equals(applied)) continue;
                now = symbol.getStorage().toString();
                break;
            }
        }
        return now;
    }

    /** One value of a temporary that holds several: a local on that value's own hash, where it is written. */
    private void namePiece(Function function, HighFunction high, Varnode piece, String name, DataType type)
            throws Exception {
        DynamicHash hash = new DynamicHash(piece, high);
        DataType held = (type != null ? type : Undefined.getUndefinedDataType(piece.getSize())).clone(program.getDataTypeManager());
        if (held.getLength() != piece.getSize()) {
            throw new Owner.Failure(400, "wrong_size", "the value is " + piece.getSize() + " bytes and " + held.getDisplayName()
                + " is " + held.getLength() + ": a temporary's size cannot change. Nothing was changed");
        }
        addOnHash(function, hash, piece.getSize(), name, held);
    }

    private void addOnHash(Function function, DynamicHash hash, int size, String name, DataType type) throws Exception {
        VariableStorage storage = new VariableStorage(program, AddressSpace.HASH_SPACE.getAddress(hash.getHash()), size);
        int firstUse = (int) hash.getAddress().subtract(function.getEntryPoint());
        function.addLocalVariable(new LocalVariableImpl(name, firstUse, type, storage, program), SourceType.USER_DEFINED);
    }

    /**
     * A local the decompiler splits out of a parameter's registers — the bytes
     * of a 24-bit address passed in a0, a1 and a2 — is named by the hash of one
     * of its values defined in the body, not by its register: a register local
     * from the entry on would take the parameter's place, and Ghidra deletes
     * the parameter. False when the local is not such a split.
     */
    private boolean nameInsideParameter(Function function, HighFunction high, HighSymbol match, String name, DataType type)
            throws Exception {
        if (match.isParameter() || match.getHighVariable() == null) return false;
        // Only a local from the entry on takes the parameter's place; one the
        // code reuses the register for later is a register local as before.
        Address first = match.getPCAddress();
        if (first != null && !first.equals(function.getEntryPoint())) return false;
        VariableStorage at = match.getStorage();
        if (!at.isRegisterStorage() && !at.isCompoundStorage()) return false;
        boolean overlaps = false;
        for (Parameter parameter : function.getParameters()) {
            if (parameter.getVariableStorage().intersects(at)) { overlaps = true; break; }
        }
        if (!overlaps) return false;
        // The earliest value of it the body defines, by a plain operation: a
        // phi's or an INDIRECT's hash follows the blocks and the calls around
        // it, and would let the name fall off at the next decompile.
        Varnode defined = null;
        DynamicHash chosen = null;
        for (Varnode instance : match.getHighVariable().getInstances()) {
            PcodeOp def = instance.getDef();
            if (def == null || def.getSeqnum().getTarget().equals(function.getEntryPoint()) || joins(def)) continue;
            DynamicHash hash = new DynamicHash(instance, high);
            if (hash.getHash() == 0 || hash.getAddress() == null) continue;
            if (chosen == null || hash.getAddress().compareTo(chosen.getAddress()) < 0) {
                chosen = hash;
                defined = instance;
            }
        }
        if (chosen == null) {
            throw new Owner.Failure(409, "not_nameable", match.getName() + " (" + at + ") is a piece of a parameter the body"
                + " never sets on its own, so it has no value of its own to name; say in the plate what it is."
                + " Nothing was changed");
        }
        DataType held = (type != null ? type : match.getDataType()).clone(program.getDataTypeManager());
        if (held.getLength() != defined.getSize()) {
            throw new Owner.Failure(400, "wrong_size", "the value is " + defined.getSize() + " bytes and "
                + held.getDisplayName() + " is " + held.getLength()
                + ": a piece of a parameter cannot change size. Nothing was changed");
        }
        addOnHash(function, chosen, defined.getSize(), name, held);
        return true;
    }

    // MARK: - §14.4. What holds afterwards

    private JsonObject check(Function function, Place place, String asked, String applied, DataType type,
                             DecompileResults beforeResults, List<Held> before, List<String> parameters,
                             Map<String, String> gone, boolean byPlace, int unnamed, String storage) throws Owner.Failure {
        String at = place.storage() + (place.firstUse() == null ? "" : " at " + Owner.hex(place.firstUse()));
        // V7, the parameters.
        List<String> now = parameterPlaces(function);
        if (now.size() < parameters.size()) {
            List<String> lost = new ArrayList<>(parameters);
            lost.removeAll(now);
            throw new Owner.Failure(409, "would_drop", "naming " + at + " would delete the parameter " + String.join(", ", lost)
                + ": Ghidra keeps no local on a register a parameter holds from the entry, and settles the overlap by"
                + " dropping the parameter. Nothing was changed; name the parameter by ordinal, or name the local"
                + " at a later first use, and say what the register holds after that in an eol comment");
        }
        // V7, the other names.
        Set<String> left = new HashSet<>();
        for (Variable variable : function.getLocalVariables()) left.add(variable.getName());
        JsonArray removed = new JsonArray();
        List<String> dropped = new ArrayList<>();
        for (Held each : before) {
            if (left.contains(each.name()) || each.name().equals(applied)) continue;
            if (each.name().equals(asked) && !gone.containsKey(asked)) continue;
            String why = gone.get(each.name());
            if (why == null && each.named()) dropped.add(each.said());
            else removed.add(each.row(why == null ? "replaced" : why));
        }
        if (!dropped.isEmpty()) {
            throw new Owner.Failure(409, "would_drop", "naming " + at + " would drop " + String.join(", ", dropped)
                + ". Nothing was changed; name one of them and say what the other is in an eol comment");
        }
        // V5.
        DecompileResults results = owner.decompile(function);
        HighFunction high = results == null ? null : results.getHighFunction();
        boolean decompiled = beforeResults != null && beforeResults.getHighFunction() != null;
        if (high == null && decompiled) {
            // Two names on values the decompiler joins into one variable stop
            // it ("Symbols … assigned to the same variable", issue 3da5af2b).
            String why = results == null ? null : results.getErrorMessage();
            throw new Owner.Failure(409, "not_kept", "with the name " + applied + " on " + at + " the function does not decompile"
                + (why == null || why.isBlank() ? "" : ": " + why.trim())
                + ". Nothing was changed. If the decompiler says two names are on the same variable, it joins the two values:"
                + " keep the name the first one has and say what this one is in an eol comment");
        }
        if (high != null) {
            HighSymbol symbol = named(high, applied);
            // A value whose halves go to the stack: the decompiler can put a name
            // given to it over the variable named there, which then leaves the C
            // (issue 89b84dd1). A slot that only holds the value is its own.
            if (symbol != null && place.storage().isHashStorage() && symbol.getStorage().isStackStorage()) {
                for (Held each : before) {
                    if (!each.named() || each.name().equals(asked) || each.name().equals(applied)) continue;
                    if (!each.place().isStackStorage() || !each.place().intersects(symbol.getStorage())) continue;
                    throw new Owner.Failure(409, "not_kept", "the decompiler puts " + applied + " on the stack over "
                        + each.said() + ", not on the value at " + at + ", and " + each.name()
                        + " would leave the C. Nothing was changed; say in a comment what the value is");
                }
            }
            if (type != null) requireType(results, symbol, applied, type);
            if (place.kind() != Kind.LEFTOVER) {
                requireName(function, place, asked, applied, type, high, results, symbol, byPlace, unnamed, at);
            }
            if (place.kind() == Kind.STORAGE) {
                // V8. One left under another name means the storage was split, not named.
                List<String> others = new ArrayList<>();
                for (HighSymbol other : symbols(high)) {
                    String there = other.getStorage().toString();
                    if (other.isParameter() || other.getName().equals(applied)) continue;
                    if (there.equals(storage) || there.equals(place.storage().toString())) others.add(other.getName());
                }
                if (!others.isEmpty()) {
                    throw new Owner.Failure(409, "not_kept", "the storage " + place.storage() + " is still read by "
                        + String.join(", ", others) + " under other names; nothing was changed");
                }
            }
        }
        JsonObject answer = answer(function, place, applied, high, results);
        if (removed.size() > 0) answer.add("locals_removed", removed);
        // A name can stay in the table and leave the C: typing a slot as a
        // buffer can make a store beside it one nothing reads, which the
        // decompiler drops with its name.
        JsonArray hidden = new JsonArray();
        for (Held each : before) {
            if (each.named() && left.contains(each.name()) && !each.name().equals(asked) && !each.name().equals(applied)
                && prints(beforeResults, each.name()) && !prints(results, each.name())) hidden.add(each.row(null));
        }
        if (high != null && hidden.size() > 0) answer.add("locals_hidden", hidden);
        return answer;
    }

    /** V6, the type: the symbol can report a type the decompiler could not use (issue 7ed6937e). */
    private void requireType(DecompileResults results, HighSymbol symbol, String name, DataType type) throws Owner.Failure {
        boolean warned = typeWarning(results, name);
        DataType now = symbol == null ? null : symbol.getDataType();
        if (!warned && (now == null || sameType(now, type))) return;
        throw new Owner.Failure(409, "not_kept", "the decompiler did not take the type " + type.getDisplayName() + " for " + name
            + (warned ? ": its C says \"WARNING: Unable to use type for symbol " + name + "\" and keeps a placeholder type"
                : ": it still reads as " + now.getDisplayName())
            + " — nothing was changed; " + typeSourceHint(symbol, name));
    }

    /** V6, the name: printed in the C, and on the place asked for. */
    private void requireName(Function function, Place place, String asked, String applied, DataType type, HighFunction high,
                             DecompileResults results, HighSymbol symbol, boolean byPlace, int unnamed, String at)
            throws Owner.Failure {
        // A symbol in the map is not a name in the C: one committed on a hash
        // no varnode of this decompile has sits there with nothing printed
        // under it (issue bf1f1b38).
        if (symbol == null || !prints(results, applied)) {
            // A frame slot the decompiler keeps no name on is its piece from
            // here on, not a local left to name (issue 025eb415). Refused with
            // a type of another size, it is the whole that was refused.
            boolean frameSlot = place.kind() == Kind.SLOT && place.storage().getStackOffset() < 0
                && place.firstUse() != null && Owner.placeholder(asked)
                && (type == null || type.getLength() == place.storage().size());
            if (frameSlot) owner.refuseSlot(place.firstUse(), place.storage().toString());
            throw new Owner.Failure(409, "not_kept", "the decompiler did not keep the name " + applied + " on " + asked
                + " (" + place.storage() + "); nothing was changed — say what it is in a comment"
                + (frameSlot ? ". The slot no longer counts as a local left to name" : ""));
        }
        // The name can land on another symbol: a zero hash gives Ghidra nothing
        // of its own to commit against, and the symbol stored at that first use
        // takes it. A name of the decompiler's own is told by its storage and
        // first use, never by the name: it numbers its temporaries afresh, so
        // naming uVar1 makes uVar2 the new uVar1 (issue 90a63322). What counts
        // there is whether one fewer unnamed symbol sits on that place.
        if (applied.equals(asked) || place.apart() || place.kind() == Kind.STORAGE) return;
        String storage = place.storage().toString();
        boolean still = byPlace && unnamedAt(high, storage, place.firstUse(), applied) >= unnamed;
        if (!byPlace) {
            for (HighSymbol other : symbols(high)) {
                if (other.getName().equals(asked) && other.getStorage().toString().equals(storage)) still = true;
            }
        }
        if (!still) return;
        Address held = symbol.getPCAddress();
        throw new Owner.Failure(409, "not_kept", "the name " + applied + " landed on another variable (" + symbol.getStorage()
            + (held == null ? "" : " at " + Owner.hex(held)) + "), not on " + asked + " (" + at + "). The write was undone, so"
            + " nothing was changed, and that storage was made by the write itself: it does not exist now, and naming it"
            + " finds nothing. This can depend on the order: name the function's other variables and try again, and only"
            + " if it is still refused say what " + asked + " is in a comment");
    }

    /** §14.5: the same fields for every place, read from the function as it is. */
    private JsonObject answer(Function function, Place place, String name, HighFunction high, DecompileResults results) {
        JsonObject answer = owner.identity();
        answer.addProperty("function", Owner.hex(function.getEntryPoint()));
        answer.addProperty("place", place.kind().name().toLowerCase(java.util.Locale.ROOT));
        answer.addProperty("name", name);
        HighSymbol symbol = high == null ? null : named(high, name);
        Variable stored = null;
        for (Variable variable : function.getAllVariables()) if (variable.getName().equals(name)) stored = variable;
        if (symbol != null) {
            // A decompiler temporary is HASH:… once it is named, and that is
            // what names it from here on.
            answer.addProperty("storage", symbol.getStorage().toString());
            Address first = symbol.getPCAddress();
            answer.addProperty("first_use", first == null ? null : Owner.hex(first));
            if (symbol.getDataType() != null) answer.addProperty("type", symbol.getDataType().getDisplayName());
            answer.addProperty("parameter", symbol.isParameter());
        } else if (stored != null) {
            answer.addProperty("storage", stored.getVariableStorage().toString());
            answer.addProperty("first_use", stored instanceof Parameter ? null : firstUseOf(function, stored));
            answer.addProperty("type", stored.getDataType().getDisplayName());
            answer.addProperty("parameter", stored instanceof Parameter);
        }
        DataType typed = symbol != null ? symbol.getDataType() : stored != null ? stored.getDataType() : null;
        String into = owner.memories.pointsInto(typed);
        if (into != null) answer.addProperty("points_into", into);
        answer.addProperty("unchanged", false);
        answer.addProperty("shown", symbol != null && prints(results, name));
        return answer;
    }

    // MARK: - §14.6. Letting locals go

    JsonObject reset(JsonObject body) throws Exception {
        Function function = owner.functionAt(Owner.required(body, "address"));
        owner.refuseThunkVariables(function, "reset");
        List<Held> locals = held(function);
        Set<String> only = null;
        if (body.has("names")) {
            only = new LinkedHashSet<>();
            for (com.google.gson.JsonElement name : body.getAsJsonArray("names")) only.add(name.getAsString());
            Set<String> there = new HashSet<>();
            for (Held each : locals) there.add(each.name());
            for (String name : only) {
                if (!there.contains(name)) {
                    throw new Owner.Failure(404, "no_variable", function.getName() + " keeps no local " + name
                        + "; nothing was changed");
                }
            }
        }
        JsonArray rows = new JsonArray();
        for (Held each : locals) {
            if (only != null && !only.contains(each.name())) continue;
            rows.add(each.row(null));
            function.removeVariable(each.variable());
        }
        owner.forget(function);
        DecompileResults results = owner.decompile(function);
        boolean decompiles = results != null && results.decompileCompleted() && results.getHighFunction() != null;
        JsonObject answer = owner.identity();
        answer.addProperty("entry", Owner.hex(function.getEntryPoint()));
        answer.addProperty("name", function.getName());
        answer.add("locals_removed", rows);
        answer.addProperty("decompiles", decompiles);
        if (!decompiles) {
            if (results != null && results.getErrorMessage() != null) answer.addProperty("error", results.getErrorMessage());
            answer.add("suspects", owner.decompileSuspects(function));
        }
        return answer;
    }

    // MARK: - Reading

    List<Held> held(Function function) {
        List<Held> held = new ArrayList<>();
        for (Variable variable : function.getLocalVariables()) {
            held.add(new Held(variable, variable.getName(), variable.getVariableStorage().toString(),
                              firstUseOf(function, variable), variable.getDataType().getDisplayName(),
                              variable.getSource() == SourceType.USER_DEFINED && !Owner.placeholder(variable.getName())));
        }
        return held;
    }

    /** The parameters as they stand: `Name (ECX:4)`, in order. */
    private static List<String> parameterPlaces(Function function) {
        List<String> places = new ArrayList<>();
        for (Parameter parameter : function.getParameters()) places.add(parameter.getName() + " (" + parameter.getVariableStorage() + ")");
        return places;
    }

    private HighFunction highFunction(Function function) {
        DecompileResults results = owner.decompile(function);
        return results == null ? null : results.getHighFunction();
    }

    /** The decompiler's variables; an equate's name lives in the same map and is a constant. */
    private static List<HighSymbol> symbols(HighFunction high) {
        List<HighSymbol> found = new ArrayList<>();
        for (Iterator<HighSymbol> each = high.getLocalSymbolMap().getSymbols(); each.hasNext(); ) {
            HighSymbol symbol = each.next();
            if (!(symbol instanceof EquateSymbol)) found.add(symbol);
        }
        return found;
    }

    private static HighSymbol named(HighFunction high, String name) {
        for (HighSymbol symbol : symbols(high)) if (symbol.getName().equals(name)) return symbol;
        return null;
    }

    /** Whether the C prints the name outside its comments: a plate can name the variable it is about. */
    private static boolean prints(DecompileResults results, String name) {
        if (results == null || results.getDecompiledFunction() == null) return false;
        String c = results.getDecompiledFunction().getC();
        if (c == null) return false;
        c = c.replaceAll("(?s)/\\*.*?\\*/", " ").replaceAll("//[^\\n]*", " ");
        return Pattern.compile("(?<![A-Za-z0-9_])" + Pattern.quote(name) + "(?![A-Za-z0-9_])").matcher(c).find();
    }

    static String firstUseOf(Function function, Variable variable) {
        return Owner.hex(function.getEntryPoint().addWrap(variable.getFirstUseOffset()));
    }

    private static String where(Place place) {
        return place.name() + " (" + place.storage() + (place.firstUse() == null ? "" : " at " + Owner.hex(place.firstUse())) + ")";
    }

    /** A stack offset as Ghidra prints it: -0x1d8. */
    private static String signedHex(long value) {
        return (value < 0 ? "-0x" : "0x") + Long.toHexString(Math.abs(value));
    }

    /** What a storage holds now, for a refusal: the decompiler's symbols and the table's variables. */
    private static String candidates(Function function, HighFunction high, String storage) {
        Set<String> found = new LinkedHashSet<>();
        for (HighSymbol symbol : symbols(high)) {
            if (!symbol.getStorage().toString().equals(storage)) continue;
            Address first = symbol.getPCAddress();
            found.add(symbol.getName() + (symbol.isParameter() ? " (parameter " + symbol.getCategoryIndex() + ")"
                : " (first_use " + (first == null ? "none" : Owner.hex(first)) + ")"));
        }
        long start = 0;
        boolean stack = false;
        java.util.regex.Matcher slot = Pattern.compile("Stack\\[(-?)0x([0-9a-fA-F]+)\\]:\\d+").matcher(storage);
        if (slot.matches()) {
            stack = true;
            start = Long.parseLong(slot.group(2), 16) * (slot.group(1).isEmpty() ? 1 : -1);
        }
        for (Variable variable : function.getLocalVariables()) {
            VariableStorage held = variable.getVariableStorage();
            if (held.toString().equals(storage)) {
                found.add(variable.getName() + " (first_use " + firstUseOf(function, variable) + ")");
            } else if (stack && held.isStackStorage() && held.getStackOffset() <= start
                    && start < held.getStackOffset() + held.size()) {
                found.add("part of " + variable.getName() + " (" + held + ")");
            }
        }
        return found.isEmpty() ? "that storage holds nothing now" : "that storage holds " + String.join(", ", found);
    }

    /**
     * What holds a name in a function's namespace, for a rename Ghidra refused
     * because the name was taken: the refusal alone names neither address nor
     * kind, and a symbol no decompiled variable shows is otherwise invisible.
     */
    private String holderOf(String name, Function function) {
        StringBuilder holders = new StringBuilder();
        for (Symbol symbol : program.getSymbolTable().getSymbols(name, function)) {
            holders.append(holders.length() == 0 ? " — the name is already held by " : "; ")
                   .append(symbol.getSymbolType().toString().toLowerCase(java.util.Locale.ROOT))
                   .append(" at ").append(Owner.hex(symbol.getAddress()));
            // The address alone is the storage space's, which no call takes;
            // the variable's storage is what to rename it by.
            if (symbol.getObject() instanceof Variable variable) {
                holders.append(" (storage ").append(variable.getVariableStorage());
                if (!(variable instanceof Parameter)) holders.append(", first_use ").append(firstUseOf(function, variable));
                holders.append(")");
            }
        }
        return holders.toString();
    }

    /** The very type a place holds: its path in the program as well as its layout. */
    static boolean sameHeldType(DataType held, DataType asked) {
        return held.isEquivalent(asked) && held.getPathName().equals(asked.getPathName());
    }

    private static boolean sameType(DataType a, DataType b) {
        return a.isEquivalent(b) || stripTypedef(a).isEquivalent(stripTypedef(b));
    }

    private static DataType stripTypedef(DataType type) {
        return type instanceof TypeDef def ? def.getBaseDataType() : type;
    }

    // MARK: - What the decompiler can and cannot keep

    /** An operation that joins values rather than makes one. */
    private static boolean joins(PcodeOp def) {
        return def.getOpcode() == PcodeOp.MULTIEQUAL || def.getOpcode() == PcodeOp.INDIRECT;
    }

    /** Whether the decompiled C says it could not use the type recorded for `name`. */
    private static boolean typeWarning(DecompileResults results, String name) {
        var c = results == null ? null : results.getDecompiledFunction();
        return c != null && Pattern.compile(
            "Unable to use type for symbol " + Pattern.quote(name) + "(?![A-Za-z0-9_])").matcher(c.getC()).find();
    }

    /**
     * Why a local the decompiler shows cannot be named, or null when it can
     * (issue 29280951). A temporary the decompiler maps only after its types
     * are settled — a value merged from several definitions, say — gets the
     * hash 0 and no variable: a name has no varnode to be keyed by, cannot be
     * found again by the next decompile, and Ghidra's rename dies on it.
     */
    static String unnameableReason(HighSymbol symbol) {
        if (symbol == null || symbol.getHighVariable() != null) return null;
        VariableStorage storage = symbol.getStorage();
        if (storage == null || !(storage.isHashStorage() || storage.isUniqueStorage())) return null;
        Address first = symbol.getPCAddress();
        return "the decompiler gives this local no storage it can keep (" + storage
            + ", a temporary with no variable behind it), so a name cannot stick to it — say what it is in an eol"
            + " comment" + (first == null ? "" : " at " + Owner.hex(first)) + ", or type or name the value it is computed from";
    }

    /**
     * Where a value whose own type the decompiler refuses comes from, said as
     * what to type instead (issue c223d7e0). The warning is the decompiler's
     * late mapping of a hash symbol: the temporary it names only exists after
     * the types are settled, so a type on its hash can never take, and the
     * type has to sit on the value that defines it.
     */
    static String typeSourceHint(HighSymbol symbol, String name) {
        String fallback = "type the value it comes from, or say in a comment what it is";
        if (symbol == null) return fallback;
        HighVariable variable = symbol.getHighVariable();
        Varnode rep = variable == null ? null : variable.getRepresentative();
        PcodeOp def = rep == null ? null : rep.getDef();
        if (def == null) return fallback;
        String at = def.getSeqnum() == null ? "" : " at " + Owner.hex(def.getSeqnum().getTarget());
        String prefix = "the decompiler only finds " + name + " after its types are settled, so a type on it cannot take. ";
        switch (def.getOpcode()) {
            case PcodeOp.CALL: {
                Varnode target = def.getInput(0);
                String callee = target == null ? "the callee" : Owner.hex(target.getAddress());
                return prefix + "It is the return value of the call" + at + " to " + callee
                    + ": type that function's return instead";
            }
            case PcodeOp.CALLIND:
                return prefix + "It is the return value of the indirect call" + at
                    + ": type the return of the function pointer called there instead";
            case PcodeOp.LOAD:
                return prefix + "It is read from memory" + at
                    + ": type the pointer it is read through (or the field it is read from) instead";
            case PcodeOp.COPY:
            case PcodeOp.CAST:
            case PcodeOp.INT_ZEXT:
            case PcodeOp.INT_SEXT:
            case PcodeOp.SUBPIECE: {
                HighVariable source = def.getInput(0) == null ? null : def.getInput(0).getHigh();
                String from = source == null || source.getName() == null ? "its source" : source.getName();
                return prefix + "It is " + def.getMnemonic() + " of " + from + at + ": type " + from + " instead";
            }
            default:
                return prefix + "It is computed" + at + " (" + def.getMnemonic()
                    + "), with no variable or call of its own to type: say in a comment what it is";
        }
    }

    /**
     * How many symbols other than `name` the decompiled function holds on
     * `storage` with the first use `firstUse` and a name of the decompiler's
     * own — the temporaries a rename there is meant to take one from.
     */
    private static int unnamedAt(HighFunction high, String storage, Address firstUse, String name) {
        int count = 0;
        for (Iterator<HighSymbol> scan = high.getLocalSymbolMap().getSymbols(); scan.hasNext(); ) {
            HighSymbol symbol = scan.next();
            if (symbol.isParameter() || symbol.getName().equals(name)) continue;
            if (!symbol.getStorage().toString().equals(storage)) continue;
            boolean there = firstUse == null ? symbol.getPCAddress() == null : firstUse.equals(symbol.getPCAddress());
            // A temporary holding several values is there at each of their starts.
            if (!there && firstUse != null) there = tempPieces(high, symbol).containsKey(firstUse);
            if (!there) continue;
            if (!symbol.isNameLocked()) count++;
        }
        return count;
    }

    /**
     * The values one unnamed decompiler temporary holds, by the address each
     * is written at, when it holds more than one. The decompiler gives such a
     * temporary no hash of its own (`HASH:00000000:1`) and one symbol over
     * values it merged — each read of a port in a read-modify-write — and
     * naming the symbol names one of them. Each value's address is where its
     * own hash places it, which is where it is written: it stays the same as
     * the others are named, so it tells one value from the next across a
     * batch. A value with no hash of its own is left out. Empty for anything
     * else.
     */
    static TreeMap<Address, Varnode> tempPieces(
            HighFunction high, HighSymbol symbol) {
        TreeMap<Address, Varnode> pieces = tempWebs(high, symbol).starts();
        if (pieces.size() < 2) pieces.clear();
        return pieces;
    }

    /**
     * A temporary's values, by web: `starts` holds each web's first value by its
     * address, `startOf` maps every value's address to its web's start.
     */
    record Webs(TreeMap<Address, Varnode> starts, Map<Address, Address> startOf) {
        /** The start of the web holding the value written at `at`, or null. */
        Address startAt(String at) {
            for (Map.Entry<Address, Address> each : startOf.entrySet()) {
                if (Owner.hex(each.getKey()).equalsIgnoreCase(at)) return each.getValue();
            }
            return null;
        }
    }

    private static Webs tempWebs(HighFunction high, HighSymbol symbol) {
        TreeMap<Address, Varnode> pieces = new TreeMap<>();
        Map<Address, Address> startOf = new HashMap<>();
        Webs webs = new Webs(pieces, startOf);
        if (high == null || symbol.isParameter() || symbol.isNameLocked()) return webs;
        VariableStorage storage = symbol.getStorage();
        if (!storage.isHashStorage() || storage.getFirstVarnode().getOffset() != 0) return webs;
        return valueWebs(high, symbol.getHighVariable());
    }

    /**
     * The webs of one decompiler variable's values, as `tempWebs` tells them,
     * for any variable: values in different webs of one variable are there
     * only because the decompiler merges unrelated temporaries of one type
     * whose lives do not overlap (its merge by data type, issue d132224e).
     * Such a merge is not required, and the decompiler does not weigh names
     * in it: a value named on its own hash stays apart only with its type
     * locked; named alone, it takes in every value of its type it may, and a
     * second name on one of them loses to the first.
     */
    static Webs valueWebs(HighFunction high, HighVariable variable) {
        TreeMap<Address, Varnode> pieces = new TreeMap<>();
        Map<Address, Address> startOf = new HashMap<>();
        Webs webs = new Webs(pieces, startOf);
        if (variable == null || variable.getInstances() == null) return webs;
        // Values that meet at a join (a MULTIEQUAL or INDIRECT whose result
        // is the same variable) are one variable in the C — `x = A;` on one
        // path, `x = B;` on the other, then a read of x — and the decompiler
        // puts them back together however they are named (issue 1df1ef78).
        // Such a web is one piece, listed at its first value.
        Varnode[] values = variable.getInstances();
        Map<Varnode, Integer> index = new IdentityHashMap<>();
        for (int i = 0; i < values.length; i++) index.put(values[i], i);
        int[] web = new int[values.length];
        for (int i = 0; i < web.length; i++) web[i] = i;
        IntUnaryOperator root = i -> { while (web[i] != i) i = web[i]; return i; };
        for (int i = 0; i < values.length; i++) {
            PcodeOp def = values[i].getDef();
            if (def == null || !joins(def)) continue;
            for (Varnode input : def.getInputs()) {
                Integer j = index.get(input);
                if (j != null) web[root.applyAsInt(j)] = root.applyAsInt(i);
            }
        }
        Map<Integer, Address> webStart = new HashMap<>();
        Map<Address, Integer> valueWeb = new HashMap<>();
        for (int i = 0; i < values.length; i++) {
            Varnode value = values[i];
            PcodeOp def = value.getDef();
            if (def == null || joins(def)) continue;
            DynamicHash hash = new DynamicHash(value, high);
            if (hash.getHash() == 0 || hash.getAddress() == null) continue;
            int w = root.applyAsInt(i);
            valueWeb.put(hash.getAddress(), w);
            Address held = webStart.get(w);
            if (held != null && held.compareTo(hash.getAddress()) <= 0) continue;
            if (held != null) pieces.remove(held);
            webStart.put(w, hash.getAddress());
            pieces.put(hash.getAddress(), value);
        }
        for (Map.Entry<Address, Integer> each : valueWeb.entrySet()) {
            startOf.put(each.getKey(), webStart.get(each.getValue()));
        }
        return webs;
    }

    /**
     * The local symbol whose variable holds a value written at `at` (by its own
     * hash's address). One instruction can write several: SIDT writes the
     * descriptor on the stack and the base the code goes on with, so the symbol
     * on the storage asked for comes first, and a slot is never meant by a value
     * that is only a part of it (issue 89b84dd1).
     */
    private static HighSymbol valueHolder(HighFunction high, String storage, String at) {
        HighSymbol other = null;
        for (Iterator<HighSymbol> scan = high.getLocalSymbolMap().getSymbols(); scan.hasNext(); ) {
            HighSymbol symbol = scan.next();
            if (symbol.isParameter() || symbol.getHighVariable() == null) continue;
            if (symbol.getHighVariable().getInstances() == null) continue;
            for (Varnode value : symbol.getHighVariable().getInstances()) {
                if (value.getDef() == null) continue;
                DynamicHash hash = new DynamicHash(value, high);
                if (hash.getAddress() != null && Owner.hex(hash.getAddress()).equalsIgnoreCase(at)) {
                    VariableStorage held = symbol.getStorage();
                    if (held.toString().equals(storage)) return symbol;
                    if (other == null && (!held.isStackStorage() || value.getSize() == held.size())) other = symbol;
                }
            }
        }
        return other;
    }
}
