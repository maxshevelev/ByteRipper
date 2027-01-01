// Written by Scripts/owner-calls.py from owner-calls.json. Change that file, not this one.
import com.google.gson.JsonArray;
import com.google.gson.JsonElement;
import com.google.gson.JsonObject;
import com.google.gson.JsonPrimitive;

import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Set;

/** What the calls between host and owner carry (Design/TOOL_CONTRACTS.md §5). */
final class OwnerCalls {
    private OwnerCalls() {}

    /** What both sides must agree on; said in `hello`. */
    static final String SCHEMA = "f9379d843556";

    /** What every answer is about. */
    static final class Identity {
        String module;
        String project;
        String program;
        String language;
        String imageBase;

        private static final Set<String> KNOWN = Set.of("module", "project", "program", "language", "image_base");

        static Identity read(JsonElement value, String place) {
            JsonObject from = object(value, place, KNOWN);
            Identity read = new Identity();
            read.module = take(from, place, "module", true, OwnerCalls::string);
            read.project = take(from, place, "project", false, OwnerCalls::string);
            read.program = take(from, place, "program", true, OwnerCalls::string);
            read.language = take(from, place, "language", true, OwnerCalls::string);
            read.imageBase = take(from, place, "image_base", true, OwnerCalls::string);
            return read;
        }

        static Identity read(JsonElement value) {
            return read(value, "Identity");
        }

        JsonObject json() {
            JsonObject out = new JsonObject();
            put(out, "Identity", "module", true, module, JsonPrimitive::new);
            put(out, "Identity", "project", false, project, JsonPrimitive::new);
            put(out, "Identity", "program", true, program, JsonPrimitive::new);
            put(out, "Identity", "language", true, language, JsonPrimitive::new);
            put(out, "Identity", "image_base", true, imageBase, JsonPrimitive::new);
            return out;
        }
    }

    /** The owner, its build, and where its program stands. */
    static final class Hello {
        String module;
        String project;
        String program;
        String language;
        String imageBase;
        Long protocol;
        String schema;
        Long build;
        String ghidra;
        String languagePatch;
        String decompilerPatch;
        Long functions;
        Boolean changed;
        Long writes;
        String leaseHolder;
        Long leaseExpiresIn;

        private static final Set<String> KNOWN = Set.of("module", "project", "program", "language", "image_base", "protocol", "schema", "build", "ghidra", "language_patch", "decompiler_patch", "functions", "changed", "writes", "lease_holder", "lease_expires_in");

        static Hello read(JsonElement value, String place) {
            JsonObject from = object(value, place, KNOWN);
            Hello read = new Hello();
            read.module = take(from, place, "module", true, OwnerCalls::string);
            read.project = take(from, place, "project", false, OwnerCalls::string);
            read.program = take(from, place, "program", true, OwnerCalls::string);
            read.language = take(from, place, "language", true, OwnerCalls::string);
            read.imageBase = take(from, place, "image_base", true, OwnerCalls::string);
            read.protocol = take(from, place, "protocol", true, OwnerCalls::integer);
            read.schema = take(from, place, "schema", true, OwnerCalls::string);
            read.build = take(from, place, "build", true, OwnerCalls::integer);
            read.ghidra = take(from, place, "ghidra", true, OwnerCalls::string);
            read.languagePatch = take(from, place, "language_patch", false, OwnerCalls::string);
            read.decompilerPatch = take(from, place, "decompiler_patch", false, OwnerCalls::string);
            read.functions = take(from, place, "functions", true, OwnerCalls::integer);
            read.changed = take(from, place, "changed", true, OwnerCalls::bool);
            read.writes = take(from, place, "writes", true, OwnerCalls::integer);
            read.leaseHolder = take(from, place, "lease_holder", false, OwnerCalls::string);
            read.leaseExpiresIn = take(from, place, "lease_expires_in", false, OwnerCalls::integer);
            return read;
        }

        static Hello read(JsonElement value) {
            return read(value, "Hello");
        }

