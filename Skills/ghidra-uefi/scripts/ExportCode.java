// Export one analyzed program as the rich, read-later code artifact.
//
//   analyzeHeadless ... -postScript ExportCode.java out.json
//
// The artifact is what the Code panel and an agent read after Ghidra is gone:
// every function with its decompiled C, every instruction with its bytes and
// references, the program's blocks, its strings, and the writes to the POST
// port. The JSON is intentionally explicit rather than compact; a module of a
// few kilobytes stays small, and a reader can see what was written.
// @category ByteRipper

import java.io.File;
import java.io.Writer;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.HashSet;
import java.util.Iterator;
import java.util.List;
import java.util.Map;
import java.util.Set;
import java.util.regex.Matcher;
import java.util.regex.Pattern;

import ghidra.app.decompiler.ClangBitFieldToken;
import ghidra.app.decompiler.ClangFieldToken;
import ghidra.app.decompiler.ClangFuncNameToken;
import ghidra.app.decompiler.ClangLine;
import ghidra.app.decompiler.ClangToken;
import ghidra.app.decompiler.ClangTypeToken;
import ghidra.app.decompiler.ClangVariableToken;
import ghidra.app.decompiler.DecompInterface;
import ghidra.app.decompiler.DecompileResults;
import ghidra.app.decompiler.PrettyPrinter;
import ghidra.app.script.GhidraScript;
import ghidra.framework.Application;
import ghidra.program.model.address.Address;
import ghidra.program.model.listing.CommentType;
import ghidra.program.model.address.AddressSet;
import ghidra.program.model.data.Array;
import ghidra.program.model.data.BitFieldDataType;
import ghidra.program.model.data.Composite;
import ghidra.program.model.data.DataType;
import ghidra.program.model.data.DataTypeComponent;
import ghidra.program.model.data.Enum;
import ghidra.program.model.data.FunctionDefinition;
import ghidra.program.model.data.Pointer;
import ghidra.program.model.data.Structure;
import ghidra.program.model.data.TypeDef;
import ghidra.program.model.data.Union;
import ghidra.program.model.listing.Data;
import ghidra.program.model.listing.DataIterator;
import ghidra.program.model.listing.Function;
import ghidra.program.model.listing.FunctionIterator;
import ghidra.program.model.listing.Instruction;
import ghidra.program.model.listing.InstructionIterator;
import ghidra.program.model.listing.FunctionTag;
import ghidra.program.model.listing.Listing;
import ghidra.program.model.listing.Parameter;
import ghidra.program.model.mem.MemoryBlock;
import ghidra.program.model.pcode.HighFunction;
import ghidra.program.model.pcode.HighSymbol;
import ghidra.program.model.pcode.HighVariable;
import ghidra.program.model.pcode.HighGlobal;
import ghidra.program.model.pcode.PcodeOp;
import ghidra.program.model.pcode.Varnode;
import ghidra.program.model.symbol.Equate;
import ghidra.program.model.symbol.EquateReference;
import ghidra.program.model.symbol.Reference;
import ghidra.program.model.symbol.SourceType;
import ghidra.program.model.symbol.Symbol;
import ghidra.program.model.symbol.SymbolIterator;
import ghidra.program.model.symbol.SymbolType;
import ghidra.program.model.util.StringPropertyMap;
import ghidra.program.model.pcode.HighParam;
import ghidra.program.model.pcode.PcodeOpAST;
import ghidra.program.model.listing.Program;

public class ExportCode extends GhidraScript {

    // The types the C names, by name: what a reader opens a type, a field or
    // an enum-backed constant to read.
    private final java.util.TreeMap<String, DataType> namedTypes = new java.util.TreeMap<>();

    @Override
    public void run() throws Exception {
        String[] args = getScriptArgs();
        if (args.length < 1) {
            println("usage: ExportCode.java <out.json>");
            return;
        }
        File out = new File(args[0]);
        addressMap = AddressMap.of(currentProgram);

        Listing listing = currentProgram.getListing();
        StringBuilder json = new StringBuilder(1 << 22);
        json.append("{\n");
        json.append("  \"script_version\": 14,\n");
        json.append("  \"ghidra\": ").append(quote(Application.getApplicationVersion())).append(",\n");
        String languagePatch = languagePatch();
        if (languagePatch != null) json.append("  \"language_patch\": ").append(quote(languagePatch)).append(",\n");
        String decompilerPatch = patchMarker("byteripper-decompiler-patch");
        if (decompilerPatch != null) json.append("  \"decompiler_patch\": ").append(quote(decompilerPatch)).append(",\n");
        json.append("  \"program\": {\n");
        json.append("    \"name\": ").append(quote(currentProgram.getName())).append(",\n");
        json.append("    \"language\": ").append(quote(currentProgram.getLanguageID().toString())).append(",\n");
        json.append("    \"image_base\": ").append(quote(hex(currentProgram.getImageBase()))).append(",\n");
        json.append("    \"sha256\": ").append(quote(currentProgram.getExecutableSHA256()));
        if (!addressMap.isIdentity()) json.append(",\n    \"address_map\": ").append(addressMap.json);
        json.append("\n  },\n");

        // Blocks: the address ranges the program has, and whether they are code.
        json.append("  \"blocks\": [");
        MemoryBlock[] blocks = currentProgram.getMemory().getBlocks();
        for (int i = 0; i < blocks.length; i++) {
            MemoryBlock block = blocks[i];
            if (i > 0) json.append(", ");
            json.append("{\"name\": ").append(quote(block.getName()))
                .append(", \"start\": ").append(quote(hex(block.getStart())))
                .append(", \"end\": ").append(quote(hex(block.getEnd())))
                .append(", \"executable\": ").append(block.isExecute())
                .append(", \"initialized\": ").append(block.isInitialized())
                .append("}");
        }
        json.append("],\n");

        // Strings worth naming: every defined string, whatever Ghidra's type
        // for it — `string`, `TerminatedCString`, `unicode`,
        // `TerminatedUnicode` — and then the UTF-16 runs Ghidra left as bytes.
        // UEFI names its variables and its menus in UTF-16 (`L"BootOrder"`);
        // a list without them misses what a repair is usually looking for.
        List<long[]> stringOrder = new ArrayList<>();
        List<String> stringEntries = new ArrayList<>();
        AddressSet definedStrings = new AddressSet();
        DataIterator data = listing.getDefinedData(true);
        while (data.hasNext() && !monitor.isCancelled()) {
            Data item = data.next();
            if (!item.hasStringValue()) continue;
            DataType type = item.getDataType();
            Object value;
            try {
                value = item.getValue();
            } catch (Exception error) {
                continue;
            }
            if (value == null) continue;
            definedStrings.add(item.getMinAddress(), item.getMaxAddress());
            stringOrder.add(new long[] { item.getAddress().getOffset(), stringEntries.size() });
            stringEntries.add("{\"address\": " + quote(hex(item.getAddress()))
                + ", \"type\": " + quote(type == null ? "string" : type.getName())
                + ", \"value\": " + quote(value.toString()) + "}");
        }
        for (MemoryBlock block : blocks) {
            if (monitor.isCancelled()) break;
            if (!block.isInitialized() || block.getSize() > (64L << 20)) continue;
            byte[] bytes = new byte[(int) block.getSize()];
            try {
                block.getBytes(block.getStart(), bytes);
            } catch (Exception error) {
                continue;
            }
            int index = 0;
            while (index + 1 < bytes.length) {
                int length = 0;
                while (index + 2 * length + 1 < bytes.length
                        && bytes[index + 2 * length + 1] == 0
                        && isText(bytes[index + 2 * length])) {
                    length++;
                }
                boolean terminated = index + 2 * length + 1 < bytes.length
                    && bytes[index + 2 * length] == 0 && bytes[index + 2 * length + 1] == 0;
                if (length >= 4 && terminated) {
                    Address start = block.getStart().add(index);
                    if (!definedStrings.contains(start)
                            && listing.getInstructionContaining(start) == null) {
                        StringBuilder text = new StringBuilder(length);
                        for (int at = 0; at < length; at++) text.append((char) bytes[index + 2 * at]);
                        stringOrder.add(new long[] { start.getOffset(), stringEntries.size() });
                        stringEntries.add("{\"address\": " + quote(hex(start))
                            + ", \"type\": \"unicode\", \"value\": " + quote(text.toString())
                            + ", \"source\": \"scan\"}");
                    }
                    index += 2 * (length + 1);
                } else {
                    index += 2;
                }
            }
        }
        stringOrder.sort((left, right) -> Long.compare(left[0], right[0]));
        List<String> strings = new ArrayList<>();
        for (long[] entry : stringOrder) strings.add(stringEntries.get((int) entry[1]));
        json.append("  \"strings\": [").append(String.join(", ", strings)).append("],\n");

        StringPropertyMap reasons =
            currentProgram.getUsrPropertyManager().getStringPropertyMap("ByteRipper.nameReason");
        // Named data: the GUIDs, service tables and interfaces the UEFI pass
        // named, and whatever the image's own symbols named.
        List<String> symbols = new ArrayList<>();
        // The types named globals are declared with, noted after the C's.
        List<DataType> globalTypes = new ArrayList<>();
        SymbolIterator named = currentProgram.getSymbolTable().getPrimarySymbolIterator(true);
        while (named.hasNext() && !monitor.isCancelled()) {
            Symbol symbol = named.next();
            if (symbol.getSymbolType() != SymbolType.LABEL || symbol.getSource() == SourceType.DEFAULT
                    || !symbol.getAddress().isMemoryAddress()) continue;
            Data item = listing.getDataAt(symbol.getAddress());
            String why = reasons == null ? null : reasons.getString(symbol.getAddress());
            String said = dataComment(listing, symbol.getAddress());
            if (item != null) globalTypes.add(item.getDataType());
            symbols.add("{\"address\": " + quote(hex(symbol.getAddress()))
                + ", \"name\": " + quote(symbol.getName())
                + ", \"type\": " + quote(item == null ? null : item.getDataType().getDisplayName())
                + ", \"source\": " + quote(symbol.getSource().name())
                + (why == null ? "" : ", \"reason\": " + quote(why))
                + (said == null ? "" : ", \"comment\": " + quote(said)) + "}");
        }
        json.append("  \"symbols\": [").append(String.join(", ", symbols)).append("],\n");

        // Functions, in address order, with their instructions and decompiled C.
        DecompInterface opened = new DecompInterface();
        opened.setOptions(decompileOptions(currentProgram));
        opened.toggleCCode(true);
        opened.toggleSyntaxTree(true);
        opened.openProgram(currentProgram);
        Decompilers decompiler = new Decompilers(currentProgram, opened);
        Stubs stubs = new Stubs();

        List<Function> functions = new ArrayList<>();
        FunctionIterator iterator = currentProgram.getFunctionManager().getFunctions(true);
        while (iterator.hasNext() && !monitor.isCancelled()) functions.add(iterator.next());

        PortWrites ports = new PortWrites(currentProgram);
        List<String> statusCodeCalls = new ArrayList<>();
        // `[reg + 0x58]` is ReportStatusCode in the 32-bit PEI services
        // table. In a 64-bit image the same slot is Boot Services' SetTimer or
        // Runtime Services' SetVariable, so no candidate is named there.
        boolean thirtyTwoBit = currentProgram.getLanguage().getLanguageDescription().getSize() == 32;
        json.append("  \"functions\": [\n");
        for (int index = 0; index < functions.size(); index++) {
            Function function = functions.get(index);
            if (monitor.isCancelled()) break;
            json.append("    {\n");
            json.append("      \"entry\": ").append(quote(hex(function.getEntryPoint()))).append(",\n");
            json.append("      \"name\": ").append(quote(function.getName())).append(",\n");
            json.append("      \"size\": ").append(function.getBody().getNumAddresses()).append(",\n");
            json.append("      \"external\": ").append(function.isExternal()).append(",\n");
            json.append("      \"thunk\": ").append(function.isThunk()).append(",\n");
            json.append("      \"signature\": ").append(quote(function.getPrototypeString(false, false))).append(",\n");

            // Ghidra answers with sets; sorted by entry, the same program
            // always exports the same bytes, which is what lets a publish of
            // an unchanged program be recognised as one.
            java.util.Set<Function> calling = new java.util.HashSet<>(function.getCallingFunctions(monitor));
            java.util.Set<Function> called = new java.util.HashSet<>(function.getCalledFunctions(monitor));
            calling.addAll(heldCalls(currentProgram).callers.getOrDefault(function, java.util.Set.of()));
            called.addAll(heldCalls(currentProgram).callees.getOrDefault(function, java.util.Set.of()));
            List<String> callers = entries(calling);
            List<String> callees = entries(called);
            json.append("      \"callers\": [").append(String.join(", ", callers)).append("],\n");
            json.append("      \"callees\": [").append(String.join(", ", callees)).append("],\n");

            if (function.hasCustomVariableStorage()) json.append("      \"custom_storage\": true,\n");

            // Where the name came from: Ghidra's FUN_ placeholder (DEFAULT),
            // the UEFI pass (ANALYSIS, with its reason), the image's own
            // symbols (IMPORTED) or a user.
            json.append("      \"name_source\": ")
                .append(quote(function.getSymbol().getSource().name())).append(",\n");
            String reason = reasons == null ? null : reasons.getString(function.getEntryPoint());
            if (reason != null) {
                json.append("      \"name_reason\": ").append(quote(reason)).append(",\n");
            }
            StringPropertyMap signatureReasons =
                currentProgram.getUsrPropertyManager().getStringPropertyMap("ByteRipper.signatureReason");
            String signatureReason = signatureReasons == null ? null : signatureReasons.getString(function.getEntryPoint());
            if (signatureReason != null) {
                json.append("      \"signature_reason\": ").append(quote(signatureReason)).append(",\n");
            }

            DecompileResults decompiled = null;
            if (!function.isExternal() && !function.isThunk()) {
                decompiled = decompiler.decompile(function, 120, monitor);
                if (decompiled != null && decompiled.decompileCompleted()
                        && decompiled.getHighFunction() != null) {
                    ports.collect(function, decompiled);
                }
            }

            // The step comments the review wrote, which are part of how far
            // it has got.
            int steps = 0;
            List<String> instructions = new ArrayList<>();
            List<String> recent = new ArrayList<>();
            InstructionIterator code = listing.getInstructions(function.getBody(), true);
            while (code.hasNext() && !monitor.isCancelled()) {
                Instruction instruction = code.next();
                String bytes = "";
                try {
                    bytes = hexBytes(instruction.getBytes());
                } catch (Exception ignored) {
                    // A partly mapped instruction still has text worth keeping.
                }
                List<String> references = new ArrayList<>();
                Reference[] refs = instruction.getReferencesFrom();
                for (Reference reference : refs) {
                    if (reference.getReferenceType().isFallthrough()) continue;
                    references.add("{\"to\": " + quote(hex(reference.getToAddress()))
                        + ", \"type\": " + quote(reference.getReferenceType().toString()) + "}");
                }
                for (CommentType kind : new CommentType[] { CommentType.PRE, CommentType.EOL, CommentType.POST }) {
                    String said = instruction.getComment(kind);
                    if (said != null && !said.isBlank()
                        && !writtenByAnalysis(instruction.getAddress(), kind.name().toLowerCase(java.util.Locale.ROOT), said)) {
                    steps++;
                }
                }
                String text = instruction.toString();
                // A call through a table entry at +0x58 is the PEI
                // ReportStatusCode call in a 32-bit PEI services table; the
                // pushes just before it carry Type and Value. A candidate,
                // because another table could use the same displacement.
                if (thirtyTwoBit && instruction.getFlowType().isCall() && text.matches(".*\\[\\s*\\w+\\s*\\+\\s*0x58\\s*\\].*")) {
                    List<String> context = new ArrayList<>(recent);
                    statusCodeCalls.add("{\"address\": " + quote(hex(instruction.getAddress()))
                        + ", \"function\": " + quote(hex(function.getEntryPoint()))
                        + ", \"text\": " + quote(text)
                        + ", \"context\": ["
                        + String.join(", ", context.stream().map(ExportCode::quote).toList())
                        + "]}");
                }
                instructions.add("{\"address\": " + quote(hex(instruction.getAddress()))
                    + ", \"bytes\": " + quote(bytes)
                    + ", \"mnemonic\": " + quote(instruction.getMnemonicString())
                    + ", \"text\": " + quote(text)
                    + ", \"flow\": " + quote(instruction.getFlowType().toString())
                    + ", \"references\": [" + String.join(", ", references) + "]}");

                recent.add(text);
                if (recent.size() > 8) recent.remove(0);
            }
            // How far the review has got with it: after the instructions for
            // their comments, and before the C, which is what it is about.
            appendReview(json, function, decompiled, steps, stubs.isStub(function, decompiled, decompiler, 0));
            if (decompiled != null && decompiled.decompileCompleted()
                    && decompiled.getCCodeMarkup() != null) {
                appendC(json, function, decompiled);
            }
            json.append("      \"instructions\": [\n        ")
                .append(String.join(",\n        ", instructions)).append("\n      ]\n");
            json.append("    }");
            if (index + 1 < functions.size()) json.append(",");
            json.append("\n");
        }
        json.append("  ],\n");
        // The type a global is declared with is the module's as much as one
        // a function's C names: an enum only a global carries (its members
        // printed where the global is written) is otherwise left out of
        // `types`, and its members lead nowhere. Noted after the C, so a name
        // the C and a global share stays the C's type. The loader's typing of
        // the PE headers is not the module's.
        for (DataType type : globalTypes) {
            DataType base = named(type);
            if (base == null) continue;
            String category = base.getCategoryPath().getPath();
            if (category.equals("/PE") || category.startsWith("/PE/")) continue;
            note(base);
        }
        appendEquates(json);
        appendTypes(json);
        appendGroups(json);
        // The POST codes: what the code writes to port 0x80, at the place it
        // supplies the value — through IoWrite8, a PostCode() or a halt
        // routine — and the writes to every other port the same way.
        List<String> postCodes = new ArrayList<>();
        List<String> portWrites = new ArrayList<>();
        for (PortWrites.Write write : ports.resolve()) {
            Instruction at = listing.getInstructionAt(write.site);
            Function in = currentProgram.getFunctionManager().getFunctionContaining(write.site);
            List<String> via = new ArrayList<>();
            for (Address wrapper : write.via) {
                Function called = currentProgram.getFunctionManager().getFunctionAt(wrapper);
                via.add("{\"function\": " + quote(hex(wrapper))
                    + ", \"name\": " + quote(called == null ? null : called.getName()) + "}");
            }
            String entry = "{\"address\": " + quote(hex(write.site))
                + ", \"function\": " + quote(in == null ? null : hex(in.getEntryPoint()))
                + ", \"port\": " + quote(write.port == null ? null : hex(write.port))
                + ", \"value\": " + quote(write.value == null ? null : hex(write.value))
                + ", \"width\": " + write.width
                + (write.unresolved == null ? "" : ", \"unresolved\": " + quote(write.unresolved))
                + (write.undecided ? ", \"branch_undecided\": true" : "")
                + ", \"via\": [" + String.join(", ", via) + "]"
                + ", \"text\": " + quote(at == null ? null : at.toString()) + "}";
            if (write.port == null || write.port == PortWrites.POST_PORT) postCodes.add(entry);
            else portWrites.add(entry);
        }
        json.append("  \"post_codes\": [").append(String.join(", ", postCodes)).append("],\n");
        json.append("  \"port_writes\": [").append(String.join(", ", portWrites)).append("],\n");
        json.append("  \"status_code_calls\": [")
            .append(String.join(", ", statusCodeCalls)).append("]\n");
        json.append("}\n");

        try (Writer writer = Files.newBufferedWriter(out.toPath(), StandardCharsets.UTF_8)) {
            writer.write(json.toString());
        }
        decompiler.dispose();
        println("wrote " + functions.size() + " functions to " + out);
    }

