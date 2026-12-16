import com.google.gson.JsonArray;
import com.google.gson.JsonElement;
import com.google.gson.JsonObject;
import ghidra.app.cmd.function.ApplyFunctionSignatureCmd;
import ghidra.app.cmd.function.FunctionRenameOption;
import ghidra.app.util.cparser.C.CParserUtils;
import ghidra.program.model.address.Address;
import ghidra.program.model.data.DataType;
import ghidra.program.model.data.DataTypeConflictHandler;
import ghidra.program.model.data.FunctionDefinition;
import ghidra.program.model.data.FunctionDefinitionDataType;
import ghidra.program.model.data.ParameterDefinition;
import ghidra.program.model.data.VoidDataType;
import ghidra.program.model.lang.PrototypeModel;
import ghidra.program.model.listing.Function;
import ghidra.program.model.listing.Parameter;
import ghidra.program.model.listing.ParameterImpl;
import ghidra.program.model.listing.Program;
import ghidra.program.model.listing.ReturnParameterImpl;
import ghidra.program.model.listing.Variable;
import ghidra.program.model.listing.VariableStorage;
import ghidra.program.model.pcode.Varnode;
import ghidra.program.model.symbol.SourceType;
import ghidra.util.task.TaskMonitor;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.Collections;
import java.util.HashSet;
import java.util.List;
import java.util.Set;
import java.util.TreeSet;
import java.util.regex.Matcher;
import java.util.regex.Pattern;

/**
 * A function's prototype, and the only code that writes one
 * (`Design/TOOL_CONTRACTS.md` §15). What a call says is set, what it does not
 * say stays, and every parameter and the result get their places from one of
 * three sources, in this order: the call, the places given by hand before, the
 * rule of the module's compiler. The prototype is then read back. Every change
 * is made in the caller's transaction, so a refusal leaves the function as it was.
 */
final class Signatures {
    /** The call's field that names a thunk's target, for the states of registry links (§2.3, F7). */
    static final String THUNK_TARGET = "thunk_target";

    private final Owner owner;
    private final Program program;
    private final Variables variables;

    Signatures(Owner owner, Program program, Variables variables) {
        this.owner = owner;
        this.program = program;
        this.variables = variables;
    }

    // MARK: - The write

    /** A signature as it was parsed, with what its text says beside the prototype. */
    private record Parsed(FunctionDefinitionDataType definition, String name, String convention, boolean noReturn) {}

    /** Where the parameters and the result are; for a rule with no answer, what it stopped at. */
    private record Places(List<VariableStorage> parameters, VariableStorage result, String stops, String resultStops) {}

    /** A thunk has no prototype of its own: the one signed is its target's (S7). */
    static Function signed(Function function) {
        return function.isThunk() ? function.getThunkedFunction(true) : function;
    }

    JsonObject write(JsonObject body) throws Exception {
        Function addressed = owner.functionAt(Owner.required(body, "address"));
        Function function = signed(addressed);
        JsonObject before = prototype(addressed);
        Parsed parsed = parse(Owner.required(body, "signature"));
        JsonObject answer = owner.identity();
        answer.addProperty("entry", Owner.hex(addressed.getEntryPoint()));
        if (function != addressed) {
            JsonObject target = new JsonObject();
            target.addProperty("entry", Owner.hex(function.getEntryPoint()));
            target.addProperty("name", function.getName());
            answer.add("thunk_of", target);
        }
        if (stands(addressed, function, parsed, body)) {
            answer.addProperty("unchanged", true);
        } else {
            boolean decompiled = decompiles(function);
            List<Variables.Held> locals = variables.held(function);
            set(addressed, function, parsed, body, null, answer);
            owner.forget(function);
            try {
                if (decompiled && !decompiles(function)) {
                    throw new Owner.Failure(409, "not_kept", "with this signature " + function.getName()
                        + " no longer decompiles. Nothing was changed");
                }
                reportLocals(function, locals, answer);
            } catch (Owner.Failure refused) {
                owner.forget(function);
                throw refused;
            }
            if (!addressed.getName().equals(string(before, "name"))) {
                JsonObject renaming = new JsonObject();
                renaming.addProperty("reason", "named in its signature (was " + string(before, "name") + ")");
                if (body.has("by")) renaming.add("by", body.get("by"));
                owner.why(addressed.getEntryPoint(), renaming);
            }
        }
        // Why the signature is what it is has a place of its own: the name's
        // reason says where the name came from, and a signature is not that.
        owner.changeReason(Harvest.SIGNATURE_REASON, function.getEntryPoint(), body);
        answer.add("before", before);
        JsonObject after = prototype(addressed);
        answer.add("after", after);
        if (after.equals(before)) answer.addProperty("unchanged", true);
        String disagrees = disagreement(function);
        if (disagrees != null) answer.addProperty("convention_disagrees", disagrees);
        if (function.hasNoReturn()) {
            JsonArray runOn = callersRunningOn(function);
            if (runOn.size() > 0) {
                answer.add("callers_running_on", runOn);
                answer.addProperty("callers_note", "these callers' bodies still hold the instruction after the call: "
                    + "their C stops at it, but the body ends there only after `ghidra_flow_override` or a body fix");
            }
        }
        return answer;
    }

    /** A registry entry's prototype, whole: what the function had gives way to it. */
    void apply(Function addressed, JsonObject entry, JsonObject why) throws Exception {
        Function function = signed(addressed);
        JsonObject body = why.deepCopy();
        JsonArray storage = new JsonArray();
        if (entry.has("params")) {
            for (JsonElement each : entry.getAsJsonArray("params")) storage.add(each.getAsJsonObject().get("storage"));
        }
        body.add("storage", storage);
        // An entry whose function analysis left at `unknown` says nothing about
        // the convention, and writing that here would put the decompiler's warning there.
        String convention = Owner.string(entry, "calling_convention", null);
        set(addressed, function, parse(Owner.required(entry, "signature")), body,
            convention == null ? Function.UNKNOWN_CALLING_CONVENTION_STRING : convention, new JsonObject());
        owner.changeReason(Harvest.SIGNATURE_REASON, function.getEntryPoint(), body);
        owner.forget(function);
    }

