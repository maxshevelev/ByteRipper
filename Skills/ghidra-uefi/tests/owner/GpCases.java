import com.google.gson.JsonObject;
import ghidra.program.model.symbol.RefType;
import ghidra.program.model.symbol.SourceType;
import ghidra.util.task.TaskMonitor;

/**
 * The references through gp (`Design/TOOL_CONTRACTS.md` §18 W9): a direct
 * access with none, and the accesses through a pointer an `addi.gp` made.
 * gp is 0x80000, the RAM 0x80000 to 0x82000, the function at 0x1400.
 */
final class GpCases {
    private GpCases() { }

    // Registers r1, r2 and r3 are the callee's to change, r6 is kept over a call.
    private static final int RET = 0xDD9E9200, NOP = 0x40000009, STEP_R1 = 0x50108001, INDEX_R1 = 0x40109000;
    private static int addiGp(int register, int displacement) { return 0x3E080000 | register << 20 | displacement; }
    private static int load(int base, int displacement) { return 0x00200000 | base << 15 | displacement; }
    private static int store(int base, int displacement) { return 0x10200000 | base << 15 | displacement; }
    private static int beqzR3(int instructions) { return 0x4E320000 | instructions * 2 & 0xFFFF; }
    private static int bnezR3(int instructions) { return 0x4E330000 | instructions * 2 & 0xFFFF; }
    private static int jump(int instructions) { return 0x48000000 | instructions * 2 & 0xFFFFFF; }
    private static int moviR1(int value) { return 0x44100000 | value; }

