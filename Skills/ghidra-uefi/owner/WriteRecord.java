import java.io.File;
import java.nio.ByteBuffer;
import java.nio.channels.FileChannel;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.StandardCopyOption;
import java.nio.file.StandardOpenOption;
import java.time.Instant;
import java.time.temporal.ChronoUnit;
import java.util.ArrayList;
import java.util.List;
import java.util.Map;
import java.util.TreeMap;
import java.util.TreeSet;

import com.google.gson.JsonArray;
import com.google.gson.JsonElement;
import com.google.gson.JsonObject;
import com.google.gson.JsonParser;

/**
 * What a review wrote, beside the program (Design/TOOL_CONTRACTS.md §2.2, W1
 * to W3). Four files in the project's folder, each replaced as a whole and
 * flushed to the disk:
 *
 * - `write-record`: the writes since the last save. On purpose ahead of the
 *   program on the disk: what stands in it above the program's number was lost.
 * - `writes`: the program's number at the last save, for a reader with no owner.
 * - `writes-journal`: the saved writes no publish has read, each with its number.
 * - `writes-losses`: what earlier owners lost. The host tells it and keeps
 *   beside it which of them it told.
 *
 * No Ghidra here: the numbers are given.
 */
final class WriteRecord {
    static final String RECORD = "write-record", COUNT = "writes", JOURNAL = "writes-journal", LOSSES = "writes-losses";
    private static final String OLD_TYPES = "types-written";

    /** One counted write. */
    static final class Write {
        long number;
        String kind = "", holder = "";
        TreeSet<String> places = new TreeSet<>();
        TreeSet<String> types = new TreeSet<>();
        /** Its effect also lies outside the program: that part is not lost with it. */
        boolean outside;

        JsonObject json() {
            JsonObject out = new JsonObject();
            out.addProperty("number", number);
            out.addProperty("kind", kind);
            if (!holder.isEmpty()) out.addProperty("holder", holder);
            out.add("places", list(places));
            if (!types.isEmpty()) out.add("types", list(types));
            if (outside) out.addProperty("outside", true);
            return out;
        }

        static Write read(JsonObject from) {
            Write write = new Write();
            write.number = from.get("number").getAsLong();
            write.kind = from.get("kind").getAsString();
            if (from.has("holder")) write.holder = from.get("holder").getAsString();
            write.places.addAll(strings(from.get("places")));
            write.types.addAll(strings(from.get("types")));
            write.outside = from.has("outside") && from.get("outside").getAsBoolean();
            return write;
        }
    }

    private final File folder;
    /** This run of an owner: a loss is told apart from another by the record it was found in. */
    private final String run = java.util.UUID.randomUUID().toString();
    /** The writes since the last save, and those saved and unpublished, by number. */
    private final TreeMap<Long, Write> unsaved = new TreeMap<>(), saved = new TreeMap<>();
    /** An earlier build's list: places and kinds without numbers, all of them up to `earlierThrough`. */
    private final TreeMap<String, TreeMap<String, Long>> earlier = new TreeMap<>();
    private final TreeSet<String> earlierTypes = new TreeSet<>();
    private long earlierThrough;
    private boolean unwritten;
    private String failure;
    /** Until the start is settled: the program's number and why it is not. */
    private long opened;
    private String unsettled = "not opened";

    WriteRecord(File folder) { this.folder = folder; }

    // MARK: - The start

    /** The number the folder names, for a project whose program does not count yet. */
    long counted() {
        try {
            File file = file(COUNT);
            return file.isFile() ? Long.parseLong(Files.readString(file.toPath()).trim()) : 0;
        } catch (Exception error) {
            System.err.println("OWNER writes: " + error);
            return 0;
        }
    }

    /** The owner has opened a program that stands at `program`. */
    void open(long program) {
        opened = program;
        settle();
    }

    /** Why the module takes no writes, asked before each: tried again every time. */
    String refusal() {
        if (unsettled != null) settle();
        return unsettled;
    }

