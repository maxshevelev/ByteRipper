// The review document (Design/GHIDRA_SHARED_PLAN.md §9.1): the decisions a
// person or an agent made in a program, harvested from it at every publish.
//
// Only what the review made. Ghidra's source types do not say that alone: the
// PE loader writes comments, ApplyUefi types parameters as USER_DEFINED. So
// the owner records the program's decisions once, before the first change —
// the *baseline* (`baseline`) — and a harvest is what the program holds now
// minus what it held then: function names, signatures, parameters and locals
// whose source is USER_DEFINED, listing comments, user-named data and labels,
// and the types POST /v1/type added, as their C. No code, no bytes.
//
// Deterministic: every collection is keyed or sorted by address, keys are
// written in order, there is no time inside, so an unchanged review harvests
// to the same bytes and the same SHA-256.

import com.google.gson.Gson;
import com.google.gson.GsonBuilder;
import com.google.gson.JsonArray;
import com.google.gson.JsonElement;
import com.google.gson.JsonNull;
import com.google.gson.JsonObject;
import com.google.gson.JsonParser;
import ghidra.framework.Application;
import ghidra.framework.options.Options;
import ghidra.program.model.address.Address;
import ghidra.program.model.address.AddressIterator;
import ghidra.program.model.listing.CommentType;
import ghidra.program.model.listing.Data;
import ghidra.program.model.listing.Function;
import ghidra.program.model.listing.Listing;
import ghidra.program.model.listing.Parameter;
import ghidra.program.model.listing.Program;
import ghidra.program.model.listing.Variable;
import ghidra.program.model.symbol.SourceType;
import ghidra.program.model.symbol.Symbol;
import ghidra.program.model.symbol.SymbolIterator;
import ghidra.program.model.symbol.SymbolType;
import ghidra.program.model.util.StringPropertyMap;

import java.nio.charset.StandardCharsets;
import java.util.Map;
import java.util.TreeMap;

final class Harvest {
    static final String REASON = "ByteRipper.nameReason";
    /** Why a signature is what it is, and why a range was decoded as it is: not where a name came from. */
    static final String SIGNATURE_REASON = "ByteRipper.signatureReason";
    static final String CODE_REASON = "ByteRipper.codeReason";
    static final String BY = "ByteRipper.nameBy";
    static final String OPTIONS = "ByteRipper";
    static final String TYPES = "reviewTypes";
    /** The types the program took from the shared archive: a library's, not the review's (TOOL_CONTRACTS §16.1 L2). */
    static final String TAKEN = "reviewTakenTypes";
    /** The library a review named for each of its own types: `{type: library}` (§16.1 L1). */
    static final String LIBRARIES = "reviewTypeLibraries";
    /** How a review says a field's value is shown: `{type: {field: display}}`. */
    static final String DISPLAYS = "reviewDisplays";
    static final String DESCRIPTION = "description";
    /** Whose code the module is: `{category, confidence, vendor?}` as JSON. */
    static final String ORIGIN = "origin";
    static final java.util.List<String> ORIGIN_CATEGORIES =
        java.util.List.of("edk2", "edk2_modified", "amd", "intel", "vendor", "unknown");
    static final java.util.List<String> ORIGIN_CONFIDENCES = java.util.List.of("established", "inferred");
    /**
     * What the module installs, locates and is notified of, as JSON
     * `{installs?, locates?, notifies?}`: a list missing is one the review has
     * not answered, an empty one an answer (`ModuleInterfaces`).
     */
    static final String INTERFACES = "interfaces";
    static final java.util.List<String> INTERFACE_LISTS = java.util.List.of("installs", "locates", "notifies");
    /**
     * The review's records (an analysis profile's tables), as JSON
     * `{<record>: {status, note?, rows}}`: a record missing is unanswered.
     * Rows are kept in key order, as the owner's `setRecord` checked them.
     */
    static final String RECORDS = "records";
    /**
     * The review's groups of global variables, as a JSON array of
     * `{name, description?, addresses}` in the order they were made: the
     * variables of one subsystem, which the Code tab shows as one node.
     * A variable is in one group at most.
     */
    static final String VARIABLE_GROUPS = "variableGroups";
    /** The longest description the owner keeps, in UTF-8 bytes. */
    static final int DESCRIPTION_LIMIT = 256 * 1024;

