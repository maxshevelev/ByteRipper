import com.google.gson.JsonObject;
import ghidra.app.cmd.disassemble.DisassembleCommand;
import ghidra.app.cmd.function.CreateFunctionCmd;
import ghidra.program.model.address.Address;
import ghidra.util.task.TaskMonitor;

import java.util.List;

/**
 * What every other writer owes (`Design/TOOL_CONTRACTS.md` §18): the call
 * writes and reads back, the same call again is `unchanged`, and each refusal
 * has its class and leaves the program as it was.
 */
final class WriterCases {
    private WriterCases() { }

    private record Call(String path, String method, String first, String shows, String[][] refusals) { }

    private static final Call[] CALLS = {
        new Call("/v1/rename/function", "renameFunction", "{'address': '0x1000', 'name': 'First', 'reason': 'why'}", "First", new String[][] {
            {"invalid", "{'address': '0x1000', 'name': '*Bad'}"}, {"not_found", "{'address': '0x1F00', 'name': 'None'}"},
            {"refused", "{'address': '0x1000', 'name': 'Second'}"}, {"invalid", "{'address': '0x1000', 'stub': 'maybe'}"}}),
        new Call("/v1/rename/function", "renameFunction", "{'address': '0x1000', 'stub': 'stub'}", "stub", new String[][] {}),
        new Call("/v1/rename/label", "renameLabel", "{'address': '0x1003', 'name': 'Exit'}", "Exit", new String[][] {
            {"refused", "{'address': '0x1000', 'name': 'L'}"}, {"not_found", "{'address': '0x1800', 'name': 'L'}"},
            {"not_found", "{'address': '0x1003', 'name': ''}"}, {"refused", "{'address': '0x1003', 'name': 'Second'}"},
            {"invalid", "{'address': '0x1003', 'name': 'a b'}"}, {"invalid", "{'address': '0x1003'}"}}),
        new Call("/v1/set/comment", "setComment", "{'address': '0x1003', 'kind': 'eol', 'text': 'A step.'}", "A step.", new String[][] {
            {"invalid", "{'address': '0x1003', 'kind': 'side', 'text': 'x'}"}, {"not_found", "{'address': '0x1001', 'text': 'x'}"}}),
        new Call("/v1/set/data", "setData", "{'address': '0x1900', 'type': 'int', 'name': 'gCount'}", "gCount", new String[][] {
            {"invalid", "{'address': '0x90000', 'type': 'int'}"}, {"refused", "{'address': '0x1000', 'name': 'gX'}"},
            {"not_found", "{'address': '0x1904', 'name': ''}"}}),
        new Call("/v1/set/flow", "setFlow", "{'address': '0x1023', 'override': 'call_return'}", "call_return", new String[][] {
            {"not_found", "{'address': '0x1800', 'override': 'none'}"}, {"invalid", "{'address': '0x1000', 'override': 'call_return'}"},
            {"invalid", "{'address': '0x1023', 'override': 'jump'}"}}),
        new Call("/v1/set/group", "setGroup", "{'name': 'Start', 'functions': ['0x1000'], 'description': 'It begins.'}", "It begins.", new String[][] {
            {"invalid", "{'name': 'Empty'}"}, {"invalid", "{'name': 'G', 'functions': ['0x1800']}"},
            {"not_found", "{'name': 'G', 'delete': true}"}, {"invalid", "{'name': 'G', 'members': []}"}}),
        new Call("/v1/set/description", "setDescription", "{'section': 'Purpose', 'text': 'What it is for.'}", "Purpose", new String[][] {
            {"invalid", "{'section': 'Purpose', 'text': ''}"}, {"not_found", "{'section': 'None', 'delete': true}"},
            {"invalid", "{'section': '### Deep', 'text': 'x'}"}}),
        new Call("/v1/set/interfaces", "setInterfaces", "{'installs': []}", "installs", new String[][] {
            {"invalid", "{}"}, {"invalid", "{'imports': []}"}, {"invalid", "{'installs': 3}"}}),
        new Call("/v1/set/record", "setRecord", record("'upsert': [{'id': 'a', 'what': 'x', 'confidence': 'established'}]"), "review continues", new String[][] {
            {"invalid", record("'status': 'done'")}, {"invalid", record("'status': 'none'")}, {"invalid", record("'status': 'complete'")},
            {"invalid", record("'rows': [], 'upsert': []")}, {"invalid", record("'delete': [{'id': 'z'}]")}}),
        new Call("/v1/set/equate", "setEquate", "{'address': '0x1010', 'name': 'PORT_A', 'enum': 'PORTS', 'comment': 'The port.'}", "PORT_A", new String[][] {
            {"not_found", "{'address': '0x1011', 'name': 'X'}"}, {"invalid", "{'address': '0x1010', 'name': 'a b'}"},
            {"refused", "{'address': '0x1010', 'name': 'X', 'value': '0x77'}"}}),
        new Call("/v1/function/extend", "extendFunction", null, null, new String[][] {
            {"not_found", "{'function': '0x1800', 'end': '0x1900'}"}, {"invalid", "{'function': '0x1000', 'end': '0x1000'}"},
            {"refused", "{'function': '0x1000', 'end': '0x1018'}"}}),
        new Call("/v1/merge/functions", "mergeFunctions", null, null, new String[][] {
            {"invalid", "{'into': '0x1000', 'from': '0x1000'}"}, {"not_found", "{'into': '0x1000', 'from': '0x1800'}"}}),
        new Call("/v1/create/function", "createFunction", "{'address': '0x1000'}", "0x1000", new String[][] {
            {"refused", "{'address': '0x1003'}"}, {"refused", "{'address': '0x1800'}"}}),
        new Call("/v1/delete/function", "deleteFunction", null, null, new String[][] {{"not_found", "{'address': '0x1900'}"}}),
        new Call("/v1/set/code-mode", "setCodeMode", null, null, new String[][] {
            {"invalid", "{'start': '0x1000', 'end': '0x1000', 'bits': 16}"}, {"invalid", "{'start': '0x1000', 'end': '0x1004', 'bits': 8}"},
            {"refused", "{'start': '0x1800', 'end': '0x1804', 'bits': 16}"}}),
        new Call("/v1/redecode", "redecode", null, null, new String[][] {
            {"invalid", "{'start': '0x1004', 'end': '0x1000'}"}, {"refused", "{'start': '0x1800', 'end': '0x1804'}"}}),
    };

    /** The case's program has no file to be saved in, so its save fails: the process must not end (§2.2, W1). */
    static void anEndWaitsForTheSave(Bench bench) throws Exception {
        bench.owner("/v1/set/comment", "setComment", body("{'address': '0x1003', 'kind': 'eol', 'text': 'Not on the disk.'}"));
        Bench.check(bench.program.isChanged(), "there is nothing to save");
        Bench.same(bench.failure("save_failed", it -> it.call("saveBeforeEnd")).status, 503);
        bench.set("lastRequest", 0L);
        bench.call("endIdle", 1L);
        Bench.same(bench.get("ending"), false);
    }

    private static String record(String fields) {
        return "{'record': 'r', 'schema': {'key': ['id'], 'columns': [{'id': 'id', 'kind': 'text', 'required': true},"
            + " {'id': 'what', 'kind': 'text'}]}, " + fields + "}";
    }

    static JsonObject body(String text) { return Bench.object(text.replace('\'', '"')); }