    /**
     * The one order of a write: names in the way, the prototype with the
     * convention's places, the places, the convention, the registers kept, the
     * flag, the stack it takes off, and what came of it read back. `whole` is
     * the convention of a registry entry that replaces the prototype, null for
     * a call, which keeps what it does not say.
     */
    private void set(Function addressed, Function function, Parsed parsed, JsonObject body, String whole,
                     JsonObject answer) throws Exception {
        FunctionDefinitionDataType definition = parsed.definition();
        for (ParameterDefinition asked : definition.getArguments()) {
            for (Variable local : function.getLocalVariables()) {
                if (!local.getName().equals(asked.getName())) continue;
                throw new Owner.Failure(409, "name_taken", "the parameter name " + asked.getName()
                    + " is held by a local of this function (" + local.getVariableStorage()
                    + "): rename that local first, or name the parameter otherwise");
            }
        }
        // What the call does not say, taken before anything is written.
        Places held = current(function);
        int[] sizes = sizes(function);
        boolean[] byHand = whole != null ? new boolean[2] : byHand(function, held);
        JsonArray kept = wantedRegisters(function, body, whole);
        boolean resets = byHand[0] && !body.has("storage") && !sameParameters(sizes, definition);
        // Places that go take the convention that stood for them along: the
        // function's own returns say which is right (S4).
        if (resets && parsed.convention() == null && !function.getCallingConventionName().contains(KEEPS)) {
            function.setCallingConvention(Function.UNKNOWN_CALLING_CONVENTION_STRING);
        }

        ApplyFunctionSignatureCmd command = new ApplyFunctionSignatureCmd(addressed.getEntryPoint(), definition,
            SourceType.USER_DEFINED, false, false, DataTypeConflictHandler.DEFAULT_HANDLER, FunctionRenameOption.NO_CHANGE);
        if (!command.applyTo(program)) throw new Owner.Failure(400, "invalid", command.getStatusMsg());
        if (!addressed.getName().equals(parsed.name())
            || addressed.getSymbol().getSource() == SourceType.DEFAULT) {
            try {
                addressed.setName(parsed.name(), SourceType.USER_DEFINED);
            } catch (Exception error) {
                throw new Owner.Failure(409, "name_taken", error.getMessage());
            }
        }
        if (whole != null && !Function.UNKNOWN_CALLING_CONVENTION_STRING.equals(whole)) {
            String root = root(whole);
            if (!Function.DEFAULT_CALLING_CONVENTION_STRING.equals(root)
                && program.getCompilerSpec().getCallingConvention(root) == null) {
                throw new Owner.Failure(400, "the convention " + whole + " is made from " + root
                    + ", which this program's language has not got");
            }
            function.setCallingConvention(root);
        }

        Places places = places(function, body, held, sizes, byHand, answer);
        Places given = current(function);
        if (!places.parameters().equals(given.parameters()) || !places.result().equals(given.result())) {
            String wanted = parsed.convention();
            put(function, places);
            if (wanted != null && !wanted.equals(function.getCallingConventionName())) {
                answer.addProperty("convention_dropped", wanted + " does not give these places: the function has the default one, "
                    + "and the C prints none against them");
            }
        }
        String unsettled = settleConvention(function);
        if (unsettled != null) answer.addProperty("convention_stays_unknown", unsettled);
        if (kept != null) keepRegisters(function, kept);
        // Before the purge is settled: a function that never returns purges nothing.
        Boolean noReturn = body.has("no_return") ? Boolean.valueOf(body.get("no_return").getAsBoolean())
            : parsed.noReturn() ? Boolean.TRUE : null;
        if (noReturn != null && function.hasNoReturn() != noReturn) function.setNoReturn(noReturn);
        settlePurge(function);
        check(addressed, function, parsed, places, kept, noReturn);
    }

    // MARK: - The text

    private Parsed parse(String said) throws Exception {
        // A function that never returns says so in C (`__noreturn`,
        // `_Noreturn`, `noreturn`, `__attribute__((noreturn))`), or with
        // `no_return`; Ghidra's parser takes none of the spellings, and the
        // flag is the function's, not its prototype's.
        boolean noReturn = NO_RETURN.matcher(said).find();
        String written = NO_RETURN.matcher(said).replaceAll(" ").trim();
        String text = owner.memories.read(Owner.edk2(written));
        // Ghidra's signature parser misreads the pointers of the return type
        // when the function's name is already a symbol of the program (`T *`
        // came back as `T`, or as `T **`). The text is parsed under a name
        // nothing has, and the real one is set afterwards.
        Matcher named = Pattern.compile("([A-Za-z_][A-Za-z0-9_]*)\\s*\\(").matcher(text);
        if (!named.find()) throw new Owner.Failure(400, "invalid", "the signature names no function");
        String name = named.group(1);
        String parsed = text.substring(0, named.start(1)) + " __byteripper_signature" + text.substring(named.end(1));
        owner.importTypes(parsed);
        FunctionDefinitionDataType definition;
        try {
            definition = CParserUtils.parseSignature((ghidra.app.services.DataTypeManagerService) null,
                                                     program, parsed, false);
        } catch (Exception error) {
            throw new Owner.Failure(400, "invalid", "the signature does not parse: "
                + owner.parseRefusal(error.getMessage(), parsed));
        }
        if (definition == null) throw new Owner.Failure(400, "invalid", "the signature does not parse");
        definition.setName(name);
        nameFunctionPointerParameters(definition, name);
        // EDK2 defines EFIAPI as `__cdecl` on IA32 (ProcessorBind.h): the
        // caller takes the arguments off the stack. Erased as a macro, it left
        // the function with whatever convention analysis guessed — `__stdcall`
        // for SetJump, which ends in `JMP ECX` (issue 4d07e597).
        if (written.matches("(?s).*\\bEFIAPI\\b.*") && program.getDefaultPointerSize() == 4
                && program.getCompilerSpec().getCallingConvention("__cdecl") != null
                && !text.matches("(?s).*\\b__(cdecl|stdcall|fastcall|thiscall|vectorcall)\\b.*")) {
            definition.setCallingConvention("__cdecl");
        }
        String convention = definition.getCallingConventionName();
        if (program.getCompilerSpec().getCallingConvention(convention) == null) convention = null;
        return new Parsed(definition, name, convention, noReturn);
    }

    /**
     * An inline function-pointer parameter, `BOOLEAN (**Table)(void)`, comes
     * out of Ghidra's parser as a function type named after the parameter —
     * `Table * * Table`, and a program type `/functions/Table` that collides
     * with any other `Table` (issue 25962cd2). Its function type is named
     * after the function and the parameter instead, as a structure's member is
     * after the structure and the field.
     */
    private void nameFunctionPointerParameters(FunctionDefinitionDataType signature, String function) {
        ParameterDefinition[] parameters = signature.getArguments();
        boolean changed = false;
        for (ParameterDefinition parameter : parameters) {
            int depth = 0;
            DataType inner = parameter.getDataType();
            while (inner instanceof ghidra.program.model.data.Pointer pointer && pointer.getDataType() != null) {
                inner = pointer.getDataType();
                depth++;
            }
            if (depth == 0 || !(inner instanceof FunctionDefinition definition)
                || parameter.getName() == null || !definition.getName().equals(parameter.getName())) continue;
            DataType copy = definition.copy(program.getDataTypeManager());
            try {
                copy.setName(function + "_" + parameter.getName());
            } catch (Exception error) {
                continue;
            }
            DataType wrapped = program.getDataTypeManager().resolve(copy, DataTypeConflictHandler.REPLACE_HANDLER);
            for (int level = 0; level < depth; level++) {
                wrapped = new ghidra.program.model.data.PointerDataType(wrapped, program.getDataTypeManager());
            }
            parameter.setDataType(wrapped);
            changed = true;
        }
        if (changed) signature.setArguments(parameters);
    }

