// The EC pass: an ITE EC firmware image (module kind EC, family ite-nds32)
// made ready for a review, before Ghidra's analysis.
//
//   analyzeHeadless <project> <name> -import <image> -processor NDS32:LE:32:default
//       -loader BinaryLoader -loader-baseAddr 0 -preScript ApplyItEc.java <ec-layout.json>
//
// The server (GhidraHost.createEC) reads the image's layout in Swift
// (Packages/ECImage) and writes it, with the register and interrupt maps of
// Skills/ghidra-ec/reference, into the JSON this script reads. The script
// only applies it:
//
// - blocks: `flash` [0, extent) r-x, `eflash_data` [extent,
//   flash_data_end) rw uninitialised, `ram` rw, `regs` rw volatile;
// - functions at the vectors: ResetEntry, Exc_<name>, Isr_Lvl<N> (N is the
//   level the stub loads into r0: vector 9 + N); IsrCommonEntry, the level
//   handlers IsrLevelHandler<N>, IsrDispatch, and one Isr_Irq<NNN> per INTC
//   interrupt (a handler several interrupts share: Isr_IrqShared_<lowest>);
// - labels: Signature, VersionString, DataInitSource/DataInitTarget,
//   IsrLevelTable, IsrIrqTable, main, the registers with data of their width,
//   and the module's known labels.
//
// Nothing semantic beyond that: what a handler does is the review's. The
// last line it prints, `ApplyItEc done`, is what the server checks for.

import java.nio.file.Files;
import java.nio.file.Path;
import java.util.ArrayList;
import java.util.List;
import java.util.Map;
import java.util.TreeMap;

import com.google.gson.JsonArray;
import com.google.gson.JsonElement;
import com.google.gson.JsonObject;
import com.google.gson.JsonParser;

import ghidra.app.cmd.disassemble.DisassembleCommand;
import ghidra.app.script.GhidraScript;
import ghidra.program.model.address.Address;
import ghidra.program.model.address.AddressSet;
import ghidra.program.model.address.AddressSpace;
import ghidra.program.model.data.ArrayDataType;
import ghidra.program.model.data.ByteDataType;
import ghidra.program.model.data.DWordDataType;
import ghidra.program.model.data.DataType;
import ghidra.program.model.data.DataUtilities;
import ghidra.program.model.data.PointerDataType;
import ghidra.program.model.data.StringDataType;
import ghidra.program.model.data.WordDataType;
import ghidra.program.model.listing.CommentType;
import ghidra.program.model.listing.Function;
import ghidra.program.model.mem.Memory;
import ghidra.program.model.mem.MemoryBlock;
import ghidra.program.model.symbol.SourceType;
import ghidra.program.model.symbol.SymbolTable;

public class ApplyItEc extends GhidraScript {
    private AddressSpace space;
    private int functions = 0;
    private int labels = 0;

    @Override
    public void run() throws Exception {
        String[] args = getScriptArgs();
        if (args.length < 1) throw new IllegalArgumentException("ApplyItEc.java <ec-layout.json>");
        JsonObject input = JsonParser.parseString(Files.readString(Path.of(args[0]))).getAsJsonObject();
        space = currentProgram.getAddressFactory().getDefaultAddressSpace();
        Memory memory = currentProgram.getMemory();
        if (args.length > 1 && args[1].equals("post")) {
            // After the analysis: the flash past the image. Made before it,
            // the analysis would reference every constant that falls in the
            // block (the timer's 150000 at 0x15424 = 0x249F0), and what is
            // code is known only now. The server reads what was found.
            // The references through gp first (W9): the analysis makes none
            // from an `addi.gp`.
            JsonObject gp = globalPointer(currentProgram, input.getAsJsonObject("layout"));
            gpPointers(currentProgram, input.getAsJsonObject("layout"), gp);
            println("ApplyItEc gp references: " + gp);
            JsonObject flash = flashPastImage(currentProgram, input);
            println("ApplyItEc flash past the image: " + flash);
            if (args.length > 2) Files.writeString(Path.of(args[2]), flash.toString());
            return;
        }

        // The blocks.
        long extent = input.get("extent").getAsLong();
        MemoryBlock flash = memory.getBlock(at(input.get("flash_base").getAsLong()));
        if (flash == null) throw new IllegalStateException("no block at the flash base");
        flash.setName("flash");
        flash.setRead(true);
        flash.setWrite(false);
        flash.setExecute(true);
        if (flash.getSize() != extent) {
            println("ApplyItEc: the flash block is " + flash.getSize() + " bytes, the extent " + extent);
        }
        JsonArray ram = input.getAsJsonArray("ram");
        MemoryBlock ramBlock = memory.createUninitializedBlock("ram", at(ram.get(0).getAsLong()),
            ram.get(1).getAsLong() - ram.get(0).getAsLong(), false);
        ramBlock.setRead(true);
        ramBlock.setWrite(true);
        ramBlock.setExecute(false);
        JsonArray regs = input.getAsJsonArray("regs");
        MemoryBlock regBlock = memory.createUninitializedBlock("regs", at(regs.get(0).getAsLong()),
            regs.get(1).getAsLong() - regs.get(0).getAsLong(), false);
        regBlock.setRead(true);
        regBlock.setWrite(true);
        regBlock.setExecute(false);
        regBlock.setVolatile(true);

        // The header.
        long signature = input.get("signature").getAsLong();
        long version = input.get("version").getAsLong();
        label(signature, "Signature");
        if (signature != version) {
            data(signature, new ArrayDataType(ByteDataType.dataType, 16, 1));
        }
        label(version, "VersionString");
        // Exactly the printable run (ECChipFamily.version): a terminated
        // string would run on over the code that follows it (0xA0 on IT8227E).
        int versionLength = has(input, "version_length") ? input.get("version_length").getAsInt() : 0;
        if (versionLength > 0) data(version, new StringDataType(), versionLength);

        JsonObject layout = input.getAsJsonObject("layout");
        JsonObject startup = layout.has("startup") && layout.get("startup").isJsonObject()
            ? layout.getAsJsonObject("startup") : null;
        if (startup != null) {
            if (has(startup, "dataSource")) {
                label(startup.get("dataSource").getAsLong(), "DataInitSource");
                label(startup.get("dataTarget").getAsLong(), "DataInitTarget");
                int length = startup.get("dataLength").getAsInt();
                data(startup.get("dataSource").getAsLong(), new ArrayDataType(ByteDataType.dataType, length, 1));
            }
        }

        // The vectors and what they reach.
        for (JsonElement each : layout.getAsJsonArray("vectors")) {
            JsonObject vector = each.getAsJsonObject();
            int index = vector.get("index").getAsInt();
            label(index * 4L, String.format("Vector_%02d", index));
            function(vector.get("target").getAsLong(), vector.get("name").getAsString(), null);
        }
        if (startup != null && has(startup, "main")) function(startup.get("main").getAsLong(), "main", null);
        // gp as the reset code leaves it, before the analysis follows the code.
        println("ApplyItEc gp: " + globalPointer(currentProgram, layout));
        if (has(layout, "commonEntry")) {
            function(layout.get("commonEntry").getAsLong(), "IsrCommonEntry",
                "The entry every interrupt level's stub jumps to, with its level in r0: it calls the level's "
                + "handler from IsrLevelTable.");
        }
        if (has(layout, "levelTable")) {
            label(layout.get("levelTable").getAsLong(), "IsrLevelTable");
            for (JsonElement each : layout.getAsJsonArray("levelHandlers")) {
                JsonObject handler = each.getAsJsonObject();
                data(handler.get("slot").getAsLong(), PointerDataType.dataType);
                function(handler.get("target").getAsLong(), "IsrLevelHandler" + handler.get("number").getAsInt(), null);
            }
        }
        if (has(layout, "dispatcher")) {
            function(layout.get("dispatcher").getAsLong(), "IsrDispatch",
                "Reads the INTC's vector register (IVCT) and calls the handler of interrupt IVCT - 0x10 "
                + "from IsrIrqTable.");
        }
        if (has(layout, "irqTable")) {
            label(layout.get("irqTable").getAsLong(), "IsrIrqTable");
            Map<Long, List<Integer>> byTarget = new TreeMap<>();
            for (JsonElement each : layout.getAsJsonArray("irqHandlers")) {
                JsonObject handler = each.getAsJsonObject();
                data(handler.get("slot").getAsLong(), PointerDataType.dataType);
                byTarget.computeIfAbsent(handler.get("target").getAsLong(), k -> new ArrayList<>())
                    .add(handler.get("number").getAsInt());
            }
            for (Map.Entry<Long, List<Integer>> entry : byTarget.entrySet()) {
                List<Integer> irqs = entry.getValue();
                int first = irqs.get(0);
                String plate;
                String name;
                if (irqs.size() == 1) {
                    name = String.format("Isr_Irq%03d", first);
                    plate = irqPlate(first, input);
                } else {
                    name = String.format("Isr_IrqShared_%03d", first);
                    StringBuilder list = new StringBuilder();
                    for (int irq : irqs) list.append(list.length() == 0 ? "" : ", ").append(irq);
                    plate = "The handler of " + irqs.size() + " INTC interrupts: " + list + ".";
                }
                function(entry.getKey(), name, plate);
            }
        }

        // The registers.
        int registers = 0;
        if (input.has("registers")) {
            for (JsonElement each : input.getAsJsonArray("registers")) {
                JsonObject register = each.getAsJsonObject();
                long address = register.get("address").getAsLong();
                if (!regBlock.contains(at(address))) continue;
                if (getSymbolAt(at(address)) != null && getSymbolAt(at(address)).getSource() == SourceType.IMPORTED) continue;
                label(address, register.get("name").getAsString());
                int width = register.get("width").getAsInt();
                DataType type = width == 4 ? DWordDataType.dataType : width == 2 ? WordDataType.dataType : ByteDataType.dataType;
                data(address, type);
                currentProgram.getListing().setComment(at(address), CommentType.EOL, registerNote(register, moduleChip(input)));
                registers++;
            }
        }

        if (input.has("known_labels")) {
            for (JsonElement each : input.getAsJsonArray("known_labels")) {
                JsonObject known = each.getAsJsonObject();
                label(known.get("address").getAsLong(), known.get("name").getAsString());
            }
        }
        // Calls into bytes the analysis left undecoded: a `jral5` through a
        // register the code builds with sethi/ori, whose target the analysis
        // only learns as a reference once the data laid above no longer
        // covers it (0xA0, called from ResetEntry on IT8227E).
        seedCallTargets(memory);
        JsonObject chipTyped = chipTypes(currentProgram, input);
        println("ApplyItEc chip types: " + chipTyped);
        int based = baseTypes(currentProgram);
        println("ApplyItEc: " + based + " base types in " + BASE_CATEGORY);
        println("ApplyItEc done: " + functions + " functions, " + labels + " labels, " + registers + " registers");
    }

    /**
     * A register's EOL note. With the glossary's words (`block_full`,
     * `block_plain`, `full` from `it83xx-glossary.tsv`) it spells the block
     * out for a reader who does not know the chip, then the register:
     * `ETWD (External Timer and Watchdog): timers outside the processor core,
     * … . ETWD_EWDKEYR: External WDT Key Register. IT8320 name, not verified
     * for IT8227E.` Without them, the form before the glossary: its block, its
     * description, and where the name comes from in brackets. `chip` is the
     * module's own (`moduleChip`): the map is the IT8227E's, so on another
     * chip the note says so and names that chip (`nameOrigin`).
     */
    public static String registerNote(JsonObject register, String chip) {
        String block = register.get("block").getAsString();
        String status = has(register, "status") ? register.get("status").getAsString() : "";
        if (!has(register, "block_full") && !has(register, "full")) {
            String note = block + (has(register, "description") ? ": " + register.get("description").getAsString() : "");
            String from = nameOrigin(status, has(register, "source") ? register.get("source").getAsString() : "", chip);
            return from == null ? note : note + " (" + lowerFirst(from) + ")";
        }
        StringBuilder note = new StringBuilder(block);
        if (has(register, "block_full")) {
            note.append(" (").append(register.get("block_full").getAsString()).append(")");
            if (has(register, "block_plain")) note.append(": ").append(sentence(lowerFirst(register.get("block_plain").getAsString())));
            else note.append(".");
        } else {
            note.append(".");
        }
        String own = has(register, "full") ? register.get("full").getAsString() : null;
        String description = has(register, "description") ? register.get("description").getAsString() : null;
        if (own != null || description != null) {
            note.append(" ").append(register.get("name").getAsString()).append(": ");
            String words = own != null && description != null ? own + "; " + description : own != null ? own : description;
            note.append(sentence(words));
        }
        String from = nameOrigin(status, has(register, "source") ? register.get("source").getAsString() : "", chip);
        if (from != null) note.append(" ").append(sentence(from));
        return note.toString();
    }