    /**
     * A switch as an EC compiler lays it, `push25` between the bound check and
     * the table (§18 W8): three cases at 0x1028, 0x1030, 0x1038, the default at 0x1050.
     */
    static Bench nds32() throws Exception {
        byte[] bytes = new byte[0x1000];
        put(bytes, 0x00, 0x46, 0x00, 0x00, 0x80, 0x00, 0x10, 0x09, 0x1B); // sethi a0,0x80; lbi a1,[a0+0x91b]
        put(bytes, 0x08, 0xE6, 0x23, 0x4E, 0xF2, 0x00, 0x23);             // slti45 a1,3; beqz ta,0x1050
        put(bytes, 0x0E, 0xFC, 0x20, 0x80, 0xC0, 0x44, 0xF0, 0x10, 0x20); // push25 s2,0; mov55 a2,a0; movi ta,0x1020
        put(bytes, 0x16, 0x38, 0x17, 0x85, 0x01, 0x40, 0xF0, 0xBC, 0x00, 0xDD, 0x0F); // lh a1,[ta+(a1<<1)]; add ta,a1,ta; jr5 ta
        put(bytes, 0x20, 0x08, 0, 0x10, 0, 0x18, 0, 0, 0);                // the table
        for (int each = 0; each < 3; each++) put(bytes, 0x28 + each * 8, 0x84, each + 1, 0xFC, 0xA0); // movi55 a0,n; pop25 s2,0
        put(bytes, 0x50, 0x84, 0x00, 0xDD, 0x9E);                         // movi55 a0,0; ret5 lp
        Bench bench = new Bench("NDS32:LE:32:default", 0x1000, bytes, null);
        JsonObject make = body("{'address': '0x1000', 'name': 'Dispatch'}");
        bench.test("W8 a function made takes the cases of a switch behind push25 into its body", b -> {
            String answer = b.owner("/v1/create/function", "createFunction", make).toString();
            Bench.has(answer, "\"switches\":[{\"at\":\"0x101E\",\"function\":\"0x1000\",\"targets\":3,\"instructions_before\":12,\"instructions\":18");
            whole(b);
            Bench.has(b.owner.decompile(b.program.getFunctionManager().getFunctionAt(at(b, 0x1000)))
                .getDecompiledFunction().getC(), "switch");
            Bench.hasNot(b.owner("/v1/create/function", "createFunction", make).toString(), "switches");
        });
        bench.test("W8 a case in another function leaves the switch as it was and says where; asked again, it joins", b -> {
            b.owner("/v1/create/function", "createFunction", body("{'address': '0x1030', 'name': 'Other'}"));
            b.owner("/v1/create/function", "createFunction", body("{'address': '0x1038', 'name': 'Third'}"));
            JsonObject answer = b.owner("/v1/create/function", "createFunction", make);
            Bench.hasNot(answer.toString(), "\"switches\"");
            Bench.has(answer.get("switches_not_recovered").toString(), "0x1030 is in Other at 0x1030; 0x1038 is in Third at 0x1038");
            Bench.check(b.program.getListing().getInstructionAt(at(b, 0x1028)) == null, "a case was decoded");
            b.owner("/v1/delete/function", "deleteFunction", body("{'address': '0x1030'}"));
            b.owner("/v1/delete/function", "deleteFunction", body("{'address': '0x1038'}"));
            Bench.has(b.owner("/v1/create/function", "createFunction", make).toString(), "\"targets\":3");
            whole(b);
        });
        bench.test("W8 a jump the analysis gave one case of its table gets the rest, and a case held elsewhere is told", b -> {
            b.write("/v1/redecode", given -> {
                b.program.getReferenceManager().addMemoryReference(at(b, 0x101E), at(b, 0x1028),
                    ghidra.program.model.symbol.RefType.COMPUTED_JUMP, ghidra.program.model.symbol.SourceType.ANALYSIS, -1);
                return new JsonObject();
            }, new JsonObject());
            b.owner("/v1/create/function", "createFunction", body("{'address': '0x1030', 'name': 'Other'}"));
            Bench.has(b.owner("/v1/create/function", "createFunction", make).get("switches_not_recovered").toString(),
                      "0x1030 is in Other at 0x1030");
            b.owner("/v1/delete/function", "deleteFunction", body("{'address': '0x1030'}"));
            Bench.has(b.owner("/v1/create/function", "createFunction", make).toString(), "\"targets\":3,\"targets_before\":1");
            whole(b);
        });
        bench.test("W8 a jump that refers to every case while one is not in the body is told, then joined; a target of its own stays", b -> {
            b.write("/v1/redecode", given -> {
                for (long each : new long[] { 0x1028, 0x1030, 0x1038, 0x1050 }) {
                    b.program.getReferenceManager().addMemoryReference(at(b, 0x101E), at(b, each),
                        ghidra.program.model.symbol.RefType.COMPUTED_JUMP, ghidra.program.model.symbol.SourceType.ANALYSIS, -1);
                }
                return new JsonObject();
            }, new JsonObject());
            b.owner("/v1/create/function", "createFunction", body("{'address': '0x1030', 'name': 'Other'}"));
            Bench.has(b.owner("/v1/create/function", "createFunction", make).get("switches_not_recovered").toString(),
                      "0x1030 is in Other at 0x1030");
            b.owner("/v1/delete/function", "deleteFunction", body("{'address': '0x1030'}"));
            Bench.has(b.owner("/v1/create/function", "createFunction", make).toString(),
                      "\"targets\":3,\"targets_before\":3,\"targets_outside\":[\"0x1050\"]");
            whole(b);
            Bench.hasNot(b.owner("/v1/create/function", "createFunction", make).toString(), "switches");
        });
        bench.test("W8 the default is no case of the table: in another function it stops nothing, and that one keeps its code", b -> {
            b.owner("/v1/create/function", "createFunction", body("{'address': '0x1050', 'name': 'Shared'}"));
            Bench.has(b.owner("/v1/create/function", "createFunction", make).toString(), "\"targets\":3");
            Bench.same(b.program.getFunctionManager().getFunctionAt(at(b, 0x1050)).getBody().getNumAddresses(), 4L);
        });
        bench.test("W8 a case that flows into another function takes none of its code, and the body keeps a merged part", b -> {
            // The last case jumps into the middle of Beside: j8 0x1062 at 0x1038.
            poke(b, 0x1038, 0xD5, 0x15);
            poke(b, 0x1060, 0x84, 0, 0x84, 1, 0xDD, 0x9E);
            poke(b, 0x1070, 0x84, 0, 0xDD, 0x9E);
            b.owner("/v1/create/function", "createFunction", body("{'address': '0x1060', 'name': 'Beside'}"));
            b.owner("/v1/create/function", "createFunction", body("{'address': '0x1030', 'name': 'Other'}"));
            b.owner("/v1/create/function", "createFunction", body("{'address': '0x1070', 'name': 'Part'}"));
            b.owner("/v1/create/function", "createFunction", make);
            b.owner("/v1/merge/functions", "mergeFunctions", body("{'into': '0x1000', 'from': '0x1070'}"));
            b.owner("/v1/delete/function", "deleteFunction", body("{'address': '0x1030'}"));
            Bench.has(b.owner("/v1/create/function", "createFunction", make).toString(), "\"reviewed\":true");
            var functions = b.program.getFunctionManager();
            Bench.same(functions.getFunctionAt(at(b, 0x1060)).getBody().getNumAddresses(), 6L);
            Bench.check(functions.getFunctionAt(at(b, 0x1000)).getBody().contains(at(b, 0x1070)), "the merged part went");
        });
        bench.test("W8 a case that does not decode, or lies in what another decodes, leaves nothing half done", b -> {
            // The second target inside the four-byte instruction the first begins.
            poke(b, 0x1020, 0x20, 0, 0x22, 0);
            poke(b, 0x1040, 0x46, 0, 0, 0x80);
            JsonObject answer = b.owner("/v1/create/function", "createFunction", make);
            Bench.hasNot(answer.toString(), "\"switches\"");
            Bench.has(answer.toString(), "no instruction decodes at 0x1042");
            for (long each : new long[] { 0x1038, 0x1040 }) {
                Bench.check(b.program.getListing().getInstructionAt(at(b, each)) == null, "left decoded: " + each);
            }
        });
        bench.test("W8 a flow override on the jump is told, and the table typed as data stops nothing", b -> {
            b.owner("/v1/create/function", "createFunction", body("{'address': '0x1030', 'name': 'Other'}"));
            b.owner("/v1/create/function", "createFunction", make);
            b.owner("/v1/delete/function", "deleteFunction", body("{'address': '0x1030'}"));
            b.owner("/v1/set/data", "setData", body("{'address': '0x1020', 'type': 'short[3]', 'name': 'CaseOffsets'}"));
            b.owner("/v1/set/flow", "setFlow", body("{'address': '0x101E', 'override': 'call_return'}"));
            Bench.has(b.owner("/v1/create/function", "createFunction", make).toString(), "a flow override is set on it: CALL_RETURN");
            b.owner("/v1/set/flow", "setFlow", body("{'address': '0x101E', 'override': 'none'}"));
            Bench.has(b.owner("/v1/create/function", "createFunction", make).toString(), "\"targets\":3");
        });
        bench.test("W8 a register a case writes is a reference from it, also when the cases came by a redecode", b -> {
            // The first case: sethi a0,0xf01; sbi a0,[a0+0x609]; pop25.
            poke(b, 0x1020, 0x40, 0);
            poke(b, 0x1060, 0x46, 0, 0x0F, 0x01, 0x10, 0, 0x06, 0x09, 0xFC, 0xA0);
            b.owner("/v1/create/function", "createFunction", make);
            b.owner("/v1/redecode", "redecode", body("{'start': '0x1060', 'end': '0x106A', 'reason': 'x'}"));
            b.owner("/v1/redecode", "redecode", body("{'start': '0x1000', 'end': '0x1020', 'reason': 'x'}"));
            boolean written = false;
            for (var each : b.program.getReferenceManager().getReferencesFrom(at(b, 0x1064))) {
                written |= each.getToAddress().equals(at(b, 0xF01609)) && each.getReferenceType().isWrite();
            }
            Bench.check(written, "no write of 0xF01609 from 0x1064");
        });
        bench.test("W8 code decoded again keeps the cases of its switch", b -> {
            b.owner("/v1/create/function", "createFunction", make);
            JsonObject answer = b.owner("/v1/redecode", "redecode", body("{'start': '0x1000', 'end': '0x1020', 'reason': 'x'}"));
            Bench.has(answer.toString(), "\"targets\":3");
            whole(b);
        });
        bench.test("W9 a case the reapply joins to its switch gets its references through gp in the same call", b -> {
            GpCases.ram(b);
            poke(b, 0x1028, 0x3E, 0x08, 0x01, 0x00, 0xB4, 0x20, 0xFC, 0xA0); // addi.gp a0,0x100; lwi450 a1,[a0]; pop25
            b.write("/v1/redecode", given -> {
                b.program.getMemory().createUninitializedBlock("flash", at(b, 0x100000), 0x1000, false);
                return new JsonObject();
            }, new JsonObject());
            // The switch left open: one of its cases was another function's.
            b.owner("/v1/create/function", "createFunction", body("{'address': '0x1030', 'name': 'Other'}"));
            Bench.hasNot(b.owner("/v1/create/function", "createFunction", make).toString(), "\"switches\"");
            b.owner("/v1/delete/function", "deleteFunction", body("{'address': '0x1030'}"));
            JsonObject reapply = body("{'extent': 4096, 'refs_past_extent': [], 'layout': {'vectors': [], 'startup': {'globalPointer': 524288, 'resetEntry': 7936}}}");
            JsonObject answer = b.owner("/v1/ec/reapply", "ecReapply", reapply);
            Bench.has(answer.toString(), "\"targets\":3");
            Bench.check(references(b, 0x1028).equals("[0x80100 DATA ANALYSIS]"), references(b, 0x1028));
            Bench.check(references(b, 0x102C).equals("[0x80100 READ ANALYSIS]"), references(b, 0x102C) + " " + answer);
            Bench.has(b.owner("/v1/ec/reapply", "ecReapply", reapply).toString(), "\"gp_references\":[]");
        });
        bench.test("W9 a gp-relative access refers to gp plus its displacement; a review's reference and any other stay", b -> {
            gpCode(b);
            JsonObject answer = globalPointer(b);
            Bench.has(answer.toString(), "\"gp_references\":[{\"from\":\"0x1060\",\"was\":\"0x1104\",\"address\":\"0x81104\",\"function\":\"0x1060\",\"reviewed\":true,\"was_name\":\"NamedByMistake\"},"
                + "{\"from\":\"0x1064\",\"was\":\"0x1108\",\"address\":\"0x81108\",\"function\":\"0x1060\",\"reviewed\":true},"
                + "{\"from\":\"0x1068\",\"address\":\"0x81104\",\"function\":\"0x1060\",\"reviewed\":true,\"added\":true},"
                + "{\"from\":\"0x106C\",\"was\":\"0x110C\",\"address\":\"0x8110C\",\"function\":\"0x1060\",\"reviewed\":true}]");
            Bench.has(answer.get("gp_references_kept").toString(), "{\"from\":\"0x1068\",\"was\":\"0x1104\",\"address\":\"0x81104\",\"function\":\"0x1060\",\"reviewed\":true,\"was_name\":\"NamedByMistake\",\"why\":");
            Bench.check(references(b, 0x1060).equals("[0x1200 DATA ANALYSIS, 0x81104 READ ANALYSIS]"), "the load: " + references(b, 0x1060));
            Bench.check(references(b, 0x1064).equals("[0x81108 WRITE ANALYSIS]"), "the store: " + references(b, 0x1064));
            Bench.check(references(b, 0x1068).equals("[0x1104 DATA USER_DEFINED, 0x81104 WRITE ANALYSIS]"), "the review's: " + references(b, 0x1068));
            Bench.check(references(b, 0x106C).equals("[0x8110C PARAM ANALYSIS]"), "the address computed: " + references(b, 0x106C));
            Bench.check(references(b, 0x1070).equals("[0x1110 DATA ANALYSIS]"), "gp's own step: " + references(b, 0x1070));
            Bench.has(globalPointer(b).toString(), "\"gp_references\":[]");
        });
        bench.test("W9 a load whose right reference is there already keeps that one alone", b -> {
            gpCode(b);
            refer(b, 0x1060, 0x81104, ghidra.program.model.symbol.RefType.READ, ghidra.program.model.symbol.SourceType.USER_DEFINED);
            globalPointer(b);
            Bench.check(references(b, 0x1060).equals("[0x1200 DATA ANALYSIS, 0x81104 READ USER_DEFINED]"), references(b, 0x1060));
        });
        bench.test("W9 where code past the reset code writes gp no reference moves", b -> {
            gpCode(b);
            poke(b, 0x1080, 0x47, 0xD0, 0x00, 0x80, 0xDD, 0x9E); // sethi gp,0x80; ret5 lp
            b.owner("/v1/create/function", "createFunction", body("{'address': '0x1080', 'name': 'SetsGp'}"));
            JsonObject answer = globalPointer(b);
            Bench.has(answer.toString(), "code past the reset code writes gp");
            Bench.check(!answer.has("gp_references"), "moved: " + answer);
            Bench.check(references(b, 0x1064).equals("[0x1108 DATA ANALYSIS]"), references(b, 0x1064));
        });
        return bench;
    }