        JsonObject json() {
            JsonObject out = new JsonObject();
            put(out, "Hello", "module", true, module, JsonPrimitive::new);
            put(out, "Hello", "project", false, project, JsonPrimitive::new);
            put(out, "Hello", "program", true, program, JsonPrimitive::new);
            put(out, "Hello", "language", true, language, JsonPrimitive::new);
            put(out, "Hello", "image_base", true, imageBase, JsonPrimitive::new);
            put(out, "Hello", "protocol", true, protocol, JsonPrimitive::new);
            put(out, "Hello", "schema", true, schema, JsonPrimitive::new);
            put(out, "Hello", "build", true, build, JsonPrimitive::new);
            put(out, "Hello", "ghidra", true, ghidra, JsonPrimitive::new);
            put(out, "Hello", "language_patch", false, languagePatch, JsonPrimitive::new);
            put(out, "Hello", "decompiler_patch", false, decompilerPatch, JsonPrimitive::new);
            put(out, "Hello", "functions", true, functions, JsonPrimitive::new);
            put(out, "Hello", "changed", true, changed, JsonPrimitive::new);
            put(out, "Hello", "writes", true, writes, JsonPrimitive::new);
            put(out, "Hello", "lease_holder", false, leaseHolder, JsonPrimitive::new);
            put(out, "Hello", "lease_expires_in", false, leaseExpiresIn, JsonPrimitive::new);
            return out;
        }
    }

    /** Who writes, and for how many seconds without a call. */
    static final class LeaseRequest {
        String holder;
        Long ttl;

        private static final Set<String> KNOWN = Set.of("holder", "ttl");

        static LeaseRequest read(JsonElement value, String place) {
            JsonObject from = object(value, place, KNOWN);
            LeaseRequest read = new LeaseRequest();
            read.holder = take(from, place, "holder", true, OwnerCalls::string);
            read.ttl = take(from, place, "ttl", true, OwnerCalls::integer);
            return read;
        }

        static LeaseRequest read(JsonElement value) {
            return read(value, "LeaseRequest");
        }

        JsonObject json() {
            JsonObject out = new JsonObject();
            put(out, "LeaseRequest", "holder", true, holder, JsonPrimitive::new);
            put(out, "LeaseRequest", "ttl", true, ttl, JsonPrimitive::new);
            return out;
        }
    }

    /** The token every write carries in X-Lease. */
    static final class Lease {
        String module;
        String project;
        String program;
        String language;
        String imageBase;
        String token;
        Long expiresIn;

        private static final Set<String> KNOWN = Set.of("module", "project", "program", "language", "image_base", "token", "expires_in");

        static Lease read(JsonElement value, String place) {
            JsonObject from = object(value, place, KNOWN);
            Lease read = new Lease();
            read.module = take(from, place, "module", true, OwnerCalls::string);
            read.project = take(from, place, "project", false, OwnerCalls::string);
            read.program = take(from, place, "program", true, OwnerCalls::string);
            read.language = take(from, place, "language", true, OwnerCalls::string);
            read.imageBase = take(from, place, "image_base", true, OwnerCalls::string);
            read.token = take(from, place, "token", true, OwnerCalls::string);
            read.expiresIn = take(from, place, "expires_in", true, OwnerCalls::integer);
            return read;
        }

        static Lease read(JsonElement value) {
            return read(value, "Lease");
        }

        JsonObject json() {
            JsonObject out = new JsonObject();
            put(out, "Lease", "module", true, module, JsonPrimitive::new);
            put(out, "Lease", "project", false, project, JsonPrimitive::new);
            put(out, "Lease", "program", true, program, JsonPrimitive::new);
            put(out, "Lease", "language", true, language, JsonPrimitive::new);
            put(out, "Lease", "image_base", true, imageBase, JsonPrimitive::new);
            put(out, "Lease", "token", true, token, JsonPrimitive::new);
            put(out, "Lease", "expires_in", true, expiresIn, JsonPrimitive::new);
            return out;
        }
    }

    /** The lease given back, the program saved. */
    static final class Released {
        String module;
        String project;
        String program;
        String language;
        String imageBase;
        Boolean released;

        private static final Set<String> KNOWN = Set.of("module", "project", "program", "language", "image_base", "released");

        static Released read(JsonElement value, String place) {
            JsonObject from = object(value, place, KNOWN);
            Released read = new Released();
            read.module = take(from, place, "module", true, OwnerCalls::string);
            read.project = take(from, place, "project", false, OwnerCalls::string);
            read.program = take(from, place, "program", true, OwnerCalls::string);
            read.language = take(from, place, "language", true, OwnerCalls::string);
            read.imageBase = take(from, place, "image_base", true, OwnerCalls::string);
            read.released = take(from, place, "released", true, OwnerCalls::bool);
            return read;
        }