    /** The chip the register and IRQ maps are checked for. */
    static final String MAP_CHIP = "IT8227E";
    /** What a note says in place of a chip nobody named. */
    static final String UNNAMED_CHIP = "this module's chip";

    /** The module's own chip, as its name gives it (the host's `module_chip`). */
    static String moduleChip(JsonObject input) {
        return has(input, "module_chip") ? input.get("module_chip").getAsString() : UNNAMED_CHIP;
    }

    /**
     * Where a map's name comes from, by its status, for a module of `chip`;
     * null when the map does not say. What was checked was checked on the
     * map's chip: on any other, the words name both.
     */
    static String nameOrigin(String status, String source, String chip) {
        boolean own = chip.equals(MAP_CHIP);
        if (status.equals("unverified")) {
            return own ? "IT8320 name, not verified for " + MAP_CHIP
                : "IT8320 name from the " + MAP_CHIP + " map, not verified for " + chip;
        }
        if (status.equals("firmware")) {
            return own ? "From the firmware: " + source
                : "Name from the " + MAP_CHIP + " firmware, not verified for " + chip + ": " + source;
        }
        return null;
    }

    /**
     * `text` with the chip a note of another chip's module names put as
     * `chip`: a module renamed since the pass wrote the note still has the
     * pass's own.
     */
    static String forChip(String text, String chip) {
        return text.replaceAll("(from the " + MAP_CHIP + " (?:map|firmware), not verified for )(?:IT\\d{4}[A-Z]*|"
            + UNNAMED_CHIP + ")", "$1" + java.util.regex.Matcher.quoteReplacement(chip));
    }

    /**
     * `text` without the board a carry between firmwares put after an
     * address (`fw 0x239F8 (NM-D711)+0xC`): a note the pass wrote on the
     * source module and the transfer brought over is still the pass's.
     * Both sides of a comparison go through it.
     */
    static String unmarked(String text) {
        return text.replaceAll("(0[xX][0-9A-Fa-f]{4,8}) \\([^()\\s]+\\)", "$1");
    }

    /** `text` as the pass's own notes are compared: the module's chip, no board marks. */
    static String asPass(String text, String chip) {
        return unmarked(forChip(text, chip));
    }

    /** `text` ending in a full stop. */
    static String sentence(String text) {
        String trimmed = text.trim();
        return trimmed.endsWith(".") ? trimmed : trimmed + ".";
    }

    /** `text` with its first letter lowered, unless the first word is an abbreviation (`EC's`, `PC`). */
    static String lowerFirst(String text) {
        if (text.isEmpty() || !Character.isUpperCase(text.charAt(0))) return text;
        String first = text.split("[ ,:;.]", 2)[0];
        if (first.length() > 1 && Character.isUpperCase(first.charAt(1))) return text;
        return Character.toLowerCase(text.charAt(0)) + text.substring(1);
    }

    /**
     * The plate of an ISR that serves one INTC interrupt, one line: the
     * interrupt, the source the IRQ list gives it, the list's description,
     * and where it comes from by the list's status, as a register's EOL note
     * says it. Without `irq_notes` (a build before the IRQ list had them) the
     * older form `(the register map's IT83XX_IRQ_<name>)`.
     */
    public static String irqPlate(int irq, JsonObject input) {
        String key = String.valueOf(irq);
        JsonObject notes = has(input, "irq_notes") ? input.getAsJsonObject("irq_notes") : null;
        if (notes != null && notes.has(key)) {
            JsonObject note = notes.getAsJsonObject(key);
            return irqPlate(irq, note, has(note, "status") ? note.get("status").getAsString() : "", moduleChip(input));
        }
        JsonObject sources = has(input, "irq_sources") ? input.getAsJsonObject("irq_sources") : new JsonObject();
        return olderIrqPlate(irq, sources.has(key) ? sources.get(key).getAsString() : null);
    }

    /** The plate by one entry of the IRQ list, under `status`, for a module of `chip`. */
    static String irqPlate(int irq, JsonObject note, String status, String chip) {
        String name = note.get("name").getAsString();
        String source = has(note, "source") ? note.get("source").getAsString() : "";
        boolean fromFirmware = !source.isEmpty() && !source.startsWith("registers.h");
        String where;
        if (status.equals("firmware")) where = lowerFirst(nameOrigin(status, source, chip));
        else if (status.equals("published")) where = "IT83XX_IRQ_" + name + ", verified for " + MAP_CHIP;
        else where = nameOrigin("unverified", source, chip)
            + (fromFirmware ? "; the note from the firmware: " + source : "");
        return "INTC interrupt " + irq + ", source " + name
            + (has(note, "description") ? ": " + note.get("description").getAsString() : "")
            + " (" + where + ").";
    }

    /** The plate before the IRQ list had notes, or of an interrupt it does not name. */
    static String olderIrqPlate(int irq, String source) {
        return "INTC interrupt " + irq
            + (source != null ? ", source " + source + " (the register map's IT83XX_IRQ_" + source + ")" : "")
            + ".";
    }

    /**
     * Every plate line this pass writes or wrote for interrupt `irq`, from
     * the list's entry and the ones it replaced, under any status: compared
     * whole, so a line a review worded in the pass's form is the review's.
     */
    static java.util.Set<String> passIrqLines(int irq, JsonObject input) {
        String key = String.valueOf(irq);
        java.util.Set<String> lines = new java.util.HashSet<>();
        lines.add(olderIrqPlate(irq, null));
        if (has(input, "irq_sources") && input.getAsJsonObject("irq_sources").has(key)) {
            lines.add(olderIrqPlate(irq, input.getAsJsonObject("irq_sources").get(key).getAsString()));
        }
        List<JsonObject> entries = new ArrayList<>();
        if (has(input, "irq_notes") && input.getAsJsonObject("irq_notes").has(key)) {
            entries.add(input.getAsJsonObject("irq_notes").getAsJsonObject(key));
        }
        if (has(input, "irqs_replaced")) {
            for (JsonElement each : input.getAsJsonArray("irqs_replaced")) {
                if (each.getAsJsonObject().get("irq").getAsInt() == irq) entries.add(each.getAsJsonObject());
            }
        }
        for (JsonObject entry : entries) {
            lines.add(olderIrqPlate(irq, entry.get("name").getAsString()));
            for (String status : new String[] {"unverified", "published", "firmware"}) {
                for (String chip : new String[] {MAP_CHIP, moduleChip(input)}) lines.add(unmarked(irqPlate(irq, entry, status, chip)));
            }
        }
        return lines;
    }

    /**
     * The register labels and the single-interrupt ISR plates this pass
     * placed, brought to the maps as they are now (the owner's
     * `/v1/ec/reapply`, for a project made with an earlier map). What is
     * this pass's own is recognised without a record of the old map:
     *
     * - a register label is the pass's when it is the primary symbol at the
     *   address, IMPORTED (as the pass makes it; a review's label is
     *   USER_DEFINED), and named as the map names that address now or named
     *   it before (`registers` and `registers_replaced`, the `# replaced:`
     *   lines); it is renamed to the first name the map gives the address
     *   now. An address with no symbol gets the label, its data and note.
     *   The EOL note is rewritten when it is empty or, word for word, one
     *   the pass writes or wrote for any of those names (`registerNote`,
     *   under any status, for the map's chip or the module's, in the
     *   glossary's form or the one before it; the board a carry between
     *   firmwares put after an address aside, `unmarked`). The form alone proves
     *   nothing: a review corrects a note by rewording it in that form and
     *   leaves the label as it is.
     * - an ISR plate is the pass's when it is one line and that line is,
     *   word for word (`passIrqLines`, board marks aside); it is replaced. A plate a review
     *   reworded or added lines to is the review's, whole.
     *
     * Anything else at those places was a review's: it stays, listed in
     * `kept` with why. In the caller's transaction; a second run changes
     * nothing.
     */
    public static JsonObject refreshNames(ghidra.program.model.listing.Program program, JsonObject input) {
        JsonObject answer = new JsonObject();
        JsonArray renamed = new JsonArray();
        JsonArray added = new JsonArray();
        JsonArray kept = new JsonArray();
        JsonArray plates = new JsonArray();
        int notes = 0;
        AddressSpace space = program.getAddressFactory().getDefaultAddressSpace();
        String chip = moduleChip(input);
        MemoryBlock regs = program.getMemory().getBlock("regs");
        SymbolTable symbols = program.getSymbolTable();
        ghidra.program.model.listing.Listing listing = program.getListing();
        if (regs != null && has(input, "registers")) {
            // Every name the map gives or gave an address, and the notes the
            // pass wrote for them.
            Map<Long, List<JsonObject>> now = new TreeMap<>();
            Map<Long, List<JsonObject>> ever = new TreeMap<>();
            for (JsonElement each : input.getAsJsonArray("registers")) {
                JsonObject register = each.getAsJsonObject();
                long address = register.get("address").getAsLong();
                now.computeIfAbsent(address, k -> new ArrayList<>()).add(register);
                ever.computeIfAbsent(address, k -> new ArrayList<>()).add(register);
            }
            if (has(input, "registers_replaced")) {
                for (JsonElement each : input.getAsJsonArray("registers_replaced")) {
                    JsonObject register = each.getAsJsonObject();
                    ever.computeIfAbsent(register.get("address").getAsLong(), k -> new ArrayList<>()).add(register);
                }
            }
            for (Map.Entry<Long, List<JsonObject>> entry : now.entrySet()) {
                Address at = space.getAddress(entry.getKey());
                if (!regs.contains(at)) continue;
                JsonObject register = entry.getValue().get(0);
                String name = register.get("name").getAsString();
                java.util.Set<String> names = new java.util.HashSet<>();
                java.util.Set<String> passNotes = new java.util.HashSet<>();
                for (JsonObject was : ever.get(entry.getKey())) {
                    names.add(was.get("name").getAsString());
                    // The notes the pass wrote for this name by any status, in
                    // the glossary's form and in the form before it.
                    for (boolean glossary : new boolean[] {true, false}) {
                        for (String status : new String[] {null, "unverified", "published", "firmware"}) {
                            JsonObject variant = was.deepCopy();
                            variant.remove("status");
                            if (!glossary) {
                                variant.remove("block_full");
                                variant.remove("block_plain");
                                variant.remove("full");
                            }
                            if (status != null) variant.addProperty("status", status);
                            passNotes.add(unmarked(registerNote(variant, MAP_CHIP)));
                            passNotes.add(unmarked(registerNote(variant, chip)));
                        }
                    }
                }
                ghidra.program.model.symbol.Symbol primary = symbols.getPrimarySymbol(at);
                boolean ours;
                try {
                    if (primary == null || primary.isDynamic()) {
                        symbols.createLabel(at, name, SourceType.IMPORTED).setPrimary();
                        int width = register.get("width").getAsInt();
                        DataType type = width == 4 ? DWordDataType.dataType : width == 2 ? WordDataType.dataType : ByteDataType.dataType;
                        try {
                            DataUtilities.createData(program, at, type, -1,
                                DataUtilities.ClearDataMode.CLEAR_ALL_UNDEFINED_CONFLICT_DATA);
                        } catch (Exception e) {
                            // A review's data at the address stays.
                        }
                        JsonObject row = new JsonObject();
                        row.addProperty("address", "0x" + Long.toHexString(entry.getKey()).toUpperCase());
                        row.addProperty("name", name);
                        added.add(row);
                        ours = true;
                    } else if (primary.getName().equals(name)) {
                        ours = primary.getSource() == SourceType.IMPORTED;
                    } else if (primary.getSource() == SourceType.IMPORTED && names.contains(primary.getName())) {
                        JsonObject row = new JsonObject();
                        row.addProperty("address", "0x" + Long.toHexString(entry.getKey()).toUpperCase());
                        row.addProperty("was", primary.getName());
                        row.addProperty("name", name);
                        primary.setName(name, SourceType.IMPORTED);
                        renamed.add(row);
                        ours = true;
                    } else {
                        JsonObject row = new JsonObject();
                        row.addProperty("address", "0x" + Long.toHexString(entry.getKey()).toUpperCase());
                        row.addProperty("name", primary.getName());
                        row.addProperty("map", name);
                        row.addProperty("why", primary.getSource() == SourceType.IMPORTED
                            ? "a name the register map never gave this address" : "a review's name");
                        kept.add(row);
                        ours = false;
                    }
                } catch (Exception error) {
                    JsonObject row = new JsonObject();
                    row.addProperty("address", "0x" + Long.toHexString(entry.getKey()).toUpperCase());
                    row.addProperty("map", name);
                    row.addProperty("why", String.valueOf(error.getMessage()));
                    kept.add(row);
                    continue;
                }
                if (!ours) continue;
                String note = registerNote(register, chip);
                String eol = listing.getComment(CommentType.EOL, at);
                if (note.equals(eol)) continue;
                if (eol == null || passNotes.contains(asPass(eol, chip))) {
                    listing.setComment(at, CommentType.EOL, note);
                    notes++;
                } else {
                    JsonObject row = new JsonObject();
                    row.addProperty("address", "0x" + Long.toHexString(entry.getKey()).toUpperCase());
                    row.addProperty("name", name);
                    row.addProperty("comment", eol);
                    row.addProperty("why", "a comment the pass did not write");
                    kept.add(row);
                }
            }
        }
        // The ISR plates.
        if (has(input, "irq_handlers")) {
            Map<Long, List<Integer>> byTarget = new TreeMap<>();
            for (JsonElement each : input.getAsJsonArray("irq_handlers")) {
                JsonObject handler = each.getAsJsonObject();
                byTarget.computeIfAbsent(handler.get("target").getAsLong(), k -> new ArrayList<>())
                    .add(handler.get("number").getAsInt());
            }
            for (Map.Entry<Long, List<Integer>> entry : byTarget.entrySet()) {
                if (entry.getValue().size() != 1) continue;
                int irq = entry.getValue().get(0);
                Function function = program.getFunctionManager().getFunctionAt(space.getAddress(entry.getKey()));
                if (function == null) continue;
                String plate = irqPlate(irq, input);
                String old = function.getComment();
                String first = old == null ? null : old.split("\n", 2)[0];
                if (plate.equals(first)) continue;
                JsonObject row = new JsonObject();
                row.addProperty("address", "0x" + Long.toHexString(entry.getKey()).toUpperCase());
                row.addProperty("irq", irq);
                row.addProperty("function", function.getName());
                if (first != null && old.indexOf('\n') < 0 && passIrqLines(irq, input).contains(asPass(first, chip))) {
                    function.setComment(plate);
                    row.addProperty("was", first);
                    plates.add(row);
                } else {
                    row.addProperty("plate", first == null ? "" : first);
                    row.addProperty("why", first == null ? "the plate was removed in a review" : "a review's plate");
                    kept.add(row);
                }
            }
        }
        answer.addProperty("registers_renamed", renamed.size());
        answer.addProperty("registers_added", added.size());
        answer.addProperty("register_notes_refreshed", notes);
        answer.addProperty("isr_plates_refreshed", plates.size());
        answer.add("register_renames", renamed);
        answer.add("register_labels_added", added);
        answer.add("isr_plates", plates);
        answer.add("kept", kept);
        return answer;
    }