    private Harvest() {}

    /**
     * The document as bytes, whether it holds any decision at all, and the
     * module's description as it stood at the same publish — an object of
     * its own in the store, not a part of the document.
     */
    static final class Document {
        final byte[] bytes;
        final boolean reviewed;
        final byte[] description;
        Document(byte[] bytes, boolean reviewed, byte[] description) {
            this.bytes = bytes;
            this.reviewed = reviewed;
            this.description = description;
        }
    }

    static final String BASELINE = "baseline";
    /**
     * How a document of a program with banks or several spaces writes its
     * places: `linear`, each address the one number the artifact gives it. One
     * without it was written by an earlier build, by the offset in its space:
     * functions of two banks shared a key, and one was lost (issue b428438a).
     */
    static final String ADDRESSES = "addresses";
    static final String LINEAR = "linear";

    /** Records the baseline once; a program that has one keeps it. */
    static boolean recordBaseline(Program program) {
        Options options = program.getOptions(OPTIONS);
        if (options.getString(BASELINE, null) != null) return false;
        JsonObject held = decisions(program);
        if (!ExportCode.addressMap.isIdentity()) held.addProperty(ADDRESSES, LINEAR);
        options.setString(BASELINE, held.toString());
        return true;
    }

    /** The comments of the baseline, as `ExportCode.analysisComments` holds them. */
    static java.util.Set<String> baselineComments(Program program) {
        String text = program.getOptions(OPTIONS).getString(BASELINE, null);
        if (text == null) return java.util.Set.of();
        java.util.Set<String> held = new java.util.HashSet<>();
        JsonArray comments = JsonParser.parseString(text).getAsJsonObject().getAsJsonArray("comments");
        for (var element : comments) {
            JsonObject item = element.getAsJsonObject();
            held.add(Long.decode(item.get("address").getAsString()) + "/" + item.get("kind").getAsString()
                     + "/" + item.get("text").getAsString());
        }
        return held;
    }

    static Document of(Program program, String moduleSha, String projectId) {
        JsonObject now = decisions(program);
        String text = program.getOptions(OPTIONS).getString(BASELINE, null);
        if (text != null) subtract(program, now, JsonParser.parseString(text).getAsJsonObject());
        JsonObject functions = now.getAsJsonObject("functions");
        JsonArray comments = now.getAsJsonArray("comments");
        JsonObject data = now.getAsJsonObject("data");
        JsonArray types = now.getAsJsonArray("types");
        JsonObject equates = now.getAsJsonObject("equates");
        String description = description(program);
        JsonObject origin = origin(program);
        JsonObject interfaces = interfaces(program);
        JsonObject records = records(program);
        JsonArray groups = groups(program);
        boolean reviewed = functions.size() > 0 || comments.size() > 0 || data.size() > 0 || types.size() > 0
            || equates.size() > 0 || description != null || origin != null || interfaces != null || records != null
            || groups.size() > 0
            // Library types the module holds are its review's too (§16.1): a
            // review whose own types all became held is still published.
            || !takenTypes(program).isEmpty();
        JsonObject document = new JsonObject();
        // Only where it says something: a program of one space harvests to the
        // bytes it did before.
        if (!ExportCode.addressMap.isIdentity()) document.addProperty(ADDRESSES, LINEAR);
        document.add("comments", comments);
        document.add("data", data);
        // Only when there are any: a review that names no constant harvests
        // to the bytes it did before equates were harvested.
        if (equates.size() > 0) document.add("equates", equates);
        document.add("functions", functions);
        // The library types the module holds (§16.1), whether its code names
        // them or not: what makes it a holder. Only when there are any — a
        // review holding none harvests to the bytes it did before.
        java.util.TreeSet<String> held = takenTypes(program);
        if (!held.isEmpty()) {
            JsonArray names = new JsonArray();
            for (String name : held) names.add(name);
            document.add("held", names);
        }
        JsonObject made = new JsonObject();
        made.addProperty("ghidra", Application.getApplicationVersion());
        document.add("made_with", made);
        JsonObject module = new JsonObject();
        module.addProperty("image_base", hex(program.getImageBase()));
        module.addProperty("language", program.getLanguageID().toString());
        module.addProperty("program", program.getName());
        module.addProperty("sha256", moduleSha);
        document.add("module", module);
        // Only when the review said: one that did not harvests to the bytes it
        // did before an origin was kept.
        if (origin != null) document.add("origin", origin);
        // The same: a review that answered none of the lists harvests as before.
        if (interfaces != null) document.add("interfaces", interfaces);
        document.addProperty("project", projectId);
        // Only when some record is set: a review without records harvests
        // to the bytes it did before records were kept.
        if (records != null) document.add("records", records);
        document.addProperty("schema", 1);
        document.add("types", types);
        // The same for the review's groups, written as the artifact writes
        // them: a group's variables are `variables`, not the kept `addresses`.
        if (groups.size() > 0) {
            JsonArray written = groups.deepCopy();
            for (JsonElement element : written) {
                JsonObject group = element.getAsJsonObject();
                if (group.has("addresses")) group.add("variables", group.remove("addresses"));
            }
            document.add("groups", written);
        }
        Gson gson = new GsonBuilder().disableHtmlEscaping().setPrettyPrinting().serializeNulls().create();
        return new Document((gson.toJson(document) + "\n").getBytes(StandardCharsets.UTF_8), reviewed,
                            description == null ? null : description.getBytes(StandardCharsets.UTF_8));
    }