    /** What was lost put down first, and only then the numbers set back: cut off anywhere, the next start does the rest. */
    private void settle() {
        String at = LOSSES;
        try {
            unsaved.clear();
            saved.clear();
            earlier.clear();
            earlierTypes.clear();
            at = JOURNAL;
            readJournal();
            saved.tailMap(opened, false).clear();
            at = RECORD;
            JsonObject loss = null;
            if (file(RECORD).isFile()) {
                JsonObject record = object(RECORD);
                List<Write> lost = new ArrayList<>();
                for (Write write : writes(record)) {
                    if (write.number > opened) lost.add(write);
                    else saved.put(write.number, write);
                }
                long count = Math.max(lost.size(), record.get("number").getAsLong() - opened);
                if (count > 0) loss = loss(record.get("run").getAsString(), count, lost);
            } else if (counted() > opened) {
                // A build before the record: how many, and no places.
                loss = loss("count " + counted() + " over " + opened, counted() - opened, List.of());
            }
            at = LOSSES;
            if (loss != null) putDown(loss);
            at = JOURNAL;
            keepJournal();
            Files.deleteIfExists(file(OLD_TYPES).toPath());
            at = COUNT;
            replace(COUNT, Long.toString(opened));
            at = RECORD;
            keepRecord(opened);
            unsettled = null;
        } catch (Exception error) {
            unsettled = "the record of the module's writes cannot be kept (" + file(at) + ": " + error + ")";
            System.err.println("OWNER " + unsettled);
        }
    }

    private JsonObject loss(String id, long count, List<Write> lost) {
        JsonObject loss = new JsonObject();
        loss.addProperty("id", id);
        loss.addProperty("at", now());
        loss.addProperty("count", count);
        loss.add("writes", array(lost));
        return loss;
    }

    private void putDown(JsonObject loss) throws Exception {
        JsonArray all = file(LOSSES).isFile() ? object(LOSSES).getAsJsonArray("losses") : new JsonArray();
        for (JsonElement known : all) {
            if (known.getAsJsonObject().get("id").equals(loss.get("id"))) return;
        }
        all.add(loss);
        JsonObject out = new JsonObject();
        out.add("losses", all);
        replace(LOSSES, out.toString());
        System.out.println("OWNER LOST " + loss.get("at").getAsString() + ": " + loss.get("count")
            + " writes were not saved when the last owner ended");
    }

    // MARK: - While it runs

    /** A committed write, in memory until `flush`. A number already noted is the same write. */
    void note(Write write) {
        if (unsaved.containsKey(write.number) || saved.containsKey(write.number)) return;
        unsaved.put(write.number, write);
        unwritten = true;
    }

    /** Before an answer goes out: what was noted is on the disk. The reason when it is not. */
    String flush() {
        if (unwritten) {
            try {
                keepRecord(Math.max(opened, unsaved.isEmpty() ? 0 : unsaved.lastKey()));
                unwritten = false;
                failure = null;
            } catch (Exception error) {
                failure = file(RECORD) + ": " + error;
                System.err.println("OWNER record: " + failure);
            }
        }
        return failure;
    }

    /** The program is on the disk at `program`. The record is emptied last. */
    void saved(long program) {
        if (unsettled != null) return;
        opened = program;
        Map<Long, Write> now = unsaved.headMap(program, true);
        saved.putAll(now);
        now.clear();
        try {
            keepJournal();
            replace(COUNT, Long.toString(program));
            keepRecord(program);
            unwritten = false;
            failure = null;
        } catch (Exception error) {
            failure = "" + error;
            System.err.println("OWNER record after a save: " + error);
        }
    }

    /** A stored revision holds every write up to `number`. */
    void published(long number) {
        // An unread journal is not written over: the next publish clears it.
        if (unsettled != null) return;
        saved.headMap(number, true).clear();
        if (number >= earlierThrough) {
            earlier.clear();
            earlierTypes.clear();
        }
        try {
            keepJournal();
            if (!unsaved.isEmpty() && unsaved.firstKey() <= number) {
                unsaved.headMap(number, true).clear();
                keepRecord(Math.max(opened, unsaved.isEmpty() ? 0 : unsaved.lastKey()));
            }
        } catch (Exception error) {
            System.err.println("OWNER journal: " + error);
        }
    }

    // MARK: - What it says

    /** The unpublished writes by place, each place's kinds counted. */
    TreeMap<String, TreeMap<String, Long>> unpublished() {
        TreeMap<String, TreeMap<String, Long>> groups = new TreeMap<>();
        earlier.forEach((place, kinds) -> groups.put(place, new TreeMap<>(kinds)));
        for (TreeMap<Long, Write> each : List.of(saved, unsaved)) {
            for (Write write : each.values()) {
                for (String place : write.places) {
                    groups.computeIfAbsent(place, key -> new TreeMap<>()).merge(write.kind, 1L, Long::sum);
                }
            }
        }
        return groups;
    }

    /** Whether the review defined the type since its last publish (§16.1 L5). */
    boolean wroteType(String name) {
        if (earlierTypes.contains(name)) return true;
        for (TreeMap<Long, Write> each : List.of(saved, unsaved)) {
            for (Write write : each.values()) if (write.types.contains(name)) return true;
        }
        return false;
    }

    // MARK: - The files

    private File file(String name) { return new File(folder, name); }