    /**
     * The parts of the layout the pass places — the INTC dispatcher's
     * interrupt table, its slots and handlers, and the `.data` copy's source
     * and target — added to a project made before the layout reader saw them
     * (`ec/reapply`, NM-D711). It only adds: a label goes where the address
     * has none but Ghidra's own, a slot or the source is typed where its
     * bytes are undefined, and a handler is named, with the pass's plate,
     * only while its name is Ghidra's own. Anything a review gave stays, and
     * is listed under `layout_kept` with the reason.
     */
    public static JsonObject layoutAdditions(ghidra.program.model.listing.Program program, JsonObject layout,
                                              JsonObject input)
            throws Exception {
        JsonObject answer = new JsonObject();
        JsonArray labels = new JsonArray();
        JsonArray typed = new JsonArray();
        JsonArray named = new JsonArray();
        JsonArray kept = new JsonArray();
        AddressSpace space = program.getAddressFactory().getDefaultAddressSpace();
        SymbolTable symbols = program.getSymbolTable();
        ghidra.program.model.listing.Listing listing = program.getListing();
        java.util.function.BiConsumer<Long, String> label = (offset, name) -> {
            Address at = space.getAddress(offset);
            ghidra.program.model.symbol.Symbol primary = symbols.getPrimarySymbol(at);
            if (primary != null && primary.getName().equals(name)) return;
            if (primary == null || primary.isDynamic() || primary.getSource() == SourceType.DEFAULT) {
                try {
                    symbols.createLabel(at, name, SourceType.IMPORTED).setPrimary();
                    labels.add(row(offset, name, null));
                } catch (Exception error) {
                    kept.add(row(offset, name, String.valueOf(error.getMessage())));
                }
            } else {
                kept.add(row(offset, name, "a review's name: " + primary.getName()));
            }
        };
        java.util.function.BiConsumer<Long, DataType> type = (offset, dataType) -> {
            Address at = space.getAddress(offset);
            ghidra.program.model.listing.Data data = listing.getDataAt(at);
            if (data != null && data.isDefined()) {
                // Ghidra's own `undefined *` is the pass's pointer, at its
                // fixed size: the same type, nothing to report.
                boolean samePointer = dataType instanceof PointerDataType
                    && data.getDataType() instanceof ghidra.program.model.data.Pointer pointer
                    && (pointer.getDataType() == null
                        || pointer.getDataType() instanceof ghidra.program.model.data.Undefined
                        || pointer.getDataType() == ghidra.program.model.data.DataType.DEFAULT);
                if (!samePointer && !data.getDataType().isEquivalent(dataType)) {
                    kept.add(row(offset, dataType.getName(), "a review's data: " + data.getDataType().getName()));
                }
                return;
            }
            if (listing.getInstructionAt(at) != null) {
                kept.add(row(offset, dataType.getName(), "an instruction"));
                return;
            }
            try {
                DataUtilities.createData(program, at, dataType, -1,
                    DataUtilities.ClearDataMode.CLEAR_ALL_UNDEFINED_CONFLICT_DATA);
                typed.add(row(offset, dataType.getName(), null));
            } catch (Exception error) {
                kept.add(row(offset, dataType.getName(), String.valueOf(error.getMessage())));
            }
        };

        JsonObject startup = layout.has("startup") && layout.get("startup").isJsonObject()
            ? layout.getAsJsonObject("startup") : null;
        if (startup != null && has(startup, "dataSource") && has(startup, "dataTarget") && has(startup, "dataLength")) {
            long source = startup.get("dataSource").getAsLong();
            label.accept(source, "DataInitSource");
            label.accept(startup.get("dataTarget").getAsLong(), "DataInitTarget");
            type.accept(source, new ArrayDataType(ByteDataType.dataType, startup.get("dataLength").getAsInt(), 1));
        }
        if (has(layout, "irqTable") && layout.has("irqHandlers")) {
            label.accept(layout.get("irqTable").getAsLong(), "IsrIrqTable");
            Map<Long, List<Integer>> byTarget = new TreeMap<>();
            for (JsonElement each : layout.getAsJsonArray("irqHandlers")) {
                JsonObject handler = each.getAsJsonObject();
                type.accept(handler.get("slot").getAsLong(), PointerDataType.dataType);
                byTarget.computeIfAbsent(handler.get("target").getAsLong(), k -> new ArrayList<>())
                    .add(handler.get("number").getAsInt());
            }
            for (Map.Entry<Long, List<Integer>> entry : byTarget.entrySet()) {
                List<Integer> irqs = entry.getValue();
                int first = irqs.get(0);
                String name;
                String plate;
                if (irqs.size() == 1) {
                    name = String.format("Isr_Irq%03d", first);
                    plate = irqPlate(first, input);
                } else {
                    name = String.format("Isr_IrqShared_%03d", first);
                    StringBuilder list = new StringBuilder();
                    for (int irq : irqs) list.append(list.length() == 0 ? "" : ", ").append(irq);
                    plate = "The handler of " + irqs.size() + " INTC interrupts: " + list + ".";
                }
                Address entryAddress = space.getAddress(entry.getKey());
                Function function = program.getFunctionManager().getFunctionAt(entryAddress);
                if (function == null) {
                    if (listing.getInstructionAt(entryAddress) == null) {
                        new DisassembleCommand(new AddressSet(entryAddress), null, true).applyTo(program);
                    }
                    ghidra.app.cmd.function.CreateFunctionCmd create =
                        new ghidra.app.cmd.function.CreateFunctionCmd(entryAddress);
                    if (!create.applyTo(program)) {
                        kept.add(row(entry.getKey(), name, "no function could be made: " + create.getStatusMsg()));
                        continue;
                    }
                    function = program.getFunctionManager().getFunctionAt(entryAddress);
                }
                if (function.getName().equals(name)) continue;
                if (function.getSymbol().getSource() != SourceType.DEFAULT) {
                    kept.add(row(entry.getKey(), name, "a review's name: " + function.getName()));
                    continue;
                }
                function.setName(name, SourceType.IMPORTED);
                if (function.getComment() == null) function.setComment(plate);
                named.add(row(entry.getKey(), name, null));
            }
        }
        answer.add("layout_labels", labels);
        answer.add("layout_typed", typed);
        answer.add("layout_named", named);
        answer.add("layout_kept", kept);
        return answer;
    }

    private static JsonObject row(long offset, String name, String why) {
        JsonObject row = new JsonObject();
        row.addProperty("address", "0x" + Long.toHexString(offset).toUpperCase());
        row.addProperty("name", name);
        if (why != null) row.addProperty("why", why);
        return row;
    }