    // MARK: - What stands

    /** Whether the function has every part the call says already, so that nothing is written. */
    private boolean stands(Function addressed, Function function, Parsed parsed, JsonObject body) throws Exception {
        if (!addressed.getName().equals(parsed.name()) || addressed.getSymbol().getSource() == SourceType.DEFAULT
            || function.getSignatureSource() != SourceType.USER_DEFINED) return false;
        FunctionDefinitionDataType definition = parsed.definition();
        ParameterDefinition[] asked = definition.getArguments();
        Parameter[] here = function.getParameters();
        if (asked.length != here.length || definition.hasVarArgs() != function.hasVarArgs()
            || !Variables.sameHeldType(function.getReturnType(), definition.getReturnType())) return false;
        for (int at = 0; at < asked.length; at++) {
            if (!here[at].getName().equals(asked[at].getName())
                || !Variables.sameHeldType(here[at].getDataType(), asked[at].getDataType())) return false;
        }
        String convention = function.getCallingConventionName();
        if (Function.UNKNOWN_CALLING_CONVENTION_STRING.equals(convention)) return false;
        if (parsed.convention() != null && !parsed.convention().equals(root(convention))) return false;
        if (parsed.noReturn() && !body.has("no_return") && !function.hasNoReturn()) return false;
        if (body.has("no_return") && body.get("no_return").getAsBoolean() != function.hasNoReturn()) return false;
        if (body.has("unaffected")) {
            JsonArray kept = keptRegisters(function);
            if (!registers(body.getAsJsonArray("unaffected")).equals(kept == null ? new TreeSet<>() : registers(kept))) return false;
        }
        Places held = current(function);
        Places wanted = places(function, body, held, sizes(function), byHand(function, held), new JsonObject());
        return wanted.parameters().equals(held.parameters()) && wanted.result().equals(held.result());
    }

    /** Every part of a prototype, the same fields before a write and after it (S6). */
    private JsonObject prototype(Function addressed) {
        Function function = signed(addressed);
        JsonObject parts = new JsonObject();
        parts.addProperty("name", addressed.getName());
        parts.addProperty("signature", addressed.getPrototypeString(false, false));
        parts.addProperty("return_type", function.getReturnType().getDisplayName());
        String into = owner.memories.pointsInto(function.getReturnType());
        if (into != null) parts.addProperty("return_points_into", into);
        parts.addProperty("return_storage", function.getReturn().getVariableStorage().toString());
        JsonArray parameters = new JsonArray();
        for (Parameter parameter : function.getParameters()) {
            JsonObject item = new JsonObject();
            item.addProperty("name", parameter.getName());
            item.addProperty("type", parameter.getDataType().getDisplayName());
            item.addProperty("storage", parameter.getVariableStorage().toString());
            into = owner.memories.pointsInto(parameter.getDataType());
            if (into != null) item.addProperty("points_into", into);
            parameters.add(item);
        }
        parts.add("parameters", parameters);
        parts.addProperty("calling_convention", function.getCallingConventionName());
        JsonArray kept = keptRegisters(function);
        parts.add("unaffected", kept == null ? new JsonArray() : kept);
        parts.addProperty("no_return", function.hasNoReturn());
        // Null until something settles it: analysis did not find what the function takes off.
        parts.addProperty("stack_purge", function.isStackPurgeSizeValid() ? (Integer) function.getStackPurgeSize() : null);
        return parts;
    }

    private boolean decompiles(Function function) {
        ghidra.app.decompiler.DecompileResults results = owner.decompile(function);
        return results != null && results.getHighFunction() != null;
    }

    // MARK: - Reading back

    /** S5: the prototype the program holds now is the one asked for. */
    private void check(Function addressed, Function function, Parsed parsed, Places places, JsonArray kept,
                       Boolean noReturn) throws Owner.Failure {
        List<String> lost = new ArrayList<>();
        if (!addressed.getName().equals(parsed.name())) lost.add("the name is " + addressed.getName());
        Places now = current(function);
        Parameter[] here = function.getParameters();
        List<Parameter> formal = new ArrayList<>();
        for (Parameter each : here) if (!each.isAutoParameter()) formal.add(each);
        ParameterDefinition[] asked = parsed.definition().getArguments();
        // With places of its own a function has no automatic parameter: the
        // pointer to a large result is then a plain one in front.
        int extra = formal.size() - asked.length;
        if (extra < 0) {
            lost.add("it has " + formal.size() + " parameters for " + asked.length);
        } else {
            for (int at = 0; at < asked.length; at++) {
                Parameter held = formal.get(at + extra);
                if (asked[at].getName() != null && !asked[at].getName().isEmpty()
                    && !held.getName().equals(asked[at].getName())) {
                    lost.add("the parameter " + asked[at].getName() + " is named " + held.getName());
                }
                if (!takes(held.getDataType(), asked[at].getDataType())) {
                    lost.add(held.getName() + " is " + held.getDataType().getDisplayName() + ", not "
                        + asked[at].getDataType().getDisplayName());
                }
            }
        }
        if (extra == 0 && !takes(function.getReturnType(), parsed.definition().getReturnType())) {
            lost.add("the result is " + function.getReturnType().getDisplayName());
        }
        if (!now.parameters().equals(places.parameters()) || !now.result().equals(places.result())) {
            lost.add("the places are " + now.parameters() + " and " + now.result() + ", not " + places.parameters()
                + " and " + places.result());
        }
        // A convention that does not give places of the caller's is dropped for them.
        String convention = function.getCallingConventionName();
        if (parsed.convention() != null && !parsed.convention().equals(root(convention))
            && !function.hasCustomVariableStorage()) {
            lost.add("the convention is " + convention + ", not " + parsed.convention());
        }
        if (kept != null) {
            JsonArray held = keptRegisters(function);
            if (!registers(kept).equals(held == null ? new TreeSet<>() : registers(held))) lost.add("the registers kept are " + held);
        }
        if (noReturn != null && function.hasNoReturn() != noReturn) lost.add("`no_return` did not take");
        if (!lost.isEmpty()) {
            throw new Owner.Failure(409, "not_kept", "read back, the prototype is not the one asked for: "
                + String.join("; ", lost) + ". Nothing was changed");
        }
    }

