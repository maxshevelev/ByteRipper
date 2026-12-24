import com.google.gson.JsonArray;
import com.google.gson.JsonObject;
import com.google.gson.JsonParser;

import java.io.File;
import java.nio.file.Files;

/** What a review wrote beside the program (`Design/TOOL_CONTRACTS.md` §2.2, W1 to W3): `WriteRecord`, on folders of its own. */
final class RecordCases {
    private RecordCases() { }

    static Bench cases() throws Exception {
        Bench bench = new Bench("x86:LE:64:default", 0x1000, new byte[0x1000], null);
        bench.test("W1 ten seconds after the first change, and further ones do not put it off", b -> {
            WriteRecord.Clock clock = new WriteRecord.Clock();
            Bench.check(!clock.due(1_000_000), "a save with nothing changed");
            clock.changed(1_000);
            clock.changed(9_000);
            Bench.check(!clock.due(10_999), "too early");
            Bench.check(clock.due(11_000), "late");
            clock.saved(11_000, 11_100);
            Bench.check(!clock.due(1_000_000), "saved, and due again");
        });
        bench.test("W1 after a slow save ten times as long is waited", b -> {
            WriteRecord.Clock clock = new WriteRecord.Clock();
            clock.changed(0);
            clock.saved(10_000, 13_000);
            clock.changed(13_500);
            Bench.check(!clock.due(42_999), "too early");
            Bench.check(clock.due(43_000), "late");
        });
        bench.test("W2 a save that failed is told and tried again", b -> {
            WriteRecord.Clock clock = new WriteRecord.Clock();
            clock.changed(0);
            clock.failed(10_000, 10_010);
            String since = clock.failing;
            Bench.check(since != null, "not told");
            Bench.check(!clock.due(20_000) && clock.due(20_110), "not tried again in ten seconds");
            clock.failed(20_110, 20_120);
            Bench.same(clock.failing, since);
            clock.saved(31_000, 31_010);
            Bench.same(clock.failing, null);
        });
        bench.test("W2 many saved and one lost: the lost one alone is named", b -> {
            File folder = folder();
            WriteRecord record = opened(folder, 0);
            for (int n = 1; n <= 20; n++) write(record, n, "rename_function", "0x" + n);
            record.saved(20);
            write(record, 21, "type", "module", "PORT");
            WriteRecord next = opened(folder, 20);
            JsonArray losses = losses(folder);
            Bench.same(losses.size(), 1);
            JsonObject loss = losses.get(0).getAsJsonObject();
            Bench.same(Bench.number(loss, "count"), 1);
            Bench.same(loss.get("writes"), "[{\"number\":21,\"kind\":\"type\",\"holder\":\"A\",\"places\":[\"module\"],\"types\":[\"PORT\"]}]");
            Bench.same(next.unpublished().size(), 20);
            Bench.check(!next.unpublished().containsKey("module") && !next.wroteType("PORT"), next.unpublished());
            // Told once: a third start finds nothing.
            opened(folder, 20);
            Bench.same(losses(folder).size(), 1);
        });
        bench.test("W2 killed between the save and the emptying of the record: nothing is lost", b -> {
            File folder = folder();
            WriteRecord record = opened(folder, 0);
            write(record, 1, "set_comment", "0x1");
            WriteRecord next = opened(folder, 1);
            Bench.same(losses(folder).size(), 0);
            Bench.same(next.unpublished(), "{0x1={set_comment=1}}");
        });
        bench.test("W2 cut off between the steps of the start: put down once, and settled", b -> {
            File folder = folder();
            WriteRecord record = opened(folder, 0);
            write(record, 1, "set_comment", "0x1");
            String before = read(folder, WriteRecord.RECORD);
            opened(folder, 0);
            // The loss is down and the record is not set back yet.
            Files.writeString(new File(folder, WriteRecord.RECORD).toPath(), before);
            WriteRecord next = opened(folder, 0);
            Bench.same(losses(folder).size(), 1);
            Bench.same(next.unpublished(), "{}");
            // The same number lost again is another loss, beside the first.
            write(next, 1, "set_comment", "0x2");
            opened(folder, 0);
            Bench.same(losses(folder).size(), 2);
        });
        bench.test("W2 a loss that cannot be put down leaves the numbers and refuses writes until it can", b -> {
            File folder = folder();
            write(opened(folder, 0), 1, "set_comment", "0x1");
            String before = read(folder, WriteRecord.RECORD);
            File blocked = new File(folder, WriteRecord.LOSSES + ".new");
            Bench.check(blocked.mkdir(), "no folder in the way");
            WriteRecord next = opened(folder, 0);
            Bench.has(next.refusal(), WriteRecord.LOSSES);
            Bench.same(read(folder, WriteRecord.RECORD), before);
            Bench.check(blocked.delete(), "still in the way");
            Bench.same(next.refusal(), null);
            Bench.same(losses(folder).size(), 1);
        });
        bench.test("W2 a record that cannot be written is said, and written at the next call that can", b -> {
            File folder = folder();
            WriteRecord record = opened(folder, 0);
            File blocked = new File(folder, WriteRecord.RECORD + ".new");
            Bench.check(blocked.mkdir(), "no folder in the way");
            record.note(one(1, "set_comment", "0x1"));
            Bench.has(record.flush(), WriteRecord.RECORD);
            Bench.has(record.flush(), WriteRecord.RECORD);
            Bench.check(blocked.delete(), "still in the way");
            Bench.same(record.flush(), null);
            opened(folder, 0);
            Bench.same(losses(folder).size(), 1);
        });
        bench.test("W2 a project of an earlier build: a loss without places, its list kept until the next publish", b -> {
            File folder = folder();
            Files.writeString(new File(folder, WriteRecord.COUNT).toPath(), "7");
            Files.writeString(new File(folder, WriteRecord.JOURNAL).toPath(), "{\"0x10\":{\"set_comment\":3}}");
            Files.writeString(new File(folder, "types-written").toPath(), "[\"OLD\"]");
            WriteRecord record = opened(folder, 5);
            Bench.same(Bench.number(losses(folder).get(0).getAsJsonObject(), "count"), 2);
            Bench.same(record.unpublished(), "{0x10={set_comment=3}}");
            WriteRecord next = opened(folder, 5);
            Bench.check(next.wroteType("OLD"), "the type of the review is forgotten");
            Bench.same(losses(folder).size(), 1);
            next.published(4);
            Bench.check(!next.unpublished().isEmpty(), "cut below its number");
            next.published(5);
            Bench.same(next.unpublished(), "{}");
        });
        bench.test("P6 a publish finished by another owner cuts the list at its number", b -> {
            File folder = folder();
            WriteRecord record = opened(folder, 0);
            write(record, 1, "set_comment", "0x1");
            record.saved(1);
            write(record, 2, "set_comment", "0x2");
            record.saved(2);
            write(record, 3, "set_comment", "0x3");
            WriteRecord next = opened(folder, 2);
            next.published(1);
            Bench.same(next.unpublished(), "{0x2={set_comment=1}}");
            Bench.same(opened(folder, 2).unpublished(), "{0x2={set_comment=1}}");
            Bench.same(read(folder, WriteRecord.COUNT), "2");
        });
        bench.test("W2 only a committed write is noted, with its number, types and reach", b -> {
            WriteRecord record = (WriteRecord) b.get("record");
            long before = b.writes();
            b.refused("unknown_type", x -> x.define("typedef struct _GOOD { int A; } GOOD; typedef struct _B { NO_SUCH B; } B;"));
            Bench.check(!record.wroteType("GOOD"), "a refused write is noted");
            b.define("typedef struct _KEPT { int A; } KEPT;");
            Bench.same(b.writes(), before + 1);
            Bench.check(record.wroteType("KEPT"), record.unpublished());
            long noted = record.unpublished().get("module").values().stream().mapToLong(Long::longValue).sum();
            b.define("typedef struct _KEPT { int A; } KEPT;");
            Bench.same(record.unpublished().get("module").values().stream().mapToLong(Long::longValue).sum(), noted);
        });
        return bench;
    }

    private static File folder() throws Exception {
        File folder = Files.createTempDirectory("record-cases-").toFile();
        folder.deleteOnExit();
        return folder;
    }

    private static WriteRecord opened(File folder, long program) {
        WriteRecord record = new WriteRecord(folder);
        record.open(program);
        return record;
    }

    private static WriteRecord.Write one(long number, String kind, String place, String... types) {
        WriteRecord.Write write = new WriteRecord.Write();
        write.number = number;
        write.kind = kind;
        write.holder = "A";
        write.places.add(place);
        write.types.addAll(java.util.List.of(types));
        return write;
    }

    private static void write(WriteRecord record, long number, String kind, String place, String... types) {
        record.note(one(number, kind, place, types));
        Bench.same(record.flush(), null);
    }

    private static String read(File folder, String name) throws Exception { return Files.readString(new File(folder, name).toPath()); }

    private static JsonArray losses(File folder) throws Exception {
        if (!new File(folder, WriteRecord.LOSSES).isFile()) return new JsonArray();
        return JsonParser.parseString(read(folder, WriteRecord.LOSSES)).getAsJsonObject().getAsJsonArray("losses");
    }
}