    /**
     * Where the EDK2-style base types of an EC program live: the root, where
     * a review's own `typedef unsigned char UINT8;` lands too, so the two are
     * one type and not `/UINT8` beside another `UINT8` the parser cannot
     * choose between.
     */
    /**
     * `gp` over the whole program: the value the reset code gives it before
     * main (the layout's `startup.globalPointer`, read in Swift), so a
     * gp-relative access reads as the address it reaches. Only while no
     * instruction past the reset code writes gp: one that does means gp is
     * not one value, and the context is left as it is, the writers named.
     * Before the analysis there are no instructions to ask, and the value
     * is set; `/v1/ec/reapply` runs it again on the analysed program.
     */
    public static JsonObject globalPointer(ghidra.program.model.listing.Program program, JsonObject layout) {
        JsonObject answer = new JsonObject();
        JsonObject startup = layout != null && layout.has("startup") && layout.get("startup").isJsonObject()
            ? layout.getAsJsonObject("startup") : null;
        if (startup == null || !has(startup, "globalPointer")) {
            answer.addProperty("gp", "the reset code sets no constant gp");
            return answer;
        }
        long value = startup.get("globalPointer").getAsLong();
        long reset = has(startup, "resetEntry") ? startup.get("resetEntry").getAsLong() : 0;
        ghidra.program.model.lang.Register gp = program.getRegister("gp");
        if (gp == null) gp = program.getRegister("r29");
        if (gp == null) {
            answer.addProperty("gp", "the language has no gp register");
            return answer;
        }
        var resetFunction = program.getFunctionManager().getFunctionContaining(
            program.getAddressFactory().getDefaultAddressSpace().getAddress(reset));
        JsonArray writers = new JsonArray();
        for (var instruction : program.getListing().getInstructions(true)) {
            boolean writes = false;
            for (Object result : instruction.getResultObjects()) {
                if (result instanceof ghidra.program.model.lang.Register written
                        && (written.equals(gp) || written.getBaseRegister().equals(gp.getBaseRegister()))) {
                    writes = true;
                }
            }
            if (!writes) continue;
            // `pop25` and `lmw` give gp back what the function's `push25` or
            // the interrupt entry's `smw` saved: the same value, not a new one
            // (NM-D711: 602 pop25, one lmw.bim at 0x482).
            String mnemonic = instruction.getMnemonicString().toLowerCase();
            if (mnemonic.startsWith("pop25") || mnemonic.startsWith("lmw")) continue;
            long at = instruction.getAddress().getOffset();
            boolean inReset = resetFunction != null ? resetFunction.getBody().contains(instruction.getAddress())
                : at >= reset && at < reset + 0x400;
            if (!inReset) writers.add(String.format("0x%X %s", at, instruction));
        }
        answer.addProperty("gp_value", String.format("0x%X", value));
        if (writers.size() > 0) {
            answer.add("gp_writers", writers);
            answer.addProperty("gp", "left as it is: code past the reset code writes gp");
            return answer;
        }
        var context = program.getProgramContext();
        int blocks = 0;
        for (var block : program.getMemory().getBlocks()) {
            if (!block.isExecute()) continue;
            try {
                context.setValue(gp, block.getStart(), block.getEnd(), java.math.BigInteger.valueOf(value));
                blocks++;
            } catch (ghidra.program.model.listing.ContextChangeException e) {
                answer.addProperty("gp", "not set: " + e.getMessage());
                return answer;
            }
        }
        answer.addProperty("gp", "set over " + blocks + " code block(s)");
        GpReferences step = new GpReferences(program, gp, value, answer);
        step.direct();
        step.answered();
        return answer;
    }

    /**
     * The second half of W9, after the switches are joined (W8): what the cases
     * hold, and the accesses through a pointer made from gp. Nothing where
     * `globalPointer` left gp as it was.
     */
    public static void gpPointers(ghidra.program.model.listing.Program program, JsonObject layout, JsonObject answer) {
        if (!answer.has("gp_references")) return;
        long value = layout.getAsJsonObject("startup").get("globalPointer").getAsLong();
        var gp = program.getRegister("gp");
        GpReferences step = new GpReferences(program, gp != null ? gp : program.getRegister("r29"), value, answer);
        step.direct();
        step.pointers();
        step.answered();
    }

    /**
     * TOOL_CONTRACTS §18 W9: a program analysed before gp had its value holds
     * references to the bare displacement of its gp-relative instructions
     * (NM-D562: `lwi.gp a0,[+ 0x14bc]` referred to 0x14BC, code, instead of
     * 0x814BC), or none where the displacement is small. Those the analysis
     * made go to the address reached, and a missing one is added. The writers
     * of gp are looked for before `ecReapply` decodes standby sites and switch
     * cases: one that shows only in that code is told by the next call.
     */
    static final class GpReferences {
        private static final String NOT_THE_ANALYSIS = "not the analysis's: made by a review or an import";
        private static final String OUTSIDE = "the address lies outside the program's memory";

        private final ghidra.program.model.listing.Program program;
        private final ghidra.program.model.lang.Register gp;
        private final long value;
        private final JsonObject answer;
        private final ghidra.program.model.symbol.ReferenceManager references;
        private final AddressSpace space;
        private final JsonArray moved, kept, loops;
        /** The registers a call keeps, by offset. */
        private final java.util.Set<Long> preserved = new java.util.HashSet<>();

        GpReferences(ghidra.program.model.listing.Program program, ghidra.program.model.lang.Register gp, long value, JsonObject answer) {
            this.program = program;
            this.gp = gp;
            this.value = value;
            this.answer = answer;
            references = program.getReferenceManager();
            space = program.getAddressFactory().getDefaultAddressSpace();
            moved = answer.has("gp_references") ? answer.getAsJsonArray("gp_references") : new JsonArray();
            kept = answer.has("gp_references_kept") ? answer.getAsJsonArray("gp_references_kept") : new JsonArray();
            loops = new JsonArray();
            var convention = program.getCompilerSpec().getDefaultCallingConvention();
            if (convention != null) {
                for (var each : convention.getUnaffectedList()) if (each.isRegister()) preserved.add(each.getOffset());
            }
        }

        void answered() {
            answer.add("gp_references", moved);
            if (kept.size() > 0) answer.add("gp_references_kept", kept);
            if (loops.size() > 0) answer.add("gp_loops", loops);
        }

        // MARK: - The instruction's own displacement

        void direct() {
            if (value == 0) return;
            for (var instruction : program.getListing().getInstructions(true)) {
                Long displacement = null;
                ghidra.program.model.symbol.RefType access = null;
                for (var op : instruction.getPcode()) {
                    int code = op.getOpcode();
                    if (code == ghidra.program.model.pcode.PcodeOp.LOAD) access = ghidra.program.model.symbol.RefType.READ;
                    if (code == ghidra.program.model.pcode.PcodeOp.STORE) access = ghidra.program.model.symbol.RefType.WRITE;
                    if (code != ghidra.program.model.pcode.PcodeOp.INT_ADD || !op.getInput(1).isConstant()) continue;
                    if (isGp(op.getInput(0))) displacement = op.getInput(1).getOffset() & 0xFFFFFFFFL;
                }
                if (displacement == null) continue;
                // `addi gp,gp,imm` in the reset code: gp has not its value yet.
                boolean writesGp = false;
                for (Object result : instruction.getResultObjects()) {
                    writesGp |= result instanceof ghidra.program.model.lang.Register written
                        && written.getBaseRegister().equals(gp.getBaseRegister());
                }
                if (writesGp) continue;
                long reached = (value + displacement) & 0xFFFFFFFFL;
                if (!program.getMemory().contains(space.getAddress(reached))) {
                    keep(row(instruction, analysed(instruction, displacement).isEmpty() ? null : displacement, reached, null), OUTSIDE);
                    continue;
                }
                for (var reference : analysed(instruction, displacement)) move(instruction, reference, reached, access, null, false);
                add(instruction, reached, access, null, false);
            }
        }

        private boolean isGp(ghidra.program.model.pcode.Varnode node) {
            return node.isRegister() && node.getAddress().equals(gp.getAddress());
        }

        // MARK: - One reference

        private JsonObject row(ghidra.program.model.listing.Instruction instruction, Long was, Long address, java.util.Set<Long> through) {
            JsonObject row = new JsonObject();
            row.addProperty("from", hex(instruction.getAddress().getOffset()));
            if (was != null) row.addProperty("was", hex(was));
            if (address != null) row.addProperty("address", hex(address));
            Function function = program.getFunctionManager().getFunctionContaining(instruction.getAddress());
            if (function != null) {
                row.addProperty("function", hex(function.getEntryPoint().getOffset()));
                if (function.getSymbol().getSource() == SourceType.USER_DEFINED || ExportCode.reviewPlate(function) != null
                    || ExportCode.stepComments(function) > 0) row.addProperty("reviewed", true);
            }
            if (was != null) {
                var named = program.getSymbolTable().getPrimarySymbol(space.getAddress(was));
                if (named != null && named.getSource() == SourceType.USER_DEFINED) row.addProperty("was_name", named.getName());
            }
            if (through != null) {
                JsonArray makers = new JsonArray();
                for (long each : through) makers.add(hex(each));
                row.add("through", makers);
            }
            return row;
        }

        private static String hex(long offset) { return String.format("0x%X", offset); }

        private void keep(JsonObject row, String why) {
            row.addProperty("why", why);
            if (!kept.contains(row)) kept.add(row);
        }

        /** The instruction's references to the bare `displacement`, whoever made them. */
        private List<ghidra.program.model.symbol.Reference> analysed(ghidra.program.model.listing.Instruction instruction, long displacement) {
            List<ghidra.program.model.symbol.Reference> found = new ArrayList<>();
            for (var each : instruction.getReferencesFrom()) {
                if (each.isMemoryReference() && !each.getReferenceType().isFlow()
                    && each.getToAddress().equals(space.getAddress(displacement))) found.add(each);
            }
            return found;
        }

        private static boolean made(ghidra.program.model.symbol.Reference reference) {
            return reference.getSource() == SourceType.ANALYSIS || reference.getSource() == SourceType.DEFAULT;
        }

        private boolean refers(ghidra.program.model.listing.Instruction instruction, long address) {
            for (var each : references.getReferencesFrom(instruction.getAddress())) {
                if (each.getToAddress().equals(space.getAddress(address))) return true;
            }
            return false;
        }

        private void move(ghidra.program.model.listing.Instruction instruction, ghidra.program.model.symbol.Reference reference, long reached,
                          ghidra.program.model.symbol.RefType access, java.util.Set<Long> through, boolean loop) {
            JsonObject row = row(instruction, reference.getToAddress().getOffset(), reached, through);
            if (loop) row.addProperty("loop", true);
            if (!made(reference)) {
                keep(row, NOT_THE_ANALYSIS);
                return;
            }
            int operand = reference.getOperandIndex();
            references.delete(reference);
            if (!refers(instruction, reached)) {
                references.addMemoryReference(instruction.getAddress(), space.getAddress(reached),
                    access != null ? access : reference.getReferenceType(), SourceType.ANALYSIS, operand);
            }
            moved.add(row);
        }

        private void add(ghidra.program.model.listing.Instruction instruction, long reached,
                         ghidra.program.model.symbol.RefType access, java.util.Set<Long> through, boolean loop) {
            if (refers(instruction, reached)) return;
            int operand = operand(instruction, access != null);
            references.addMemoryReference(instruction.getAddress(), space.getAddress(reached),
                access != null ? access : ghidra.program.model.symbol.RefType.DATA, SourceType.ANALYSIS, operand);
            JsonObject row = row(instruction, null, reached, through);
            row.addProperty("added", true);
            if (loop) row.addProperty("loop", true);
            moved.add(row);
        }

        /** The operand that says the address: `[a1 + 0x4]`, or the second of `lwi.bi a0,[a1],0x4`; an `addi.gp` prints none. */
        private static int operand(ghidra.program.model.listing.Instruction instruction, boolean access) {
            int count = instruction.getNumOperands();
            for (int each = 0; access && each < count; each++) {
                if (instruction.getDefaultOperandRepresentation(each).contains("[")) return each;
            }
            if (access && count > 1) return 1;
            return !access && count > 0 ? count - 1 : ghidra.program.model.symbol.Reference.MNEMONIC;
        }

        // MARK: - Through a pointer

        /** More values than this of one register are not followed one by one. */
        private static final int FEW = 8;

        /**
         * What a register may hold: known values, each with the instructions
         * that took it from gp (none: a constant of the code), and whether
         * some way gives another (`other`), more than `FEW` were met (`many`),
         * or one from gp is no longer known (`lost`, by the instructions).
         */
        private record Held(TreeMap<Long, java.util.TreeSet<Long>> known, boolean other, boolean many, java.util.TreeSet<Long> lost) {
            static Held of(long value, Long maker) {
                TreeMap<Long, java.util.TreeSet<Long>> known = new TreeMap<>();
                known.put(value & 0xFFFFFFFFL, maker == null ? new java.util.TreeSet<>() : new java.util.TreeSet<>(List.of(maker)));
                return new Held(known, false, false, new java.util.TreeSet<>());
            }

            java.util.TreeSet<Long> makers() {
                java.util.TreeSet<Long> all = new java.util.TreeSet<>();
                for (var each : known.values()) all.addAll(each);
                return all;
            }

            /** The known values that come from gp. */
            java.util.TreeSet<Long> addresses() {
                java.util.TreeSet<Long> all = new java.util.TreeSet<>();
                for (var each : known.entrySet()) if (!each.getValue().isEmpty()) all.add(each.getKey());
                return all;
            }