        static Released read(JsonElement value) {
            return read(value, "Released");
        }

        JsonObject json() {
            JsonObject out = new JsonObject();
            put(out, "Released", "module", true, module, JsonPrimitive::new);
            put(out, "Released", "project", false, project, JsonPrimitive::new);
            put(out, "Released", "program", true, program, JsonPrimitive::new);
            put(out, "Released", "language", true, language, JsonPrimitive::new);
            put(out, "Released", "image_base", true, imageBase, JsonPrimitive::new);
            put(out, "Released", "released", true, released, JsonPrimitive::new);
            return out;
        }
    }

    /** The shapes, size-full, whose bodies are to list their constants. */
    static final class FactsRequest {
        List<String> constantsOf;

        private static final Set<String> KNOWN = Set.of("constants_of");

        static FactsRequest read(JsonElement value, String place) {
            JsonObject from = object(value, place, KNOWN);
            FactsRequest read = new FactsRequest();
            read.constantsOf = take(from, place, "constants_of", true, list(OwnerCalls::string));
            return read;
        }

        static FactsRequest read(JsonElement value) {
            return read(value, "FactsRequest");
        }

        JsonObject json() {
            JsonObject out = new JsonObject();
            put(out, "FactsRequest", "constants_of", true, constantsOf, listOut(JsonPrimitive::new));
            return out;
        }
    }

    /** What one reading of the program says of every function (TOOL_CONTRACTS §7.1). */
    static final class Facts {
        String module;
        String project;
        String program;
        String language;
        String imageBase;
        List<FunctionFact> functions;

        private static final Set<String> KNOWN = Set.of("module", "project", "program", "language", "image_base", "functions");

        static Facts read(JsonElement value, String place) {
            JsonObject from = object(value, place, KNOWN);
            Facts read = new Facts();
            read.module = take(from, place, "module", true, OwnerCalls::string);
            read.project = take(from, place, "project", false, OwnerCalls::string);
            read.program = take(from, place, "program", true, OwnerCalls::string);
            read.language = take(from, place, "language", true, OwnerCalls::string);
            read.imageBase = take(from, place, "image_base", true, OwnerCalls::string);
            read.functions = take(from, place, "functions", true, list(FunctionFact::read));
            return read;
        }

        static Facts read(JsonElement value) {
            return read(value, "Facts");
        }

        JsonObject json() {
            JsonObject out = new JsonObject();
            put(out, "Facts", "module", true, module, JsonPrimitive::new);
            put(out, "Facts", "project", false, project, JsonPrimitive::new);
            put(out, "Facts", "program", true, program, JsonPrimitive::new);
            put(out, "Facts", "language", true, language, JsonPrimitive::new);
            put(out, "Facts", "image_base", true, imageBase, JsonPrimitive::new);
            put(out, "Facts", "functions", true, functions, listOut(FunctionFact::json));
            return out;
        }
    }

    /** One function. A thunk has no body here; a short body, under four instructions, lists its rows. `own_text`: the program holds words of a review that are not offered and not an entry's. */
    static final class FunctionFact {
        String address;
        String name;
        Boolean named;
        Boolean thunk;
        String body;
        List<FactRow> rows;
        String referenceBytes;
        List<FactGlobal> globals;
        List<FactCall> calls;
        List<FactConstant> constants;
        FactMark mark;
        Boolean ownText;
        List<String> declined;

        private static final Set<String> KNOWN = Set.of("address", "name", "named", "thunk", "body", "rows", "reference_bytes", "globals", "calls", "constants", "mark", "own_text", "declined");

        static FunctionFact read(JsonElement value, String place) {
            JsonObject from = object(value, place, KNOWN);
            FunctionFact read = new FunctionFact();
            read.address = take(from, place, "address", true, OwnerCalls::string);
            read.name = take(from, place, "name", true, OwnerCalls::string);
            read.named = take(from, place, "named", true, OwnerCalls::bool);
            read.thunk = take(from, place, "thunk", true, OwnerCalls::bool);
            read.body = take(from, place, "body", false, OwnerCalls::string);
            read.rows = take(from, place, "rows", false, list(FactRow::read));
            read.referenceBytes = take(from, place, "reference_bytes", false, OwnerCalls::string);
            read.globals = take(from, place, "globals", true, list(FactGlobal::read));
            read.calls = take(from, place, "calls", true, list(FactCall::read));
            read.constants = take(from, place, "constants", false, list(FactConstant::read));
            read.mark = take(from, place, "mark", false, FactMark::read);
            read.ownText = take(from, place, "own_text", true, OwnerCalls::bool);
            read.declined = take(from, place, "declined", true, list(OwnerCalls::string));
            return read;
        }