    /** W9: lwi.gp a0,[+0x1104]; sbi.gp a0,[+0x1108]; swi.gp a0,[+0x1104]; addi.gp a0,0x110C; addi.gp gp,0x1110; ret5 lp,
     *  analysed before gp was known. */
    private static void gpCode(Bench b) throws Exception {
        GpCases.ram(b);
        poke(b, 0x1060, 0x3C, 0x0C, 0x04, 0x41, 0x3E, 0x00, 0x11, 0x08, 0x3C, 0x0E, 0x04, 0x41,
            0x3E, 0x08, 0x11, 0x0C, 0x3F, 0xD8, 0x11, 0x10, 0xDD, 0x9E);
        b.owner("/v1/create/function", "createFunction", body("{'address': '0x1060', 'name': 'UsesGp'}"));
        b.write("/v1/redecode", given -> {
            for (long from : new long[] { 0x1060, 0x1064, 0x1068, 0x106C, 0x1070 }) {
                for (var each : b.program.getReferenceManager().getReferencesFrom(at(b, from))) b.program.getReferenceManager().delete(each);
            }
            return new JsonObject();
        }, new JsonObject());
        var data = ghidra.program.model.symbol.RefType.DATA;
        refer(b, 0x1060, 0x1104, data, ghidra.program.model.symbol.SourceType.ANALYSIS);
        refer(b, 0x1060, 0x1200, data, ghidra.program.model.symbol.SourceType.ANALYSIS);
        refer(b, 0x1064, 0x1108, data, ghidra.program.model.symbol.SourceType.ANALYSIS);
        refer(b, 0x1068, 0x1104, data, ghidra.program.model.symbol.SourceType.USER_DEFINED);
        refer(b, 0x106C, 0x110C, ghidra.program.model.symbol.RefType.PARAM, ghidra.program.model.symbol.SourceType.ANALYSIS);
        refer(b, 0x1070, 0x1110, data, ghidra.program.model.symbol.SourceType.ANALYSIS);
        b.write("/v1/redecode", given -> {
            b.program.getSymbolTable().createLabel(at(b, 0x1104), "NamedByMistake", ghidra.program.model.symbol.SourceType.USER_DEFINED);
            return new JsonObject();
        }, new JsonObject());
    }

    static void refer(Bench b, long from, long to, ghidra.program.model.symbol.RefType type,
                              ghidra.program.model.symbol.SourceType source) throws Exception {
        b.write("/v1/redecode", given -> {
            b.program.getReferenceManager().addMemoryReference(at(b, from), at(b, to), type, source, 1);
            return new JsonObject();
        }, new JsonObject());
    }

    /** The step of `ghidra_ec_reapply` that sets gp: 0x80000, given by reset code this program does not hold. */
    private static JsonObject globalPointer(Bench b) throws Exception { return globalPointer(b, 0x1070); }

    private static JsonObject globalPointer(Bench b, long reset) throws Exception {
        return b.write("/v1/ec/reapply", given -> ApplyItEc.globalPointer(b.program,
            body("{'startup': {'globalPointer': 524288, 'resetEntry': " + reset + "}}")), new JsonObject());
    }

    static String references(Bench b, long from) {
        java.util.TreeSet<String> all = new java.util.TreeSet<>();
        for (var each : b.program.getReferenceManager().getReferencesFrom(at(b, from))) {
            all.add(String.format("0x%X %s %s", each.getToAddress().getOffset(), each.getReferenceType(), each.getSource()));
        }
        return all.toString();
    }

    /** Other code at `offset`, for one case: undone with it. */
    private static String printed(Bench b, long entry) throws Exception {
        return b.owner.decompile(b.program.getFunctionManager().getFunctionAt(at(b, entry))).getDecompiledFunction().getC();
    }

    private static String gaps(Bench b, long entry) throws Exception {
        var function = b.program.getFunctionManager().getFunctionAt(at(b, entry));
        return ExportCode.assess(function, b.owner.decompile(function), ExportCode.stepComments(function)).gaps.toString();
    }

    static void poke(Bench b, long offset, int... values) throws Exception {
        byte[] bytes = new byte[values.length];
        for (int i = 0; i < values.length; i++) bytes[i] = (byte) values[i];
        int transaction = b.program.startTransaction("other code");
        b.program.getMemory().setBytes(at(b, offset), bytes);
        b.program.endTransaction(transaction, true);
    }

    private static void whole(Bench b) {
        var held = b.program.getFunctionManager().getFunctionAt(at(b, 0x1000)).getBody();
        for (long each : new long[] { 0x1028, 0x1030, 0x1038, 0x1050 }) {
            Bench.check(held.contains(at(b, each)), "0x" + Long.toHexString(each) + " is outside the body " + held);
        }
    }