    /** Whether a parameter or a result holds the type asked for; C passes an array or a function as its pointer. */
    private static boolean takes(DataType held, DataType asked) {
        DataType base = asked instanceof ghidra.program.model.data.TypeDef def ? def.getBaseDataType() : asked;
        if (base instanceof ghidra.program.model.data.Array || base instanceof FunctionDefinition) {
            return held instanceof ghidra.program.model.data.Pointer;
        }
        return held.getName().equals(asked.getName()) || held.isEquivalent(asked);
    }

    /** The names of a review the new places took away, as `ghidra_rename_variable` lists them. */
    private void reportLocals(Function function, List<Variables.Held> before, JsonObject answer) {
        Set<String> now = new HashSet<>();
        for (Variable local : function.getLocalVariables()) now.add(local.getName());
        JsonArray removed = new JsonArray();
        for (Variables.Held each : before) {
            if (now.contains(each.name())) continue;
            boolean parameter = false;
            for (Parameter other : function.getParameters()) {
                parameter |= other.getVariableStorage().intersects(each.place());
            }
            removed.add(each.row(parameter ? "parameter" : "replaced"));
        }
        if (removed.size() > 0) answer.add("locals_removed", removed);
    }

    // MARK: - Places

    private static Places current(Function function) {
        List<VariableStorage> parameters = new ArrayList<>();
        for (Parameter parameter : function.getParameters()) parameters.add(parameter.getVariableStorage());
        return new Places(parameters, function.getReturn().getVariableStorage(), null, null);
    }

    /** The sizes of the parameters and, last, of the result. */
    private static int[] sizes(Function function) {
        Parameter[] parameters = function.getParameters();
        int[] sizes = new int[parameters.length + 1];
        for (int at = 0; at < parameters.length; at++) sizes[at] = parameters[at].getLength();
        sizes[parameters.length] = function.getReturn().getLength();
        return sizes;
    }

    private static boolean sameParameters(int[] sizes, FunctionDefinitionDataType definition) {
        ParameterDefinition[] asked = definition.getArguments();
        if (asked.length != sizes.length - 1) return false;
        for (int at = 0; at < asked.length; at++) if (asked[at].getLength() != sizes[at]) return false;
        return true;
    }

    /**
     * Whether the parameters' places, and the result's, were given by hand: they
     * are not those the rule gives this very prototype. Nothing is marked in the
     * program for it, so a project made before this is read the same.
     */
    private boolean[] byHand(Function function, Places held) {
        if (!function.hasCustomVariableStorage()) return new boolean[2];
        PrototypeModel model = function.getCallingConvention();
        if (model == null) model = program.getCompilerSpec().getDefaultCallingConvention();
        Parameter[] parameters = function.getParameters();
        DataType[] types = new DataType[parameters.length + 1];
        types[0] = function.getReturnType();
        for (int at = 0; at < parameters.length; at++) types[at + 1] = parameters[at].getDataType();
        VariableStorage[] given = model.getStorageLocations(program, types, false);
        if (given.length != types.length) return new boolean[] {true, true};
        Places ruled = ruled(function, new Places(Arrays.asList(given).subList(1, given.length), given[0], null, null));
        return new boolean[] {
            ruled.stops() != null || !ruled.parameters().equals(held.parameters()),
            ruled.resultStops() != null || !ruled.result().equals(held.result())};
    }

    /**
     * The places the compiler of this module gives a prototype the convention
     * put at `given`: on a 32-bit x86 stack nothing is aligned past 4 bytes, on
     * an 8051 the registers are Keil C51's (S2).
     */
    private Places ruled(Function function, Places given) {
        String processor = program.getLanguage().getProcessor().toString();
        try {
            if ("8051".equals(processor)) return keil(function);
            if ("x86".equals(processor) && program.getDefaultPointerSize() == 4) {
                return new Places(packed(function, given.parameters()), given.result(), null, null);
            }
        } catch (Exception error) {
            String why = String.valueOf(error.getMessage());
            return new Places(given.parameters(), given.result(), why, why);
        }
        return given;
    }

    /** The places of the prototype the function has now: the call's, those held by hand, the rule's. */
    private Places places(Function function, JsonObject body, Places held, int[] sizes, boolean[] byHand,
                          JsonObject answer) throws Exception {
        Parameter[] parameters = function.getParameters();
        Places ruled = ruled(function, current(function));
        JsonArray reset = new JsonArray();
        List<VariableStorage> where = new ArrayList<>();
        int[] now = sizes(function);
        boolean sameShape = now.length == sizes.length
            && Arrays.equals(now, 0, now.length - 1, sizes, 0, sizes.length - 1);
        if (body.has("storage")) {
            JsonArray said = body.getAsJsonArray("storage");
            if (said.size() != parameters.length) {
                List<String> names = new ArrayList<>();
                for (Parameter each : parameters) names.add(each.getName());
                throw new Owner.Failure(400, "wrong_storage", "`storage` names " + said.size() + " places for "
                    + parameters.length + " parameters of the signature: " + String.join(", ", names));
            }
            for (int at = 0; at < parameters.length; at++) {
                VariableStorage place = said(said.get(at).getAsString(), parameters[at].getLength(), parameters[at].getName());
                for (int other = 0; other < at; other++) {
                    if (!place.intersects(where.get(other))) continue;
                    throw new Owner.Failure(400, "wrong_storage", "the place of " + parameters[at].getName() + ", " + place
                        + ", is also that of " + parameters[other].getName());
                }
                where.add(place);
            }
        } else if (byHand[0] && sameShape) {
            where = held.parameters();
        } else {
            if (byHand[0]) reset.add("parameters");
            if (ruled.stops() != null) {
                throw new Owner.Failure(409, "storage_needed", ruled.stops() + ". Give `storage`, one place for every"
                    + " parameter. Nothing was changed");
            }
            where = ruled.parameters();
        }
        VariableStorage result;
        int size = function.getReturn().getLength();
        if (body.has("return_storage")) {
            result = said(body.get("return_storage").getAsString(), size, "the result");
        } else if (byHand[1] && size == sizes[sizes.length - 1]) {
            result = held.result();
        } else {
            if (byHand[1]) reset.add("result");
            if (ruled.resultStops() != null) {
                throw new Owner.Failure(409, "storage_needed", ruled.resultStops() + ". Give `return_storage`."
                    + " Nothing was changed");
            }
            result = ruled.result();
        }
        if (reset.size() > 0) answer.add("storage_reset", reset);
        return new Places(where, result, null, null);
    }