        static FunctionFact read(JsonElement value) {
            return read(value, "FunctionFact");
        }

        JsonObject json() {
            JsonObject out = new JsonObject();
            put(out, "FunctionFact", "address", true, address, JsonPrimitive::new);
            put(out, "FunctionFact", "name", true, name, JsonPrimitive::new);
            put(out, "FunctionFact", "named", true, named, JsonPrimitive::new);
            put(out, "FunctionFact", "thunk", true, thunk, JsonPrimitive::new);
            put(out, "FunctionFact", "body", false, body, JsonPrimitive::new);
            put(out, "FunctionFact", "rows", false, rows, listOut(FactRow::json));
            put(out, "FunctionFact", "reference_bytes", false, referenceBytes, JsonPrimitive::new);
            put(out, "FunctionFact", "globals", true, globals, listOut(FactGlobal::json));
            put(out, "FunctionFact", "calls", true, calls, listOut(FactCall::json));
            put(out, "FunctionFact", "constants", false, constants, listOut(FactConstant::json));
            put(out, "FunctionFact", "mark", false, mark, FactMark::json);
            put(out, "FunctionFact", "own_text", true, ownText, JsonPrimitive::new);
            put(out, "FunctionFact", "declined", true, declined, listOut(JsonPrimitive::new));
            return out;
        }
    }

    /** One instruction and the targets of its references but a fallthrough. */
    static final class FactRow {
        String address;
        String bytes;
        List<String> references;

        private static final Set<String> KNOWN = Set.of("address", "bytes", "references");

        static FactRow read(JsonElement value, String place) {
            JsonObject from = object(value, place, KNOWN);
            FactRow read = new FactRow();
            read.address = take(from, place, "address", true, OwnerCalls::string);
            read.bytes = take(from, place, "bytes", true, OwnerCalls::string);
            read.references = take(from, place, "references", true, list(OwnerCalls::string));
            return read;
        }

        static FactRow read(JsonElement value) {
            return read(value, "FactRow");
        }

        JsonObject json() {
            JsonObject out = new JsonObject();
            put(out, "FactRow", "address", true, address, JsonPrimitive::new);
            put(out, "FactRow", "bytes", true, bytes, JsonPrimitive::new);
            put(out, "FactRow", "references", true, references, listOut(JsonPrimitive::new));
            return out;
        }
    }

    /** A datum the body reads at an offset from its entry; shared says whether its type is a shared one. */
    static final class FactGlobal {
        String offset;
        String address;
        String name;
        String type;
        String guid;
        String text;
        Boolean shared;

        private static final Set<String> KNOWN = Set.of("offset", "address", "name", "type", "guid", "text", "shared");

        static FactGlobal read(JsonElement value, String place) {
            JsonObject from = object(value, place, KNOWN);
            FactGlobal read = new FactGlobal();
            read.offset = take(from, place, "offset", true, OwnerCalls::string);
            read.address = take(from, place, "address", true, OwnerCalls::string);
            read.name = take(from, place, "name", false, OwnerCalls::string);
            read.type = take(from, place, "type", false, OwnerCalls::string);
            read.guid = take(from, place, "guid", false, OwnerCalls::string);
            read.text = take(from, place, "text", false, OwnerCalls::string);
            read.shared = take(from, place, "shared", true, OwnerCalls::bool);
            return read;
        }

        static FactGlobal read(JsonElement value) {
            return read(value, "FactGlobal");
        }

        JsonObject json() {
            JsonObject out = new JsonObject();
            put(out, "FactGlobal", "offset", true, offset, JsonPrimitive::new);
            put(out, "FactGlobal", "address", true, address, JsonPrimitive::new);
            put(out, "FactGlobal", "name", false, name, JsonPrimitive::new);
            put(out, "FactGlobal", "type", false, type, JsonPrimitive::new);
            put(out, "FactGlobal", "guid", false, guid, JsonPrimitive::new);
            put(out, "FactGlobal", "text", false, text, JsonPrimitive::new);
            put(out, "FactGlobal", "shared", true, shared, JsonPrimitive::new);
            return out;
        }
    }

