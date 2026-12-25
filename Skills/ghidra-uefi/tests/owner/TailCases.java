import com.google.gson.JsonObject;

import ghidra.program.model.data.DataType;
import ghidra.program.model.data.FunctionDefinitionDataType;
import ghidra.program.model.data.PointerDataType;
import ghidra.program.model.data.StructureDataType;
import ghidra.program.model.data.TypedefDataType;
import ghidra.program.model.data.UnsignedLongLongDataType;
import ghidra.program.model.data.VoidDataType;
import ghidra.program.model.listing.Function;
import ghidra.program.model.listing.LocalVariableImpl;
import ghidra.program.model.listing.ParameterImpl;
import ghidra.program.model.listing.ReturnParameterImpl;
import ghidra.program.model.symbol.SourceType;

/**
 * The decompiler's copies of a short return tail (tail-split-2,
 * `language-patch/README.md`) in a program made in memory.
 */
final class TailCases {
    private TailCases() {}

    /** PciHostBridge's GetNextRootBridge at 0x14F8, with `RootBridge` typed at the tail as an earlier review left it, or not. */
    private static Function next(Bench b, boolean typed) throws Exception {
        String code = "4883C1E8488B01483BC174304C8B024D85C0741E4C3B4010488B007410483BC175ED48B80200000000000080C3"
            + "483BC1740A488B401048890233C0C348B80E00000000000080C3";
        Function function = make(b, 0x14F8, code);
        b.write("/v1/redecode", given -> {
            DataType slot = new TypedefDataType("SUBMIT", new PointerDataType(new FunctionDefinitionDataType("SUBMIT_FN"), 8));
            StructureDataType protocol = new StructureDataType("PROTO", 0);
            for (int each = 0; each < 8; each++) protocol.add(slot, 8, "Slot" + each, null);
            function.updateFunction(null, new ReturnParameterImpl(UnsignedLongLongDataType.dataType, b.program),
                Function.FunctionUpdateType.DYNAMIC_STORAGE_ALL_PARAMS, true, SourceType.USER_DEFINED,
                new ParameterImpl("This", new PointerDataType(protocol, 8), b.program),
                new ParameterImpl("Handle", new PointerDataType(HANDLE, 8), b.program));
            if (typed) {
                function.addLocalVariable(new LocalVariableImpl("RootBridge", 0x152A - 0x14F8, new PointerDataType(bridge(), 8),
                    b.program.getRegister("RAX"), b.program), SourceType.USER_DEFINED);
            }
            return new JsonObject();
        }, new JsonObject());
        return function;
    }

    private static final DataType HANDLE = new TypedefDataType("HANDLE", new PointerDataType(VoidDataType.dataType, 8));

    private static StructureDataType bridge() {
        StructureDataType bridge = new StructureDataType("BRIDGE", 0);
        bridge.add(new PointerDataType(bridge, 8), 8, "Next", null);
        bridge.add(new PointerDataType(bridge, 8), 8, "Back", null);
        bridge.add(HANDLE, 8, "Handle", null);
        return bridge;
    }

    private static Function make(Bench b, long entry, String code) throws Exception {
        int[] bytes = new int[code.length() / 2];
        for (int each = 0; each < bytes.length; each++) bytes[each] = Integer.parseInt(code.substring(each * 2, each * 2 + 2), 16);
        WriterCases.poke(b, entry, bytes);
        b.owner("/v1/create/function", "createFunction", WriterCases.body("{'address': '0x" + Long.toHexString(entry) + "', 'name': 'Next" + Long.toHexString(entry) + "'}"));
        return b.program.getFunctionManager().getFunctionAt(WriterCases.at(b, entry));
    }

    /** `gFirst` at 0x1600 and `gSecond` at 0x1608, pointers to BRIDGE in memory the program writes. */
    private static void globals(Bench b) throws Exception {
        b.write("/v1/redecode", given -> {
            b.program.getMemory().getBlock(WriterCases.at(b, 0x1600)).setWrite(true);
            for (int each = 0; each < 2; each++) {
                b.program.getListing().createData(WriterCases.at(b, 0x1600 + 8 * each), new PointerDataType(bridge(), 8));
                b.program.getSymbolTable().createLabel(WriterCases.at(b, 0x1600 + 8 * each), each == 0 ? "gFirst" : "gSecond",
                    SourceType.USER_DEFINED);
            }
            return new JsonObject();
        }, new JsonObject());
    }