    static Bench x64() throws Exception {
        byte[] bytes = new byte[0x1000];
        put(bytes, 0x00, 0x31, 0xC0, 0x90, 0xC3);                         // First: xor eax,eax; nop; ret
        put(bytes, 0x10, 0xB8, 0xF8, 0x0C, 0, 0, 0xC3);                   // Second: mov eax,0xcf8; ret
        put(bytes, 0x20, 0x31, 0xC9, 0x90, 0xEB, 0xEB);                   // Third: xor ecx,ecx; nop; jmp Second
        put(bytes, 0x40, 0x4C, 0x8D, 0x05, 0xB9, 0xFF, 0xFF, 0xFF, 0x41, 0xB8, 0x10, 0x10, 0, 0, 0xC3); // Gives: lea r8,[First]; mov r8d,0x1010; ret
        // Counts: xor eax,eax; L: inc eax; cmp eax,ecx; jl L; ret
        put(bytes, 0xE00, 0x31, 0xC0, 0xFF, 0xC0, 0x39, 0xC8, 0x7C, 0xFA, 0xC3);
        // Slot: sub rsp,28h; mov [rsp+20h],ecx; lea rcx,[rsp+20h]; call First; mov eax,[rsp+20h]; add rsp,28h; ret
        put(bytes, 0xE20, 0x48, 0x83, 0xEC, 0x28, 0x89, 0x4C, 0x24, 0x20, 0x48, 0x8D, 0x4C, 0x24, 0x20,
            0xE8, 0xCE, 0xF1, 0xFF, 0xFF, 0x8B, 0x44, 0x24, 0x20, 0x48, 0x83, 0xC4, 0x28, 0xC3);
        // Slots: sub rsp,28h; mov [rsp+20h],ecx; mov [rsp+24h],edx; First(&[rsp+20h]); First(&[rsp+24h]); add rsp,28h; ret
        put(bytes, 0xE60, 0x48, 0x83, 0xEC, 0x28, 0x89, 0x4C, 0x24, 0x20, 0x89, 0x54, 0x24, 0x24, 0x48, 0x8D, 0x4C, 0x24, 0x20,
            0xE8, 0x8A, 0xF1, 0xFF, 0xFF, 0x48, 0x8D, 0x4C, 0x24, 0x24, 0xE8, 0x80, 0xF1, 0xFF, 0xFF, 0x48, 0x83, 0xC4, 0x28, 0xC3);
        Bench bench = new Bench("x86:LE:64:default", 0x1000, bytes, null);
        int transaction = bench.program.startTransaction("functions");
        for (long entry : new long[] {0x1000, 0x1010, 0x1020, 0x1040, 0x1E00, 0x1E20, 0x1E60}) {
            var decode = new DisassembleCommand(at(bench, entry), null, true);
            var make = new CreateFunctionCmd(at(bench, entry));
            Bench.check(decode.applyTo(bench.program, TaskMonitor.DUMMY) && make.applyTo(bench.program, TaskMonitor.DUMMY)
                && bench.program.getFunctionManager().getFunctionAt(at(bench, entry)) != null,
                bench.program.getListing().getCodeUnitAt(at(bench, entry)) + " in " + java.util.List.of(bench.program.getMemory().getBlocks()) + " "
                + Long.toHexString(entry) + ": " + decode.getStatusMsg() + " / " + make.getStatusMsg());
        }
        bench.program.endTransaction(transaction, true);
        bench.owner("/v1/rename/function", "renameFunction", body("{'address': '0x1010', 'name': 'Second'}"));
        bench.owner("/v1/set/data", "setData", body("{'address': '0x1800', 'type': 'int', 'name': 'gHeld'}"));
        bench.program.clearUndo();

        bench.test("an end waits for the save", WriterCases::anEndWaitsForTheSave);
        for (Call call : CALLS) {
            if (call.first() != null) bench.test(call.path() + " writes, then is unchanged: " + call.shows(), b -> {
                long before = b.writes();
                JsonObject first = b.owner(call.path(), call.method(), body(call.first()));
                Bench.has(first.toString(), call.shows());
                if (!call.method().equals("createFunction")) {
                    Bench.check(!first.has("unchanged") || !first.get("unchanged").getAsBoolean(), first);
                    Bench.same(b.writes(), before + 1);
                }
                long written = b.writes();
                JsonObject again = b.owner(call.path(), call.method(), body(call.first()));
                Bench.check(again.has("unchanged") && again.get("unchanged").getAsBoolean(), again);
                Bench.same(b.writes(), written);
            });
            for (String[] refusal : call.refusals()) {
                bench.test(call.path() + " " + refusal[0] + " " + refusal[1].replaceAll("'schema': \\{.*?\\]\\}, ", ""), b -> {
                    long number = b.program.getModificationNumber();
                    b.refused(refusal[0], x -> x.owner(call.path(), call.method(), body(refusal[1])));
                    Bench.check(!b.program.canUndo() || b.program.getModificationNumber() >= number, "undo");
                });
            }
        }
        // §14.4 V9: a transfer that found no name at the place changes none.
        for (String entry : new String[] {"0x1E20", "0x1E00"}) {
            bench.test("V9 a transfer never changes the name a review gave, in " + entry, b -> {
                Variables variables = (Variables) b.get("variables");
                Bench.Write write = variables::write;
                JsonObject local = null;
                for (var each : ((JsonObject) b.call("function", entry, java.util.Map.of())).getAsJsonArray("locals")) {
                    if (local == null) local = each.getAsJsonObject();
                }
                Bench.check(local != null, "no local in " + entry);
                JsonObject item = body("{'function': '" + entry + "', 'name': 'Reviewed'}");
                for (String key : new String[] {"storage", "first_use"}) {
                    if (local.has(key) && !local.get(key).isJsonNull()) item.add(key, local.get(key));
                }
                JsonObject sent = item.deepCopy();
                sent.addProperty("only_unnamed", true);
                b.write("/v1/rename/variable", write, sent);
                JsonObject again = b.write("/v1/rename/variable", write, sent);
                Bench.check(again.has("unchanged") && again.get("unchanged").getAsBoolean(), again);
                sent.addProperty("name", "Carried");
                Owner.Failure refused = b.failure("named_already", x -> x.write("/v1/rename/variable", write, sent));
                Bench.has(refused.getMessage(), "Reviewed");
                // The holder's own call still renames it.
                item.addProperty("name", "Renamed");
                Bench.has(b.write("/v1/rename/variable", write, item).toString(), "Renamed");
            });
        }
        bench.test("V9 a transfer's wider type does not take in a name a review gave", b -> {
            Variables variables = (Variables) b.get("variables");
            Bench.Write write = variables::write;
            String all = ((JsonObject) b.call("function", "0x1E60", java.util.Map.of())).getAsJsonArray("locals").toString();
            Bench.has(all, "Stack[-0x4]:4");
            Bench.has(all, "Stack[-0x8]:4");
            b.write("/v1/rename/variable", write, body("{'function': '0x1E60', 'storage': 'Stack[-0x4]:4', 'name': 'Inner'}"));
            JsonObject wide = body("{'function': '0x1E60', 'storage': 'Stack[-0x8]:4', 'name': 'Whole', 'type': 'longlong', 'only_unnamed': true}");
            Bench.has(b.failure("named_already", x -> x.write("/v1/rename/variable", write, wide)).getMessage(), "Inner");
            wide.remove("only_unnamed");
            Bench.has(b.write("/v1/rename/variable", write, wide).toString(), "locals_removed");
        });
        bench.test("V1 a slot asked for by the bytes its type is to have is the shorter one at that offset", b -> {
            Variables variables = (Variables) b.get("variables");
            Bench.Write write = variables::write;
            String slot = "{'function': '0x1E60', 'storage': 'Stack[-0x8]:8', 'name': 'Whole', ";
            b.failure("no_variable", x -> x.write("/v1/rename/variable", write, body(slot + "'only_unnamed': true}")));
            b.failure("no_variable", x -> x.write("/v1/rename/variable", write, body(slot + "'type': 'short'}")));
            // The same answer as for the short slot given exactly.
            int undo = b.program.startTransaction("exact");
            JsonObject exact = variables.write(body(slot.replace(":8", ":4") + "'type': 'char[8]', 'only_unnamed': true}"));
            b.program.endTransaction(undo, false);
            b.owner.forget(b.program.getFunctionManager().getFunctionAt(at(b, 0x1E60)));
            JsonObject answer = b.write("/v1/rename/variable", write, body(slot + "'type': 'char[8]', 'only_unnamed': true}"));
            for (String key : exact.keySet()) Bench.check(exact.get(key).equals(answer.get(key)), key + ": " + exact + " and " + answer);
            Bench.has(((JsonObject) b.call("function", "0x1E60", java.util.Map.of())).getAsJsonArray("locals").toString(),
                      "\"name\":\"Whole\",\"type\":\"char[8]\",\"storage\":\"Stack[-0x8]:8\"");
        });
        bench.test("V1 the whole of a split slot is refused to a transfer where a review named a part", b -> {
            Variables variables = (Variables) b.get("variables");
            Bench.Write write = variables::write;
            b.write("/v1/rename/variable", write, body("{'function': '0x1E60', 'storage': 'Stack[-0x4]:4', 'name': 'Inner'}"));
            Bench.has(b.failure("named_already", x -> x.write("/v1/rename/variable", write,
                body("{'function': '0x1E60', 'storage': 'Stack[-0x8]:8', 'name': 'Whole', 'type': 'char[8]', 'only_unnamed': true}")))
                .getMessage(), "Inner");
        });
        bench.test("V1 what a review gave the first part of a split slot is not lost unsaid", b -> {
            Bench.Write write = ((Variables) b.get("variables"))::write;
            String whole = "{'function': '0x1E60', 'storage': 'Stack[-0x8]:8', 'name': 'Whole', 'type': 'char[8]'";
            b.failure("no_variable", x -> x.write("/v1/rename/variable", write, body(whole + ", 'first_use': '0x1000'}")));
            b.write("/v1/rename/variable", write, body("{'function': '0x1E60', 'storage': 'Stack[-0x8]:4', 'type': 'uint'}"));
            Bench.has(b.failure("named_already", x -> x.write("/v1/rename/variable", write, body(whole + ", 'only_unnamed': true}")))
                .getMessage(), "uint");
            b.write("/v1/rename/variable", write, body("{'function': '0x1E60', 'storage': 'Stack[-0x8]:4', 'name': 'Count'}"));
            b.failure("named_already", x -> x.write("/v1/rename/variable", write, body(whole + ", 'only_unnamed': true}")));
            String gone = b.write("/v1/rename/variable", write, body(whole + "}")).get("locals_removed").toString();
            Bench.has(gone, "\"name\":\"Count\"");
            Bench.has(gone, "\"why\":\"inside\"");
        });
        bench.test("V9 a transfer's wider type takes in no part a review gave a type", b -> {
            Bench.Write write = ((Variables) b.get("variables"))::write;
            b.write("/v1/rename/variable", write, body("{'function': '0x1E60', 'storage': 'Stack[-0x4]:4', 'type': 'uint'}"));
            for (String size : new String[] { "4", "8" }) {
                Bench.has(b.failure("named_already", x -> x.write("/v1/rename/variable", write, body("{'function': '0x1E60', 'storage': 'Stack[-0x8]:"
                    + size + "', 'name': 'Whole', 'type': 'char[8]', 'only_unnamed': true}"))).getMessage(), "Stack[-0x4]:4, which a review gave the type uint");
            }
        });
        bench.test("V1 a parameter on the stack is never taken for a shorter slot", b -> {
            poke(b, 0x1EA0, 0x8B, 0x44, 0x24, 0x28, 0xC3);                // mov eax,[rsp+28h]; ret
            b.owner("/v1/create/function", "createFunction", body("{'address': '0x1EA0', 'name': 'Fifth'}"));
            b.write("/v1/set/signature", ((Signatures) b.get("signatures"))::write,
                body("{'address': '0x1EA0', 'signature': 'int Fifth(int A, int B, int C, int D, int E)'}"));
            String place = b.program.getFunctionManager().getFunctionAt(at(b, 0x1EA0)).getParameter(4).getVariableStorage().toString();
            Bench.check(place.equals("Stack[0x28]:4"), place);
            Bench.Write write = ((Variables) b.get("variables"))::write;
            b.failure("no_variable", x -> x.write("/v1/rename/variable", write,
                body("{'function': '0x1EA0', 'storage': 'Stack[0x28]:8', 'name': 'Whole', 'type': 'char[8]'}")));
        });
        bench.test("V9 a value joined to a named one is not renamed by a transfer", b -> {
            Variables variables = (Variables) b.get("variables");
            Bench.Write write = variables::write;
            JsonObject local = ((JsonObject) b.call("function", "0x1E00", java.util.Map.of())).getAsJsonArray("locals").get(0).getAsJsonObject();
            JsonObject item = body("{'function': '0x1E00', 'name': 'Count'}");
            for (String key : new String[] {"storage", "first_use"}) {
                if (local.has(key) && !local.get(key).isJsonNull()) item.add(key, local.get(key));
            }
            b.write("/v1/rename/variable", write, item);
            String other = "0x1E00".equalsIgnoreCase(item.get("first_use").getAsString()) ? "0x1E02" : "0x1E00";
            JsonObject sent = body("{'function': '0x1E00', 'storage': 'HASH:00000000:4', 'first_use': '" + other + "', 'name': 'Carried', 'only_unnamed': true}");
            Bench.has(b.failure("named_already", x -> x.write("/v1/rename/variable", write, sent)).getMessage(), "Count");
        });
        bench.test("V9 a transfer keeps the type a review set on a variable without a name", b -> {
            Variables variables = (Variables) b.get("variables");
            Bench.Write write = variables::write;
            JsonObject local = ((JsonObject) b.call("function", "0x1E20", java.util.Map.of())).getAsJsonArray("locals").get(0).getAsJsonObject();
            JsonObject item = body("{'function': '0x1E20', 'type': 'float'}");
            for (String key : new String[] {"storage", "first_use"}) {
                if (local.has(key) && !local.get(key).isJsonNull()) item.add(key, local.get(key));
            }
            b.write("/v1/rename/variable", write, item);
            item.addProperty("name", "Carried");
            item.addProperty("type", "int");
            item.addProperty("only_unnamed", true);
            JsonObject said = b.write("/v1/rename/variable", write, item);
            Bench.has(said.toString(), "type_kept");
            Bench.same(said.get("name").getAsString() + " " + said.get("type").getAsString(), "Carried float");
            item.addProperty("shared", true);
            b.refused("invalid", x -> x.write("/v1/rename/variable", write, item));
        });
        // Issue 16e70f04: a callback's address is a call of it, and a number
        // that happens to be a function's address is not (§7.1).
        bench.test("the facts name a function whose address is taken as called", b -> {
            // The references Ghidra's analysis makes for the two operands.
            int marking = b.program.startTransaction("references");
            for (long[] each : new long[][] {{0x1040, 0x1000}, {0x1047, 0x1010}}) {
                b.program.getReferenceManager().addMemoryReference(at(b, each[0]), at(b, each[1]),
                    ghidra.program.model.symbol.RefType.DATA, ghidra.program.model.symbol.SourceType.ANALYSIS, 1);
            }
            b.program.endTransaction(marking, true);
            OwnerCalls.FactsRequest asked = new OwnerCalls.FactsRequest();
            asked.constantsOf = new java.util.ArrayList<>();
            String said = "";
            for (OwnerCalls.FunctionFact fact : ((OwnerCalls.Facts) b.call("facts", asked)).functions) {
                if (!fact.address.equals("0x1040")) continue;
                for (OwnerCalls.FactCall call : fact.calls) said += call.place + ">" + call.to + " ";
            }
            Bench.same(said, "0>0x1000 ");
        });
        bench.test("/v1/delete/function removes, /v1/create/function makes it again", b -> {
            b.owner("/v1/delete/function", "deleteFunction", body("{'address': '0x1003'}"));
            Bench.same(b.program.getFunctionManager().getFunctionAt(at(b, 0x1000)), null);
            Bench.has(b.owner("/v1/create/function", "createFunction", body("{'address': '0x1000', 'name': 'Anew'}")).toString(), "Anew");
        });
        bench.test("a port that is a parameter plus a constant is read through the call (5f127b11)", b -> {
            // 0x1100: lea edx,[rcx+4]; mov al,r8b; out dx,al; ret — called with ecx = 0x662, r8b = 0x80.
            byte[] helper = bytes(0x8D, 0x51, 0x04, 0x44, 0x88, 0xC0, 0xEE, 0xC3);
            byte[] caller = bytes(0xB9, 0x62, 0x06, 0, 0, 0x41, 0xB8, 0x80, 0, 0, 0, 0xE8, 0xD0, 0xFF, 0xFF, 0xFF, 0xC3);
            int own = b.program.startTransaction("code");
            b.program.getMemory().setBytes(at(b, 0x1100), helper);
            b.program.getMemory().setBytes(at(b, 0x1120), caller);
            b.program.endTransaction(own, true);
            b.owner("/v1/create/function", "createFunction", body("{'address': '0x1100', 'name': 'WriteCommand'}"));
            b.owner("/v1/create/function", "createFunction", body("{'address': '0x1120', 'name': 'ReadEc'}"));
            b.write("/v1/set/signature", ((Signatures) b.get("signatures"))::write, body("{'address': '0x1100', 'signature': 'void WriteCommand(ushort DataPort, uint Unused, byte Command)'}"));
            var ports = new ExportCode.PortWrites(b.program);
            for (long entry : new long[] {0x1100, 0x1120}) {
                var function = b.program.getFunctionManager().getFunctionAt(at(b, entry));
                ports.collect(function, b.owner.decompile(function));
            }
            StringBuilder said = new StringBuilder();
            for (var write : ports.resolve()) said.append(write.site).append(' ').append(write.port).append(' ').append(write.value).append(';');
            Bench.same(said, "0000112b 1638 128;");
        });
        bench.test("a port known on one way and computed on the other has a row for each (P2)", b -> {
            // 0x1180: mov edx,0x80; test r8b,r8b; cmovnz edx,[0x1800]; mov al,0x12; out dx,al; ret
            Bench.same(ports(b, 0x1180, "void WriteKnown(uint A, uint B, byte Flag)",
                    bytes(0xBA, 0x80, 0, 0, 0, 0x45, 0x84, 0xC0, 0x0F, 0x45, 0x15, 0x71, 0x06, 0, 0, 0xB0, 0x12, 0xEE, 0xC3), 0, null),
                "00001191 null 18 port-computed;00001191 128 18 null;");
        });
        bench.test("P4 a port a helper picks between two parameters goes the way the call's constant says", b -> {
            // 0x11C0: test r8b,r8b; cmovnz edx,ecx; mov al,0x34; out dx,al; ret
            byte[] helper = bytes(0x45, 0x84, 0xC0, 0x0F, 0x45, 0xD1, 0xB0, 0x34, 0xEE, 0xC3);
            String signature = "void WriteOne(ushort First, ushort Second, byte Flag)";
            // 0x11E0: mov ecx,0x80; mov edx,0x84; mov r8d,Flag; call 0x11C0; ret
            for (int flag = 0; flag < 2; flag++) {
                int to = 0x1300 + 0x40 * flag;
                Bench.same(ports(b, to, signature, helper, to + 0x20,
                        bytes(0xB9, 0x80, 0, 0, 0, 0xBA, 0x84, 0, 0, 0, 0x41, 0xB8, flag, 0, 0, 0, 0xE8, 0xCB, 0xFF, 0xFF, 0xFF, 0xC3)),
                    "0000" + Integer.toHexString(to + 0x30) + " " + (flag == 1 ? 128 : 132) + " 52 null;");
            }
            // The flag read from memory: movzx r8d,byte [0x1800]. Both ways, and each says so.
            Bench.same(ports(b, 0x11C0, signature, helper, 0x11E0,
                    bytes(0xB9, 0x80, 0, 0, 0, 0xBA, 0x84, 0, 0, 0, 0x44, 0x0F, 0xB6, 0x05, 0x0E, 0x06, 0, 0, 0xE8, 0xC9, 0xFF, 0xFF, 0xFF, 0xC3)),
                "000011f2 128 52 null undecided;000011f2 132 52 null undecided;");
        });
        bench.test("P4 a value a helper adds to or takes from by its first argument is the one the call sends (acbbdf6d)", b -> {
            // MeDeviceInit's: lea eax,[rdx+1]; cmp ecx,2; jl +3; lea eax,[rdx-1]; mov edx,0x80; out dx,al; ret
            byte[] helper = bytes(0x8D, 0x42, 0x01, 0x83, 0xF9, 0x02, 0x7C, 0x03, 0x8D, 0x42, 0xFF, 0xBA, 0x80, 0, 0, 0, 0xEE, 0xC3);
            // mov ecx,Device; mov edx,4; call 0x1200; ret
            int[][] sent = {{0, 5}, {1, 5}, {2, 3}, {7, 3}};
            int to = 0x1200;
            for (int[] each : sent) {
                Bench.same(ports(b, to, "void Send(int Device, uint Code)", helper, to + 0x20,
                        bytes(0xB9, each[0], 0, 0, 0, 0xBA, 4, 0, 0, 0, 0xE8, 0xD1, 0xFF, 0xFF, 0xFF, 0xC3)),
                    "0000" + Integer.toHexString(to + 0x2A) + " 128 " + each[1] + " null;");
                to += 0x40;
            }
            // A negative one is less than two: mov ecx,-1.
            Bench.same(ports(b, to, "void Send(int Device, uint Code)", helper, to + 0x20,
                    bytes(0xB9, 0xFF, 0xFF, 0xFF, 0xFF, 0xBA, 4, 0, 0, 0, 0xE8, 0xD1, 0xFF, 0xFF, 0xFF, 0xC3)),
                "0000132a 128 5 null;");
        });
        bench.test("P4 a port and a value one branch chooses are its pairs", b -> {
            // test r8b,r8b; mov edx,0x80; mov ecx,0x84; cmovnz edx,ecx; mov eax,1; mov ecx,2; cmovnz eax,ecx; out dx,al; ret
            byte[] helper = bytes(0x45, 0x84, 0xC0, 0xBA, 0x80, 0, 0, 0, 0xB9, 0x84, 0, 0, 0, 0x0F, 0x45, 0xD1,
                0xB8, 1, 0, 0, 0, 0xB9, 2, 0, 0, 0, 0x0F, 0x45, 0xC1, 0xEE, 0xC3);
            Bench.same(ports(b, 0x1380, "void Both(uint A, uint B, byte Flag)", helper, 0, null),
                "0000139d 128 1 null;0000139d 132 2 null;");
            // test r8b,r8b; cmovnz edx,ecx; mov eax,1; mov ecx,2; cmovnz eax,ecx; out dx,al; ret
            // mov ecx,0x80; mov edx,0x84; movzx r8d,byte [0x1800]; call 0x13C0; ret
            Bench.same(ports(b, 0x13C0, "void Either(ushort First, ushort Second, byte Flag)",
                    bytes(0x45, 0x84, 0xC0, 0x0F, 0x45, 0xD1, 0xB8, 1, 0, 0, 0, 0xB9, 2, 0, 0, 0, 0x0F, 0x45, 0xC1, 0xEE, 0xC3), 0x13E0,
                    bytes(0xB9, 0x80, 0, 0, 0, 0xBA, 0x84, 0, 0, 0, 0x44, 0x0F, 0xB6, 0x05, 0x0E, 0x04, 0, 0, 0xE8, 0xC9, 0xFF, 0xFF, 0xFF, 0xC3)),
                "000013f2 128 2 null undecided;000013f2 132 1 null undecided;");
        });
        bench.test("P4 a caller that asks what its helper asks sends no code of two opposite answers", b -> {
            // 0x1500 Helper(byte P, uint V): mov eax,33h; test cl,cl; cmovnz eax,edx; out 0x80,al; ret
            // 0x1520 Post(P): mov edx,1; mov eax,2; test cl,cl; cmovz edx,eax; call 0x1500; ret
            Bench.same(ports(b, 0x1500, "void Helper(byte P, uint V)",
                    bytes(0xB8, 0x33, 0, 0, 0, 0x84, 0xC9, 0x0F, 0x45, 0xC2, 0xE6, 0x80, 0xC3), 0x1520,
                    bytes(0xBA, 1, 0, 0, 0, 0xB8, 2, 0, 0, 0, 0x84, 0xC9, 0x0F, 0x44, 0xD0, 0xE8, 0xCC, 0xFF, 0xFF, 0xFF, 0xC3)),
                "0000152f 128 1 null undecided;0000152f 128 51 null undecided;");
        });
        bench.test("P4 a write whose ways hold more constants than are kept still has its row", b -> {
            var many = new java.util.ArrayList<ExportCode.PortWrites.Value>();
            for (int way = 0; way < 2; way++) {
                var value = new ExportCode.PortWrites.Value();
                for (long c = 0; c < 10; c++) value.constants.add(100 * way + c);
                many.add(value);
            }
            var joined = ExportCode.PortWrites.Value.join(many);
            Bench.check(joined.ways == null && joined.crowded && joined.computed, "the ways stay beside no constant");
        });
        bench.test("P4 a value stored on two ways and passed by its address is the one the caller's constant picks", b -> {
            // 0x1400 Out(byte *Value): mov al,[rcx]; out 0x80,al; ret
            // 0x1420 Post(byte Flag, byte Code): sub rsp,28h; mov [rsp+20h],dl; test cl,cl; jnz +5; mov byte [rsp+20h],20h;
            //   lea rcx,[rsp+20h]; call 0x1400; add rsp,28h; ret
            ports(b, 0x1400, "void Out(byte *Value)", bytes(0x8A, 0x01, 0xE6, 0x80, 0xC3), 0, null);
            // 0x1460: mov ecx,1; mov edx,10h; call 0x1420; ret
            byte[] post = bytes(0x48, 0x83, 0xEC, 0x28, 0x88, 0x54, 0x24, 0x20,
                    0x84, 0xC9, 0x75, 0x05, 0xC6, 0x44, 0x24, 0x20, 0x20, 0x48, 0x8D, 0x4C, 0x24, 0x20, 0xE8, 0xC5, 0xFF, 0xFF, 0xFF,
                    0x48, 0x83, 0xC4, 0x28, 0xC3);
            Bench.same(ports(b, 0x1420, "void Post(byte Flag, byte Code)", post, 0x1460,
                    bytes(0xB9, 1, 0, 0, 0, 0xBA, 0x10, 0, 0, 0, 0xE8, 0xB1, 0xFF, 0xFF, 0xFF, 0xC3), 0x1400),
                "0000146a 128 16 null;");
            // The same with the flag read from memory: movzx ecx,byte [0x1800]; mov edx,10h; call 0x14A0; ret
            post[23] = 0x45;   // calls 0x1400 from 0x14A0
            Bench.same(ports(b, 0x14A0, "void Post2(byte Flag, byte Code)", post, 0x14E0,
                    bytes(0x0F, 0xB6, 0x0D, 0x19, 0x03, 0, 0, 0xBA, 0x10, 0, 0, 0, 0xE8, 0xAF, 0xFF, 0xFF, 0xFF, 0xC3), 0x1400),
                "000014ec 128 16 null undecided;000014ec 128 32 null undecided;");
        });
        bench.test("P5 a local's value holds past a call that only reads through its address, and not past one that may write", b -> {
            // Out(byte *Value): mov al,[rcx]; out 0x80,al; ret
            ports(b, 0x1700, "void Out(byte *Value)", bytes(0x8A, 0x01, 0xE6, 0x80, 0xC3), 0, null);
            // First(byte *Value): the one given; Twice(void): sub rsp,28h; mov byte [rsp+20h],5; lea rcx,[rsp+20h]; call First;
            //   lea rcx,[rsp+20h]; call Out; add rsp,28h; ret
            int to = 0x1900;
            Object[][] firsts = {
                { bytes(0xC6, 0x01, 0x07, 0xC3), "null" },                                             // mov byte [rcx],7; ret
                { bytes(0x8A, 0x01, 0xE6, 0x84, 0xC3), "5" },                                          // mov al,[rcx]; out 0x84,al; ret
                { bytes(0x48, 0x89, 0x0D, 0x00, 0x00, 0x00, 0x00, 0xC3), "null" },                     // mov [global],rcx; ret
                { bytes(0x48, 0x83, 0xC1, 0x00, 0xE9, 0, 0, 0, 0), "5" },                              // add rcx,0; jmp Out
                { bytes(0xFF, 0x25, 0x00, 0x00, 0x00, 0x00), "null" },                                 // jmp [elsewhere]
            };
            for (int i = 0; i < firsts.length; i++, to += 0x30) {
                byte[] first = (byte[]) firsts[i][0];
                if (i == 2) { int by = 0x1800 - (to + 7); put(first, 3, by, by >> 8, by >> 16, by >> 24); }
                if (i == 3) { int by = 0x1700 - (to + 9); put(first, 5, by, by >> 8, by >> 16, by >> 24); }
                if (i == 4) { int by = 0x1800 - (to + 6); put(first, 2, by, by >> 8, by >> 16, by >> 24); }
                byte[] twice = bytes(0x48, 0x83, 0xEC, 0x28, 0xC6, 0x44, 0x24, 0x20, 5, 0x48, 0x8D, 0x4C, 0x24, 0x20, 0xE8, 0, 0, 0, 0,
                    0x48, 0x8D, 0x4C, 0x24, 0x20, 0xE8, 0, 0, 0, 0, 0x48, 0x83, 0xC4, 0x28, 0xC3);
                int caller = to + 0x0C, one = to - (caller + 19), two = 0x1700 - (caller + 29);
                put(twice, 15, one, one >> 8, one >> 16, one >> 24);
                put(twice, 25, two, two >> 8, two >> 16, two >> 24);
                String said = ports(b, to, "void First(byte *Value)", first, caller, twice, 0x1700);
                String site = String.format("%08x", caller + 24);
                Bench.has(said, site + " 128 " + firsts[i][1] + " " + (firsts[i][1].equals("5") ? "null" : "value-computed"));
                Bench.check(!said.contains(site + " 128 " + (firsts[i][1].equals("5") ? "null" : "5")), i + ": " + said);
            }
        });
        bench.test("P5 an address reaches a call inside a local too, or picked by a branch, or kept in memory", b -> {
            // 0x1700 Out(byte *Value): mov al,[rcx]; out 0x80,al; ret
            ports(b, 0x1700, "void Out(byte *Value)", bytes(0x8A, 0x01, 0xE6, 0x80, 0xC3), 0, null);
            // 0x1710 Send(byte **Packet): mov rax,[rcx]; mov byte [rax],7; ret
            ports(b, 0x1710, "void Send(byte **Packet)", bytes(0x48, 0x8B, 0x01, 0xC6, 0x00, 0x07, 0xC3), 0, null);
            // 0x1720 Write(byte *Value): mov byte [rcx],7; ret
            ports(b, 0x1720, "void Write(byte *Value)", bytes(0xC6, 0x01, 0x07, 0xC3), 0, null);
            // 0x1900 First(byte *Value): sub rsp,38h; mov [rsp+28h],rcx; lea rcx,[rsp+28h]; call Send; add rsp,38h; ret
            byte[] first = bytes(0x48, 0x83, 0xEC, 0x38, 0x48, 0x89, 0x4C, 0x24, 0x28, 0x48, 0x8D, 0x4C, 0x24, 0x28,
                0xE8, 0, 0, 0, 0, 0x48, 0x83, 0xC4, 0x38, 0xC3);
            call(first, 14, 0x1900, 0x1710);
            // 0x1920: sub rsp,38h; mov byte [rsp+20h],5; lea rcx,[rsp+20h]; call First; lea rcx,[rsp+20h]; call Out; add rsp,38h; ret
            byte[] twice = bytes(0x48, 0x83, 0xEC, 0x38, 0xC6, 0x44, 0x24, 0x20, 5, 0x48, 0x8D, 0x4C, 0x24, 0x20, 0xE8, 0, 0, 0, 0,
                0x48, 0x8D, 0x4C, 0x24, 0x20, 0xE8, 0, 0, 0, 0, 0x48, 0x83, 0xC4, 0x38, 0xC3);
            call(twice, 14, 0x1920, 0x1900);
            call(twice, 24, 0x1920, 0x1700);
            unknown(ports(b, 0x1900, "void First(byte *Value)", first, 0x1920, twice, 0x1700, 0x1710), 0x1938);
            // 0x1950: the same, the caller's own packet: lea rax,[rsp+20h]; mov [rsp+28h],rax; lea rcx,[rsp+28h]; call Send
            byte[] packet = bytes(0x48, 0x83, 0xEC, 0x38, 0xC6, 0x44, 0x24, 0x20, 5, 0x48, 0x8D, 0x44, 0x24, 0x20,
                0x48, 0x89, 0x44, 0x24, 0x28, 0x48, 0x8D, 0x4C, 0x24, 0x28, 0xE8, 0, 0, 0, 0,
                0x48, 0x8D, 0x4C, 0x24, 0x20, 0xE8, 0, 0, 0, 0, 0x48, 0x83, 0xC4, 0x38, 0xC3);
            call(packet, 24, 0x1950, 0x1710);
            call(packet, 34, 0x1950, 0x1700);
            unknown(ports(b, 0x1950, "void Packet(void)", packet, 0, null, 0x1700, 0x1710), 0x1972);
            // The pointer behind another field, in a frame with no type for it.
            // 0x1740 Send2(byte **Packet): mov rax,[rcx+8]; mov byte [rax],7; ret
            ports(b, 0x1740, "void Send2(byte **Packet)", bytes(0x48, 0x8B, 0x41, 0x08, 0xC6, 0x00, 0x07, 0xC3), 0, null);
            // 0x1A00 Second(byte *Value): sub rsp,38h; mov dword [rsp+20h],1; mov [rsp+28h],rcx; lea rcx,[rsp+20h]; call Send2
            byte[] second = bytes(0x48, 0x83, 0xEC, 0x38, 0xC7, 0x44, 0x24, 0x20, 1, 0, 0, 0, 0x48, 0x89, 0x4C, 0x24, 0x28,
                0x48, 0x8D, 0x4C, 0x24, 0x20, 0xE8, 0, 0, 0, 0, 0x48, 0x83, 0xC4, 0x38, 0xC3);
            call(second, 22, 0x1A00, 0x1740);
            call(twice, 14, 0x1A30, 0x1A00);
            call(twice, 24, 0x1A30, 0x1700);
            unknown(ports(b, 0x1A00, "void Second(byte *Value)", second, 0x1A30, twice, 0x1700, 0x1740), 0x1A48);
            // 0x1A60: sub rsp,48h; mov byte [rsp+38h],5; mov dword [rsp+20h],1; lea rax,[rsp+38h]; mov [rsp+28h],rax;
            //   lea rcx,[rsp+20h]; call Send2; lea rcx,[rsp+38h]; call Out; add rsp,48h; ret
            byte[] behind = bytes(0x48, 0x83, 0xEC, 0x48, 0xC6, 0x44, 0x24, 0x38, 5, 0xC7, 0x44, 0x24, 0x20, 1, 0, 0, 0,
                0x48, 0x8D, 0x44, 0x24, 0x38, 0x48, 0x89, 0x44, 0x24, 0x28, 0x48, 0x8D, 0x4C, 0x24, 0x20, 0xE8, 0, 0, 0, 0,
                0x48, 0x8D, 0x4C, 0x24, 0x38, 0xE8, 0, 0, 0, 0, 0x48, 0x83, 0xC4, 0x48, 0xC3);
            call(behind, 32, 0x1A60, 0x1740);
            call(behind, 42, 0x1A60, 0x1700);
            unknown(ports(b, 0x1A60, "void Behind(void)", behind, 0, null, 0x1700, 0x1740), 0x1A8A);
            // The packet's address kept in a global, and a function that takes it from there.
            // 0x1750 Run(): mov rax,[0x1800]; mov rax,[rax+8]; mov byte [rax],7; ret
            byte[] run = bytes(0x48, 0x8B, 0x05, 0xA9, 0, 0, 0, 0x48, 0x8B, 0x40, 0x08, 0xC6, 0x00, 0x07, 0xC3);
            ports(b, 0x1750, "void Run(void)", run, 0, null);
            // 0x1B00 Third(byte *Value): the same packet; lea rax,[rsp+20h]; mov [0x1800],rax; call Run
            byte[] third = bytes(0x48, 0x83, 0xEC, 0x38, 0xC7, 0x44, 0x24, 0x20, 1, 0, 0, 0, 0x48, 0x89, 0x4C, 0x24, 0x28,
                0x48, 0x8D, 0x44, 0x24, 0x20, 0x48, 0x89, 0x05, 0, 0, 0, 0, 0xE8, 0, 0, 0, 0, 0x48, 0x83, 0xC4, 0x38, 0xC3);
            int global = 0x1800 - (0x1B00 + 29);
            put(third, 25, global, global >> 8, global >> 16, global >> 24);
            call(third, 29, 0x1B00, 0x1750);
            call(twice, 14, 0x1B30, 0x1B00);
            call(twice, 24, 0x1B30, 0x1700);
            unknown(ports(b, 0x1B00, "void Third(byte *Value)", third, 0x1B30, twice, 0x1700, 0x1750), 0x1B48);
            // A parameter that came on the stack is no part of the frame below it.
            // 0x1B60 Fifth: sub rsp,38h; mov rax,[rsp+60h]; mov al,[rax]; out 0x84,al; mov byte [rsp+20h],1; lea rcx,[rsp+20h]; call Out
            byte[] fifth = bytes(0x48, 0x83, 0xEC, 0x38, 0x48, 0x8B, 0x44, 0x24, 0x60, 0x8A, 0x00, 0xE6, 0x84, 0xC6, 0x44, 0x24, 0x20, 1,
                0x48, 0x8D, 0x4C, 0x24, 0x20, 0xE8, 0, 0, 0, 0, 0x48, 0x83, 0xC4, 0x38, 0xC3);
            call(fifth, 23, 0x1B60, 0x1700);
            // 0x1B90: sub rsp,48h; mov byte [rsp+30h],5; lea rax,[rsp+30h]; mov [rsp+20h],rax; call Fifth; lea rcx,[rsp+30h]; call Out
            byte[] stacked = bytes(0x48, 0x83, 0xEC, 0x48, 0xC6, 0x44, 0x24, 0x30, 5, 0x48, 0x8D, 0x44, 0x24, 0x30,
                0x48, 0x89, 0x44, 0x24, 0x20, 0xE8, 0, 0, 0, 0, 0x48, 0x8D, 0x4C, 0x24, 0x30, 0xE8, 0, 0, 0, 0, 0x48, 0x83, 0xC4, 0x48, 0xC3);
            call(stacked, 19, 0x1B90, 0x1B60);
            call(stacked, 29, 0x1B90, 0x1700);
            Bench.has(ports(b, 0x1B60, "void Fifth(int A, int B, int C, int D, byte *Value)", fifth, 0x1B90, stacked, 0x1700),
                "00001bad 128 5 null");
            // 0x1990 Pick(uint Which): two locals; test ecx,ecx; lea rcx,[rsp+20h]; jz +5; lea rcx,[rsp+28h]; call Write
            byte[] pick = bytes(0x48, 0x83, 0xEC, 0x38, 0xC6, 0x44, 0x24, 0x20, 5, 0xC6, 0x44, 0x24, 0x28, 6, 0x85, 0xC9,
                0x48, 0x8D, 0x4C, 0x24, 0x20, 0x74, 0x05, 0x48, 0x8D, 0x4C, 0x24, 0x28, 0xE8, 0, 0, 0, 0,
                0x48, 0x8D, 0x4C, 0x24, 0x20, 0xE8, 0, 0, 0, 0, 0x48, 0x83, 0xC4, 0x38, 0xC3);
            call(pick, 28, 0x1990, 0x1720);
            call(pick, 38, 0x1990, 0x1700);
            unknown(ports(b, 0x1990, "void Pick(uint Which)", pick, 0, null, 0x1700, 0x1720), 0x19B6);
        });
        bench.test("P4 a parameter less a constant on one way is that code (SiInitPreMemFsp's MeDeviceInit)", b -> {
            // 0x1600 OutCode(uint Code): mov eax,ecx; out 0x80,al; ret
            ports(b, 0x1600, "void OutCode(uint Code)", bytes(0x89, 0xC8, 0xE6, 0x80, 0xC3), 0, null);
            // 0x1620 Init(uint Function): mov edx,ecx; lea ecx,[rdx+1]; cmp edx,2; jl +3; lea ecx,[rdx-1]; jmp OutCode
            byte[] init = bytes(0x89, 0xCA, 0x8D, 0x4A, 0x01, 0x83, 0xFA, 0x02, 0x7C, 0x03, 0x8D, 0x4A, 0xFF, 0xE9, 0xCE, 0xFF, 0xFF, 0xFF);
            // 0x1640: mov ecx,4; call 0x1620; ret
            Bench.same(ports(b, 0x1620, "void Init(uint Function)", init, 0x1640, bytes(0xB9, 4, 0, 0, 0, 0xE8, 0xD6, 0xFF, 0xFF, 0xFF, 0xC3), 0x1600),
                "00001645 128 3 null;");
            // The same with 1, the way that adds.
            init[14] = (byte) 0x8E;   // jumps to 0x1600 from 0x1660
            Bench.same(ports(b, 0x1660, "void Init2(uint Function)", init, 0x1680, bytes(0xB9, 1, 0, 0, 0, 0xE8, 0xD6, 0xFF, 0xFF, 0xFF, 0xC3), 0x1600),
                "00001685 128 2 null;");
        });
        bench.test("P4 a value a branch chose, mixed with itself forty times, is read at once", b -> {
            // OutCode(uint Code): mov eax,ecx; out 0x80,al; ret
            // Mix(byte Flag): push rbx; sub rsp,20h; mov ebx,1; test cl,cl; jz +5; mov ebx,2;
            //   40 times: mov edx,ebx; shl edx,3; xor ebx,edx; mov ecx,ebx; call OutCode
            //   add rsp,20h; pop rbx; ret
            byte[] mix = new byte[19 + 40 * 14 + 6];
            put(mix, 0, 0x53, 0x48, 0x83, 0xEC, 0x20, 0xBB, 1, 0, 0, 0, 0x84, 0xC9, 0x74, 5, 0xBB, 2, 0, 0, 0);
            for (int round = 0; round < 40; round++) {
                int at = 19 + round * 14, to = 0x1B00 - (0x1B20 + at + 14);
                put(mix, at, 0x89, 0xDA, 0xC1, 0xE2, 3, 0x31, 0xD3, 0x89, 0xD9, 0xE8, to, to >> 8, to >> 16, to >> 24);
            }
            put(mix, mix.length - 6, 0x48, 0x83, 0xC4, 0x20, 0x5B, 0xC3);
            long began = System.nanoTime();
            String said = ports(b, 0x1B00, "void OutCode(uint Code)", bytes(0x89, 0xC8, 0xE6, 0x80, 0xC3), 0x1B20, mix);
            Bench.check(System.nanoTime() - began < 20_000_000_000L, "it took " + (System.nanoTime() - began) / 1_000_000_000 + " s");
            Bench.check(said.startsWith("00001b3c 128 9 null;00001b3c 128 18 null;"), said);
        });
        bench.test("P4 a caller's own choice between two codes is no undecided branch", b -> {
            // 0x1240: mov al,cl; out 0x80,al; ret
            // 0x1260: test cl,cl; mov ecx,0x10; mov eax,0x20; cmovz ecx,eax; call 0x1240; ret
            Bench.same(ports(b, 0x1240, "void Post(byte Code)", bytes(0x88, 0xC8, 0xE6, 0x80, 0xC3), 0x1260,
                    bytes(0x84, 0xC9, 0xB9, 0x10, 0, 0, 0, 0xB8, 0x20, 0, 0, 0, 0x0F, 0x44, 0xC8, 0xE8, 0xCC, 0xFF, 0xFF, 0xFF, 0xC3)),
                "0000126f 128 16 null;0000126f 128 32 null;");
        });
        bench.test("a port picked between a parameter and the parameter plus a constant gives both", b -> {
            // 0x1140: movzx edx,cx; lea ecx,[rdx+4]; test r8b,r8b; cmovnz edx,ecx; mov al,r9b; out dx,al; ret
            byte[] helper = bytes(0x0F, 0xB7, 0xD1, 0x8D, 0x4A, 0x04, 0x45, 0x84, 0xC0, 0x0F, 0x45, 0xD1, 0x44, 0x88, 0xC8, 0xEE, 0xC3);
            // 0x1160: mov ecx,0x62; mov r9d,0x81; call 0x1140; ret
            byte[] caller = bytes(0xB9, 0x62, 0, 0, 0, 0x41, 0xB9, 0x81, 0, 0, 0, 0xE8, 0xD0, 0xFF, 0xFF, 0xFF, 0xC3);
            int own = b.program.startTransaction("code");
            b.program.getMemory().setBytes(at(b, 0x1140), helper);
            b.program.getMemory().setBytes(at(b, 0x1160), caller);
            b.program.endTransaction(own, true);
            b.owner("/v1/create/function", "createFunction", body("{'address': '0x1140', 'name': 'WriteEither'}"));
            b.owner("/v1/create/function", "createFunction", body("{'address': '0x1160', 'name': 'CallEither'}"));
            b.write("/v1/set/signature", ((Signatures) b.get("signatures"))::write, body("{'address': '0x1140', 'signature': 'void WriteEither(ushort DataPort, uint Unused, byte Command, byte Value)'}"));
            var ports = new ExportCode.PortWrites(b.program);
            for (long entry : new long[] {0x1140, 0x1160}) {
                var function = b.program.getFunctionManager().getFunctionAt(at(b, entry));
                ports.collect(function, b.owner.decompile(function));
            }
            StringBuilder said = new StringBuilder();
            for (var write : ports.resolve()) said.append(write.port).append(' ').append(write.value).append(';');
            Bench.same(said, "98 129;102 129;");
        });
        bench.test("W8 the cases of a 16-bit jump are read as 16-bit code, and one held in another mode is not taken", b -> {
            poke(b, 0x1A00, 0xFF, 0xE0);                                  // jmp ax
            poke(b, 0x1A10, 0xB8, 0x01, 0x00, 0xC3);                      // mov ax,1; ret
            b.owner("/v1/set/code-mode", "setCodeMode", body("{'start': '0x1A00', 'end': '0x1A02', 'bits': 16}"));
            b.owner("/v1/create/function", "createFunction", body("{'address': '0x1A00', 'name': 'Real'}"));
            var real = b.program.getFunctionManager().getFunctionAt(at(b, 0x1A00));
            var cases = java.util.Map.of(at(b, 0x1A10), 1);
            Bench.Write join = given -> {
                JsonObject answer = new JsonObject();
                answer.addProperty("why", String.valueOf(b.call("joinCases", real, at(b, 0x1A00), cases)));
                return answer;
            };
            Bench.same(Bench.text(b.write("/v1/redecode", join, new JsonObject()), "why"), "null");
            Bench.same(b.program.getListing().getInstructionAt(at(b, 0x1A10)).getLength(), 3);
            b.owner("/v1/set/code-mode", "setCodeMode", body("{'start': '0x1A10', 'end': '0x1A14', 'bits': 32}"));
            Bench.has(Bench.text(b.write("/v1/redecode", join, new JsonObject()), "why"), "another code mode");
        });
        bench.test("/v1/set/code-mode tells a named function whose entry fell inside an instruction", b -> {
            // 31 C0 90 C3 as 16-bit code from 0xFFF's side: decode from one byte later and back.
            JsonObject answer = b.owner("/v1/set/code-mode", "setCodeMode", body("{'start': '0x1010', 'end': '0x1016', 'bits': 16}"));
            Bench.has(answer.get("functions").toString(), "0x1010");
            Bench.same(Bench.number(answer, "bits"), 16);
        });
        bench.test("W10 every form of Ghidra's name for a stack variable is none", b -> {
            for (String name : new String[] { "local_88", "local_res10", "uStack_c4", "pUStack_b8", "auStack_28", "SStack_60", "apuStack_28", "aiStack_8", "Stack_10", "in_stack_00000008", "uStackX_14", "uStackY_30", "uStack0000000c", "uStack_18_00", "local_18_00", "uStack0000000000000030" }) {
                Bench.check(Owner.placeholder(name), name + " passes for a review's name");
            }
            for (String name : new String[] { "TaskStack_1", "IrqStack_0", "TopOfStack", "StackBase", "Stack_Pointer", "local_buffer", "Buffer_00" }) {
                Bench.check(!Owner.placeholder(name), name + " is taken for Ghidra's");
            }
        });
        bench.test("W10 a slot only passed by its address is a gap until it is named; a copy on the outgoing stack is none", b -> {
            // sub rsp,28h; lea rcx,[rsp+20h]; call First; mov eax,[rsp+20h]; add rsp,28h; ret
            poke(b, 0x1EA0, 0x48, 0x83, 0xEC, 0x28, 0x48, 0x8D, 0x4C, 0x24, 0x20, 0xE8, 0x52, 0xF1, 0xFF, 0xFF,
                0x8B, 0x44, 0x24, 0x20, 0x48, 0x83, 0xC4, 0x28, 0xC3);
            // sub rsp,28h; call Second; add rsp,28h; ret: its fifth argument is on the outgoing stack, no store seen
            poke(b, 0x1EC0, 0x48, 0x83, 0xEC, 0x28, 0xE8, 0x47, 0xF1, 0xFF, 0xFF, 0x48, 0x83, 0xC4, 0x28, 0xC3);
            b.write("/v1/set/signature", ((Signatures) b.get("signatures"))::write,
                body("{'address': '0x1010', 'signature': 'int Second(int A, int B, int C, int D, int E)'}"));
            b.write("/v1/set/signature", ((Signatures) b.get("signatures"))::write, body("{'address': '0x1000', 'signature': 'int First(int *Value)'}"));
            for (String[] each : new String[][] { { "0x1EA0", "Asks" }, { "0x1EC0", "Passes" } }) {
                b.owner("/v1/create/function", "createFunction", body("{'address': '" + each[0] + "', 'name': '" + each[1] + "'}"));
                b.write("/v1/set/signature", ((Signatures) b.get("signatures"))::write, body("{'address': '" + each[0] + "', 'signature': 'int " + each[1] + (each[1].equals("Asks") ? "(void)'}" : "(int A, int B, int C, int D)'}")));
                b.owner("/v1/set/comment", "setComment", body("{'address': '" + each[0] + "', 'kind': 'plate', 'text': 'What it does.'}"));
            }
            Bench.has(printed(b, 0x1EC0), "in_stack_");
            Bench.check(gaps(b, 0x1EC0).equals("[]"), "the copy: " + gaps(b, 0x1EC0));
            Bench.has(printed(b, 0x1EA0), "aiStack_8");
            Bench.check(gaps(b, 0x1EA0).equals("[comments, locals]"), "unnamed: " + gaps(b, 0x1EA0) + printed(b, 0x1EA0));
            Bench.has(String.valueOf(b.call("leftovers", b.program.getFunctionManager().getFunctionAt(at(b, 0x1EA0)))), "\"locals\":1");
            b.write("/v1/rename/variable", ((Variables) b.get("variables"))::write,
                body("{'function': '0x1EA0', 'storage': 'Stack[-0x8]:8', 'name': 'Answer'}"));
            Bench.check(gaps(b, 0x1EA0).equals("[]"), "named: " + gaps(b, 0x1EA0) + printed(b, 0x1EA0));
        });
        return bench;
    }