    static Bench nds32() throws Exception {
        Bench bench = new Bench("NDS32:LE:32:default", 0x1000, new byte[0x1000], null);
        bench.test("W9 a direct access with a small displacement, which the analysis refers to nothing, gets its reference", b -> {
            function(b, 0x3C0C0005, RET); // lwi.gp a0,[+0x14]
            Bench.has(follow(b).toString(), "\"gp_references\":[{\"from\":\"0x1400\",\"address\":\"0x80014\",\"function\":\"0x1400\",\"reviewed\":true,\"added\":true}]");
            is(b, 0, "[0x80014 READ ANALYSIS]");
        });
        bench.test("W9 a load and a store through an addi.gp: the bare reference moves, a missing one is added, a second call does nothing", b -> {
            function(b, addiGp(1, 0x14C0), load(1, 4), store(1, 8), RET);
            bare(b, 1, 0x14C4);
            String answer = follow(b).toString();
            Bench.has(answer, "{\"from\":\"0x1404\",\"was\":\"0x14C4\",\"address\":\"0x814C4\",\"function\":\"0x1400\",\"reviewed\":true,\"through\":[\"0x1400\"]}");
            is(b, 0, "[0x814C0 DATA ANALYSIS]");
            is(b, 1, "[0x814C4 READ ANALYSIS]");
            is(b, 2, "[0x814C8 WRITE ANALYSIS]");
            JsonObject again = follow(b);
            Bench.has(again.toString(), "\"gp_references\":[]");
            Bench.check(!again.has("gp_references_kept"), "kept: " + again);
        });
        bench.test("W9 a review's reference to the address is enough", b -> {
            function(b, addiGp(1, 0x100), load(1, 0), RET);
            WriterCases.refer(b, 0x1404, 0x80100, RefType.DATA, SourceType.USER_DEFINED);
            follow(b);
            is(b, 1, "[0x80100 DATA USER_DEFINED]");
        });
        bench.test("W9 two ways to one access, long after they meet, give both addresses", b -> {
            int[] code = new int[26];
            java.util.Arrays.fill(code, NOP);
            code[0] = beqzR3(3);
            code[1] = addiGp(1, 0x100);
            code[2] = jump(2);
            code[3] = addiGp(1, 0x200);
            code[24] = load(1, 0);
            code[25] = RET;
            function(b, code);
            Bench.has(follow(b).toString(), "\"through\":[\"0x1404\",\"0x140C\"]");
            is(b, 24, "[0x80100 READ ANALYSIS, 0x80200 READ ANALYSIS]");
        });
        bench.test("W9 in a loop that steps, references of any round move and the row says so; after it nothing is settled", b -> {
            function(b, addiGp(1, 0x100), load(1, 0), STEP_R1, bnezR3(-2), load(1, 0), RET);
            bare(b, 1, 0x100);
            bare(b, 1, 0x101);
            bare(b, 4, 0x101);
            JsonObject answer = follow(b);
            is(b, 1, "[0x80100 READ ANALYSIS, 0x80101 READ ANALYSIS]");
            is(b, 4, "[0x101 DATA ANALYSIS]");
            Bench.has(answer.toString(), "\"was\":\"0x101\",\"address\":\"0x80101\",\"function\":\"0x1400\",\"reviewed\":true,\"through\":[\"0x1400\"],\"loop\":true}");
            Bench.has(answer.get("gp_references_kept").toString(), "\"from\":\"0x1410\",\"was\":\"0x101\",\"address\":\"0x80101\"");
            Bench.has(answer.get("gp_references_kept").toString(), "after a loop");
            Bench.has(answer.get("gp_loops").toString(), "\"from\":\"0x1404\",\"address\":\"0x80100\"");
            Bench.has(follow(b).get("gp_loops").toString(), "\"from\":\"0x1404\"");
        });
        bench.test("W9 in a loop that steps, a missing reference is added for the first round only", b -> {
            function(b, addiGp(1, 0x100), load(1, 0), STEP_R1, bnezR3(-2), RET);
            follow(b);
            is(b, 1, "[0x80100 READ ANALYSIS]");
        });
        bench.test("W9 a loop that sets the pointer anew each round has one address, in it and after it", b -> {
            function(b, addiGp(1, 0x100), load(1, 0), STEP_R1, bnezR3(-3), load(1, 0), RET);
            JsonObject answer = follow(b);
            is(b, 1, "[0x80100 READ ANALYSIS]");
            is(b, 4, "[0x80101 READ ANALYSIS]");
            Bench.check(!answer.has("gp_loops") && !answer.has("gp_references_kept"), answer.toString());
        });
        bench.test("W9 an access in a second loop, the pointer stepped in the first, is after a loop", b -> {
            function(b, addiGp(1, 0x100), STEP_R1, bnezR3(-1), load(1, 0), STEP_R1, bnezR3(-2), RET);
            JsonObject answer = follow(b);
            is(b, 3, "[]");
            Bench.has(answer.get("gp_references_kept").toString(), "after a loop");
        });
        bench.test("W9 a loop with two edges back is one loop", b -> {
            // head: lbi r2,[r1]; addi r1,r1,1; beqz r3,head; sbi r2,[r1+0x10]; j head
            function(b, addiGp(1, 0x100), load(1, 0), STEP_R1, beqzR3(-2), store(1, 0x10), jump(-4));
            JsonObject answer = follow(b);
            is(b, 4, "[0x80111 WRITE ANALYSIS]");
            Bench.check(!answer.has("gp_references_kept"), answer.toString());
            Bench.has(answer.get("gp_loops").toString(), "\"from\":\"0x1410\"");
        });
        bench.test("W9 the datum at gp itself gets its references, and gp plus a register is listed", b -> {
            // lwi.gp a0,[+0]; addi.gp r1,0; lw r2,[gp+(r4<<0)]
            function(b, 0x3C0C0000, addiGp(1, 0), 0x382E9002, RET);
            JsonObject answer = follow(b);
            is(b, 0, "[0x80000 READ ANALYSIS]");
            is(b, 1, "[0x80000 DATA ANALYSIS]");
            Bench.has(answer.get("gp_references_kept").toString(), "{\"from\":\"0x1408\",\"function\":\"0x1400\",\"reviewed\":true,\"why\":\"the register comes from gp");
        });
        bench.test("W9 over a call a kept register is followed and another is not", b -> {
            function(b, addiGp(6, 0x100), addiGp(1, 0x200), 0x49000000 | 0x80, load(6, 0), load(1, 0), RET);
            JsonObject answer = follow(b);
            is(b, 3, "[0x80100 READ ANALYSIS]");
            is(b, 4, "[]");
            Bench.check(!answer.has("gp_references_kept"), answer.toString());
        });
        bench.test("W9 a bare address reached on another way stays, with nothing added", b -> {
            function(b, beqzR3(3), moviR1(0x100), jump(2), addiGp(1, 0x100), load(1, 0), RET);
            bare(b, 4, 0x100);
            Bench.has(follow(b).get("gp_references_kept").toString(), "itself reached on another way");
            is(b, 4, "[0x100 DATA ANALYSIS]");
        });
        bench.test("W9 a pointer with an unknown index is listed, and nothing is added", b -> {
            function(b, addiGp(1, 0x100), INDEX_R1, load(1, 0), RET);
            Bench.has(follow(b).get("gp_references_kept").toString(), "{\"from\":\"0x1408\",\"function\":\"0x1400\",\"reviewed\":true,\"through\":[\"0x1400\"],\"why\":\"the register comes from gp");
            is(b, 2, "[]");
        });
        bench.test("W9 an address outside the memory gets no reference and is listed", b -> {
            function(b, addiGp(1, 0x1FFF), load(1, 1), RET);
            Bench.has(follow(b).get("gp_references_kept").toString(), "\"address\":\"0x82000\"");
            is(b, 1, "[]");
        });
        bench.test("W9 nothing is moved or added where code past the reset code writes gp", b -> {
            function(b, addiGp(1, 0x100), load(1, 0), 0x47D00080, RET); // sethi gp,0x80
            JsonObject answer = follow(b);
            Bench.check(!answer.has("gp_references"), answer.toString());
            is(b, 0, "[]");
            is(b, 1, "[]");
        });
        return bench;
    }