    // MARK: - The module's origin

    /** Whose code the module is, as the review set it; null while it has not. */
    static JsonObject origin(Program program) {
        String text = program.getOptions(OPTIONS).getString(ORIGIN, null);
        if (text == null || text.isEmpty()) return null;
        try {
            return JsonParser.parseString(text).getAsJsonObject();
        } catch (RuntimeException unreadable) {
            return null;
        }
    }

    /** Sets the origin; null removes it. Inside a transaction. */
    static void setOrigin(Program program, JsonObject origin) {
        Options options = program.getOptions(OPTIONS);
        keep(options, ORIGIN, origin == null ? null : origin.toString());
    }

    // MARK: - The module's interfaces

    /** The record as the review left it; null while it has answered no list. */
    static JsonObject interfaces(Program program) {
        String text = program.getOptions(OPTIONS).getString(INTERFACES, null);
        if (text == null || text.isEmpty()) return null;
        try {
            JsonObject record = JsonParser.parseString(text).getAsJsonObject();
            return record.size() == 0 ? null : record;
        } catch (RuntimeException unreadable) {
            return null;
        }
    }

    /** Sets the record; null or one with no list removes it. Inside a transaction. */
    static void setInterfaces(Program program, JsonObject record) {
        Options options = program.getOptions(OPTIONS);
        keep(options, INTERFACES, record == null || record.size() == 0 ? null : record.toString());
    }

    // MARK: - The review's groups

    /**
     * The groups the review made; an empty array while it made none. Kept
     * under the name the groups of variables alone had, so a project made
     * then reads its groups as they were.
     */
    static JsonArray groups(Program program) {
        String text = program.getOptions(OPTIONS).getString(VARIABLE_GROUPS, null);
        if (text == null || text.isEmpty()) return new JsonArray();
        try {
            return JsonParser.parseString(text).getAsJsonArray();
        } catch (RuntimeException unreadable) {
            return new JsonArray();
        }
    }

    /** Sets the groups; an empty array removes them. Inside a transaction. */
    static void setGroups(Program program, JsonArray groups) {
        Options options = program.getOptions(OPTIONS);
        keep(options, VARIABLE_GROUPS, groups == null || groups.size() == 0 ? null : groups.toString());
    }

    // MARK: - The module's records