    /** A call at `from` in the code that starts at `base`. */
    private static void call(byte[] code, int from, int base, int target) {
        int by = target - (base + from + 5);
        put(code, from + 1, by, by >> 8, by >> 16, by >> 24);
    }

    private static void unknown(String said, int site) {
        Bench.has(said, String.format("%08x 128 null value-computed", site));
        Bench.check(!said.contains(String.format("%08x 128 5", site)), said);
    }

    /** The port writes of a helper put at `entry` and, when there is one, of its caller. */
    private static String ports(Bench b, long entry, String signature, byte[] helper, long calledFrom, byte[] caller, long... made) throws Exception {
        int own = b.program.startTransaction("code");
        b.program.getMemory().setBytes(at(b, entry), helper);
        if (caller != null) b.program.getMemory().setBytes(at(b, calledFrom), caller);
        b.program.endTransaction(own, true);
        List<Long> entries = new java.util.ArrayList<>(List.of(entry));
        if (caller != null) entries.add(calledFrom);
        for (long at : entries) {
            b.owner("/v1/create/function", "createFunction", body("{'address': '0x" + Long.toHexString(at) + "', 'name': 'F" + at + "'}"));
        }
        b.write("/v1/set/signature", ((Signatures) b.get("signatures"))::write,
            body("{'address': '0x" + Long.toHexString(entry) + "', 'signature': '" + signature + "'}"));
        var ports = new ExportCode.PortWrites(b.program);
        for (long at : made) entries.add(at);
        for (long at : entries) {
            ports.collect(b.program.getFunctionManager().getFunctionAt(at(b, at)),
                b.owner.decompile(b.program.getFunctionManager().getFunctionAt(at(b, at))));
        }
        StringBuilder said = new StringBuilder();
        for (var write : ports.resolve()) {
            said.append(write.site).append(' ').append(write.port).append(' ').append(write.value).append(' ').append(write.unresolved)
                .append(write.undecided ? " undecided" : "").append(';');
        }
        return said.toString();
    }

    static Address at(Bench bench, long offset) {
        return bench.program.getAddressFactory().getDefaultAddressSpace().getAddress(offset);
    }

    private static byte[] bytes(int... values) {
        byte[] bytes = new byte[values.length];
        put(bytes, 0, values);
        return bytes;
    }

    static void put(byte[] bytes, int at, int... values) {
        for (int i = 0; i < values.length; i++) bytes[at + i] = (byte) values[i];
    }
}
