import ghidra.program.model.address.AddressSpace;
import ghidra.program.model.data.DataType;
import ghidra.program.model.data.DataTypeConflictHandler;
import ghidra.program.model.data.DataTypeManager;
import ghidra.program.model.data.Pointer;
import ghidra.program.model.data.PointerTypedef;
import ghidra.program.model.data.TypeDef;
import ghidra.program.model.listing.Program;
import java.util.Map;
import java.util.regex.Matcher;
import java.util.regex.Pattern;

/**
 * Which memory a pointer points into, on a processor with several
 * (`Design/TOOL_CONTRACTS.md` §15.1). Keil's word before the `*` says it —
 * `BYTE xdata *Index` — in every text a type is written in: a signature, a
 * variable, a datum. The program holds such a pointer as a typedef with
 * Ghidra's address-space setting, and this class alone derives its name.
 */
final class Memories {
    /** A data memory by Keil's word: Ghidra's space, and the bytes of a pointer into it. */
    private record Memory(String space, int size) {}

    private static final Map<String, Memory> MEMORIES = Map.of(
        "xdata", new Memory("EXTMEM", 2), "idata", new Memory("INTMEM", 1), "data", new Memory("INTMEM", 1));

    /** C's own types as Keil's parser reads them, by the names Ghidra gives them. */
    private static final String C_BASE = "(?:(?:unsigned|signed|char|short|int|long|float|void)\\b\\s*)+";

    private static final Pattern POINTER = Pattern.compile(
        "(?<![A-Za-z0-9_])(?:(?:struct|union|enum)\\s+)?(" + C_BASE + "|[A-Za-z_][A-Za-z0-9_]*)((?:\\s*\\*)*)\\s*(?<![A-Za-z0-9_])"
        + "(?:const\\s+)?(code|xdata|pdata|idata|data)\\s*\\*");

    /** The name of a pointer into a memory, as the C prints it and a registry entry's signature carries it. */
    private static final Pattern NAMED = Pattern.compile("\\b([A-Za-z_][A-Za-z0-9_]*)_(xdata|idata)_ptr\\b");

    private final Owner owner;
    private final Program program;

    Memories(Owner owner, Program program) {
        this.owner = owner;
        this.program = program;
    }

    /** `BYTE_xdata_ptr`; for a pointer to a pointer into code, `BYTE_ptr_xdata_ptr`. */
    private static String nameOf(DataType base, String word) {
        return base.getName().replaceAll("\\s*\\*", "_ptr") + "_" + word + "_ptr";
    }

    /** The type `nameOf` made a name from: `BYTE_ptr` is `BYTE *` where no type has that name. */
    private static String pointee(String name, Names names) {
        return name.endsWith("_ptr") && !name.matches(".*_(xdata|idata)_ptr") && names.held(name) == null
            ? pointee(name.substring(0, name.length() - 4), names) + " *" : name;
    }

    boolean several() { return "8051".equals(program.getLanguage().getProcessor().toString()); }

    /**
     * The text with each pointer into a data memory as the name of its type,
     * which the program has from here on; a pointer into code as the plain
     * pointer it is. Innermost first, so `BYTE xdata * xdata *` is a pointer to
     * a pointer; one with no word points into code, as Ghidra takes it.
     */
    String read(String text) throws Owner.Failure {
        return read(text, program.getDataTypeManager(), new Names() {
            @Override public DataType held(String name) { return Memories.this.held(name); }
            @Override public DataType type(String written) throws Owner.Failure { return owner.type(written); }
        });
    }

    /** How a text's names are looked up: one that is held, and a type as it is written. */
    interface Names {
        DataType held(String name);
        DataType type(String written) throws Owner.Failure;
    }

    /** Whether a C text, its comments aside, says a pointer's memory. */
    boolean saysMemory(String c) {
        String code = c.replaceAll(COMMENT, " ");
        return POINTER.matcher(code).find() || several() && NAMED.matcher(code).find();
    }

    /** The same over the types of one text, `types`: the code of `c` is read, its comments stay as written. */
    String readC(String c, DataTypeManager types, java.util.function.Function<String, DataType> held) throws Owner.Failure {
        Names names = new Names() {
            @Override public DataType held(String name) { return held.apply(name); }
            @Override public DataType type(String written) throws Owner.Failure {
                Matcher stars = Pattern.compile("^(.*?)\\s*((?:\\*\\s*)*)$").matcher(written.trim());
                stars.matches();
                DataType base = held.apply(stars.group(1));
                try {
                    if (base == null) {
                        base = new ghidra.util.data.DataTypeParser(types, types, null,
                            ghidra.util.data.DataTypeParser.AllowedDataTypes.ALL).parse(stars.group(1));
                    }
                } catch (Exception unknown) {
                    base = null;
                }
                if (base == null) {
                    throw new Owner.Failure(400, "unknown_type", "the C names a type nobody holds: " + stars.group(1)
                        + ". " + owner.otherBoards(stars.group(1)) + "Nothing was changed");
                }
                for (char mark : stars.group(2).toCharArray()) if (mark == '*') base = types.getPointer(base);
                return base;
            }
        };
        StringBuilder out = new StringBuilder();
        Matcher comments = Pattern.compile(COMMENT).matcher(c);
        int at = 0;
        while (comments.find()) {
            out.append(read(c.substring(at, comments.start()), types, names)).append(comments.group());
            at = comments.end();
        }
        return out.append(read(c.substring(at), types, names)).toString();
    }