    /**
     * What every decompiler that prints C here is set to: the program's own
     * settings, and a pointer that is zero printed as `NULL`. The owner's
     * read calls and the artifact go through this one place, so the C of a
     * review and the C it publishes do not differ. An options object carries
     * defaults of its own where the decompiler keeps others: read-only memory
     * propagated as a constant is one, and it would print a global's value in
     * place of its name, so it stays off as it was.
     */
    /**
     * Where a function's C comes from, for the owner's reads and the
     * artifact alike. In an image based at zero, a displacement off a base
     * register — `[RAX + RDI*0x1 + 0x121c]`, a field of what RDI points at —
     * can equal the address of something in the module, and Ghidra's
     * decompiler then makes the constant a pointer to it: the C prints
     * `FUN_0000121c[...]` where the source says `Sd->mPTLen[Index]` (the
     * ReadPTLen case of 2026-11-14). For such a function only, the C is
     * decompiled again without constant pointers inferred, and that C is
     * taken when the only names it loses are those symbols; a function whose
     * C names nothing that way is decompiled once, as before.
     */
    /**
     * Which functions are stubs: a body that does nothing — the decompiler's
     * C has no operation but the return, the prologue and the epilogue being
     * gone — or one that only calls another stub, with no argument and its
     * result unused. A review's tag decides over the rule: `stub` makes a
     * function one, `not_stub` keeps it from being one.
     */
    static final class Stubs {
        static final String TAG = "stub";
        static final String NOT_TAG = "not_stub";
        private final java.util.Map<Address, Boolean> known = new java.util.HashMap<>();

        boolean isStub(Function function, DecompileResults given, Decompilers decompiler, int depth) {
            if (function.isExternal() || function.isThunk()) return false;
            for (FunctionTag tag : function.getTags()) {
                if (tag == null) continue;
                if (tag.getName().equals(TAG)) return true;
                if (tag.getName().equals(NOT_TAG)) return false;
            }
            Boolean seen = known.get(function.getEntryPoint());
            if (seen != null) return seen;
            known.put(function.getEntryPoint(), false);  // a cycle is no stub
            boolean result = decide(function, given, decompiler, depth);
            known.put(function.getEntryPoint(), result);
            return result;
        }

        private boolean decide(Function function, DecompileResults given, Decompilers decompiler, int depth) {
            DecompileResults results = given;
            if (results == null) {
                if (decompiler == null || depth > 4) return false;
                results = decompiler.decompile(function, 60, ghidra.util.task.TaskMonitor.DUMMY);
            }
            if (results == null || !results.decompileCompleted() || results.getHighFunction() == null) return false;
            Function callee = null;
            int calls = 0;
            java.util.Iterator<ghidra.program.model.pcode.PcodeOpAST> ops = results.getHighFunction().getPcodeOps();
            while (ops.hasNext()) {
                ghidra.program.model.pcode.PcodeOpAST op = ops.next();
                switch (op.getOpcode()) {
                    case ghidra.program.model.pcode.PcodeOp.RETURN:
                        if (op.getNumInputs() > 1) return false;  // returns a value
                        break;
                    case ghidra.program.model.pcode.PcodeOp.INDIRECT:
                        break;  // a call's effect on memory, not an operation
                    case ghidra.program.model.pcode.PcodeOp.CALL:
                        calls++;
                        if (calls > 1 || op.getNumInputs() > 1 || op.getOutput() != null) return false;
                        callee = function.getProgram().getFunctionManager().getFunctionAt(op.getInput(0).getAddress());
                        if (callee == null) return false;
                        break;
                    default:
                        return false;
                }
            }
            return callee == null || isStub(callee, null, decompiler, depth + 1);
        }
    }

    static final class Decompilers {
        private final ghidra.program.model.listing.Program program;
        final DecompInterface main;
        private DecompInterface plain;

        Decompilers(ghidra.program.model.listing.Program program, DecompInterface main) {
            this.program = program;
            this.main = main;
        }

        DecompileResults decompile(Function function, int timeout, ghidra.util.task.TaskMonitor monitor) {
            DecompileResults first = main.decompileFunction(function, timeout, monitor);
            if (!completed(first)) return first;
            java.util.Set<String> displaced = displacedSymbols(program, function);
            if (displaced.isEmpty()) return first;
            java.util.Set<String> named = globalNames(program, first.getDecompiledFunction().getC());
            if (java.util.Collections.disjoint(named, displaced)) return first;
            if (plain == null) {
                plain = new DecompInterface();
                ghidra.app.decompiler.DecompileOptions options = decompileOptions(program);
                options.setInferConstantPointers(false);
                plain.setOptions(options);
                plain.toggleCCode(true);
                plain.toggleSyntaxTree(true);
                plain.openProgram(program);
            }
            DecompileResults second = plain.decompileFunction(function, timeout, monitor);
            if (!completed(second)) return first;
            java.util.Set<String> lost = new java.util.HashSet<>(named);
            lost.removeAll(globalNames(program, second.getDecompiledFunction().getC()));
            return displaced.containsAll(lost) ? second : first;
        }

        /** The program opened again — a compiler spec changed: the second decompiler is made anew when needed. */
        void reopen() {
            if (plain != null) plain.dispose();
            plain = null;
        }

        void dispose() {
            main.dispose();
            reopen();
        }

        private static boolean completed(DecompileResults results) {
            return results != null && results.decompileCompleted() && results.getDecompiledFunction() != null;
        }
    }

    /**
     * The names of what the module holds at an address a displacement off a
     * base register in `function` equals: the symbol there, and the data
     * that contains it.
     */
    static java.util.Set<String> displacedSymbols(ghidra.program.model.listing.Program program, Function function) {
        java.util.Set<String> names = new java.util.HashSet<>();
        ghidra.program.model.address.AddressSpace space = program.getAddressFactory().getDefaultAddressSpace();
        InstructionIterator instructions = program.getListing().getInstructions(function.getBody(), true);
        while (instructions.hasNext()) {
            Instruction instruction = instructions.next();
            for (int operand = 0; operand < instruction.getNumOperands(); operand++) {
                if (!throughBaseRegister(instruction, operand)) continue;
                for (Object part : instruction.getOpObjects(operand)) {
                    if (!(part instanceof ghidra.program.model.scalar.Scalar scalar) || isScale(instruction, operand, scalar)) {
                        continue;
                    }
                    Address at;
                    try {
                        at = space.getAddress(scalar.getUnsignedValue());
                    } catch (Exception outside) {
                        continue;
                    }
                    if (!program.getMemory().contains(at)) continue;
                    Symbol symbol = program.getSymbolTable().getPrimarySymbol(at);
                    if (symbol != null) names.add(symbol.getName());
                    Data data = program.getListing().getDataContaining(at);
                    if (data != null && data.getPrimarySymbol() != null) names.add(data.getPrimarySymbol().getName());
                }
            }
        }
        return names;
    }

    /** The identifiers of `c` that name a global symbol of the program. */
    static java.util.Set<String> globalNames(ghidra.program.model.listing.Program program, String c) {
        java.util.Set<String> names = new java.util.HashSet<>();
        java.util.Set<String> seen = new java.util.HashSet<>();
        java.util.regex.Matcher word = java.util.regex.Pattern.compile("[A-Za-z_][A-Za-z0-9_]*").matcher(c);
        while (word.find()) {
            String name = word.group();
            if (seen.add(name) && !program.getSymbolTable().getGlobalSymbols(name).isEmpty()) names.add(name);
        }
        return names;
    }

    /**
     * Whether an operand reaches memory through a base register: `[RDI +
     * 0x121C]` is a field of what RDI points at, never module address 0x121C,
     * though in an image based at zero Ghidra may make it a reference to one
     * (issue 42abc327). A register that is only a scaled index (`[RAX*0x4 +
     * 0x1230]`) indexes a table the displacement names, and RIP-relative is
     * an address: both stay references.
     */
    static boolean throughBaseRegister(Instruction instruction, int operand) {
        if (operand < 0 || operand >= instruction.getNumOperands()) return false;
        String text = instruction.getDefaultOperandRepresentation(operand);
        if (!text.contains("[")) return false;
        for (Object part : instruction.getOpObjects(operand)) {
            if (!(part instanceof ghidra.program.model.lang.Register register)) continue;
            String name = register.getName();
            if (name.equalsIgnoreCase("RIP") || name.equalsIgnoreCase("EIP")) continue;
            java.util.regex.Matcher at = java.util.regex.Pattern
                .compile("(?i)(?<![A-Z0-9_])" + java.util.regex.Pattern.quote(name) + "(?![A-Z0-9_])\\s*(\\*)?")
                .matcher(text);
            while (at.find()) {
                if (at.group(1) == null) return true;
            }
        }
        return false;
    }

    /**
     * Whether an operand of `instruction` names `to`: holds it as an address or
     * a constant, or reaches it RIP-relative. A reference Ghidra derived from a
     * register's value names nothing the instruction holds — `REP STOSW`
     * through RDI, loaded earlier from `[RSI + 0x323C]`, gets DATA references
     * to 0x323C and 0x323E at image base 0 (issue 458a6f76) — and the
     * instruction that loaded the register carries the address if it is one.
     */
    static boolean namedByOperands(Instruction instruction, Address to) {
        for (int operand = 0; operand < instruction.getNumOperands(); operand++) {
            for (Object part : instruction.getOpObjects(operand)) {
                if (part instanceof Address address && address.equals(to)) return true;
                if (part instanceof ghidra.program.model.scalar.Scalar scalar
                        && scalar.getUnsignedValue() == to.getOffset()) return true;
                if (part instanceof ghidra.program.model.lang.Register register
                        && (register.getName().equalsIgnoreCase("RIP") || register.getName().equalsIgnoreCase("EIP"))) {
                    return true;
                }
            }
        }
        return false;
    }

    /**
     * Whether `scalar` is the scale of an index register in a memory operand
     * (`RDI*0x1`), which the operand's objects list beside its displacement.
     */
    static boolean isScale(Instruction instruction, int operand, ghidra.program.model.scalar.Scalar scalar) {
        String text = instruction.getDefaultOperandRepresentation(operand);
        if (!text.contains("[") || !text.contains("*")) return false;
        long v = scalar.getUnsignedValue();
        if (v != 1 && v != 2 && v != 4 && v != 8) return false;
        return java.util.regex.Pattern.compile("(?i)\\*\\s*(0x0*" + Long.toHexString(v) + "|" + v + ")(?![0-9a-f])")
            .matcher(text).find();
    }

    static ghidra.app.decompiler.DecompileOptions decompileOptions(ghidra.program.model.listing.Program program) {
        ghidra.app.decompiler.DecompileOptions options = new ghidra.app.decompiler.DecompileOptions();
        options.grabFromProgram(program);
        options.setNullToken(true);
        options.setRespectReadOnly(false);
        // Every opening brace on the line of what opens it: `void F(void) {`,
        // `} else {` (the decompiler's brace-else-1), loops and switch alike.
        options.setFunctionBraceFormat(ghidra.app.decompiler.DecompileOptions.BraceStyle.Same);
        options.setIfElseBraceFormat(ghidra.app.decompiler.DecompileOptions.BraceStyle.Same);
        options.setLoopBraceFormat(ghidra.app.decompiler.DecompileOptions.BraceStyle.Same);
        options.setSwitchBraceFormat(ghidra.app.decompiler.DecompileOptions.BraceStyle.Same);
        return options;
    }

    // The decompiled C, written from the decompiler's tokens so that every
    // token's place in the text is known, and the spans a reader colours and
    // follows: a called function with its entry, a global with its address,
    // a type, a parameter, a local, a constant, a keyword, a comment. Offsets
    // are UTF-16 code units into `c`, the units a Swift or Java string counts.
    /**
     * The C as the artifact holds it, comments indented with the code, for what
     * reads the live program: Ghidra's own text sets every comment at a fixed
     * column.
     */
    static String indentedC(Function function, DecompileResults results) {
        if (results.getCCodeMarkup() == null) return results.getDecompiledFunction().getC();
        List<ClangLine> lines = new PrettyPrinter(function, results.getCCodeMarkup(), null).getLines();
        List<String> indents = commentIndents(lines);
        StringBuilder text = new StringBuilder();
        for (int at = 0; at < lines.size(); at++) {
            // As the artifact writes it: without the endless loop's note.
            if (isDoNothingLoopWarning(lines.get(at))) continue;
            text.append(indents.get(at));
            for (ClangToken token : lines.get(at).getAllTokens()) text.append(token.getText());
            text.append('\n');
        }
        return text.toString();
    }

    /**
     * The language patches this Ghidra was compiled with for the program's
     * processor, from the marker Scripts/make-patched-ghidra.sh leaves in it:
     * its first line is `x86:descriptor-tables-1+NDS32:nds32-standby-1`; a
     * patch without a processor is NDS32's when named `nds32-…`, else x86's
     * (`LanguagePatches` in Swift reads it the same way).
     * null on a stock install, and for a processor no patch is for — so an x86
     * module's recipe stays `-lang-descriptor-tables-1`.
     */
    private String languagePatch() {
        String line = patchMarker("byteripper-language-patch");
        if (line == null) return null;
        String processor = currentProgram.getLanguage().getProcessor().toString();
        java.util.List<String> mine = new java.util.ArrayList<>();
        for (String each : line.split("\\+")) {
            int colon = each.indexOf(':');
            String owner = colon >= 0 ? each.substring(0, colon) : each.toLowerCase().startsWith("nds32-") ? "NDS32" : "x86";
            if (owner.equalsIgnoreCase(processor)) mine.add(colon < 0 ? each : each.substring(colon + 1));
        }
        return mine.isEmpty() ? null : String.join("+", mine);
    }

    /**
     * The first line of a marker Scripts/make-patched-ghidra.sh leaves in the
     * install — the language patch, or the decompiler's (stack-params-1);
     * null on a stock install.
     */
    private static String patchMarker(String name) {
        try {
            java.io.File marker = new java.io.File(Application.getInstallationDirectory().getFile(false), name);
            return marker.isFile() ? java.nio.file.Files.readAllLines(marker.toPath()).get(0).trim() : null;
        } catch (Exception unreadable) {
            return null;
        }
    }