    /** The code at 0x1500 as `f(uchar Kind, uchar Other, BRIDGE **Slot)`. */
    private static Function slot(Bench b, String code) throws Exception {
        Function there = b.program.getFunctionManager().getFunctionAt(WriterCases.at(b, 0x1500));
        long entry = there == null ? 0x1500 : 0x1580;
        Function function = make(b, entry, code);
        b.write("/v1/redecode", given -> {
            DataType kind = ghidra.program.model.data.UnsignedCharDataType.dataType;
            function.updateFunction(null, new ReturnParameterImpl(UnsignedLongLongDataType.dataType, b.program),
                Function.FunctionUpdateType.DYNAMIC_STORAGE_ALL_PARAMS, true, SourceType.USER_DEFINED,
                new ParameterImpl("Kind", kind, b.program), new ParameterImpl("Other", kind, b.program),
                new ParameterImpl("Slot", new PointerDataType(new PointerDataType(bridge(), 8), 8), b.program));
            return new JsonObject();
        }, new JsonObject());
        return function;
    }

    private static String printed(Bench b, Function function) throws Exception {
        var result = b.owner.decompile(function);
        Bench.check(result.getDecompiledFunction() != null, "no C: " + result.getErrorMessage());
        return result.getDecompiledFunction().getC();
    }

    static Bench x64() throws Exception {
        Bench bench = new Bench("x86:LE:64:default", 0x1000, new byte[0x1000], null);
        // PciHostBridge's GetNextRootBridge (issue 38a67869): a list walked from This - 0x18, and at 0x152A
        // the tail `mov rax,[rax+10h]; mov [rdx],rax; xor eax,eax; ret` that two branches reach.
        bench.test("a field read in a return tail through a local typed there keeps the function's C", b -> {
            Bench.has(printed(b, next(b, true)), "*Handle = RootBridge->Handle;");
        });
        bench.test("the same return tail is copied into its branches where no local is typed at it", b -> {
            Bench.hasNot(printed(b, next(b, false)), "goto ");
        });
        // cl picks the case; case 3 is a return tail dl == 9 reaches too: its copy is made after the types are known.
        bench.test("a switch case's copied return tail keeps the field it writes through a global pointer", b -> {
            globals(b);
            // T: mov rax,[gFirst]; mov qword [rax+10h],7; xor eax,eax; ret
            String c = printed(b, make(b, 0x1500, "80FA09742C" + "80F9037427" + "80F9017410" + "80F9027411" + "80F9047412"
                + "B805000000C3" + "B801000000C3" + "B802000000C3" + "B804000000C3" + "488B05C8000000" + "48C7401007000000" + "31C0C3"));
            Bench.has(c, "switch(");
            Bench.has(c, "gFirst->Handle = ");
            Bench.hasNot(c, "goto ");
        });
        bench.test("a switch case's copied return tail keeps the field it writes through a joined pointer", b -> {
            globals(b);
            // rax = gFirst, or gSecond where dl == 9; T: mov qword [rax+10h],7; xor eax,eax; ret
            String c = printed(b, make(b, 0x1500, "488B05F9000000" + "80FA097509" + "488B05F5000000" + "EB2C" + "80F9037427" + "80F9017410"
                + "80F9027411" + "80F9047412" + "B805000000C3" + "B801000000C3" + "B802000000C3" + "B804000000C3"
                + "48C7401007000000" + "31C0C3"));
            Bench.has(c, "switch(");
            Bench.has(c, "->Handle = ");
        });
        // The pointer is loaded inside the tail: nothing outside the copy holds its type.
        bench.test("a switch case's copied return tail keeps the field of a pointer it loads itself", b -> {
            // T: mov rax,[r8]; mov qword [rax+10h],7; xor eax,eax; ret
            String tail = "498B00" + "48C7401007000000" + "31C0C3";
            String c = printed(b, slot(b, "80FA09742C" + "80F9037427" + "80F9017410" + "80F9027411" + "80F9047412"
                + "B805000000C3" + "B801000000C3" + "B802000000C3" + "B804000000C3" + tail));
            Bench.has(c, "switch(");
            Bench.check(c.split("\\(\\*Slot\\)->Handle = ", -1).length == 3, c);
            Bench.hasNot(c, "goto ");
            // Two compares make no switch: the tail stays one, so the copy above is the switch's.
            c = printed(b, slot(b, "80FA097416" + "80F9037411" + "80F9017406" + "B805000000C3" + "B801000000C3" + tail));
            Bench.check(c.split("Handle = ", -1).length == 2, c);
        });
        return bench;
    }
}