            boolean settled() { return !other && !many && lost.isEmpty(); }

            /** Whether both hold the same values, whoever made them. */
            boolean same(Held each) {
                return known.keySet().equals(each.known.keySet()) && other == each.other && many == each.many
                    && lost.isEmpty() == each.lost.isEmpty();
            }

            /** Either: only grows, so a loop ends. */
            Held or(Held each) {
                TreeMap<Long, java.util.TreeSet<Long>> all = new TreeMap<>();
                for (var one : known.entrySet()) all.put(one.getKey(), new java.util.TreeSet<>(one.getValue()));
                boolean more = many || each.many;
                java.util.TreeSet<Long> gone = new java.util.TreeSet<>(lost);
                gone.addAll(each.lost);
                for (var one : each.known.entrySet()) {
                    var held = all.get(one.getKey());
                    if (held != null) held.addAll(one.getValue());
                    else if (all.size() < FEW) all.put(one.getKey(), new java.util.TreeSet<>(one.getValue()));
                    else more = true;
                }
                return new Held(all, other || each.other, more, gone);
            }
        }

        private static final Held OTHER = new Held(new TreeMap<>(), true, false, new java.util.TreeSet<>());

        private static Held computed(int code, Held left, Held right) {
            boolean keepsPointer = switch (code) {
                case ghidra.program.model.pcode.PcodeOp.INT_ADD, ghidra.program.model.pcode.PcodeOp.INT_SUB,
                    ghidra.program.model.pcode.PcodeOp.INT_OR, ghidra.program.model.pcode.PcodeOp.INT_AND -> true;
                case ghidra.program.model.pcode.PcodeOp.INT_XOR, ghidra.program.model.pcode.PcodeOp.INT_LEFT,
                    ghidra.program.model.pcode.PcodeOp.INT_RIGHT, ghidra.program.model.pcode.PcodeOp.INT_MULT -> false;
                default -> throw new IllegalArgumentException("not computed: " + code);
            };
            boolean other = left.other || right.other, many = left.many || right.many;
            java.util.TreeSet<Long> lost = new java.util.TreeSet<>();
            if (keepsPointer) {
                lost.addAll(left.lost);
                lost.addAll(right.lost);
                if (right.other) lost.addAll(left.makers());
                if (left.other) lost.addAll(right.makers());
            }
            Held all = new Held(new TreeMap<>(), other, many, lost);
            for (var one : left.known.entrySet()) {
                for (var two : right.known.entrySet()) {
                    boolean both = !one.getValue().isEmpty() && !two.getValue().isEmpty();
                    boolean pointer = !one.getValue().isEmpty() || !two.getValue().isEmpty();
                    if (both || pointer && !keepsPointer) {
                        all = all.or(OTHER);
                        continue;
                    }
                    long a = one.getKey(), b = two.getKey();
                    long result = switch (code) {
                        case ghidra.program.model.pcode.PcodeOp.INT_ADD -> a + b;
                        case ghidra.program.model.pcode.PcodeOp.INT_SUB -> a - b;
                        case ghidra.program.model.pcode.PcodeOp.INT_OR -> a | b;
                        case ghidra.program.model.pcode.PcodeOp.INT_AND -> a & b;
                        case ghidra.program.model.pcode.PcodeOp.INT_XOR -> a ^ b;
                        case ghidra.program.model.pcode.PcodeOp.INT_LEFT -> b > 31 ? 0 : a << b;
                        case ghidra.program.model.pcode.PcodeOp.INT_RIGHT -> b > 31 ? 0 : a >>> b;
                        default -> a * b;
                    };
                    java.util.TreeSet<Long> makers = new java.util.TreeSet<>(one.getValue());
                    makers.addAll(two.getValue());
                    TreeMap<Long, java.util.TreeSet<Long>> known = new TreeMap<>();
                    known.put(result & 0xFFFFFFFFL, makers);
                    all = all.or(new Held(known, false, false, new java.util.TreeSet<>()));
                }
            }
            return all;
        }

        /** One load or store: what its address may be. */
        private record Access(ghidra.program.model.symbol.RefType type, Held address) { }

        /** A function's instructions, the ways between them and its loops. */
        private final class Flow {
            final List<ghidra.program.model.listing.Instruction> instructions = new ArrayList<>();
            final List<ghidra.program.model.pcode.PcodeOp[]> code = new ArrayList<>();
            final List<int[]> next = new ArrayList<>();
            /** The place of each in reverse postorder; those no way reaches have none. */
            final int[] order;
            /** Each edge back to a loop's head, `from, to`, and the instructions of its loop. */
            final List<int[]> back = new ArrayList<>();
            final List<java.util.BitSet> bodies = new ArrayList<>();
            private final Map<java.util.BitSet, List<Map<Long, Held>>> solved = new java.util.HashMap<>();

            Flow(Function function) {
                Map<Address, Integer> index = new java.util.HashMap<>();
                for (var each : program.getListing().getInstructions(function.getBody(), true)) {
                    index.put(each.getAddress(), instructions.size());
                    instructions.add(each);
                    code.add(each.getPcode());
                }
                for (var each : instructions) {
                    java.util.TreeSet<Integer> ways = new java.util.TreeSet<>();
                    Address through = each.getFallThrough();
                    if (through != null && index.containsKey(through)) ways.add(index.get(through));
                    if (!each.getFlowType().isCall()) {
                        for (Address to : each.getFlows()) if (index.containsKey(to)) ways.add(index.get(to));
                    }
                    for (var reference : each.getReferencesFrom()) {
                        if (reference.getReferenceType().isJump() && index.containsKey(reference.getToAddress())) {
                            ways.add(index.get(reference.getToAddress()));
                        }
                    }
                    next.add(ways.stream().mapToInt(Integer::intValue).toArray());
                }
                order = new int[instructions.size()];
                java.util.Arrays.fill(order, -1);
                Integer entry = index.get(function.getEntryPoint());
                if (entry != null) walk(entry);
            }

            private int entry = -1;

            private void walk(int first) {
                entry = first;
                int[] state = new int[instructions.size()], at = new int[instructions.size()];
                java.util.ArrayDeque<Integer> stack = new java.util.ArrayDeque<>();
                List<Integer> done = new ArrayList<>();
                stack.push(first);
                state[first] = 1;
                while (!stack.isEmpty()) {
                    int each = stack.peek();
                    if (at[each] < next.get(each).length) {
                        int to = next.get(each)[at[each]++];
                        if (state[to] == 1) back.add(new int[] { each, to });
                        else if (state[to] == 0) {
                            state[to] = 1;
                            stack.push(to);
                        }
                    } else {
                        state[each] = 2;
                        done.add(stack.pop());
                    }
                }
                for (int each = 0; each < done.size(); each++) order[done.get(each)] = done.size() - 1 - each;
                List<List<Integer>> before = new ArrayList<>();
                for (int each = 0; each < instructions.size(); each++) before.add(new ArrayList<>());
                for (int each : done) for (int to : next.get(each)) before.get(to).add(each);
                for (int[] edge : back) {
                    java.util.BitSet body = new java.util.BitSet();
                    body.set(edge[1]);
                    java.util.ArrayDeque<Integer> open = new java.util.ArrayDeque<>(List.of(edge[0]));
                    while (!open.isEmpty()) {
                        int each = open.pop();
                        if (body.get(each)) continue;
                        body.set(each);
                        open.addAll(before.get(each));
                    }
                    bodies.add(body);
                }
                // Two edges back to one head are one loop (`continue`).
                for (int one = 0; one < back.size(); one++) {
                    for (int two = 0; two < one; two++) {
                        if (back.get(one)[1] != back.get(two)[1]) continue;
                        bodies.get(two).or(bodies.get(one));
                        bodies.set(one, bodies.get(two));
                        break;
                    }
                }
            }

            /** The edges back of the loops that hold instruction `at`. */
            java.util.BitSet around(int at) {
                java.util.BitSet edges = new java.util.BitSet();
                for (int each = 0; each < back.size(); each++) if (bodies.get(each).get(at)) edges.set(each);
                return edges;
            }

            java.util.BitSet every() {
                java.util.BitSet edges = new java.util.BitSet();
                edges.set(0, back.size());
                return edges;
            }

            /** What the registers hold before each instruction, the edges `cut` not taken. */
            List<Map<Long, Held>> before(java.util.BitSet cut) {
                var known = solved.get(cut);
                if (known != null) return known;
                List<Map<Long, Held>> held = new ArrayList<>(java.util.Collections.nCopies(instructions.size(), null));
                int[] byOrder = new int[instructions.size()];
                for (int each = 0; each < order.length; each++) if (order[each] >= 0) byOrder[order[each]] = each;
                java.util.BitSet open = new java.util.BitSet();
                if (entry >= 0) {
                    held.set(entry, new java.util.HashMap<>());
                    open.set(order[entry]);
                }
                while (!open.isEmpty()) {
                    int place = open.nextSetBit(0), each = byOrder[place];
                    open.clear(place);
                    Map<Long, Held> after = new java.util.HashMap<>(held.get(each));
                    run(each, after, null);
                    for (int to : next.get(each)) {
                        if (isCut(each, to, cut)) continue;
                        Map<Long, Held> there = held.get(to), joined = there == null ? after : join(there, after);
                        if (joined.equals(there)) continue;
                        held.set(to, joined);
                        open.set(order[to]);
                    }
                }
                solved.put(cut, held);
                return held;
            }

            private boolean isCut(int from, int to, java.util.BitSet cut) {
                for (int each = cut.nextSetBit(0); each >= 0; each = cut.nextSetBit(each + 1)) {
                    if (back.get(each)[0] == from && back.get(each)[1] == to) return true;
                }
                return false;
            }

            private Map<Long, Held> join(Map<Long, Held> there, Map<Long, Held> after) {
                Map<Long, Held> all = new java.util.HashMap<>();
                java.util.Set<Long> registers = new java.util.HashSet<>(there.keySet());
                registers.addAll(after.keySet());
                for (long each : registers) {
                    Held either = there.getOrDefault(each, OTHER).or(after.getOrDefault(each, OTHER));
                    if (!either.equals(OTHER)) all.put(each, either);
                }
                return all;
            }

            List<Access> accesses(int at, java.util.BitSet cut) {
                List<Access> met = new ArrayList<>();
                var held = before(cut).get(at);
                if (held != null) run(at, new java.util.HashMap<>(held), met);
                return met;
            }

            /** One instruction over `registers`; its loads and stores into `met`. */
            private void run(int at, Map<Long, Held> registers, List<Access> met) {
                var instruction = instructions.get(at);
                Map<ghidra.program.model.pcode.Varnode, Held> parts = new java.util.HashMap<>();
                // Past a branch inside the instruction (`cmovz`) a write may not happen.
                boolean perhaps = false;
                for (var op : code.get(at)) {
                    int kind = op.getOpcode();
                    if (kind == ghidra.program.model.pcode.PcodeOp.CBRANCH || kind == ghidra.program.model.pcode.PcodeOp.BRANCH) perhaps = true;
                    if (met != null && kind == ghidra.program.model.pcode.PcodeOp.LOAD) {
                        met.add(new Access(ghidra.program.model.symbol.RefType.READ, read(op.getInput(1), at, registers, parts)));
                    }
                    if (met != null && kind == ghidra.program.model.pcode.PcodeOp.STORE) {
                        met.add(new Access(ghidra.program.model.symbol.RefType.WRITE, read(op.getInput(1), at, registers, parts)));
                    }
                    var output = op.getOutput();
                    if (output == null) continue;
                    Held result = switch (kind) {
                        case ghidra.program.model.pcode.PcodeOp.COPY -> read(op.getInput(0), at, registers, parts);
                        case ghidra.program.model.pcode.PcodeOp.INT_ADD, ghidra.program.model.pcode.PcodeOp.INT_SUB,
                            ghidra.program.model.pcode.PcodeOp.INT_OR, ghidra.program.model.pcode.PcodeOp.INT_AND,
                            ghidra.program.model.pcode.PcodeOp.INT_XOR, ghidra.program.model.pcode.PcodeOp.INT_LEFT,
                            ghidra.program.model.pcode.PcodeOp.INT_RIGHT, ghidra.program.model.pcode.PcodeOp.INT_MULT ->
                            output.getSize() != 4 ? OTHER
                                : computed(kind, read(op.getInput(0), at, registers, parts), read(op.getInput(1), at, registers, parts));
                        default -> OTHER;
                    };
                    if (!output.isRegister()) {
                        parts.put(output, result);
                        continue;
                    }
                    long base = output.getOffset() & ~3L;
                    if (output.getSize() != 4 || base != output.getOffset()) result = OTHER;
                    if (perhaps) result = registers.getOrDefault(base, OTHER).or(result);
                    if (result.equals(OTHER)) registers.remove(base); else registers.put(base, result);
                }
                if (instruction.getFlowType().isCall()) registers.keySet().retainAll(preserved);
            }