    private void appendC(StringBuilder json, Function function, DecompileResults results) {
        PrettyPrinter printer = new PrettyPrinter(function, results.getCCodeMarkup(), null);
        HighFunction high = results.getHighFunction();
        StringBuilder text = new StringBuilder();
        List<String> spans = new ArrayList<>();
        // Where each call in the text is made: the call's own address, so a
        // place in the listing — a POST code's call, a status-code call —
        // is found in the C too.
        List<String> sites = new ArrayList<>();
        // Where each field of a structure is named: the structure and the
        // field's offset in it, so a reader can show the field's line.
        List<String> fields = new ArrayList<>();
        // The blocks the decompiler left out because, with the values it
        // knows, they cannot run: one warning line each, dozens in a hand-
        // written routine. Two or more are written as one line, and their
        // addresses go to `c_unreachable`.
        List<ClangLine> lines = printer.getLines();
        List<String> unreachable = new ArrayList<>();
        for (ClangLine line : lines) {
            String block = unreachableBlock(line);
            if (block != null) unreachable.add(block);
        }
        boolean fold = unreachable.size() > 1;
        String folded = null;
        List<String> indents = commentIndents(lines);
        for (int at = 0; at < lines.size(); at++) {
            ClangLine line = lines.get(at);
            // The decompiler's note over an endless loop says nothing the
            // loop below it does not show: that one line is left out, and
            // every other warning stays.
            if (isDoNothingLoopWarning(line)) continue;
            if (fold && unreachableBlock(line) != null) {
                if (folded == null) {
                    text.append(indents.get(at));
                    String summary = "/* WARNING: Removing " + unreachable.size() + " unreachable blocks */";
                    int start = text.length();
                    text.append(summary).append('\n');
                    spans.add("[" + start + ", " + summary.length() + ", " + quote("comment") + "]");
                    folded = "[" + start + ", " + summary.length() + ", [" + String.join(", ", unreachable) + "]]";
                }
                continue;
            }
            text.append(indents.get(at));
            for (ClangToken token : line.getAllTokens()) {
                String piece = token.getText();
                int start = text.length();
                text.append(piece);
                if (piece.isEmpty() || piece.isBlank()) continue;
                PcodeOp callOp = token.getPcodeOp();
                if (callOp != null && (callOp.getOpcode() == PcodeOp.CALL || callOp.getOpcode() == PcodeOp.CALLIND
                        || callOp.getOpcode() == PcodeOp.CALLOTHER)
                        && token.getSyntaxType() == ClangToken.FUNCTION_COLOR) {
                    sites.add("[" + start + ", " + piece.length() + ", "
                        + quote(hex(callOp.getSeqnum().getTarget())) + "]");
                }
                if (token instanceof ClangTypeToken typeToken) note(typeToken.getDataType());
                if (token instanceof ClangFieldToken field) {
                    DataType parent = note(field.getDataType());
                    if (parent != null) {
                        fields.add("[" + start + ", " + piece.length() + ", " + quote(parent.getName())
                            + ", " + field.getOffset() + "]");
                    }
                }
                // A bit field is a token of its own: the decompiler names the
                // component, and the component says where its bits are, as Ghidra
                // laid them out by the compiler's rules — the byte its storage
                // starts at, the first bit counted from that storage's least
                // significant bit, and how many bits it has.
                if (token instanceof ClangBitFieldToken bitField) {
                    DataType parent = note(bitField.getDataType());
                    DataTypeComponent component = bitField.getComponent();
                    if (parent != null && component != null && component.isBitFieldComponent()) {
                        BitFieldDataType bits = (BitFieldDataType) component.getDataType();
                        fields.add("[" + start + ", " + piece.length() + ", " + quote(parent.getName())
                            + ", " + component.getOffset() + ", " + component.getOffset() + ", "
                            + bits.getBitOffset() + ", " + bits.getBitSize() + "]");
                    }
                }
                String kind = null;
                String target = null;
                switch (token.getSyntaxType()) {
                    case ClangToken.KEYWORD_COLOR: kind = "keyword"; break;
                    case ClangToken.COMMENT_COLOR: kind = "comment"; break;
                    case ClangToken.TYPE_COLOR: kind = "type"; break;
                    case ClangToken.CONST_COLOR: kind = "constant"; break;
                    case ClangToken.PARAMETER_COLOR: kind = "parameter"; break;
                    case ClangToken.VARIABLE_COLOR:
                        // The decompiler prints a zero pointer in the colour of a
                        // variable. It is the constant it was before it read `NULL`.
                        kind = token.getVarnode() != null && token.getVarnode().isConstant() ? "constant" : "local";
                        break;
                    case ClangToken.FUNCTION_COLOR:
                        // A call the processor model makes into a named p-code
                        // operation — x86's SIDT, SGDT — has no function behind
                        // it: it is one instruction of the image, and the span
                        // says so rather than pointing at nothing.
                        if (callOp != null && callOp.getOpcode() == PcodeOp.CALLOTHER) {
                            kind = "pcode";
                        } else {
                            kind = "function";
                            target = calledEntry(token);
                        }
                        break;
                    case ClangToken.GLOBAL_COLOR:
                        kind = "global";
                        target = globalAddress(token, high);
                        break;
                    case ClangToken.SPECIAL_COLOR:
                        // The decompiler prints a volatile global — a chip's
                        // register, `SMFI_ECINDAR1 = 0xfe;` — in the special
                        // colour. It is a global all the same, at its address.
                        if (token instanceof ClangVariableToken) {
                            target = globalAddress(token, high);
                            if (target != null) kind = "global";
                        }
                        break;
                    default: break;
                }
                if (kind == null) continue;
                spans.add("[" + start + ", " + piece.length() + ", " + quote(kind)
                    + (target == null ? "" : ", " + quote(target)) + "]");
            }
            text.append('\n');
        }
        json.append("      \"c\": ").append(quote(text.toString())).append(",\n");
        json.append("      \"c_spans\": [").append(String.join(", ", spans)).append("],\n");
        json.append("      \"c_sites\": [").append(String.join(", ", sites)).append("],\n");
        json.append("      \"c_fields\": [").append(String.join(", ", fields)).append("],\n");
        if (folded != null) json.append("      \"c_unreachable\": ").append(folded).append(",\n");
    }

    // The names that say a review has not passed: Ghidra's placeholders
    // (TOOL_CONTRACTS §18 W10). The owner asks here too, and the registry's
    // `LibraryEntryReview.placeholder` in Swift reads by the same pattern.
    private static final Pattern PLACEHOLDER = Pattern.compile(
        "^(param_\\d+|(local_(res)?[0-9a-fA-F]+|[pa]*[A-Za-z_]?Stack([XY]?_[0-9a-fA-F]+|[0-9a-fA-F]{8,16}))(_x?[0-9]{2,5})?|[A-Za-z_][A-Za-z0-9_]*Var\\d+|extraout_[A-Z0-9]+"
        + "|in_[A-Z0-9]+|in_stack_[0-9a-fA-F]+|unaff_[A-Z0-9]+|undefined.*)$");

    static boolean placeholder(String name) {
        return name != null && PLACEHOLDER.matcher(name).matches();
    }

    private static boolean undefined(DataType type) {
        if (type == null) return true;
        if (type instanceof ghidra.program.model.data.Undefined) return true;
        String name = type.getDisplayName();
        return name != null && name.startsWith("undefined");
    }

    // A decompiler piece of a register or a `unique:` space, not a stored
    // variable: a value split as a review types around it, not a name missed.
    // A value split over two registers — `EDX:4,EAX:4` for a 64-bit one — is
    // one piece too: `isRegisterStorage()` is true of a single register only.
    /**
     * A slot of the function's own frame that it reads and never writes:
     * Ghidra's `in_stack_…`. A struct passed by value is copied there with
     * REP MOVSD before a call, and the decompiler, not seeing the stores,
     * reads the copy's dwords as inputs. It keeps no name or type on them
     * (issue 596d64b0), so they are its pieces, not locals a review missed. A
     * slot above the return address is an undeclared parameter, and stays a
     * gap; so does a `local_…` the function only passes by address, which
     * Ghidra names and types like any other (issue c772bbf4).
     */
    /**
     * The program's record of the frame slots the decompiler would not keep a
     * name on: a rename of one was tried, and its C still printed the
     * placeholder (issue 025eb415). By its first use, one storage per line.
     * The destination of a struct copied by value with REP MOVSD is such a
     * slot when the decompiler reads it as a register left by a call: the
     * review can only say what it is in a comment, so it is the decompiler's
     * piece, not a local left to name.
     */
    static final String REFUSED_NAMES = "ByteRipper: slots the decompiler keeps no name on";

    static boolean refusedName(HighSymbol symbol) {
        Address at = symbol.getPCAddress();
        ghidra.program.model.listing.VariableStorage storage = symbol.getStorage();
        if (at == null || storage == null || symbol.getHighFunction() == null) return false;
        ghidra.program.model.listing.Program program = symbol.getHighFunction().getFunction().getProgram();
        ghidra.program.model.util.StringPropertyMap map =
            program.getUsrPropertyManager().getStringPropertyMap(REFUSED_NAMES);
        String held = map == null ? null : map.getString(at);
        return held != null && Arrays.asList(held.split("\n")).contains(storage.toString());
    }

    /** Records a refused slot; in a transaction of the caller's. */
    static void recordRefusedName(ghidra.program.model.listing.Program program, Address at, String storage)
            throws Exception {
        ghidra.program.model.util.PropertyMapManager maps = program.getUsrPropertyManager();
        ghidra.program.model.util.StringPropertyMap map = maps.getStringPropertyMap(REFUSED_NAMES);
        if (map == null) map = maps.createStringPropertyMap(REFUSED_NAMES);
        String held = map.getString(at);
        if (held != null && Arrays.asList(held.split("\n")).contains(storage)) return;
        map.add(at, held == null ? storage : held + "\n" + storage);
    }

    static boolean unwrittenFrameSlot(HighSymbol symbol) {
        ghidra.program.model.listing.VariableStorage storage = symbol.getStorage();
        if (storage == null || !storage.isStackStorage() || storage.getStackOffset() >= 0) return false;
        if (symbol.getName() == null || !symbol.getName().startsWith("in_stack_")) return false;
        ghidra.program.model.pcode.HighVariable high = symbol.getHighVariable();
        if (high == null) return false;
        ghidra.program.model.pcode.Varnode representative = high.getRepresentative();
        return representative != null && representative.isInput();
    }

    private static boolean fragment(ghidra.program.model.listing.VariableStorage storage) {
        if (storage == null) return false;
        if (storage.isRegisterStorage() || storage.isUniqueStorage() || storage.isHashStorage()) return true;
        ghidra.program.model.pcode.Varnode[] pieces = storage.getVarnodes();
        if (pieces == null || pieces.length == 0) return false;
        for (ghidra.program.model.pcode.Varnode piece : pieces) {
            if (piece.getAddress().getAddressSpace().getType()
                    != ghidra.program.model.address.AddressSpace.TYPE_REGISTER) {
                return false;
            }
        }
        return true;
    }

    /**
     * Where the owner keeps a function's `library_entry`: a JSON object it
     * writes before each export (Owner.refreshLibraryStates). A program no
     * owner published has none.
     */
    static final String LIBRARY_STATE = "ByteRipper.libraryState";

    static String libraryState(Function function) {
        ghidra.program.model.util.StringPropertyMap states =
            function.getProgram().getUsrPropertyManager().getStringPropertyMap(LIBRARY_STATE);
        String state = states == null ? null : states.getString(function.getEntryPoint());
        return state == null || state.isBlank() ? null : state;
    }

    /**
     * A digest of the bytes the function's data references point at, in the
     * order of its instructions: the body's key masks the operand, so the same
     * code about another GUID has the same key and is another function. A
     * reference covers 16 bytes, whatever Ghidra defined there: how far a table
     * was typed in one module is no difference. A string ends at its terminator,
     * since what a module keeps after a short one is none either. Anything else
     * reads its 16 bytes, neighbours and all, so doubt reads as a difference and
     * the function stays the module's.
     * Null for a function that refers to no data. Which references count is
     * what Owner.libraryOutside counts as `data_references`.
     */
    static String referenceBytes(Function function) {
        ghidra.program.model.listing.Program program = function.getProgram();
        ghidra.program.model.listing.Listing listing = program.getListing();
        Address entry = function.getEntryPoint();
        boolean baseIsReal = program.getImageBase().getOffset() >= 0x10000;
        java.security.MessageDigest digest;
        try {
            digest = java.security.MessageDigest.getInstance("SHA-256");
        } catch (java.security.NoSuchAlgorithmException error) {
            return null;
        }
        boolean any = false;
        ghidra.program.model.listing.InstructionIterator instructions = listing.getInstructions(function.getBody(), true);
        while (instructions.hasNext()) {
            ghidra.program.model.listing.Instruction instruction = instructions.next();
            java.util.TreeSet<Address> named = new java.util.TreeSet<>();
            for (ghidra.program.model.symbol.Reference reference : instruction.getReferencesFrom()) {
                if (reference.isStackReference() || reference.getReferenceType().isFlow()) continue;
                named.add(reference.getToAddress());
            }
            if (baseIsReal) {
                for (int operand = 0; operand < instruction.getNumOperands(); operand++) {
                    for (Object part : instruction.getOpObjects(operand)) {
                        if (!(part instanceof ghidra.program.model.scalar.Scalar scalar)) continue;
                        try {
                            named.add(entry.getNewAddress(scalar.getUnsignedValue()));
                        } catch (Exception error) {
                            // Not an address of this space.
                        }
                    }
                }
            }
            for (Address to : named) {
                if (!to.isMemoryAddress() || !program.getMemory().contains(to) || function.getBody().contains(to)
                        || listing.getInstructionAt(to) != null) continue;
                byte[] bytes = new byte[16];
                int read;
                try {
                    read = program.getMemory().getBytes(to, bytes);
                } catch (ghidra.program.model.mem.MemoryAccessException error) {
                    read = 0;
                }
                read = textLength(bytes, read);
                digest.update(new byte[] { (byte) (read >> 8), (byte) read });
                digest.update(bytes, 0, Math.max(0, read));
                any = true;
            }
        }
        if (!any) return null;
        StringBuilder hex = new StringBuilder();
        byte[] sum = digest.digest();
        for (int at = 0; at < 16; at++) hex.append(String.format("%02x", sum[at]));
        return hex.toString();
    }

    /**
     * What the body names outside itself and the stack: a reference to memory
     * that is not a call or a jump, or a constant that lands in the image — a
     * `PUSH imm32` of a GUID's address, or `MOV EAX,imm; CALL EAX`, carries no
     * reference until something makes one. An address where an instruction
     * starts is code, an indirect callee; any other is data, by the offset of
     * the instruction that names it. A small constant in an image based at zero
     * is not taken for an address. It errs towards naming: a doubt keeps a
     * function in its module.
     */
    static void outside(Function function, Map<String, Address> data, Set<Address> code) {
        Listing listing = function.getProgram().getListing();
        InstructionIterator instructions = listing.getInstructions(function.getBody(), true);
        while (instructions.hasNext()) {
            Instruction instruction = instructions.next();
            for (Address to : outside(function, instruction)) {
                if (listing.getInstructionAt(to) != null) code.add(to);
                else data.putIfAbsent(String.format("0x%X", instruction.getAddress().subtract(function.getEntryPoint())), to);
            }
        }
    }

    /** What one instruction of the body names outside it, by the rule above. */
    static List<Address> outside(Function function, Instruction instruction) {
        ghidra.program.model.listing.Program program = function.getProgram();
        Address entry = function.getEntryPoint();
        boolean baseIsReal = program.getImageBase().getOffset() >= 0x10000;
        List<Address> named = new ArrayList<>();
        for (ghidra.program.model.symbol.Reference reference : instruction.getReferencesFrom()) {
            if (reference.isStackReference() || reference.getReferenceType().isFlow()) continue;
            if (throughBaseRegister(instruction, reference.getOperandIndex())) continue;
            if (!namedByOperands(instruction, reference.getToAddress())) continue;
            // An immediate in an image based at zero is a constant, not an
            // address: GetApicId's `MOV R8D,0x400` is the x2APIC enable
            // bit, and Ghidra's PARAM reference to 0x400 made AsmReadCr2
            // its callee (issue 787b26b6). Such an image reaches its data
            // RIP-relative, through a memory operand.
            if (!baseIsReal && !instruction.getDefaultOperandRepresentation(
                    Math.max(0, reference.getOperandIndex())).contains("[")) continue;
            named.add(reference.getToAddress());
        }
        if (baseIsReal) {
            for (int operand = 0; operand < instruction.getNumOperands(); operand++) {
                for (Object part : instruction.getOpObjects(operand)) {
                    if (!(part instanceof ghidra.program.model.scalar.Scalar scalar)) continue;
                    try {
                        named.add(entry.getNewAddress(scalar.getUnsignedValue()));
                    } catch (Exception error) {
                        // Not an address of this space.
                    }
                }
            }
        }
        named.removeIf(to -> !to.isMemoryAddress() || !program.getMemory().contains(to) || function.getBody().contains(to));
        return named;
    }

    /**
     * The globals a body reads, by the offset of the instruction that names
     * each: the name a review gave it, its type — null when it has none —,
     * for a GUID, its value, and for a string, its bytes (`stringBytes`).
     * What lets a library function read a module's global of a shared type:
     * the registry keeps the type, and another module's function is the
     * entry's only where its global there has the same.
     */
    static List<String[]> globals(Function function) {
        Map<String, Address> data = new java.util.LinkedHashMap<>();
        outside(function, data, new HashSet<>());
        List<String[]> found = new ArrayList<>();
        Listing listing = function.getProgram().getListing();
        for (Map.Entry<String, Address> each : data.entrySet()) {
            Data datum = listing.getDefinedDataAt(each.getValue());
            DataType type = datum == null ? null : datum.getDataType();
            ghidra.program.model.symbol.Symbol symbol = function.getProgram().getSymbolTable().getPrimarySymbol(each.getValue());
            found.add(new String[] {
                each.getKey(),
                symbol == null ? null : symbol.getName(),
                type == null || ghidra.program.model.data.Undefined.isUndefined(type) ? null : type.getDisplayName(),
                isGuidType(type) ? guidText(function.getProgram(), each.getValue()) : null,
                isGuidType(type) ? null : stringBytes(function.getProgram(), each.getValue()),
            });
        }
        return found;
    }

    /**
     * Whether a datum's type is a GUID itself — not a pointer to one, nor an
     * array: a GUID global reads like a shared global under the GUID registry's
     * name for its value (issue d92d6b88).
     */
    static boolean isGuidType(DataType type) {
        if (type == null) return false;
        String name = type.getName();
        return name.equals("EFI_GUID") || name.equals("GUID") || name.equals("_EFI_GUID") || name.equals("_GUID");
    }

    /**
     * The 16 bytes at `at` read as an EFI_GUID, `8-4-4-4-12` in capitals; null
     * where the image has no 16 initialized bytes.
     */
    static String guidText(ghidra.program.model.listing.Program program, Address at) {
        byte[] raw = new byte[16];
        try {
            if (program.getMemory().getBytes(at, raw) != 16) return null;
        } catch (ghidra.program.model.mem.MemoryAccessException | ghidra.program.model.address.AddressOutOfBoundsException e) {
            return null;
        }
        java.nio.ByteBuffer bytes = java.nio.ByteBuffer.wrap(raw).order(java.nio.ByteOrder.LITTLE_ENDIAN);
        StringBuilder text = new StringBuilder(String.format("%08X-%04X-%04X-", bytes.getInt(0),
                bytes.getShort(4) & 0xFFFF, bytes.getShort(6) & 0xFFFF));
        for (int i = 8; i < 16; i++) {
            if (i == 10) text.append('-');
            text.append(String.format("%02X", raw[i] & 0xFF));
        }
        return text.toString();
    }

    /**
     * The bytes of the string at `at`, terminator included, as lowercase hex;
     * null where no string starts there. A string is at least four printable
     * characters, narrow or UTF-16, ending in its terminator within 1024
     * bytes. An `amd` or `intel` library function may read one: its bytes
     * enter the entry, and in another module the body is the entry's only
     * where the string there has the same bytes (`LibraryProposal.admittingStrings`).
     */
    static String stringBytes(ghidra.program.model.listing.Program program, Address at) {
        byte[] raw = new byte[1024];
        int read;
        try {
            read = program.getMemory().getBytes(at, raw);
        } catch (ghidra.program.model.mem.MemoryAccessException | ghidra.program.model.address.AddressOutOfBoundsException e) {
            return null;
        }
        int length = -1;
        int narrow = 0;
        while (narrow < read && printable(raw[narrow])) narrow++;
        if (narrow >= 4 && narrow < read && raw[narrow] == 0) length = narrow + 1;
        if (length < 0) {
            int wide = 0;
            while (wide + 1 < read && printable(raw[wide]) && raw[wide + 1] == 0) wide += 2;
            if (wide >= 8 && wide + 1 < read && raw[wide] == 0 && raw[wide + 1] == 0) length = wide + 2;
        }
        if (length < 0) return null;
        StringBuilder hex = new StringBuilder();
        for (int i = 0; i < length; i++) hex.append(String.format("%02x", raw[i] & 0xFF));
        return hex.toString();
    }