    private VariableStorage said(String text, int length, String whose) throws Exception {
        try {
            return storage(text, length);
        } catch (Owner.Failure failure) {
            throw new Owner.Failure(failure.status, "wrong_storage", "the place of " + whose + ": " + failure.getMessage());
        }
    }

    /**
     * Puts the parameters and the result where no convention gives them: a
     * linker's clone that takes its argument in EDX, or hands its result back
     * through a pointer in ECX.
     */
    private void put(Function function, Places places) throws Exception {
        List<Variable> parameters = new ArrayList<>();
        Parameter[] current = function.getParameters();
        for (int at = 0; at < current.length; at++) {
            ParameterImpl placed = new ParameterImpl(current[at].getName(), current[at].getDataType(),
                places.parameters().get(at), program, SourceType.USER_DEFINED);
            placed.setComment(current[at].getComment());
            parameters.add(placed);
        }
        ReturnParameterImpl returned = new ReturnParameterImpl(function.getReturnType(), places.result(), program);
        // A convention that does not give this storage would print in the C
        // against it; the default one prints nothing. "unknown" is no way out:
        // the decompiler writes a warning into the C for it.
        String convention = conventionGives(function.getCallingConventionName(), returned, parameters)
            ? function.getCallingConventionName() : Function.DEFAULT_CALLING_CONVENTION_STRING;
        try {
            function.updateFunction(convention, returned, parameters,
                Function.FunctionUpdateType.CUSTOM_STORAGE, true, SourceType.USER_DEFINED);
        } catch (Exception error) {
            throw new Owner.Failure(400, "wrong_storage", "the storage does not fit: " + error.getMessage());
        }
    }

    /** Whether the named convention puts this return value and these parameters where they are. */
    private boolean conventionGives(String name, ReturnParameterImpl returned,
                                    List<Variable> parameters) {
        PrototypeModel model = program.getCompilerSpec().getCallingConvention(name);
        if (model == null) return false;
        DataType[] types = new ghidra.program.model.data.DataType[parameters.size() + 1];
        types[0] = returned.getDataType();
        for (int index = 0; index < parameters.size(); index++) types[index + 1] = parameters.get(index).getDataType();
        VariableStorage[] places = model.getStorageLocations(program, types, false);
        if (places.length != types.length || !places[0].toString().equals(returned.getVariableStorage().toString())) return false;
        for (int index = 0; index < parameters.size(); index++) {
            if (!places[index + 1].toString().equals(parameters.get(index).getVariableStorage().toString())) return false;
        }
        return true;
    }

    /**
     * Each parameter's place with the holes a 32-bit convention left before a
     * 64-bit value closed, what follows it moving along: left as it is, the
     * value reads one slot too high and the C prints `Address._4_4_`.
     */
    private List<VariableStorage> packed(Function function, List<VariableStorage> given) throws Exception {
        List<VariableStorage> places = new ArrayList<>();
        Parameter[] parameters = function.getParameters();
        long free = -1;
        for (int at = 0; at < given.size(); at++) {
            VariableStorage storage = given.get(at);
            if (!storage.isStackStorage()) {
                places.add(storage);
                continue;
            }
            long offset = storage.getStackOffset();
            long place = free >= 0 && offset > free ? free : offset;
            int size = parameters[at].getLength();
            places.add(place == offset ? storage : new VariableStorage(program, (int) place, size));
            free = (place + Math.max(size, 4) + 3) & ~3L;
        }
        return places;
    }

    /** Keil C51's registers by parameter position: one byte, two, a generic pointer's three, four. */
    private static final String[][] KEIL_PARAMETERS = {
        {"R7", "R6R7", "R1R2R3", "R4R5R6R7"},
        {"R5", "R4R5", "R1R2R3", "R4R5R6R7"},
        {"R3", "R2R3", "R1R2R3", null},
    };

    /**
     * Where Keil C51 passes a function's parameters and its result: the first
     * three parameters in registers by position and size — a byte in R7, R5,
     * R3; two bytes in R6:R7, R4:R5, R2:R3; a generic pointer in R1–R3; four
     * bytes in R4–R7 — the result in R7, R6:R7, R1–R3 or R4–R7. What Keil
     * passes in memory (a fourth parameter, one whose registers an earlier one
     * took, a size with no registers, varargs) is in a segment of the
     * function's own, which only its code names.
     */
    private Places keil(Function function) throws Exception {
        Parameter[] parameters = function.getParameters();
        List<VariableStorage> places = new ArrayList<>();
        Set<String> taken = new HashSet<>();
        String stops = function.hasVarArgs() ? "Keil passes a variadic function's parameters in memory" : null;
        for (int index = 0; index < parameters.length && stops == null; index++) {
            int size = parameters[index].getLength();
            int column = size >= 1 && size <= 4 ? size - 1 : -1;
            String register = index < KEIL_PARAMETERS.length && column >= 0 ? KEIL_PARAMETERS[index][column] : null;
            String why = index >= KEIL_PARAMETERS.length ? "it is past the third"
                : column < 0 ? "Keil has no registers for " + size + " bytes"
                : register == null ? "a third value of four bytes" : null;
            if (why == null) {
                for (String part : register.substring(1).split("R")) {
                    if (!taken.add("R" + part)) why = "an earlier parameter holds R" + part;
                }
            }
            if (why != null) {
                stops = "Keil C51 passes " + parameters[index].getName() + " in memory (" + why
                    + "): in the function's own segment of XDATA or DATA, which its code shows";
            } else {
                places.add(storage(register + ":" + size, size));
            }
        }
        int size = function.getReturn().getLength();
        DataType returned = function.getReturnType();
        String result = returned == null || returned instanceof VoidDataType || size == 0 ? "void"
            : size == 1 ? "R7:1" : size == 2 ? "R6R7:2" : size == 3 ? "R1R2R3:3" : size == 4 ? "R4R5R6R7:4" : null;
        return new Places(places, result == null ? null : storage(result, size), stops,
            result == null ? "Keil C51 returns " + size + " bytes in memory" : null);
    }