            private Held read(ghidra.program.model.pcode.Varnode node, int at, Map<Long, Held> registers,
                              Map<ghidra.program.model.pcode.Varnode, Held> parts) {
                if (node.isConstant()) return Held.of(node.getOffset(), null);
                if (isGp(node)) return Held.of(value, instructions.get(at).getAddress().getOffset());
                if (node.getSize() != 4) return OTHER;
                return node.isRegister() ? registers.getOrDefault(node.getOffset(), OTHER) : parts.getOrDefault(node, OTHER);
            }
        }

        void pointers() {
            if (value == 0) return;
            for (var function : program.getFunctionManager().getFunctions(true)) {
                if (makesPointer(function)) pointers(new Flow(function));
            }
        }

        /** Whether an instruction of `function` takes an address from gp into a register, or adds a register to gp. */
        private boolean makesPointer(Function function) {
            for (var instruction : program.getListing().getInstructions(function.getBody(), true)) {
                boolean reads = false, access = false, indexed = false;
                for (var op : instruction.getPcode()) {
                    access |= op.getOpcode() == ghidra.program.model.pcode.PcodeOp.LOAD || op.getOpcode() == ghidra.program.model.pcode.PcodeOp.STORE;
                    boolean constant = op.getNumInputs() > 1 && op.getInput(1).isConstant();
                    for (var input : op.getInputs()) {
                        reads |= isGp(input);
                        indexed |= isGp(input) && !constant && op.getOpcode() == ghidra.program.model.pcode.PcodeOp.INT_ADD;
                    }
                }
                if (indexed || reads && !access) return true;
            }
            return false;
        }

        private void pointers(Flow flow) {
            for (int at = 0; at < flow.instructions.size(); at++) {
                var accesses = flow.accesses(at, new java.util.BitSet());
                for (int each = 0; each < accesses.size(); each++) pointer(flow, at, each, accesses.get(each));
            }
        }

        private void pointer(Flow flow, int at, int each, Access access) {
            var instruction = flow.instructions.get(at);
            Held any = access.address();
            java.util.TreeSet<Long> through = any.makers();
            through.addAll(any.lost());
            if (through.isEmpty()) return;
            // Its own displacement is `direct`'s; gp plus a register is not.
            if (through.equals(java.util.Set.of(instruction.getAddress().getOffset()))) {
                if (any.settled() && any.known().size() == 1) return;
                through = null;
            }
            Held first = flow.accesses(at, flow.every()).get(each).address();
            boolean loop = !first.same(any);
            String why = null;
            if (loop && !flow.accesses(at, flow.around(at)).get(each).address().same(first)) {
                why = "after a loop that changes the register: its value there is not one known value";
            } else if (!first.settled()) {
                why = "the register comes from gp, and is not one known value or a few";
            }
            if (why != null) {
                boolean told = false;
                for (long address : any.addresses()) {
                    for (var reference : analysed(instruction, (address - value) & 0xFFFFFFFFL)) {
                        keep(row(instruction, reference.getToAddress().getOffset(), address, through), why);
                        told = true;
                    }
                }
                if (!told) keep(row(instruction, null, null, through), why);
                return;
            }
            java.util.Set<Long> left = new java.util.HashSet<>();
            for (long address : any.addresses()) {
                long bare = (address - value) & 0xFFFFFFFFL;
                var held = analysed(instruction, bare);
                boolean outside = !program.getMemory().contains(space.getAddress(address));
                boolean otherwise = any.known().containsKey(bare) && any.known().get(bare).isEmpty();
                if (outside || otherwise && !held.isEmpty()) {
                    left.add(address);
                    if (outside && held.isEmpty() && !first.addresses().contains(address)) continue;
                    keep(row(instruction, held.isEmpty() ? null : bare, address, through),
                        outside ? OUTSIDE : "the bare address is itself reached on another way");
                    continue;
                }
                for (var reference : held) move(instruction, reference, address, access.type(), through, loop);
            }
            for (long address : first.addresses()) {
                if (!left.contains(address)) add(instruction, address, access.type(), through, loop);
                if (loop) loops.add(row(instruction, null, address, through));
            }
        }
    }

    public static final String BASE_CATEGORY = "/";

    /** Where the chip's register types live: `/EC/IT8227E`. */
    public static final String CHIP_CATEGORY = "/EC";

    /**
     * The chip's register types (`register_bits`, from the register
     * registry): for each register whose bits the registry names, a structure
     * of the register's width, `GPDRB_IT8227E` for `GPIO_GPDRB`, with a bit
     * field per named bit — its comment the pin and where the pin is known
     * from. A bit the registry does not name stays a gap.
     *
     * A register is typed only where its data is the pass's: none, an
     * undefined, or the plain byte, word or dword the pass lays. A type a
     * board review gave it (`GPDRB_NM_D562`) stays, listed in `kept`.
     * In the caller's transaction; a second run changes nothing.
     */
    public static JsonObject chipTypes(ghidra.program.model.listing.Program program, JsonObject input) {
        AddressSpace space = program.getAddressFactory().getDefaultAddressSpace();
        return chipTypes(program, input, space::getAddress);
    }

    /**
     * The same, with the program's address for a register's linear address
     * given: an 8051 EC keeps its registers in XDATA (`ApplyIte8051`).
     */
    public static JsonObject chipTypes(ghidra.program.model.listing.Program program, JsonObject input,
                                       java.util.function.LongFunction<Address> resolve) {
        JsonObject answer = new JsonObject();
        JsonArray typed = new JsonArray();
        JsonArray kept = new JsonArray();
        answer.add("chip_typed", typed);
        answer.add("chip_kept", kept);
        if (!has(input, "register_bits") || !has(input, "chip")) return answer;
        String chip = input.get("chip").getAsString().toUpperCase();
        ghidra.program.model.data.DataTypeManager manager = program.getDataTypeManager();
        ghidra.program.model.data.CategoryPath category = new ghidra.program.model.data.CategoryPath(CHIP_CATEGORY + "/" + chip);
        MemoryBlock regs = program.getMemory().getBlock("regs");
        for (JsonElement each : input.getAsJsonArray("register_bits")) {
            JsonObject register = each.getAsJsonObject();
            long address = register.get("address").getAsLong();
            Address at;
            try {
                at = resolve.apply(address);
            } catch (Exception outside) {
                continue;
            }
            if (regs == null || !regs.contains(at)) continue;
            String name = register.get("name").getAsString();
            int width = register.get("width").getAsInt();
            String typeName = (name.contains("_") ? name.substring(name.indexOf('_') + 1) : name) + "_" + chip;
            JsonObject row = new JsonObject();
            row.addProperty("address", "0x" + Long.toHexString(address).toUpperCase());
            row.addProperty("register", name);
            ghidra.program.model.listing.Data data = program.getListing().getDataAt(at);
            DataType held = data == null ? null : data.getDataType();
            if (held != null && held.getName().equals(typeName)) continue;
            if (held != null && !(held instanceof ghidra.program.model.data.Undefined)
                && !(held instanceof ByteDataType) && !(held instanceof WordDataType) && !(held instanceof DWordDataType)) {
                row.addProperty("type", held.getName());
                row.addProperty("why", "a review's type");
                kept.add(row);
                continue;
            }
            DataType type = chipType(manager, category, typeName, width, register);
            try {
                // The pass's plain value goes; an undefined is cleared by the mode.
                if (held != null && !(held instanceof ghidra.program.model.data.Undefined)) {
                    program.getListing().clearCodeUnits(at, at.add(held.getLength() - 1), false);
                }
                DataUtilities.createData(program, at, type, -1,
                    DataUtilities.ClearDataMode.CLEAR_ALL_UNDEFINED_CONFLICT_DATA);
            } catch (Exception e) {
                row.addProperty("why", "Ghidra refused: " + e.getMessage());
                kept.add(row);
                continue;
            }
            row.addProperty("type", typeName);
            typed.add(row);
        }
        return answer;
    }

    /** The chip's structure for one register, made once and resolved by name. */
    static DataType chipType(ghidra.program.model.data.DataTypeManager manager,
                             ghidra.program.model.data.CategoryPath category, String name, int width,
                             JsonObject register) {
        ghidra.program.model.data.StructureDataType struct =
            new ghidra.program.model.data.StructureDataType(category, name, width, manager);
        DataType base = ghidra.program.model.data.AbstractIntegerDataType.getUnsignedDataType(width, manager);
        for (JsonElement each : register.getAsJsonArray("bits")) {
            JsonObject bit = each.getAsJsonObject();
            StringBuilder comment = new StringBuilder();
            if (has(bit, "meaning")) comment.append(bit.get("meaning").getAsString());
            if (has(bit, "pin")) {
                if (comment.length() > 0) comment.append("; ");
                comment.append("pin ").append(bit.get("pin").getAsString());
                if (has(bit, "package")) comment.append(" (").append(bit.get("package").getAsString()).append(")");
            }
            if (has(bit, "source")) {
                if (comment.length() > 0) comment.append("; ");
                comment.append(bit.get("source").getAsString());
            }
            try {
                struct.insertBitFieldAt(0, width, bit.get("lsb").getAsInt(), base, bit.get("width").getAsInt(),
                                        bit.get("name").getAsString(), comment.length() == 0 ? null : comment.toString());
            } catch (Exception e) {
                throw new IllegalStateException(name + "." + bit.get("name").getAsString() + ": " + e.getMessage(), e);
            }
        }
        struct.setDescription(register.get("name").getAsString() + ": the chip's bits, from the register registry");
        return manager.resolve(struct, ghidra.program.model.data.DataTypeConflictHandler.REPLACE_HANDLER);
    }

    /**
     * EDK2's base type names, in the widths NDS32 has (32-bit, so INTN and
     * UINTN are 32 bits), each a typedef of Ghidra's own type: an EC review
     * writes `UINT8`, `BOOLEAN` and `UINTN` as a UEFI review does, and has no
     * EDK2 archive to take them from. `VOID` is not one: the owner reads it as
     * `void` in every signature and type. `BOOL` is the 32-bit `int` C code
     * outside EDK2 uses.
     */
    public static final String[][] BASE_TYPES = {
        {"BOOLEAN", "u1"}, {"BOOL", "s4"},
        {"INT8", "s1"}, {"UINT8", "u1"}, {"INT16", "s2"}, {"UINT16", "u2"},
        {"INT32", "s4"}, {"UINT32", "u4"}, {"INT64", "s8"}, {"UINT64", "u8"},
        {"INTN", "s4"}, {"UINTN", "u4"}, {"CHAR8", "c1"}, {"CHAR16", "u2"},
    };