    /** How many of the bytes count: a string's up to its terminator, else all of them. */
    static int textLength(byte[] bytes, int read) {
        int narrow = 0;
        while (narrow < read && printable(bytes[narrow])) narrow++;
        if (narrow > 0 && narrow < read && bytes[narrow] == 0) return narrow;
        int wide = 0;
        while (wide + 1 < read && printable(bytes[wide]) && bytes[wide + 1] == 0) wide += 2;
        if (wide > 2 && wide + 1 < read && bytes[wide] == 0 && bytes[wide + 1] == 0) return wide;
        return read;
    }

    private static boolean printable(byte value) {
        return value >= 0x20 && value < 0x7F || value == '\t' || value == '\n' || value == '\r';
    }

    private static ghidra.feature.fid.service.FidService fid;

    /** The body's key, as the registry writes it; null where none can be made. */
    static String bodyKey(Function function) {
        if (function.isExternal() || function.isThunk()) return null;
        ghidra.feature.fid.hash.FidHashQuad hash = bodyHash(function);
        if (hash == null) return null;
        return Long.toHexString(hash.getCodeUnitSize()) + "-" + String.format("%016x", hash.getFullHash())
            + "-" + String.format("%016x", hash.getSpecificHash());
    }

    /**
     * What the library registry knows a body by: Function ID's hashes. Function
     * ID hashes nothing under four instructions, so a body that short is hashed
     * from its exact bytes. One `RET` is many functions, so that names candidates
     * and identifies nothing: a review binds the function to an entry by its id.
     * Null for an external function, and for a thunk Function ID does not hash.
     */
    static ghidra.feature.fid.hash.FidHashQuad bodyHash(Function function) {
        try {
            if (fid == null) fid = new ghidra.feature.fid.service.FidService();
            ghidra.feature.fid.hash.FidHashQuad hash = fid.hashFunction(function);
            if (hash != null || function.isExternal() || function.isThunk()) return hash;
            return shortBodyHash(function);
        } catch (Exception error) {
            return null;
        }
    }

    private static ghidra.feature.fid.hash.FidHashQuad shortBodyHash(Function function) throws Exception {
        java.security.MessageDigest digest = java.security.MessageDigest.getInstance("SHA-256");
        int units = 0;
        InstructionIterator code = function.getProgram().getListing().getInstructions(function.getBody(), true);
        while (code.hasNext()) {
            digest.update(code.next().getBytes());
            units++;
        }
        if (units == 0) return null;
        java.nio.ByteBuffer read = java.nio.ByteBuffer.wrap(digest.digest());
        long full = read.getLong(), specific = read.getLong();
        short size = (short) units;
        return new ghidra.feature.fid.hash.FidHashQuad() {
            @Override public short getCodeUnitSize() { return size; }
            @Override public long getFullHash() { return full; }
            @Override public byte getSpecificHashAdditionalSize() { return 0; }
            @Override public long getSpecificHash() { return specific; }
        };
    }

    /**
     * The comments the program held before anyone reviewed it, as `address/kind/text`, the address linear:
     * what Function ID's plate and any other analyzer left. The owner sets them
     * from its baseline. They are not a review's text, whatever a review would
     * make of them.
     */
    static java.util.Set<String> analysisComments = java.util.Set.of();

    /** Whether this comment is one the program held before any review. */
    static boolean writtenByAnalysis(Address at, String kind, String text) {
        return analysisComments.contains(linear(at) + "/" + kind + "/" + text);
    }

    /** The function's plate, unless analysis wrote it: nil when no review has. */
    static String reviewPlate(Function function) {
        String plate = function.getComment();
        if (plate == null || plate.isBlank() || writtenByAnalysis(function.getEntryPoint(), "plate", plate)) return null;
        return plate;
    }

    /**
     * How far a review has got with a function by the bar `full` sets, whatever
     * its level: the gaps that keep it from full — `name`, `plate`, `comments`,
     * `params`, `locals`, `c` — and whether any review work is there at all. The
     * export asks it of every function with a body; the owner asks it of a
     * library function too, which the library registry takes only at the bar.
     */
    static final class Assessment {
        final List<String> gaps = new ArrayList<>();
        boolean reviewWork;
    }

    static Assessment assess(Function function, DecompileResults decompiled, int steps) {
        Assessment result = new Assessment();
        boolean placeholderName = function.getSymbol().getSource() == SourceType.DEFAULT;
        boolean noPlate = reviewPlate(function) == null;
        // What the review itself did: a plate, a step comment, or a name
        // a person gave the function or one of its variables. A name the
        // UEFI pass read or the image carried is not review work.
        boolean reviewWork = function.getSymbol().getSource() == SourceType.USER_DEFINED
            || !noPlate || steps > 0;
        boolean badParameter = false;
        for (Parameter parameter : function.getParameters()) {
            if (parameter.getSymbol().getSource() == SourceType.USER_DEFINED) reviewWork = true;
            if (placeholder(parameter.getName()) || undefined(parameter.getDataType())) {
                badParameter = true;
            }
        }
        boolean badLocal = false;
        HighFunction high = decompiled == null ? null : decompiled.getHighFunction();
        if (high != null) {
            // One variable per storage: the decompiler can show several
            // symbols on one slot — eight bytes read as two halves, a byte
            // read twice — and a review names the slot once. The slot is a
            // gap only while none of its symbols is named and typed.
            java.util.Map<String, Boolean> slots = new java.util.LinkedHashMap<>();
            Iterator<HighSymbol> symbols = high.getLocalSymbolMap().getSymbols();
            while (symbols.hasNext()) {
                HighSymbol symbol = symbols.next();
                if (symbol.isParameter()) continue;
                if (symbol instanceof ghidra.program.model.pcode.EquateSymbol) continue;
                Symbol held = symbol.getSymbol();
                if (held != null && held.getSource() == SourceType.USER_DEFINED) reviewWork = true;
                // A register or `unique:` piece is the decompiler's split
                // of a value, not a stored variable: it is not a name the
                // review missed.
                if (fragment(symbol.getStorage()) || unwrittenFrameSlot(symbol) || refusedName(symbol)) continue;
                boolean named = !placeholder(symbol.getName()) && !undefined(symbol.getDataType());
                String storage = symbol.getStorage().toString();
                Boolean known = slots.get(storage);
                if (known == null || !known) slots.put(storage, named);
            }
            for (Boolean named : slots.values()) {
                if (!named) { badLocal = true; break; }
            }
        }
        if (placeholderName) result.gaps.add("name");
        if (noPlate) result.gaps.add("plate");
        // A short function whose plate tells its steps needs no comment in
        // its body: with a name, a plate and every parameter and local named,
        // a body of at most SHORT_BODY instructions is full without one.
        boolean shortAndExplained = !placeholderName && !noPlate && !badParameter && !badLocal
            && instructionCount(function) <= SHORT_BODY;
        if (steps == 0 && !shortAndExplained) result.gaps.add("comments");
        if (badParameter) result.gaps.add("params");
        if (badLocal) result.gaps.add("locals");
        // A body the decompiler could not read has no C to judge: its names
        // and comments can all pass while nobody can read the function. An
        // external or a thunk has no body of its own, and no C is what it is.
        if (high == null && !function.isExternal() && !function.isThunk()) result.gaps.add("c");
        result.reviewWork = reviewWork;
        return result;
    }

    /**
     * The most instructions a function may have and still be full with only
     * its plate: about one screen of C, three or four steps (user, 2026-11-30;
     * Fan1_StepToHostTarget, ~40 instructions, three steps in its plate).
     */
    static final int SHORT_BODY = 48;

    static int instructionCount(Function function) {
        int count = 0;
        InstructionIterator code = function.getProgram().getListing().getInstructions(function.getBody(), true);
        while (code.hasNext()) { code.next(); count++; }
        return count;
    }

    /** The step comments a review wrote in a function: pre, end-of-line and post. */
    static int stepComments(Function function) {
        int steps = 0;
        InstructionIterator code = function.getProgram().getListing().getInstructions(function.getBody(), true);
        while (code.hasNext()) {
            Instruction instruction = code.next();
            for (CommentType kind : new CommentType[] { CommentType.PRE, CommentType.EOL, CommentType.POST }) {
                String said = instruction.getComment(kind);
                if (said != null && !said.isBlank()) steps++;
            }
        }
        return steps;
    }

    // How far a review has got with a function, and the gaps that keep it
    // from `full`. A library routine is complete as it is, and a function
    // whose body the exporter does not write has nothing to review. Written
    // after the name and before the C, so the verdict meets a reader before
    // the code it is about.
    private static void appendReview(StringBuilder json, Function function,
            DecompileResults decompiled, int steps, boolean stub) {
        String level;
        List<String> gaps = new ArrayList<>();
        if (function.isExternal() || function.isThunk()) {
            level = "no_body";
        } else if (stub) {
            level = "stub";
            // Nothing reaches it: no call, no table slot, no datum points at it.
            if (!function.getProgram().getReferenceManager().hasReferencesTo(function.getEntryPoint())) {
                json.append("      \"unused\": true,\n");
            }
        } else {
            Assessment assessment = assess(function, decompiled, steps);
            gaps.addAll(assessment.gaps);
            if (gaps.isEmpty()) level = "full";
            else if (!assessment.reviewWork) level = "decompiled";
            else level = "partial";
        }
        json.append("      \"review_level\": ").append(quote(level)).append(",\n");
        // A project's own note for the publish, which stores the function as a
        // link to that entry (`ModuleFormat`): no store holds this field.
        String entry = libraryState(function);
        if (entry != null) json.append("      \"library_entry\": ").append(entry).append(",\n");
        // Kept in a store: what a review declined is not linked there later.
        StringPropertyMap declined = function.getProgram().getUsrPropertyManager()
            .getStringPropertyMap("ByteRipper.libraryDeclined");
        String refused = declined == null ? null : declined.getString(function.getEntryPoint());
        if (refused != null && !refused.isBlank()) {
            json.append("      \"library_declined\": [\"").append(refused.replace(",", "\", \"")).append("\"],\n");
        }
        StringPropertyMap candidates = function.getProgram().getUsrPropertyManager()
            .getStringPropertyMap("ByteRipper.libraryCandidate");
        String proposed = candidates == null ? null : candidates.getString(function.getEntryPoint());
        if (proposed != null) json.append("      \"library_candidate\": ").append(proposed).append(",\n");
        // The key the registry knows this body by: how a reader finds the one
        // description of a library function, with no mark needed.
        String body = bodyKey(function);
        if (body != null) json.append("      \"body\": ").append(quote(body)).append(",\n");
        String bytes = body == null ? null : referenceBytes(function);
        if (bytes != null) json.append("      \"reference_bytes\": ").append(quote(bytes)).append(",\n");
        if (body != null) {
            // The globals it reads and their types: a registry entry that reads
            // a global of a shared type is this function's only where its own
            // global has that type (`LibraryIndex.globalsDiffer`).
            List<String> globals = new ArrayList<>();
            for (String[] global : globals(function)) {
                globals.add("{\"offset\": " + quote(global[0])
                    + (global[1] == null ? "" : ", \"name\": " + quote(global[1]))
                    + (global[2] == null ? "" : ", \"type\": " + quote(global[2]))
                    + (global[3] == null ? "" : ", \"guid\": " + quote(global[3]))
                    + (global[4] == null ? "" : ", \"text\": " + quote(global[4])) + "}");
            }
            // Left out when empty, so a body that reads no global exports as
            // it did before the field existed.
            if (!globals.isEmpty()) {
                json.append("      \"globals\": [").append(String.join(", ", globals)).append("],\n");
            }
        }
        List<String> quoted = new ArrayList<>();
        for (String gap : gaps) quoted.add(quote(gap));
        json.append("      \"review_gaps\": [").append(String.join(", ", quoted)).append("],\n");
    }

    // What a review wrote at a named datum: its plate comment, else its pre,
    // end-of-line or repeatable one — what the name stands for.
    static String dataComment(Listing listing, Address address) {
        for (CommentType kind : new CommentType[] {
                CommentType.PLATE, CommentType.PRE, CommentType.EOL, CommentType.REPEATABLE }) {
            String text = listing.getComment(kind, address);
            if (text != null && !text.isBlank()) return text.strip();
        }
        return null;
    }

    // Each line's indent. The decompiler sets a comment at a fixed column
    // ("Comment line indent level", 20) whatever the nesting, so a comment
    // over a statement four levels in stood left of it and one at the top
    // level far right of it. A comment takes the indent of the code line it
    // stands over — the next line that is not a comment — as a comment in
    // written C does, and its later lines keep their step in from its first
    // (they line up under the text after the opening `/* `). One with no code
    // after it keeps its own. Written here, with the text, every offset still
    // counts the text as it is written.
    private static List<String> commentIndents(List<ClangLine> lines) {
        List<String> indents = new ArrayList<>();
        for (ClangLine line : lines) indents.add(line.getIndentString());
        int at = 0;
        while (at < lines.size()) {
            if (!isCommentLine(lines.get(at))) {
                at++;
                continue;
            }
            int first = at;
            while (at < lines.size() && isCommentLine(lines.get(at))) at++;
            if (at == lines.size()) break;
            int target = indents.get(at).length();
            int base = indents.get(first).length();
            for (int line = first; line < at; line++) {
                int step = Math.max(0, indents.get(line).length() - base);
                indents.set(line, " ".repeat(target + step));
            }
        }
        return indents;
    }

    // Whether every token on the line that is not blank is a comment's.
    private static boolean isCommentLine(ClangLine line) {
        boolean any = false;
        for (ClangToken token : line.getAllTokens()) {
            if (token.getText().isBlank()) continue;
            if (token.getSyntaxType() != ClangToken.COMMENT_COLOR) return false;
            any = true;
        }
        return any;
    }

    private static final Pattern UNREACHABLE =
        Pattern.compile("/\\* WARNING: Removing unreachable block \\([^,()]*,0x([0-9a-fA-F]+)\\) \\*/");

    // Whether the line is only the decompiler's note over an endless loop,
    // "WARNING: Do nothing block with infinite loop" in a comment.
    private static boolean isDoNothingLoopWarning(ClangLine line) {
        StringBuilder text = new StringBuilder();
        for (ClangToken token : line.getAllTokens()) text.append(token.getText());
        return text.toString().trim().equals("/* WARNING: Do nothing block with infinite loop */");
    }

    // The block's address, quoted, when the line is the decompiler's
    // `/* WARNING: Removing unreachable block (ram,0x09dff3f0) */`.
    private static String unreachableBlock(ClangLine line) {
        StringBuilder text = new StringBuilder();
        for (ClangToken token : line.getAllTokens()) text.append(token.getText());
        Matcher matcher = UNREACHABLE.matcher(text.toString().trim());
        if (!matcher.matches()) return null;
        return quote(hex(Long.parseUnsignedLong(matcher.group(1), 16)));
    }

    // The type a token names, kept for `types` when it is one a reader wants
    // explained — a structure, a union, an enum, a typedef, a function type —
    // through its pointers and arrays. Answers what it kept.
    private DataType note(DataType type) {
        DataType base = named(type);
        if (base != null) namedTypes.putIfAbsent(base.getName(), base);
        return base;
    }

    private static DataType named(DataType type) {
        while (type instanceof Pointer || type instanceof Array) {
            type = type instanceof Pointer pointer ? pointer.getDataType() : ((Array) type).getDataType();
        }
        if (type instanceof Composite || type instanceof Enum || type instanceof TypeDef
                || type instanceof FunctionDefinition) return type;
        return null;
    }

    // The program's equates — the names a review gave the constants its
    // instructions hold — with what each is: its value, the enum it is a
    // member of, the member's comment (what the name stands for, and where it
    // comes from), and every operand that carries it. Sorted by name, then
    // value; an equate nothing uses any more is left out.
    private void appendEquates(StringBuilder json) {
        List<Equate> all = new ArrayList<>();
        java.util.Iterator<Equate> equates = currentProgram.getEquateTable().getEquates();
        while (equates.hasNext()) {
            Equate equate = equates.next();
            if (equate.getReferenceCount() > 0) all.add(equate);
        }
        all.sort((a, b) -> {
            int byName = a.getDisplayName().compareTo(b.getDisplayName());
            return byName != 0 ? byName : Long.compare(a.getValue(), b.getValue());
        });
        List<String> entries = new ArrayList<>();
        for (Equate equate : all) {
            Enum owner = null;
            if (equate.isEnumBased() && equate.isValidUUID()) {
                DataType type = currentProgram.getDataTypeManager().findDataTypeForID(equate.getEnumUUID());
                if (type instanceof Enum values) owner = values;
            }
            String name = equate.getDisplayName();
            String comment = owner == null ? null : owner.getComment(name);
            if (owner != null) namedTypes.putIfAbsent(owner.getName(), owner);
            List<String> references = new ArrayList<>();
            List<EquateReference> sorted = new ArrayList<>(List.of(equate.getReferences()));
            sorted.sort((a, b) -> {
                int byAddress = a.getAddress().compareTo(b.getAddress());
                return byAddress != 0 ? byAddress : Integer.compare(a.getOpIndex(), b.getOpIndex());
            });
            for (EquateReference reference : sorted) {
                references.add("[" + quote(hex(reference.getAddress())) + ", " + reference.getOpIndex() + "]");
            }
            entries.add("{\"name\": " + quote(name)
                + ", \"value\": " + quote(hex(equate.getValue()))
                + ", \"enum\": " + quote(owner == null ? null : owner.getName())
                + ", \"comment\": " + quote(comment == null || comment.isEmpty() ? null : comment)
                + ", \"references\": [" + String.join(", ", references) + "]}");
        }
        json.append("  \"equates\": [").append(String.join(", ", entries)).append("],\n");
    }

    // The review's groups — the functions, global variables and types of one
    // subsystem, with what it does — as the owner keeps them in the
    // program's options (`Harvest.VARIABLE_GROUPS`). Written only when the
    // review made one, so a program without them exports as it did.
    private void appendGroups(StringBuilder json) {
        String text = currentProgram.getOptions("ByteRipper").getString("variableGroups", null);
        if (text == null || text.isEmpty()) return;
        com.google.gson.JsonArray groups;
        try {
            groups = com.google.gson.JsonParser.parseString(text).getAsJsonArray();
        } catch (RuntimeException unreadable) {
            return;
        }
        List<String> entries = new ArrayList<>();
        for (com.google.gson.JsonElement element : groups) {
            com.google.gson.JsonObject group = element.getAsJsonObject();
            List<String> lists = new ArrayList<>();
            int members = 0;
            // The owner keeps a group's variables as `addresses`.
            for (String[] kind : new String[][] {{"functions", "functions"}, {"addresses", "variables"}, {"types", "types"}}) {
                List<String> listed = new ArrayList<>();
                com.google.gson.JsonElement kept = group.get(kind[0]);
                if (kept != null && kept.isJsonArray()) {
                    for (com.google.gson.JsonElement member : kept.getAsJsonArray()) listed.add(quote(member.getAsString()));
                }
                members += listed.size();
                lists.add("\"" + kind[1] + "\": [" + String.join(", ", listed) + "]");
            }
            if (members == 0) continue;
            entries.add("{\"name\": " + quote(group.get("name").getAsString())
                + ", \"description\": " + quote(group.has("description") ? group.get("description").getAsString() : null)
                + ", " + String.join(", ", lists) + "}");
        }
        if (entries.isEmpty()) return;
        json.append("  \"groups\": [").append(String.join(", ", entries)).append("],\n");
    }

