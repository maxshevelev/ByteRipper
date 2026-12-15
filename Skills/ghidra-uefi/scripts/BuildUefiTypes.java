// Build the UEFI data type archives the UEFI pass types a module with.
//
//   analyzeHeadless <project> <name> -import <any file> -noanalysis \
//       -deleteProject -preScript BuildUefiTypes.java <edk2> <out-dir>
//
// Ghidra ships the means but not the archives: its own
// CreateUEFIGDTArchivesScript reads a fixed path and asks for a folder. This is
// the same parse — Ghidra's C parser over MdePkg's headers, the PI and UEFI
// specs, every PPI and protocol — with the paths as arguments, for the two
// processors a PC firmware runs: `uefi_X64.gdt` and `uefi_Ia32.gdt` in
// <out-dir>. The program the headless run imports is not touched; a script
// needs one to run.
//
// <edk2> is a checkout whose MdePkg/Include is present (the tarball of a
// tagged `edk2-stable` release is enough; `UEFITypes` unpacks one).
//
// After the parse, two integer types become enums, so the decompiler prints
// `EFI_INVALID_PARAMETER` where it printed `0x80000002`. EDK2 spells their
// values as `#define`s, which the parser keeps — each as a one-value enum
// `define_<NAME>` under `/<header>/defines` — but ties to no type. On Ia32
// every function type then gets EFIAPI's `__cdecl` (revision 3). An enum
// member initialised with an earlier member's name — `EfiGcdMemoryType
// PersistentMemory = EfiGcdMemoryTypePersistent` — gets that member's value,
// and the members after it count on from there; the parser numbered it as
// the previous member plus one (revision 4, issue 33a286ab). `BOOLEAN` is
// an enum of `FALSE` and `TRUE` and `INT8` a signed byte: the headers make
// them `unsigned char` and `signed char`, so the decompiler printed `Notify
// != '\0'` (revision 5). `UINT8` stays `unsigned char`; the program shows it
// in hex, which an archive cannot hold. `CHAR8` stays `char`: it is text.
// A change here is a change of every typed analysis: raise `TYPES_REVISION` in `UEFITypes.swift` with it.
// @category ByteRipper

import java.io.File;
import java.util.ArrayList;
import java.util.List;

import ghidra.app.script.GhidraScript;
import ghidra.app.util.cparser.C.CParserUtils;
import ghidra.program.model.data.Category;
import ghidra.program.model.data.CategoryPath;
import ghidra.program.model.data.DataType;
import ghidra.program.model.data.EnumDataType;
import ghidra.program.model.data.FileDataTypeManager;
import ghidra.program.model.data.FunctionDefinition;

public class BuildUefiTypes extends GhidraScript {

    @Override
    public void run() throws Exception {
        String[] args = getScriptArgs();
        if (args.length < 2) {
            println("usage: BuildUefiTypes.java <edk2> <out-dir>");
            return;
        }
        String include = new File(args[0], "MdePkg/Include").getAbsolutePath();
        File out = new File(args[1]);
        out.mkdirs();
        build(include, out, "X64", "x86:LE:64:default");
        build(include, out, "Ia32", "x86:LE:32:default");
    }

    private void build(String include, File out, String processor, String language)
            throws Exception {
        List<String> files = new ArrayList<>(List.of(
            "ProcessorBind.h",
            "Uefi/UefiBaseType.h",
            "Uefi/UefiSpec.h",
            "PiDxe.h",
            "PiMm.h",
            "PiPei.h",
            "PiSmm.h",
            "Library/PeimEntryPoint.h",
            "Library/UefiDriverEntryPoint.h"));
        for (String folder : List.of("Pi", "Ppi", "Protocol", "IndustryStandard")) {
            files.addAll(headers(new File(include, folder)));
        }
        String[] includePaths = { include + "/" + processor, include };
        String[] cppArgs = { "-DSTATIC_ASSERT=static_assert" };

        File archive = new File(out, "uefi_" + processor + ".gdt");
        archive.delete();
        new File(archive.getPath() + ".ulock").delete();
        FileDataTypeManager types = CParserUtils.parseHeaderFiles(null, files.toArray(new String[0]), includePaths,
            cppArgs, archive.getAbsolutePath(), language, "windows", monitor);
        int transaction = types.startTransaction("value sets");
        try {
            statusEnum(types);
            statusCodeTypeEnum(types);
            aliasedMembers(types, new File(include));
            byteScalars(types);
            if (processor.equals("Ia32")) efiApi(types);
        } finally {
            types.endTransaction(transaction, true);
        }
        println("wrote " + types.getDataTypeCount(true) + " types to " + archive);
        types.save();
        types.close();
    }