    /** A call or a jump out of the body, or a function's address taken, by the number of its instruction: the callee behind every thunk, or an external function's library and name. */
    static final class FactCall {
        Long place;
        String to;
        String external;

        private static final Set<String> KNOWN = Set.of("place", "to", "external");

        static FactCall read(JsonElement value, String place) {
            JsonObject from = object(value, place, KNOWN);
            FactCall read = new FactCall();
            read.place = take(from, place, "place", true, OwnerCalls::integer);
            read.to = take(from, place, "to", false, OwnerCalls::string);
            read.external = take(from, place, "external", false, OwnerCalls::string);
            return read;
        }

        static FactCall read(JsonElement value) {
            return read(value, "FactCall");
        }

        JsonObject json() {
            JsonObject out = new JsonObject();
            put(out, "FactCall", "place", true, place, JsonPrimitive::new);
            put(out, "FactCall", "to", false, to, JsonPrimitive::new);
            put(out, "FactCall", "external", false, external, JsonPrimitive::new);
            return out;
        }
    }

    /** A value an instruction holds that is no address; in_flow says the instruction is a call or a jump, argument_of is the function it is handed to. */
    static final class FactConstant {
        String offset;
        Long operand;
        String value;
        Boolean inFlow;
        String argumentOf;

        private static final Set<String> KNOWN = Set.of("offset", "operand", "value", "in_flow", "argument_of");

        static FactConstant read(JsonElement value, String place) {
            JsonObject from = object(value, place, KNOWN);
            FactConstant read = new FactConstant();
            read.offset = take(from, place, "offset", true, OwnerCalls::string);
            read.operand = take(from, place, "operand", true, OwnerCalls::integer);
            read.value = take(from, place, "value", true, OwnerCalls::string);
            read.inFlow = take(from, place, "in_flow", true, OwnerCalls::bool);
            read.argumentOf = take(from, place, "argument_of", false, OwnerCalls::string);
            return read;
        }

        static FactConstant read(JsonElement value) {
            return read(value, "FactConstant");
        }

        JsonObject json() {
            JsonObject out = new JsonObject();
            put(out, "FactConstant", "offset", true, offset, JsonPrimitive::new);
            put(out, "FactConstant", "operand", true, operand, JsonPrimitive::new);
            put(out, "FactConstant", "value", true, value, JsonPrimitive::new);
            put(out, "FactConstant", "in_flow", true, inFlow, JsonPrimitive::new);
            put(out, "FactConstant", "argument_of", false, argumentOf, JsonPrimitive::new);
            return out;
        }
    }

    /** The entry the project links the function to, and whether its review changed since. */
    static final class FactMark {
        String id;
        Long version;
        Boolean edited;
        List<String> codes;

        private static final Set<String> KNOWN = Set.of("id", "version", "edited", "codes");

        static FactMark read(JsonElement value, String place) {
            JsonObject from = object(value, place, KNOWN);
            FactMark read = new FactMark();
            read.id = take(from, place, "id", true, OwnerCalls::string);
            read.version = take(from, place, "version", true, OwnerCalls::integer);
            read.edited = take(from, place, "edited", true, OwnerCalls::bool);
            read.codes = take(from, place, "codes", false, list(OwnerCalls::string));
            return read;
        }

        static FactMark read(JsonElement value) {
            return read(value, "FactMark");
        }

        JsonObject json() {
            JsonObject out = new JsonObject();
            put(out, "FactMark", "id", true, id, JsonPrimitive::new);
            put(out, "FactMark", "version", true, version, JsonPrimitive::new);
            put(out, "FactMark", "edited", true, edited, JsonPrimitive::new);
            put(out, "FactMark", "codes", false, codes, listOut(JsonPrimitive::new));
            return out;
        }
    }

    /** Ends the owner. With `force` also where the program cannot be saved: the work is given up. */
    static final class StopRequest {
        Boolean force;

        private static final Set<String> KNOWN = Set.of("force");

        static StopRequest read(JsonElement value, String place) {
            JsonObject from = object(value, place, KNOWN);
            StopRequest read = new StopRequest();
            read.force = take(from, place, "force", true, OwnerCalls::bool);
            return read;
        }

        static StopRequest read(JsonElement value) {
            return read(value, "StopRequest");
        }

        JsonObject json() {
            JsonObject out = new JsonObject();
            put(out, "StopRequest", "force", true, force, JsonPrimitive::new);
            return out;
        }
    }

