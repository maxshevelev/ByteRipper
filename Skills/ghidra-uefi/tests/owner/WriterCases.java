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

    private static String record(String fields) {
        return "{'record': 'r', 'schema': {'key': ['id'], 'columns': [{'id': 'id', 'kind': 'text', 'required': true},"
            + " {'id': 'what', 'kind': 'text'}]}, " + fields + "}";
    }

    private static JsonObject body(String text) { return Bench.object(text.replace('\'', '"')); }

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
                ports.collect(function, b.owner.decompile(function).getHighFunction());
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
        bench.test("a port picked between two parameters says that one way is not read (P2)", b -> {
            // 0x11C0: test r8b,r8b; cmovnz edx,ecx; mov al,0x34; out dx,al; ret
            // 0x11E0: mov ecx,0x80; mov edx,0x84; mov r8d,1; call 0x11C0; ret
            String said = ports(b, 0x11C0, "void WriteOne(ushort First, ushort Second, byte Flag)",
                bytes(0x45, 0x84, 0xC0, 0x0F, 0x45, 0xD1, 0xB0, 0x34, 0xEE, 0xC3), 0x11E0,
                bytes(0xB9, 0x80, 0, 0, 0, 0xBA, 0x84, 0, 0, 0, 0x41, 0xB8, 1, 0, 0, 0, 0xE8, 0xCB, 0xFF, 0xFF, 0xFF, 0xC3));
            Bench.has(said, "000011f0 null 52 port-computed;");
            Bench.check(said.contains("000011f0 128 52 null;") || said.contains("000011f0 132 52 null;"), said);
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
                ports.collect(function, b.owner.decompile(function).getHighFunction());
            }
            StringBuilder said = new StringBuilder();
            for (var write : ports.resolve()) said.append(write.port).append(' ').append(write.value).append(';');
            Bench.same(said, "98 129;102 129;");
        });
        bench.test("/v1/set/code-mode tells a named function whose entry fell inside an instruction", b -> {
            // 31 C0 90 C3 as 16-bit code from 0xFFF's side: decode from one byte later and back.
            JsonObject answer = b.owner("/v1/set/code-mode", "setCodeMode", body("{'start': '0x1010', 'end': '0x1016', 'bits': 16}"));
            Bench.has(answer.get("functions").toString(), "0x1010");
            Bench.same(Bench.number(answer, "bits"), 16);
        });
        return bench;
    }

    /** The port writes of a helper put at `entry` and, when there is one, of its caller. */
    private static String ports(Bench b, long entry, String signature, byte[] helper, long calledFrom, byte[] caller) throws Exception {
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
        for (long at : entries) {
            ports.collect(b.program.getFunctionManager().getFunctionAt(at(b, at)),
                b.owner.decompile(b.program.getFunctionManager().getFunctionAt(at(b, at))).getHighFunction());
        }
        StringBuilder said = new StringBuilder();
        for (var write : ports.resolve()) {
            said.append(write.site).append(' ').append(write.port).append(' ').append(write.value).append(' ').append(write.unresolved).append(';');
        }
        return said.toString();
    }

    private static Address at(Bench bench, long offset) {
        return bench.program.getAddressFactory().getDefaultAddressSpace().getAddress(offset);
    }

    private static byte[] bytes(int... values) {
        byte[] bytes = new byte[values.length];
        put(bytes, 0, values);
        return bytes;
    }

    private static void put(byte[] bytes, int at, int... values) {
        for (int i = 0; i < values.length; i++) bytes[at + i] = (byte) values[i];
    }
}