    private void keepRecord(long number) throws Exception {
        JsonObject record = new JsonObject();
        record.addProperty("run", run);
        record.addProperty("number", number);
        record.add("writes", array(unsaved.values()));
        replace(RECORD, record.toString());
    }

    private void keepJournal() throws Exception {
        JsonObject out = new JsonObject();
        out.addProperty("form", 2);
        out.add("writes", array(saved.values()));
        if (!earlier.isEmpty() || !earlierTypes.isEmpty()) {
            JsonObject before = new JsonObject();
            before.addProperty("through", earlierThrough);
            before.add("groups", new com.google.gson.Gson().toJsonTree(earlier));
            before.add("types", list(earlierTypes));
            out.add("earlier", before);
        }
        replace(JOURNAL, out.toString());
    }

    private void readJournal() throws Exception {
        JsonObject kept = file(JOURNAL).isFile() ? object(JOURNAL) : new JsonObject();
        if (kept.has("form")) {
            for (Write write : writes(kept)) saved.put(write.number, write);
            if (!kept.has("earlier")) return;
            JsonObject before = kept.getAsJsonObject("earlier");
            earlierThrough = before.get("through").getAsLong();
            readGroups(before.getAsJsonObject("groups"));
            earlierTypes.addAll(strings(before.get("types")));
            return;
        }
        earlierThrough = opened;
        readGroups(kept);
        if (file(OLD_TYPES).isFile()) {
            earlierTypes.addAll(strings(JsonParser.parseString(Files.readString(file(OLD_TYPES).toPath()))));
        }
    }

    private void readGroups(JsonObject groups) {
        for (Map.Entry<String, JsonElement> group : groups.entrySet()) {
            TreeMap<String, Long> kinds = new TreeMap<>();
            for (Map.Entry<String, JsonElement> kind : group.getValue().getAsJsonObject().entrySet()) {
                kinds.put(kind.getKey(), kind.getValue().getAsLong());
            }
            earlier.put(group.getKey(), kinds);
        }
    }

    private JsonObject object(String name) throws Exception {
        return JsonParser.parseString(Files.readString(file(name).toPath())).getAsJsonObject();
    }

    private static List<Write> writes(JsonObject holder) {
        List<Write> out = new ArrayList<>();
        for (JsonElement each : holder.getAsJsonArray("writes")) out.add(Write.read(each.getAsJsonObject()));
        return out;
    }

    private void replace(String name, String text) throws Exception {
        File next = file(name + ".new");
        try (FileChannel out = FileChannel.open(next.toPath(), StandardOpenOption.CREATE, StandardOpenOption.WRITE,
                                                StandardOpenOption.TRUNCATE_EXISTING)) {
            ByteBuffer bytes = ByteBuffer.wrap(text.getBytes(StandardCharsets.UTF_8));
            while (bytes.hasRemaining()) out.write(bytes);
            out.force(true);
        }
        Files.move(next.toPath(), file(name).toPath(), StandardCopyOption.REPLACE_EXISTING, StandardCopyOption.ATOMIC_MOVE);
        flush(folder);
    }

    /** A file's bytes, or a folder's names, to the disk. */
    static void flush(File what) throws java.io.IOException {
        try (FileChannel channel = FileChannel.open(what.toPath(), StandardOpenOption.READ)) { channel.force(true); }
    }

    private static JsonArray array(Iterable<Write> writes) {
        JsonArray out = new JsonArray();
        for (Write write : writes) out.add(write.json());
        return out;
    }

    private static JsonArray list(Iterable<String> values) {
        JsonArray out = new JsonArray();
        for (String value : values) out.add(value);
        return out;
    }

    private static List<String> strings(JsonElement from) {
        List<String> out = new ArrayList<>();
        if (from != null && from.isJsonArray()) for (JsonElement each : from.getAsJsonArray()) out.add(each.getAsString());
        return out;
    }

    static String now() { return Instant.now().truncatedTo(ChronoUnit.SECONDS).toString(); }

    // MARK: - When to save

    /** W1: ten seconds after the first change not saved, or ten times what the last save took after it. */
    static final class Clock {
        static final long AFTER = 10_000;
        private long changed = -1, notBefore = Long.MIN_VALUE;
        /** Since when saves have failed, or null. */
        String failing;

        void changed(long now) { if (changed < 0) changed = now; }

        boolean due(long now) { return changed >= 0 && now >= changed + AFTER && now >= notBefore; }

        void saved(long began, long ended) {
            changed = -1;
            failing = null;
            notBefore = ended + 10 * (ended - began);
        }

        /** Tried again after another ten seconds. */
        void failed(long began, long ended) {
            changed = ended;
            if (failing == null) failing = now();
            notBefore = ended + 10 * (ended - began);
        }
    }
}