    /** The records the review set; null while it set none. */
    static JsonObject records(Program program) {
        String text = program.getOptions(OPTIONS).getString(RECORDS, null);
        if (text == null || text.isEmpty()) return null;
        try {
            JsonObject records = JsonParser.parseString(text).getAsJsonObject();
            return records.size() == 0 ? null : records;
        } catch (RuntimeException unreadable) {
            return null;
        }
    }

    /** Sets the records; null or an empty object removes them. Inside a transaction. */
    static void setRecords(Program program, JsonObject records) {
        Options options = program.getOptions(OPTIONS);
        keep(options, RECORDS, records == null || records.size() == 0 ? null : records.toString());
    }

    // MARK: - The module description

    /** The module's description, Markdown; null while nobody wrote one. */
    static String description(Program program) {
        String text = program.getOptions(OPTIONS).getString(DESCRIPTION, null);
        return text == null || text.isEmpty() ? null : text;
    }

    /** The text under `name`, or nothing: the one it has already is no change, and leaves nothing to publish. */
    private static void keep(Options options, String name, String text) {
        if (java.util.Objects.equals(text, options.getString(name, null))) return;
        if (text == null) options.removeOption(name); else options.setString(name, text);
    }

    /** Sets the description; null or blank removes it. Inside a transaction. */
    static void setDescription(Program program, String text) {
        String normal = normalized(text);
        // The text it has already is no change, and leaves nothing to publish.
        if (java.util.Objects.equals(normal, description(program))) return;
        Options options = program.getOptions(OPTIONS);
        if (normal == null) options.removeOption(DESCRIPTION); else options.setString(DESCRIPTION, normal);
    }

    /**
     * The same text every time it means the same: line ends as LF, no
     * trailing blanks on a line, no blank lines at the ends, one LF last.
     * Null for a text with nothing in it.
     */
    static String normalized(String text) {
        if (text == null) return null;
        String[] lines = text.replace("\r\n", "\n").replace('\r', '\n').split("\n", -1);
        StringBuilder out = new StringBuilder();
        for (String line : lines) out.append(line.replaceAll("[ \t]+$", "")).append('\n');
        String trimmed = out.toString().replaceAll("^\n+", "").replaceAll("\n+$", "");
        return trimmed.isEmpty() ? null : trimmed + "\n";
    }

    /** The `## ` headings of a description, in order: its sections. */
    static java.util.List<String> sections(String text) {
        java.util.List<String> found = new java.util.ArrayList<>();
        if (text == null) return found;
        boolean fenced = false;
        for (String line : text.split("\n")) {
            if (line.startsWith("```")) fenced = !fenced;
            if (!fenced && line.startsWith("## ")) found.add(line.substring(3).trim());
        }
        return found;
    }

    /** Where the section headed `## heading` lies: first line, and the line after its last; null if none. */
    private static int[] sectionLines(String[] lines, String heading) {
        int start = -1;
        boolean fenced = false;
        for (int i = 0; i < lines.length; i++) {
            String line = lines[i];
            if (line.startsWith("```")) fenced = !fenced;
            if (fenced || line.startsWith("```")) continue;
            boolean top = line.startsWith("# ") || line.startsWith("## ");
            if (start < 0 && line.startsWith("## ") && line.substring(3).trim().equals(heading)) {
                start = i;
            } else if (start >= 0 && top) {
                return new int[] {start, i};
            }
        }
        return start < 0 ? null : new int[] {start, lines.length};
    }

    /** The body of one section, without its heading; null if there is no such section. */
    static String sectionBody(String text, String heading) {
        if (text == null) return null;
        String[] lines = text.split("\n", -1);
        int[] at = sectionLines(lines, heading);
        if (at == null) return null;
        String body = normalized(String.join("\n", java.util.Arrays.copyOfRange(lines, at[0] + 1, at[1])));
        return body == null ? "" : body;
    }