    /**
     * A folder's headers in one order on every system. Given the folder, the
     * parser takes them as the file system lists them, and that order decides
     * two things: whether a header that leans on an earlier one is read at all
     * (`PxeBaseCodeCallBack.h`), and the numbers of the unnamed types
     * (`_union_4186`), which go into every artifact. The order is the one APFS
     * lists a folder in, the order the archives in use were built in: by the
     * low 22 bits of the CRC-32C of the lower-case name in UTF-32.
     */
    private static List<String> headers(File folder) {
        String[] names = folder.list((parent, name) -> name.endsWith(".h"));
        if (names == null) throw new IllegalStateException(folder + " is not in the checkout");
        java.util.Arrays.sort(names,
            java.util.Comparator.comparingLong(BuildUefiTypes::nameHash).thenComparing(name -> name));
        List<String> paths = new ArrayList<>();
        for (String name : names) paths.add(folder.getAbsolutePath() + "/" + name);
        return paths;
    }

    private static long nameHash(String name) {
        java.util.zip.CRC32C crc = new java.util.zip.CRC32C();
        crc.update(name.toLowerCase(java.util.Locale.ROOT).getBytes(java.nio.charset.Charset.forName("UTF-32LE")));
        // APFS leaves out the last inversion java.util.zip makes.
        return ~crc.getValue() & 0x3FFFFF;
    }

    /**
     * EFIAPI is `__cdecl` on IA32 (ProcessorBind.h), but the parser defines
     * neither `_MSC_EXTENSIONS` nor `__GNUC__`, so the macro is empty and every
     * function type comes out with no convention — which a 32-bit program of
     * the windows spec reads as its default, `__stdcall`: each indirect call
     * through a PEI service or a PPI member then took its arguments off the
     * stack, and the caller's stack locals moved after it (issue 4a9a4484).
     * X64 has one convention, and its types stay as they are.
     */
    private void efiApi(FileDataTypeManager types) throws Exception {
        List<FunctionDefinition> unknown = new ArrayList<>();
        java.util.Iterator<DataType> all = types.getAllDataTypes();
        while (all.hasNext()) {
            if (all.next() instanceof FunctionDefinition function
                && "unknown".equals(function.getCallingConventionName())) unknown.add(function);
        }
        for (FunctionDefinition function : unknown) function.setCallingConvention("__cdecl");
        println("EFIAPI (__cdecl) on " + unknown.size() + " function types");
    }

    /**
     * `BOOLEAN` as a one-byte enum of `FALSE` and `TRUE` — EDK2 `#define`s
     * them, so the parser ties them to no type — and `INT8` as Ghidra's
     * signed byte instead of `signed char`. Every type that names them keeps
     * them, at the same size. `UINT8` stays `unsigned char`: the owner and
     * the UEFI pass show it in hex in the program, which is the only place
     * Ghidra keeps a typedef's display format.
     */
    static int byteScalars(ghidra.program.model.data.DataTypeManager types) throws Exception {
        int changed = 0;
        for (DataType wanted : byteScalarTypes(types)) {
            java.util.Iterator<DataType> all = types.getAllDataTypes();
            List<DataType> held = new ArrayList<>();
            while (all.hasNext()) {
                DataType type = all.next();
                if (type.getName().equals(wanted.getName()) && !isByteScalar(type)) held.add(type);
            }
            for (DataType type : held) {
                DataType replacement = wanted.copy(types);
                replacement.setCategoryPath(type.getCategoryPath());
                types.replaceDataType(type, replacement, true);
                changed++;
            }
        }
        return changed;
    }

