#!/usr/bin/env python3
"""Writes the Swift and the Java types of the calls between host and owner.

One file describes the calls, Skills/ghidra-uefi/owner/owner-calls.json; both
sides' types come from it and are committed (Design/TOOL_CONTRACTS.md, M10).

    python3 Scripts/owner-calls.py           write both files
    python3 Scripts/owner-calls.py --check   compare them, 1 when one differs
"""
import hashlib
import json
import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
SCHEMA = ROOT / "Skills/ghidra-uefi/owner/owner-calls.json"
SWIFT = ROOT / "Packages/GhidraHost/Sources/GhidraHost/OwnerCalls.generated.swift"
JAVA = ROOT / "Skills/ghidra-uefi/owner/OwnerCalls.java"
HEAD = "// Written by Scripts/owner-calls.py from owner-calls.json. Change that file, not this one."
PLAIN = {"string": ("String", "String"), "int": ("Int", "Long"),
         "bool": ("Bool", "Boolean"), "json": ("JSONValue", "JsonElement")}


class Schema:
    def __init__(self, text):
        data = json.loads(text, object_pairs_hook=self.once)
        self.types, self.calls = data["types"], data["calls"]
        # The text's layout and the remarks are no part of what is agreed.
        agreed = {"types": {n: {k: v for k, v in t.items() if k != "about"} for n, t in self.types.items()},
                  "calls": self.calls}
        self.id = hashlib.sha256(json.dumps(agreed, sort_keys=True).encode()).hexdigest()[:12]
        for name, type_ in self.types.items():
            unknown = set(type_) - {"about", "include", "fields"}
            if unknown:
                sys.exit(f"{name}: unknown {', '.join(sorted(unknown))}")
            for field, _, kind in self.fields(name):
                self.check(f"{name}.{field}", kind)
        for name, call in self.calls.items():
            unknown = set(call) - {"method", "path", "body", "answer"}
            if unknown:
                sys.exit(f"{name}: unknown {', '.join(sorted(unknown))}")
            for part in ("body", "answer"):
                if part in call:
                    self.check(f"{name}.{part}", call[part])

    @staticmethod
    def once(pairs):
        names = [name for name, _ in pairs]
        twice = {name for name in names if names.count(name) > 1}
        if twice:
            sys.exit(f"named twice: {', '.join(sorted(twice))}")
        return dict(pairs)

    def check(self, place, kind):
        inner = re.fullmatch(r"\[(.+)\]|\{(.+)\}", kind)
        if inner:
            self.check(place, inner.group(1) or inner.group(2))
        elif kind not in PLAIN and kind not in self.types:
            sys.exit(f"{place}: no type {kind}")

    def fields(self, name):
        """(field, optional, kind), the included type's first."""
        type_ = self.types[name]
        rows = self.fields(type_["include"]) if "include" in type_ else []
        rows += [(f.rstrip("?"), f.endswith("?"), kind) for f, kind in type_["fields"].items()]
        names = [row[0] for row in rows]
        if len(names) != len(set(names)):
            sys.exit(f"{name}: a field is named twice")
        return rows


# Words a field may not have as its name on one side or the other; Swift takes
# them in backticks, Java not at all.
SWIFT_WORDS = {"protocol", "default", "case", "class", "struct", "enum", "in", "is", "as", "func", "var", "let",
               "return", "where", "extension", "import", "init", "self", "static", "switch", "repeat", "operator"}
JAVA_WORDS = {"default", "case", "class", "enum", "return", "import", "static", "switch", "package", "new", "final",
              "interface", "this", "int", "long", "short", "char", "public", "private", "native", "volatile"}


def camel(name):
    first, *rest = name.split("_")
    return first + "".join(part.capitalize() for part in rest)


def swift_name(name):
    return f"`{camel(name)}`" if camel(name) in SWIFT_WORDS else camel(name)


def java_name(name):
    return camel(name) + "_" if camel(name) in JAVA_WORDS else camel(name)


def swift_type(kind, scope=""):
    if kind.startswith("["):
        return f"[{swift_type(kind[1:-1], scope)}]"
    if kind.startswith("{"):
        return f"[String: {swift_type(kind[1:-1], scope)}]"
    return PLAIN[kind][0] if kind in PLAIN else scope + kind