    /**
     * `text` with the section headed `## heading` moved to just before or just
     * after the section `anchor`; null if either is missing. Bytes other than
     * the section's place do not change.
     */
    static String moveSection(String text, String heading, String anchor, boolean after) {
        if (text == null) return null;
        String[] lines = text.replaceAll("\n+$", "").split("\n", -1);
        int[] from = sectionLines(lines, heading);
        int[] to = sectionLines(lines, anchor);
        if (from == null || to == null) return null;
        java.util.List<String> moved = new java.util.ArrayList<>(
            java.util.Arrays.asList(lines).subList(from[0], from[1]));
        while (!moved.isEmpty() && moved.get(moved.size() - 1).isEmpty()) moved.remove(moved.size() - 1);
        moved.add("");
        int place = after ? to[1] : to[0];
        java.util.List<String> out = new java.util.ArrayList<>();
        for (int i = 0; i <= lines.length; i++) {
            if (i == place) {
                if (i == lines.length && !out.isEmpty() && !out.get(out.size() - 1).isEmpty()) out.add("");
                out.addAll(moved);
            }
            if (i < lines.length && (i < from[0] || i >= from[1])) out.add(lines[i]);
        }
        return normalized(String.join("\n", out));
    }

    /**
     * `text` with the section headed `## heading` given `body`: the lines up
     * to the next `#` or `##` heading are replaced, a missing section is added
     * at the end, and an empty body removes the section with its heading.
     * A heading inside a fenced block is not a heading.
     */
    static String replaceSection(String text, String heading, String body) {
        String[] lines = (text == null ? "" : text).split("\n", -1);
        int start = -1, end = lines.length;
        boolean fenced = false;
        for (int i = 0; i < lines.length; i++) {
            String line = lines[i];
            if (line.startsWith("```")) fenced = !fenced;
            if (fenced || line.startsWith("```")) continue;
            boolean top = line.startsWith("# ") || line.startsWith("## ");
            if (start < 0 && line.startsWith("## ") && line.substring(3).trim().equals(heading)) {
                start = i;
            } else if (start >= 0 && top) {
                end = i;
                break;
            }
        }
        String content = normalized(body);
        StringBuilder out = new StringBuilder();
        if (start < 0) {
            out.append(text == null ? "" : text.replaceAll("\n+$", ""));
            if (content != null) out.append("\n\n## ").append(heading).append("\n\n").append(content);
            return normalized(out.toString());
        }
        for (int i = 0; i < start; i++) out.append(lines[i]).append('\n');
        if (content != null) out.append("## ").append(heading).append("\n\n").append(content).append('\n');
        for (int i = end; i < lines.length; i++) out.append(lines[i]).append('\n');
        return normalized(out.toString());
    }

    /**
     * Removes from `now` whatever `baseline` already held: a field of a
     * function that has not changed, a parameter, local, comment or datum
     * equal to the one there was. A changed one stays whole.
     *
     * A baseline without `addresses` in a program of several spaces is keyed
     * by the offset in the space, and is asked by it. Where two places shared
     * a key it holds one of them; what analysis gave the other stays in the
     * review.
     */
    private static void subtract(Program program, JsonObject now, JsonObject baseline) {
        boolean byOffset = !ExportCode.addressMap.isIdentity() && !baseline.has(ADDRESSES);
        java.util.function.UnaryOperator<String> was = key -> byOffset
            ? String.format("0x%X", ExportCode.addressMap.at(program, Long.decode(key)).getOffset()) : key;
        JsonObject functions = now.getAsJsonObject("functions");
        JsonObject before = baseline.getAsJsonObject("functions");
        for (String entry : new java.util.ArrayList<>(functions.keySet())) {
            JsonObject function = functions.getAsJsonObject(entry);
            JsonObject old = before.has(was.apply(entry)) ? before.getAsJsonObject(was.apply(entry)) : new JsonObject();
            for (String field : new java.util.ArrayList<>(function.keySet())) {
                JsonElement value = function.get(field);
                if (value.isJsonArray() && old.has(field) && old.get(field).isJsonArray()) {
                    JsonArray kept = new JsonArray();
                    for (JsonElement item : value.getAsJsonArray()) {
                        if (!old.getAsJsonArray(field).contains(item)) kept.add(item);
                    }
                    if (kept.size() == 0) function.remove(field); else function.add(field, kept);
                } else if (value.equals(old.get(field))) {
                    function.remove(field);
                }
            }
            // A name kept from before takes its reason and author with it.
            if (!function.has("name")) { function.remove("by"); function.remove("reason"); }
            if (function.size() == 0) functions.remove(entry);
        }
        JsonArray comments = new JsonArray();
        for (JsonElement comment : now.getAsJsonArray("comments")) {
            if (!baseline.getAsJsonArray("comments").contains(comment)) comments.add(comment);
        }
        now.add("comments", comments);
        JsonObject data = now.getAsJsonObject("data");
        JsonObject oldData = baseline.getAsJsonObject("data");
        for (String address : new java.util.ArrayList<>(data.keySet())) {
            if (data.get(address).equals(oldData.get(was.apply(address)))) data.remove(address);
        }
        // A baseline recorded before equates were harvested holds none.
        JsonObject equates = now.getAsJsonObject("equates");
        JsonObject oldEquates = baseline.has("equates") ? baseline.getAsJsonObject("equates") : new JsonObject();
        for (String address : new java.util.ArrayList<>(equates.keySet())) {
            if (equates.get(address).equals(oldEquates.get(was.apply(address)))) equates.remove(address);
        }
    }