    // The types the C names, as C: the declaration with every field's
    // offset and comment, the type's description, where it lives.
    private void appendTypes(StringBuilder json) {
        addFieldTypes();
        List<String> entries = new ArrayList<>();
        for (DataType type : namedTypes.values()) {
            String description = type.getDescription();
            // A typedef's words are the type's it names.
            if ((description == null || description.isEmpty()) && type instanceof TypeDef def) {
                description = def.getBaseDataType().getDescription();
            }
            entries.add("{\"name\": " + quote(type.getName())
                + ", \"path\": " + quote(type.getPathName())
                + ", \"kind\": " + quote(typeKind(type))
                + ", \"size\": " + Math.max(type.getLength(), 0)
                + ", \"description\": " + quote(description == null || description.isEmpty() ? null : description)
                + (sharedTypes.containsKey(type.getName())
                    ? ", \"shared\": true, \"library\": " + quote(sharedTypes.get(type.getName()).isEmpty()
                        ? null : sharedTypes.get(type.getName()))
                    : "")
                + (writtenTypes.contains(type.getName()) ? ", \"written\": true" : "")
                + (inventedTypes.containsKey(type.getName())
                    ? ", \"is\": " + quote(inventedTypes.get(type.getName())) : "")
                + ", \"c\": " + quote(typeC(type)) + "}");
        }
        json.append("  \"types\": [").append(String.join(", ", entries)).append("],\n");
    }

    // A type a field of an exported structure is declared with is exported
    // too, so its name in the structure's C leads somewhere: the enum of a
    // field or a bit field, a structure or union held by value, and a typedef
    // of a function pointer the field is declared with (`PE_COFF_LOADER_READ_FILE
    // ImageRead`), whose C is a prototype and brings in nothing more. One
    // reached through a pointer is not: a UEFI module's tables would bring
    // in the whole of EDK2.
    private void addFieldTypes() {
        java.util.ArrayDeque<DataType> work = new java.util.ArrayDeque<>(namedTypes.values());
        while (!work.isEmpty()) {
            DataType type = work.pop();
            DataType body = type instanceof TypeDef def ? def.getBaseDataType() : type;
            if (!(body instanceof Composite composite)) continue;
            for (DataTypeComponent component : composite.getDefinedComponents()) {
                DataType field = fieldType(component.getDataType());
                if (field != null && namedTypes.putIfAbsent(field.getName(), field) == null) work.push(field);
            }
        }
    }

    static DataType fieldType(DataType type) {
        while (type instanceof Array array) type = array.getDataType();
        if (type instanceof BitFieldDataType bits) type = bits.getBaseDataType();
        if (type instanceof Pointer) return null;
        DataType body = type instanceof TypeDef def ? def.getBaseDataType() : type;
        if (type instanceof TypeDef && body instanceof Pointer pointer
                && pointer.getDataType() instanceof FunctionDefinition) return type;
        if (!(body instanceof Composite || body instanceof Enum)) return null;
        return named(type);
    }

    // MARK: - A type as C

    static String typeKind(DataType type) {
        if (type instanceof TypeDef) return "typedef";
        if (type instanceof Structure) return "struct";
        if (type instanceof Union) return "union";
        if (type instanceof Enum) return "enum";
        if (type instanceof Pointer) return "pointer";
        if (type instanceof Array) return "array";
        if (type instanceof FunctionDefinition) return "function";
        return "builtin";
    }

    /**
     * The declaration: `typedef struct _X { … } X;` for a typedef of a tagged
     * type. Every field carries its offset, and a field's or an enum
     * member's comment follows it.
     */
    static String typeC(DataType type) {
        if (type instanceof TypeDef def) {
            DataType base = def.getDataType();
            // `typedef X X;` over the function definition X is the parser's
            // wrapper for `typedef RET X(args);` (issue 78ba6eb8): it reads as
            // the prototype it stands for, as the definition itself does.
            if (base instanceof FunctionDefinition function && function.getName().equals(def.getName())) {
                return function.getPrototypeString() + ";";
            }
            if (base instanceof Composite || base instanceof Enum) {
                return "typedef " + typeBody(base) + " " + def.getName() + ";";
            }
            // `typedef R (*X)(…)` is Ghidra's typedef X of `/functions/X *`:
            // printed by display name it read `typedef X * X;`, a typedef of
            // itself, and taken back as C it became one (issue 07cb5e92).
            String memory = dataMemory(def);
            if (memory != null && base instanceof Pointer pointer) {
                DataType pointee = pointer.getDataType();
                return "typedef " + (pointee == null ? "void" : pointee.getDisplayName()) + " " + memory + " * "
                    + def.getName() + ";";
            }
            String pointerToFunction = functionPointerDeclarator(base, def.getName());
            if (pointerToFunction != null) return "typedef " + pointerToFunction + ";";
            return "typedef " + declarator(base, def.getName()) + ";";
        }
        if (type instanceof Composite || type instanceof Enum) return typeBody(type) + ";";
        if (type instanceof FunctionDefinition function) return function.getPrototypeString() + ";";
        return type.getDisplayName();
    }

    /**
     * Keil's word for the data memory of an 8051 a pointer type points into,
     * which Ghidra keeps as the address-space setting of a typedef: `xdata`,
     * `idata`. Null for a plain pointer, for one into code and for a space
     * Keil has no word for: Ghidra's own names stay out of the C.
     */
    static String dataMemory(DataType type) {
        while (type instanceof TypeDef def) {
            String space = ghidra.program.model.data.AddressSpaceSettingsDefinition.DEF.getValue(def.getDefaultSettings());
            if (space != null) return space.equals("EXTMEM") ? "xdata" : space.equals("INTMEM") ? "idata" : null;
            type = def.getDataType();
        }
        return null;
    }

    private static String typeBody(DataType type) {
        StringBuilder out = new StringBuilder();
        if (type instanceof Enum values) {
            out.append("enum ").append(type.getName()).append(" {\n");
            long[] all = values.getValues();
            List<String> lines = new ArrayList<>();
            for (long value : all) {
                for (String name : values.getNames(value)) {
                    String line = "    " + name + " = 0x" + Long.toHexString(value).toUpperCase();
                    String comment = values.getComment(name);
                    lines.add(comment == null || comment.isEmpty() ? line
                              : line + ", // " + comment.replace('\n', ' '));
                }
            }
            // A comment follows its member's comma, so only the last line
            // has none to drop.
            for (int i = 0; i < lines.size(); i++) {
                String line = lines.get(i);
                boolean commented = line.contains(", // ");
                boolean last = i + 1 == lines.size();
                if (commented && last) line = line.replaceFirst(", // ", " // ");
                else if (!commented && !last) line = line + ",";
                out.append(line).append('\n');
            }
            out.append("}");
            return out.toString();
        }
        Composite composite = (Composite) type;
        out.append(composite instanceof Union ? "union " : "struct ").append(type.getName()).append(" {\n");
        // A one-byte type's fields all lie at 0: no offset column, only the fields.
        boolean offsets = type.getLength() > 1;
        for (DataTypeComponent component : asDeclared(composite)) {
            out.append("    ");
            if (offsets) out.append("/* 0x").append(String.format("%02X", component.getOffset())).append(" */ ");
            if (component.isBitFieldComponent()) {
                BitFieldDataType bits = (BitFieldDataType) component.getDataType();
                // Bits the C leaves without a name stay without one: a name
                // made up for them read as a field of the register, and `: 0`
                // with a name is no C.
                out.append(bits.getBaseDataType().getDisplayName())
                   .append(component.getFieldName() == null ? "" : " " + component.getFieldName())
                   .append(" : ").append(bits.getBitSize());
            } else {
                out.append(declarator(component.getDataType(), fieldName(component)));
            }
            out.append(";");
            if (component.getComment() != null) out.append(" // ").append(component.getComment().replace('\n', ' '));
            out.append('\n');
        }
        out.append("} /* size 0x").append(Integer.toHexString(type.getLength()).toUpperCase()).append(" */");
        return out.toString();
    }

    /**
     * The members in the order the C declares them. Ghidra keeps a big-endian
     * program's bit fields (an 8051's) from the most significant bit, while
     * the C says them from the least, as Keil lays them out and as
     * `ghidra_type` reads them: printed as kept, the text taken back turned
     * every register's bits round. A little-endian program's are in order.
     */
    static List<DataTypeComponent> asDeclared(Composite composite) {
        List<DataTypeComponent> order = new ArrayList<>(java.util.Arrays.asList(composite.getDefinedComponents()));
        if (composite instanceof Union || !composite.getDataOrganization().isBigEndian()) return order;
        for (int from = 0; from < order.size();) {
            if (!order.get(from).isBitFieldComponent()) { from++; continue; }
            int size = bitUnitSize(order.get(from)), to = from + 1;
            while (to < order.size() && order.get(to).isBitFieldComponent() && bitUnitSize(order.get(to)) == size) to++;
            List<DataTypeComponent> run = order.subList(from, to), declared = new ArrayList<>();
            if (!unitsAsDeclared(new ArrayList<>(run), size, -1, declared, new java.util.HashSet<>())) declared = byUnitEnds(new ArrayList<>(run), size);
            for (int at = 0; at < run.size(); at++) run.set(at, declared.get(at));
            from = to;
        }
        return order;
    }

    /**
     * The fields of one base type cut into the units the C would put them in,
     * each from its lowest bit. Where a unit starts is not kept, so the cut is
     * the one that reads back the same: a unit's fields follow each other from
     * bit 0, and the next unit's first field had no room left in it. False
     * where none is. `failed` holds the places already tried in vain.
     */
    private static boolean unitsAsDeclared(List<DataTypeComponent> run, int size, int left, List<DataTypeComponent> declared,
                                           java.util.Set<Long> failed) {
        if (run.isEmpty()) return true;
        if (!failed.add((long) run.size() << 8 | left + 1)) return false;
        for (int count = run.size(); count > 0; count--) {
            List<DataTypeComponent> unit = new ArrayList<>(run.subList(0, count));
            int end = endOf(unit), bits = 0;
            unit.sort(java.util.Comparator.comparingInt(each -> firstBit(each, end)));
            boolean follows = true;
            for (DataTypeComponent each : unit) {
                follows &= firstBit(each, end) == bits;
                bits += ((BitFieldDataType) each.getDataType()).getBitSize();
            }
            if (!follows || bits > size * 8 || ((BitFieldDataType) unit.get(0).getDataType()).getBitSize() <= left) continue;
            int kept = declared.size();
            declared.addAll(unit);
            if (unitsAsDeclared(run.subList(count, run.size()), size, size * 8 - bits, declared, failed)) return true;
            declared.subList(kept, declared.size()).clear();
        }
        return false;
    }

    /** The same from the fields' places alone: a unit ends where its last field does. */
    private static List<DataTypeComponent> byUnitEnds(List<DataTypeComponent> run, int size) {
        for (int to = run.size(); to > 0;) {
            int from = to - 1, end = endOf(run.subList(from, to));
            while (from > 0 && run.get(from - 1).getOffset() >= end - size) from--;
            run.subList(from, to).sort(java.util.Comparator.comparingInt(each -> firstBit(each, end)));
            to = from;
        }
        return run;
    }

    private static int endOf(List<DataTypeComponent> unit) {
        int end = 0;
        for (DataTypeComponent each : unit) end = Math.max(end, each.getOffset() + each.getLength());
        return end;
    }

    /** A field's lowest bit, counted from that of the unit that ends at `end`. */
    private static int firstBit(DataTypeComponent field, int end) {
        return (end - field.getOffset() - field.getLength()) * 8 + ((BitFieldDataType) field.getDataType()).getBitOffset();
    }

    private static int bitUnitSize(DataTypeComponent component) {
        return Math.max(1, ((BitFieldDataType) component.getDataType()).getBaseDataType().getLength());
    }

    /**
     * `R (*NAME)(args)` for a pointer (or a pointer to a pointer) to a
     * function definition, the signature written out in place; null for any
     * other type.
     */
    static String functionPointerDeclarator(DataType type, String name) {
        String stars = "";
        DataType at = type;
        while (at instanceof Pointer pointer && pointer.getDataType() != null) {
            stars += "*";
            at = pointer.getDataType();
        }
        if (stars.isEmpty() || !(at instanceof FunctionDefinition function)) return null;
        String prototype = function.getPrototypeString();
        int called = prototype.indexOf(function.getName() + "(");
        if (called < 0) return null;
        return prototype.substring(0, called) + "(" + stars + name + ")"
            + prototype.substring(called + function.getName().length());
    }

    /** `UINT8 Unknown01[7]` — an array's bounds after the name, outer first. */
    static String declarator(DataType type, String name) {
        if (type instanceof Array array) {
            return declarator(array.getDataType(), name + "[" + array.getNumElements() + "]");
        }
        return type.getDisplayName() + " " + name;
    }

    static String fieldName(DataTypeComponent component) {
        String name = component.getFieldName();
        return name != null ? name : component.getDefaultFieldName();
    }

    // The entry a function-name token calls, or names: the CALL's target, or
    // the function of that name.
    private String calledEntry(ClangToken token) {
        PcodeOp op = token.getPcodeOp();
        if (op != null && op.getOpcode() == PcodeOp.CALL) {
            return hex(op.getInput(0).getAddress());
        }
        if (token instanceof ClangFuncNameToken) {
            List<Function> functions = getGlobalFunctions(token.getText());
            if (functions.size() == 1) return hex(functions.get(0).getEntryPoint());
        }
        return null;
    }

    // The address of a global a token names.
    private String globalAddress(ClangToken token, HighFunction high) {
        try {
            HighSymbol symbol = token.getHighSymbol(high);
            if (symbol != null && symbol.isGlobal() && symbol.getStorage() != null) {
                Address address = symbol.getStorage().getMinAddress();
                if (address != null && address.isMemoryAddress()) return hex(address);
            }
        } catch (Exception ignored) {
            // A token whose symbol cannot be read has no target.
        }
        String address = memoryGlobal(token.getVarnode());
        if (address != null) return address;
        // A part of a global, `gFlags._0_1_`: the token prints the SUBPIECE
        // that takes the part, and the global is that operation's input.
        PcodeOp op = token.getPcodeOp();
        if (op != null && op.getOpcode() == PcodeOp.SUBPIECE) return memoryGlobal(op.getInput(0));
        return null;
    }

    // The global a memory varnode is, or a piece of: its symbol's address —
    // a piece of `gX` (`gX._1_1_ = …`) starts inside it, and the usages know
    // `gX` by where it starts; the varnode's own address only where no
    // symbol says more.
    private String memoryGlobal(Varnode varnode) {
        if (varnode == null || !varnode.isAddress() || !varnode.getAddress().isMemoryAddress()) return null;
        HighVariable high = varnode.getHigh();
        if (high instanceof HighGlobal) {
            HighSymbol symbol = high.getSymbol();
            if (symbol != null && symbol.getStorage() != null) {
                Address start = symbol.getStorage().getMinAddress();
                if (start != null && start.isMemoryAddress()) return hex(start);
            }
        }
        return hex(varnode.getAddress());
    }

    /** The calls Ghidra's own call graph leaves out: `MOV reg,imm` then `CALL reg`. */
    private static final class HeldCalls {
        final java.util.Map<Function, java.util.Set<Function>> callers = new java.util.HashMap<>();
        final java.util.Map<Function, java.util.Set<Function>> callees = new java.util.HashMap<>();
    }

    private HeldCalls heldCallsOfProgram;

    private HeldCalls heldCalls(ghidra.program.model.listing.Program program) {
        if (heldCallsOfProgram != null) return heldCallsOfProgram;
        HeldCalls calls = new HeldCalls();
        for (Function function : program.getFunctionManager().getFunctions(true)) {
            for (ghidra.program.model.listing.Instruction instruction
                     : program.getListing().getInstructions(function.getBody(), true)) {
                if (!instruction.getFlowType().isCall() || instruction.getFlows().length != 0) continue;
                ghidra.program.model.listing.Instruction holder = constantInRegister(program, instruction, function);
                if (holder == null) continue;
                Address held = imageAddress(program,
                    ((ghidra.program.model.scalar.Scalar) holder.getOpObjects(1)[0]).getUnsignedValue());
                Function target = held == null ? null : program.getFunctionManager().getFunctionAt(held);
                if (target == null) continue;
                calls.callees.computeIfAbsent(function, ignored -> new java.util.HashSet<>()).add(target);
                calls.callers.computeIfAbsent(target, ignored -> new java.util.HashSet<>()).add(function);
            }
        }
        heldCallsOfProgram = calls;
        return calls;
    }

    /** An address of this image, nil when the value is not one. */
    static Address imageAddress(ghidra.program.model.listing.Program program, long value) {
        try {
            Address at = program.getImageBase().getNewAddress(value);
            return program.getMemory().contains(at) ? at : null;
        } catch (Exception error) {
            return null;
        }
    }

    /**
     * The `MOV reg,imm` that gives a `CALL reg` or `JMP reg` its value, in the
     * same straight run of instructions; nil when something else writes the
     * register first, the run ends or nothing does.
     */
    static ghidra.program.model.listing.Instruction constantInRegister(ghidra.program.model.listing.Program program,
            ghidra.program.model.listing.Instruction call, Function function) {
        Object[] operand = call.getNumOperands() == 1 ? call.getOpObjects(0) : new Object[0];
        if (operand.length != 1 || !(operand[0] instanceof ghidra.program.model.lang.Register register)) return null;
        if (ghidra.program.model.lang.OperandType.isDynamic(call.getOperandType(0))) return null;
        ghidra.program.model.listing.Instruction current = call;
        for (int step = 0; step < 16; step++) {
            if (program.getReferenceManager().hasReferencesTo(current.getAddress())) return null;
            ghidra.program.model.listing.Instruction before = program.getListing().getInstructionBefore(current.getAddress());
            if (before == null || !function.getBody().contains(before.getAddress())
                || !before.getFlowType().isFallthrough() || before.getFlowType().isCall()) return null;
            for (Object written : before.getResultObjects()) {
                if (!(written instanceof ghidra.program.model.lang.Register other)
                    || other.getBaseRegister() != register.getBaseRegister()) continue;
                boolean constant = before.getMnemonicString().equals("MOV") && before.getNumOperands() == 2
                    && before.getOpObjects(1).length == 1
                    && before.getOpObjects(1)[0] instanceof ghidra.program.model.scalar.Scalar;
                return constant ? before : null;
            }
            current = before;
        }
        return null;
    }