    /**
     * `EDX:4`, `Stack[0x4]:4`, `EDX:4,EAX:4` (high part first), or `void`.
     * Where a program has data memory apart from its code — the XDATA and
     * IDATA of an 8051 — also a place there, which Keil passes a fourth
     * parameter in: `0xF00787:1`, or `EXTMEM:0787:1` as Ghidra writes it.
     */
    VariableStorage storage(String text, int length) throws Exception {
        text = text.trim();
        if (text.isEmpty() || text.equalsIgnoreCase("void")) return VariableStorage.VOID_STORAGE;
        List<Varnode> pieces = new ArrayList<>();
        int total = 0;
        for (String piece : text.split(",")) {
            piece = piece.trim();
            Matcher stack = Pattern
                .compile("(?i)stack\\[(-?)(0x[0-9a-f]+|\\d+)\\](?::(\\d+))?").matcher(piece);
            if (stack.matches()) {
                long offset = Long.decode(stack.group(2));
                if (!stack.group(1).isEmpty()) offset = -offset;
                int size = stack.group(3) != null ? Integer.parseInt(stack.group(3)) : length;
                pieces.add(new Varnode(
                    program.getAddressFactory().getStackSpace().getAddress(offset), size));
                total += size;
                continue;
            }
            Address memory = dataPlace(piece);
            if (memory != null) {
                int size = Integer.parseInt(piece.substring(piece.lastIndexOf(':') + 1));
                pieces.add(new Varnode(memory, size));
                total += size;
                continue;
            }
            String[] parts = piece.split(":");
            ghidra.program.model.lang.Register register = program.getRegister(parts[0].trim());
            if (register == null) {
                throw new Owner.Failure(400, "no register or stack place " + piece + ("8051".equals(program.getLanguage().getProcessor().toString())
                    ? "; a place in XDATA or IDATA is its address and size, as 0xF00787:1 or EXTMEM:0787:1" : ""));
            }
            int size = parts.length > 1 ? Integer.parseInt(parts[1].trim()) : register.getMinimumByteSize();
            pieces.add(new Varnode(register.getAddress(), size));
            total += size;
        }
        if (length > 0 && total != length) {
            throw new Owner.Failure(400, text + " holds " + total + " bytes for a value of " + length);
        }
        return new VariableStorage(program,
            pieces.toArray(new Varnode[0]));
    }

    /** The data memory a storage piece names with its size, nil for any other piece. */
    private Address dataPlace(String piece) throws Owner.Failure {
        Matcher place = Pattern
            .compile("(?i)(?:([a-z]+):)?(0x)?([0-9a-f]+):\\d+").matcher(piece);
        if (!place.matches() || (place.group(1) == null) == (place.group(2) == null)) return null;
        Address at;
        if (place.group(1) == null) {
            at = owner.address("0x" + place.group(3));
        } else {
            ghidra.program.model.address.AddressSpace space = program.getAddressFactory().getAddressSpace(place.group(1));
            if (space == null) return null;
            try {
                at = space.getAddress(Long.parseUnsignedLong(place.group(3), 16));
            } catch (Exception error) {
                throw new Owner.Failure(400, piece + " is outside " + space.getName());
            }
        }
        if (!at.isMemoryAddress() || at.getAddressSpace().equals(program.getAddressFactory().getDefaultAddressSpace())) {
            throw new Owner.Failure(400, piece + " is in the code's memory: a parameter's place is a register, the stack or data memory");
        }
        return at;
    }

    // MARK: - The convention

    /**
     * A signature someone wrote, on a function analysis left at `unknown`: the
     * decompiler would put a warning in its C for as long as it stays so. A
     * convention is taken only if it leaves every place where it was and takes
     * off the stack what the function's own RET does. On IA32 `__cdecl` comes
     * first, as EFIAPI is `__cdecl` there (ProcessorBind.h); `default` is the
     * windows spec's `__stdcall`, which would have a plain RET purge its
     * arguments, and every direct caller's C read the stack wrong after the call.
     * Answers why not, or null.
     */
    private String settleConvention(Function function) throws Exception {
        if (!Function.UNKNOWN_CALLING_CONVENTION_STRING.equals(function.getCallingConventionName())) return null;
        ghidra.program.model.lang.CompilerSpec spec = program.getCompilerSpec();
        List<String> candidates = new ArrayList<>();
        if (program.getDefaultPointerSize() == 4 && spec.getCallingConvention("__cdecl") != null) candidates.add("__cdecl");
        candidates.add(Function.DEFAULT_CALLING_CONVENTION_STRING);
        Integer pops = purgeOfReturns(function);
        String before = placesOf(function);
        List<String> why = new ArrayList<>();
        for (String name : candidates) {
            PrototypeModel model = name.equals(Function.DEFAULT_CALLING_CONVENTION_STRING)
                ? spec.getDefaultCallingConvention() : spec.getCallingConvention(name);
            if (model == null) continue;
            int extrapop = model.getExtrapop();
            if (pops != null && extrapop != PrototypeModel.UNKNOWN_EXTRAPOP
                && extrapop - model.getStackshift() != pops) {
                why.add(model.getName() + " would take " + (extrapop - model.getStackshift())
                        + " bytes off the stack, and the function's RET takes " + pops);
                continue;
            }
            function.setCallingConvention(name);
            String after = placesOf(function);
            if (before.equals(after)) return null;
            function.setCallingConvention(Function.UNKNOWN_CALLING_CONVENTION_STRING);
            why.add(model.getName() + " would move it: " + before + " to " + after);
        }
        return why.isEmpty() ? "no convention of this language fits it" : String.join("; ", why);
    }

    /** S4 for a convention that is not `unknown`: why it does not agree with the function's returns, or null. */
    private static String disagreement(Function function) {
        PrototypeModel model = function.getCallingConvention();
        Integer pops = purgeOfReturns(function);
        if (model == null || pops == null || model.getExtrapop() == PrototypeModel.UNKNOWN_EXTRAPOP) return null;
        int takes = model.getExtrapop() - model.getStackshift();
        return takes == pops ? null : model.getName() + " takes " + takes + " bytes off the stack, and the function's RET takes " + pops;
    }

    /**
     * Functions a signature was written on before a signature settled the
     * convention, still at `unknown` with their storage locked: each prints
     * "WARNING: Unknown calling convention -- yet parameter storage is locked" in
     * its C. A publish settles them the way a signature written now does, and
     * leaves one no convention fits as it is. A function that reads as a
     * registry entry is left too: its signature is the entry's, which only a
     * proposal changes. Inside a transaction; answers whether any changed.
     */
    boolean settleUnknownConventions() {
        int settled = 0;
        for (Function function : program.getFunctionManager().getFunctions(true)) {
            if (function.isThunk() || function.isExternal()
                || function.getSignatureSource() == SourceType.DEFAULT
                || !Function.UNKNOWN_CALLING_CONVENTION_STRING.equals(function.getCallingConventionName())
                || owner.libraryMark(function) != null) continue;
            try {
                if (settleConvention(function) == null) {
                    settlePurge(function);
                    owner.forget(function);
                    settled++;
                }
            } catch (Exception error) {
                System.err.println("OWNER CONVENTION " + Owner.hex(function.getEntryPoint()) + ": " + error);
            }
        }
        if (settled > 0) System.out.println("OWNER CONVENTIONS settled " + settled);
        return settled > 0;
    }