    /**
     * Every decision the program holds now, the baseline's too — functions,
     * comments, data and equates in the review's form.
     */
    static JsonObject held(Program program) {
        return decisions(program);
    }

    /** Every decision the program holds, from whoever made it. */
    private static JsonObject decisions(Program program) {
        StringPropertyMap reasons = program.getUsrPropertyManager().getStringPropertyMap(REASON);
        StringPropertyMap by = program.getUsrPropertyManager().getStringPropertyMap(BY);

        TreeMap<Long, JsonObject> functions = new TreeMap<>();
        for (Function function : program.getFunctionManager().getFunctions(true)) {
            JsonObject entry = new JsonObject();
            Address at = function.getEntryPoint();
            if (function.getSymbol().getSource() == SourceType.USER_DEFINED) {
                entry.addProperty("name", function.getName());
                put(entry, "by", by == null ? null : by.getString(at));
                put(entry, "reason", reasons == null ? null : reasons.getString(at));
            }
            if (function.getSignatureSource() == SourceType.USER_DEFINED) {
                entry.addProperty("signature", function.getPrototypeString(false, false));
            }
            JsonArray params = new JsonArray();
            for (Parameter parameter : function.getParameters()) {
                if (parameter.getSource() != SourceType.USER_DEFINED) continue;
                JsonObject item = new JsonObject();
                item.addProperty("name", parameter.getName());
                item.addProperty("ordinal", parameter.getOrdinal());
                item.addProperty("storage", parameter.getVariableStorage().toString());
                item.addProperty("type", parameter.getDataType().getDisplayName());
                params.add(item);
            }
            if (params.size() > 0) entry.add("params", params);
            TreeMap<String, JsonObject> locals = new TreeMap<>();
            for (Variable local : function.getLocalVariables()) {
                if (local.getSource() != SourceType.USER_DEFINED) continue;
                JsonObject item = new JsonObject();
                String storage = local.getVariableStorage().toString();
                Address first = local.getFirstUseOffset() == 0 ? null : at.add(local.getFirstUseOffset());
                put(item, "first_use", first == null ? null : hex(first));
                item.addProperty("name", local.getName());
                item.addProperty("storage", storage);
                item.addProperty("type", local.getDataType().getDisplayName());
                locals.put(storage + "@" + (first == null ? "" : hex(first)), item);
            }
            if (!locals.isEmpty()) {
                JsonArray list = new JsonArray();
                locals.values().forEach(list::add);
                entry.add("locals", list);
            }
            if (entry.size() > 0) functions.put(ExportCode.linear(at), sorted(entry));
        }

        // Comments of every kind, in address order, then kind order.
        JsonArray comments = new JsonArray();
        Listing listing = program.getListing();
        TreeMap<String, JsonObject> byPlace = new TreeMap<>();
        for (CommentType type : CommentType.values()) {
            AddressIterator addresses = listing.getCommentAddressIterator(type, program.getMemory(), true);
            while (addresses.hasNext()) {
                Address address = addresses.next();
                String text = listing.getComment(type, address);
                if (text == null) continue;
                JsonObject item = new JsonObject();
                item.addProperty("address", hex(address));
                item.addProperty("kind", type.name().toLowerCase());
                item.addProperty("text", text);
                byPlace.put(String.format("%016X/%s", ExportCode.linear(address), type.name()), item);
            }
        }
        byPlace.values().forEach(comments::add);

        // User-named places that are not functions: data and labels.
        TreeMap<Long, JsonObject> data = new TreeMap<>();
        SymbolIterator symbols = program.getSymbolTable().getPrimarySymbolIterator(true);
        while (symbols.hasNext()) {
            Symbol symbol = symbols.next();
            if (symbol.getSource() != SourceType.USER_DEFINED || symbol.getSymbolType() != SymbolType.LABEL
                || !symbol.getAddress().isMemoryAddress()) continue;
            JsonObject item = new JsonObject();
            item.addProperty("name", symbol.getName());
            Data datum = listing.getDefinedDataAt(symbol.getAddress());
            if (datum != null) item.addProperty("type", datum.getDataType().getDisplayName());
            data.put(ExportCode.linear(symbol.getAddress()), item);
        }

        // The names given to constants, by the instruction that holds them:
        // the operand, the name, and the enum it is a member of.
        TreeMap<Long, JsonObject> equates = new TreeMap<>();
        java.util.Iterator<ghidra.program.model.symbol.Equate> table = program.getEquateTable().getEquates();
        while (table.hasNext()) {
            ghidra.program.model.symbol.Equate equate = table.next();
            String owner = null;
            if (equate.isEnumBased() && equate.isValidUUID()) {
                ghidra.program.model.data.DataType type =
                    program.getDataTypeManager().findDataTypeForID(equate.getEnumUUID());
                if (type != null) owner = type.getName();
            }
            for (ghidra.program.model.symbol.EquateReference reference : equate.getReferences()) {
                JsonObject item = new JsonObject();
                item.addProperty("name", equate.getDisplayName());
                put(item, "enum", owner);
                item.addProperty("value", String.format("0x%X", equate.getValue()));
                equates.computeIfAbsent(ExportCode.linear(reference.getAddress()), key -> new JsonObject())
                       .add(Integer.toString(reference.getOpIndex()), item);
            }
        }

        JsonArray types = new JsonArray();
        for (Map.Entry<String, String> type : reviewTypes(program).entrySet()) {
            JsonObject item = new JsonObject();
            item.addProperty("c", type.getValue());
            JsonObject display = displays(program).get(type.getKey());
            if (display != null && display.size() > 0) item.add("display", display);
            item.addProperty("name", type.getKey());
            types.add(item);
        }

        JsonObject all = new JsonObject();
        all.add("comments", comments);
        all.add("data", keyed(data));
        all.add("equates", keyed(equates));
        all.add("functions", keyed(functions));
        all.add("types", types);
        return all;
    }