    private static List<String> entries(java.util.Set<Function> functions) {
        List<Address> addresses = new ArrayList<>();
        for (Function function : functions) addresses.add(function.getEntryPoint());
        java.util.Collections.sort(addresses);
        List<String> quoted = new ArrayList<>();
        for (Address address : addresses) quoted.add(quote(hex(address)));
        return quoted;
    }

    private static String hex(Address address) {
        return "0x" + Long.toHexString(addressMap.linear(address)).toUpperCase();
    }

    /**
     * The one number an artifact, a review and the app give an address,
     * for a program with more than one address space: an 8051 EC's banked
     * code and its XDATA, IDATA, SFR and bit spaces.
     *
     * The rule is the EC pass's (`ApplyIte8051`), kept in the program's
     * `ByteRipper` options as `addressMap`:
     * `{"banks": {"window_start", "window_end", "first_bank", "overlays":
     * {"BANK0": 0, …}}, "spaces": {"EXTMEM": base, …}}`. A banked address
     * is its offset in the image: bank n's `a` is `first_bank + n *
     * (window_end - window_start) + (a - window_start)`; another space's
     * `a` is its base plus `a`. A program without the option (every PE, an
     * NDS32 EC) maps each address to its own offset.
     *
     * One program per run of this script and per owner, so the map in use
     * is static: set at the start of a run and when the owner opens its
     * program.
     */
    public static final class AddressMap {
        public static final AddressMap IDENTITY = new AddressMap(null);
        private final java.util.Map<String, Long> spaces = new java.util.HashMap<>();
        private final java.util.Map<String, Integer> overlays = new java.util.HashMap<>();
        private long windowStart, windowEnd, firstBank;
        /** The rule as the program keeps it; nil for the identity. */
        public final String json;

        private AddressMap(String json) {
            this.json = json;
            if (json == null) return;
            com.google.gson.JsonObject rule = com.google.gson.JsonParser.parseString(json).getAsJsonObject();
            if (rule.has("banks")) {
                com.google.gson.JsonObject banks = rule.getAsJsonObject("banks");
                windowStart = banks.get("window_start").getAsLong();
                windowEnd = banks.get("window_end").getAsLong();
                firstBank = banks.get("first_bank").getAsLong();
                for (java.util.Map.Entry<String, com.google.gson.JsonElement> each : banks.getAsJsonObject("overlays").entrySet()) {
                    overlays.put(each.getKey(), each.getValue().getAsInt());
                }
            }
            if (rule.has("spaces")) {
                for (java.util.Map.Entry<String, com.google.gson.JsonElement> each : rule.getAsJsonObject("spaces").entrySet()) {
                    spaces.put(each.getKey(), each.getValue().getAsLong());
                }
            }
        }

        public static AddressMap of(Program program) {
            String json = program.getOptions("ByteRipper").getString("addressMap", null);
            return json == null || json.isEmpty() ? IDENTITY : new AddressMap(json);
        }

        public boolean isIdentity() { return json == null; }

        /** Whether a 16-bit code address lies in the window that shows any bank; never in an image without banks. */
        public boolean inWindow(long offset) { return offset >= windowStart && offset < windowEnd; }

        public long linear(Address address) {
            if (json == null) return address.getOffset();
            String space = address.getAddressSpace().getName();
            Integer bank = overlays.get(space);
            if (bank != null) return firstBank + bank * (windowEnd - windowStart) + (address.getOffset() - windowStart);
            Long base = spaces.get(space);
            return base == null ? address.getOffset() : base + address.getOffset();
        }

        /** The program's address a linear number stands for; throws when none does. */
        public Address at(Program program, long linear) {
            ghidra.program.model.address.AddressFactory factory = program.getAddressFactory();
            if (json == null) return factory.getDefaultAddressSpace().getAddress(linear);
            String best = null;
            long bestBase = -1;
            for (java.util.Map.Entry<String, Long> each : spaces.entrySet()) {
                if (each.getValue() <= linear && each.getValue() > bestBase) {
                    best = each.getKey();
                    bestBase = each.getValue();
                }
            }
            if (best != null) {
                ghidra.program.model.address.AddressSpace space = factory.getAddressSpace(best);
                if (space != null && linear - bestBase <= space.getMaxAddress().getOffset()) {
                    return space.getAddress(linear - bestBase);
                }
            }
            if (!overlays.isEmpty() && linear >= firstBank) {
                long size = windowEnd - windowStart;
                int bank = (int) ((linear - firstBank) / size);
                for (java.util.Map.Entry<String, Integer> each : overlays.entrySet()) {
                    if (each.getValue() != bank) continue;
                    ghidra.program.model.address.AddressSpace space = factory.getAddressSpace(each.getKey());
                    if (space != null) return space.getAddress(windowStart + (linear - firstBank) % size);
                }
                throw new IllegalArgumentException(String.format("0x%X is past the image's banks", linear));
            }
            return factory.getDefaultAddressSpace().getAddress(linear);
        }
    }

    /** The map of the program this run, or the owner, works on. */
    public static AddressMap addressMap = AddressMap.IDENTITY;
    /**
     * The types the program took from the shared review archive, each with
     * its library there ("" for none named yet): a library's types, not the
     * module's (TOOL_CONTRACTS §16.1). Set by the owner before it exports;
     * empty for an export of its own.
     */
    public static java.util.Map<String, String> sharedTypes = java.util.Map.of();
    /** Of `sharedTypes`, those this module wrote the archive's version of (§16.1 L4). */
    public static java.util.Set<String> writtenTypes = java.util.Set.of();
    /** The module's own types withdrawn as a library's, with the type each is (§16.1 L3). */
    public static java.util.Map<String, String> inventedTypes = java.util.Map.of();

    /** An address's linear number: what `hex` writes. */
    public static long linear(Address address) {
        return addressMap.linear(address);
    }

    private static String hex(long value) {
        return String.format("0x%X", value);
    }

    // A UTF-16 code unit's low byte that reads as text: printable ASCII, a
    // tab or a line break.
    private static boolean isText(byte value) {
        int c = value & 0xFF;
        return (c >= 0x20 && c < 0x7F) || c == '\t' || c == '\n' || c == '\r';
    }

    private static String hexBytes(byte[] bytes) {
        StringBuilder builder = new StringBuilder();
        for (byte value : bytes) {
            if (builder.length() > 0) builder.append(' ');
            builder.append(String.format("%02X", value & 0xFF));
        }
        return builder.toString();
    }

    private static String quote(String value) {
        if (value == null) return "null";
        StringBuilder builder = new StringBuilder("\"");
        for (int i = 0; i < value.length(); i++) {
            char c = value.charAt(i);
            switch (c) {
                case '"': builder.append("\\\""); break;
                case '\\': builder.append("\\\\"); break;
                case '\n': builder.append("\\n"); break;
                case '\r': builder.append("\\r"); break;
                case '\t': builder.append("\\t"); break;
                case '\b': builder.append("\\b"); break;
                case '\f': builder.append("\\f"); break;
                default:
                    if (c < 0x20) builder.append(String.format("\\u%04x", (int) c));
                    else builder.append(c);
            }
        }
        return builder.append("\"").toString();
    }

    // The writes to I/O ports, followed back to the place that supplies the
    // value. A POST code is seldom `OUT 0x80, imm` where it is sent: the
    // constant is an argument of IoWrite8, of a PostCode(), of a vendor's
    // halt routine that writes it and spins, and the OUT itself reads two
    // parameters. So each OUT's port and value are read from the
    // decompiler's p-code as constants or as parameters of its function;
    // where one is a parameter, the function is a wrapper, and each call of
    // it is read the same way with the argument in that place — up to four
    // wrappers deep. A value passed by pointer (`IoWrite(Width, Port,
    // &Value)`) is the constant stored to that local before the call. What
    // stays a parameter or is computed is kept, as unresolved, so a list of
    // the module's codes says where it could not tell.
    static final class PortWrites {
        static final long POST_PORT = 0x80;
        static final int DEPTH = 4;
        static final int MOST = 16;
        /** The most conditions kept of one way; with more, which way a call takes is not decided. */
        static final int TESTS = 32;

        // What a varnode holds: a few constants, a parameter, what a
        // parameter points at, or something computed.
        static final class Value {
            final java.util.TreeSet<Long> constants = new java.util.TreeSet<>();
            int parameter = -1;
            /** What is added to the parameter, each way the code goes: an EC's command port is its data port plus 4. */
            final java.util.TreeSet<Long> plus = new java.util.TreeSet<>();
            int pointee = -1;
            boolean computed;
            /**
             * The ways a branch chooses between, each one value; null for one
             * value, and where they are more than are kept (`crowded`). The
             * fields above are all of them together.
             */
            List<Value> ways;
            boolean crowded;
            /** What holds where this way is taken, as far as the parameters say it. */
            List<Test> when = List.of();
            /** A way of a helper's branch that the call did not decide (P4). */
            boolean undecided;
            /** The calls that were given the address of the local it was read from: it holds if none writes there (P5). */
            final java.util.Set<Passed> past = new java.util.HashSet<>();

            Value past(java.util.Set<Passed> calls) {
                past.addAll(calls);
                if (ways != null) for (Value way : ways) way.past.addAll(calls);
                return this;
            }

            List<Value> each() { return ways == null ? List.of(this) : ways; }

            /** The same without the ways: one value, under no condition. */
            Value plain() { Value v = new Value(); v.merge(this); v.crowded = crowded; return v; }

            Value under(List<Test> tests) {
                if (tests.isEmpty()) return this;
                for (Value way : each()) {
                    // Each once: a value mixed with itself brings the same ones from both sides.
                    java.util.Set<Test> all = new java.util.LinkedHashSet<>(tests);
                    all.addAll(way.when);
                    if (all.size() > TESTS) { way.when = List.of(); way.crowded = true; }
                    else way.when = List.copyOf(all);
                }
                return this;
            }

            /** Each way by itself, still under its conditions. */
            Value map(java.util.function.UnaryOperator<Value> change) {
                List<Value> changed = new ArrayList<>();
                for (Value way : each()) {
                    Value v = change.apply(way);
                    v.when = way.when;
                    v.undecided = way.undecided;
                    v.crowded |= way.crowded;
                    v.past.addAll(way.past);
                    changed.add(v);
                }
                return join(changed);
            }

            /** The values as the ways of one; the values are not used again by themselves. */
            static Value join(List<Value> values) {
                List<Value> all = new ArrayList<>();
                for (Value value : values) all.addAll(value.each());
                if (all.size() == 1) return all.get(0);
                Value v = new Value();
                for (Value way : all) { v.merge(way); v.crowded |= way.crowded; }
                // Together more constants than are kept: not read, and no way says otherwise.
                boolean over = v.constants.isEmpty() && all.stream().anyMatch(way -> !way.constants.isEmpty());
                if (all.size() > MOST || over) v.crowded = true; else v.ways = all;
                return v;
            }

            /** A parameter as it came, nothing added. */
            boolean bare() { return parameter >= 0 && plus.size() == 1 && plus.first() == 0; }

            boolean open() { return parameter >= 0 || pointee >= 0; }

            static Value constant(long value) { Value v = new Value(); v.constants.add(value); return v; }
            static Value computed() { Value v = new Value(); v.computed = true; return v; }

            void merge(Value other) {
                past.addAll(other.past);
                constants.addAll(other.constants);
                if (other.parameter >= 0) {
                    if (parameter < 0) parameter = other.parameter;
                    // One is followed; the way through another is a way not read.
                    if (parameter == other.parameter) plus.addAll(other.plus);
                    else computed = true;
                }
                if (other.pointee >= 0) {
                    if (pointee < 0) pointee = other.pointee;
                    else if (pointee != other.pointee) computed = true;
                }
                computed |= other.computed;
                if (constants.size() > MOST) { constants.clear(); computed = true; }
                if (plus.size() > MOST) { parameter = -1; plus.clear(); computed = true; }
            }

            Value masked(int size) {
                return map(way -> {
                    Value v = new Value();
                    for (long c : way.constants) v.constants.add(mask(c, size));
                    v.parameter = way.parameter; v.plus.addAll(way.plus); v.pointee = way.pointee; v.computed = way.computed;
                    return v;
                });
            }
        }

        static long mask(long value, int size) { return size >= 8 ? value : value & (1L << (8 * size)) - 1; }

        static long signed(long value, int size) { return size >= 8 ? value : value << (64 - 8 * size) >> (64 - 8 * size); }

        /** What a branch asks of the parameters: `term` is true, or false. */
        record Test(Term term, boolean holds) {
            /** The same asked of a call's arguments; where they do not say it, still one and the same question of that call. */
            Test at(Call call) {
                Term passed = term.at(call);
                if (passed == null || passed.nodes() > 64) passed = new Term(Term.UNSAID, term.size, call.site.getOffset(), term, null);
                return new Test(passed, holds);
            }

            /** One question in one form, for `together`: `a != b` is not `a == b`, `a <= b` is not `b < a`. */
            static Test of(Term term, boolean holds) {
                return switch (term.op) {
                    case PcodeOp.INT_NOTEQUAL -> new Test(new Term(PcodeOp.INT_EQUAL, term.size, 0, term.a, term.b), !holds);
                    case PcodeOp.INT_LESSEQUAL -> new Test(new Term(PcodeOp.INT_LESS, term.size, 0, term.b, term.a), !holds);
                    case PcodeOp.INT_SLESSEQUAL -> new Test(new Term(PcodeOp.INT_SLESS, term.size, 0, term.b, term.a), !holds);
                    default -> new Test(term, holds);
                };
            }

            /** Whether one run can take both ways. */
            static boolean together(List<Test> one, List<Test> other) {
                for (Test a : one) for (Test b : other) if (a.holds != b.holds && a.term.equals(b.term)) return false;
                return true;
            }
        }

        /** An expression of constants and parameters alone, at its own widths. */
        record Term(int op, int size, long constant, Term a, Term b) {
            static final int CONSTANT = -1, PARAMETER = -2, UNSAID = -3;

            static Term of(Varnode varnode, int depth) {
                int size = varnode.getSize();
                if (size > 8) return null;
                if (varnode.isConstant()) return new Term(CONSTANT, size, mask(varnode.getOffset(), size), null, null);
                PcodeOp def = varnode.getDef();
                if (def == null) {
                    return varnode.getHigh() instanceof HighParam param && param.getSlot() >= 0
                        ? new Term(PARAMETER, size, param.getSlot(), null, null) : null;
                }
                if (depth > 6) return null;
                switch (def.getOpcode()) {
                    case PcodeOp.COPY: case PcodeOp.CAST:
                        return of(def.getInput(0), depth + 1);
                    case PcodeOp.INT_ZEXT: case PcodeOp.INT_SEXT: {
                        Term a = of(def.getInput(0), depth + 1);
                        return a == null ? null : new Term(def.getOpcode(), size, 0, a, null);
                    }
                    case PcodeOp.SUBPIECE: case PcodeOp.INT_ADD: case PcodeOp.INT_SUB: case PcodeOp.INT_AND:
                    case PcodeOp.INT_OR: case PcodeOp.INT_XOR:
                    case PcodeOp.INT_EQUAL: case PcodeOp.INT_NOTEQUAL: case PcodeOp.INT_LESS: case PcodeOp.INT_LESSEQUAL:
                    case PcodeOp.INT_SLESS: case PcodeOp.INT_SLESSEQUAL: {
                        Term a = of(def.getInput(0), depth + 1), b = of(def.getInput(1), depth + 1);
                        return a == null || b == null ? null : new Term(def.getOpcode(), size, 0, a, b);
                    }
                    default: return null;
                }
            }

            int nodes() { return 1 + (a == null ? 0 : a.nodes()) + (b == null ? 0 : b.nodes()); }

            Term at(Call call) {
                if (op == CONSTANT || op == UNSAID) return this;
                if (op == PARAMETER) {
                    Term passed = constant < call.terms.size() ? call.terms.get((int) constant) : null;
                    // The high part of a wider register is not passed for sure.
                    if (passed == null || passed.size < size) return null;
                    return passed.size == size ? passed
                        : new Term(PcodeOp.SUBPIECE, size, 0, passed, new Term(CONSTANT, 4, 0, null, null));
                }
                Term left = a.at(call), right = b == null ? null : b.at(call);
                return left == null || b != null && right == null ? null : new Term(op, size, 0, left, right);
            }

            /** Null while a parameter is in it. */
            Long value() {
                if (op == CONSTANT) return constant;
                if (op == PARAMETER || op == UNSAID) return null;
                Long left = a.value(), right = b == null ? Long.valueOf(0) : b.value();
                if (left == null || right == null) return null;
                long x = left, y = right;
                return switch (op) {
                    case PcodeOp.INT_ZEXT -> x;
                    case PcodeOp.INT_SEXT -> mask(signed(x, a.size), size);
                    case PcodeOp.SUBPIECE -> y >= 8 ? 0L : mask(x >>> (8 * y), size);
                    case PcodeOp.INT_ADD -> mask(x + y, size);
                    case PcodeOp.INT_SUB -> mask(x - y, size);
                    case PcodeOp.INT_AND -> x & y;
                    case PcodeOp.INT_OR -> x | y;
                    case PcodeOp.INT_XOR -> x ^ y;
                    case PcodeOp.INT_EQUAL -> x == y ? 1L : 0L;
                    case PcodeOp.INT_NOTEQUAL -> x != y ? 1L : 0L;
                    case PcodeOp.INT_LESS -> Long.compareUnsigned(x, y) < 0 ? 1L : 0L;
                    case PcodeOp.INT_LESSEQUAL -> Long.compareUnsigned(x, y) <= 0 ? 1L : 0L;
                    case PcodeOp.INT_SLESS -> signed(x, a.size) < signed(y, b.size) ? 1L : 0L;
                    case PcodeOp.INT_SLESSEQUAL -> signed(x, a.size) <= signed(y, b.size) ? 1L : 0L;
                    default -> null;
                };
            }
        }