    /** The two types as revision 5 has them, in no manager yet. */
    static List<DataType> byteScalarTypes(ghidra.program.model.data.DataTypeManager types) throws Exception {
        EnumDataType bool = new EnumDataType(CategoryPath.ROOT, "BOOLEAN", 1, types);
        bool.add("FALSE", 0);
        bool.add("TRUE", 1);
        bool.setDescription("BOOLEAN: FALSE or TRUE (ProcessorBind.h, Base.h)");
        return List.of(bool,
            new ghidra.program.model.data.TypedefDataType("INT8", ghidra.program.model.data.SignedByteDataType.dataType));
    }

    /** Whether a type is already as `byteScalarTypes` makes it. */
    static boolean isByteScalar(DataType type) {
        if (type.getName().equals("BOOLEAN")) {
            return type instanceof ghidra.program.model.data.Enum values && values.getLength() == 1
                && values.contains("FALSE") && values.getValue("FALSE") == 0
                && values.contains("TRUE") && values.getValue("TRUE") == 1;
        }
        return type instanceof ghidra.program.model.data.TypeDef def
            && def.getBaseDataType() instanceof ghidra.program.model.data.SignedByteDataType;
    }

    /** The value of `#define name`, as the parser kept it, or null. */
    private static Long define(FileDataTypeManager types, String header, String name) {
        DataType type = types.getDataType(new CategoryPath("/" + header + "/defines"), "define_" + name);
        if (!(type instanceof ghidra.program.model.data.Enum)) {
            return null;
        }
        ghidra.program.model.data.Enum value = (ghidra.program.model.data.Enum) type;
        String[] names = value.getNames();
        return names.length == 1 ? value.getValue(names[0]) : null;
    }

    /**
     * `EFI_STATUS` as an enum of the codes EDK2 gives it, the width of the
     * archive's `UINTN`. The codes are the ones `Base.h` defines as
     * `RETURN_<NAME>` and `UefiBaseType.h` renames `EFI_<NAME>` — how EDK2
     * itself declares them — so a `#define` that only starts with `EFI_` is
     * not taken for a status. `RETURN_STATUS` stays an integer.
     */
    private void statusEnum(FileDataTypeManager types) throws Exception {
        CategoryPath category = new CategoryPath("/UefiBaseType.h");
        DataType status = types.getDataType(category, "EFI_STATUS");
        if (status == null) {
            throw new IllegalStateException("EFI_STATUS is not in the archive");
        }
        Category defines = types.getCategory(new CategoryPath("/Base.h/defines"));
        if (defines == null) {
            throw new IllegalStateException("Base.h's defines are not in the archive");
        }
        List<String> codes = new ArrayList<>();
        for (DataType define : defines.getDataTypes()) {
            String name = define.getName();
            if (name.startsWith("define_RETURN_")) {
                codes.add(name.substring("define_RETURN_".length()));
            }
        }
        codes.sort(null);
        EnumDataType values = new EnumDataType(category, "EFI_STATUS", status.getLength(), types);
        values.setDescription("EFI_STATUS: the codes of UefiBaseType.h (RETURN_* of Base.h)");
        int added = 0;
        for (String code : codes) {
            Long value = define(types, "UefiBaseType.h", "EFI_" + code);
            Long base = define(types, "Base.h", "RETURN_" + code);
            if (value == null || !value.equals(base)) {
                continue;
            }
            values.add("EFI_" + code, value);
            added++;
        }
        if (added < 30) {
            throw new IllegalStateException("only " + added + " EFI_STATUS codes found");
        }
        types.replaceDataType(status, values, true);
        println("EFI_STATUS: " + added + " codes, " + status.getLength() + " bytes");
    }