    /** The C of every type a review added, by name. */
    static TreeMap<String, String> reviewTypes(Program program) {
        TreeMap<String, String> types = new TreeMap<>();
        Options options = program.getOptions(OPTIONS);
        String text = options.getString(TYPES, null);
        if (text == null || text.isEmpty()) return types;
        JsonObject stored = JsonParser.parseString(text).getAsJsonObject();
        for (String name : stored.keySet()) types.put(name, stored.get(name).getAsString());
        return types;
    }

    /** The names of the types the program took from the shared archive. */
    static java.util.TreeSet<String> takenTypes(Program program) {
        java.util.TreeSet<String> names = new java.util.TreeSet<>();
        String text = program.getOptions(OPTIONS).getString(TAKEN, null);
        if (text == null || text.isEmpty()) return names;
        for (JsonElement name : JsonParser.parseString(text).getAsJsonArray()) names.add(name.getAsString());
        return names;
    }

    /** A type taken from the shared archive: on the taken list, and off the review's own. */
    static void recordTaken(Program program, String name) {
        forgetType(program, name);
        java.util.TreeSet<String> names = takenTypes(program);
        if (!names.add(name)) return;
        writeTaken(program, names);
    }

    /** A taken type that is the review's again: the archive no longer holds it. */
    static void forgetTaken(Program program, String name) {
        java.util.TreeSet<String> names = takenTypes(program);
        if (!names.remove(name)) return;
        writeTaken(program, names);
    }