    private static final String COMMENT = "(?s)/\\*.*?\\*/|//[^\\n]*";

    private String read(String text, DataTypeManager types, Names names) throws Owner.Failure {
        Matcher pointer = POINTER.matcher(text);
        while (pointer.find()) {
            String base = pointer.group(1).trim(), word = pointer.group(3);
            String stars = pointer.group(2).replaceAll("\\s", "");
            if (!several()) {
                throw new Owner.Failure(400, "no_such_memory", "`" + pointer.group() + "`: `" + word + "` names a memory of an"
                    + " 8051, and this module's processor has one memory");
            }
            if (word.equals("pdata")) {
                throw new Owner.Failure(400, "no_such_memory", "`" + pointer.group() + "`: a pdata pointer holds the low byte of"
                    + " an XDATA address and P2 the page, which a type cannot say: type it `UINT8` and say the page in a comment");
            }
            String instead = word.equals("code") ? base + " *" + stars
                : typed(names.type(ghidraName(base) + " " + stars), word, types, names).getName() + " ";
            text = text.substring(0, pointer.start()) + instead + text.substring(pointer.end());
            pointer = POINTER.matcher(text);
        }
        if (several()) {
            Matcher named = NAMED.matcher(text);
            while (named.find()) {
                if (names.held(named.group()) != null) continue;
                DataType base;
                try {
                    base = names.type(pointee(named.group(1), names));
                } catch (Owner.Failure unknown) {
                    // A name of the reviewer's own that ends alike: the text says what it is.
                    continue;
                }
                typed(base, named.group(2), types, names);
            }
        }
        return text;
    }

    /** `unsigned char` as Ghidra names it, `uchar`; any other name as it is. */
    private static String ghidraName(String base) {
        if (!base.matches(C_BASE)) return base;
        java.util.List<String> words = new java.util.ArrayList<>(java.util.List.of(base.split("\\s+")));
        boolean unsigned = words.remove("unsigned");
        words.remove("signed");
        if (words.size() > 1) words.remove("int");
        String name = words.isEmpty() ? "int" : String.join("", words);
        return unsigned ? "u" + name : name;
    }

    /** The program's type of that very name, in whatever category a review or an archive put it. */
    private DataType held(String name) {
        java.util.List<DataType> found = new java.util.ArrayList<>();
        Owner.findNamed(program.getDataTypeManager(), name, found);
        for (DataType each : found) if (each.getName().equals(name)) return each;
        return null;
    }

    /** The one pointer type into a memory that points to `base`, made where the program has none. */
    private DataType typed(DataType base, String word, DataTypeManager types, Names names) throws Owner.Failure {
        Memory memory = MEMORIES.get(word);
        // `data` is the directly addressed part of the same memory as `idata`:
        // one type, so that the two are not taken for different ones.
        String kept = word.equals("data") ? "idata" : word;
        String name = nameOf(base, kept);
        DataType held = names.held(name);
        if (held != null) {
            if (kept.equals(ExportCode.dataMemory(held)) && ((TypeDef) held).getDataType() instanceof Pointer pointer
                && pointer.getDataType() != null && pointer.getDataType().isEquivalent(base)) return held;
            throw new Owner.Failure(409, "name_taken", "the program has a type " + name + " that is no pointer to "
                + base.getDisplayName() + " in " + word + ": " + held.getDisplayName());
        }
        AddressSpace space = program.getAddressFactory().getAddressSpace(memory.space());
        if (space == null) throw new Owner.Failure(400, "no_such_memory", "this module has no " + memory.space());
        return types.resolve(new PointerTypedef(name, base, memory.size(), types, space), DataTypeConflictHandler.DEFAULT_HANDLER);
    }

    /** What a pointer in the answer points into, on a processor with several memories; null where there is nothing to say. */
    String pointsInto(DataType type) {
        if (type == null || !several()) return null;
        DataType base = type instanceof TypeDef def ? def.getBaseDataType() : type;
        if (!(base instanceof Pointer)) return null;
        String word = ExportCode.dataMemory(type);
        return word == null ? "code" : word;
    }
}