        /** An address passed on: the callee, null where it is not known, and which of its parameters takes it. */
        record Passed(Address callee, int parameter) { }

        /** The parameters through which a function writes, or loses sight of the pointer. */
        private final java.util.Set<Passed> writing = new java.util.HashSet<>();
        /** What a function does with the pointer a parameter brings: the calls it passes it to. */
        private final Map<Passed, java.util.Set<Passed>> passing = new java.util.HashMap<>();
        private final Map<Passed, Boolean> written = new java.util.HashMap<>();

        /** Follows every parameter through the function's code (P5). */
        private void followParameters(Function function, HighFunction high) {
            Address entry = function.getEntryPoint();
            for (int slot = 0; slot < high.getLocalSymbolMap().getNumParams(); slot++) {
                passing.put(new Passed(entry, slot), new java.util.HashSet<>());
            }
            // A jump or call through a pointer shown with no arguments may still
            // hand on the registers the parameters came in.
            for (java.util.Iterator<PcodeOpAST> ops = high.getPcodeOps(); ops.hasNext();) {
                PcodeOpAST op = ops.next();
                if (op.getOpcode() == PcodeOp.CALL) {
                    // Nor is an argument the callee takes and the call does not show.
                    Function callee = program.getFunctionManager().getFunctionAt(op.getInput(0).getAddress());
                    for (int i = op.getNumInputs() - 1; callee != null && i < callee.getParameterCount(); i++) {
                        for (int slot = 0; slot < high.getLocalSymbolMap().getNumParams(); slot++) {
                            var storage = high.getLocalSymbolMap().getParamSymbol(slot).getStorage();
                            if (storage != null && storage.isRegisterStorage()
                                && storage.intersects(callee.getParameter(i).getVariableStorage())) {
                                passing.get(new Passed(entry, slot)).add(new Passed(entryOf(callee), i));
                            }
                        }
                    }
                    continue;
                }
                if (op.getOpcode() != PcodeOp.CALLIND || op.getNumInputs() > 1) continue;
                for (int slot = 0; slot < high.getLocalSymbolMap().getNumParams(); slot++) writing.add(new Passed(entry, slot));
            }
            for (java.util.Iterator<ghidra.program.model.pcode.VarnodeAST> all = high.locRange(); all.hasNext();) {
                Varnode start = all.next();
                if (start.getDef() != null || !(start.getHigh() instanceof HighParam param) || param.getSlot() < 0) continue;
                Passed own = new Passed(entry, param.getSlot());
                if (!passing.containsKey(own)) continue;
                java.util.Set<Varnode> seen = new java.util.HashSet<>(List.of(start));
                java.util.ArrayDeque<Varnode> queue = new java.util.ArrayDeque<>(seen);
                while (!queue.isEmpty() && !writing.contains(own)) {
                    Varnode pointer = queue.removeFirst();
                    // Kept in a local that others can reach: whoever is given that one may write through it.
                    if (pointer.getAddress().isStackAddress()
                        && exposed.computeIfAbsent(pointer.getAddress().getOffset(), this::isExposed)) {
                        writing.add(own);
                        break;
                    }
                    for (java.util.Iterator<PcodeOp> uses = pointer.getDescendants(); uses.hasNext();) {
                        PcodeOp use = uses.next();
                        switch (use.getOpcode()) {
                            case PcodeOp.LOAD: case PcodeOp.CBRANCH: case PcodeOp.BRANCHIND:
                            case PcodeOp.INT_EQUAL: case PcodeOp.INT_NOTEQUAL: case PcodeOp.INT_LESS: case PcodeOp.INT_LESSEQUAL:
                            case PcodeOp.INT_SLESS: case PcodeOp.INT_SLESSEQUAL:
                                break;
                            case PcodeOp.CALL: {
                                Function callee = program.getFunctionManager().getFunctionAt(use.getInput(0).getAddress());
                                for (int i = 1; i < use.getNumInputs(); i++) {
                                    if (use.getInput(i) == pointer) passing.get(own).add(new Passed(entryOf(callee), i - 1));
                                }
                                break;
                            }
                            case PcodeOp.CALLIND: {
                                // Called itself, it is no pointer to data.
                                for (int i = 1; i < use.getNumInputs(); i++) if (use.getInput(i) == pointer) writing.add(own);
                                break;
                            }
                            case PcodeOp.STORE: case PcodeOp.CALLOTHER: case PcodeOp.RETURN:
                                writing.add(own);
                                break;
                            default:
                                // Kept in a global, anyone may write through it later.
                                if (use.getOutput() == null || use.getOutput().getAddress().isMemoryAddress()) writing.add(own);
                                else if (seen.add(use.getOutput())) queue.addLast(use.getOutput());
                        }
                    }
                }
            }
        }

        private static Address entryOf(Function function) {
            if (function == null) return null;
            Function real = function.isThunk() ? function.getThunkedFunction(true) : function;
            return real == null || real.isExternal() ? null : real.getEntryPoint();
        }

        /** Whether a call may write through the address it is given: so, unless its code shows that it does not. */
        private boolean writes(Passed first) {
            Boolean known = written.get(first);
            if (known != null) return known;
            java.util.Set<Passed> seen = new java.util.HashSet<>(List.of(first));
            java.util.ArrayDeque<Passed> queue = new java.util.ArrayDeque<>(seen);
            boolean found = false;
            while (!queue.isEmpty() && !found) {
                Passed next = queue.removeFirst();
                java.util.Set<Passed> on = passing.get(next);
                found = on == null || writing.contains(next);
                if (!found) for (Passed each : on) if (seen.add(each)) queue.addLast(each);
            }
            written.put(first, found);
            return found;
        }

        /** What is known now that every function was read: a value a call may have written over is not. */
        private Value settled(Value value) {
            return value.map(way -> {
                for (Passed each : way.past) if (writes(each)) return Value.computed();
                Value v = way.plain();
                v.past.clear();
                return v;
            });
        }

        private HighFunction high;

        /** Whether the address of a local is kept in memory, and the locals that hold it. */
        private final Map<Held, Boolean> kept = new java.util.HashMap<>();
        private final Map<Held, java.util.Set<Long>> holders = new java.util.HashMap<>();
        private final Map<Long, Boolean> exposed = new java.util.HashMap<>();

        /** The calls at `site` that can reach the local at `offset` (P5): given its address, that of what
            it is part of, or that of a local that holds it; any call, once the address is kept in memory. */
        private java.util.Set<Passed> given(Address site, long offset) {
            java.util.Set<Passed> known = givenAt.get(new Place(site, offset));
            if (known != null) return known;
            java.util.Set<Passed> found = new java.util.HashSet<>();
            given(site, offset, false, found, new java.util.HashSet<>());
            givenAt.put(new Place(site, offset), found);
            return found;
        }

        private void given(Address site, long offset, boolean holds, java.util.Set<Passed> found, java.util.Set<Long> seen) {
            if (!seen.add(offset)) return;
            boolean called = false;
            for (java.util.Iterator<PcodeOpAST> ops = high.getPcodeOps(site); ops.hasNext();) {
                PcodeOpAST op = ops.next();
                if (op.getOpcode() != PcodeOp.CALL && op.getOpcode() != PcodeOp.CALLIND) continue;
                called = true;
                Function callee = op.getOpcode() == PcodeOp.CALLIND ? null
                    : program.getFunctionManager().getFunctionAt(op.getInput(0).getAddress());
                for (int i = 1; i < op.getNumInputs(); i++) {
                    if (pointsInto(op.getInput(i), offset, holds)) found.add(new Passed(entryOf(callee), i - 1));
                }
                // Shown with fewer arguments than it takes, it may be given it in one not shown.
                for (int i = op.getNumInputs() - 1; callee != null && i < callee.getParameterCount(); i++) {
                    found.add(new Passed(entryOf(callee), i));
                }
            }
            if (!called) return;
            if (kept.computeIfAbsent(new Held(offset, holds), this::isKept)) found.add(new Passed(null, 0));
            for (long at : holders.computeIfAbsent(new Held(offset, holds), this::holding)) {
                java.util.Set<Passed> reached = new java.util.HashSet<>();
                given(site, at, true, reached, seen);
                if (!reached.isEmpty()) found.add(new Passed(null, 0));
            }
        }

        /** The locals that hold the address of the one at `offset`, at any time. */
        private java.util.Set<Long> holding(Held local) {
            java.util.Set<Long> found = new java.util.TreeSet<>();
            places().locals.forEach((at, addresses) -> {
                if (at != local.offset() && anyOf(addresses, local.offset(), local.holds())) found.add(at);
            });
            return found;
        }

        /** Whether the address of the local at `offset` is passed to a call or kept in memory. */
        private boolean isExposed(long offset) {
            return anyOf(places().passed, offset, true) || isKept(new Held(offset, true))
                || !holding(new Held(offset, true)).isEmpty();
        }

        private boolean isKept(Held local) { return anyOf(places().stored, local.offset(), local.holds()); }

        private boolean anyOf(java.util.Collection<Reach> addresses, long offset, boolean holds) {
            for (Reach each : addresses) if (into(each, offset, holds)) return true;
            return false;
        }

        private record Held(long offset, boolean holds) { }

        private record Place(Address site, long offset) { }

        private record Step(Varnode at, long added, boolean exact) { }

        /** An address on the stack a value was made from: where, what was added since, and whether that is all of it. */
        private record Base(long by, long added, boolean exact) { }

        /** The addresses on the stack a value may be of; `any` where that cannot be told. */
        private record Reach(boolean any, java.util.Set<Base> bases) {
            boolean none() { return !any && bases.isEmpty(); }
        }

        /**
         * The function's values that may be an address on its stack, by what is
         * done with them. Each is followed once: asked again for every local, a
         * function of many locals took minutes.
         */
        private static final class Places {
            final java.util.Set<Reach> passed = new java.util.LinkedHashSet<>();
            final java.util.Set<Reach> stored = new java.util.LinkedHashSet<>();
            final Map<Long, java.util.Set<Reach>> locals = new java.util.TreeMap<>();
            /** Each local's first byte and the one after its last. */
            final List<long[]> spans = new ArrayList<>();
        }

        private Places places;
        private final Map<Varnode, Reach> followed = new java.util.HashMap<>();
        private final Map<Place, java.util.Set<Passed>> givenAt = new java.util.HashMap<>();

        private Places places() {
            if (places != null) return places;
            Places all = new Places();
            for (java.util.Iterator<ghidra.program.model.pcode.HighSymbol> symbols = high.getLocalSymbolMap().getSymbols(); symbols.hasNext();) {
                var storage = symbols.next().getStorage();
                if (storage == null || !storage.isStackStorage()) continue;
                all.spans.add(new long[] { storage.getStackOffset(), storage.getStackOffset() + storage.size() });
            }
            for (java.util.Iterator<PcodeOpAST> ops = high.getPcodeOps(); ops.hasNext();) {
                PcodeOpAST op = ops.next();
                Varnode out = op.getOutput();
                if (out != null && out.getAddress().isStackAddress()) {
                    Reach reach = reach(out);
                    if (!reach.none()) all.locals.computeIfAbsent(out.getAddress().getOffset(), key -> new java.util.LinkedHashSet<>()).add(reach);
                }
                Varnode value = null;
                switch (op.getOpcode()) {
                    case PcodeOp.CALL: case PcodeOp.CALLIND: case PcodeOp.CALLOTHER:
                        for (int i = 1; i < op.getNumInputs(); i++) {
                            Reach reach = reach(op.getInput(i));
                            if (!reach.none()) all.passed.add(reach);
                        }
                        break;
                    case PcodeOp.STORE: value = op.getInput(2); break;
                    case PcodeOp.COPY: case PcodeOp.CAST: if (out.getAddress().isMemoryAddress()) value = op.getInput(0); break;
                    default:
                }
                if (value != null && !reach(value).none()) all.stored.add(reach(value));
            }
            return places = all;
        }

        /** Whether an address may be of the local at `offset`. Where the local `holds` an address, one of a
            local below it counts too: a structure nobody has typed is shown as a local for each field. None
            spans the return address, at 0. */
        private boolean pointsInto(Varnode argument, long offset, boolean holds) {
            return into(reach(argument), offset, holds);
        }

        private boolean into(Reach reach, long offset, boolean holds) {
            if (reach.any()) return true;
            for (Base base : reach.bases()) {
                long by = base.by();
                if (holds && by <= offset && (by < 0) == (offset < 0) || within(by, offset)
                    || base.exact() && by + base.added() == offset) return true;
            }
            return false;
        }

        /** Every way the address was made is followed. */
        private Reach reach(Varnode argument) {
            Reach known = followed.get(argument);
            if (known == null) followed.put(argument, known = follow(argument));
            return known;
        }

        private Reach follow(Varnode argument) {
            Reach any = new Reach(true, java.util.Set.of());
            var stack = program.getCompilerSpec().getStackPointer();
            java.util.Set<Base> bases = new java.util.LinkedHashSet<>();
            java.util.Set<Varnode> seen = new java.util.HashSet<>();
            java.util.ArrayDeque<Step> queue = new java.util.ArrayDeque<>(List.of(new Step(argument, 0, true)));
            while (!queue.isEmpty()) {
                Step step = queue.removeFirst();
                if (!seen.add(step.at())) continue;
                // Too long a way to read: it may be.
                if (seen.size() > 200) return any;
                PcodeOp def = step.at().getDef();
                if (def == null) continue;
                Varnode first = def.getInput(0);
                switch (def.getOpcode()) {
                    case PcodeOp.PTRSUB: case PcodeOp.INT_ADD: {
                        Varnode second = def.getInput(1);
                        long by = second.isConstant() ? signed(second.getOffset(), second.getSize()) : 0;
                        if (stack != null && first.isRegister() && first.getDef() == null && first.getAddress().equals(stack.getAddress())) {
                            if (!second.isConstant()) return any;
                            bases.add(new Base(by, step.added(), step.exact()));
                            break;
                        }
                        queue.add(new Step(first, step.added() + by, step.exact() && second.isConstant()));
                        if (!second.isConstant()) queue.add(new Step(second, step.added(), false));
                        break;
                    }
                    case PcodeOp.PTRADD: case PcodeOp.INT_SUB: case PcodeOp.INT_AND: case PcodeOp.SUBPIECE:
                        queue.add(new Step(first, step.added(), false));
                        break;
                    case PcodeOp.COPY: case PcodeOp.CAST: case PcodeOp.INT_ZEXT: case PcodeOp.INT_SEXT: case PcodeOp.INDIRECT:
                        queue.add(new Step(first, step.added(), step.exact()));
                        break;
                    case PcodeOp.MULTIEQUAL: case PcodeOp.PIECE: case PcodeOp.INT_OR:
                        for (Varnode way : def.getInputs()) queue.add(new Step(way, step.added(), step.exact()));
                        break;
                    default:
                }
            }
            return new Reach(false, bases);
        }

        /** Whether the local at `offset` is the one `base` is an address in. */
        private boolean within(long base, long offset) {
            if (base == offset) return true;
            for (long[] span : places().spans) {
                if (span[0] <= base && base < span[1]) return span[0] <= offset && offset < span[1];
            }
            return false;
        }

        // A call of a function with a known entry: each argument, and what
        // it points at when it is the address of a local.
        static final class Call {
            Address site;
            Address target;
            List<Value> arguments = new ArrayList<>();
            List<Value> pointees = new ArrayList<>();
            /** Each argument as an expression, for a branch of the callee; null where it is none. */
            List<Term> terms = new ArrayList<>();
        }

        static final class Sink {
            Address site;
            Address function;
            Value port;
            Value value;
            int width;
            List<Address> via = new ArrayList<>();
        }

        static final class Write {
            Address site;
            Long port;
            Long value;
            int width;
            String unresolved;
            /** A helper's branch chose it, and the call does not say which way (P4). */
            boolean undecided;
            List<Address> via;
        }

        private final Program program;
        private final List<Sink> sinks = new ArrayList<>();
        // One function's varnodes, each read once: a loop joins its values in
        // MULTIEQUALs, and read again at every join the walk is exponential
        // (a 2.7 KB function never finished). A varnode met again while it
        // is still being read is the loop itself: computed. A budget per
        // function bounds what is left.
        private final Map<Varnode, Value> memo = new java.util.HashMap<>();
        private final java.util.Set<Varnode> reading = new java.util.HashSet<>();
        private int budget;
        static final int BUDGET = 200_000;
        private final Map<Address, List<Call>> callsTo = new java.util.HashMap<>();

        PortWrites(Program program) { this.program = program; }

        void collect(Function function, DecompileResults results) {
            HighFunction high = results.getHighFunction();
            this.high = high;
            kept.clear();
            holders.clear();
            exposed.clear();
            places = null;
            followed.clear();
            givenAt.clear();
            followParameters(function, high);
            markup = results.getCCodeMarkup();
            printed = null;
            memo.clear();
            testsInto.clear();
            reading.clear();
            budget = BUDGET;
            java.util.Iterator<PcodeOpAST> ops = high.getPcodeOps();
            while (ops.hasNext()) {
                PcodeOpAST op = ops.next();
                if (op.getOpcode() == PcodeOp.CALLOTHER && op.getNumInputs() >= 3
                        && "out".equals(program.getLanguage().getUserDefinedOpName((int) op.getInput(0).getOffset()))) {
                    Sink sink = new Sink();
                    sink.site = op.getSeqnum().getTarget();
                    sink.function = function.getEntryPoint();
                    sink.port = value(op.getInput(1), 0);
                    sink.value = value(op.getInput(2), 0);
                    sink.width = op.getInput(2).getSize();
                    sinks.add(sink);
                } else if (op.getOpcode() == PcodeOp.CALL && op.getInput(0).isAddress()) {
                    Call call = new Call();
                    call.site = op.getSeqnum().getTarget();
                    call.target = op.getInput(0).getAddress();
                    for (int i = 1; i < op.getNumInputs(); i++) {
                        call.arguments.add(value(op.getInput(i), 0));
                        call.pointees.add(pointee(op.getInput(i), high, call.site));
                        call.terms.add(Term.of(op.getInput(i), 0));
                    }
                    callsTo.computeIfAbsent(call.target, key -> new ArrayList<>()).add(call);
                }
            }
        }

        private ghidra.app.decompiler.ClangNode markup;
        /** How each comparison is printed; made when a branch first asks. */
        private Map<PcodeOp, String> printed;