    /** The RAM gp points into, writable: the decompiler takes a read-only byte for a constant. */
    static void ram(Bench b) throws Exception {
        b.write("/v1/redecode", given -> {
            b.program.getMemory().createUninitializedBlock("ram", b.program.getAddressFactory().getDefaultAddressSpace().getAddress(0x80000), 0x2000, false).setWrite(true);
            return new JsonObject();
        }, new JsonObject());
    }

    /** `code` as a function at 0x1400, with no reference to data. */
    private static void function(Bench b, int... code) throws Exception {
        ram(b);
        int[] bytes = new int[code.length * 4];
        for (int each = 0; each < bytes.length; each++) bytes[each] = code[each / 4] >>> 24 - each % 4 * 8 & 0xFF;
        WriterCases.poke(b, 0x1400, bytes);
        b.owner("/v1/create/function", "createFunction", WriterCases.body("{'address': '0x1400', 'name': 'UsesPointer'}"));
        b.write("/v1/redecode", given -> {
            var references = b.program.getReferenceManager();
            for (int each = 0; each < code.length; each++) {
                for (var one : references.getReferencesFrom(WriterCases.at(b, 0x1400 + each * 4L))) {
                    if (!one.getReferenceType().isFlow()) references.delete(one);
                }
            }
            return new JsonObject();
        }, new JsonObject());
    }

    /** A reference the analysis made before gp was known. */
    private static void bare(Bench b, int instruction, long to) throws Exception {
        WriterCases.refer(b, 0x1400 + instruction * 4L, to, RefType.DATA, SourceType.ANALYSIS);
    }

    private static JsonObject follow(Bench b) throws Exception {
        return b.write("/v1/ec/reapply", given -> {
            JsonObject layout = WriterCases.body("{'startup': {'globalPointer': 524288, 'resetEntry': 4096}}");
            // The reset code ends before the function: 0x1000 to 0x1400.
            JsonObject answer = ApplyItEc.globalPointer(b.program, layout);
            ApplyItEc.gpPointers(b.program, layout, answer);
            return answer;
        }, new JsonObject());
    }

    private static void is(Bench b, int instruction, String expected) {
        String found = WriterCases.references(b, 0x1400 + instruction * 4L);
        Bench.check(found.equals(expected), "at " + instruction + ": " + found + ", not " + expected);
    }
}