    /**
     * Adds to the program each of `BASE_TYPES` it does not hold by that name
     * (a type a review brought in under the name is kept), in the caller's
     * transaction; answers how many were added. Run as a module is made, and
     * by the owner on a project made before it was part of that.
     */
    public static int baseTypes(ghidra.program.model.listing.Program program) {
        ghidra.program.model.data.DataTypeManager manager = program.getDataTypeManager();
        ghidra.program.model.data.CategoryPath category = new ghidra.program.model.data.CategoryPath(BASE_CATEGORY);
        int added = 0;
        for (String[] base : BASE_TYPES) {
            java.util.List<DataType> held = new ArrayList<>();
            manager.findDataTypes(base[0], held);
            if (held.stream().anyMatch(type -> type.getName().equals(base[0]))) continue;
            int size = base[1].charAt(1) - '0';
            DataType target = switch (base[1].charAt(0)) {
                case 'c' -> ghidra.program.model.data.CharDataType.dataType;
                case 's' -> ghidra.program.model.data.AbstractIntegerDataType.getSignedDataType(size, manager);
                default -> ghidra.program.model.data.AbstractIntegerDataType.getUnsignedDataType(size, manager);
            };
            manager.resolve(new ghidra.program.model.data.TypedefDataType(category, base[0], target, manager),
                            ghidra.program.model.data.DataTypeConflictHandler.KEEP_HANDLER);
            added++;
        }
        return added;
    }

    /**
     * The flash past the image: the `eflash_data` block and the references
     * into it, by this script after the analysis and by the owner
     * (`/v1/ec/reapply`) on a project made before. The server's reader takes
     * the image's bytes for code from end to end; Ghidra knows which are, so
     * a reference counts only from the start of an instruction the program
     * holds (NM-E681's datum at 0x27A9C read as `movi` gives 0x3D20F). The
     * block ends at the input's `flash_data_end`, or at the end of the 1 KB
     * sector of the last address that counts, if that is further
     * (TOOL_CONTRACTS §18 W7). The answer is `flashReferences`' with
     * `eflash_data`, `refs_past_extent` (those that count) and
     * `references_undecoded` (those that do not).
     */
    public static JsonObject flashPastImage(ghidra.program.model.listing.Program program, JsonObject input) {
        final long sector = 0x400;
        AddressSpace space = program.getAddressFactory().getDefaultAddressSpace();
        JsonArray used = new JsonArray(), undecoded = new JsonArray();
        long end = has(input, "flash_data_end") ? input.get("flash_data_end").getAsLong()
            : has(input, "host_update_size") ? input.get("host_update_size").getAsLong() : 0;
        for (JsonElement each : has(input, "refs_past_extent") ? input.getAsJsonArray("refs_past_extent") : new JsonArray()) {
            long from = each.getAsJsonObject().get("from").getAsLong();
            if (program.getListing().getInstructionAt(space.getAddress(from)) == null) {
                undecoded.add(each);
                continue;
            }
            used.add(each);
            end = Math.max(end, (each.getAsJsonObject().get("address").getAsLong() / sector + 1) * sector);
        }
        JsonObject given = input.deepCopy();
        given.add("refs_past_extent", used);
        given.addProperty("flash_data_end", end);
        JsonObject block = eflashDataBlock(program, given);
        JsonObject answer = flashReferences(program, given);
        answer.add("eflash_data", block);
        answer.add("refs_past_extent", used);
        answer.add("references_undecoded", undecoded);
        return answer;
    }

    /**
     * The flash past the image extent the code points at, from the input's
     * `extent`, `host_update_size` and `refs_past_extent` (the server finds
     * the references in Swift, ECImage's `referencesPastExtent`): a DATA
     * reference from each `from`, so `xrefs` finds the code that uses it; a
     * `FlashRef_<ADDR>` label, no type; and a plate saying what is known of
     * it. A part of `flashPastImage`, in the caller's transaction.
     *
     * It only adds: a reference that is there is not added again, a name a
     * place already has (a reviewer's `EflashState_2A600`) is kept, and so is
     * a plate. The answer lists each reference, label and plate added or
     * kept, a kept one with `why`.
     */
    public static JsonObject flashReferences(ghidra.program.model.listing.Program program, JsonObject input) {
        AddressSpace space = program.getAddressFactory().getDefaultAddressSpace();
        var references = program.getReferenceManager();
        SymbolTable symbols = program.getSymbolTable();
        var listing = program.getListing();
        long extent = input.get("extent").getAsLong();
        long hostUpdate = has(input, "host_update_size") ? input.get("host_update_size").getAsLong() : 0;
        JsonObject answer = new JsonObject();
        JsonArray refsAdded = new JsonArray(), refsKept = new JsonArray();
        JsonArray labelsAdded = new JsonArray(), labelsKept = new JsonArray();
        JsonArray platesAdded = new JsonArray(), platesKept = new JsonArray();
        java.util.Set<Long> placed = new java.util.HashSet<>();
        JsonArray given = has(input, "refs_past_extent") ? input.getAsJsonArray("refs_past_extent") : new JsonArray();
        for (JsonElement each : given) {
            long address = each.getAsJsonObject().get("address").getAsLong();
            long from = each.getAsJsonObject().get("from").getAsLong();
            Address to = space.getAddress(address);
            Address source = space.getAddress(from);
            JsonObject reference = new JsonObject();
            reference.addProperty("from", String.format("0x%X", from));
            reference.addProperty("address", String.format("0x%X", address));
            boolean there = false;
            for (var held : references.getReferencesFrom(source)) there |= held.getToAddress().equals(to);
            if (there) {
                reference.addProperty("why", "the reference is there");
                refsKept.add(reference);
            } else {
                references.addMemoryReference(source, to, ghidra.program.model.symbol.RefType.DATA,
                    SourceType.IMPORTED, ghidra.program.model.listing.CodeUnit.MNEMONIC);
                refsAdded.add(reference);
            }
            if (!placed.add(address)) continue;

            String name = String.format("FlashRef_%X", address);
            JsonObject label = new JsonObject();
            label.addProperty("address", String.format("0x%X", address));
            var primary = symbols.getPrimarySymbol(to);
            if (primary != null && !primary.isDynamic()) {
                label.addProperty("name", primary.getName());
                label.addProperty("why", primary.getName().equals(name) ? "the label is there"
                    : "the place is named " + primary.getName() + ": the name is kept");
                labelsKept.add(label);
            } else {
                try {
                    symbols.createLabel(to, name, SourceType.IMPORTED).setPrimary();
                    label.addProperty("name", name);
                    labelsAdded.add(label);
                } catch (Exception e) {
                    label.addProperty("why", "no label: " + e.getMessage());
                    labelsKept.add(label);
                }
            }

            JsonObject plate = new JsonObject();
            plate.addProperty("address", String.format("0x%X", address));
            String held = null;
            try {
                held = listing.getComment(CommentType.PLATE, to);
            } catch (Exception e) {
                held = null;
            }
            if (held != null && !held.isEmpty()) {
                plate.addProperty("why", "the place has a plate: it is kept");
                platesKept.add(plate);
                continue;
            }
            try {
                // Only what this module's bytes and family say: the plate
                // (begins with FLASH_REF_PLATE, which a rejection looks for)
                // is keyed by the module and shows in every dump.
                String rewrite = hostUpdate > 0 && address < hostUpdate
                    ? String.format(" A host update (host_update_size 0x%X) rewrites [0x%X, 0x%X) from the host's copy.", hostUpdate, extent, hostUpdate)
                    : " Outside the range a host update rewrites.";
                listing.setComment(to, CommentType.PLATE, String.format(
                    FLASH_REF_PLATE + " (0x%X): the EC's flash data area, not part of this module."
                    + " Its contents are whatever the EC wrote there at run time.%s"
                    + " The meaning comes from the code that reads or writes it.", extent, rewrite));
                platesAdded.add(plate);
            } catch (Exception e) {
                plate.addProperty("why", "no plate: " + e.getMessage());
                platesKept.add(plate);
            }
        }
        rejectFlashReferences(program, input, answer);
        answer.add("references_added", refsAdded);
        answer.add("references_kept", refsKept);
        answer.add("labels_added", labelsAdded);
        answer.add("labels_kept", labelsKept);
        answer.add("plates_added", platesAdded);
        answer.add("plates_kept", platesKept);
        return answer;
    }

    /** How the plate `flashReferences` writes begins. */
    static final String FLASH_REF_PLATE = "Referenced past the image extent";

    /**
     * The places a project made under the earlier rule labelled that the
     * input's `refs_past_extent` no longer holds (0x249F0 on IT8227E: a
     * timer's 150000 ms, not an address): the label goes, with the DATA
     * references this pass made to it and its plate, only while it is still
     * this pass's — named `FlashRef_<ADDR>` and IMPORTED, the plate still
     * beginning with FLASH_REF_PLATE. A renamed place, or one a review
     * commented, is kept and listed with `why`. Adds `labels_removed`,
     * `references_removed`, `plates_removed` and `rejected_kept` to `answer`.
     */
    static void rejectFlashReferences(ghidra.program.model.listing.Program program, JsonObject input, JsonObject answer) {
        AddressSpace space = program.getAddressFactory().getDefaultAddressSpace();
        var references = program.getReferenceManager();
        var listing = program.getListing();
        java.util.Set<Long> given = new java.util.HashSet<>();
        if (has(input, "refs_past_extent")) {
            for (JsonElement each : input.getAsJsonArray("refs_past_extent")) {
                given.add(each.getAsJsonObject().get("address").getAsLong());
            }
        }
        JsonArray labelsRemoved = new JsonArray(), refsRemoved = new JsonArray(),
            platesRemoved = new JsonArray(), kept = new JsonArray();
        // Every place past the extent this pass referenced (IMPORTED DATA).
        long extent = input.get("extent").getAsLong();
        java.util.TreeSet<Address> places = new java.util.TreeSet<>();
        var destinations = references.getReferenceDestinationIterator(
            new AddressSet(space.getAddress(extent), space.getMaxAddress()), true);
        while (destinations.hasNext()) places.add(destinations.next());
        var symbols = program.getSymbolTable();
        for (Address to : places) {
            long address = to.getOffset();
            if (given.contains(address)) continue;
            List<ghidra.program.model.symbol.Reference> ours = new ArrayList<>();
            for (var reference : references.getReferencesTo(to)) {
                if (reference.getSource() == SourceType.IMPORTED
                    && reference.getReferenceType() == ghidra.program.model.symbol.RefType.DATA) ours.add(reference);
            }
            if (ours.isEmpty()) continue;
            String where = String.format("0x%X", address);
            String name = String.format("FlashRef_%X", address);
            var primary = symbols.getPrimarySymbol(to);
            if (primary == null || primary.isDynamic() || !primary.getName().equals(name)
                || primary.getSource() != SourceType.IMPORTED) {
                JsonObject note = new JsonObject();
                note.addProperty("address", where);
                note.addProperty("why", (primary == null || primary.isDynamic() ? "no FlashRef_ label"
                    : "named " + primary.getName() + " by a review") + ": kept, with its references");
                kept.add(note);
                continue;
            }
            for (var reference : ours) {
                JsonObject removed = new JsonObject();
                removed.addProperty("from", String.format("0x%X", reference.getFromAddress().getOffset()));
                removed.addProperty("address", where);
                references.delete(reference);
                refsRemoved.add(removed);
            }
            String plate = listing.getComment(CommentType.PLATE, to);
            if (plate != null && plate.startsWith(FLASH_REF_PLATE)) {
                listing.setComment(to, CommentType.PLATE, null);
                platesRemoved.add(where);
            }
            JsonObject label = new JsonObject();
            label.addProperty("address", where);
            label.addProperty("name", primary.getName());
            primary.delete();
            labelsRemoved.add(label);
        }
        answer.add("labels_removed", labelsRemoved);
        answer.add("references_removed", refsRemoved);
        answer.add("plates_removed", platesRemoved);
        answer.add("rejected_kept", kept);
    }

    /** The name of the block over the flash data area past the image. */
    public static final String EFLASH_DATA_BLOCK = "eflash_data";