    /**
     * The bytes a function takes off the stack as it returns are kept apart
     * from its convention, as analysis read them, and every caller's C is
     * built from them. A convention whose model fixes them — `__cdecl` takes
     * none — sets them; one that leaves them to the function (`__stdcall`)
     * keeps what analysis found. Answers the size before, or null if unchanged.
     */
    private static Integer settlePurge(Function function) throws Exception {
        PrototypeModel model = function.getCallingConvention();
        int purge;
        if (model != null && model.getExtrapop() != PrototypeModel.UNKNOWN_EXTRAPOP) {
            purge = model.getExtrapop() - model.getStackshift();
        } else {
            // A convention that leaves it to the function, or none — the
            // default one a signature with its own storage takes: the RET
            // says it (issue 4f6bb983). Left alone, a function made by hand
            // keeps an unknown purge, and Ghidra counts every parameter in,
            // the register ones too.
            Integer returns = purgeOfReturns(function);
            if (returns == null) return null;
            purge = returns;
        }
        int before = function.getStackPurgeSize();
        if (before == purge) return null;
        function.setStackPurgeSize(purge);
        return before;
    }

    /**
     * What every RET of the function takes off the stack: 0 for a plain RET,
     * n for RET n. Null when the body has none, or when they disagree.
     */
    static Integer purgeOfReturns(Function function) {
        Integer found = null;
        ghidra.program.model.listing.InstructionIterator instructions =
            function.getProgram().getListing().getInstructions(function.getBody(), true);
        while (instructions.hasNext()) {
            ghidra.program.model.listing.Instruction instruction = instructions.next();
            String mnemonic = instruction.getMnemonicString().toUpperCase(java.util.Locale.ROOT);
            if (!mnemonic.equals("RET") && !mnemonic.equals("RETN")) continue;
            int popped = 0;
            if (instruction.getNumOperands() > 0) {
                ghidra.program.model.scalar.Scalar scalar = instruction.getScalar(0);
                if (scalar == null) return null;
                popped = (int) scalar.getUnsignedValue();
            }
            if (found != null && found != popped) return null;
            found = popped;
        }
        return found;
    }

    private static String placesOf(Function function) {
        StringBuilder places = new StringBuilder(function.getReturn().getVariableStorage().toString());
        for (Parameter parameter : function.getParameters()) places.append(", ").append(parameter.getVariableStorage());
        return places.toString() + ", purge " + function.getStackPurgeSize();
    }

    // MARK: - Registers kept

    /** What a convention of the program's own adds to the one it is made from. */
    private static final String KEEPS = "_keeps_";

    /** The convention a name with registers kept is made from; any other name as it is. */
    private static String root(String convention) {
        return convention.contains(KEEPS) ? convention.substring(0, convention.indexOf(KEEPS)) : convention;
    }

    /** The registers to keep: the call's, a registry entry's, else those kept now; null for none to set. */
    private JsonArray wantedRegisters(Function function, JsonObject body, String whole) {
        if (body.has("unaffected")) return body.getAsJsonArray("unaffected");
        if (whole != null && !Function.UNKNOWN_CALLING_CONVENTION_STRING.equals(whole)) return registersOf(whole);
        return keptRegisters(function);
    }

    private static Set<String> registers(JsonArray names) {
        Set<String> all = new TreeSet<>();
        for (JsonElement each : names) all.add(each.getAsString().trim().toUpperCase());
        return all;
    }

    /**
     * Registers the function leaves as they were beyond what its convention
     * keeps — a helper that never writes EDX, which every x86 convention says
     * a call destroys. A call's effect on registers is the callee's
     * convention's, not the function's, so the program gets one of its own:
     * the function's convention plus these registers as unaffected, kept in
     * the program as a compiler-spec extension (`__stdcall_keeps_EDX`) and
     * shared by every function that keeps the same ones. An empty list goes
     * back to the convention it was made from.
     */
    private void keepRegisters(Function function, JsonArray names) throws Exception {
        ghidra.program.model.lang.CompilerSpec spec = program.getCompilerSpec();
        String current = function.getCallingConventionName();
        String root = root(current);
        PrototypeModel rootModel = spec.getCallingConvention(root);
        if (rootModel == null) rootModel = spec.getDefaultCallingConvention();
        root = rootModel.getName();
        TreeSet<String> kept = new TreeSet<>();
        for (com.google.gson.JsonElement item : names) {
            String asked = item.getAsString().trim();
            ghidra.program.model.lang.Register register = program.getRegister(asked.toUpperCase());
            if (register == null) register = program.getRegister(asked);
            if (register == null) throw new Owner.Failure(400, "invalid", "no register " + asked + " in this program's language");
            kept.add(register.getName());
        }
        if (kept.isEmpty()) {
            function.setCallingConvention(root);
            return;
        }
        String name = root + KEEPS + String.join("_", kept);
        if (spec.getCallingConvention(name) == null) {
            ghidra.program.model.pcode.XmlEncode encoder = new ghidra.program.model.pcode.XmlEncode();
            rootModel.encode(encoder, spec.getPcodeInjectLibrary());
            String xml = keeping(encoder.toString(), name, kept);
            try {
                new ghidra.program.database.SpecExtension(program).addReplaceCompilerSpecExtension(xml, TaskMonitor.DUMMY);
            } catch (Exception error) {
                throw new Owner.Failure(400, "the convention " + name + " was not taken: " + error.getMessage());
            }
            // The decompiler process took the compiler spec when it opened the
            // program: without opening it again, a call to the function reads
            // as the default convention's.
            owner.reopenDecompilers();
        }
        function.setCallingConvention(name);
    }

    /** The registers a function's own convention adds as unaffected, or null for a plain one. */
    static JsonArray keptRegisters(Function function) { return registersOf(function.getCallingConventionName()); }

    private static JsonArray registersOf(String name) {
        if (name == null || !name.contains(KEEPS)) return null;
        JsonArray kept = new JsonArray();
        for (String register : name.substring(name.indexOf(KEEPS) + KEEPS.length()).split("_")) kept.add(register);
        return kept;
    }