    private static void writeTaken(Program program, java.util.TreeSet<String> names) {
        JsonArray stored = new JsonArray();
        for (String each : names) stored.add(each);
        program.getOptions(OPTIONS).setString(TAKEN, stored.toString());
    }

    /** The library the review named for each of its types. */
    static TreeMap<String, String> typeLibraries(Program program) {
        TreeMap<String, String> all = new TreeMap<>();
        String text = program.getOptions(OPTIONS).getString(LIBRARIES, null);
        if (text == null || text.isEmpty()) return all;
        JsonObject stored = JsonParser.parseString(text).getAsJsonObject();
        for (String name : stored.keySet()) all.put(name, stored.get(name).getAsString());
        return all;
    }

    /** Whose library a type is said to be, or that said no more with null. */
    static void recordLibrary(Program program, String name, String library) {
        TreeMap<String, String> all = typeLibraries(program);
        if (library == null ? all.remove(name) == null : library.equals(all.put(name, library))) return;
        JsonObject stored = new JsonObject();
        all.forEach(stored::addProperty);
        program.getOptions(OPTIONS).setString(LIBRARIES, stored.toString());
    }

    /** Every type's field displays, as the review set them. */
    static java.util.TreeMap<String, JsonObject> displays(Program program) {
        java.util.TreeMap<String, JsonObject> all = new java.util.TreeMap<>();
        String text = program.getOptions(OPTIONS).getString(DISPLAYS, null);
        if (text == null || text.isEmpty()) return all;
        JsonObject stored = JsonParser.parseString(text).getAsJsonObject();
        for (String name : stored.keySet()) all.put(name, stored.getAsJsonObject(name));
        return all;
    }

    /** A field's display set, or removed with null. */
    static void recordDisplay(Program program, String type, String field, JsonObject display) {
        java.util.TreeMap<String, JsonObject> all = displays(program);
        JsonObject fields = all.computeIfAbsent(type, key -> new JsonObject());
        if (display == null) fields.remove(field); else fields.add(field, display);
        if (fields.size() == 0) all.remove(type);
        JsonObject stored = new JsonObject();
        all.forEach(stored::add);
        program.getOptions(OPTIONS).setString(DISPLAYS, stored.toString());
    }

    /** A type the review no longer defines: it leaves the review's list with it. */
    static void forgetType(Program program, String name) {
        TreeMap<String, String> types = reviewTypes(program);
        if (types.remove(name) == null) return;
        JsonObject stored = new JsonObject();
        types.forEach(stored::addProperty);
        program.getOptions(OPTIONS).setString(TYPES, stored.toString());
    }

    static void recordType(Program program, String name, String c) {
        TreeMap<String, String> types = reviewTypes(program);
        if (c.equals(types.put(name, c))) return;
        JsonObject stored = new JsonObject();
        types.forEach(stored::addProperty);
        program.getOptions(OPTIONS).setString(TYPES, stored.toString());
    }

    private static JsonObject keyed(TreeMap<Long, JsonObject> map) {
        JsonObject object = new JsonObject();
        map.forEach((offset, value) -> object.add(String.format("0x%X", offset), value));
        return object;
    }

    private static JsonObject sorted(JsonObject object) {
        JsonObject result = new JsonObject();
        new TreeMap<String, JsonElement>(object.asMap()).forEach(result::add);
        return result;
    }

    private static void put(JsonObject object, String key, String value) {
        if (value != null) object.addProperty(key, value);
    }

    static String hex(Address address) {
        return "0x" + Long.toHexString(ExportCode.linear(address)).toUpperCase();
    }
}