def swift(schema):
    out = [HEAD, "import AgentKit", "import Foundation", "",
           "/// The calls of a module's owner and what they carry (`Design/TOOL_CONTRACTS.md` §5).",
           "enum OwnerCalls {", "    /// What both sides must agree on: an owner that says another is replaced.",
           f'    static let schema = "{schema.id}"', ""]
    for name, call in schema.calls.items():
        body = call.get("body", "OwnerNothing")
        out.append(f"    static let {name} = OwnerCall<{body}, {call['answer']}>(")
        out.append(f'        name: "{name}", method: "{call["method"]}", path: "{call["path"]}")')
    for name, type_ in schema.types.items():
        rows = schema.fields(name)
        out += ["", f"    /// {type_['about']}", f"    struct {name}: OwnerMessage, Equatable {{"]
        out += [f"        var {swift_name(f)}: {swift_type(k)}{'?' if o else ''}" for f, o, k in rows]
        out += ["", "        enum CodingKeys: String, CodingKey, CaseIterable {"]
        out += [f"            case {swift_name(f)}" + (f' = "{f}"' if camel(f) != f else "") for f, _, _ in rows]
        out += ["        }", "    }"]
    out += ["}", ""]
    # In extensions, so that each type keeps its memberwise initializer.
    for name in schema.types:
        out += [f"extension OwnerCalls.{name} {{", "    init(from decoder: Decoder) throws {",
                "        try OwnerStrict.onlyKnown(CodingKeys.self, in: decoder)",
                "        let fields = try decoder.container(keyedBy: CodingKeys.self)"]
        for f, o, k in schema.fields(name):
            read = f"try fields.decode({swift_type(k, 'OwnerCalls.')}.self, forKey: .{camel(f)})"
            # A null is a value of another type, not an absent field.
            out.append(f"        {swift_name(f)} = " + (f"fields.contains(.{camel(f)}) ? {read} : nil" if o else read))
        out += ["    }", "}", ""]
    return "\n".join(out)


def java_type(kind):
    if kind.startswith("["):
        return f"List<{java_type(kind[1:-1])}>"
    if kind.startswith("{"):
        return f"Map<String, {java_type(kind[1:-1])}>"
    return PLAIN[kind][1] if kind in PLAIN else kind


def java_read(kind):
    """A Reader of the kind."""
    if kind.startswith("["):
        return f"list({java_read(kind[1:-1])})"
    if kind.startswith("{"):
        return f"map({java_read(kind[1:-1])})"
    # Java has no method named int.
    return f"OwnerCalls::{'integer' if kind == 'int' else kind}" if kind in PLAIN else f"{kind}::read"


def java_write(kind):
    if kind.startswith("["):
        return f"listOut({java_write(kind[1:-1])})"
    if kind.startswith("{"):
        return f"mapOut({java_write(kind[1:-1])})"
    if kind == "json":
        return "value -> value"
    return "JsonPrimitive::new" if kind in PLAIN else f"{kind}::json"


JAVA_RUNTIME = """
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
"""


def java(schema):
    out = [HEAD, "import com.google.gson.JsonArray;", "import com.google.gson.JsonElement;",
           "import com.google.gson.JsonObject;", "import com.google.gson.JsonPrimitive;", "",
           "import java.util.ArrayList;", "import java.util.LinkedHashMap;", "import java.util.List;",
           "import java.util.Map;", "import java.util.Set;", "",
           "/** What the calls between host and owner carry (Design/TOOL_CONTRACTS.md §5). */",
           "final class OwnerCalls {", "    private OwnerCalls() {}", "",
           "    /** What both sides must agree on; said in `hello`. */",
           f'    static final String SCHEMA = "{schema.id}";']
    for name, type_ in schema.types.items():
        rows = schema.fields(name)
        out += ["", f"    /** {type_['about']} */", f"    static final class {name} {{"]
        out += [f"        {java_type(k)} {java_name(f)};" for f, _, k in rows]
        known = ", ".join(f'"{f}"' for f, _, _ in rows)
        out += ["", f"        private static final Set<String> KNOWN = Set.of({known});", "",
                f"        static {name} read(JsonElement value, String place) {{",
                "            JsonObject from = object(value, place, KNOWN);", f"            {name} read = new {name}();"]
        out += [f'            read.{java_name(f)} = take(from, place, "{f}", {str(not o).lower()}, {java_read(k)});'
                for f, o, k in rows]
        out += ["            return read;", "        }", "", f"        static {name} read(JsonElement value) {{",
                f'            return read(value, "{name}");', "        }", "", "        JsonObject json() {",
                "            JsonObject out = new JsonObject();"]
        out += [f'            put(out, "{name}", "{f}", {str(not o).lower()}, {java_name(f)}, {java_write(k)});'
                for f, o, k in rows]
        out += ["            return out;", "        }", "    }"]
    runtime = JAVA_RUNTIME.rstrip("\n")
    return "\n".join(out) + "\n" + runtime + "\n}\n"


def main():
    if sys.argv[1:] not in ([], ["--check"]):
        sys.exit(__doc__)
    schema = Schema(SCHEMA.read_text())
    wanted = {SWIFT: swift(schema), JAVA: java(schema)}
    if sys.argv[1:] == ["--check"]:
        stale = [p.relative_to(ROOT) for p, text in wanted.items() if not p.exists() or p.read_text() != text]
        if stale:
            sys.exit("not what owner-calls.json says, run Scripts/owner-calls.py: " + ", ".join(map(str, stale)))
        return
    for path, text in wanted.items():
        path.write_text(text)


if __name__ == "__main__":
    main()