    /**
     * `EFI_STATUS_CODE_TYPE` (`PiStatusCode.h`): the kind of a report in its
     * low byte and, for an error, its severity in the high one. The decompiler
     * writes a value that is no member as the members it is made of, which is
     * how the type is read: `EFI_ERROR_MAJOR|EFI_ERROR_CODE`. Its masks are
     * left out, or they would be what a value is made of. The value
     * (`EFI_STATUS_CODE_VALUE`) stays an integer: its operations repeat
     * between subclasses, and a composition of them would be a guess.
     */
    private void statusCodeTypeEnum(FileDataTypeManager types) throws Exception {
        CategoryPath category = new CategoryPath("/PiStatusCode.h");
        DataType type = types.getDataType(category, "EFI_STATUS_CODE_TYPE");
        if (type == null) {
            throw new IllegalStateException("EFI_STATUS_CODE_TYPE is not in the archive");
        }
        String[] names = {
            "EFI_PROGRESS_CODE", "EFI_ERROR_CODE", "EFI_DEBUG_CODE",
            "EFI_ERROR_MINOR", "EFI_ERROR_MAJOR", "EFI_ERROR_UNRECOVERED", "EFI_ERROR_UNCONTAINED",
        };
        EnumDataType values = new EnumDataType(category, "EFI_STATUS_CODE_TYPE", type.getLength(), types);
        values.setDescription("EFI_STATUS_CODE_TYPE: report kind | error severity (PiStatusCode.h)");
        for (String name : names) {
            Long value = define(types, "PiStatusCode.h", name);
            if (value == null) {
                throw new IllegalStateException(name + " is not in the archive");
            }
            values.add(name, value);
        }
        types.replaceDataType(type, values, true);
        println("EFI_STATUS_CODE_TYPE: " + names.length + " values");
    }

    /**
     * The enums of the headers whose members are initialised with an earlier
     * member's name, their values as C gives them: the alias takes the named
     * member's value, a member with no initialiser the one before it plus
     * one, and a member with any other initialiser keeps the parser's value.
     * Only an enum with such an alias is looked at; the parser counted the
     * alias as the member before it plus one.
     */
    private void aliasedMembers(FileDataTypeManager types, File include) throws Exception {
        java.util.Map<String, ghidra.program.model.data.Enum> byName = new java.util.HashMap<>();
        java.util.Iterator<DataType> all = types.getAllDataTypes();
        while (all.hasNext()) {
            DataType type = all.next();
            DataType base = type instanceof ghidra.program.model.data.TypeDef def ? def.getBaseDataType() : type;
            if (base instanceof ghidra.program.model.data.Enum values) byName.putIfAbsent(type.getName(), values);
        }
        java.util.regex.Pattern enumBody = java.util.regex.Pattern.compile("\\benum\\s*(\\w*)\\s*\\{([^{}]*)\\}\\s*(\\w*)");
        java.util.regex.Pattern member = java.util.regex.Pattern.compile("(?s)(\\w+)\\s*(?:=\\s*(.+))?");
        List<File> headers = new ArrayList<>();
        java.nio.file.Files.walk(include.toPath()).filter(path -> path.toString().endsWith(".h")).sorted()
            .forEach(path -> headers.add(path.toFile()));
        int fixed = 0;
        for (File header : headers) {
            String text = java.nio.file.Files.readString(header.toPath(), java.nio.charset.StandardCharsets.ISO_8859_1)
                .replaceAll("(?s)/\\*.*?\\*/", " ").replaceAll("//[^\\n]*", " ");
            java.util.regex.Matcher found = enumBody.matcher(text);
            while (found.find()) {
                String body = found.group(2).replaceAll("(?m)^\\s*#.*$", "");
                ghidra.program.model.data.Enum values = byName.get(found.group(3));
                if (values == null) values = byName.get(found.group(1));
                if (values == null) continue;
                java.util.LinkedHashMap<String, Long> wanted = new java.util.LinkedHashMap<>();
                boolean aliased = false;
                long next = 0;
                for (String part : body.split(",")) {
                    java.util.regex.Matcher one = member.matcher(part.trim());
                    if (part.trim().isEmpty() || !one.matches() || !values.contains(one.group(1))) continue;
                    String name = one.group(1);
                    String init = one.group(2) == null ? "" : one.group(2).trim();
                    long value;
                    if (init.isEmpty()) value = next;
                    else if (wanted.containsKey(init)) { value = wanted.get(init); aliased = true; }
                    else value = values.getValue(name);
                    wanted.put(name, value);
                    next = value + 1;
                }
                if (!aliased) continue;
                for (java.util.Map.Entry<String, Long> entry : wanted.entrySet()) {
                    if (values.getValue(entry.getKey()) == entry.getValue()) continue;
                    String comment = values.getComment(entry.getKey());
                    values.remove(entry.getKey());
                    values.add(entry.getKey(), entry.getValue(), comment == null ? "" : comment);
                    fixed++;
                }
            }
        }
        println("aliased enum members: " + fixed + " values put right");
    }
}