    /**
     * The convention's XML renamed, with the registers out of `killedbycall`
     * and `likelytrash` and into `unaffected`. A result place that uses one
     * goes too — x86's `EDX:EAX` for 64 bits: the output is killed by the
     * call as a whole, so a register in any of its places is destroyed by
     * every call however `killedbycall` reads.
     */
    private String keeping(String xml, String name, Set<String> kept) throws Exception {
        javax.xml.parsers.DocumentBuilderFactory factory = javax.xml.parsers.DocumentBuilderFactory.newInstance();
        factory.setFeature("http://apache.org/xml/features/disallow-doctype-decl", true);
        org.w3c.dom.Document document = factory.newDocumentBuilder()
            .parse(new org.xml.sax.InputSource(new java.io.StringReader(xml)));
        org.w3c.dom.Element prototype = document.getDocumentElement();
        prototype.setAttribute("name", name);
        org.w3c.dom.Element unaffected = null;
        org.w3c.dom.Element output = null;
        List<org.w3c.dom.Element> lists = new ArrayList<>();
        for (org.w3c.dom.Node child = prototype.getFirstChild(); child != null; child = child.getNextSibling()) {
            if (!(child instanceof org.w3c.dom.Element element)) continue;
            switch (element.getTagName()) {
                case "unaffected" -> unaffected = element;
                case "output" -> output = element;
                case "killedbycall", "likelytrash" -> lists.add(element);
                default -> { }
            }
        }
        for (String registerName : kept) {
            ghidra.program.model.lang.Register register = program.getRegister(registerName);
            for (org.w3c.dom.Element list : lists) {
                List<org.w3c.dom.Node> gone = new ArrayList<>();
                for (org.w3c.dom.Node entry = list.getFirstChild(); entry != null; entry = entry.getNextSibling()) {
                    if (entry instanceof org.w3c.dom.Element element && names(element, register)) gone.add(entry);
                }
                for (org.w3c.dom.Node entry : gone) list.removeChild(entry);
            }
            if (output != null) {
                List<org.w3c.dom.Node> gone = new ArrayList<>();
                for (org.w3c.dom.Node entry = output.getFirstChild(); entry != null; entry = entry.getNextSibling()) {
                    if (!(entry instanceof org.w3c.dom.Element pentry)) continue;
                    for (org.w3c.dom.Node place = pentry.getFirstChild(); place != null; place = place.getNextSibling()) {
                        if (place instanceof org.w3c.dom.Element element && (names(element, register) || joins(element, register))) {
                            gone.add(entry);
                            break;
                        }
                    }
                }
                for (org.w3c.dom.Node entry : gone) output.removeChild(entry);
            }
            if (unaffected == null) {
                unaffected = document.createElement("unaffected");
                prototype.insertBefore(unaffected, lists.isEmpty() ? null : lists.get(0));
            }
            org.w3c.dom.Element entry = document.createElement("register");
            entry.setAttribute("name", register.getName());
            unaffected.appendChild(entry);
        }
        // A list left with no entry goes: the compiler spec's grammar takes
        // `killedbycall` and `likelytrash` only with one, and x86's
        // `likelytrash` holds nothing but ECX (issue 1413016b).
        for (org.w3c.dom.Element list : lists) {
            boolean empty = true;
            for (org.w3c.dom.Node entry = list.getFirstChild(); entry != null; entry = entry.getNextSibling()) {
                if (entry instanceof org.w3c.dom.Element) { empty = false; break; }
            }
            if (empty) prototype.removeChild(list);
        }
        javax.xml.transform.Transformer transformer = javax.xml.transform.TransformerFactory.newInstance().newTransformer();
        transformer.setOutputProperty(javax.xml.transform.OutputKeys.OMIT_XML_DECLARATION, "yes");
        java.io.StringWriter out = new java.io.StringWriter();
        transformer.transform(new javax.xml.transform.dom.DOMSource(document), new javax.xml.transform.stream.StreamResult(out));
        return out.toString();
    }

    /** Whether a `join` place has this register as a piece: `piece1="register:0x8:4"`. */
    private static boolean joins(org.w3c.dom.Element place, ghidra.program.model.lang.Register register) {
        if (!"join".equals(place.getAttribute("space"))) return false;
        org.w3c.dom.NamedNodeMap attributes = place.getAttributes();
        for (int index = 0; index < attributes.getLength(); index++) {
            org.w3c.dom.Node attribute = attributes.item(index);
            if (!attribute.getNodeName().startsWith("piece")) continue;
            String[] parts = attribute.getNodeValue().split(":");
            if (parts.length < 2) continue;
            if (parts[0].equalsIgnoreCase(register.getName())) return true;
            if (!parts[0].equals("register")) continue;
            try {
                if (Long.decode(parts[1]) == register.getOffset()) return true;
            } catch (NumberFormatException error) {
                // not an offset
            }
        }
        return false;
    }

    /** Whether a `<register>` or a register `<addr>` entry is this register. */
    private static boolean names(org.w3c.dom.Element entry, ghidra.program.model.lang.Register register) {
        if (entry.getTagName().equals("register")) return register.getName().equalsIgnoreCase(entry.getAttribute("name"));
        if (!entry.getTagName().equals("addr") && !entry.getTagName().equals("varnode")) return false;
        if (!"register".equals(entry.getAttribute("space"))) return false;
        try {
            return Long.decode(entry.getAttribute("offset")) == register.getOffset()
                && (entry.getAttribute("size").isEmpty()
                    || Integer.decode(entry.getAttribute("size")) == register.getMinimumByteSize());
        } catch (NumberFormatException error) {
            return false;
        }
    }

    // MARK: - Callers

    /** C's ways of saying a function never returns, as a signature may carry them. */
    private static final Pattern NO_RETURN = Pattern.compile(
        "__attribute__\\s*\\(\\(\\s*(?:__)?noreturn(?:__)?\\s*\\)\\)|__declspec\\s*\\(\\s*noreturn\\s*\\)"
        + "|\\b(?:__noreturn|_Noreturn|noreturn|NORETURN)\\b");

    /** Call sites of `function` whose caller's body goes on past the call. */
    private JsonArray callersRunningOn(Function function) {
        JsonArray found = new JsonArray();
        for (ghidra.program.model.symbol.Reference reference
                : program.getReferenceManager().getReferencesTo(function.getEntryPoint())) {
            if (!reference.getReferenceType().isCall()) continue;
            Address site = reference.getFromAddress();
            Function caller = program.getFunctionManager().getFunctionContaining(site);
            ghidra.program.model.listing.Instruction call = program.getListing().getInstructionAt(site);
            if (caller == null || call == null) continue;
            Address next = call.getMaxAddress().next();
            if (next != null && caller.getBody().contains(next)) {
                JsonObject item = new JsonObject();
                item.addProperty("caller", caller.getName());
                item.addProperty("entry", Owner.hex(caller.getEntryPoint()));
                item.addProperty("call", Owner.hex(site));
                found.add(item);
            }
        }
        return found;
    }

    private static String string(JsonObject object, String name) { return Owner.string(object, name, ""); }
}