        /**
         * What holds on the way into `block` by its edge `slot`: the branches
         * passed on it, back to the first place two ways meet.
         */
        private List<Test> tests(ghidra.program.model.pcode.PcodeBlockBasic block, int slot) {
            // Each value that meets at the block asks the same.
            return testsInto.computeIfAbsent(new Edge(block, slot), edge -> testsOn(block, slot));
        }

        private record Edge(ghidra.program.model.pcode.PcodeBlockBasic block, int slot) { }
        private final Map<Edge, List<Test>> testsInto = new java.util.HashMap<>();

        private List<Test> testsOn(ghidra.program.model.pcode.PcodeBlockBasic block, int slot) {
            List<Test> found = new ArrayList<>();
            if (slot >= block.getInSize()) return found;
            ghidra.program.model.pcode.PcodeBlock to = block, from = block.getIn(slot);
            for (int step = 0; step < 8 && from != null; step++) {
                if (from.getOutSize() == 2 && from.getOut(0) != from.getOut(1)
                        && from instanceof ghidra.program.model.pcode.PcodeBlockBasic basic) {
                    PcodeOp last = null;
                    for (java.util.Iterator<PcodeOp> ops = basic.getIterator(); ops.hasNext();) last = ops.next();
                    Test test = last != null && last.getOpcode() == PcodeOp.CBRANCH ? test(last, from.getOut(1) == to) : null;
                    if (test != null) found.add(test);
                }
                if (from == block || from.getInSize() != 1) break;
                to = from;
                from = from.getIn(0);
            }
            return found;
        }

        /**
         * The comparison a branch goes by, true on its second way out. The
         * decompiler may have turned the branch round and keeps that to itself:
         * only the comparison as it prints it, `>=` for a `<`, tells.
         */
        private Test test(PcodeOp branch, boolean second) {
            PcodeOp compare = branch.getInput(1).getDef();
            if (compare == null) return null;
            String as, turned;
            switch (compare.getOpcode()) {
                case PcodeOp.INT_EQUAL: as = "=="; turned = "!="; break;
                case PcodeOp.INT_NOTEQUAL: as = "!="; turned = "=="; break;
                case PcodeOp.INT_LESS: case PcodeOp.INT_SLESS: as = "<"; turned = ">="; break;
                case PcodeOp.INT_LESSEQUAL: case PcodeOp.INT_SLESSEQUAL: as = "<="; turned = ">"; break;
                default: return null;
            }
            if (printed == null) {
                printed = new java.util.HashMap<>();
                if (markup != null) print(markup);
            }
            String text = printed.get(compare);
            if (!as.equals(text) && !turned.equals(text)) return null;
            Term term = Term.of(branch.getInput(1), 0);
            return term == null ? null : Test.of(term, second == as.equals(text));
        }

        private void print(ghidra.app.decompiler.ClangNode node) {
            if (node instanceof ghidra.app.decompiler.ClangOpToken token && token.getPcodeOp() != null) {
                String text = token.getText().trim();
                // Printed twice and not alike: neither says how the branch goes.
                // So is one held in a variable, by the `=` before it: there the
                // turn is in the `!` of the branch, not in the comparison.
                printed.merge(token.getPcodeOp(), text, (a, b) -> a.equals(b) ? a : "");
            }
            for (int i = 0; i < node.numChildren(); i++) print(node.Child(i));
        }

        private Value value(Varnode varnode, int depth) {
            Value known = memo.get(varnode);
            if (known != null) return known;
            if (reading.contains(varnode) || --budget < 0) return Value.computed();
            reading.add(varnode);
            Value found = read(varnode, depth);
            reading.remove(varnode);
            memo.put(varnode, found);
            return found;
        }

        private Value read(Varnode varnode, int depth) {
            int size = varnode.getSize();
            if (varnode.isConstant()) return Value.constant(varnode.getOffset()).masked(size);
            if (varnode.getHigh() instanceof HighParam param && varnode.getDef() == null) {
                Value v = new Value(); v.parameter = param.getSlot(); v.plus.add(0L); return v;
            }
            PcodeOp def = varnode.getDef();
            if (def == null || depth > 12) return Value.computed();
            switch (def.getOpcode()) {
                case PcodeOp.COPY: case PcodeOp.CAST: case PcodeOp.INT_ZEXT:
                    return value(def.getInput(0), depth + 1).masked(size);
                case PcodeOp.INDIRECT: {
                    Value before = value(def.getInput(0), depth + 1).masked(size);
                    return varnode.getAddress().isStackAddress()
                        ? before.past(given(def.getSeqnum().getTarget(), varnode.getAddress().getOffset())) : before;
                }
                case PcodeOp.INT_SEXT: {
                    int from = def.getInput(0).getSize();
                    return value(def.getInput(0), depth + 1).map(inner -> {
                        Value v = new Value();
                        for (long c : inner.constants) v.constants.add(signed(c, from));
                        v.parameter = inner.parameter; v.plus.addAll(inner.plus); v.pointee = inner.pointee; v.computed = inner.computed;
                        return v;
                    }).masked(size);
                }
                case PcodeOp.SUBPIECE: {
                    long shift = def.getInput(1).getOffset() * 8;
                    return value(def.getInput(0), depth + 1).map(inner -> {
                        if (shift != 0 && inner.open()) return Value.computed();
                        Value v = new Value();
                        for (long c : inner.constants) v.constants.add(c >>> shift);
                        v.parameter = inner.parameter; v.plus.addAll(inner.plus); v.pointee = inner.pointee; v.computed = inner.computed;
                        return v;
                    }).masked(size);
                }
                case PcodeOp.MULTIEQUAL: {
                    var block = def.getParent();
                    List<Value> ways = new ArrayList<>();
                    for (int i = 0; i < def.getNumInputs(); i++) {
                        // A copy: the value read once stands in other ways too.
                        Value way = value(def.getInput(i), depth + 1).masked(size);
                        ways.add(block == null ? way : way.under(tests(block, i)));
                    }
                    return Value.join(ways);
                }
                case PcodeOp.LOAD: {
                    return value(def.getInput(1), depth + 1).map(pointer -> {
                        Value v = new Value();
                        if (pointer.bare() && pointer.constants.isEmpty() && !pointer.computed) v.pointee = pointer.parameter;
                        else v.computed = true;
                        return v;
                    });
                }
                case PcodeOp.INT_OR: case PcodeOp.INT_AND: case PcodeOp.INT_XOR: case PcodeOp.INT_ADD:
                case PcodeOp.INT_LEFT: case PcodeOp.INT_RIGHT: case PcodeOp.INT_SUB: {
                    Value first = value(def.getInput(0), depth + 1);
                    Value second = value(def.getInput(1), depth + 1);
                    int op = def.getOpcode();
                    // The decompiler writes a parameter plus -1 as a subtraction: read as the sum it is.
                    if (op == PcodeOp.INT_SUB) {
                        op = PcodeOp.INT_ADD;
                        second = second.map(taken -> {
                            Value v = new Value();
                            v.computed = taken.computed || taken.open();
                            for (long c : taken.constants) v.constants.add(-c);
                            return v;
                        });
                    }
                    if (first.each().size() * second.each().size() > MOST) {
                        Value v = combined(op, first, second).masked(size);
                        v.crowded = true;
                        return v;
                    }
                    List<Value> ways = new ArrayList<>();
                    for (Value left : first.each()) for (Value right : second.each()) {
                        budget -= left.when.size() * right.when.size() + left.when.size() + right.when.size();
                        if (budget < 0) return Value.computed();
                        if (!Test.together(left.when, right.when)) continue;
                        Value made = combined(op, left, right).masked(size);
                        made.crowded |= left.crowded || right.crowded;
                        ways.add(made.under(left.when).under(right.when));
                    }
                    return ways.isEmpty() ? Value.computed() : Value.join(ways);
                }
                default:
                    return Value.computed();
            }
        }

        private static Value combined(int op, Value left, Value right) {
            return joined(op, left, right).past(left.past).past(right.past);
        }

        private static Value joined(int op, Value left, Value right) {
                    if (op == PcodeOp.INT_ADD) {
                        Value base = left.parameter >= 0 ? left : right, added = base == left ? right : left;
                        if (base.parameter >= 0 && base.pointee < 0 && !base.computed && base.constants.isEmpty()
                                && !added.open() && !added.computed && added.constants.size() == 1) {
                            Value v = new Value();
                            v.parameter = base.parameter;
                            for (long p : base.plus) v.plus.add(p + added.constants.first());
                            return v;
                        }
                    }
                    if (left.open() || right.open() || left.computed || right.computed
                            || left.constants.size() * right.constants.size() > MOST) return Value.computed();
                    Value v = new Value();
                    for (long a : left.constants) for (long b : right.constants) {
                        v.constants.add(switch (op) {
                            case PcodeOp.INT_OR -> a | b;
                            case PcodeOp.INT_AND -> a & b;
                            case PcodeOp.INT_XOR -> a ^ b;
                            case PcodeOp.INT_ADD -> a + b;
                            case PcodeOp.INT_LEFT -> a << b;
                            default -> a >>> b;
                        });
                    }
                    return v;
        }

        // What an argument points at when it is the address of a local of
        // the caller (`&local_8`): what it holds when the call is made, which
        // the decompiler keeps as the state the call may change; where it has
        // none or several, everything the function stores there.
        private Value pointee(Varnode argument, HighFunction high, Address site) {
            PcodeOp def = argument.getDef();
            while (def != null && (def.getOpcode() == PcodeOp.COPY || def.getOpcode() == PcodeOp.CAST)) {
                def = def.getInput(0).getDef();
            }
            if (def == null || def.getOpcode() != PcodeOp.PTRSUB || !def.getInput(1).isConstant()) {
                return value(argument, 0).map(passed -> {
                    Value v = new Value();
                    if (passed.bare() && !passed.computed && passed.constants.isEmpty()) v.pointee = passed.parameter;
                    else v.computed = true;
                    return v;
                });
            }
            int bits = argument.getSize() * 8;
            long offset = (def.getInput(1).getOffset() << (64 - bits)) >> (64 - bits);
            Varnode held = null;
            int states = 0;
            for (java.util.Iterator<PcodeOpAST> ops = high.getPcodeOps(site); ops.hasNext();) {
                PcodeOpAST op = ops.next();
                if (op.getOpcode() != PcodeOp.INDIRECT || !isLocal(op.getOutput(), offset)) continue;
                held = op.getInput(0);
                states++;
            }
            if (states == 1) return value(held, 0).masked(held.getSize());
            Value v = new Value();
            boolean found = false;
            java.util.Iterator<PcodeOpAST> ops = high.getPcodeOps();
            while (ops.hasNext()) {
                PcodeOpAST op = ops.next();
                Varnode out = op.getOutput();
                if (!isLocal(out, offset)) continue;
                if (op.getOpcode() == PcodeOp.INDIRECT) {
                    Address by = op.getSeqnum().getTarget();
                    if (!by.equals(site)) v.past(given(by, offset));
                    continue;
                }
                Value stored;
                if (op.getOpcode() == PcodeOp.MULTIEQUAL) {
                    // A store may be left only as one way of the join.
                    List<Value> joined = new ArrayList<>();
                    for (Varnode in : op.getInputs()) if (!isLocal(in, offset)) joined.add(value(in, 0).masked(in.getSize()));
                    if (joined.isEmpty()) continue;
                    stored = Value.join(joined);
                } else stored = value(out, 0);
                // Which store a call of this function reaches is not decided.
                v.crowded |= found || stored.ways != null || stored.crowded;
                found = true;
                v.merge(stored);
            }
            if (!found) v.computed = true;
            return v;
        }

        private static boolean isLocal(Varnode varnode, long offset) {
            return varnode != null && varnode.getAddress().isStackAddress() && varnode.getAddress().getOffset() == offset;
        }

        // A parameter (or what it points at) of a wrapper, as a call of it
        // passes it. A way the call's constants rule out is left (P4); of
        // several that stay, each says that its branch was not decided.
        private static Value substitute(Value value, Call call) {
            List<Value> left = new ArrayList<>();
            boolean crowded = false;
            for (Value way : value.each()) {
                List<Test> open = new ArrayList<>();
                boolean out = false;
                for (Test test : way.when) {
                    Test asked = test.at(call);
                    Long holds = asked.term.value();
                    if (holds == null) open.add(asked);
                    else if ((holds != 0) != asked.holds) out = true;
                }
                if (out) continue;
                // The caller's own branch may ask the same and go the other way.
                List<Value> possible = new ArrayList<>();
                for (Value each : passed(way, call).under(open).each()) if (Test.together(each.when, each.when)) possible.add(each);
                if (possible.isEmpty()) continue;
                left.add(Value.join(possible));
                crowded |= way.crowded;
            }
            // No way is left where the call never reaches the write: kept as
            // not read, the safe side.
            if (left.isEmpty()) return Value.computed();
            Value v = Value.join(left);
            boolean undecided = left.size() > 1 || crowded;
            for (Value way : v.each()) way.undecided = undecided;
            return v;
        }

        /** One way's value with the call's arguments in place of the parameters. */
        private static Value passed(Value value, Call call) {
            List<Value> parts = new ArrayList<>();
            if (!value.constants.isEmpty() || value.computed || !value.open()) {
                Value own = new Value();
                own.constants.addAll(value.constants);
                own.computed = value.computed;
                parts.add(own);
            }
            if (value.parameter >= 0) {
                if (value.parameter >= call.arguments.size()) parts.add(Value.computed());
                else parts.add(call.arguments.get(value.parameter).map(given -> {
                    Value moved = new Value();
                    for (long p : value.plus) {
                        for (long c : given.constants) moved.constants.add(c + p);
                        for (long q : given.plus) moved.plus.add(p + q);
                    }
                    moved.parameter = given.parameter;
                    // What a parameter points at, plus something, is followed no further.
                    if (value.bare()) moved.pointee = given.pointee;
                    moved.computed = given.computed || !value.bare() && given.pointee >= 0;
                    return moved;
                }));
            }
            if (value.pointee >= 0) {
                if (value.pointee >= call.pointees.size()) parts.add(Value.computed());
                // What a local holds, or the caller's own pointer parameter passed along.
                else parts.add(call.pointees.get(value.pointee).map(Value::plain));
            }
            return Value.join(parts);
        }

        /** Whether a way gives `found`; null is what was not read. */
        private static boolean gives(Value way, Long found) {
            return found == null ? way.open() || way.computed || way.constants.isEmpty() : way.constants.contains(found);
        }

        /** Whether one run can write this value to this port: one branch may choose both. */
        private static boolean together(Value ports, Long port, Value values, Long value) {
            for (Value one : ports.each()) for (Value other : values.each()) {
                if (gives(one, port) && gives(other, value) && Test.together(one.when, other.when)) return true;
            }
            return false;
        }

        /** Whether only a way of a helper's branch that the call did not decide gives `found` (null: not read), one of `rows`. */
        private static boolean undecided(Value value, Long found, int rows) {
            if (rows < 2) return false;
            boolean any = false;
            for (Value way : value.each()) {
                if (!gives(way, found)) continue;
                if (!way.undecided) return false;
                any = true;
            }
            return any;
        }

        List<Write> resolve() {
            for (Sink sink : sinks) { sink.port = settled(sink.port); sink.value = settled(sink.value); }
            for (List<Call> calls : callsTo.values()) for (Call call : calls) {
                call.arguments.replaceAll(this::settled);
                call.pointees.replaceAll(this::settled);
            }
            List<Sink> done = new ArrayList<>();
            java.util.ArrayDeque<Sink> queue = new java.util.ArrayDeque<>(sinks);
            while (!queue.isEmpty()) {
                Sink sink = queue.removeFirst();
                List<Call> calls = callsTo.getOrDefault(sink.function, List.of());
                boolean open = sink.port.open() || sink.value.open();
                // A port known not to be POST's is not followed further
                // than the value needs; a wrapper with no known caller, or
                // past the depth, stays as it is.
                if (!open || calls.isEmpty() || sink.via.size() >= DEPTH) { done.add(sink); continue; }
                boolean followed = false;
                for (Call call : calls) {
                    Function caller = program.getFunctionManager().getFunctionContaining(call.site);
                    if (caller == null || sink.via.contains(caller.getEntryPoint()) || caller.getEntryPoint().equals(sink.function)) continue;
                    Sink next = new Sink();
                    next.site = call.site;
                    next.function = caller.getEntryPoint();
                    next.port = substitute(sink.port, call).masked(2);
                    next.value = substitute(sink.value, call).masked(sink.width);
                    next.width = sink.width;
                    next.via.add(sink.function);
                    next.via.addAll(sink.via);
                    queue.addLast(next);
                    followed = true;
                }
                if (!followed) done.add(sink);
            }
            List<Write> writes = new ArrayList<>();
            for (Sink sink : done) {
                List<Long> portValues = new ArrayList<>(sink.port.constants);
                if (portValues.isEmpty() || sink.port.open() || sink.port.computed) portValues.add(null);
                List<Long> values = new ArrayList<>(sink.value.constants);
                if (values.isEmpty() || sink.value.open() || sink.value.computed) values.add(null);
                for (Long port : portValues) {
                    for (Long value : values) {
                        if (!together(sink.port, port, sink.value, value)) continue;
                        Write write = new Write();
                        write.site = sink.site;
                        write.port = port;
                        write.value = value;
                        write.width = sink.width;
                        write.via = sink.via;
                        write.undecided = undecided(sink.port, port, portValues.size()) || undecided(sink.value, value, values.size());
                        if (port == null) write.unresolved = sink.port.open() ? "port-parameter" : "port-computed";
                        else if (value == null) write.unresolved = sink.value.open() ? "value-parameter" : "value-computed";
                        writes.add(write);
                    }
                }
            }
            // One OUT reached through a width switch (IoWrite of 1, 2 or 4
            // bytes) is one write: the widest is kept.
            Map<String, Write> unique = new java.util.LinkedHashMap<>();
            for (Write write : writes) {
                String key = write.site + "/" + write.port + "/" + write.value + "/" + write.via;
                Write kept = unique.get(key);
                if (kept != null) write.undecided = kept.undecided &= write.undecided;
                if (kept == null || kept.width < write.width) unique.put(key, write);
            }
            writes = new ArrayList<>(unique.values());
            writes.sort((a, b) -> {
                int bySite = a.site.compareTo(b.site);
                if (bySite != 0) return bySite;
                int byPort = Long.compare(a.port == null ? -1 : a.port, b.port == null ? -1 : b.port);
                if (byPort != 0) return byPort;
                return Long.compare(a.value == null ? -1 : a.value, b.value == null ? -1 : b.value);
            });
            return writes;
        }
    }
}