    /** The program is saved, and the owner ends after this answer. */
    static final class Stopping {
        Boolean stopping;

        private static final Set<String> KNOWN = Set.of("stopping");

        static Stopping read(JsonElement value, String place) {
            JsonObject from = object(value, place, KNOWN);
            Stopping read = new Stopping();
            read.stopping = take(from, place, "stopping", true, OwnerCalls::bool);
            return read;
        }

        static Stopping read(JsonElement value) {
            return read(value, "Stopping");
        }

        JsonObject json() {
            JsonObject out = new JsonObject();
            put(out, "Stopping", "stopping", true, stopping, JsonPrimitive::new);
            return out;
        }
    }

    /** A message that is not what the schema says: a defect of ours, never a refusal. */
    static final class Mismatch extends RuntimeException {
        Mismatch(String message) { super(message); }
    }

    private interface Reader<T> { T read(JsonElement value, String place); }
    private interface Writer<T> { JsonElement write(T value); }

    private static JsonPrimitive primitive(JsonElement value, String place, String wanted) {
        if (value.isJsonPrimitive()) return value.getAsJsonPrimitive();
        throw new Mismatch(place + " is not " + wanted);
    }

    private static String string(JsonElement value, String place) {
        JsonPrimitive held = primitive(value, place, "a string");
        if (!held.isString()) throw new Mismatch(place + " is not a string");
        return held.getAsString();
    }

    private static Long integer(JsonElement value, String place) {
        JsonPrimitive held = primitive(value, place, "a whole number");
        try {
            if (held.isNumber()) return held.getAsBigDecimal().longValueExact();
        } catch (ArithmeticException | NumberFormatException notWhole) {
            // Said below.
        }
        throw new Mismatch(place + " is not a whole number");
    }

    private static Boolean bool(JsonElement value, String place) {
        JsonPrimitive held = primitive(value, place, "true or false");
        if (!held.isBoolean()) throw new Mismatch(place + " is not true or false");
        return held.getAsBoolean();
    }

    private static JsonElement json(JsonElement value, String place) {
        return value;
    }

    private static <T> Reader<List<T>> list(Reader<T> each) {
        return (value, place) -> {
            if (!value.isJsonArray()) throw new Mismatch(place + " is not a list");
            List<T> all = new ArrayList<>();
            for (JsonElement item : value.getAsJsonArray()) all.add(each.read(item, place + "[" + all.size() + "]"));
            return all;
        };
    }

    private static <T> Reader<Map<String, T>> map(Reader<T> each) {
        return (value, place) -> {
            if (!value.isJsonObject()) throw new Mismatch(place + " is not an object");
            Map<String, T> all = new LinkedHashMap<>();
            for (Map.Entry<String, JsonElement> item : value.getAsJsonObject().entrySet()) {
                all.put(item.getKey(), each.read(item.getValue(), place + "." + item.getKey()));
            }
            return all;
        };
    }

    private static <T> Writer<List<T>> listOut(Writer<T> each) {
        return all -> {
            JsonArray out = new JsonArray();
            for (T item : all) out.add(each.write(item));
            return out;
        };
    }

    private static <T> Writer<Map<String, T>> mapOut(Writer<T> each) {
        return all -> {
            JsonObject out = new JsonObject();
            for (Map.Entry<String, T> item : all.entrySet()) out.add(item.getKey(), each.write(item.getValue()));
            return out;
        };
    }

    private static JsonObject object(JsonElement value, String place, Set<String> known) {
        if (value == null || !value.isJsonObject()) throw new Mismatch(place + " is not an object");
        for (String name : value.getAsJsonObject().keySet()) {
            if (!known.contains(name)) throw new Mismatch(place + "." + name + " is not a field of the schema");
        }
        return value.getAsJsonObject();
    }

    private static <T> T take(JsonObject from, String place, String name, boolean needed, Reader<T> reader) {
        JsonElement value = from.get(name);
        if (value != null) return reader.read(value, place + "." + name);
        if (needed) throw new Mismatch(place + "." + name + " is missing");
        return null;
    }

    private static <T> void put(JsonObject into, String type, String name, boolean needed, T value, Writer<T> writer) {
        if (value != null) into.add(name, writer.write(value));
        else if (needed) throw new Mismatch(type + "." + name + " was not set");
    }
}