    /**
     * The flash past the image, from the end of the `flash` block to the end
     * of the flash data area: `flash_data_end` — the whole read on a chip
     * read, and as far as the code uses the flash (`flashPastImage`) — or else what a host update writes (`host_update_size`, 0x2C000
     * on IT8227E: the EC's settings and log live there): an uninitialised block, read and
     * write, not executable, so a review can type data and write plates
     * there. Its bytes are not the module's — the BIOS copy holds FF, the
     * chip what the EC wrote — so none are given. Added when absent and grown
     * when shorter, in the caller's transaction; the answer says whether it
     * was added, grown, kept, or why there is none.
     */
    public static JsonObject eflashDataBlock(ghidra.program.model.listing.Program program, JsonObject input) {
        JsonObject answer = new JsonObject();
        Memory memory = program.getMemory();
        MemoryBlock held = memory.getBlock(EFLASH_DATA_BLOCK);
        long reach = has(input, "flash_data_end") ? input.get("flash_data_end").getAsLong() : 0;
        if (held != null) {
            long before = held.getEnd().getOffset() + 1;
            answer.addProperty("block", "kept");
            // Shorter than the flash the code uses: it grows, and what a review
            // laid in it stays (TOOL_CONTRACTS §18 W7).
            if (reach > before) {
                // A failure undoes the call: a block taken out again would
                // take what stood in its range with it.
                try {
                    held = memory.join(held, memory.createUninitializedBlock(
                        EFLASH_DATA_BLOCK + "_more", held.getEnd().add(1), reach - before, false));
                } catch (Exception e) {
                    throw new IllegalStateException("eflash_data cannot grow from " + String.format("0x%X to 0x%X", before, reach)
                        + ": " + e.getMessage(), e);
                }
                answer.addProperty("block", "grown");
                answer.addProperty("was_end", String.format("0x%X", before));
            }
            answer.addProperty("start", String.format("0x%X", held.getStart().getOffset()));
            answer.addProperty("end", String.format("0x%X", held.getEnd().getOffset() + 1));
            return answer;
        }
        MemoryBlock flash = memory.getBlock("flash");
        long end = reach > 0 ? reach : has(input, "host_update_size") ? input.get("host_update_size").getAsLong() : 0;
        if (flash == null || end <= flash.getEnd().getOffset() + 1) {
            answer.addProperty("block", "none");
            answer.addProperty("why", flash == null ? "no flash block" : "no flash past the image to cover");
            return answer;
        }
        long start = flash.getEnd().getOffset() + 1;
        try {
            MemoryBlock block = memory.createUninitializedBlock(EFLASH_DATA_BLOCK,
                program.getAddressFactory().getDefaultAddressSpace().getAddress(start), end - start, false);
            block.setRead(true);
            block.setWrite(true);
            block.setExecute(false);
            block.setComment("The EC's flash past the image: settings and log written at run time; no bytes here.");
            answer.addProperty("block", "added");
        } catch (Exception e) {
            answer.addProperty("block", "none");
            answer.addProperty("why", e.getMessage());
            return answer;
        }
        answer.addProperty("start", String.format("0x%X", start));
        answer.addProperty("end", String.format("0x%X", end));
        return answer;
    }

    private void seedCallTargets(Memory memory) throws Exception {
        java.util.Set<Address> targets = new java.util.TreeSet<>();
        var references = currentProgram.getReferenceManager().getReferenceIterator(currentProgram.getMinAddress());
        while (references.hasNext()) {
            var reference = references.next();
            if (!reference.getReferenceType().isCall()) continue;
            Address target = reference.getToAddress();
            MemoryBlock block = memory.getBlock(target);
            if (block == null || !block.isExecute() || !block.isInitialized()) continue;
            if (getInstructionAt(target) != null || getDataContaining(target) != null) continue;
            targets.add(target);
        }
        // `sethi rX,hi; ori rX,rX,lo; jral5 rX`: the call target is
        // hi << 12 | lo. The analysis makes no reference of it when the
        // target was not code, so the call is found here and referenced.
        var instructions = currentProgram.getListing().getInstructions(true);
        while (instructions.hasNext()) {
            var call = instructions.next();
            if (!call.getMnemonicString().startsWith("jral")) continue;
            var low = call.getPrevious();
            var high = low == null ? null : low.getPrevious();
            if (low == null || high == null || !low.getMnemonicString().equals("ori")
                || !high.getMnemonicString().equals("sethi")) continue;
            Object[] target = call.getOpObjects(0);
            Object[] lowOps = low.getOpObjects(0), lowSource = low.getOpObjects(1), highOps = high.getOpObjects(0);
            if (target.length != 1 || lowOps.length != 1 || lowSource.length != 1 || highOps.length != 1
                || !target[0].equals(lowOps[0]) || !target[0].equals(lowSource[0]) || !target[0].equals(highOps[0])) continue;
            var hi = high.getScalar(1);
            var lo = low.getScalar(2);
            if (hi == null || lo == null) continue;
            Address to;
            try {
                to = at((hi.getUnsignedValue() << 12) | lo.getUnsignedValue());
            } catch (Exception e) {
                continue;
            }
            MemoryBlock block = memory.getBlock(to);
            if (block == null || !block.isExecute() || !block.isInitialized()) continue;
            boolean referenced = false;
            for (var each : call.getReferencesFrom()) referenced |= each.getToAddress().equals(to);
            if (!referenced) {
                currentProgram.getReferenceManager().addMemoryReference(call.getAddress(), to,
                    ghidra.program.model.symbol.RefType.COMPUTED_CALL, SourceType.ANALYSIS, 0);
            }
            if (getInstructionAt(to) == null && getDataContaining(to) == null) targets.add(to);
        }
        for (Address target : targets) {
            if (getInstructionAt(target) == null) {
                new DisassembleCommand(new AddressSet(target), null, true).applyTo(currentProgram, monitor);
            }
            if (getInstructionAt(target) != null && getFunctionAt(target) == null
                && currentProgram.getFunctionManager().getFunctionContaining(target) == null) {
                if (createFunction(target, null) != null) functions++;
            }
        }
    }

    /**
     * `standby` sites made right on a Ghidra whose NDS32 language carries
     * nds32-standby-1 (Scripts/make-patched-ghidra.sh). Stock Ghidra models
     * standby as a branch to itself, so a program analysed on it has no code
     * after a standby and its function ends there; the patched language
     * reads the same bytes as an instruction that goes on. Here the code
     * after each site is disassembled, the function around it gets its body
     * again and loses a no-return mark it no longer earns, and a call to it
     * that was cut as a terminator goes on too — then its caller the same
     * way. Names, comments and types are not touched; a second run changes
     * nothing. Only for a Ghidra with the patch: on stock, standby still
     * ends the flow and this would undo nothing.
     */
    public static JsonObject standbySites(ghidra.program.model.listing.Program program,
                                          ghidra.util.task.TaskMonitor monitor) throws Exception {
        var listing = program.getListing();
        JsonArray sites = new JsonArray(), disassembled = new JsonArray(), bodies = new JsonArray(),
            returning = new JsonArray(), calls = new JsonArray();
        java.util.ArrayDeque<Function> work = new java.util.ArrayDeque<>();
        java.util.Set<Address> queued = new java.util.HashSet<>();
        List<ghidra.program.model.listing.Instruction> found = new ArrayList<>();
        for (var instruction : listing.getInstructions(true)) {
            if (instruction.getMnemonicString().equalsIgnoreCase("standby")) found.add(instruction);
        }
        for (var instruction : found) {
            Address at = instruction.getAddress();
            sites.add(String.format("0x%X", at.getOffset()));
            Address next = instruction.getFallThrough();
            if (next == null) continue; // the language is stock's: nothing to do
            if (listing.getInstructionAt(next) == null && listing.getDefinedDataAt(next) == null) {
                new DisassembleCommand(next, null, true).applyTo(program, monitor);
                if (listing.getInstructionAt(next) != null) disassembled.add(String.format("0x%X", next.getOffset()));
            }
            Function around = program.getFunctionManager().getFunctionContaining(at);
            if (around != null && queued.add(around.getEntryPoint())) work.add(around);
        }
        while (!work.isEmpty()) {
            Function function = work.poll();
            var before = function.getBody();
            ghidra.app.cmd.function.CreateFunctionCmd.fixupFunctionBody(program, listing.getInstructionAt(function.getEntryPoint()), monitor);
            if (!function.getBody().equals(before)) {
                bodies.add(String.format("0x%X", function.getEntryPoint().getOffset()));
            }
            if (function.hasNoReturn() && returns(program, function)) {
                function.setNoReturn(false);
                returning.add(String.format("0x%X", function.getEntryPoint().getOffset()));
            }
            if (function.hasNoReturn()) continue;
            for (var reference : program.getReferenceManager().getReferencesTo(function.getEntryPoint())) {
                if (!reference.getReferenceType().isCall()) continue;
                var call = listing.getInstructionAt(reference.getFromAddress());
                if (call == null) continue;
                boolean changed = false;
                if (call.getFlowOverride() == ghidra.program.model.listing.FlowOverride.CALL_RETURN
                    || call.getFlowOverride() == ghidra.program.model.listing.FlowOverride.RETURN) continue;
                if (call.getFallThrough() == null && call.getFlowOverride() != ghidra.program.model.listing.FlowOverride.NONE) {
                    call.setFlowOverride(ghidra.program.model.listing.FlowOverride.NONE);
                    changed = true;
                }
                Address next = call.getFallThrough();
                if (next != null && listing.getInstructionAt(next) == null && listing.getDefinedDataAt(next) == null) {
                    new DisassembleCommand(next, null, true).applyTo(program, monitor);
                    changed |= listing.getInstructionAt(next) != null;
                }
                if (!changed) continue;
                calls.add(String.format("0x%X", call.getAddress().getOffset()));
                Function caller = program.getFunctionManager().getFunctionContaining(call.getAddress());
                if (caller != null && queued.add(caller.getEntryPoint())) work.add(caller);
            }
        }
        JsonObject answer = new JsonObject();
        answer.add("standby_sites", sites);
        answer.add("standby_disassembled", disassembled);
        answer.add("standby_bodies", bodies);
        answer.add("standby_returning", returning);
        answer.add("standby_calls", calls);
        return answer;
    }

    /** Whether a function's body holds a return. */
    private static boolean returns(ghidra.program.model.listing.Program program, Function function) {
        for (var instruction : program.getListing().getInstructions(function.getBody(), true)) {
            var flow = instruction.getFlowType();
            if (flow.isTerminal() && !flow.isCall() && !flow.isJump()) return true;
        }
        return false;
    }

    private static boolean has(JsonObject object, String key) {
        return object.has(key) && !object.get(key).isJsonNull();
    }

    private Address at(long offset) {
        return space.getAddress(offset);
    }

    private void label(long offset, String name) throws Exception {
        SymbolTable symbols = currentProgram.getSymbolTable();
        symbols.createLabel(at(offset), name, SourceType.IMPORTED).setPrimary();
        labels++;
    }

    private void data(long offset, DataType type) {
        try {
            DataUtilities.createData(currentProgram, at(offset), type, -1,
                DataUtilities.ClearDataMode.CLEAR_ALL_UNDEFINED_CONFLICT_DATA);
        } catch (Exception e) {
            println("ApplyItEc: no " + type.getName() + " at 0x" + Long.toHexString(offset) + ": " + e.getMessage());
        }
    }

    private void data(long offset, DataType type, int length) {
        try {
            DataUtilities.createData(currentProgram, at(offset), type, length,
                DataUtilities.ClearDataMode.CLEAR_ALL_UNDEFINED_CONFLICT_DATA);
        } catch (Exception e) {
            println("ApplyItEc: no " + type.getName() + " at 0x" + Long.toHexString(offset) + ": " + e.getMessage());
        }
    }

    private void function(long offset, String name, String plate) throws Exception {
        Address entry = at(offset);
        if (getInstructionAt(entry) == null) {
            new DisassembleCommand(new AddressSet(entry), null, true).applyTo(currentProgram, monitor);
        }
        Function function = getFunctionAt(entry);
        if (function == null) function = createFunction(entry, name);
        if (function == null) {
            label(offset, name);
            println("ApplyItEc: no function at 0x" + Long.toHexString(offset) + " (" + name + ")");
            return;
        }
        function.setName(name, SourceType.IMPORTED);
        if (plate != null) function.setComment(plate);
        functions++;
    }
}
