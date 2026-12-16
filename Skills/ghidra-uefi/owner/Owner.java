// The Ghidra owner of one module (Design/GHIDRA_SHARED_PLAN.md §6): a
// long-lived headless Ghidra that holds one program of a kept project and
// serves the bridge (§7) on a loopback port.
//
// The reads; the writes of a review (phase 2a) — function and variable
// names with who made them and why, signatures, comments, data, types — each
// in a transaction of its own and only under the write lease; and publish,
// which saves the program if it changed, runs ExportCode on it in this
// process, harvests the review document (Harvest.java) and returns the
// artifact. The client stores both. Nothing here writes to the store, and
// nothing here runs a script a client names.
//
// How it is built and run is `GhidraHost`'s business: javac
// against every jar of the Ghidra install, then
//
//   java -cp <ghidra jars>:owner.jar Owner --project-dir D --project-name N
//        --program P --module SHA --project-id UUID [--types ARCHIVE.gdt]
//        [--review-types DIR] [--port 0] [--idle SECONDS]
//
// --review-types names the folder of the archives of types reviews define
// (`review-types-Ia32.gdt`, `review-types-X64.gdt`, §6.5): the owner reads a
// copy taken when it starts, and merges its own review's types in at publish.
//
// It prints `OWNER READY <port>` once it serves. The plain classpath and the
// DomainFile open are the two findings of phase 0 (plan §3): a class on the
// classpath of ghidra.Ghidra's own class loader cannot see Ghidra, and
// GhidraProject.openProgram keeps a standing transaction that one failed
// change turns into a lost session.

import com.google.gson.Gson;
import com.google.gson.GsonBuilder;
import com.google.gson.JsonArray;
import com.google.gson.JsonElement;
import com.google.gson.JsonObject;
import com.google.gson.JsonParser;
import com.sun.net.httpserver.HttpExchange;
import com.sun.net.httpserver.HttpServer;
import ghidra.GhidraApplicationLayout;
import ghidra.app.decompiler.DecompInterface;
import ghidra.app.decompiler.DecompileResults;
import ghidra.app.cmd.function.ApplyFunctionSignatureCmd;
import ghidra.app.script.GhidraState;
import ghidra.app.util.cparser.C.CParser;
import ghidra.app.util.cparser.C.CParserUtils;
import ghidra.app.script.ScriptControls;
import ghidra.base.project.GhidraProject;
import ghidra.framework.Application;
import ghidra.framework.HeadlessGhidraApplicationConfiguration;
import ghidra.framework.model.DomainFile;
import ghidra.program.model.address.Address;
import ghidra.program.model.address.AddressRange;
import ghidra.program.model.address.AddressRangeImpl;
import ghidra.program.model.address.AddressSet;
import ghidra.program.model.address.AddressSetView;
import ghidra.program.model.data.DataType;
import ghidra.program.model.data.DataTypeConflictHandler;
import ghidra.program.model.data.DataUtilities;
import ghidra.program.model.data.FileDataTypeManager;
import ghidra.program.model.data.FunctionDefinitionDataType;
import ghidra.program.model.listing.CodeUnit;
import ghidra.program.model.listing.CommentType;
import ghidra.program.model.listing.Data;
import ghidra.program.model.listing.DataIterator;
import ghidra.program.model.listing.Function;
import ghidra.program.model.listing.Instruction;
import ghidra.program.model.listing.InstructionIterator;
import ghidra.program.model.listing.Parameter;
import ghidra.program.model.listing.Program;
import ghidra.program.model.mem.MemoryBlock;
import ghidra.program.model.pcode.HighFunction;
import ghidra.program.model.pcode.HighFunctionDBUtil;
import ghidra.program.model.pcode.HighSymbol;
import ghidra.program.model.symbol.Reference;
import ghidra.program.model.symbol.ReferenceIterator;
import ghidra.program.model.symbol.SourceType;
import ghidra.program.model.symbol.Symbol;
import ghidra.program.model.util.StringPropertyMap;
import ghidra.util.data.DataTypeParser;
import ghidra.util.task.TaskMonitor;

import java.io.File;
import java.nio.channels.FileChannel;
import java.nio.channels.FileLock;
import java.nio.file.StandardCopyOption;
import java.nio.file.StandardOpenOption;
import java.io.OutputStream;
import java.io.PrintWriter;
import java.net.InetSocketAddress;
import java.net.URLDecoder;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.util.HashMap;
import java.util.Iterator;
import java.util.UUID;
import java.util.Map;
import java.util.concurrent.Executors;
import java.util.concurrent.TimeUnit;

public class Owner {
    static final int PROTOCOL = 1;
    /**
     * The jar this owner runs from, as its modification time in seconds: a
     * host compares it with the jar it would start now, and replaces an
     * owner that outlived a rebuild — a server restarted on new sources
     * while the owner ran on.
     */
    static final long BUILD = build();

    private static long build() {
        try {
            File jar = new File(Owner.class.getProtectionDomain().getCodeSource().getLocation().toURI());
            return jar.isFile() ? jar.lastModified() / 1000 : 0;
        } catch (Exception error) {
            return 0;
        }
    }

    private final Map<String, String> options;
    private GhidraProject project;
    private Program program;
    private DecompInterface decompiler;
    /** Where the C comes from: `decompiler`, and a second pass for a displacement Ghidra took for a module address. */
    private ExportCode.Decompilers decompilers;
    // The EDK2 archive the program was typed with, read-only: a type a
    // review names that the program does not hold yet comes from here.
    private FileDataTypeManager archive;
    // The types other reviews defined: a copy, so no owner ever holds the
    // shared archive open (§6.5), made again whenever the shared file changed
    // since — another module's publish or an applied proposal makes a new
    // version while this owner runs (`refreshReviewArchive`).
    private File reviewTypes;
    private File reviewTypesCopy;
    private FileDataTypeManager reviewArchive;
    private long reviewTypesModified = -1;
    private long reviewTypesLength = -1;
    private final Map<Address, DecompileResults> decompiled = new HashMap<>();
    private long decompiledAt = -1;
    /** The program's count of writes (`writes()`) beside the project, and the note of those lost. */
    private File writesFile;
    private File lostFile;
    /**
     * The writes since the last publish, by where they went (`unpublished()`):
     * group (a function's entry, an address outside any function, or
     * `module`) to kind to count. Kept in `writes-journal` beside the project
     * on every change, so an owner restart keeps it; a publish clears it.
     */
    private File journalFile;
    private final java.util.TreeMap<String, java.util.TreeMap<String, Long>> journal = new java.util.TreeMap<>();
    /** `journal` as the last export held it, until the host says that export is stored. */
    private java.util.TreeMap<String, java.util.TreeMap<String, Long>> journalExported;
    /** The kind and the places of the write in progress; null kind outside a request. */
    private String journalKind;
    private java.util.List<String> journalPlaces;
    private volatile long lastRequest = System.currentTimeMillis();
    // The write lease (§7.3): one holder at a time, renewed by every write.
    private String leaseToken;
    private String leaseHolder;
    /** A frame slot a refused rename showed keeps no name: first use, storage. */
    private Object[] refusedSlot;
    private long leaseExpires;
    private long leaseTtl;
    // The review document of the last publish, for GET /v1/review.
    private Harvest.Document published;
    private final Gson gson = new GsonBuilder().disableHtmlEscaping().setPrettyPrinting().create();

    Owner(Map<String, String> options) {
        this.options = options;
    }

    public static void main(String[] args) throws Exception {
        Map<String, String> options = new HashMap<>();
        for (int i = 0; i + 1 < args.length; i += 2) {
            if (!args[i].startsWith("--")) throw new IllegalArgumentException("unexpected " + args[i]);
            options.put(args[i].substring(2), args[i + 1]);
        }
        for (String required : new String[] {"project-dir", "project-name", "program", "module", "project-id"}) {
            if (!options.containsKey(required)) throw new IllegalArgumentException("--" + required + " is required");
        }
        new Owner(options).run();
    }

    /** How long each part of the start took, for the log: an open waits for all of them. */
    private final StringBuilder startParts = new StringBuilder();
    private long partBegan = System.nanoTime();

    private void partDone(String name) {
        long now = System.nanoTime();
        startParts.append(startParts.length() == 0 ? "" : ", ").append(name).append(' ')
                  .append((now - partBegan) / 1_000_000);
        partBegan = now;
    }

    private void run() throws Exception {
        Application.initializeApplication(new GhidraApplicationLayout(),
                                          new HeadlessGhidraApplicationConfiguration());
        partDone("Ghidra");
        project = GhidraProject.openProject(options.get("project-dir"), options.get("project-name"));
        DomainFile file = project.getProject().getProjectData().getFile("/" + options.get("program"));
        if (file == null) throw new IllegalStateException("no program " + options.get("program") + " in the project");
        program = (Program) file.getDomainObject(this, true, false, TaskMonitor.DUMMY);
        partDone("program");
        // The program's one-number addresses: an 8051 EC's banks and spaces.
        ExportCode.addressMap = ExportCode.AddressMap.of(program);
        decompiler = new DecompInterface();
        decompiler.setOptions(ExportCode.decompileOptions(program));
        decompiler.openProgram(program);
        decompilers = new ExportCode.Decompilers(program, decompiler);
        partDone("decompiler");
        if (options.containsKey("types")) {
            archive = FileDataTypeManager.openFileArchive(new File(options.get("types")), false);
        }
        if (options.containsKey("review-types")) {
            reviewTypes = new File(options.get("review-types"), "review-types-" + typeGroup() + ".gdt");
            repairSharedArchive();
            refreshReviewArchive();
        }
        partDone("type archives");
        // What the program held before anyone reviewed it — the loader's
        // comments, ApplyUefi's types — so a harvest holds only the review.
        int transaction = program.startTransaction("baseline");
        boolean recorded = false;
        try {
            recorded = Harvest.recordBaseline(program);
        } finally {
            program.endTransaction(transaction, recorded);
        }
        if (recorded) saveProgram("baseline");
        // Before the count starts: the program's function types get EFIAPI's
        // convention, which no review wrote (issue 4a9a4484).
        transaction = program.startTransaction("EFIAPI function types");
        int efiApi = 0;
        try {
            efiApi = efiApiFunctionTypes(program);
        } finally {
            program.endTransaction(transaction, efiApi > 0);
        }
        if (efiApi > 0) saveProgram("EFIAPI on " + efiApi + " function types");
        // An EDK2 enum the program took from an earlier archive takes the
        // values the current one gives its members (issue 33a286ab).
        transaction = program.startTransaction("EDK2 enum values");
        int enumValues = 0;
        try {
            enumValues = archive == null ? 0 : edk2EnumValues(program.getDataTypeManager(), archive, reviewWritten());
        } finally {
            program.endTransaction(transaction, enumValues > 0);
        }
        if (enumValues > 0) saveProgram("EDK2 values of " + enumValues + " enum members");
        // BOOLEAN as FALSE/TRUE and INT8 a signed byte, from an archive of
        // revision 5 on, in a program typed with an earlier one; UINT8 shown
        // in hex, which only a program can hold.
        transaction = program.startTransaction("EDK2 byte scalars");
        int scalars = 0;
        try {
            scalars = archive == null ? 0 : edk2ByteScalars(program.getDataTypeManager(), archive, reviewWritten());
            scalars += hexUint8(program);
        } finally {
            program.endTransaction(transaction, scalars > 0);
        }
        if (scalars > 0) saveProgram("EDK2 BOOLEAN, UINT8, INT8 (" + scalars + " types)");
        partDone("preparation" + (recorded || efiApi + enumValues + scalars > 0 ? " with its saves" : ""));
        ExportCode.analysisComments = Harvest.baselineComments(program);
        migrateLibraryStates();
        writesFile = new File(options.get("project-dir"), "writes");
        lostFile = new File(options.get("project-dir"), "writes-lost");
        settleWrites();
        journalFile = new File(options.get("project-dir"), "writes-journal");
        readJournal();

        int port = Integer.parseInt(options.getOrDefault("port", "0"));
        HttpServer server = HttpServer.create(new InetSocketAddress("127.0.0.1", port), 0);
        // One thread: every call sees the program between two changes, never
        // in the middle of one.
        server.setExecutor(Executors.newSingleThreadExecutor());
        server.createContext("/", this::handle);
        server.start();
        Runtime.getRuntime().addShutdownHook(new Thread(this::close));
        for (String name : new String[] { "TERM", "INT", "HUP" }) {
            sun.misc.Signal.handle(new sun.misc.Signal(name), signal -> {
                System.out.println("OWNER SIGNAL " + signal.getName());
                closeAndExit(server);
            });
        }
        long idle = Long.parseLong(options.getOrDefault("idle", "0"));
        if (idle > 0) {
            Executors.newSingleThreadScheduledExecutor().scheduleAtFixedRate(() -> {
                if (System.currentTimeMillis() - lastRequest > idle * 1000) {
                    System.out.println("OWNER IDLE");
                    closeAndExit(server);
                }
            }, idle, Math.max(1, idle / 4), TimeUnit.SECONDS);
        }
        // An expired lease saves what its holder changed; it does not publish:
        // there is no client to hand an artifact to (§5.4). Run on the server's
        // own thread, so it never lands in the middle of a change.
        Executors.newSingleThreadScheduledExecutor().scheduleAtFixedRate(() -> {
            server.getExecutor().execute(this::expireLease);
        }, 5, 5, TimeUnit.SECONDS);
        // A killed owner keeps only what it saved: a review that writes for an
        // hour between publishes loses minutes, not the hour (issue ed2c2d6c).
        Executors.newSingleThreadScheduledExecutor().scheduleAtFixedRate(() -> {
            server.getExecutor().execute(this::saveInWork);
        }, SAVE_EVERY_SECONDS, SAVE_EVERY_SECONDS, TimeUnit.SECONDS);
        partDone("the rest");
        System.out.println("OWNER STARTED in ms: " + startParts);
        System.out.println("OWNER READY " + server.getAddress().getPort());
        System.out.flush();
    }

    /**
     * Save first, exit after. Ghidra closes its files in a shutdown hook of its
     * own, and hooks run together: left to ours, the save lost that race about
     * every other time and the writes since the last save were gone. On the
     * server's thread, so it never lands in the middle of a change.
     */
    private void closeAndExit(HttpServer server) {
        server.getExecutor().execute(() -> {
            close();
            System.exit(0);
        });
    }

    /** Save what changed and let the program go: on stop, idle and a signal. */
    private synchronized void close() {
        try {
            if (program == null) return;
            if (program.isChanged()) saveProgram("owner");
            else sayOnDisk("CLOSES with nothing left to save");
            keepWrites();
            if (decompilers != null) decompilers.dispose();
            else if (decompiler != null) decompiler.dispose();
            if (archive != null) archive.close();
            if (reviewArchive != null) reviewArchive.close();
            if (reviewTypesCopy != null) reviewTypesCopy.delete();
            program.release(this);
            program = null;
            project.close();
        } catch (Exception error) {
            System.err.println("OWNER close: " + error);
        }
    }

    // MARK: - Requests

    private static final class Failure extends Exception {
        final int status;
        Failure(int status, String message) { super(message); this.status = status; }
    }

    private void handle(HttpExchange exchange) {
        lastRequest = System.currentTimeMillis();
        // Requests run one at a time, so the copy changes between them only.
        try {
            refreshReviewArchive();
        } catch (Exception error) {
            System.err.println("OWNER REVIEW TYPES not refreshed: " + error);
        }
        String method = exchange.getRequestMethod();
        String path = exchange.getRequestURI().getPath();
        Map<String, String> query = query(exchange.getRequestURI().getRawQuery());
        journalKind = method.equals("GET") ? null : journalKindOf(path, query);
        journalPlaces = null;
        try {
            if (method.equals("GET")) {
                if (path.equals("/v1/unpublished")) { json(exchange, 200, unpublished(query)); return; }
                if (path.equals("/v1/hello")) { json(exchange, 200, hello()); return; }
                if (path.equals("/v1/functions")) { json(exchange, 200, functions(query)); return; }
                if (path.equals("/v1/gaps")) { json(exchange, 200, gaps(query)); return; }
                if (path.startsWith("/v1/function/")) { json(exchange, 200, function(path.substring(13), query)); return; }
                if (path.startsWith("/v1/disassembly/")) { json(exchange, 200, disassembly(path.substring(16), query)); return; }
                if (path.equals("/v1/xrefs")) { json(exchange, 200, xrefs(query)); return; }
                if (path.equals("/v1/bytes")) { json(exchange, 200, bytes(query)); return; }
                if (path.equals("/v1/data")) { json(exchange, 200, data(query, false)); return; }
                if (path.equals("/v1/strings")) { json(exchange, 200, data(query, true)); return; }
                if (path.equals("/v1/review")) { review(exchange); return; }
                // What the program holds now, the analysis's own decisions
                // included: a carry from another build tells an item it would
                // write from one the program already has.
                if (path.equals("/v1/held")) { json(exchange, 200, Harvest.held(program)); return; }
                if (path.equals("/v1/library")) { json(exchange, 200, library()); return; }
                if (path.equals("/v1/stale-links")) { json(exchange, 200, staleLinks()); return; }
                if (path.equals("/v1/review/description")) { publishedDescription(exchange); return; }
                if (path.equals("/v1/description")) { json(exchange, 200, description(query)); return; }
                if (path.equals("/v1/interfaces")) { json(exchange, 200, interfaces()); return; }
                if (path.equals("/v1/groups")) { json(exchange, 200, groups()); return; }
                if (path.equals("/v1/records")) { json(exchange, 200, records(query)); return; }
                if (path.equals("/v1/guid-at")) { json(exchange, 200, guidAt(query)); return; }
                if (path.equals("/v1/type")) { json(exchange, 200, readType(query)); return; }
                if (path.equals("/v1/types")) { json(exchange, 200, types(query)); return; }
                if (path.equals("/v1/ec/image")) { json(exchange, 200, ecImage()); return; }
                if (path.equals("/v1/source/bytes")) { json(exchange, 200, sourceBytes()); return; }
            } else if (method.equals("DELETE") && path.equals("/v1/lease")) {
                json(exchange, 200, release(exchange));
                return;
            } else if (method.equals("POST")) {
                if (path.equals("/v1/publish")) { publish(exchange); return; }
                if (path.equals("/v1/published")) { json(exchange, 200, published()); return; }
                if (path.equals("/v1/lease")) { lease(exchange, body(exchange)); return; }
                // The registry's reads take a body (the keys) and write nothing.
                if (path.equals("/v1/facts")) {
                    json(exchange, 200, facts(OwnerCalls.FactsRequest.read(body(exchange))).json());
                    return;
                }
                if (path.equals("/v1/library/apply")) { json(exchange, 200, libraryApply(exchange)); return; }
                if (path.equals("/v1/library/release")) { json(exchange, 200, libraryRelease(exchange)); return; }
                if (path.equals("/v1/library/mark")) { json(exchange, 200, libraryMarkRequest(exchange)); return; }
                if (path.equals("/v1/settle")) { json(exchange, 200, settle(exchange)); return; }
                if (path.equals("/v1/types/merge")) { json(exchange, 200, typesMerge(exchange)); return; }
                if (path.equals("/v1/types/efiapi")) { json(exchange, 200, typesEfiApi(exchange)); return; }
                if (path.equals("/v1/types/drop")) { json(exchange, 200, typesDrop(exchange)); return; }
                if (path.equals("/v1/types/edk2enums")) { json(exchange, 200, typesEdk2Enums(exchange)); return; }
                if (path.equals("/v1/export")) { exportAgain(exchange); return; }
                JsonObject write = switch (path) {
                    case "/v1/rename/function" -> write(exchange, grouped(this::renameFunction, "functions"));
                    case "/v1/rename/label" -> write(exchange, this::renameLabel);
                    case "/v1/create/function" -> write(exchange, this::createFunction);
                    case "/v1/delete/function" -> write(exchange, this::deleteFunction);
                    case "/v1/set/flow" -> write(exchange, this::setFlow);
                    case "/v1/clear/locals" -> write(exchange, this::clearLocals);
                    case "/v1/merge/functions" -> write(exchange, this::mergeFunctions);
                    case "/v1/rename/variable" -> write(exchange, this::renameVariable);
                    case "/v1/rename/variables" -> batch(exchange, this::renameVariable);
                    case "/v1/set/comments" -> batch(exchange, this::setComment);
                    case "/v1/set/signature" -> write(exchange, this::setSignature);
                    case "/v1/set/comment" -> write(exchange, this::setComment);
                    case "/v1/set/data" -> write(exchange, grouped(this::setData, "variables"));
                    case "/v1/set/description" -> write(exchange, this::setDescription);
                    case "/v1/set/interfaces" -> write(exchange, this::setInterfaces);
                    case "/v1/set/group" -> write(exchange, this::setGroup);
                    case "/v1/set/record" -> write(exchange, this::setRecord);
                    case "/v1/uefi/retype" -> write(exchange, this::retypeUefi);
                    case "/v1/ec/reapply" -> write(exchange, this::ecReapply);
                    case "/v1/set/code-mode" -> write(exchange, this::setCodeMode);
                    case "/v1/redecode" -> write(exchange, this::redecode);
                    case "/v1/function/extend" -> write(exchange, this::extendFunction);
                    case "/v1/set/equate" -> write(exchange, grouped(this::setEquate, "types"));
                    case "/v1/preview/equate" -> setEquateInFunctions(previewBody(exchange));
                    case "/v1/library/candidate" -> write(exchange, this::libraryCandidate);
                    case "/v1/library/decline" -> write(exchange, this::libraryDecline);
                    case "/v1/type" -> write(exchange, grouped(this::addType, "types"));
                    case "/v1/save" -> write(exchange, body -> {
                        if (program.isChanged()) saveProgram("save");
                        JsonObject answer = identity();
                        answer.addProperty("saved", true);
                        return answer;
                    });
                    default -> null;
                };
                if (write != null) { json(exchange, 200, write); return; }
                if (path.equals("/v1/stop")) {
                    OwnerCalls.Stopping answer = new OwnerCalls.Stopping();
                    answer.stopping = true;
                    json(exchange, 200, answer.json());
                    new Thread(() -> { close(); System.exit(0); }).start();
                    return;
                }
            }
            throw new Failure(404, method + " " + path + " is not a call of this bridge");
        } catch (Failure failure) {
            error(exchange, failure.status, failure.getMessage());
        } catch (Exception error) {
            // An unexpected failure is the owner's bug: its stack goes to the
            // log, or a report of it can only be guessed at (issue f15e10c9).
            System.out.println("OWNER FAILED " + method + " " + path + ": " + error);
            for (StackTraceElement frame : error.getStackTrace()) System.out.println("    at " + frame);
            error(exchange, 500, error.toString());
        }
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
        String processor = program.getLanguage().getProcessor().toString();
        java.util.List<String> mine = new java.util.ArrayList<>();
        for (String each : line.split("\\+")) {
            int colon = each.indexOf(':');
            String owner = colon >= 0 ? each.substring(0, colon) : each.toLowerCase().startsWith("nds32-") ? "NDS32" : "x86";
            if (owner.equalsIgnoreCase(processor)) mine.add(colon < 0 ? each : each.substring(colon + 1));
        }
        return mine.isEmpty() ? null : String.join("+", mine);
    }

    /** The decompiler patch (stack-params-1), from its own marker; null on a stock install. */
    private static String decompilerPatch() {
        return patchMarker("byteripper-decompiler-patch");
    }

    private static String patchMarker(String name) {
        try {
            File marker = new File(Application.getInstallationDirectory().getFile(false), name);
            return marker.isFile() ? Files.readAllLines(marker.toPath()).get(0).trim() : null;
        } catch (Exception unreadable) {
            return null;
        }
    }

    private JsonObject hello() {
        OwnerCalls.Hello answer = new OwnerCalls.Hello();
        answer.module = options.get("module");
        answer.project = options.get("project-id");
        answer.program = program.getName();
        answer.language = program.getLanguageID().toString();
        answer.imageBase = hex(program.getImageBase());
        answer.protocol = (long) PROTOCOL;
        answer.schema = OwnerCalls.SCHEMA;
        answer.build = BUILD;
        answer.ghidra = Application.getApplicationVersion();
        answer.languagePatch = languagePatch();
        answer.decompilerPatch = decompilerPatch();
        answer.functions = (long) program.getFunctionManager().getFunctionCount();
        answer.changed = program.isChanged();
        answer.writes = writes();
        if (lostFile != null && lostFile.isFile()) {
            try {
                answer.writesLost = Files.readString(lostFile.toPath()).trim();
            } catch (Exception error) {
                System.err.println("OWNER lost: " + error);
            }
        }
        if (leaseToken != null) {
            answer.leaseHolder = leaseHolder;
            answer.leaseExpiresIn = Math.max(0, (leaseExpires - System.currentTimeMillis()) / 1000);
        }
        return answer.json();
    }

    /** What every answer is about. */
    private JsonObject identity() {
        JsonObject answer = new JsonObject();
        answer.addProperty("module", options.get("module"));
        answer.addProperty("project", options.get("project-id"));
        answer.addProperty("program", program.getName());
        answer.addProperty("language", program.getLanguageID().toString());
        answer.addProperty("image_base", hex(program.getImageBase()));
        return answer;
    }

    /** The names that say a review has not passed: Ghidra's placeholders. */
    private static final java.util.regex.Pattern PLACEHOLDER = java.util.regex.Pattern.compile(
        "^(param_\\d+|local_[0-9a-fA-F]+|[A-Za-z_][A-Za-z0-9_]*Var\\d+|extraout_[A-Z0-9]+"
        + "|in_[A-Z0-9]+|unaff_[A-Z0-9]+|undefined.*)$");

    private static boolean placeholder(String name) {
        return name != null && PLACEHOLDER.matcher(name).matches();
    }

    private static boolean undefined(DataType type) {
        if (type == null) return true;
        if (type instanceof ghidra.program.model.data.Undefined) return true;
        String name = type.getDisplayName();
        return name != null && name.startsWith("undefined");
    }

    /**
     * What a review has left in this function: parameters and locals Ghidra
     * still names itself or holds as `undefined`, and no plate comment. Null
     * when there are none — `filter=unfinished` and the finished-function bar
     * of the skill read this, one call each.
     */
    private JsonObject leftovers(Function function) {
        int parameters = 0, locals = 0, fragments = 0;
        JsonArray fragmentNames = new JsonArray();
        JsonArray localList = new JsonArray();
        for (Parameter parameter : function.getParameters()) {
            if (placeholder(parameter.getName()) || undefined(parameter.getDataType())) parameters++;
        }
        DecompileResults results = decompile(function);
        HighFunction high = results == null ? null : results.getHighFunction();
        if (high != null) {
            java.util.Set<String> known = new java.util.HashSet<>();
            Iterator<HighSymbol> symbols = high.getLocalSymbolMap().getSymbols();
            while (symbols.hasNext()) {
                HighSymbol symbol = symbols.next();
                known.add(symbol.getName());
                if (symbol.isParameter()) continue;
                if (symbol instanceof ghidra.program.model.pcode.EquateSymbol) continue;
                if (!placeholder(symbol.getName()) && !undefined(symbol.getDataType())) continue;
                // A register or `unique:` piece with a name Ghidra made up is
                // the decompiler splitting a value as a review types around
                // it, not a name the review missed.
                if (fragment(symbol.getStorage()) || ExportCode.unwrittenFrameSlot(symbol)
                        || ExportCode.refusedName(symbol)) {
                    fragments++;
                    fragmentNames.add(symbol.getName());
                } else {
                    locals++;
                    // Which one, so a review need not guess: a local named
                    // but still `undefined` counts as much as an unnamed one
                    // (issues 3eae8ad6, 3a8ce8e7).
                    JsonObject item = new JsonObject();
                    item.addProperty("name", symbol.getName());
                    DataType type = symbol.getDataType();
                    item.addProperty("type", type == null ? null : type.getDisplayName());
                    item.addProperty("storage", symbol.getStorage().toString());
                    Address first = symbol.getPCAddress();
                    item.addProperty("first_use", first == null ? null : hex(first));
                    item.addProperty("why", placeholder(symbol.getName()) ? "unnamed" : "untyped");
                    localList.add(item);
                }
            }
            // A placeholder the C prints that no symbol carries — a zero-hash
            // temporary, or one a stale symbol displaced — has no storage and
            // first use to be named by: it is a piece of the decompiler's, told
            // by its name, never a finished function's silence (issue bf1f1b38).
            if (results.getDecompiledFunction() != null) {
                String c = results.getDecompiledFunction().getC();
                c = c == null ? "" : c.replaceAll("(?s)/\\*.*?\\*/", " ").replaceAll("//[^\\n]*", " ");
                java.util.Set<String> printed = new java.util.TreeSet<>();
                java.util.regex.Matcher word = java.util.regex.Pattern.compile("(?<![A-Za-z0-9_])[A-Za-z_][A-Za-z0-9_]*").matcher(c);
                while (word.find()) {
                    String name = word.group();
                    if (!name.startsWith("param_") && !name.startsWith("undefined") && placeholder(name)
                        && !known.contains(name)) printed.add(name);
                }
                for (String name : printed) {
                    fragments++;
                    fragmentNames.add(name);
                }
            }
        }
        String plate = function.getComment();
        boolean noPlate = plate == null || plate.isBlank();
        if (parameters == 0 && locals == 0 && fragments == 0 && !noPlate) return null;
        JsonObject answer = new JsonObject();
        if (parameters > 0) answer.addProperty("params", parameters);
        if (locals > 0) {
            answer.addProperty("locals", locals);
            answer.add("local_list", localList);
        }
        if (fragments > 0) {
            answer.addProperty("fragments", fragments);
            answer.add("fragment_names", fragmentNames);
        }
        if (noPlate) answer.addProperty("no_plate", true);
        return answer;
    }

    /** A decompiler piece of a register or a `unique:` space, not a stored variable. */
    private static boolean fragment(ghidra.program.model.listing.VariableStorage storage) {
        if (storage == null) return false;
        if (storage.isRegisterStorage() || storage.isUniqueStorage() || storage.isHashStorage()) return true;
        // A value the decompiler split over two registers — `EDX:4,EAX:4` for a
        // 64-bit one — is that same piece: `isRegisterStorage()` is true of a
        // single register only, so without this such a temporary counted as a
        // local the review had missed and kept a finished function from `full`.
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

    /** A function a review has not passed: a placeholder parameter or local, or no plate. */
    private static boolean unfinished(JsonObject leftovers) {
        return leftovers.has("params") || leftovers.has("locals") || leftovers.has("no_plate");
    }

    private JsonObject item(Function function) {
        JsonObject item = new JsonObject();
        item.addProperty("entry", hex(function.getEntryPoint()));
        item.addProperty("name", function.getName());
        item.addProperty("name_source", function.getSymbol().getSource().toString());
        item.addProperty("size", function.getBody().getNumAddresses());
        item.addProperty("signature", function.getPrototypeString(false, false));
        addTags(item, function);
        return item;
    }

    /**
     * The functions, narrowed: `name_contains`, `address_from`/`address_to`
     * (their entries), `name_source` (a Ghidra `SourceType` such as
     * `USER_DEFINED`), `filter=unfinished` — the functions a review has not
     * passed — and `filter=fragments` — those with a decompiler's temporary a
     * review has not named or typed, which do not make a function unfinished
     * but still print in its C. Both decompile every function to see its
     * locals, and say how many they checked in `summary`.
     */
    private JsonObject functions(Map<String, String> query) throws Failure {
        int offset = integer(query, "offset", 0), limit = Math.min(integer(query, "limit", 500), 5000);
        String filter = query.getOrDefault("filter", "");
        if (!filter.isEmpty() && !filter.equals("unfinished") && !filter.equals("fragments")) {
            throw new Failure(400, "filter is \"unfinished\", \"fragments\" or left out");
        }
        boolean unfinished = filter.equals("unfinished");
        boolean withFragments = filter.equals("fragments");
        int fragmentsOnly = 0;
        String contains = query.get("name_contains");
        String source = query.get("name_source");
        Long from = query.containsKey("address_from") ? address(query.get("address_from")).getOffset() : null;
        Long to = query.containsKey("address_to") ? address(query.get("address_to")).getOffset() : null;
        JsonArray matched = new JsonArray();
        int scanned = 0;
        for (Function function : program.getFunctionManager().getFunctions(true)) {
            if (contains != null && !function.getName().toLowerCase(java.util.Locale.ROOT)
                    .contains(contains.toLowerCase(java.util.Locale.ROOT))) continue;
            if (source != null && !function.getSymbol().getSource().toString().equalsIgnoreCase(source)) continue;
            long entry = function.getEntryPoint().getOffset();
            if (from != null && entry < from) continue;
            if (to != null && entry > to) continue;
            // Counted inside the range and the name filters: `summary.functions`
            // is how many were checked, not the module's whole count.
            scanned++;
            JsonObject leftovers = unfinished || withFragments ? leftovers(function) : null;
            if (leftovers != null && !unfinished(leftovers) && leftovers.has("fragments")) fragmentsOnly++;
            if (unfinished && (leftovers == null || !unfinished(leftovers))) continue;
            if (withFragments && (leftovers == null || !leftovers.has("fragments"))) continue;
            JsonObject item = item(function);
            addLibraryMark(item, function);
            if (leftovers != null) item.add("leftovers", leftovers);
            matched.add(item);
        }
        int total = matched.size();
        int start = Math.min(offset, total), end = Math.min(start + limit, total);
        JsonArray page = new JsonArray();
        for (int index = start; index < end; index++) page.add(matched.get(index));
        JsonObject answer = identity();
        answer.add("functions", page);
        if (end < total) answer.addProperty("next", end);
        if (unfinished || withFragments) {
            JsonObject summary = new JsonObject();
            summary.addProperty("functions", scanned);
            summary.addProperty(filter, total);
            summary.addProperty("fragments_only", fragmentsOnly);
            answer.add("summary", summary);
        }
        return answer;
    }

    private static final java.util.regex.Pattern LINK =
        java.util.regex.Pattern.compile("\\[([^\\]\\n]+)\\]\\((0[xX][0-9A-Fa-f]+)\\)");
    private static final java.util.regex.Pattern DEFAULT_NAME =
        java.util.regex.Pattern.compile("(?:thunk_)?(?:FUN|LAB|SUB|DAT|PTR|UNK)_[0-9A-Fa-f]+");

    /**
     * Links in comments and the description whose text is a default name of
     * Ghidra's while the target now has a real one: a rename leaves them, and
     * the reader sees a name that no longer exists. Reported, not rewritten,
     * because a comment is its author's.
     */
    private JsonObject staleLinks() {
        JsonArray links = new JsonArray();
        ghidra.program.model.listing.Listing listing = program.getListing();
        ghidra.program.model.address.AddressIterator addresses =
            listing.getCommentAddressIterator(program.getMemory(), true);
        while (addresses.hasNext()) {
            Address at = addresses.next();
            for (CommentType kind : CommentType.values()) {
                addStaleLinks(links, listing.getComment(kind, at), hex(at), kind.name().toLowerCase(java.util.Locale.ROOT));
            }
        }
        addStaleLinks(links, Harvest.description(program), "description", "description");
        JsonObject answer = new JsonObject();
        answer.add("stale_links", links);
        return answer;
    }

    private void addStaleLinks(JsonArray links, String text, String at, String kind) {
        if (text == null) return;
        java.util.regex.Matcher link = LINK.matcher(text);
        while (link.find()) {
            if (!DEFAULT_NAME.matcher(link.group(1)).matches()) continue;
            Symbol target;
            try {
                target = program.getSymbolTable().getPrimarySymbol(address(link.group(2)));
            } catch (Failure notAnAddress) {
                continue;
            }
            if (target == null || target.getSource() == SourceType.DEFAULT
                || target.getName().equals(link.group(1))) continue;
            JsonObject item = new JsonObject();
            item.addProperty("at", at);
            item.addProperty("kind", kind);
            item.addProperty("text", link.group(1));
            item.addProperty("target", link.group(2));
            item.addProperty("name", target.getName());
            links.add(item);
        }
    }

    /** An operand that is a constant by itself, not part of a memory reference. */
    /**
     * Whether an instruction's immediate only moves the stack pointer — the
     * frame size of `push25 s0,0x10`, `pop25`, `sub esp,0x20` — and so names
     * no value: the instruction writes the stack pointer, and its p-code
     * carries the constant nowhere else. `push 0` stores the constant and
     * stays a value (issue 36dabe9a).
     */
    private boolean onlyAdjustsStack(Instruction instruction, ghidra.program.model.scalar.Scalar scalar) {
        ghidra.program.model.lang.Register stack = program.getCompilerSpec().getStackPointer();
        if (stack == null) return false;
        ghidra.program.model.pcode.PcodeOp[] pcode = instruction.getPcode();
        boolean writesStack = false;
        for (ghidra.program.model.pcode.PcodeOp op : pcode) {
            ghidra.program.model.pcode.Varnode out = op.getOutput();
            if (out != null && out.isRegister() && program.getRegister(out) != null && stack.contains(program.getRegister(out))) writesStack = true;
        }
        if (!writesStack) return false;
        java.util.Set<ghidra.program.model.pcode.Varnode> carried = new java.util.HashSet<>();
        for (ghidra.program.model.pcode.PcodeOp op : pcode) {
            boolean uses = false;
            for (ghidra.program.model.pcode.Varnode input : op.getInputs()) {
                if (input == null) continue;
                if (carried.contains(input)) { uses = true; break; }
                if (input.isConstant()) {
                    int size = input.getSize();
                    long mask = size >= 8 ? -1L : (1L << (size * 8)) - 1;
                    if ((input.getOffset() & mask) == (scalar.getUnsignedValue() & mask)
                        || (input.getOffset() & mask) == (scalar.getSignedValue() & mask)) {
                        if (op.getOpcode() != ghidra.program.model.pcode.PcodeOp.LOAD
                            && op.getOpcode() != ghidra.program.model.pcode.PcodeOp.STORE || input != op.getInput(0)) {
                            uses = true;
                            break;
                        }
                    }
                }
            }
            if (!uses) continue;
            ghidra.program.model.pcode.Varnode out = op.getOutput();
            if (out == null) return false;
            if (out.isUnique()) { carried.add(out); continue; }
            if (out.isRegister() && program.getRegister(out) != null && stack.contains(program.getRegister(out))) continue;
            return false;
        }
        return true;
    }

    private static boolean isImmediate(Instruction instruction, int index) {
        int type = instruction.getOperandType(index);
        return ghidra.program.model.lang.OperandType.isScalar(type)
            && !ghidra.program.model.lang.OperandType.isDynamic(type)
            && !ghidra.program.model.lang.OperandType.isAddress(type)
            && instruction.getScalar(index) != null;
    }

    /**
     * An immediate Ghidra took for an address: in an image based at zero a
     * small constant — an IHISI status 0x802B — equals some code address, and
     * the analysis gave the operand a DATA reference there, so the C prints
     * `&LAB_0000802b` (issue 7d8fd720). The operand is a constant by itself:
     * no memory operand, and every reference from it lands on its own value.
     * Named by a review, it is an immediate, and the reference goes.
     */
    private boolean immediateTakenForAddress(Instruction instruction, int index) {
        if (program.getImageBase().getOffset() >= 0x10000) return false;
        int type = instruction.getOperandType(index);
        ghidra.program.model.scalar.Scalar scalar = instruction.getScalar(index);
        if (scalar == null || !ghidra.program.model.lang.OperandType.isScalar(type)
            || ghidra.program.model.lang.OperandType.isDynamic(type)) return false;
        if (instruction.getDefaultOperandRepresentation(index).contains("[")) return false;
        ghidra.program.model.symbol.Reference[] references = instruction.getOperandReferences(index);
        if (references.length == 0) return false;
        for (ghidra.program.model.symbol.Reference reference : references) {
            if (!reference.isMemoryReference() || reference.getToAddress().getOffset() != scalar.getUnsignedValue()) {
                return false;
            }
        }
        return true;
    }

    /** The references `immediateTakenForAddress` saw, let go; how many. */
    private int dropFalseAddress(Instruction instruction, int index) {
        if (!immediateTakenForAddress(instruction, index)) return 0;
        ghidra.program.model.symbol.ReferenceManager manager = program.getReferenceManager();
        int dropped = 0;
        for (ghidra.program.model.symbol.Reference reference : instruction.getOperandReferences(index)) {
            manager.delete(reference);
            dropped++;
        }
        return dropped;
    }

    /**
     * The same value carried on in a register: the analysis follows `MOV
     * EAX,0x802b` into `MOV RAX,RBX` and `MOV ECX,EAX` and gives those a DATA
     * or PARAM reference to 0x802B too. While any reference is left, the
     * address keeps its label, and the decompiler prints the constant as
     * `&LAB_0000802b` whatever equate it has (issue 7d8fd720). In a function
     * where the value is named, in an image based at zero, a reference the
     * analysis made from a register operand to exactly that value goes.
     */
    private int dropCarriedAddress(Function function, long value) {
        if (function == null || program.getImageBase().getOffset() >= 0x10000) return 0;
        ghidra.program.model.symbol.ReferenceManager manager = program.getReferenceManager();
        int dropped = 0;
        InstructionIterator instructions = program.getListing().getInstructions(function.getBody(), true);
        while (instructions.hasNext()) {
            Instruction instruction = instructions.next();
            for (ghidra.program.model.symbol.Reference reference : instruction.getReferencesFrom()) {
                int index = reference.getOperandIndex();
                if (index < 0 || reference.getSource() != ghidra.program.model.symbol.SourceType.ANALYSIS
                    || !reference.isMemoryReference() || reference.getToAddress().getOffset() != value) continue;
                // A register by itself: `[RAX]` is a read through it, and its
                // READ of a device register is real.
                ghidra.program.model.symbol.RefType type = reference.getReferenceType();
                if (type != ghidra.program.model.symbol.RefType.DATA && type != ghidra.program.model.symbol.RefType.PARAM) continue;
                // An LEA computes its `[reg+disp]`, reads nothing: `LEA R8D,[RAX + 0x4]`
                // with RAX at 0x8010 is the status 0x8014 (issue 7a68b7e1).
                boolean computed = instruction.getMnemonicString().equalsIgnoreCase("LEA")
                    && instruction.getDefaultOperandRepresentation(index).contains("[");
                if (!computed && (!ghidra.program.model.lang.OperandType.isRegister(instruction.getOperandType(index))
                    || instruction.getScalar(index) != null
                    || instruction.getDefaultOperandRepresentation(index).contains("["))) continue;
                manager.delete(reference);
                dropped++;
            }
        }
        return dropped;
    }

    /**
     * One name on a value wherever `functions` hold it as an immediate operand.
     * Only an immediate: a value by itself would also match a displacement or
     * an address. An operand that already has another name keeps it and is
     * listed in `skipped`, since a value like 4 means different things. The
     * value held another way, as an address, is listed in `not_immediate`: it
     * is there, and it is not what this names.
     */
    private JsonObject setEquateInFunctions(JsonObject body) throws Exception {
        if (body.has("address")) throw new Failure(400, "give `functions` or `address`, not both");
        if (body.has("operand")) throw new Failure(400, "`functions` finds the operands: it takes no `operand`");
        String name = required(body, "name");
        if (name.isEmpty()) throw new Failure(400, "`functions` names a value; removing is per `address`");
        String valueText = required(body, "value");
        long value;
        value = immediateValue(valueText);
        java.util.List<Function> functions = new java.util.ArrayList<>();
        for (com.google.gson.JsonElement item : body.getAsJsonArray("functions")) {
            functions.add(functionAt(item.getAsString()));
        }
        boolean dryRun = body.has("dry_run") && body.get("dry_run").getAsBoolean();
        JsonArray applied = new JsonArray();
        JsonArray skipped = new JsonArray();
        JsonArray notImmediate = new JsonArray();
        JsonArray stackAdjust = new JsonArray();
        int droppedReferences = 0;
        ghidra.program.model.symbol.EquateTable table = program.getEquateTable();
        for (Function function : functions) {
            InstructionIterator instructions = program.getListing().getInstructions(function.getBody(), true);
            while (instructions.hasNext()) {
                Instruction instruction = instructions.next();
                for (int index = 0; index < instruction.getNumOperands(); index++) {
                    ghidra.program.model.scalar.Scalar scalar = instruction.getScalar(index);
                    if (scalar == null || !holds(scalar, value)) continue;
                    Address at = instruction.getAddress();
                    // Before the immediates: the analysis can take a frame's
                    // size 0 for an address in an image based at zero.
                    if (onlyAdjustsStack(instruction, scalar)) {
                        JsonObject item = new JsonObject();
                        item.addProperty("address", hex(at));
                        item.addProperty("operand", index);
                        item.addProperty("text", instruction.toString());
                        stackAdjust.add(item);
                        continue;
                    }
                    if (!isImmediate(instruction, index) && !immediateTakenForAddress(instruction, index)) {
                        JsonObject item = new JsonObject();
                        item.addProperty("address", hex(at));
                        item.addProperty("operand", index);
                        item.addProperty("text", instruction.toString());
                        notImmediate.add(item);
                        continue;
                    }
                    String held = null;
                    for (ghidra.program.model.symbol.Equate equate : table.getEquates(at, index)) {
                        if (!equate.getDisplayName().equals(name)) held = equate.getDisplayName();
                    }
                    if (held != null) {
                        JsonObject item = new JsonObject();
                        item.addProperty("address", hex(at));
                        item.addProperty("name", held);
                        skipped.add(item);
                        continue;
                    }
                    JsonObject item = new JsonObject();
                    item.addProperty("address", hex(at));
                    item.addProperty("text", instruction.toString());
                    applied.add(item);
                    if (dryRun) continue;
                    JsonObject one = body.deepCopy();
                    one.remove("functions");
                    one.remove("dry_run");
                    one.addProperty("address", hex(at));
                    one.addProperty("operand", index);
                    JsonElement count = applyEquate(one).get("address_references_dropped");
                    if (count != null) droppedReferences += count.getAsInt();
                }
            }
            // Named in these functions, the value is no address in any of them,
            // even one that only computes it (issue 7a68b7e1).
            if (!dryRun) droppedReferences += dropCarriedAddress(function, value);
        }
        JsonObject answer = identity();
        answer.addProperty("name", name);
        answer.addProperty("value", valueText);
        answer.addProperty("functions", functions.size());
        if (dryRun) answer.addProperty("dry_run", true);
        answer.add("applied", applied);
        answer.add("skipped", skipped);
        if (notImmediate.size() > 0) answer.add("not_immediate", notImmediate);
        // An immediate that only sizes the stack frame names no value.
        if (stackAdjust.size() > 0) answer.add("stack_adjust", stackAdjust);
        if (droppedReferences > 0) answer.addProperty("address_references_dropped", droppedReferences);
        return answer;
    }

    /**
     * Every comment in the function's body, by address and kind: what a re-read
     * of the C is checked against, since a stale step comment shows nowhere else.
     */
    private JsonArray commentsIn(Function function) {
        JsonArray comments = new JsonArray();
        ghidra.program.model.listing.Listing listing = program.getListing();
        ghidra.program.model.address.AddressIterator addresses =
            listing.getCommentAddressIterator(function.getBody(), true);
        while (addresses.hasNext()) {
            Address at = addresses.next();
            for (CommentType kind : CommentType.values()) {
                String text = listing.getComment(kind, at);
                if (text == null || text.isBlank()) continue;
                JsonObject item = new JsonObject();
                item.addProperty("address", hex(at));
                item.addProperty("kind", kind.name().toLowerCase(java.util.Locale.ROOT));
                item.addProperty("text", text);
                comments.add(item);
            }
        }
        return comments;
    }

    /**
     * The gaps: spans of executable memory between neighbouring function
     * bodies that hold anything but padding. The analysis cuts a function
     * where a reference points — a call, a jump, an entry point — so a body
     * registered in a table, or reached by nothing at all, is left unclaimed:
     * 21 bodies in a 64-bit DXE driver whose analysis cut 535. A review starts
     * from this list rather than screening the gaps one at a time.
     *
     * Each entry says where the span lies, how long it is, where its first
     * non-padding byte is and what it is, and what refers into the span.
     * `verdict` carries the two signals a screen cannot do without: `body` —
     * a data reference lands in the span, so something registered it,
     * whatever its first bytes look like (`0x4F0C`: `MOV [RSP+8],RDI`, no
     * push, no frame, no stack subtraction); `tail` — nothing refers to it
     * and the body before it runs into it over padding, so it is that body's
     * tail and belongs with it, not in a function of its own.
     */
    private JsonObject gaps(Map<String, String> query) throws Failure {
        int offset = integer(query, "offset", 0), limit = Math.min(integer(query, "limit", 200), 2000);
        java.util.List<AddressRange> spans = new java.util.ArrayList<>();
        AddressSet covered = new AddressSet();
        for (Function function : program.getFunctionManager().getFunctions(true)) {
            if (function.isExternal()) continue;
            for (AddressRange range : function.getBody().getAddressRanges()) covered.add(range);
        }
        for (MemoryBlock block : program.getMemory().getBlocks()) {
            if (!block.isExecute() || !block.isInitialized()) continue;
            AddressSetView inside = covered.intersect(new AddressSet(block.getStart(), block.getEnd()));
            Address cursor = block.getStart();
            for (AddressRange range : inside.getAddressRanges()) {
                if (cursor.compareTo(range.getMinAddress()) < 0) {
                    spans.add(new AddressRangeImpl(cursor, range.getMinAddress().previous()));
                }
                cursor = range.getMaxAddress().next();
                if (cursor == null) break;
            }
            if (cursor != null && cursor.compareTo(block.getEnd()) <= 0) {
                spans.add(new AddressRangeImpl(cursor, block.getEnd()));
            }
        }
        spans.sort(java.util.Comparator.comparing(AddressRange::getMinAddress));

        // One pass over every reference, indexed by where it points: the
        // reference iterator is ordered by the address a reference is made
        // from, so walking it per span would read the wrong end.
        int[] all = new int[spans.size()], data = new int[spans.size()], code = new int[spans.size()];
        java.util.List<java.util.List<String>> targets = new java.util.ArrayList<>();
        for (int index = 0; index < spans.size(); index++) targets.add(new java.util.ArrayList<>());
        ReferenceIterator references = program.getReferenceManager().getReferenceIterator(program.getMinAddress());
        while (references.hasNext()) {
            Reference reference = references.next();
            int index = indexOf(spans, reference.getToAddress());
            if (index < 0) continue;
            // A reference a body makes inside itself says nothing about the
            // span: only what points in from outside does.
            if (spans.get(index).contains(reference.getFromAddress())) continue;
            // The image's headers say where its sections start: not a table
            // that registers a body.
            MemoryBlock from = program.getMemory().getBlock(reference.getFromAddress());
            if (from != null && "Headers".equals(from.getName())) continue;
            all[index]++;
            // Something reading a datum that already has its type: not a body.
            if (reference.getReferenceType().isData()
                && program.getListing().getDefinedDataContaining(reference.getToAddress()) != null) continue;
            if (reference.getReferenceType().isData()) {
                data[index]++;
                if (targets.get(index).size() < 8) targets.get(index).add(hex(reference.getToAddress()));
            } else if (reference.getReferenceType().isCall() || reference.getReferenceType().isJump()) {
                code[index]++;
            }
        }

        java.util.List<JsonObject> found = new java.util.ArrayList<>();
        for (int index = 0; index < spans.size(); index++) {
            JsonObject gap = gap(spans.get(index), all[index], data[index], code[index], targets.get(index));
            if (gap != null) found.add(gap);
        }
        int total = found.size();
        int start = Math.min(offset, total), end = Math.min(start + limit, total);
        JsonArray page = new JsonArray();
        for (int index = start; index < end; index++) page.add(found.get(index));
        JsonObject answer = identity();
        answer.addProperty("count", total);
        answer.add("gaps", page);
        if (end < total) answer.addProperty("next", end);
        return answer;
    }

    /** The span holding `address`, or -1: the spans are sorted and apart. */
    private static int indexOf(java.util.List<AddressRange> spans, Address address) {
        int low = 0, high = spans.size() - 1;
        while (low <= high) {
            int middle = (low + high) >>> 1;
            AddressRange span = spans.get(middle);
            if (address.compareTo(span.getMinAddress()) < 0) high = middle - 1;
            else if (address.compareTo(span.getMaxAddress()) > 0) low = middle + 1;
            else return middle;
        }
        return -1;
    }

    /** One span between bodies, or null when it holds nothing but padding. */
    private JsonObject gap(AddressRange span, int all, int dataReferences, int codeReferences,
                           java.util.List<String> targets) {
        if (span.getLength() <= 0 || isPadding(span)) return null;
        Address first = span.getMinAddress();
        while (first.compareTo(span.getMaxAddress()) <= 0 && isPaddingByte(first)) first = first.next();
        if (first == null || first.compareTo(span.getMaxAddress()) > 0) return null;
        byte[] head = new byte[(int) Math.min(span.getMaxAddress().subtract(first) + 1, 16)];
        StringBuilder text = new StringBuilder();
        try {
            program.getMemory().getBytes(first, head);
            for (int index = 0; index < head.length; index++) {
                if (index > 0) text.append(' ');
                text.append(String.format("%02X", head[index] & 0xFF));
            }
        } catch (Exception error) {
            return null;
        }
        JsonObject gap = new JsonObject();
        gap.addProperty("start", hex(span.getMinAddress()));
        // Half-open, as every range the server gives: the byte after the span.
        gap.addProperty("end", "0x" + Long.toHexString(ExportCode.linear(span.getMinAddress()) + span.getLength()).toUpperCase());
        gap.addProperty("size", (int) Math.min(span.getLength(), Integer.MAX_VALUE));
        gap.addProperty("first_non_padding", hex(first));
        gap.addProperty("first_bytes", text.toString());
        gap.addProperty("instruction", program.getListing().getInstructionAt(first) != null);
        gap.addProperty("defined_data", program.getListing().getDefinedDataContaining(first) != null);
        JsonObject counts = new JsonObject();
        counts.addProperty("all", all);
        counts.addProperty("data", dataReferences);
        counts.addProperty("code", codeReferences);
        gap.add("references", counts);
        if (!targets.isEmpty()) {
            JsonArray list = new JsonArray();
            for (String target : targets) list.add(target);
            gap.add("reference_targets", list);
            // Where a table points: the address to make a function at when the
            // gap is a registered body.
            gap.addProperty("body_at", targets.get(0));
        }
        boolean runsInto = runsInto(first);
        gap.addProperty("preceded_by_body", runsInto);
        String verdict;
        if (dataReferences > 0) verdict = "body";
        else if (all > 0 && codeReferences == 0) verdict = "data";
        else if (all == 0 && runsInto) verdict = "tail";
        else if (all == 0) verdict = "unclaimed";
        else verdict = "referenced";
        gap.addProperty("verdict", verdict);
        return gap;
    }

    /**
     * Whether the body before `address` runs into it: the last instruction
     * before it, padding set aside, falls through and is the last of a
     * function.
     */
    private boolean runsInto(Address address) {
        Address cursor = address.previous();
        while (cursor != null && isPaddingByte(cursor)) cursor = cursor.previous();
        if (cursor == null) return false;
        Instruction last = program.getListing().getInstructionContaining(cursor);
        if (last == null || !last.getMaxAddress().equals(cursor)) return false;
        if (last.getFlowType().isJump() || last.getFlowType().isTerminal()) return false;
        return program.getFunctionManager().getFunctionContaining(cursor) != null;
    }

    /** Whether one byte is padding: zero, 0xFF, and on x86 int3 or nop. */
    private boolean isPaddingByte(Address address) {
        try {
            return isPaddingValue(program.getMemory().getByte(address));
        } catch (Exception error) {
            return false;
        }
    }

    /**
     * Zero and 0xFF fill every processor's gaps; 0xCC (int3) and 0x90 (nop)
     * only x86's. On the 8051 0x90 is MOV DPTR,#imm16 (issue 2c4ea98e), and
     * NDS32 code holds either byte anywhere.
     */
    private boolean isPaddingValue(byte value) {
        if (value == 0x00 || value == (byte) 0xFF) return true;
        return (value == (byte) 0xCC || value == (byte) 0x90)
            && "x86".equalsIgnoreCase(program.getLanguage().getProcessor().toString());
    }

    /** Whether every byte of the span is padding. */
    private boolean isPadding(AddressRange span) {
        long length = span.getLength();
        // A span too large to read is reported rather than tested: a module's
        // executable memory is far below this, and a silent skip would hide it.
        if (length > (16L << 20)) return false;
        byte[] bytes = new byte[(int) length];
        try {
            program.getMemory().getBytes(span.getMinAddress(), bytes);
        } catch (Exception error) {
            return false;
        }
        for (byte value : bytes) {
            if (!isPaddingValue(value)) return false;
        }
        return true;
    }

    /**
     * One function. `summary=1` leaves the decompiled C and the equates out —
     * signature, parameters, locals, plate comment and what is left to name —
     * for walking a module without its text.
     */
    private JsonObject function(String text, Map<String, String> query) throws Failure {
        boolean summary = "1".equals(query.get("summary")) || "true".equals(query.get("summary"));
        boolean explain = "1".equals(query.get("explain")) || "true".equals(query.get("explain"));
        Function function = functionAt(text);
        JsonObject answer = identity();
        answer.addProperty("entry", hex(function.getEntryPoint()));
        answer.addProperty("name", function.getName());
        answer.addProperty("name_source", function.getSymbol().getSource().toString());
        addLibraryMark(answer, function);
        answer.addProperty("signature", function.getPrototypeString(false, false));
        addTags(answer, function);
        JsonObject proposed = libraryCandidate(function);
        if (proposed != null) answer.add("library_candidate", proposed);
        StringPropertyMap signatureReasons =
            program.getUsrPropertyManager().getStringPropertyMap(Harvest.SIGNATURE_REASON);
        String signatureReason = signatureReasons == null ? null : signatureReasons.getString(function.getEntryPoint());
        if (signatureReason != null) answer.addProperty("signature_reason", signatureReason);
        StringPropertyMap nameReasons = program.getUsrPropertyManager().getStringPropertyMap(Harvest.REASON);
        String nameReason = nameReasons == null ? null : nameReasons.getString(function.getEntryPoint());
        if (nameReason != null) answer.addProperty("name_reason", nameReason);
        answer.addProperty("calling_convention", function.getCallingConventionName());
        // A function that never returns: its callers' C stops at the call.
        if (function.hasNoReturn()) answer.addProperty("no_return", true);
        // The bytes it takes off the stack as it returns, which every
        // caller's C is built from: said when there are any.
        if (function.getStackPurgeSize() != 0) answer.addProperty("stack_purge", function.getStackPurgeSize());
        JsonArray keptRegisters = keptRegisters(function);
        if (keptRegisters != null) answer.add("unaffected_kept", keptRegisters);
        String plate = function.getComment();
        if (plate != null && !plate.isBlank()) answer.addProperty("plate", plate);
        answer.add("comments", commentsIn(function));
        JsonArray parameters = new JsonArray();
        for (Parameter parameter : function.getParameters()) {
            JsonObject item = new JsonObject();
            item.addProperty("ordinal", parameter.getOrdinal());
            item.addProperty("name", parameter.getName());
            item.addProperty("type", parameter.getDataType().getDisplayName());
            item.addProperty("storage", parameter.getVariableStorage().toString());
            parameters.add(item);
        }
        answer.add("parameters", parameters);
        DecompileResults results = decompile(function);
        HighFunction high = results == null ? null : results.getHighFunction();
        JsonArray locals = new JsonArray();
        if (high != null) {
            Iterator<HighSymbol> symbols = high.getLocalSymbolMap().getSymbols();
            while (symbols.hasNext()) {
                HighSymbol symbol = symbols.next();
                if (symbol.isParameter()) continue;
                // An equate's name lives in the local map too: it is a constant, not a local.
                if (symbol instanceof ghidra.program.model.pcode.EquateSymbol) continue;
                // An unnamed temporary of the decompiler's (`HASH:00000000:1`)
                // can be one symbol over many values — each read of a port in
                // a read-modify-write — and naming it names one of them. Each
                // is listed by where it is written, so one `items` call names
                // them all (issue cf7016bd).
                java.util.Collection<Address> starts = tempPieces(high, symbol).keySet();
                final java.util.Collection<Address> starts0 = starts;
                // A named temporary still holding values the decompiler merged
                // into it by type alone — named before a name took the value's
                // type with it — is listed by each of them too: each can take
                // a name of its own (issue d132224e).
                if (starts.size() < 2 && symbol.getStorage().isHashStorage() && !placeholder(symbol.getName())) {
                    java.util.TreeMap<Address, ghidra.program.model.pcode.Varnode> held =
                        valueWebs(high, symbol.getHighVariable()).starts();
                    if (held.size() >= 2) starts = held.keySet();
                }
                final java.util.Collection<Address> group = starts;
                if (starts.size() < 2) starts = java.util.Collections.singletonList(symbol.getPCAddress());
                for (Address first : starts) {
                JsonObject item = new JsonObject();
                item.addProperty("name", symbol.getName());
                DataType type = symbol.getDataType();
                item.addProperty("type", type == null ? null : type.getDisplayName());
                item.addProperty("storage", symbol.getStorage().toString());
                item.addProperty("first_use", first == null ? null : hex(first));
                // A value a named temporary took in by type, not its own.
                if (group != starts0 && !first.equals(symbol.getPCAddress())) item.addProperty("joined", true);
                // Ghidra's names for unnamed locals renumber when another is
                // named; a client addresses a local by storage and first use.
                // A name Ghidra still made up is not one — typing a local
                // alone leaves it unnamed, and `leftovers` agrees.
                item.addProperty("named", symbol.getSymbol() != null && !placeholder(symbol.getName()));
                String unnameable = unnameableReason(symbol);
                if (unnameable != null) {
                    item.addProperty("nameable", false);
                    item.addProperty("nameable_reason", unnameable);
                }
                locals.add(item);
                }
            }
        }
        answer.add("locals", locals);
        // A thunk's locals are its target's: nothing to name here, and no
        // leftover a review owes.
        JsonObject leftovers = function.isThunk() ? null : leftovers(function);
        if (leftovers != null) answer.add("leftovers", leftovers);
        if (function.isThunk() && function.getThunkedFunction(true) != null) {
            Function target = function.getThunkedFunction(true);
            JsonObject thunk = new JsonObject();
            thunk.addProperty("entry", hex(target.getEntryPoint()));
            thunk.addProperty("name", target.getName());
            answer.add("thunk_of", thunk);
        }
        if (!summary) {
            answer.add("equates", equatesIn(function));
            answer.addProperty("c", results != null && results.getDecompiledFunction() != null
                               ? ExportCode.indentedC(function, results) : null);
            JsonArray dataComments = dataCommentsOf(function);
            if (dataComments.size() > 0) answer.add("data_comments", dataComments);
        }
        if (results != null && !results.decompileCompleted()) {
            answer.addProperty("decompile_error", results.getErrorMessage());
            answer.add("suspects", decompileSuspects(function));
            if (explain) answer.add("explained", explainDecompileFailure(function));
        }
        return answer;
    }

    /**
     * The referenced data whose applied type stands between this body and its
     * C. Each datum is let go in turn and the function decompiled again inside
     * a transaction that is rolled back; the ones after which the C comes out
     * are named. A `PTRSUB off of non structured pointer type` is the printer
     * building a cast around one of them — a correctly typed global included —
     * and naming it turns a hand bisect of a long body into one call.
     *
     * Nothing is kept: every change is rolled back, and each answer says
     * whether the datum was found as it was afterwards; a rollback that did not
     * take stops the walk rather than report a program it did not leave.
     */
    private JsonArray explainDecompileFailure(Function function) {
        JsonArray unblocked = new JsonArray();
        java.util.LinkedHashMap<Address, Data> targets = new java.util.LinkedHashMap<>();
        InstructionIterator code = program.getListing().getInstructions(function.getBody(), true);
        while (code.hasNext()) {
            Instruction instruction = code.next();
            for (Reference reference : instruction.getReferencesFrom()) {
                Address to = reference.getToAddress();
                if (!to.isMemoryAddress()) continue;
                Data data = program.getListing().getDataAt(to);
                if (data == null || data.getDataType() == null) continue;
                targets.putIfAbsent(to, data);
            }
        }
        int tried = 0;
        for (java.util.Map.Entry<Address, Data> entry : targets.entrySet()) {
            if (tried++ >= 120) break;
            Address target = entry.getKey();
            Data data = entry.getValue();
            DataType original = data.getDataType();
            int length = Math.max(data.getLength(), 1);
            long before = program.getModificationNumber();
            int transaction = program.startTransaction("explain " + hex(target));
            boolean completed = false;
            try {
                program.getListing().clearCodeUnits(target, target.add(length - 1), false);
                completed = decompilesWithC(function);
            } catch (Exception error) {
                completed = false;
            } finally {
                endTransaction(transaction, false, before);
            }
            Data restored = program.getListing().getDataAt(target);
            boolean intact = restored != null && restored.getDataType() != null
                && restored.getDataType().getPathName().equals(original.getPathName());
            if (completed) {
                JsonObject item = new JsonObject();
                item.addProperty("address", hex(target));
                item.addProperty("type", original.getPathName());
                if (data.getPrimarySymbol() != null) item.addProperty("name", data.getPrimarySymbol().getName());
                item.addProperty("restored", intact);
                unblocked.add(item);
            }
            if (!intact) {
                JsonObject item = new JsonObject();
                item.addProperty("address", hex(target));
                item.addProperty("restored", false);
                item.addProperty("stopped", true);
                unblocked.add(item);
                break;
            }
        }
        return unblocked;
    }

    /** Whether the function decompiles with its C, on a decompiler of its own. */
    private boolean decompilesWithC(Function function) {
        ghidra.app.decompiler.DecompInterface probe = new ghidra.app.decompiler.DecompInterface();
        try {
            probe.setOptions(ExportCode.decompileOptions(program));
            probe.toggleCCode(true);
            probe.toggleSyntaxTree(true);
            probe.openProgram(program);
            ghidra.app.decompiler.DecompileResults results =
                probe.decompileFunction(function, 120, TaskMonitor.DUMMY);
            return results != null && results.decompileCompleted();
        } catch (Exception error) {
            return false;
        } finally {
            probe.dispose();
        }
    }

    /**
     * Where the decompiler may have choked: the parameters and locals, and the
     * data the body's instructions reference, whose type is a pointer to
     * something that is not a structure or an array — a `void *`, a scalar, an
     * enum. `PTRSUB off of non structured pointer type` comes from one of
     * these: the body computes a field offset on a pointer whose pointee says
     * it has no fields. The list is short by design; it saves bisecting the
     * body by hand.
     */
    /**
     * What is written on the data the function's instructions reach: no
     * function's C prints it, so a stale comment on a global shows nowhere a
     * review of the function looks.
     */
    private JsonArray dataCommentsOf(Function function) {
        JsonArray comments = new JsonArray();
        java.util.Set<Address> seen = new java.util.HashSet<>();
        InstructionIterator code = program.getListing().getInstructions(function.getBody(), true);
        while (code.hasNext()) {
            for (Reference reference : code.next().getReferencesFrom()) {
                Address to = reference.getToAddress();
                if (!to.isMemoryAddress() || !seen.add(to) || program.getListing().getDataAt(to) == null) continue;
                String said = ExportCode.dataComment(program.getListing(), to);
                if (said == null || said.isBlank()) continue;
                JsonObject item = new JsonObject();
                item.addProperty("address", hex(to));
                ghidra.program.model.symbol.Symbol symbol = program.getSymbolTable().getPrimarySymbol(to);
                if (symbol != null) item.addProperty("name", symbol.getName());
                item.addProperty("comment", said);
                comments.add(item);
            }
        }
        return comments;
    }

    private JsonArray decompileSuspects(Function function) {
        JsonArray suspects = new JsonArray();
        java.util.Set<String> seen = new java.util.HashSet<>();
        for (Parameter parameter : function.getParameters()) {
            addSuspect(suspects, seen, "parameter", parameter.getName(), parameter.getDataType());
        }
        for (ghidra.program.model.listing.Variable local : function.getLocalVariables()) {
            addSuspect(suspects, seen, "local", local.getName(), local.getDataType());
        }
        InstructionIterator code = program.getListing().getInstructions(function.getBody(), true);
        while (code.hasNext()) {
            Instruction instruction = code.next();
            for (Reference reference : instruction.getReferencesFrom()) {
                if (!reference.getToAddress().isMemoryAddress()) continue;
                Data data = program.getListing().getDataAt(reference.getToAddress());
                if (data == null || data.getDataType() == null) continue;
                String address = hex(reference.getToAddress());
                if (!seen.add("data " + address)) continue;
                addSuspect(suspects, seen, "data " + address,
                           data.getPrimarySymbol() == null ? null : data.getPrimarySymbol().getName(),
                           data.getDataType());
            }
        }
        return suspects;
    }

    private static void addSuspect(JsonArray into, java.util.Set<String> seen, String kind,
                                   String name, DataType type) {
        if (!(type instanceof ghidra.program.model.data.Pointer pointer)) return;
        DataType target = pointer.getDataType();
        if (target == null) return;
        DataType base = target instanceof ghidra.program.model.data.TypeDef def ? def.getBaseDataType() : target;
        if (base instanceof ghidra.program.model.data.Composite) return;
        if (base instanceof ghidra.program.model.data.Array) return;
        String key = kind + " " + (name == null ? "" : name);
        if (!seen.add(key)) return;
        JsonObject item = new JsonObject();
        item.addProperty("kind", kind);
        if (name != null) item.addProperty("name", name);
        item.addProperty("type", type.getName());
        item.addProperty("points_to", base.getName());
        into.add(item);
    }

    private static String kind(DataType type) {
        if (type instanceof ghidra.program.model.data.Structure) return "struct";
        if (type instanceof ghidra.program.model.data.Union) return "union";
        if (type instanceof ghidra.program.model.data.Enum) return "enum";
        if (type instanceof ghidra.program.model.data.TypeDef) return "typedef";
        if (type instanceof ghidra.program.model.data.FunctionDefinition) return "function";
        if (type instanceof ghidra.program.model.data.Pointer) return "pointer";
        if (type instanceof ghidra.program.model.data.Array) return "array";
        return "other";
    }

    /**
     * The types the program holds — what a review defined and what it used —
     * with their kind, size and origin: `program`, or the archive they came
     * from. `contains` narrows by name, `source` by origin, and `builtin=1`
     * adds Ghidra's own types, left out by default.
     */
    private JsonObject types(Map<String, String> query) throws Failure {
        int offset = integer(query, "offset", 0), limit = Math.min(integer(query, "limit", 500), 5000);
        String contains = query.get("contains");
        String source = query.get("source");
        // `kind` narrows by what the type is: `struct`, `union`, `enum`,
        // `typedef`, `function`, `pointer`, `array` — one, or several
        // separated by commas, because a description's type list wants the
        // four a review defines and nothing else.
        java.util.Set<String> kinds = new java.util.HashSet<>();
        if (query.get("kind") != null) {
            for (String part : query.get("kind").split(",")) {
                if (!part.trim().isEmpty()) kinds.add(part.trim().toLowerCase(java.util.Locale.ROOT));
            }
        }
        boolean builtins = "1".equals(query.get("builtin")) || "true".equals(query.get("builtin"));
        java.util.List<JsonObject> matched = new java.util.ArrayList<>();
        java.util.TreeSet<String> sources = new java.util.TreeSet<>();
        Iterator<DataType> all = program.getDataTypeManager().getAllDataTypes();
        while (all.hasNext()) {
            DataType type = all.next();
            if (type instanceof ghidra.program.model.data.BuiltInDataType && !builtins) continue;
            ghidra.program.model.data.SourceArchive here = type.getSourceArchive();
            sources.add(here == null || here.getSourceArchiveID() == null
                || here.getArchiveType() == ghidra.program.model.data.ArchiveType.PROGRAM
                ? "program" : here.getName());
            if (contains != null && !type.getName().toLowerCase(java.util.Locale.ROOT)
                    .contains(contains.toLowerCase(java.util.Locale.ROOT))) continue;
            ghidra.program.model.data.SourceArchive archive = type.getSourceArchive();
            String origin = archive == null || archive.getSourceArchiveID() == null
                || archive.getArchiveType() == ghidra.program.model.data.ArchiveType.PROGRAM
                ? "program" : archive.getName();
            if (source != null && !origin.equalsIgnoreCase(source)) continue;
            String what = kind(type);
            if (!kinds.isEmpty() && !kinds.contains(what)) continue;
            JsonObject item = new JsonObject();
            item.addProperty("name", type.getName());
            item.addProperty("path", type.getPathName());
            item.addProperty("kind", what);
            item.addProperty("size", type.getLength());
            item.addProperty("source", origin);
            String description = type.getDescription();
            if (description != null && !description.isEmpty()) item.addProperty("description", description);
            matched.add(item);
        }
        int total = matched.size();
        int start = Math.min(offset, total), end = Math.min(start + limit, total);
        JsonArray page = new JsonArray();
        for (int index = start; index < end; index++) page.add(matched.get(index));
        JsonObject answer = identity();
        answer.add("types", page);
        answer.addProperty("total", total);
        // Every origin the program's types hold, so `source` can be named
        // rather than guessed — the reviews' archive included.
        JsonArray origins = new JsonArray();
        sources.forEach(origins::add);
        answer.add("sources", origins);
        if (end < total) answer.addProperty("next", end);
        if (contains != null) answer.add("in_archives", archiveMatches(contains));
        return answer;
    }

    /**
     * The types of the shared review archive and of EDK2 a name search also
     * matches and the program does not hold yet. A program takes one the first
     * time it is used (an EC's only with `take_shared`), so "none here" must not read as "define it": that is how
     * a duplicate of an archive's type gets written.
     */
    private JsonArray archiveMatches(String contains) {
        String wanted = contains.toLowerCase(java.util.Locale.ROOT);
        ghidra.program.model.data.DataTypeManager manager = program.getDataTypeManager();
        JsonArray found = new JsonArray();
        java.util.Set<String> seen = new java.util.HashSet<>();
        for (FileDataTypeManager source : new FileDataTypeManager[] {reviewArchive, archive}) {
            if (source == null) continue;
            Iterator<DataType> all = source.getAllDataTypes();
            while (all.hasNext() && found.size() < 50) {
                DataType type = all.next();
                if (type instanceof ghidra.program.model.data.BuiltInDataType) continue;
                if (!type.getName().toLowerCase(java.util.Locale.ROOT).contains(wanted)) continue;
                if (!seen.add(type.getName())) continue;
                java.util.List<DataType> held = new java.util.ArrayList<>();
                manager.findDataTypes(type.getName(), held);
                if (!held.isEmpty()) continue;
                JsonObject item = new JsonObject();
                item.addProperty("name", type.getName());
                item.addProperty("kind", kind(type));
                item.addProperty("size", type.getLength());
                item.addProperty("source", source == archive ? "edk2" : "review");
                // A write that names it does not bring it in: see `reviewImports`.
                if (source == reviewArchive && boardTypes()) item.addProperty("other_board", true);
                found.add(item);
            }
        }
        return found;
    }

    /**
     * The names the function's instructions give their constants, once each:
     * the value, the enum, the member's comment, and where it is used.
     */
    private JsonArray equatesIn(Function function) {
        java.util.TreeMap<String, JsonObject> found = new java.util.TreeMap<>();
        InstructionIterator iterator = program.getListing().getInstructions(function.getBody(), true);
        while (iterator.hasNext()) {
            Address at = iterator.next().getAddress();
            for (ghidra.program.model.symbol.Equate equate : program.getEquateTable().getEquates(at)) {
                JsonObject item = found.computeIfAbsent(equate.getDisplayName(), name -> {
                    JsonObject entry = new JsonObject();
                    entry.addProperty("name", name);
                    entry.addProperty("value", "0x" + Long.toHexString(equate.getValue()).toUpperCase());
                    DataType type = equate.isEnumBased() && equate.isValidUUID()
                        ? program.getDataTypeManager().findDataTypeForID(equate.getEnumUUID()) : null;
                    if (type instanceof ghidra.program.model.data.Enum values) {
                        entry.addProperty("enum", values.getName());
                        String comment = values.getComment(name);
                        if (comment != null && !comment.isEmpty()) entry.addProperty("comment", comment);
                    }
                    entry.add("at", new JsonArray());
                    return entry;
                });
                item.getAsJsonArray("at").add(hex(at));
            }
        }
        JsonArray list = new JsonArray();
        found.values().forEach(list::add);
        return list;
    }

    /**
     * The function's instructions, all of them or a page: `from` (an address
     * in the function) and `limit`. A page that stops short names the next
     * instruction in `next`, which a client passes back as `from`: a large
     * function does not fit in one answer.
     */
    private JsonObject disassembly(String text, Map<String, String> query) throws Failure {
        Function function = program.getFunctionManager().getFunctionContaining(address(text));
        // Code no function holds, as `ghidra_gaps` lists it: read to the next
        // function, which is what deciding what to make of a gap needs.
        Address gap = function == null ? address(text) : null;
        boolean undecoded = gap != null && program.getListing().getInstructionAt(gap) == null;
        Address from = query.containsKey("from") ? address(query.get("from")) : null;
        int limit = Integer.MAX_VALUE;
        if (query.containsKey("limit")) {
            try {
                limit = Integer.parseInt(query.get("limit"));
            } catch (NumberFormatException error) {
                throw new Failure(400, "limit is a number");
            }
            if (limit < 1) throw new Failure(400, "limit is at least 1");
        }
        if (undecoded) return undecodedBytes(gap, from, limit);
        JsonArray instructions = new JsonArray();
        String next = null;
        InstructionIterator iterator = function != null
            ? program.getListing().getInstructions(function.getBody(), true)
            : program.getListing().getInstructions(gap, true);
        while (iterator.hasNext()) {
            Instruction instruction = iterator.next();
            if (gap != null && program.getFunctionManager().getFunctionContaining(instruction.getAddress()) != null) break;
            if (from != null && instruction.getAddress().compareTo(from) < 0) continue;
            if (instructions.size() == limit) {
                next = hex(instruction.getAddress());
                break;
            }
            JsonObject item = new JsonObject();
            item.addProperty("address", hex(instruction.getAddress()));
            try {
                item.addProperty("bytes", hexBytes(instruction.getBytes()));
            } catch (Exception ignored) {
                item.addProperty("bytes", "");
            }
            item.addProperty("text", instruction.toString());
            // Code read in another mode than the program's (set/code-mode) says so.
            int bits = codeBits(instruction);
            if (bits != 0 && bits != program.getDefaultPointerSize() * 8) item.addProperty("bits", bits);
            JsonArray references = new JsonArray();
            for (Reference reference : instruction.getReferencesFrom()) {
                // A stack or register operand is not a place in the module.
                if (reference.getToAddress().isMemoryAddress()) references.add(reference(reference));
            }
            item.add("references", references);
            JsonArray named = new JsonArray();
            for (ghidra.program.model.symbol.Equate equate
                     : program.getEquateTable().getEquates(instruction.getAddress())) {
                for (ghidra.program.model.symbol.EquateReference use : equate.getReferences(instruction.getAddress())) {
                    JsonObject name = new JsonObject();
                    name.addProperty("operand", use.getOpIndex());
                    name.addProperty("name", equate.getDisplayName());
                    named.add(name);
                }
            }
            if (named.size() > 0) item.add("equates", named);
            instructions.add(item);
        }
        JsonObject answer = identity();
        if (function != null) answer.addProperty("entry", hex(function.getEntryPoint()));
        else answer.addProperty("gap", hex(gap));
        answer.add("instructions", instructions);
        if (next != null) answer.addProperty("next", next);
        return answer;
    }

    /** How many rows an undecoded gap answers when `limit` leaves it open. */
    private static final int UNDECODED_ROWS = 64;

    /**
     * Bytes no function and no instruction holds, decoded for reading only:
     * the program stays as it was, so a row here is what these bytes would be
     * if they were code, not a claim that they are. Stops at the first thing
     * the program does hold there, or at what does not decode.
     */
    private JsonObject undecodedBytes(Address gap, Address from, int limit) throws Failure {
        ghidra.program.model.listing.Listing listing = program.getListing();
        AddressSetView bytes = program.getMemory().getLoadedAndInitializedAddressSet();
        if (!bytes.contains(gap)) throw new Failure(404, "no function, no instruction and no bytes at " + hex(gap));
        // Defined data is decoded too, for reading only: the answer says
        // which datum it reads through (`over_data`), and the datum stays.
        ghidra.program.model.listing.Data over = listing.getDefinedDataContaining(gap);
        ghidra.app.util.PseudoDisassembler decoder = new ghidra.app.util.PseudoDisassembler(program);
        JsonArray rows = new JsonArray();
        int most = limit == Integer.MAX_VALUE ? UNDECODED_ROWS : limit;
        Address at = from != null ? from : gap;
        String next = null, stopped = null;
        while (true) {
            if (!bytes.contains(at)) { stopped = "the end of the bytes"; break; }
            if (program.getFunctionManager().getFunctionContaining(at) != null) { stopped = "a function"; break; }
            if (listing.getInstructionAt(at) != null) { stopped = "an instruction"; break; }
            ghidra.program.model.listing.Data datum = listing.getDefinedDataContaining(at);
            if (datum != null && (over == null || !datum.getMinAddress().equals(over.getMinAddress()))) {
                stopped = "defined data"; break;
            }
            if (rows.size() == most) { next = hex(at); break; }
            ghidra.app.util.PseudoInstruction instruction;
            try {
                instruction = decoder.disassemble(at);
            } catch (Exception error) {
                instruction = null;
            }
            if (instruction == null) { stopped = "bytes that do not decode"; break; }
            JsonObject row = new JsonObject();
            row.addProperty("address", hex(at));
            try {
                row.addProperty("bytes", hexBytes(instruction.getBytes()));
            } catch (Exception ignored) {
                row.addProperty("bytes", "");
            }
            row.addProperty("text", instruction.toString());
            row.add("references", new JsonArray());
            rows.add(row);
            try {
                at = at.addNoWrap(instruction.getLength());
            } catch (Exception error) {
                stopped = "the end of the bytes";
                break;
            }
        }
        JsonObject answer = identity();
        answer.addProperty("gap", hex(gap));
        answer.addProperty("undecoded", true);
        if (over != null) {
            answer.addProperty("over_data", over.getDataType().getDisplayName());
            answer.addProperty("over_data_at", hex(over.getMinAddress()));
        }
        answer.add("instructions", rows);
        if (next != null) answer.addProperty("next", next);
        if (stopped != null) {
            answer.addProperty("stopped_at", hex(at));
            answer.addProperty("stopped_by", stopped);
        }
        return answer;
    }

    private JsonObject xrefs(Map<String, String> query) throws Failure {
        JsonArray list = new JsonArray();
        if (query.containsKey("to")) {
            Address to = address(query.get("to"));
            ReferenceIterator iterator = program.getReferenceManager().getReferencesTo(to);
            while (iterator.hasNext()) list.add(reference(iterator.next()));
            JsonObject answer = identity();
            answer.add("references", list);
            answer.add("held_by", constantHolders(to));
            return answer;
        } else if (query.containsKey("function")) {
            JsonObject answer = identity();
            answer.add("calls", calls(functionAt(query.get("function"))));
            return answer;
        } else if (query.containsKey("from")) {
            for (Reference reference : program.getReferenceManager().getReferencesFrom(address(query.get("from")))) {
                if (reference.getToAddress().isMemoryAddress()) list.add(reference(reference));
            }
        } else {
            throw new Failure(400, "xrefs needs to=, from= or function=");
        }
        JsonObject answer = identity();
        answer.add("references", list);
        return answer;
    }

    /** The most `/v1/bytes` reads at once. */
    private static final int BYTES_CAP = 4096;

    /**
     * The program's bytes from `address`, `length` of them (at most 4096), in
     * one initialized block: a range that starts outside memory or in an
     * uninitialized block is refused, one that runs past its block's end
     * stops there with `truncated`. With `unit` 2, 4 or 8 it also answers
     * the values in the program's byte order, each with the symbol at the
     * address it names when that address is in memory.
     */
    private JsonObject bytes(Map<String, String> query) throws Failure {
        String at = query.get("address");
        if (at == null) throw new Failure(400, "bytes needs address=");
        Address start = address(at);
        int length;
        int unit;
        try {
            length = Integer.decode(query.getOrDefault("length", "16"));
            unit = Integer.decode(query.getOrDefault("unit", "1"));
        } catch (NumberFormatException error) {
            throw new Failure(400, "length and unit are numbers");
        }
        if (length <= 0) throw new Failure(400, "length must be positive");
        if (length > BYTES_CAP) throw new Failure(400, "length " + length + " is over the cap of " + BYTES_CAP + " bytes");
        if (unit != 1 && unit != 2 && unit != 4 && unit != 8) throw new Failure(400, "unit must be 1, 2, 4 or 8");
        ghidra.program.model.mem.MemoryBlock block = program.getMemory().getBlock(start);
        if (block == null) throw new Failure(400, at + " is not in the program's memory");
        if (!block.isInitialized()) throw new Failure(400, at + " is in " + block.getName() + ", a block with no bytes (uninitialized)");
        long left = block.getEnd().subtract(start) + 1;
        boolean truncated = left < length;
        int count = (int) Math.min(length, left);
        byte[] bytes = new byte[count];
        try {
            int read = block.getBytes(start, bytes);
            if (read < count) throw new Failure(400, at + ": only " + read + " bytes could be read");
        } catch (ghidra.program.model.mem.MemoryAccessException error) {
            throw new Failure(400, at + " cannot be read: " + error.getMessage());
        }
        JsonObject answer = identity();
        answer.addProperty("address", hex(start));
        answer.addProperty("length", count);
        answer.addProperty("hex", hexBytes(bytes));
        if (truncated) answer.addProperty("truncated", true);
        if (unit > 1) {
            boolean big = program.getLanguage().isBigEndian();
            answer.addProperty("endian", big ? "big" : "little");
            JsonArray values = new JsonArray();
            JsonObject symbols = new JsonObject();
            for (int offset = 0; offset + unit <= count; offset += unit) {
                long value = 0;
                for (int index = 0; index < unit; index++) {
                    int b = bytes[offset + (big ? index : unit - 1 - index)] & 0xFF;
                    value = (value << 8) | b;
                }
                String text = String.format("0x%0" + (unit * 2) + "X", value);
                values.add(text);
                Address named = imageAddress(value);
                if (named == null) continue;
                ghidra.program.model.symbol.Symbol symbol = program.getSymbolTable().getPrimarySymbol(named);
                if (symbol != null) symbols.addProperty(text, symbol.getName());
            }
            answer.add("values", values);
            if (symbols.size() > 0) answer.add("symbols", symbols);
        }
        return answer;
    }

    /** Which instructions hold each address of the image as a constant, for the program as it was at `constantsAt`. */
    private final java.util.Map<Long, java.util.List<Address>> constants = new java.util.HashMap<>();
    private long constantsAt = -1;

    /**
     * The instructions that hold `to` as a constant and have no reference to
     * it: `MOV EAX,imm` or `MOV [EBX],imm` carry none until something makes
     * one. A small constant in an image based at zero is not taken for an
     * address, as in `libraryOutside`.
     */
    private JsonArray constantHolders(Address to) {
        if (constantsAt != program.getModificationNumber()) {
            constants.clear();
            constantsAt = program.getModificationNumber();
            if (program.getImageBase().getOffset() >= 0x10000) {
                InstructionIterator instructions = program.getListing().getInstructions(true);
                while (instructions.hasNext()) {
                    Instruction instruction = instructions.next();
                    for (int operand = 0; operand < instruction.getNumOperands(); operand++) {
                        for (Object part : instruction.getOpObjects(operand)) {
                            if (!(part instanceof ghidra.program.model.scalar.Scalar scalar)) continue;
                            long value = scalar.getUnsignedValue();
                            Address held = imageAddress(value);
                            if (held == null) continue;
                            java.util.List<Address> holders = constants.computeIfAbsent(value, key -> new java.util.ArrayList<>());
                            if (!holders.contains(instruction.getAddress())) holders.add(instruction.getAddress());
                        }
                    }
                }
            }
        }
        JsonArray list = new JsonArray();
        for (Address at : constants.getOrDefault(to.getOffset(), java.util.List.of())) {
            Instruction instruction = program.getListing().getInstructionAt(at);
            if (instruction == null) continue;
            boolean referred = false;
            for (Reference reference : instruction.getReferencesFrom()) {
                referred = referred || reference.getToAddress().equals(to);
            }
            if (referred) continue;
            JsonObject item = new JsonObject();
            item.addProperty("from", hex(at));
            item.addProperty("text", instruction.toString());
            Function holder = program.getFunctionManager().getFunctionContaining(at);
            if (holder != null) item.addProperty("function", hex(holder.getEntryPoint()));
            list.add(item);
        }
        return list;
    }

    /** The address `value` is, when it is one the image holds. */
    private Address imageAddress(long value) {
        try {
            Address at = program.getImageBase().getNewAddress(value);
            return program.getMemory().contains(at) ? at : null;
        } catch (Exception error) {
            return null;
        }
    }

    /**
     * Every call a function makes, in order, and every jump that leaves it, so
     * that an empty list means no calls: `direct`, with its `target`; `indirect`,
     * with the `target` where a reference or the register's `MOV` gives it
     * (`held_at`), and without one where nothing here says where it goes.
     */
    private JsonArray calls(Function function) {
        JsonArray list = new JsonArray();
        InstructionIterator instructions = program.getListing().getInstructions(function.getBody(), true);
        while (instructions.hasNext()) {
            Instruction instruction = instructions.next();
            ghidra.program.model.symbol.FlowType flow = instruction.getFlowType();
            Address[] flows = instruction.getFlows();
            boolean leaves = false;
            for (Address to : flows) leaves = leaves || !function.getBody().contains(to);
            boolean jump = flow.isJump();
            if (!flow.isCall() && !(jump && (leaves || (flow.isComputed() && flows.length == 0)))) continue;
            Address[] targets = flows.length == 0 ? new Address[] { null } : flows;
            for (Address target : targets) {
                if (jump && target != null && function.getBody().contains(target)) continue;
                JsonObject item = new JsonObject();
                item.addProperty("at", hex(instruction.getAddress()));
                item.addProperty("text", instruction.toString());
                item.addProperty("kind", flow.isComputed() ? "indirect" : "direct");
                if (jump) item.addProperty("jump", true);
                Address reached = target;
                if (reached == null) {
                    Instruction holder = constantInRegister(instruction, function);
                    if (holder != null) {
                        reached = imageAddress(((ghidra.program.model.scalar.Scalar) holder.getOpObjects(1)[0]).getUnsignedValue());
                        if (reached != null) item.addProperty("held_at", hex(holder.getAddress()));
                    }
                }
                if (reached != null) {
                    item.addProperty("target", hex(reached));
                    Function called = program.getFunctionManager().getFunctionAt(reached);
                    if (called != null) item.addProperty("name", called.getName());
                }
                list.add(item);
            }
        }
        return list;
    }

    private Instruction constantInRegister(Instruction call, Function function) {
        return ExportCode.constantInRegister(program, call, function);
    }

    /**
     * The 16 bytes at `address` read as an EFI_GUID, `8-4-4-4-12`, and the
     * type of the datum defined there, if any: what the host checks a name
     * given to a GUID against the GUID registry with. `guid` is absent where
     * the image has no 16 initialized bytes.
     */
    private JsonObject guidAt(Map<String, String> query) throws Failure {
        Address at = address(query.getOrDefault("address", ""));
        JsonObject answer = identity();
        answer.addProperty("address", hex(at));
        Data datum = program.getListing().getDefinedDataAt(at);
        if (datum != null) answer.addProperty("datum_type", datum.getDataType().getDisplayName());
        String guid = ExportCode.guidText(program, at);
        if (guid != null) answer.addProperty("guid", guid);
        return answer;
    }

    private JsonObject data(Map<String, String> query, boolean strings) throws Failure {
        int offset = integer(query, "offset", 0), limit = Math.min(integer(query, "limit", 500), 5000);
        JsonArray list = new JsonArray();
        DataIterator iterator = program.getListing().getDefinedData(true);
        int index = 0;
        boolean more = false;
        while (iterator.hasNext()) {
            Data item = iterator.next();
            if (strings && !item.hasStringValue()) continue;
            if (index++ < offset) continue;
            if (list.size() == limit) { more = true; break; }
            JsonObject entry = new JsonObject();
            entry.addProperty("address", hex(item.getAddress()));
            entry.addProperty("type", item.getDataType().getDisplayName());
            entry.addProperty("length", item.getLength());
            if (item.getPrimarySymbol() != null) entry.addProperty("name", item.getPrimarySymbol().getName());
            if (strings) {
                Object value = item.getValue();
                entry.addProperty("value", value == null ? null : value.toString());
            }
            list.add(entry);
        }
        JsonObject answer = identity();
        answer.add(strings ? "strings" : "data", list);
        if (more) answer.addProperty("next", offset + limit);
        return answer;
    }

    /**
     * Saves the program if it changed, runs ExportCode on it here, and
     * answers with the artifact itself. The headers say what was exported;
     * the client stores the body and decides what that publish is.
     */
    private void publish(HttpExchange exchange) throws Exception {
        // A preview exports the same artifact and works out the same conflicts
        // without saving the program or merging types into the shared archive:
        // what a publish would store, before it is stored.
        java.util.Map<String, String> parameters = query(exchange.getRequestURI().getRawQuery());
        boolean dryRun = "1".equals(parameters.get("dry_run"));
        // A publish never replaces a shared type: an agreed proposal does,
        // through `/v1/types/merge`, which the host calls once it is applied.
        // `merge_types=0`: the export only, its conflicts worked out on a copy as
        // a preview's are. The host merges with `/v1/types/merge` once the
        // registry has said yes, so a refused publish leaves the shared
        // archive as it was.
        boolean mergeTypes = !"0".equals(parameters.get("merge_types"));
        // `for_publish=1` with a dry run: what the server's publish reads. The
        // program is left as it is — a publish may still be refused — and
        // `/v1/published` then takes the writes this export holds off the list.
        boolean forPublish = "1".equals(parameters.get("for_publish"));
        if (!dryRun) writeLibraryStates();
        // An owner that ends in a long export loses what it has not saved, and
        // a preview is the same export as a publish (issue ed2c2d6c).
        else if (program.isChanged()) saveProgram("before a preview");
        // Before the export: the artifact's types and the C read the named
        // members, and the merge below finds them in the same publish. A
        // preview names them too, so it compares what the publish would, and
        // gives them back when it has answered.
        long before = program.getModificationNumber();
        int transaction = program.startTransaction("type member names");
        boolean named = false;
        try {
            // A preview's links read as the publish's do, and are given back too.
            if (dryRun) refreshLibraryStates();
            named = nameFunctionPointerMembers();
            named |= settleUnknownConventions();
        } finally {
            if (!dryRun) endTransaction(transaction, named, before);
        }
        if (!dryRun && program.isChanged()) saveProgram("publish");
        try {
            byte[] artifact = exportArtifact();
            published = Harvest.of(program, options.get("module"), options.get("project-id"));
            Merge merge = mergeReviewTypes(!dryRun && mergeTypes, false);
            exchange.getResponseHeaders().set("X-Owner-Dry-Run", Boolean.toString(dryRun));
            exchange.getResponseHeaders().set("X-Owner-Types-Merged", Boolean.toString(!dryRun && mergeTypes));
            exchange.getResponseHeaders().set("Content-Type", "application/json");
            exchange.getResponseHeaders().set("X-Owner-Reviewed", Boolean.toString(published.reviewed));
            if (!merge.conflicts.isEmpty()) {
                exchange.getResponseHeaders().set("X-Owner-Type-Conflicts", String.join(",", merge.conflicts));
            }
            if (!merge.taken.isEmpty()) {
                exchange.getResponseHeaders().set("X-Owner-Type-Taken", String.join(",", merge.taken));
            }
            // `NAME=module,…`: which module wrote the shared version each type
            // names — the conflict it stayed in, or the one this publish
            // replaced.
            StringBuilder origins = new StringBuilder();
            for (java.util.Map.Entry<String, String> origin : merge.origins.entrySet()) {
                if (origin.getValue() == null || origin.getValue().isEmpty()) continue;
                if (origins.length() > 0) origins.append(',');
                origins.append(origin.getKey()).append('=').append(origin.getValue());
            }
            if (origins.length() > 0) {
                exchange.getResponseHeaders().set("X-Owner-Type-Origins", origins.toString());
            }
            exchange.sendResponseHeaders(200, artifact.length);
            try (OutputStream body = exchange.getResponseBody()) { body.write(artifact); }
            // With `merge_types=0` the host decides after this answer, and says
            // with `/v1/published` that the revision is stored: until then the
            // writes are unpublished (issue a79e4989).
            if (!dryRun) {
                if (mergeTypes) clearJournal();
                else journalExported = copyOf(journal);
            } else if (forPublish) {
                journalExported = copyOf(journal);
            }
        } finally {
            if (dryRun) endTransaction(transaction, false, before);
        }
    }

    /**
     * `POST /v1/settle`: what an export prints written into the program — the
     * registry's states, the members' names, the conventions — once the publish
     * that printed it is stored.
     */
    private JsonObject settle(HttpExchange exchange) throws Exception {
        requireLease(exchange);
        writeLibraryStates();
        long before = program.getModificationNumber();
        int transaction = program.startTransaction("type member names");
        boolean named = false;
        try {
            named = nameFunctionPointerMembers();
            named |= settleUnknownConventions();
        } finally {
            endTransaction(transaction, named, before);
        }
        if (program.isChanged()) saveProgram("publish");
        return identity();
    }

    /**
     * `POST /v1/types/merge`: the review's types into a shared archive, as a
     * publish without `merge_types=0` merges them. With `{"archive": DIR}` the
     * archive is `DIR/review-types-<bits>.gdt` and its sidecars — the copy of
     * the current version the server hands over while it decides a publish,
     * and keeps as the next version when the merge changed it; without it,
     * the archive beside the projects, as before versions. `take_type_conflicts=1`
     * is sent by the host alone, to apply a proposal agreed on the server or the
     * correction of the module that wrote the types: this
     * review's version of each conflicting type replaces the shared one; an
     * enum takes this review's members in place of the clashing ones
     * (`takeEnum`). For an EC module, whose other types stay its own, the host
     * names them instead: `take`. Merging again what is merged changes nothing.
     */
    private JsonObject typesMerge(HttpExchange exchange) throws Exception {
        requireLease(exchange);
        boolean take = "1".equals(query(exchange.getRequestURI().getRawQuery()).get("take_type_conflicts"));
        JsonObject body = body(exchange);
        java.util.Set<String> names = new java.util.HashSet<>();
        if (body.has("take")) for (JsonElement name : body.getAsJsonArray("take")) names.add(name.getAsString());
        Merge merge = mergeReviewTypes(true, take, archiveNamed(body), names);
        JsonObject answer = new JsonObject();
        answer.addProperty("changed", merge.written || merge.changed);
        JsonArray added = new JsonArray();
        for (String name : merge.added) added.add(name);
        JsonArray amended = new JsonArray();
        for (String name : merge.amended) amended.add(name);
        answer.add("added", added);
        answer.add("amended", amended);
        JsonArray conflicts = new JsonArray();
        for (String name : merge.conflicts) conflicts.add(name);
        JsonArray taken = new JsonArray();
        for (String name : merge.taken) taken.add(name);
        JsonObject origins = new JsonObject();
        for (java.util.Map.Entry<String, String> origin : merge.origins.entrySet()) {
            if (origin.getValue() != null && !origin.getValue().isEmpty()) origins.addProperty(origin.getKey(), origin.getValue());
        }
        answer.add("conflicts", conflicts);
        answer.add("taken", taken);
        answer.add("origins", origins);
        return answer;
    }

    /**
     * `POST /v1/types/edk2enums`: the shared archive a call names with
     * `archive` given the values the EDK2 archive gives the members of its
     * enums, as the program's are at open (issue 33a286ab). Answers how many
     * members changed; nothing for an owner with no EDK2 archive or an
     * archive not there yet.
     */
    private JsonObject typesEdk2Enums(HttpExchange exchange) throws Exception {
        requireLease(exchange);
        File target = archiveNamed(body(exchange));
        int changed = 0;
        int scalars = 0;
        if (archive != null && isArchive(target)) {
            try (FileChannel channel = lockChannel(target); FileLock lock = channel.lock()) {
                FileDataTypeManager shared = FileDataTypeManager.openFileArchive(target, true);
                try {
                    int transaction = shared.startTransaction("EDK2 enum values");
                    try {
                        changed = edk2EnumValues(shared, archive, java.util.Set.of());
                        scalars = edk2ByteScalars(shared, archive, java.util.Set.of());
                        changed += scalars;
                    } finally {
                        shared.endTransaction(transaction, changed > 0);
                    }
                    if (changed > 0) shared.save();
                } finally {
                    shared.close();
                }
            }
        }
        JsonObject answer = new JsonObject();
        answer.addProperty("changed", changed);
        answer.addProperty("scalars", scalars);
        return answer;
    }

    /** The EDK2 types revision 5 replaced: `BOOLEAN` an enum, `INT8` a signed byte. */
    static final String[] BYTE_SCALARS = { "BOOLEAN", "INT8" };

    /**
     * `BOOLEAN` and `INT8` of `manager`, where the EDK2 archive holds them at
     * the same path and they differ, replaced by the archive's: from revision
     * 5 an enum of FALSE and TRUE and a signed byte, where an earlier archive
     * gave `unsigned char` and `signed char`. Everything that names them
     * keeps them; the size is one byte either way. A type a review wrote
     * itself (`skip`) is the review's. Answers how many changed.
     */
    static int edk2ByteScalars(ghidra.program.model.data.DataTypeManager manager, FileDataTypeManager edk2,
                               java.util.Set<String> skip) {
        int changed = 0;
        for (String name : BYTE_SCALARS) {
            if (skip.contains(name)) continue;
            java.util.List<DataType> sources = new java.util.ArrayList<>();
            edk2.findDataTypes(name, sources);
            for (DataType source : sources) {
                if (source.getLength() != 1) continue;
                DataType held = manager.getDataType(source.getCategoryPath(), name);
                if (held == null || held.getLength() != 1 || held.isEquivalent(source)) continue;
                try {
                    manager.replaceDataType(held, source, true);
                    changed++;
                } catch (ghidra.program.model.data.DataTypeDependencyException e) {
                    // A type that depends on itself cannot be one of these.
                }
            }
        }
        return changed;
    }

    /**
     * EDK2's `UINT8` — `unsigned char` — shown in hex (types revision 5): the
     * decompiler prints a typedef's constants in its display format, so a
     * byte compared or passed reads `0x7f`, not `'\x7f'`. The type stays the
     * one every review typed its locals with: made Ghidra's `byte`, it was
     * the type of the decompiler's own temporaries, which then merged with a
     * review's named locals and took their names. Ghidra keeps a typedef's
     * format only in a program, never in an archive, so every program gets
     * it here: at open and after each change. Answers how many it set.
     */
    static int hexUint8(Program program) {
        int changed = 0;
        java.util.List<DataType> found = new java.util.ArrayList<>();
        program.getDataTypeManager().findDataTypes("UINT8", found);
        ghidra.docking.settings.FormatSettingsDefinition format = ghidra.docking.settings.FormatSettingsDefinition.DEF;
        for (DataType type : found) {
            if (!(type instanceof ghidra.program.model.data.TypeDef def) || def.getLength() != 1
                || !(def.getBaseDataType() instanceof ghidra.program.model.data.UnsignedCharDataType)) continue;
            ghidra.docking.settings.Settings settings = def.getDefaultSettings();
            if (format.hasValue(settings) && format.getFormat(settings) == ghidra.docking.settings.FormatSettingsDefinition.HEX) continue;
            format.setChoice(settings, ghidra.docking.settings.FormatSettingsDefinition.HEX);
            changed++;
        }
        return changed;
    }

    /** The names of the enums a review defined itself, and of the enums its typedefs name. */
    private java.util.Set<String> reviewWritten() {
        java.util.Set<String> names = new java.util.HashSet<>();
        for (String name : Harvest.reviewTypes(program).keySet()) {
            names.add(name);
            DataType named = find(program.getDataTypeManager(), name);
            if (named instanceof ghidra.program.model.data.TypeDef def && def.getBaseDataType() != null) {
                names.add(def.getBaseDataType().getName());
            }
        }
        return names;
    }

    /**
     * Every enum of `manager` that the EDK2 archive holds at the same path
     * takes the archive's value for each member both have and give
     * different values — an enum copied from an earlier archive, whose
     * aliased members were numbered wrong. An enum a review wrote itself
     * (`skip`) is the review's. Answers the number of members changed.
     */
    static int edk2EnumValues(ghidra.program.model.data.DataTypeManager manager, FileDataTypeManager edk2,
                              java.util.Set<String> skip) {
        int changed = 0;
        java.util.Iterator<DataType> all = edk2.getAllDataTypes();
        while (all.hasNext()) {
            if (!(all.next() instanceof ghidra.program.model.data.Enum source)) continue;
            if (skip.contains(source.getName())) continue;
            if (!(manager.getDataType(source.getCategoryPath(), source.getName())
                  instanceof ghidra.program.model.data.Enum copy)) continue;
            for (String name : source.getNames()) {
                if (!copy.contains(name) || copy.getValue(name) == source.getValue(name)) continue;
                String comment = copy.getComment(name);
                copy.remove(name);
                copy.add(name, source.getValue(name), comment == null ? "" : comment);
                changed++;
            }
        }
        return changed;
    }

    /**
     * `POST /v1/types/efiapi`: the shared 32-bit archive a call names with
     * `archive` given EFIAPI's convention on every function type that has none
     * (issue 4a9a4484), as the program's are at open. Answers how many changed;
     * nothing for a 64-bit program or an archive not there yet.
     */
    private JsonObject typesEfiApi(HttpExchange exchange) throws Exception {
        requireLease(exchange);
        File target = archiveNamed(body(exchange));
        int changed = 0;
        if (program.getDefaultPointerSize() == 4 && target.isFile()) {
            try (FileChannel channel = lockChannel(target); FileLock lock = channel.lock()) {
                FileDataTypeManager shared = FileDataTypeManager.openFileArchive(target, true);
                try {
                    int transaction = shared.startTransaction("EFIAPI function types");
                    try {
                        changed = efiApiFunctionTypes(shared);
                    } finally {
                        shared.endTransaction(transaction, changed > 0);
                    }
                    if (changed > 0) shared.save();
                } finally {
                    shared.close();
                }
            }
        }
        JsonObject answer = new JsonObject();
        answer.addProperty("changed", changed);
        return answer;
    }

    /**
     * The archive a call names with `archive` — a folder of the server's —
     * or the one beside the projects. The folder must exist; the archive in
     * it need not, for the first version of a size.
     */
    private File archiveNamed(JsonObject body) throws Failure {
        if (body == null || !body.has("archive") || body.get("archive").isJsonNull()) {
            if (reviewTypes == null) throw new Failure(409, "this owner was started with no shared archive");
            return reviewTypes;
        }
        File folder = new File(body.get("archive").getAsString());
        if (!folder.isDirectory()) throw new Failure(400, "archive names no folder: " + folder.getPath());
        return new File(folder, "review-types-" + typeGroup() + ".gdt");
    }

    /**
     * The shared archive this program's types belong to, as the host names it
     * (`GhidraHost.archiveBits`): an EC processor's own, the x86 size's, or
     * `none` for a processor that shares no types.
     */
    private String typeGroup() {
        String processor = program.getLanguage().getProcessor().toString().toUpperCase(java.util.Locale.ROOT);
        if (processor.equals("NDS32")) return "Nds32";
        if (processor.equals("8051")) return "I8051";
        if (!processor.equals("X86")) return "none";
        return program.getDefaultPointerSize() == 8 ? "X64" : "Ia32";
    }

    /**
     * Whether a type that says anything else than the shared one stays this
     * module's: an EC's types describe its board, and one name's values and
     * comments differ between boards for a reason.
     */
    private boolean boardTypes() {
        String group = typeGroup();
        return group.equals("Nds32") || group.equals("I8051");
    }

    /** Whether the file is an archive: a version kept before its first type is `{}`. */
    private static boolean isArchive(File file) {
        return file != null && file.isFile() && file.length() > 2;
    }

    /** ExportCode run on the program in this process: the artifact's bytes. */
    private byte[] exportArtifact() throws Exception {
        File out = File.createTempFile("owner-export-", ".json");
        try {
            ExportCode export = new ExportCode();
            export.setScriptArgs(new String[] {out.getPath()});
            PrintWriter log = new PrintWriter(System.out, true);
            export.execute(new GhidraState(null, project.getProject(), program, null, null, null),
                           new ScriptControls(log, log, TaskMonitor.DUMMY));
            byte[] artifact = Files.readAllBytes(out.toPath());
            if (artifact.length == 0) throw new Failure(500, "the export wrote nothing");
            return artifact;
        } finally {
            out.delete();
        }
    }

    /**
     * A project from before moves were one step keeps library tags, and notes of
     * how a function stood to its entry. Neither means anything now: a tag's kind
     * goes into its function's mark, and a function with no mark is the module's.
     */
    private int retireLibraryTags() throws Exception {
        int retired = 0;
        for (Function function : program.getFunctionManager().getFunctions(true)) {
            String kind = null;
            boolean tagged = false;
            for (ghidra.program.model.listing.FunctionTag tag : function.getTags()) {
                if (tag == null) continue;
                String name = tag.getName().toLowerCase(java.util.Locale.ROOT);
                if (!name.startsWith("library")) continue;
                tagged = true;
                if (name.startsWith("library.")) kind = name.substring(8);
            }
            if (!tagged) continue;
            if (kind != null) states.kind(function, kind);
            removeLibraryTags(function);
            retired++;
        }
        if (program.getUsrPropertyManager().removePropertyMap("ByteRipper.libraryIssue")) retired++;
        return retired;
    }

    /** A project of an older build brought to the states of `LibraryStates`, once: no review's write. */
    private void migrateLibraryStates() throws Exception {
        states = new LibraryStates(program, function -> {
            ghidra.feature.fid.hash.FidHashQuad hash = ExportCode.bodyHash(function);
            return hash == null ? null : reviewDigest(function, hash);
        });
        int transaction = program.startTransaction("library states of an older project");
        int changed = 0;
        try {
            changed = retireLibraryTags() + states.migrate();
        } finally {
            program.endTransaction(transaction, changed > 0);
        }
        if (changed > 0) saveProgram("library states of " + changed + " functions");
        partDone("library states");
    }

    /** The registry states the exporter reads, in a transaction of their own. */
    private void writeLibraryStates() throws Exception {
        long before = program.getModificationNumber();
        int transaction = program.startTransaction("library states");
        boolean done = false;
        try {
            refreshLibraryStates();
            done = true;
        } finally {
            endTransaction(transaction, done, before);
        }
    }

    /**
     * `POST /v1/export`: the artifact again, after a publish's marks changed
     * what it says of the registry — the program saved, nothing harvested
     * and no types merged: the review is the one just published.
     */
    private void exportAgain(HttpExchange exchange) throws Exception {
        requireLease(exchange);
        writeLibraryStates();
        if (program.isChanged()) saveProgram("library states");
        byte[] artifact = exportArtifact();
        exchange.getResponseHeaders().set("Content-Type", "application/json");
        exchange.sendResponseHeaders(200, artifact.length);
        try (OutputStream body = exchange.getResponseBody()) {
            body.write(artifact);
        }
    }

    private FileChannel lockChannel() throws Exception { return lockChannel(reviewTypes); }

    /**
     * The copy of the shared review types made again when the shared file is
     * not the one it was copied from: a type taken with `take_shared`, looked
     * up by name or shown as the shared side of a definition is then the
     * current version's, not the one the archive held when this owner started.
     * Nothing when the file has not changed, or there is none.
     */
    private void refreshReviewArchive() throws Exception {
        if (!isArchive(reviewTypes)) return;
        if (reviewArchive != null && reviewTypes.lastModified() == reviewTypesModified
                && reviewTypes.length() == reviewTypesLength) return;
        if (reviewTypesCopy == null) reviewTypesCopy = File.createTempFile("review-types-", ".gdt");
        long modified, length;
        try (FileChannel channel = lockChannel(); FileLock lock = channel.lock()) {
            modified = reviewTypes.lastModified();
            length = reviewTypes.length();
            if (reviewArchive != null) reviewArchive.close();
            reviewArchive = null;
            Files.copy(reviewTypes.toPath(), reviewTypesCopy.toPath(), StandardCopyOption.REPLACE_EXISTING);
        }
        reviewArchive = FileDataTypeManager.openFileArchive(reviewTypesCopy, false);
        reviewTypesModified = modified;
        reviewTypesLength = length;
    }

    private static FileChannel lockChannel(File archive) throws Exception {
        File lock = new File(archive.getPath() + ".lock");
        return FileChannel.open(lock.toPath(), StandardOpenOption.CREATE, StandardOpenOption.WRITE);
    }

    /** What a merge of this review's types into the shared archive found or did. */
    private static final class Merge {
        /** The names a publish would leave in this module only. */
        final java.util.List<String> conflicts = new java.util.ArrayList<>();
        /** The names this publish replaced in the shared archive — or would, in a preview. */
        final java.util.List<String> taken = new java.util.ArrayList<>();
        /** For each conflict, the module that wrote the shared version, when the sidecar knows it. */
        final java.util.TreeMap<String, String> origins = new java.util.TreeMap<>();
        /** The names withdrawn from the shared archive: a publish does not bring them back. */
        JsonObject withdrawn = new JsonObject();
        /** The types of an EC module the host lets replace the shared ones. */
        final java.util.Set<String> take = new java.util.HashSet<>();
        /** A shared type was added or replaced: the sidecar has something to record. */
        boolean written;
        /** Something of the archive changed: a member, a comment, a description. */
        boolean changed;
        /** Types new to the archive, and types this publish amended. */
        final java.util.List<String> added = new java.util.ArrayList<>();
        final java.util.List<String> amended = new java.util.ArrayList<>();
    }

    /**
     * Puts this review's types into the shared archive, under its lock, for
     * the modules opened after it. A type the archive already has under the
     * name is left alone when it is the same, and reported when it is not:
     * the program keeps its own, and choosing is a person's (§16.5) — a
     * publish with `take` is that choice, made once, and replaces the shared
     * copy with this review's. A typedef and the structure it names are
     * shared separately and merged together: a corrected typedef over a
     * structure that kept the old layout would lay out wrong.
     * The lock is held for the length of the merge, a second or so.
     */
    private Merge mergeReviewTypes(boolean apply, boolean take) throws Exception {
        return mergeReviewTypes(apply, take, reviewTypes, java.util.Set.of());
    }

    private Merge mergeReviewTypes(boolean apply, boolean take, File target, java.util.Set<String> names) throws Exception {
        Merge merge = new Merge();
        merge.take.addAll(names);
        java.util.TreeMap<String, String> mine = Harvest.reviewTypes(program);
        if (target == null || mine.isEmpty()) return merge;
        if (!apply) {
            if (!isArchive(reviewTypes)) return merge;
            // The merge itself, on a copy: replacing one type can settle the
            // types made of it, so only doing it says what is left to do.
            File copy = File.createTempFile("review-types-preview-", ".gdt");
            try {
                JsonObject origins;
                try (FileChannel channel = lockChannel(); FileLock lock = channel.lock()) {
                    merge.withdrawn = readWithdrawn();
                    origins = readOrigins();
                    Files.copy(reviewTypes.toPath(), copy.toPath(), StandardCopyOption.REPLACE_EXISTING);
                }
                FileDataTypeManager shared = FileDataTypeManager.openFileArchive(copy, true);
                try {
                    int transaction = shared.startTransaction("preview of " + options.get("module"));
                    try {
                        mergeInto(shared, mine, merge, take, origins);
                    } finally {
                        shared.endTransaction(transaction, false);
                    }
                } finally {
                    shared.close();
                }
            } finally {
                copy.delete();
            }
            return merge;
        }
        target.getParentFile().mkdirs();
        try (FileChannel channel = lockChannel(target); FileLock lock = channel.lock()) {
            merge.withdrawn = readWithdrawn(target);
            FileDataTypeManager shared = isArchive(target)
                ? FileDataTypeManager.openFileArchive(target, true)
                : FileDataTypeManager.createFileArchive(target, program.getLanguageID(),
                      program.getCompilerSpec().getCompilerSpecID());
            try {
                JsonObject origins = readOrigins(target);
                boolean changed = false;
                int transaction = shared.startTransaction("review types of " + options.get("module"));
                try {
                    changed = mergeInto(shared, mine, merge, take, origins);
                } finally {
                    shared.endTransaction(transaction, true);
                }
                if (changed) shared.save();
                merge.changed = changed;
                if (merge.written) writeOrigins(target, origins);
            } finally {
                shared.close();
            }
        }
        return merge;
    }

    /** The merge itself: into the archive for a publish, into a copy of it for a preview. */
    private boolean mergeInto(FileDataTypeManager shared, java.util.TreeMap<String, String> mine, Merge merge,
                              boolean take, JsonObject origins) throws Exception {
        // Repaired first, not only last: the server merges into a copy of its
        // stored archive version, which can still hold a wrapper an older
        // build wrote, and comparing against that wrapper reads as a
        // replacement (issue a80f7518, third case).
        boolean changed = repairConflictNames(shared);
        String module = options.get("module");
        java.util.TreeMap<String, DataType> ours = new java.util.TreeMap<>();
        for (String name : mine.keySet()) {
            DataType named = find(program.getDataTypeManager(), name);
            if (named == null) continue;
            ours.put(named.getName(), named);
            if (named instanceof ghidra.program.model.data.TypeDef def) {
                DataType base = def.getBaseDataType();
                if (base != null && !base.getName().equals(named.getName())
                    && base.getDataTypeManager() == program.getDataTypeManager()) {
                    ours.putIfAbsent(base.getName(), base);
                }
            }
        }
        if (boardTypes()) {
            if (mergeBoard(shared, ours, merge, origins, module)) changed = true;
            if (repairConflictNames(shared)) changed = true;
            return changed;
        }
        java.util.Set<String> seen = new java.util.HashSet<>();
        for (java.util.Map.Entry<String, DataType> entry : ours.entrySet()) {
            String name = entry.getKey();
            DataType here = entry.getValue();
            if (mergeDeepestFirst(shared, name, here, ours, merge, take, origins, module, seen)) changed = true;
        }
        if (repairConflictNames(shared)) changed = true;
        return changed;
    }

    /**
     * The types a type is made of go first, at every depth: a structure that
     * differs because a member does is the member's conflict, named after the
     * member, not left to be resolved inside the structure, where Ghidra would
     * rename it `name.conflict`. And a comment settled in the deepest type is
     * no longer a difference of everything that holds it.
     */
    private boolean mergeDeepestFirst(FileDataTypeManager shared, String name, DataType here,
                                      java.util.TreeMap<String, DataType> ours, Merge merge, boolean take,
                                      JsonObject origins, String module, java.util.Set<String> seen) throws Exception {
        if (!seen.add(name)) return false;
        boolean changed = false;
        for (DataType member : membersOf(here, ours)) {
            String memberName = member.getName();
            if (memberName == null || memberName.isEmpty()) continue;
            if (mergeDeepestFirst(shared, memberName, member, ours, merge, take, origins, module, seen)) changed = true;
        }
        return mergeOne(shared, name, here, merge, take, origins, module) || changed;
    }

    /**
     * One type into the shared archive — the structure the review wrote or
     * one it is made of. An enum conflicts only on a member's value, another
     * type on its shape or, the shape being the same, on comments that cannot
     * be merged.
     */
    private boolean mergeOne(FileDataTypeManager shared, String name, DataType here, Merge merge,
                             boolean take, JsonObject origins, String module) throws Exception {
        // A withdrawn name stays out, and so does anything that would carry it
        // in: resolving a structure brings its members along. `take` does not
        // override this — that choice was made when the name was withdrawn.
        String carried = withdrawnWithin(here, merge.withdrawn);
        if (carried != null) {
            if (!merge.conflicts.contains(name)) merge.conflicts.add(name);
            merge.origins.put(name, "withdrawn " + carried);
            return false;
        }
        java.util.List<DataType> there = new java.util.ArrayList<>();
        shared.findDataTypes(name, there);
        if (there.isEmpty()) {
            // Resolving a type brings what it is made of along: a slot's
            // function type carries in the protocol its `This` points to,
            // ahead of the protocol's own turn, which then finds it there and
            // the same. What this module brings in is this module's too
            // (issue 7c5142fe), or the author's correction of it reads as
            // another's type.
            java.util.List<String> broughtIn = carriedIn(shared, here);
            shared.resolve(here, DataTypeConflictHandler.KEEP_HANDLER);
            merge.written = true;
            if (!merge.added.contains(name)) merge.added.add(name);
            recordOrigin(origins, name, module);
            for (String part : broughtIn) {
                java.util.List<DataType> now = new java.util.ArrayList<>();
                shared.findDataTypes(part, now);
                if (now.isEmpty()) continue;
                if (!merge.added.contains(part)) merge.added.add(part);
                if (originOf(origins, part).isEmpty()) recordOrigin(origins, part, module);
            }
            return true;
        }
        DataType theirs = exactly(there, name);
        if (theirs == null) theirs = there.get(0);
        if (theirs instanceof ghidra.program.model.data.Enum sharedEnum
            && here instanceof ghidra.program.model.data.Enum ownEnum) {
            int merged = mergeEnum(ownEnum, sharedEnum);
            if (merged < 0 && take) {
                // The author's correction, or an agreed proposal: this
                // review's members take the shared enum's clashing ones'
                // place; members no one disputes stay.
                takeEnum(ownEnum, sharedEnum);
                if (!merge.taken.contains(name)) merge.taken.add(name);
                merge.origins.put(name, originOf(origins, name));
                merge.written = true;
                recordOrigin(origins, name, module);
                return true;
            }
            if (merged < 0) { recordConflict(merge, origins, name); return false; }
            if (merged > 0 && !merge.amended.contains(name)) merge.amended.add(name);
            return merged > 0;
        }
        // An equivalent structure whose members' types are named differently
        // is the normalisation the archive has not had yet — `_func_5 *Hook`
        // against `AMD_SOC_INFO_PPI_RN_Hook *Hook`. It is reported like a
        // difference so the publish that carries the names can take it, and
        // the archive then holds the names every module after it reads.
        boolean sameShape = sameShape(here, theirs, new java.util.HashSet<>());
        if (!sameShape || memberTypesRenamed(here, theirs)) {
            // Names given where the shared copy had only placeholders — a
            // field `Unknown08` named, a member type Ghidra called `_func_3`
            // named after its slot, a `param_1` named — and nothing else
            // different: the same type better read, an amendment, not a
            // replacement.
            if (replaceable(here, theirs) && onlyNamesGiven(here, theirs, new java.util.HashSet<>())) {
                if (!merge.amended.contains(name)) merge.amended.add(name);
                amendShared(shared, theirs, here);
                merge.written = true;
                recordOrigin(origins, name, module);
                return true;
            }
            if (take && replaceable(here, theirs)) {
                if (!merge.taken.contains(name)) merge.taken.add(name);
                merge.origins.put(name, originOf(origins, name));
                replaceShared(shared, theirs, here);
                merge.written = true;
                recordOrigin(origins, name, module);
                return true;
            }
            recordConflict(merge, origins, name);
            return false;
        }
        int merged = mergeComments(here, theirs);
        if (merged < 0) { recordConflict(merge, origins, name); return false; }
        if (merged > 0 && !merge.amended.contains(name)) merge.amended.add(name);
        return merged > 0;
    }

    /**
     * Whether `ours` is `theirs` with names given where `theirs` had only
     * placeholders, and nothing else: the same layout, member for member, at
     * every depth; a field named where the shared copy says `Unknown…`,
     * `field_0x…` or nothing; a member type named where Ghidra had made one
     * up (`_func_N`, a `.conflict` copy); a parameter named where it was
     * `param_N`. At least one such name must differ — otherwise the two are
     * simply the same.
     */
    private static boolean onlyNamesGiven(DataType ours, DataType theirs, java.util.Set<String> seen) {
        boolean[] given = {false};
        return namesOnlyGiven(ours, theirs, seen, given) && given[0];
    }

    /**
     * A member function type the shared archive holds under an older owner's
     * name for it — after the structure's tag, `_AMD_CPM_TABLE_PROTOCOL_IoRead8`
     * — where the module's is named after the typedef, as `memberStem` names it
     * now. Every publish renames the program's copy to the typedef's name, so
     * without this the two never met again: `take_shared` brought the tag's
     * names in, the publish renamed them, and the merge refused its own
     * normalisation as a conflict (issue 764c15b7). The same function under
     * the name the archive should have: an amendment.
     */
    static boolean tagStemmedMember(DataType ours, DataType theirs) {
        if (!(ours instanceof ghidra.program.model.data.FunctionDefinition)
            || !(theirs instanceof ghidra.program.model.data.FunctionDefinition)) return false;
        return ("_" + withoutConflictCopy(ours.getName())).equals(withoutConflictCopy(theirs.getName()));
    }

    private static boolean namesOnlyGiven(DataType a, DataType b, java.util.Set<String> seen, boolean[] given) {
        if (a == null || b == null) return a == b;
        if (!seen.add(a.getPathName() + "|" + b.getPathName())) return true;
        if (namesItsFunction(a) && !(b instanceof ghidra.program.model.data.TypeDef)) {
            return namesOnlyGiven(((ghidra.program.model.data.TypeDef) a).getBaseDataType(), b, seen, given);
        }
        if (namesItsFunction(b) && !(a instanceof ghidra.program.model.data.TypeDef)) {
            return namesOnlyGiven(a, ((ghidra.program.model.data.TypeDef) b).getBaseDataType(), seen, given);
        }
        if (!withoutConflictCopy(a.getName()).equals(withoutConflictCopy(b.getName()))) {
            if (!(madeUpTypeName(b.getName()) && !madeUpTypeName(a.getName())) && !tagStemmedMember(a, b)) {
                // Pointers and arrays carry their target's name: compared below.
                if (!(a instanceof ghidra.program.model.data.Pointer) && !(a instanceof ghidra.program.model.data.Array)) {
                    return false;
                }
            } else {
                given[0] = true;
            }
        }
        if (a instanceof ghidra.program.model.data.Pointer p && b instanceof ghidra.program.model.data.Pointer q) {
            return p.getLength() == q.getLength() && namesOnlyGiven(p.getDataType(), q.getDataType(), seen, given);
        }
        if (a instanceof ghidra.program.model.data.Array p && b instanceof ghidra.program.model.data.Array q) {
            return p.getNumElements() == q.getNumElements() && namesOnlyGiven(p.getDataType(), q.getDataType(), seen, given);
        }
        if (a instanceof ghidra.program.model.data.TypeDef p && b instanceof ghidra.program.model.data.TypeDef q) {
            return namesOnlyGiven(p.getDataType(), q.getDataType(), seen, given);
        }
        if (a instanceof ghidra.program.model.data.Structure p && b instanceof ghidra.program.model.data.Structure q) {
            return fieldsOnlyGiven(p, q, seen, given);
        }
        if (a instanceof ghidra.program.model.data.Composite p && b instanceof ghidra.program.model.data.Composite q) {
            if ((p instanceof ghidra.program.model.data.Union) != (q instanceof ghidra.program.model.data.Union)) return false;
            ghidra.program.model.data.DataTypeComponent[] left = p.getDefinedComponents();
            ghidra.program.model.data.DataTypeComponent[] right = q.getDefinedComponents();
            if (p.getLength() != q.getLength() || left.length != right.length) return false;
            for (int i = 0; i < left.length; i++) {
                if (left[i].getOffset() != right[i].getOffset() || left[i].getLength() != right[i].getLength()) return false;
                String mine = left[i].getFieldName();
                String shared = right[i].getFieldName();
                if (!java.util.Objects.equals(mine, shared)) {
                    if (!placeholderField(shared) || placeholderField(mine)) return false;
                    given[0] = true;
                }
                if (!namesOnlyGiven(left[i].getDataType(), right[i].getDataType(), seen, given)) return false;
            }
            return true;
        }
        if (a instanceof ghidra.program.model.data.FunctionDefinition p
            && b instanceof ghidra.program.model.data.FunctionDefinition q) {
            ghidra.program.model.data.ParameterDefinition[] left = p.getArguments();
            ghidra.program.model.data.ParameterDefinition[] right = q.getArguments();
            if (left.length != right.length || p.hasVarArgs() != q.hasVarArgs()
                || !java.util.Objects.equals(p.getCallingConventionName(), q.getCallingConventionName())) return false;
            if (!namesOnlyGiven(p.getReturnType(), q.getReturnType(), seen, given)) return false;
            for (int i = 0; i < left.length; i++) {
                String mine = left[i].getName();
                String shared = right[i].getName();
                if (!java.util.Objects.equals(mine, shared)) {
                    if (!placeholderParameter(shared) || placeholderParameter(mine)) return false;
                    given[0] = true;
                }
                if (!namesOnlyGiven(left[i].getDataType(), right[i].getDataType(), seen, given)) return false;
            }
            return true;
        }
        return a.isEquivalent(b) || sameShape(a, b, new java.util.HashSet<>());
    }

    /**
     * A structure read further than the shared copy: every shared field is
     * the module's at the same offset and size, named where the shared one
     * was a placeholder — or it is filler, a placeholder over bytes nobody
     * typed (`UINT8 Unknown04[24]`, `undefined4`), and the module's fields
     * cut it into what the code proves, none of them crossing its edges.
     * Fields where the shared copy holds no field at all are added. The
     * size stays the same, and a field the shared copy names keeps its
     * place, size and name.
     */
    private static boolean fieldsOnlyGiven(ghidra.program.model.data.Structure ours,
                                           ghidra.program.model.data.Structure theirs,
                                           java.util.Set<String> seen, boolean[] given) {
        if (ours.getLength() != theirs.getLength()) return false;
        ghidra.program.model.data.DataTypeComponent[] left = ours.getDefinedComponents();
        ghidra.program.model.data.DataTypeComponent[] right = theirs.getDefinedComponents();
        for (ghidra.program.model.data.DataTypeComponent shared : right) {
            int start = shared.getOffset(), end = start + shared.getLength();
            boolean filler = placeholderField(shared.getFieldName()) && filler(shared.getDataType());
            ghidra.program.model.data.DataTypeComponent same = null;
            for (ghidra.program.model.data.DataTypeComponent mine : left) {
                if (mine.getOffset() == start && mine.getLength() == shared.getLength()) { same = mine; break; }
            }
            if (same != null) {
                String mine = same.getFieldName(), theirName = shared.getFieldName();
                if (!java.util.Objects.equals(mine, theirName)) {
                    if (!placeholderField(theirName) || placeholderField(mine)) return false;
                    given[0] = true;
                }
                // Bytes the module typed where the shared copy had none.
                if (filler && !filler(same.getDataType())) { given[0] = true; continue; }
                if (!namesOnlyGiven(same.getDataType(), shared.getDataType(), seen, given)) return false;
                continue;
            }
            // A field the shared copy names, moved, resized or gone: a replacement.
            if (!filler) return false;
            for (ghidra.program.model.data.DataTypeComponent mine : left) {
                int from = mine.getOffset(), to = from + mine.getLength();
                if (to <= start || from >= end) continue;
                if (from < start || to > end) return false;
                if (!placeholderField(mine.getFieldName()) || !filler(mine.getDataType())) given[0] = true;
            }
        }
        // The module's fields over bytes the shared copy left without a field.
        for (ghidra.program.model.data.DataTypeComponent mine : left) {
            int from = mine.getOffset(), to = from + mine.getLength();
            boolean covered = false;
            for (ghidra.program.model.data.DataTypeComponent shared : right) {
                int start = shared.getOffset(), end = start + shared.getLength();
                if (to > start && from < end) { covered = true; break; }
            }
            if (!covered) given[0] = true;
        }
        return true;
    }

    /** Bytes nobody typed: `undefined`, `undefinedN`, or an array of one-byte elements. */
    static boolean filler(DataType type) {
        if (type == null) return true;
        if (type instanceof ghidra.program.model.data.TypeDef def) type = def.getBaseDataType();
        if (type instanceof ghidra.program.model.data.Undefined || type instanceof ghidra.program.model.data.DefaultDataType) return true;
        if (type instanceof ghidra.program.model.data.Array array) {
            DataType element = array.getDataType();
            if (element instanceof ghidra.program.model.data.TypeDef def) element = def.getBaseDataType();
            return element.getLength() == 1 && (element instanceof ghidra.program.model.data.Undefined
                || element instanceof ghidra.program.model.data.DefaultDataType
                || element instanceof ghidra.program.model.data.ByteDataType
                || element instanceof ghidra.program.model.data.UnsignedCharDataType
                || element instanceof ghidra.program.model.data.CharDataType
                || element instanceof ghidra.program.model.data.SignedByteDataType);
        }
        return false;
    }

    /** A type name Ghidra made up: an inline function type, or a `.conflict` copy. */
    static boolean madeUpTypeName(String name) {
        if (name == null) return true;
        String bare = name.replace(" ", "").replaceAll("\\*+$", "");
        return bare.matches("_func_\\d+(\\.conflict\\d*)?") || bare.matches(".*\\.conflict\\d*");
    }

    /** A field name that says nobody knew: none, `Unknown…`, `field_0x…`, `field1_0x…`. */
    static boolean placeholderField(String name) {
        return name == null || name.isEmpty() || name.matches("(?i)unknown[0-9a-f_]*")
            || name.matches("field\\d*_0x[0-9a-fA-F]+");
    }

    /** A parameter name Ghidra made up. */
    static boolean placeholderParameter(String name) {
        return name == null || name.isEmpty() || name.matches("param_\\d+");
    }

    /**
     * The function-pointer members of the review's structures, named after the
     * structure and the field. The decompiler makes one type per inline member
     * and names it `_func_N` per program, in the order it parsed them: the same
     * member is `_func_1` here and `_func_7` in the next module, and two
     * structures can come to share one name — which is how the shared archive
     * came to hold `.conflict` copies of a component. A name made from the
     * structure and the field belongs to one member of one structure and cannot
     * collide. The field's name and comment stay where they are: only the
     * component's type changes.
     *
     * Run at every publish over the types the review recorded, so a type
     * defined before this existed is renamed once, and its recorded C with it —
     * a change of the review document, so the publish after it is a revision.
     */
    private boolean nameFunctionPointerMembers() {
        boolean changed = false;
        java.util.List<DataType> left = new java.util.ArrayList<>();
        for (String name : new java.util.ArrayList<>(Harvest.reviewTypes(program).keySet())) {
            DataType type = find(program.getDataTypeManager(), name);
            if (type == null || type.getDataTypeManager() != program.getDataTypeManager()) continue;
            for (DataType nested : programTypesWithin(type)) {
                if (nameFunctionPointerMembers(nested, false, null, left)) changed = true;
            }
            if (!nameFunctionPointerMembers(type, false, null, left)) continue;
            changed = true;
            Harvest.recordType(program, type.getName(), ExportCode.typeC(type));
        }
        removeUnusedParserTypes(left);
        return changed;
    }

    /**
     * The structures and typedefs `type` is built of, at any depth — through
     * fields, pointers and arrays — that this program made rather than took
     * from an archive. One text defines a structure and the structures it
     * holds together, and only the type it ends with is the one the call
     * answers: the others' function members were left `_func_N` (issue
     * 7f2d75ae). A type from EDK2 or the shared archive is not this review's
     * to rename.
     */
    private static java.util.List<DataType> programTypesWithin(DataType type) {
        java.util.List<DataType> found = new java.util.ArrayList<>();
        java.util.Set<Long> seen = new java.util.HashSet<>();
        ghidra.program.model.data.DataTypeManager manager = type.getDataTypeManager();
        if (manager == null) return found;
        seen.add(manager.getID(type));
        java.util.ArrayDeque<DataType> next = new java.util.ArrayDeque<>();
        next.add(type);
        while (!next.isEmpty()) {
            DataType at = next.poll();
            DataType base = at instanceof ghidra.program.model.data.TypeDef def ? def.getDataType() : at;
            if (!(base instanceof ghidra.program.model.data.Composite composite)) continue;
            // A typedef's structure is named through the typedef, as a review
            // names it (`HASH_INTERFACE_HashInit`): only its fields go on.
            java.util.List<DataType> parts = new java.util.ArrayList<>();
            for (ghidra.program.model.data.DataTypeComponent component : composite.getDefinedComponents()) {
                parts.add(component.getDataType());
            }
            for (DataType part : parts) {
                while (part instanceof ghidra.program.model.data.Pointer
                       || part instanceof ghidra.program.model.data.Array) {
                    part = part instanceof ghidra.program.model.data.Pointer pointer
                        ? pointer.getDataType() : ((ghidra.program.model.data.Array) part).getDataType();
                }
                if (!(part instanceof ghidra.program.model.data.TypeDef)
                    && !(part instanceof ghidra.program.model.data.Composite)) continue;
                if (part.getDataTypeManager() != manager || !madeHere(part)) continue;
                if (!seen.add(manager.getID(part))) continue;
                found.add(part);
                next.add(part);
            }
        }
        return found;
    }

    /** A type this program made: no archive it was taken from. */
    private static boolean madeHere(DataType type) {
        ghidra.program.model.data.SourceArchive archive = type.getSourceArchive();
        return archive == null || archive.getSourceArchiveID() == null
            || archive.getArchiveType() == ghidra.program.model.data.ArchiveType.PROGRAM;
    }

    /**
     * The parser's `_func_N` types a member no longer uses, gone from the
     * program when nothing else uses them either (issue 85624707): left
     * behind, each is one more type the shared archive holds under a name
     * another module gives a different signature.
     */
    private void removeUnusedParserTypes(java.util.List<DataType> left) {
        ghidra.program.model.data.DataTypeManager manager = program.getDataTypeManager();
        for (DataType type : left) {
            if (type.getDataTypeManager() != manager || type.isDeleted()) continue;
            if (!type.getName().matches("_func_\\d+")) continue;
            if (!typeUsedBy(type, 1).isEmpty()) continue;
            manager.remove(type);
        }
    }

    /**
     * `declared`: the C of this call wrote the member's prototype, so a named
     * signature type the program already holds under `STRUCT_field` takes that
     * prototype — the name is the member's, and the C is what the review said
     * it is (issue 85624707). At a publish nothing was declared, and a named
     * type the program holds is kept as it is. `replaced` gets the names of
     * the named types whose signature changed; `left` the definitions the
     * members no longer use.
     */
    private static boolean nameFunctionPointerMembers(DataType type, boolean declared,
                                                      java.util.List<String> replaced,
                                                      java.util.List<DataType> left) {
        DataType base = type instanceof ghidra.program.model.data.TypeDef def ? def.getBaseDataType() : type;
        if (!(base instanceof ghidra.program.model.data.Composite composite)) return false;
        boolean changed = false;
        for (ghidra.program.model.data.DataTypeComponent component : composite.getDefinedComponents()) {
            DataType fieldType = component.getDataType();
            boolean pointer = fieldType instanceof ghidra.program.model.data.Pointer;
            DataType target = pointer
                ? ((ghidra.program.model.data.Pointer) fieldType).getDataType() : fieldType;
            if (!(target instanceof ghidra.program.model.data.FunctionDefinition definition)) continue;
            String field = component.getFieldName();
            if (field == null || field.isEmpty()) continue;
            String wanted = memberStem(type) + "_" + field;
            if (wanted.equals(definition.getName())) continue;
            // Only a name the review did not give is replaced: the parser's
            // `_func_N` and its `.conflict` copies, and this member's own name
            // as an older owner made it (after the tag, or a `.conflict` of
            // it). A function type the review named — IDS_HOOK_FUNCTION, used
            // as `IDS_HOOK_FUNCTION *Hook` — keeps its name, or taking the
            // shared copy of the structure undoes itself.
            if (!madeUpMemberName(definition.getName(), wanted, field)) continue;
            try {
                ghidra.program.model.data.DataTypeManager manager = composite.getDataTypeManager();
                DataType copied = definition.copy(manager);
                copied.setName(wanted);
                try {
                    String said = definition.getDescription();
                    if (said != null && !said.isEmpty()) copied.setDescription(said);
                } catch (Exception refused) {
                    // A function definition refuses a description on its
                    // in-memory copy; what a reader sees is the field's own
                    // comment, and that stays with the component.
                }
                DataType resolved = manager.resolve(copied, DataTypeConflictHandler.KEEP_HANDLER);
                if (declared && resolved instanceof ghidra.program.model.data.FunctionDefinition existing
                    && copied instanceof ghidra.program.model.data.FunctionDefinition fresh
                    && !sameSignature(existing, fresh)) {
                    // The convention the C cannot say (EFIAPI) stays as the
                    // program's type has it.
                    if (ghidra.program.model.lang.CompilerSpec.CALLING_CONVENTION_unknown
                            .equals(fresh.getCallingConventionName())) {
                        fresh.setCallingConvention(existing.getCallingConventionName());
                    }
                    existing.replaceWith(fresh);
                    if (replaced != null) replaced.add(existing.getName());
                }
                DataType replacement = pointer ? manager.getPointer(resolved) : resolved;
                if (composite instanceof ghidra.program.model.data.Structure structure) {
                    structure.replaceAtOffset(component.getOffset(), replacement, component.getLength(),
                                              component.getFieldName(), component.getComment());
                } else {
                    // A union has no place to replace at: its members all
                    // start at zero, and only their order tells them apart.
                    int ordinal = component.getOrdinal();
                    int length = component.getLength();
                    String comment = component.getComment();
                    composite.delete(ordinal);
                    composite.insert(ordinal, replacement, length, field, comment);
                }
                if (left != null) left.add(definition);
                changed = true;
            } catch (Exception error) {
                System.out.println("OWNER TYPE member " + wanted + ": " + error.getMessage());
            }
        }
        return changed;
    }

    /**
     * A member function type's name no review gave it: the parser's, or one
     * made after a structure and this field — this structure's under its tag,
     * or another structure's whose member the review reused
     * (`PROBE_PPI_Run *Run` in PROBE2_PPI). See `nameFunctionPointerMembers`.
     */
    static boolean madeUpMemberName(String name, String wanted, String field) {
        return madeUpTypeName(name) || ("_" + wanted).equals(name) || (name != null && name.endsWith("_" + field));
    }

    /**
     * What a structure's function members are named after: the typedef that
     * names the structure, as a review names it, when the structure itself —
     * its tag, `_CCX_VH_SMU_SERVICES_PPI` — is what the C defined. Without
     * it the members of one structure came out under two names, the tag's
     * and the typedef's, depending on which text defined it last.
     */
    private static String memberStem(DataType type) {
        String name = type.getName();
        if (type instanceof ghidra.program.model.data.TypeDef || !name.startsWith("_")) return name;
        ghidra.program.model.data.DataTypeManager manager = type.getDataTypeManager();
        if (manager == null) return name;
        java.util.List<DataType> held = new java.util.ArrayList<>();
        manager.findDataTypes(name.substring(1), held);
        long id = manager.getID(type);
        for (DataType candidate : held) {
            if (candidate.getDataTypeManager() == manager
                && candidate instanceof ghidra.program.model.data.TypeDef def
                && def.getDataType() != null && manager.getID(def.getDataType()) == id) {
                return candidate.getName();
            }
        }
        return name;
    }

    /**
     * The same type under its other name — the structure a typedef names, or
     * the typedef that names a structure — recorded again where the review
     * recorded it: a type defined, or taken from the shared types, under one
     * name left the other's text as it was before, and the publish read that
     * stale text.
     */
    private void recordOtherName(DataType type) {
        DataType other = null;
        if (type instanceof ghidra.program.model.data.TypeDef def) {
            other = def.getDataType();
        } else {
            String stem = memberStem(type);
            if (!stem.equals(type.getName())) other = find(program.getDataTypeManager(), stem);
        }
        if (other == null || other.getName().equals(type.getName())
            || other.getDataTypeManager() != program.getDataTypeManager()
            || !Harvest.reviewTypes(program).containsKey(other.getName())) return;
        Harvest.recordType(program, other.getName(), ExportCode.typeC(other));
    }

    /** The same return, parameters and varargs; the convention is not the C's. */
    private static boolean sameSignature(ghidra.program.model.data.FunctionDefinition a,
                                         ghidra.program.model.data.FunctionDefinition b) {
        if (a.hasVarArgs() != b.hasVarArgs() || !a.getReturnType().isEquivalent(b.getReturnType())) return false;
        ghidra.program.model.data.ParameterDefinition[] mine = a.getArguments(), theirs = b.getArguments();
        if (mine.length != theirs.length) return false;
        for (int i = 0; i < mine.length; i++) {
            if (!mine[i].getDataType().isEquivalent(theirs[i].getDataType())) return false;
            if (!java.util.Objects.equals(mine[i].getName(), theirs[i].getName())) return false;
        }
        return true;
    }

    /**
     * Whether two equivalent composites name their members' types
     * differently: the same layout, written when the members were still
     * `_func_N` and written again after they were named.
     */
    private static boolean memberTypesRenamed(DataType here, DataType theirs) {
        DataType ownBase = here instanceof ghidra.program.model.data.TypeDef def ? def.getBaseDataType() : here;
        DataType sharedBase = theirs instanceof ghidra.program.model.data.TypeDef def ? def.getBaseDataType() : theirs;
        if (!(ownBase instanceof ghidra.program.model.data.Composite mine)
            || !(sharedBase instanceof ghidra.program.model.data.Composite shared)) return false;
        ghidra.program.model.data.DataTypeComponent[] from = mine.getDefinedComponents();
        ghidra.program.model.data.DataTypeComponent[] to = shared.getDefinedComponents();
        if (from.length != to.length) return false;
        for (int i = 0; i < from.length; i++) {
            String left = from[i].getDataType().getName();
            String right = to[i].getDataType().getName();
            if (left == null || right == null) continue;
            if (!withoutConflictCopy(left).equals(withoutConflictCopy(right))) return true;
        }
        return false;
    }

    /** The description and the field comments, as `ghidra_type_definition` shows them. */
    private static boolean sameTexts(DataType here, DataType theirs) {
        JsonObject mine = TypeText.describe(here).getAsJsonObject();
        JsonObject shared = TypeText.describe(theirs).getAsJsonObject();
        if (!java.util.Objects.equals(mine.get("description"), shared.get("description"))) return false;
        JsonArray left = mine.has("fields") ? mine.getAsJsonArray("fields") : new JsonArray();
        JsonArray right = shared.has("fields") ? shared.getAsJsonArray("fields") : new JsonArray();
        if (left.size() != right.size()) return false;
        for (int i = 0; i < left.size(); i++) {
            if (!java.util.Objects.equals(left.get(i).getAsJsonObject().get("comment"),
                                          right.get(i).getAsJsonObject().get("comment"))) return false;
        }
        return true;
    }

    /** A typedef whose base is a function definition of the same name, `.conflict` aside. */
    static boolean namesItsFunction(DataType type) {
        if (!(type instanceof ghidra.program.model.data.TypeDef def)) return false;
        DataType base = def.getBaseDataType();
        return base instanceof ghidra.program.model.data.FunctionDefinition
            && withoutConflictCopy(base.getName()).equals(withoutConflictCopy(def.getName()));
    }

    /**
     * A name with Ghidra's `.conflict` suffix taken off. The archive stores a
     * type under `X.conflict` when it already holds another type named `X` —
     * a typedef and the function it names, say — and stores it so again at
     * every merge: `X.conflict` against `X` is the same type, not a name to
     * give, or every publish would write it again.
     */
    static String withoutConflictCopy(String name) {
        return name == null ? null : name.replaceAll("\\.conflict\\d*(?=[\\s*\\[]|$)", "");
    }

    /**
     * The same type under its two names. `isEquivalent` of a function
     * definition compares the description as well, and a copy the archive made
     * can carry one the twin does not; the signature is what says the two are
     * one type.
     */
    private static boolean sameShapeIgnoringComments(DataType twin, DataType copy) {
        if (twin instanceof ghidra.program.model.data.FunctionDefinition a
            && copy instanceof ghidra.program.model.data.FunctionDefinition b) {
            String left = a.getPrototypeString(false).replace(a.getName(), "#");
            String right = b.getPrototypeString(false).replace(b.getName(), "#");
            return left.equals(right);
        }
        return twin.isEquivalent(copy);
    }

    /** The types a structure is made of that this review also defines. */
    private static java.util.List<DataType> membersOf(DataType type,
                                                      java.util.TreeMap<String, DataType> ours) {
        java.util.List<DataType> found = new java.util.ArrayList<>();
        DataType base = type instanceof ghidra.program.model.data.TypeDef def ? def.getBaseDataType() : type;
        if (!(base instanceof ghidra.program.model.data.Composite composite)) return found;
        for (ghidra.program.model.data.DataTypeComponent component : composite.getDefinedComponents()) {
            DataType field = component.getDataType();
            DataType target = field instanceof ghidra.program.model.data.Pointer pointer
                ? pointer.getDataType() : field;
            if (target == null) continue;
            DataType memberBase = target instanceof ghidra.program.model.data.TypeDef def
                ? def.getBaseDataType() : target;
            if (memberBase == null) continue;
            String name = memberBase.getName();
            if (name == null || name.isEmpty()) continue;
            // A review type, a type a review's structure is a typedef of, or a
            // function-pointer member normalised to `<STRUCT>_<field>`: the
            // three the archive has to be told about before the structure.
            boolean review = ours.containsKey(name) || name.startsWith(type.getName() + "_");
            if (!review) continue;
            if (!found.contains(memberBase)) found.add(memberBase);
        }
        return found;
    }

    /**
     * The `.conflict` copies an older merge left behind. Ghidra names an
     * incoming type that way when the archive already holds one of its name,
     * and a component resolved implicitly could be stored so while its twin
     * stayed the type in use — the archive then carried a name that says
     * "conflict" for a type that is not one. A copy that is the same type as
     * its twin is a duplicate: the twin takes its uses, and it goes.
     *
     * One repair can make the next: a structure whose member was a copy reads
     * the same as its own copy once the member is the twin. The passes go on
     * until one finds nothing, so a publish leaves nothing for the next.
     */
    /**
     * The repair a merge ends with, run when an owner starts: a publish that
     * changes nothing never merges, so a wrapper or a lone `.conflict` copy an
     * older build left would stay until some module changed a type (issue
     * a80f7518). Saved only when it found something.
     */
    private void repairSharedArchive() {
        if (!isArchive(reviewTypes)) return;
        try (FileChannel channel = lockChannel(reviewTypes); FileLock lock = channel.lock()) {
            FileDataTypeManager shared = FileDataTypeManager.openFileArchive(reviewTypes, true);
            try {
                boolean changed;
                int transaction = shared.startTransaction("repair at start");
                try {
                    changed = repairConflictNames(shared);
                } finally {
                    shared.endTransaction(transaction, true);
                }
                if (changed) {
                    shared.save();
                    System.out.println("OWNER TYPE repaired the shared archive at start");
                }
            } finally {
                shared.close();
            }
        } catch (Exception error) {
            System.out.println("OWNER TYPE repair at start: " + error.getMessage());
        }
    }

    private static boolean repairConflictNames(FileDataTypeManager shared) {
        boolean changed = false;
        for (int pass = 0; pass < 16 && repairConflictNamesOnce(shared); pass++) changed = true;
        return changed;
    }

    private static boolean repairConflictNamesOnce(FileDataTypeManager shared) {
        boolean changed = foldFunctionWrappers(shared);
        // Taken from the listing: `findDataTypes` reads past the suffix, so
        // asking it for `X.conflict` answers X, which then "replaces" itself.
        java.util.List<DataType> copies = new java.util.ArrayList<>();
        for (java.util.Iterator<DataType> all = shared.getAllDataTypes(); all.hasNext(); ) {
            DataType type = all.next();
            if (type.getName().endsWith(".conflict")) copies.add(type);
        }
        for (DataType copy : copies) {
            if (copy.isDeleted()) continue;
            String name = copy.getName();
            String canonical = name.substring(0, name.length() - ".conflict".length());
            java.util.List<DataType> found = new java.util.ArrayList<>();
            shared.findDataTypes(canonical, found);
            DataType twin = exactly(found, canonical, copy);
            if (twin == null) continue;
            // The same type, or a typedef that only renames the twin function:
            // either way the twin takes its uses.
            boolean same = sameShapeIgnoringComments(twin, copy)
                || (namesItsFunction(copy) && sameShapeIgnoringComments(
                        twin, ((ghidra.program.model.data.TypeDef) copy).getBaseDataType()));
            // A function definition's copy nothing in the archive points to
            // any more — its wrapper folded into the twin — goes whatever its
            // shape: it is a name that says "conflict" for nothing (a80f7518).
            if (!same && copy instanceof ghidra.program.model.data.FunctionDefinition
                && twin instanceof ghidra.program.model.data.FunctionDefinition && !referenced(shared, copy)) {
                if (shared.remove(copy)) changed = true;
                continue;
            }
            if (!same) continue;
            try {
                shared.replaceDataType(copy, twin, true);
                changed = true;
            } catch (Exception error) {
                System.out.println("OWNER TYPE repair " + name + ": " + error.getMessage());
            }
        }
        return changed;
    }

    /**
     * The parser's `typedef X X;` over the function definition X (or over its
     * `.conflict` copy) stored in the archive: the definition takes its uses
     * and it goes, so the archive holds the prototype, not a wrapper a module
     * takes back in (issues 78ba6eb8, a80f7518).
     */
    private static boolean foldFunctionWrappers(FileDataTypeManager shared) {
        boolean changed = false;
        java.util.List<ghidra.program.model.data.TypeDef> wrappers = new java.util.ArrayList<>();
        for (java.util.Iterator<DataType> all = shared.getAllDataTypes(); all.hasNext(); ) {
            if (all.next() instanceof ghidra.program.model.data.TypeDef def
                && def.getBaseDataType() instanceof ghidra.program.model.data.FunctionDefinition function
                && (function.getName().equals(def.getName())
                    || function.getName().equals(def.getName() + ".conflict"))) {
                wrappers.add(def);
            }
        }
        for (ghidra.program.model.data.TypeDef wrapper : wrappers) {
            if (wrapper.isDeleted()) continue;
            String name = wrapper.getName();
            java.util.List<DataType> found = new java.util.ArrayList<>();
            shared.findDataTypes(name, found);
            DataType definition = null;
            for (DataType type : found) {
                if (name.equals(type.getName()) && type instanceof ghidra.program.model.data.FunctionDefinition) definition = type;
            }
            if (definition == null) definition = wrapper.getBaseDataType();
            try {
                shared.replaceDataType(wrapper, definition, true);
                if (definition.getName().endsWith(".conflict")) definition.setName(name);
                changed = true;
            } catch (Exception error) {
                System.out.println("OWNER TYPE fold " + name + ": " + error.getMessage());
            }
        }
        return changed;
    }

    /** Whether another type of the archive is made of `type`: a member, a pointer, a typedef, an array, a parameter. */
    private static boolean referenced(FileDataTypeManager shared, DataType type) {
        for (java.util.Iterator<DataType> all = shared.getAllDataTypes(); all.hasNext(); ) {
            DataType other = all.next();
            if (other == type) continue;
            if (other.dependsOn(type)) return true;
            if (other instanceof ghidra.program.model.data.FunctionDefinition function) {
                if (function.getReturnType() == type) return true;
                for (ghidra.program.model.data.ParameterDefinition parameter : function.getArguments()) {
                    if (parameter.getDataType() == type) return true;
                }
            }
        }
        return false;
    }

    /** The type of exactly this name: a lookup also answers its `.conflict` copies. */
    private static DataType exactly(java.util.List<DataType> found, String name) {
        for (DataType type : found) {
            if (name.equals(type.getName())) return type;
        }
        return null;
    }

    /**
     * The twin of `copy`: of the types of exactly this name, one of the same
     * kind first. A function definition `X.conflict` has two of the name X —
     * the root wrapper `typedef X X;` and `/functions/X` — and only the
     * definition is its twin (issue a80f7518); the wrapper read as no twin and
     * the copy stayed.
     */
    private static DataType exactly(java.util.List<DataType> found, String name, DataType copy) {
        for (DataType type : found) {
            if (name.equals(type.getName()) && type.getClass().equals(copy.getClass())) return type;
        }
        if (copy instanceof ghidra.program.model.data.FunctionDefinition) {
            for (DataType type : found) {
                if (name.equals(type.getName()) && type instanceof ghidra.program.model.data.FunctionDefinition) return type;
            }
        }
        return exactly(found, name);
    }

    /** A take replaces a structure, a union or a typedef; an enum is taken by `takeEnum`. */
    private static boolean replaceable(DataType own, DataType shared) {
        return !(own instanceof ghidra.program.model.data.Enum)
            && !(shared instanceof ghidra.program.model.data.Enum);
    }

    /**
     * Everything a type says: its members with their places, values, comments
     * and descriptions. An integer is its size and sign, whatever it is called.
     */
    private static String wholeText(DataType type) {
        if (type == null) return "";
        if (type instanceof ghidra.program.model.data.TypeDef def) {
            DataType base = def.getBaseDataType();
            return base instanceof ghidra.program.model.data.AbstractIntegerDataType ? integerText(base)
                : wholeText(base);
        }
        StringBuilder text = new StringBuilder();
        if (type instanceof ghidra.program.model.data.Enum own) {
            java.util.TreeSet<String> rows = new java.util.TreeSet<>();
            for (String name : own.getNames()) rows.add(name + "=" + own.getValue(name) + "//" + said(own.getComment(name)));
            text.append("enum ").append(own.getLength()).append(own.isSigned() ? "s" : "u").append(rows);
        } else if (type instanceof ghidra.program.model.data.Composite own) {
            text.append(own instanceof ghidra.program.model.data.Union ? "union " : "struct ").append(own.getLength())
                .append(own.isPackingEnabled() ? " packed " + own.getExplicitPackingValue() : "")
                .append(" aligned ").append(own.getAlignment());
            for (ghidra.program.model.data.DataTypeComponent part : own.getDefinedComponents()) {
                text.append('\n').append(part.getOffset()).append(':').append(part.getLength()).append(' ')
                    .append(memberText(part.getDataType())).append(' ').append(said(part.getFieldName()))
                    .append("//").append(said(part.getComment()));
            }
        } else if (type instanceof ghidra.program.model.data.FunctionDefinition own) {
            text.append(own.getCallingConventionName()).append(' ')
                .append(memberText(own.getReturnType())).append(own.hasVarArgs() ? " ..." : "");
            for (ghidra.program.model.data.ParameterDefinition parameter : own.getArguments()) {
                text.append('\n').append(memberText(parameter.getDataType())).append(' ').append(said(parameter.getName()))
                    .append("//").append(said(parameter.getComment()));
            }
        } else {
            return memberText(type);
        }
        return text.append("\n//").append(said(type.getDescription())).toString();
    }

    private static String said(String text) { return text == null ? "" : text.strip(); }

    private static String integerText(DataType type) {
        return (((ghidra.program.model.data.AbstractIntegerDataType) type).isSigned() ? "int" : "uint") + type.getLength();
    }

    private static String memberText(DataType type) {
        if (type instanceof ghidra.program.model.data.BitFieldDataType bits) {
            return memberText(bits.getBaseDataType()) + ":" + bits.getBitSize() + "@" + bits.getBitOffset();
        }
        if (type instanceof ghidra.program.model.data.Pointer pointer) return memberText(pointer.getDataType()) + "*";
        if (type instanceof ghidra.program.model.data.Array array) {
            return memberText(array.getDataType()) + "[" + array.getNumElements() + "]";
        }
        DataType base = type instanceof ghidra.program.model.data.TypeDef def ? def.getBaseDataType() : type;
        if (base instanceof ghidra.program.model.data.AbstractIntegerDataType) return integerText(base);
        return type == null ? "void" : withoutConflictCopy(type.getName());
    }

    /** The shared type made to say what this module's does, comments taken out included. */
    private static void takeWhole(FileDataTypeManager shared, String name, DataType ours) throws Exception {
        DataType theirs = sharedNamed(shared, name);
        if (theirs instanceof ghidra.program.model.data.Enum there && ours instanceof ghidra.program.model.data.Enum own
            && there.getLength() == own.getLength()) {
            for (String member : there.getNames()) there.remove(member);
            for (String member : own.getNames()) there.add(member, own.getValue(member), said(own.getComment(member)));
            there.setDescription(said(own.getDescription()));
            return;
        }
        replaceShared(shared, theirs, ours);
        DataType now = sharedNamed(shared, name);
        if (now instanceof ghidra.program.model.data.Composite there && ours instanceof ghidra.program.model.data.Composite own) {
            ghidra.program.model.data.DataTypeComponent[] to = there.getDefinedComponents();
            ghidra.program.model.data.DataTypeComponent[] from = own.getDefinedComponents();
            for (int i = 0; i < to.length && i < from.length; i++) to[i].setComment(from[i].getComment());
            there.setDescription(said(own.getDescription()));
        }
    }

    /**
     * The merge of an EC module's types (`boardTypes`). What stays the module's
     * is settled first, for every type at once: one that says anything else
     * than the shared type of its name, unless `merge.take` names it, and
     * whatever is made of such a type or points to one — shared, it would name
     * another board's. Then the rest goes in. So neither the names' order nor
     * a circle of pointers changes the answer.
     */
    private static boolean mergeBoard(FileDataTypeManager shared, java.util.TreeMap<String, DataType> ours, Merge merge,
                                      JsonObject origins, String module) throws Exception {
        java.util.TreeMap<String, DataType> all = new java.util.TreeMap<>();
        java.util.ArrayDeque<DataType> open = new java.util.ArrayDeque<>(ours.values());
        while (!open.isEmpty()) {
            DataType type = open.poll();
            if (type.getName() == null || type.getName().isEmpty()) continue;
            if (all.putIfAbsent(type.getName(), type) == null) open.addAll(namedParts(type));
        }
        java.util.TreeMap<String, String> kept = new java.util.TreeMap<>();
        java.util.TreeSet<String> missing = new java.util.TreeSet<>(), taken = new java.util.TreeSet<>();
        for (java.util.Map.Entry<String, DataType> entry : all.entrySet()) {
            String name = entry.getKey();
            String carried = withdrawnWithin(entry.getValue(), merge.withdrawn);
            DataType theirs = sharedNamed(shared, name);
            if (carried != null) kept.put(name, "withdrawn " + carried);
            else if (theirs == null) missing.add(name);
            else if (!wholeText(entry.getValue()).equals(wholeText(theirs))) {
                if (merge.take.contains(name)) taken.add(name);
                else kept.put(name, originOf(origins, name));
            }
        }
        boolean more = true;
        while (more) {
            more = false;
            for (java.util.Map.Entry<String, DataType> entry : all.entrySet()) {
                if (kept.containsKey(entry.getKey())) continue;
                for (DataType part : namedParts(entry.getValue())) {
                    String why = kept.get(part.getName());
                    if (why == null) continue;
                    kept.put(entry.getKey(), why);
                    more = true;
                    break;
                }
            }
        }
        for (java.util.Map.Entry<String, String> entry : kept.entrySet()) {
            merge.conflicts.add(entry.getKey());
            merge.origins.put(entry.getKey(), entry.getValue());
        }
        missing.removeAll(kept.keySet());
        taken.removeAll(kept.keySet());
        // Parts before what is made of them: a holder taken first would bring
        // its part along as a second type beside the shared one.
        java.util.LinkedHashSet<String> order = new java.util.LinkedHashSet<>();
        for (String name : taken) partsFirst(name, all, taken, new java.util.HashSet<>(), order);
        for (String name : order) {
            merge.taken.add(name);
            merge.origins.put(name, originOf(origins, name));
            if (!wholeText(all.get(name)).equals(wholeText(sharedNamed(shared, name)))) takeWhole(shared, name, all.get(name));
            recordOrigin(origins, name, module);
        }
        for (String name : missing) {
            // A type brings what it is made of along: it may be there by now.
            if (sharedNamed(shared, name) == null) shared.resolve(all.get(name), DataTypeConflictHandler.KEEP_HANDLER);
            merge.added.add(name);
            recordOrigin(origins, name, module);
        }
        if (missing.isEmpty() && taken.isEmpty()) return false;
        merge.written = true;
        return true;
    }

    private static void partsFirst(String name, java.util.TreeMap<String, DataType> all, java.util.Set<String> among,
                                   java.util.Set<String> open, java.util.LinkedHashSet<String> order) {
        if (order.contains(name) || !open.add(name)) return;
        for (DataType part : namedParts(all.get(name))) {
            if (among.contains(part.getName())) partsFirst(part.getName(), all, among, open, order);
        }
        order.add(name);
    }

    /** The other name of a structure and its typedef: `_X` of `X`, `X` of `_X`. */
    private static String twin(String name) { return name.startsWith("_") ? name.substring(1) : "_" + name; }

    private static DataType sharedNamed(FileDataTypeManager shared, String name) {
        java.util.List<DataType> found = new java.util.ArrayList<>();
        shared.findDataTypes(name, found);
        return exactly(found, name);
    }

    /** The named types a type is made of or points to, through pointers and arrays; no plain number. */
    private static java.util.List<DataType> namedParts(DataType type) {
        java.util.List<DataType> given = new java.util.ArrayList<>(), found = new java.util.ArrayList<>();
        if (type instanceof ghidra.program.model.data.TypeDef def) given.add(def.getDataType());
        else if (type instanceof ghidra.program.model.data.Composite own) {
            for (ghidra.program.model.data.DataTypeComponent part : own.getDefinedComponents()) given.add(part.getDataType());
        } else if (type instanceof ghidra.program.model.data.FunctionDefinition own) {
            given.add(own.getReturnType());
            for (ghidra.program.model.data.ParameterDefinition parameter : own.getArguments()) given.add(parameter.getDataType());
        }
        for (DataType part : given) {
            while (part != null) {
                if (part instanceof ghidra.program.model.data.Pointer pointer) part = pointer.getDataType();
                else if (part instanceof ghidra.program.model.data.Array array) part = array.getDataType();
                else if (part instanceof ghidra.program.model.data.BitFieldDataType bits) part = bits.getBaseDataType();
                else break;
            }
            if (part instanceof ghidra.program.model.data.TypeDef || part instanceof ghidra.program.model.data.Composite
                || part instanceof ghidra.program.model.data.Enum
                || part instanceof ghidra.program.model.data.FunctionDefinition) found.add(part);
        }
        return found;
    }

    /**
     * `POST /v1/types/drop`: the types the modules in `modules` wrote taken out
     * of the archive `archive` names, without withdrawing their names: an EC's
     * types once went into the x86 archive. The sidecar may name the writer of
     * a structure or of its typedef alone: they go together. One that a type of
     * another module is made of stays, as that module's, and the answer names it;
     * so does one that `held` names with a module of this archive whose program
     * has it, and a base type (`INT8`), which is no processor's own.
     */
    private JsonObject typesDrop(HttpExchange exchange) throws Exception {
        requireLease(exchange);
        JsonObject body = body(exchange);
        File target = archiveNamed(body);
        java.util.Set<String> modules = new java.util.HashSet<>();
        for (JsonElement module : body.getAsJsonArray("modules")) modules.add(module.getAsString());
        JsonObject held = body.has("held") ? body.getAsJsonObject("held") : new JsonObject();
        java.util.Set<String> base = new java.util.HashSet<>();
        for (String[] each : ApplyItEc.BASE_TYPES) base.add(each[0]);
        java.util.TreeMap<String, DataType> going = new java.util.TreeMap<>();
        JsonArray dropped = new JsonArray(), kept = new JsonArray();
        if (isArchive(target)) {
            try (FileChannel channel = lockChannel(target); FileLock lock = channel.lock()) {
                JsonObject origins = readOrigins(target);
                FileDataTypeManager shared = FileDataTypeManager.openFileArchive(target, true);
                try {
                    java.util.List<DataType> all = new java.util.ArrayList<>();
                    shared.getAllDataTypes(all);
                    for (DataType type : all) {
                        String name = type.getName(), writer = originOf(origins, name);
                        if (writer.isEmpty()) writer = originOf(origins, twin(name));
                        if (!modules.contains(writer) || sharedNamed(shared, name) != type) continue;
                        String holder = string(held, name, string(held, twin(name), ""));
                        if (holder.isEmpty() && !base.contains(name)) {
                            going.put(name, type);
                            continue;
                        }
                        kept.add(name);
                        if (holder.isEmpty()) origins.remove(name); else recordOrigin(origins, name, holder);
                    }
                    boolean more = true;
                    while (more) {
                        more = false;
                        for (DataType other : all) {
                            if (going.get(other.getName()) == other) continue;
                            for (DataType part : namedParts(other)) {
                                if (going.get(part.getName()) != part) continue;
                                going.remove(part.getName());
                                kept.add(part.getName());
                                String holder = originOf(origins, other.getName());
                                if (holder.isEmpty()) holder = originOf(origins, twin(other.getName()));
                                if (holder.isEmpty()) origins.remove(part.getName());
                                else recordOrigin(origins, part.getName(), holder);
                                more = true;
                            }
                        }
                    }
                    int transaction = shared.startTransaction("types of other processors");
                    try {
                        for (java.util.Map.Entry<String, DataType> entry : going.entrySet()) {
                            shared.remove(entry.getValue());
                            origins.remove(entry.getKey());
                            dropped.add(entry.getKey());
                        }
                    } finally {
                        shared.endTransaction(transaction, true);
                    }
                    if (!going.isEmpty()) shared.save();
                    if (!going.isEmpty() || kept.size() > 0) writeOrigins(target, origins);
                } finally {
                    shared.close();
                }
            }
        }
        JsonObject answer = new JsonObject();
        answer.add("dropped", dropped);
        answer.add("kept", kept);
        return answer;
    }

    private static void recordConflict(Merge merge, JsonObject origins, String name) {
        // A type several others are made of is asked about for each of them.
        if (!merge.conflicts.contains(name)) merge.conflicts.add(name);
        merge.origins.put(name, originOf(origins, name));
    }

    /**
     * The shared archive's copy of a type replaced by this review's. The only
     * caller is the merge that applies an agreed proposal; a type the archive cannot replace — one another
     * type still holds — stops the publish with 409 rather than leaving half
     * of a correction behind.
     */
    /**
     * An amendment: the module's type takes the shared one's place, and what
     * the shared one says that the module's does not is kept — a field's
     * comment where the module's field at the same offset and length has
     * none, and the description where the module gives none. An amendment
     * only adds; a module that never wrote a comment does not erase one.
     */
    private static void amendShared(FileDataTypeManager shared, DataType theirs, DataType ours) throws Exception {
        DataType theirBase = theirs instanceof ghidra.program.model.data.TypeDef def && def.getBaseDataType() != null
            ? def.getBaseDataType() : theirs;
        java.util.Map<String, String> comments = new java.util.HashMap<>();
        if (theirBase instanceof ghidra.program.model.data.Composite composite) {
            for (ghidra.program.model.data.DataTypeComponent component : composite.getDefinedComponents()) {
                String comment = component.getComment();
                if (comment != null && !comment.isEmpty()) {
                    comments.put(component.getOffset() + ":" + component.getLength(), comment);
                }
            }
        }
        String description = theirBase.getDescription();
        ghidra.program.model.data.CategoryPath path = theirs.getCategoryPath();
        String name = theirs.getName();
        replaceShared(shared, theirs, ours);
        DataType now = shared.getDataType(path, name);
        if (now == null) return;
        DataType base = now instanceof ghidra.program.model.data.TypeDef def && def.getBaseDataType() != null
            ? def.getBaseDataType() : now;
        if (base instanceof ghidra.program.model.data.Composite composite) {
            for (ghidra.program.model.data.DataTypeComponent component : composite.getDefinedComponents()) {
                String kept = comments.get(component.getOffset() + ":" + component.getLength());
                String comment = component.getComment();
                if (kept != null && (comment == null || comment.isEmpty())) component.setComment(kept);
            }
        }
        String said = base.getDescription();
        if (description != null && !description.isEmpty() && (said == null || said.isEmpty())) {
            try { base.setDescription(description); } catch (Exception refused) { /* a type that keeps none */ }
        }
    }

    private static void replaceShared(FileDataTypeManager shared, DataType theirs, DataType ours) throws Exception {
        try {
            shared.replaceDataType(theirs, ours, true);
        } catch (Exception error) {
            throw new Failure(409, theirs.getName() + " cannot replace the shared " + theirs.getName()
                              + ": " + error.getMessage());
        }
    }

    /** The types a type is made of, directly: through pointers and arrays to the named one. */
    private static java.util.List<DataType> madeOf(DataType type) {
        java.util.List<DataType> parts = new java.util.ArrayList<>();
        if (type instanceof ghidra.program.model.data.TypeDef def) {
            parts.add(def.getDataType());
        } else if (type instanceof ghidra.program.model.data.Composite composite) {
            for (ghidra.program.model.data.DataTypeComponent component : composite.getDefinedComponents()) {
                parts.add(component.getDataType());
            }
        } else if (type instanceof ghidra.program.model.data.FunctionDefinition function) {
            parts.add(function.getReturnType());
            for (ghidra.program.model.data.ParameterDefinition parameter : function.getArguments()) {
                parts.add(parameter.getDataType());
            }
        }
        java.util.List<DataType> named = new java.util.ArrayList<>();
        for (DataType part : parts) {
            DataType at = part;
            while (at instanceof ghidra.program.model.data.Pointer || at instanceof ghidra.program.model.data.Array) {
                at = at instanceof ghidra.program.model.data.Pointer pointer
                    ? pointer.getDataType() : ((ghidra.program.model.data.Array) at).getDataType();
            }
            if (at != null) named.add(at);
        }
        return named;
    }

    /** The withdrawn name `type` is or is made of, however deep; null when none. */
    /**
     * The program's own types `type` is made of, at every depth, that the
     * shared archive does not hold yet: what resolving it will bring in. A
     * type from the EDK2 archive or a built-in one is not the module's.
     */
    private java.util.List<String> carriedIn(FileDataTypeManager shared, DataType type) {
        java.util.List<String> names = new java.util.ArrayList<>();
        ghidra.program.model.data.SourceArchive local = program.getDataTypeManager().getLocalSourceArchive();
        java.util.Set<String> seen = new java.util.HashSet<>();
        java.util.ArrayDeque<DataType> waiting = new java.util.ArrayDeque<>(madeOf(type));
        seen.add(type.getPathName());
        while (!waiting.isEmpty()) {
            DataType at = waiting.poll();
            if (!seen.add(at.getPathName())) continue;
            waiting.addAll(madeOf(at));
            String name = at.getName();
            if (name == null || name.isEmpty() || names.contains(name)) continue;
            if (at.getDataTypeManager() != program.getDataTypeManager()) continue;
            ghidra.program.model.data.SourceArchive source = at.getSourceArchive();
            if (source != null && local != null && !source.getSourceArchiveID().equals(local.getSourceArchiveID())) continue;
            java.util.List<DataType> there = new java.util.ArrayList<>();
            shared.findDataTypes(name, there);
            if (there.isEmpty()) names.add(name);
        }
        return names;
    }

    private static String withdrawnWithin(DataType type, JsonObject withdrawn) {
        if (withdrawn.size() == 0) return null;
        java.util.Set<String> seen = new java.util.HashSet<>();
        java.util.ArrayDeque<DataType> waiting = new java.util.ArrayDeque<>();
        waiting.add(type);
        while (!waiting.isEmpty()) {
            DataType at = waiting.poll();
            if (!seen.add(at.getPathName())) continue;
            if (withdrawn.has(at.getName())) return at.getName();
            waiting.addAll(madeOf(at));
        }
        return null;
    }

    /**
     * Takes a type out of the shared archive: a name that turned out false. A
     * typedef and the structure it names are one type and go together; another
     * archive type using either refuses it, since Ghidra would rewrite that type
     * around the gap. `names` withdraws several as one set, refused only when a
     * type outside the set uses a member: types that point at each other go so. Who and why go in a sidecar with the type's C, which is
     * also what keeps a module holding a copy from publishing the name back. A
     * module's own copy stays: `ghidra_type_uses` lists what still names it.
     */
    private JsonObject withdrawShared(JsonObject body) throws Exception {
        // Several names go as one set: types that use only each other — a
        // cycle of pointers among them — can never be withdrawn one by one,
        // and the set is refused only when a type outside it uses a member.
        java.util.List<String> names = new java.util.ArrayList<>();
        if (body.has("names") && body.get("names").isJsonArray()) {
            for (JsonElement each : body.getAsJsonArray("names")) {
                String trimmed = each.getAsString().trim();
                if (!trimmed.isEmpty() && !names.contains(trimmed)) names.add(trimmed);
            }
        }
        if (body.has("name")) {
            String trimmed = body.get("name").getAsString().trim();
            if (!trimmed.isEmpty() && !names.contains(trimmed)) names.add(0, trimmed);
        }
        if (names.isEmpty()) throw new Failure(400, "name is required");
        String name = names.get(0);
        String reason = string(body, "reason", "").trim();
        if (reason.isEmpty()) throw new Failure(400, "taking a type out of the shared archive needs a reason");
        // The archive the server names — its copy of the current version, kept
        // as the next one when this is done — or the one beside the projects.
        File target = archiveNamed(body);
        if (!target.isFile()) throw new Failure(404, "there is no shared archive here");
        String alternate = name.startsWith("_") ? name.substring(1) : "_" + name;
        JsonArray gone = new JsonArray();
        try (FileChannel channel = lockChannel(target); FileLock lock = channel.lock()) {
            JsonObject withdrawn = readWithdrawn(target);
            FileDataTypeManager shared = FileDataTypeManager.openFileArchive(target, true);
            try {
                java.util.Map<String, DataType> group = new java.util.LinkedHashMap<>();
                java.util.List<String> asked = new java.util.ArrayList<>();
                DataType found = null;
                for (String each : names) {
                    String other = each.startsWith("_") ? each.substring(1) : "_" + each;
                    DataType one = findAny(shared, each, other);
                    if (one == null) {
                        throw new Failure(404, withdrawn.has(each) || withdrawn.has(other)
                            ? each + " is already withdrawn from the shared archive"
                            : "no type " + each + " in the shared archive");
                    }
                    if (found == null) found = one;
                    asked.add(one.getName());
                    group.put(one.getPathName(), one);
                    if (one instanceof ghidra.program.model.data.TypeDef def
                        && def.getBaseDataType().getDataTypeManager() == shared
                        && !(def.getBaseDataType() instanceof ghidra.program.model.data.Pointer)) {
                        group.put(def.getBaseDataType().getPathName(), def.getBaseDataType());
                    }
                }
                java.util.List<DataType> all = new java.util.ArrayList<>();
                shared.getAllDataTypes(all);
                for (DataType type : all) {
                    if (type instanceof ghidra.program.model.data.TypeDef def
                        && group.containsKey(def.getDataType().getPathName())) {
                        group.put(type.getPathName(), type);
                    }
                }
                java.util.TreeSet<String> users = new java.util.TreeSet<>();
                for (DataType type : all) {
                    if (group.containsKey(type.getPathName()) || type instanceof ghidra.program.model.data.Pointer
                        || type instanceof ghidra.program.model.data.Array) continue;
                    for (DataType part : madeOf(type)) {
                        if (group.containsKey(part.getPathName())) users.add(type.getName());
                    }
                }
                if (!users.isEmpty()) {
                    throw new Failure(409, (asked.size() == 1 ? asked.get(0) + " is"
                                            : String.join(", ", asked) + " are")
                                      + " used by other types of the shared archive: "
                                      + String.join(", ", users) + ". Withdraw or correct those first"
                                      + " — or withdraw them together, `names` listing every type of the set.");
                }
                java.util.List<DataType> order = new java.util.ArrayList<>(group.values());
                order.sort(java.util.Comparator.comparingInt(type -> type instanceof ghidra.program.model.data.TypeDef ? 0 : 1));
                JsonObject origins = readOrigins(target);
                String at = java.time.Instant.now().toString();
                int transaction = shared.startTransaction("withdraw " + String.join(", ", asked));
                boolean done = false;
                try {
                    // Every record's C is read before anything goes: a member
                    // removed first would show in its partner's C as bytes.
                    java.util.Map<String, JsonObject> records = new java.util.LinkedHashMap<>();
                    for (DataType type : order) {
                        JsonObject record = new JsonObject();
                        record.addProperty("by", leaseHolder);
                        record.addProperty("reason", reason);
                        record.addProperty("module", options.get("module"));
                        record.addProperty("at", at);
                        record.addProperty("c", ExportCode.typeC(type));
                        records.put(type.getPathName(), record);
                    }
                    java.util.List<ghidra.program.model.data.DataTypePath> paths = new java.util.ArrayList<>();
                    java.util.List<String> typeNames = new java.util.ArrayList<>();
                    for (DataType type : order) {
                        paths.add(type.getDataTypePath());
                        typeNames.add(type.getName());
                    }
                    // Within the one transaction, a member removed turns its
                    // partners' references into bytes; each partner is looked
                    // up again by its path before it goes in turn.
                    for (int index = 0; index < paths.size(); index++) {
                        String typeName = typeNames.get(index);
                        DataType still = shared.getDataType(paths.get(index));
                        if (still != null && !shared.remove(still)) {
                            throw new Failure(409, typeName + " could not be taken out of the shared archive");
                        }
                        withdrawn.add(typeName, records.get(paths.get(index).getPath()));
                        origins.remove(typeName);
                        gone.add(typeName);
                    }
                    done = true;
                } finally {
                    shared.endTransaction(transaction, done);
                }
                shared.save();
                writeWithdrawn(target, withdrawn);
                writeOrigins(target, origins);
            } finally {
                shared.close();
            }
            // What this owner reads a shared type from is a copy made at start.
            if (reviewArchive != null) reviewArchive.close();
            if (reviewTypesCopy == null) reviewTypesCopy = File.createTempFile("review-types-", ".gdt");
            Files.copy(target.toPath(), reviewTypesCopy.toPath(), StandardCopyOption.REPLACE_EXISTING);
            reviewArchive = FileDataTypeManager.openFileArchive(reviewTypesCopy, false);
        }
        JsonObject answer = identity();
        answer.add("withdrawn", gone);
        answer.addProperty("reason", reason);
        answer.addProperty("kept_in_program", findAny(program.getDataTypeManager(), name, alternate) != null);
        answer.addProperty("next", "ghidra_type_uses names the functions and modules that still use it");
        return answer;
    }

    /** The names withdrawn from the shared archive, in a sidecar beside it. */
    private static File withdrawnFile(File archive) {
        return new File(archive.getPath() + ".withdrawn.json");
    }

    private JsonObject readWithdrawn() throws Failure { return readWithdrawn(reviewTypes); }

    private static JsonObject readWithdrawn(File archive) throws Failure {
        File file = withdrawnFile(archive);
        if (!file.isFile()) return new JsonObject();
        // Unreadable is refused, not read as empty: an empty list would let a
        // publish bring back every name a review withdrew.
        try (java.io.Reader reader = new java.io.InputStreamReader(new java.io.FileInputStream(file),
                                                                   java.nio.charset.StandardCharsets.UTF_8)) {
            return com.google.gson.JsonParser.parseReader(reader).getAsJsonObject();
        } catch (Exception error) {
            throw new Failure(500, file.getName() + " cannot be read: " + error.getMessage());
        }
    }

    private static void writeWithdrawn(File archive, JsonObject withdrawn) throws Exception {
        File next = new File(withdrawnFile(archive).getPath() + ".next");
        Files.writeString(next.toPath(), withdrawn.toString(), StandardCharsets.UTF_8);
        Files.move(next.toPath(), withdrawnFile(archive).toPath(), StandardCopyOption.REPLACE_EXISTING);
    }

    /** The module that last wrote each shared type, in a sidecar beside the archive. */
    private static File originFile(File archive) {
        return new File(archive.getPath() + ".origin.json");
    }

    private JsonObject readOrigins() { return readOrigins(reviewTypes); }

    private static JsonObject readOrigins(File archive) {
        File file = originFile(archive);
        if (!file.isFile()) return new JsonObject();
        try (java.io.Reader reader = new java.io.InputStreamReader(new java.io.FileInputStream(file),
                                                                   java.nio.charset.StandardCharsets.UTF_8)) {
            com.google.gson.JsonElement read = com.google.gson.JsonParser.parseReader(reader);
            return read.isJsonObject() ? read.getAsJsonObject() : new JsonObject();
        } catch (Exception error) {
            System.out.println("OWNER ORIGINS unreadable: " + error.getMessage());
            return new JsonObject();
        }
    }

    private static void writeOrigins(File archive, JsonObject origins) {
        try (java.io.Writer writer = new java.io.OutputStreamWriter(new java.io.FileOutputStream(originFile(archive)),
                                                                    java.nio.charset.StandardCharsets.UTF_8)) {
            writer.write(origins.toString());
        } catch (Exception error) {
            System.out.println("OWNER ORIGINS not written: " + error.getMessage());
        }
    }

    private static void recordOrigin(JsonObject origins, String name, String module) {
        if (module == null || module.isEmpty()) return;
        JsonObject entry = new JsonObject();
        entry.addProperty("module", module);
        entry.addProperty("at", java.time.Instant.now().toString());
        origins.add(name, entry);
    }

    private static String originOf(JsonObject origins, String name) {
        if (!origins.has(name) || !origins.get(name).isJsonObject()) return "";
        JsonObject entry = origins.getAsJsonObject(name);
        return entry.has("module") ? entry.get("module").getAsString() : "";
    }

    /**
     * An enum grows from module to module — the ports one module writes,
     * then the ports the next one does — so the shared one takes this
     * review's members it lacks, and this review's comment where it has one
     * and the shared one's differs: the review that published last read
     * the code last. A member whose value differs, or a value another name
     * holds, is a conflict, and nothing of that enum is merged. Answers the
     * number of changes, or -1 for a conflict.
     */
    /**
     * A taken enum: every shared member that clashes with this review's —
     * the same name at another value, or this review's value under a name
     * this review has not — goes, and this review's members, comments and
     * description take their place. A member only the shared enum has, at a
     * value this review does not use, stays: another module wrote it.
     */
    static void takeEnum(ghidra.program.model.data.Enum own, ghidra.program.model.data.Enum shared) {
        for (String name : shared.getNames()) {
            long value = shared.getValue(name);
            boolean clashes = own.contains(name) ? own.getValue(name) != value : own.contains(value);
            if (clashes) shared.remove(name);
        }
        for (String name : own.getNames()) {
            String comment = own.getComment(name);
            if (shared.contains(name)) shared.remove(name);
            shared.add(name, own.getValue(name), comment == null ? "" : comment);
        }
        String description = own.getDescription();
        if (description != null && !description.isEmpty()) shared.setDescription(description);
    }

    private static int mergeEnum(ghidra.program.model.data.Enum own, ghidra.program.model.data.Enum shared) {
        for (String name : own.getNames()) {
            long value = own.getValue(name);
            if (shared.contains(name) ? shared.getValue(name) != value : shared.contains(value)) return -1;
        }
        int changes = 0;
        for (String name : own.getNames()) {
            long value = own.getValue(name);
            String comment = own.getComment(name);
            boolean commented = comment != null && !comment.isEmpty();
            if (!shared.contains(name)) {
                shared.add(name, value, commented ? comment : "");
                changes++;
            } else if (commented && !comment.equals(shared.getComment(name))) {
                shared.remove(name);
                shared.add(name, value, comment);
                changes++;
            }
        }
        String description = own.getDescription();
        if (description != null && !description.isEmpty() && !description.equals(shared.getDescription())) {
            shared.setDescription(description);
            changes++;
        }
        return changes;
    }

    /**
     * A structure that differs from the shared one only in its comments and
     * description is the same structure better explained: the shared one
     * takes this review's comments. Answers the number of changes, or -1
     * when the structures differ in more than that. Asked only of two
     * equivalent types: one that is not a composite has no members to
     * compare, and only its description can be better explained.
     */
    private static int mergeComments(DataType own, DataType shared) {
        DataType ownBase = own instanceof ghidra.program.model.data.TypeDef def ? def.getBaseDataType() : own;
        DataType sharedBase = shared instanceof ghidra.program.model.data.TypeDef def ? def.getBaseDataType() : shared;
        int changes = 0;
        if (ownBase instanceof ghidra.program.model.data.Composite mine
            && sharedBase instanceof ghidra.program.model.data.Composite theirs) {
            if (!sameShape(mine, theirs, new java.util.HashSet<>())) return -1;
            ghidra.program.model.data.DataTypeComponent[] from = mine.getDefinedComponents();
            ghidra.program.model.data.DataTypeComponent[] to = theirs.getDefinedComponents();
            for (int i = 0; i < from.length && i < to.length; i++) {
                String comment = from[i].getComment();
                if (comment != null && !comment.isEmpty() && !comment.equals(to[i].getComment())) {
                    to[i].setComment(comment);
                    changes++;
                }
            }
        }
        for (DataType[] pair : new DataType[][] {{own, shared}, {ownBase, sharedBase}}) {
            String description = pair[0].getDescription();
            if (description != null && !description.isEmpty() && !description.equals(pair[1].getDescription())) {
                pair[1].setDescription(description);
                changes++;
            }
        }
        return changes;
    }

    /**
     * Two types the same but for comments and descriptions, at every depth:
     * `isEquivalent` follows pointers and counts a comment, so one comment on a
     * field would otherwise be a difference of everything that holds the field.
     */
    private static boolean sameShape(DataType a, DataType b, java.util.Set<String> seen) {
        if (a == null || b == null) return a == b;
        if (!seen.add(a.getPathName() + "|" + b.getPathName())) return true;
        // A typedef that only renames a function of its own name — what the C
        // parser makes of `typedef UINT32 NAME(…)` — is that function.
        if (namesItsFunction(a) && !(b instanceof ghidra.program.model.data.TypeDef)) {
            return sameShape(((ghidra.program.model.data.TypeDef) a).getBaseDataType(), b, seen);
        }
        if (namesItsFunction(b) && !(a instanceof ghidra.program.model.data.TypeDef)) {
            return sameShape(a, ((ghidra.program.model.data.TypeDef) b).getBaseDataType(), seen);
        }
        if (a instanceof ghidra.program.model.data.Pointer p && b instanceof ghidra.program.model.data.Pointer q) {
            return p.getLength() == q.getLength() && sameShape(p.getDataType(), q.getDataType(), seen);
        }
        if (a instanceof ghidra.program.model.data.Array p && b instanceof ghidra.program.model.data.Array q) {
            return p.getNumElements() == q.getNumElements() && sameShape(p.getDataType(), q.getDataType(), seen);
        }
        if (a instanceof ghidra.program.model.data.TypeDef p && b instanceof ghidra.program.model.data.TypeDef q) {
            return sameShape(p.getDataType(), q.getDataType(), seen);
        }
        if (a instanceof ghidra.program.model.data.Composite p && b instanceof ghidra.program.model.data.Composite q) {
            ghidra.program.model.data.DataTypeComponent[] left = p.getDefinedComponents();
            ghidra.program.model.data.DataTypeComponent[] right = q.getDefinedComponents();
            if (p.getClass() != q.getClass() && (p instanceof ghidra.program.model.data.Union) != (q instanceof ghidra.program.model.data.Union)) return false;
            if (p.getLength() != q.getLength() || left.length != right.length) return false;
            for (int i = 0; i < left.length; i++) {
                if (left[i].getOffset() != right[i].getOffset() || left[i].getLength() != right[i].getLength()
                    || !java.util.Objects.equals(left[i].getFieldName(), right[i].getFieldName())
                    || !sameShape(left[i].getDataType(), right[i].getDataType(), seen)) return false;
            }
            return true;
        }
        if (a instanceof ghidra.program.model.data.FunctionDefinition p && b instanceof ghidra.program.model.data.FunctionDefinition q) {
            return sameShapeIgnoringComments(p, q);
        }
        return a.isEquivalent(b);
    }

    /**
     * The places a jump of `function` reaches where no instruction is decoded:
     * a block a `redecode` or a clear left as bytes. The function's body then
     * stops short of its code, and what it would give the registry has a jump
     * into nothing.
     */
    private java.util.List<String> undecodedJumpTargets(Function function) {
        java.util.Set<String> found = new java.util.TreeSet<>();
        ghidra.program.model.listing.Listing listing = program.getListing();
        for (Instruction instruction : listing.getInstructions(function.getBody(), true)) {
            for (ghidra.program.model.symbol.Reference reference : instruction.getReferencesFrom()) {
                if (!reference.getReferenceType().isJump()) continue;
                Address to = reference.getToAddress();
                if (!to.isMemoryAddress() || !program.getMemory().contains(to)) continue;
                if (listing.getInstructionAt(to) == null) found.add(hex(to));
            }
        }
        return new java.util.ArrayList<>(found);
    }

    /**
     * What this program offers the library registry
     * (`Design/LIBRARY_REGISTRY_PLAN.md`): the functions `asked` names, `{"items":
     * [{address, kind}]}`, and every function linked to an entry, whose change
     * is the entry's next version. Each is keyed by its body as Function ID
     * hashes it. A function whose review meets the bar `full` sets is an
     * `entries` item with the review the registry keeps; one short of it, or
     * with no body to key, is a `below_bar` item with its gaps. Writes nothing.
     */
    private JsonObject library() throws Exception {
        ghidra.feature.fid.service.FidService fid = new ghidra.feature.fid.service.FidService();
        JsonArray entries = new JsonArray();
        JsonArray below = new JsonArray();
        for (Function function : program.getFunctionManager().getFunctions(true)) {
            JsonObject heldMark = states.link(function);
            JsonObject candidate = states.candidate(function);
            if (heldMark == null && candidate == null) continue;
            String kind = candidate != null ? candidate.get("kind").getAsString() : markKind(function, heldMark);
            ghidra.feature.fid.hash.FidHashQuad hash = ExportCode.bodyHash(function);
            ExportCode.Assessment assessment = ExportCode.assess(
                function, decompile(function), ExportCode.stepComments(function));
            java.util.List<String> gaps = new java.util.ArrayList<>(assessment.gaps);
            if (ExportCode.bodyKey(function) == null) gaps.add("no_body");
            // A jump into bytes nobody decoded: the body has a hole, and the
            // registry can keep no code for it (issue dc635a83).
            for (String target : undecodedJumpTargets(function)) gaps.add("undecoded " + target);
            // Linked to an entry and not edited since: its description is the
            // entry's, and what the project lacks is no gap of anyone's.
            boolean linked = states.of(function) == LibraryStates.State.LINKED;
            if (linked && !gaps.isEmpty()) continue;
            if (!gaps.isEmpty()) {
                JsonObject item = new JsonObject();
                item.addProperty("address", hex(function.getEntryPoint()));
                item.addProperty("name", function.getName());
                item.addProperty("kind", kind);
                JsonArray list = new JsonArray();
                gaps.forEach(list::add);
                item.add("gaps", list);
                libraryDependencies(function, fid, item);
                below.add(item);
                continue;
            }
            JsonObject body = new JsonObject();
            body.addProperty("size", hash.getCodeUnitSize());
            body.addProperty("full", String.format("%016x", hash.getFullHash()));
            body.addProperty("specific", String.format("%016x", hash.getSpecificHash()));
            JsonObject item = new JsonObject();
            item.addProperty("address", hex(function.getEntryPoint()));
            item.addProperty("name", function.getName());
            item.addProperty("kind", kind);
            item.add("body", body);
            JsonObject offeredEntry = libraryEntry(function, kind, body);
            if (candidate != null && candidate.has("assert_routine")) offeredEntry.addProperty("assert", true);
            item.add("entry", offeredEntry);
            if (linked) item.addProperty("linked", true);
            String offeredBytes = ExportCode.referenceBytes(function);
            if (offeredBytes != null) item.addProperty("reference_bytes", offeredBytes);
            libraryDependencies(function, fid, item);
            // A body applied as a variant of another entry says which, and
            // the assert codes that made it one.
            JsonObject mark = heldMark;
            // The version this review was made on: a change on the entry's
            // current version is its next one, from any module.
            if (mark != null) {
                item.addProperty("based_on", mark.get("id").getAsString());
                item.add("base", mark.get("version"));
            }
            if (mark != null && hash.getCodeUnitSize() >= 4 && !entryBodyKey(mark.get("id").getAsString()).equals(bodyKey(hash))) {
                item.addProperty("variant_of", mark.get("id").getAsString());
                if (mark.has("codes")) item.add("codes", mark.get("codes"));
            }
            entries.add(item);
        }
        JsonObject answer = identity();
        answer.add("entries", entries);
        answer.add("below_bar", below);
        return answer;
    }

    /** What the body names outside itself and the stack (`ExportCode.outside`). */
    private void libraryOutside(Function function, java.util.Map<String, Address> data, java.util.Set<Address> code) {
        ExportCode.outside(function, data, code);
    }

    /**
     * Whether a library function may read the global at `to`: it is data of
     * a type the EDK2 archive or the shared review archive holds under its
     * name, with the same shape there, and a review named it — so the entry's
     * C prints a name, never this module's address. A GUID is not decided
     * here: it is a known constant under the GUID registry's name for its
     * value, which only the host holds (`LibraryProposal.admittingGuids`, issue
     * d92d6b88). Untyped data, a raw `undefined8`, or a type only this program
     * has keeps the function in its module.
     */
    private boolean sharedGlobal(Address to) {
        Data datum = program.getListing().getDefinedDataAt(to);
        ghidra.program.model.symbol.Symbol symbol = program.getSymbolTable().getPrimarySymbol(to);
        if (datum == null || symbol == null || symbol.getSource() == SourceType.DEFAULT) return false;
        DataType type = datum.getDataType();
        while (type instanceof ghidra.program.model.data.Pointer || type instanceof ghidra.program.model.data.Array) {
            type = type instanceof ghidra.program.model.data.Pointer pointer
                ? pointer.getDataType() : ((ghidra.program.model.data.Array) type).getDataType();
        }
        if (type == null || type instanceof ghidra.program.model.data.BuiltInDataType
            || ghidra.program.model.data.Undefined.isUndefined(type)) return false;
        if (type.getName().equals("EFI_GUID") || type.getName().equals("GUID")) return false;
        for (FileDataTypeManager source : new FileDataTypeManager[] {archive, reviewArchive}) {
            if (source == null) continue;
            java.util.List<DataType> there = new java.util.ArrayList<>();
            source.findDataTypes(type.getName(), there);
            for (DataType held : there) {
                if (held.isEquivalent(type)) return true;
            }
        }
        return false;
    }

    /**
     * The globals the body reads (`ExportCode.globals`), each with whether a
     * library function may read it (`sharedGlobal`): what the registry
     * compares between modules.
     */
    private JsonArray libraryGlobals(Function function, java.util.Map<String, Address> data) {
        JsonArray list = new JsonArray();
        java.util.Map<String, String[]> described = new java.util.HashMap<>();
        for (String[] global : ExportCode.globals(function)) described.put(global[0], global);
        for (java.util.Map.Entry<String, Address> each : data.entrySet()) {
            String[] global = described.get(each.getKey());
            JsonObject item = new JsonObject();
            item.addProperty("offset", each.getKey());
            if (global != null && global[1] != null) item.addProperty("name", global[1]);
            if (global != null && global[2] != null) item.addProperty("type", global[2]);
            if (global != null && global[3] != null) item.addProperty("guid", global[3]);
            if (global != null && global[4] != null) item.addProperty("text", global[4]);
            item.addProperty("address", hex(each.getValue()));
            item.addProperty("shared", global != null && global[2] != null && sharedGlobal(each.getValue()));
            list.add(item);
        }
        return list;
    }

    /**
     * Whether an operand reaches memory through a base register: `[RDI +
     * 0x121C]` is a field of what RDI points at, never module address 0x121C,
     * though in an image based at zero Ghidra may make it a reference to one
     * (issue 42abc327). A register that is only a scaled index (`[RAX*0x4 +
     * 0x1230]`) indexes a table the displacement names, and RIP-relative is
     * an address: both stay references.
     */
    static boolean throughBaseRegister(ghidra.program.model.listing.Instruction instruction, int operand) {
        return ExportCode.throughBaseRegister(instruction, operand);
    }

    /** What decides whether a function depends on a module: `data_references` and `callees`, beside the review. */
    private void libraryDependencies(Function function, ghidra.feature.fid.service.FidService fid, JsonObject item)
            throws Exception {
        java.util.Map<String, Address> data = new java.util.LinkedHashMap<>();
        java.util.Set<Address> code = new java.util.LinkedHashSet<>();
        libraryOutside(function, data, code);
        // A global of a shared type is no dependency on the module: the entry
        // keeps its type, and another module's function is the entry's only
        // where its global has the same (issue 5b6ade08).
        JsonArray globals = libraryGlobals(function, data);
        JsonArray references = new JsonArray();
        for (JsonElement global : globals) {
            if (!global.getAsJsonObject().get("shared").getAsBoolean()) {
                references.add(global.getAsJsonObject().get("offset"));
            }
        }
        item.add("data_references", references);
        item.add("globals", globals);
        JsonArray callees = new JsonArray();
        java.util.Set<Function> called = new java.util.LinkedHashSet<>(
            function.getCalledFunctions(ghidra.util.task.TaskMonitor.DUMMY));
        // A tail jump to another function is a callee too: the registry's
        // code names its target as it names a call's (issue cbffc53d), while
        // Ghidra lists only calls.
        for (Instruction instruction : program.getListing().getInstructions(function.getBody(), true)) {
            for (ghidra.program.model.symbol.Reference reference : instruction.getReferencesFrom()) {
                if (!reference.getReferenceType().isJump()) continue;
                Address to = reference.getToAddress();
                if (function.getBody().contains(to)) continue;
                Function target = program.getFunctionManager().getFunctionAt(to);
                if (target != null && !target.equals(function)) called.add(target);
            }
        }
        for (Address to : code) {
            Function target = program.getFunctionManager().getFunctionAt(to);
            if (target != null) {
                called.add(target);
            } else {
                JsonObject unknown = new JsonObject();
                unknown.addProperty("name", "code at " + hex(to));
                callees.add(unknown);
            }
        }
        for (Function each : called) {
            Function target = each.isThunk() ? each.getThunkedFunction(true) : each;
            JsonObject callee = new JsonObject();
            callee.addProperty("name", target.getName());
            ghidra.feature.fid.hash.FidHashQuad hash = target.isExternal() ? null : ExportCode.bodyHash(target);
            // A short body's bytes name no entry: the mark does.
            JsonObject linked = target.isExternal() ? null : libraryMark(target);
            JsonObject calleeMark = hash != null && hash.getCodeUnitSize() < 4 ? linked : null;
            if (calleeMark != null) callee.addProperty("body", calleeMark.get("id").getAsString());
            else if (hash != null) callee.addProperty("body", bodyKey(hash));
            // The entry it is linked to: the same bytes can be several entries,
            // told apart by what they call.
            if (linked != null) callee.addProperty("entry", linked.get("id").getAsString());
            callees.add(callee);
        }
        item.add("callees", callees);
    }

    /**
     * One function's review as the registry keeps it: nothing that names this
     * module — no address, no module — so the same review of the same body in
     * another module is the same entry. Comments are placed by their offset
     * from the entry, variables by their storage.
     */
    private JsonObject libraryEntry(Function function, String kind, JsonObject body) {
        return libraryEntry(function, kind, body, true);
    }

    /**
     * What the listing alone says of a review, for the digest a mark keeps:
     * does the function read otherwise than when the mark was written? Cheap
     * on purpose — a status call asks it for every match, and the listing's
     * names and types are the ones a review writes.
     */
    private JsonObject libraryEntryListing(Function function, String kind, JsonObject body) {
        return libraryEntry(function, kind, body, false);
    }

    /**
     * One function's review as the registry keeps it. The locals are the
     * decompiled C's, not the listing's: the listing holds stack slots the C
     * never mentions, and a local's type in the listing may be `undefined4`
     * where the decompiler reads it as `UINT32`. Between them the two would
     * put a review in the registry that no module shows.
     */
    private JsonObject libraryEntry(Function function, String kind, JsonObject body, boolean decompiler) {
        Address entry = function.getEntryPoint();
        JsonObject answer = new JsonObject();
        answer.addProperty("schema", 1);
        answer.add("body", body);
        answer.addProperty("kind", kind);
        answer.addProperty("name", function.getName());
        answer.addProperty("signature", function.getPrototypeString(false, false));
        answer.addProperty("calling_convention", function.getCallingConventionName());
        answer.addProperty("return_type", function.getReturnType().getDisplayName());
        JsonArray parameters = new JsonArray();
        for (Parameter parameter : function.getParameters()) {
            JsonObject item = new JsonObject();
            item.addProperty("ordinal", parameter.getOrdinal());
            item.addProperty("storage", parameter.getVariableStorage().toString());
            item.addProperty("name", parameter.getName());
            item.addProperty("type", parameter.getDataType().getDisplayName());
            parameters.add(item);
        }
        answer.add("params", parameters);
        // The locals the C shows, by the place the program stores them: the
        // decompiler's name and type for a stored variable, and nothing for a
        // slot the C never reads.
        java.util.Map<String, HighSymbol> shown = new java.util.HashMap<>();
        if (decompiler) {
            DecompileResults results = decompile(function);
            HighFunction high = results == null ? null : results.getHighFunction();
            if (high != null) {
                Iterator<HighSymbol> symbols = high.getLocalSymbolMap().getSymbols();
                while (symbols.hasNext()) {
                    HighSymbol symbol = symbols.next();
                    if (symbol.isParameter()) continue;
                    if (symbol instanceof ghidra.program.model.pcode.EquateSymbol) continue;
                    if (unshared(symbol.getStorage())) continue;
                    Address pc = symbol.getPCAddress();
                    long firstUse = pc == null ? -1 : pc.subtract(entry);
                    shown.put(place(symbol.getStorage(), firstUse), symbol);
                }
            }
        }
        java.util.TreeMap<String, JsonObject> locals = new java.util.TreeMap<>();
        for (ghidra.program.model.listing.Variable local : function.getLocalVariables()) {
            // A decompiler temporary (`HASH:…`, `unique:…`) is named by a hash
            // of the module's own p-code: no other module has a place for it,
            // so it is the module's, not the entry's.
            ghidra.program.model.listing.VariableStorage held = local.getVariableStorage();
            if (held.isHashStorage() || held.isUniqueStorage()) continue;
            String key = place(held, local.getFirstUseOffset());
            HighSymbol symbol = decompiler ? shown.get(key) : null;
            if (decompiler && symbol == null) continue;
            JsonObject item = new JsonObject();
            item.addProperty("storage", held.toString());
            item.addProperty("first_use", String.format("0x%X", local.getFirstUseOffset()));
            item.addProperty("name", symbol == null ? local.getName() : symbol.getName());
            DataType type = symbol == null ? local.getDataType() : symbol.getDataType();
            item.addProperty("type", type == null ? "undefined" : type.getDisplayName());
            locals.put(key, item);
        }
        JsonArray localList = new JsonArray();
        locals.values().forEach(localList::add);
        answer.add("locals", localList);
        String plate = function.getComment();
        answer.addProperty("plate", plate == null ? "" : plate);
        JsonArray comments = new JsonArray();
        ghidra.program.model.listing.InstructionIterator code =
            program.getListing().getInstructions(function.getBody(), true);
        while (code.hasNext()) {
            ghidra.program.model.listing.Instruction instruction = code.next();
            for (CommentType type : new CommentType[] { CommentType.PRE, CommentType.EOL, CommentType.POST }) {
                String text = instruction.getComment(type);
                if (text == null || text.isBlank()) continue;
                JsonObject item = new JsonObject();
                item.addProperty("offset", String.format("0x%X", instruction.getAddress().subtract(entry)));
                item.addProperty("kind", type.name().toLowerCase());
                item.addProperty("text", text);
                comments.add(item);
            }
        }
        answer.add("comments", comments);
        answer.add("constants", constants(function));
        // An assert routine: the codes it is called with make variants of
        // the entries that call it, not functions of their own.
        if (hasTag(function, ASSERT_TAG)) answer.addProperty("assert", true);
        return answer;
    }

    // MARK: - The library registry: matching and applying (LIBRARY_REGISTRY_PLAN.md §4)

    /** How each function stands to the registry: the only writer of it. */
    private LibraryStates states;
    /** Whose library a registry entry can say it is. */
    static final java.util.List<String> LIBRARY_KINDS = java.util.List.of("edk2", "amd", "intel", "ite", "toolchain");
    /** The tag of an assert routine: the codes it is called with make variants, not functions. */
    static final String ASSERT_TAG = "assert_routine";
    private static final Gson COMPACT = new GsonBuilder().disableHtmlEscaping().create();

    private static boolean hasTag(Function function, String name) {
        for (ghidra.program.model.listing.FunctionTag tag : function.getTags()) {
            if (tag != null && tag.getName().equalsIgnoreCase(name)) return true;
        }
        return false;
    }

    /** `<size>-<full>-<specific>`, as the store keys a body (`LibraryBody.key`). */
    /**
     * The body key an entry id is made of: the id, or the key it adds a digest
     * of its callees to — an entry holding bytes another entry holds, calling
     * other functions.
     */
    static String entryBodyKey(String id) {
        String[] parts = id.split("-");
        return parts.length > 3 ? parts[0] + "-" + parts[1] + "-" + parts[2] : id;
    }

    private static String bodyKey(ghidra.feature.fid.hash.FidHashQuad hash) {
        return Integer.toHexString(hash.getCodeUnitSize()) + "-" + String.format("%016x", hash.getFullHash())
            + "-" + String.format("%016x", hash.getSpecificHash());
    }

    private static String shapeKey(ghidra.feature.fid.hash.FidHashQuad hash) {
        return Integer.toHexString(hash.getCodeUnitSize()) + "-" + String.format("%016x", hash.getFullHash());
    }

    private static JsonObject bodyObject(ghidra.feature.fid.hash.FidHashQuad hash) {
        JsonObject body = new JsonObject();
        body.addProperty("size", hash.getCodeUnitSize());
        body.addProperty("full", String.format("%016x", hash.getFullHash()));
        body.addProperty("specific", String.format("%016x", hash.getSpecificHash()));
        return body;
    }

    /**
     * The values the body's instructions hold that are not addresses, in
     * order: what Function ID's specific hash keeps and its full hash masks.
     * Two bodies of one shape differ only here.
     */
    private JsonArray constants(Function function) {
        JsonArray list = new JsonArray();
        Address entry = function.getEntryPoint();
        InstructionIterator code = program.getListing().getInstructions(function.getBody(), true);
        while (code.hasNext()) {
            Instruction instruction = code.next();
            for (int operand = 0; operand < instruction.getNumOperands(); operand++) {
                if (instruction.getOperandReferences(operand).length > 0) continue;
                for (Object part : instruction.getOpObjects(operand)) {
                    if (!(part instanceof ghidra.program.model.scalar.Scalar scalar)) continue;
                    JsonObject item = new JsonObject();
                    item.addProperty("offset", String.format("0x%X", instruction.getAddress().subtract(entry)));
                    item.addProperty("operand", operand);
                    item.addProperty("value", String.format("0x%X", scalar.getUnsignedValue()));
                    list.add(item);
                }
            }
        }
        return list;
    }

    /** The registry mark of a function, or null. */
    private JsonObject libraryMark(Function function) { return states.link(function); }

    /** Whose library the entry a function links to is, as its mark keeps it. */
    private static String markKind(Function function, JsonObject mark) {
        if (mark != null && mark.has("kind")) return mark.get("kind").getAsString();
        // A mark from before the kind was on it: the kind is on the tag until
        // the next publish retires it.
        for (ghidra.program.model.listing.FunctionTag tag : function.getTags()) {
            String name = tag == null ? "" : tag.getName().toLowerCase(java.util.Locale.ROOT);
            if (name.startsWith("library.")) return name.substring(8);
        }
        return "";
    }

    /**
     * What the function's review is now, as one digest: the entry it would
     * offer the registry. The mark keeps the digest of what was applied, so
     * a function edited since is told from one that is not.
     */
    private String reviewDigest(Function function, ghidra.feature.fid.hash.FidHashQuad hash) throws Exception {
        JsonObject entry = libraryEntryListing(function, markKind(function, libraryMark(function)), bodyObject(hash));
        byte[] bytes = COMPACT.toJson(entry).getBytes(StandardCharsets.UTF_8);
        return hexBytes(java.security.MessageDigest.getInstance("SHA-256").digest(bytes)).replace(" ", "");
    }

    /**
     * The function the instruction hands its value to: a `PUSH` or a `MOV` into
     * a register, followed within a few instructions, with no branch between,
     * by a call to one function. Null for any other.
     */
    private Function argumentOf(Instruction instruction) {
        if (instruction == null) return null;
        String mnemonic = instruction.getMnemonicString().toUpperCase(java.util.Locale.ROOT);
        boolean argument = mnemonic.equals("PUSH")
            || (mnemonic.equals("MOV") && instruction.getRegister(0) != null);
        if (!argument) return null;
        Instruction next = instruction.getNext();
        for (int step = 0; step < 6 && next != null; step++, next = next.getNext()) {
            ghidra.program.model.symbol.FlowType flow = next.getFlowType();
            if (flow.isCall()) {
                Address[] targets = next.getFlows();
                return targets.length == 1 ? program.getFunctionManager().getFunctionAt(targets[0]) : null;
            }
            if (flow.isJump() || flow.isTerminal()) return null;
        }
        return null;
    }

    /**
     * `POST /v1/facts`: what the rule of which entry a function is reads
     * (`LibraryIndex.identify`), of every function, from one reading of the
     * program. Says nothing of the registry and writes nothing.
     */
    private OwnerCalls.Facts facts(OwnerCalls.FactsRequest asked) throws Exception {
        java.util.Set<String> shapes = new java.util.HashSet<>(asked.constantsOf);
        OwnerCalls.Facts answer = new OwnerCalls.Facts();
        identify(answer);
        answer.functions = new java.util.ArrayList<>();
        for (Function function : program.getFunctionManager().getFunctions(true)) {
            if (function.isExternal()) continue;
            OwnerCalls.FunctionFact fact = new OwnerCalls.FunctionFact();
            fact.address = hex(function.getEntryPoint());
            fact.name = function.getName();
            fact.named = function.getSymbol().getSource() == SourceType.USER_DEFINED;
            fact.thunk = function.isThunk();
            fact.globals = new java.util.ArrayList<>();
            fact.calls = new java.util.ArrayList<>();
            fact.ownText = states.ownText(function);
            fact.declined = states.declined(function);
            answer.functions.add(fact);
            ghidra.feature.fid.hash.FidHashQuad hash = fact.thunk ? null : ExportCode.bodyHash(function);
            JsonObject mark = libraryMark(function);
            if (mark != null) {
                fact.mark = new OwnerCalls.FactMark();
                fact.mark.id = mark.get("id").getAsString();
                fact.mark.version = mark.get("version").getAsLong();
                fact.mark.edited = states.of(function) == LibraryStates.State.EDITED;
                if (mark.has("codes")) {
                    fact.mark.codes = new java.util.ArrayList<>();
                    for (JsonElement code : mark.getAsJsonArray("codes")) fact.mark.codes.add(code.getAsString());
                }
            }
            if (hash == null) continue;
            fact.body = bodyKey(hash);
            fact.referenceBytes = ExportCode.referenceBytes(function);
            java.util.Map<String, Address> read = new java.util.LinkedHashMap<>();
            libraryOutside(function, read, new java.util.HashSet<>());
            for (JsonElement each : libraryGlobals(function, read)) {
                fact.globals.add(OwnerCalls.FactGlobal.read(each));
            }
            boolean rows = hash.getCodeUnitSize() < 4;
            if (rows) fact.rows = new java.util.ArrayList<>();
            readCalls(function, fact, rows);
            if (shapes.contains(shapeKey(hash))) fact.constants = factConstants(function);
        }
        return answer;
    }

    private void identify(OwnerCalls.Facts answer) {
        answer.module = options.get("module");
        answer.project = options.get("project-id");
        answer.program = program.getName();
        answer.language = program.getLanguageID().toString();
        answer.imageBase = hex(program.getImageBase());
    }

    /** The calls of the body by the number of their instruction, and its rows when asked. */
    private void readCalls(Function function, OwnerCalls.FunctionFact fact, boolean rows) throws Exception {
        long place = 0;
        for (Instruction instruction : program.getListing().getInstructions(function.getBody(), true)) {
            java.util.List<String> references = new java.util.ArrayList<>();
            java.util.Set<String> called = new java.util.HashSet<>();
            for (Reference reference : instruction.getReferencesFrom()) {
                ghidra.program.model.symbol.RefType type = reference.getReferenceType();
                if (type.isFallthrough()) continue;
                references.add(hex(reference.getToAddress()));
                Address to = reference.getToAddress();
                if (!type.isCall() && !type.isJump() || function.getBody().contains(to)) continue;
                OwnerCalls.FactCall call = new OwnerCalls.FactCall();
                call.place = place;
                Function target = program.getFunctionManager().getFunctionAt(to);
                if (target != null && target.isThunk()) target = target.getThunkedFunction(true);
                if (target != null && target.isExternal()) {
                    call.external = target.getExternalLocation().getLibraryName() + "!" + target.getName();
                } else {
                    call.to = hex(target != null ? target.getEntryPoint() : to);
                }
                if (called.add(call.to + " " + call.external)) fact.calls.add(call);
            }
            if (rows) {
                OwnerCalls.FactRow row = new OwnerCalls.FactRow();
                row.address = hex(instruction.getAddress());
                row.bytes = hexBytes(instruction.getBytes());
                row.references = references;
                fact.rows.add(row);
            }
            place++;
        }
    }

    private java.util.List<OwnerCalls.FactConstant> factConstants(Function function) throws Exception {
        java.util.List<OwnerCalls.FactConstant> list = new java.util.ArrayList<>();
        for (JsonElement each : constants(function)) {
            JsonObject row = each.getAsJsonObject();
            OwnerCalls.FactConstant constant = new OwnerCalls.FactConstant();
            constant.offset = row.get("offset").getAsString();
            constant.operand = row.get("operand").getAsLong();
            constant.value = row.get("value").getAsString();
            Instruction instruction = program.getListing().getInstructionAt(
                function.getEntryPoint().add(relative(constant.offset)));
            constant.inFlow = instruction != null
                && (instruction.getFlowType().isCall() || instruction.getFlowType().isJump());
            Function to = argumentOf(instruction);
            if (to != null) constant.argumentOf = hex(to.getEntryPoint());
            list.add(constant);
        }
        return list;
    }

    /**
     * `POST /v1/library/apply`: registry entries applied, `{"items": [{address,
     * id, version, entry, mode, reason?, codes?}]}`, each in a transaction of
     * its own. `mode` is `whole` — the entry's name, signature, variables,
     * plate, comments and tag replace the function's: a function no review
     * named, one applied before and not edited since, or one the agent asked
     * to replace — or `fill`: a function a review named takes the entry's
     * name, the old one kept in the reason, and only what its review left
     * empty; where the review says otherwise, the item lists the difference
     * and keeps the review's. A function left equal to the entry carries
     * the mark (`ByteRipper.libraryEntry`). A name another item's function
     * still holds is tried again once that one is renamed — two modules that
     * named a pair of routines the other way round converge.
     */
    private JsonObject libraryApply(HttpExchange exchange) throws Exception {
        requireLease(exchange);
        JsonObject body = body(exchange);
        // `dry_run`: each entry applied in its transaction and rolled back —
        // the answer is what the apply would do, and the program keeps what it
        // had. A preview of a large review costs one transaction per entry.
        java.util.Map<String, String> parameters = query(exchange.getRequestURI().getRawQuery());
        boolean dryRun = "1".equals(parameters.get("dry_run"))
            || (body.has("dry_run") && !body.get("dry_run").isJsonNull() && body.get("dry_run").getAsBoolean());
        JsonArray items = body.has("items") ? body.getAsJsonArray("items") : new JsonArray();
        java.util.List<JsonObject> pending = new java.util.ArrayList<>();
        items.forEach(e -> pending.add(e.getAsJsonObject()));
        java.util.Map<JsonObject, JsonObject> answers = new java.util.IdentityHashMap<>();
        boolean progress = true;
        while (!pending.isEmpty() && progress) {
            progress = false;
            for (Iterator<JsonObject> it = pending.iterator(); it.hasNext();) {
                JsonObject item = it.next();
                long before = program.getModificationNumber();
                int transaction = program.startTransaction("library apply");
                boolean done = false;
                JsonObject answer;
                try {
                    answer = applyEntry(item);
                    countWrite(before);
                    answer.addProperty("ok", true);
                    done = true;
                } catch (Failure failure) {
                    answer = new JsonObject();
                    answer.addProperty("address", string(item, "address", ""));
                    answer.addProperty("id", string(item, "id", ""));
                    answer.addProperty("ok", false);
                    answer.addProperty("error", failure.getMessage());
                    answer.addProperty("name_taken", failure.status == 409);
                    answer.addProperty("refused", failure.status < 500);
                } catch (Exception error) {
                    answer = new JsonObject();
                    answer.addProperty("address", string(item, "address", ""));
                    answer.addProperty("id", string(item, "id", ""));
                    answer.addProperty("ok", false);
                    answer.addProperty("error", error.toString());
                } finally {
                    endTransaction(transaction, done && !dryRun, before);
                }
                answers.put(item, answer);
                if (done) { it.remove(); progress = true; }
                else if (!(answer.has("name_taken") && answer.get("name_taken").getAsBoolean())) it.remove();
            }
        }
        JsonArray list = new JsonArray();
        for (JsonElement element : items) list.add(answers.get(element.getAsJsonObject()));
        System.out.println("OWNER LIBRARY APPLY " + leaseHolder + " " + list.size() + (dryRun ? " dry run, rolled back" : ""));
        JsonObject answer = identity();
        answer.addProperty("dry_run", dryRun);
        answer.add("items", list);
        return answer;
    }

    private JsonObject applyEntry(JsonObject item) throws Exception {
        Function function = program.getFunctionManager().getFunctionAt(address(required(item, "address")));
        if (function == null) throw new Failure(404, "no function starts at " + required(item, "address"));
        String id = required(item, "id");
        int version = integer(item, "version", 1);
        JsonObject entry = item.getAsJsonObject("entry");
        if (entry == null) throw new Failure(400, "the item holds no entry");
        String mode = string(item, "mode", "link");
        // The function is bound to the entry: it takes the name and the signature
        // its callers print, and what the project holds stays, which is the
        // review's own. `whole` and `variant` put the entry's text in its place,
        // for a review that goes on writing over it.
        boolean link = mode.equals("link");
        String reason = "library registry entry " + id;
        if (item.has("reason") && !item.get("reason").isJsonNull()) reason += ": " + item.get("reason").getAsString();
        JsonArray filled = new JsonArray(), differences = new JsonArray(), unplaced = new JsonArray();
        JsonObject answer = new JsonObject();
        answer.addProperty("address", hex(function.getEntryPoint()));
        answer.addProperty("id", id);
        answer.addProperty("version", version);
        answer.addProperty("mode", mode);
        String oldName = function.getName();
        String name = required(entry, "name");
        Address at = function.getEntryPoint();
        if (!oldName.equals(name)) {
            for (Symbol other : program.getSymbolTable().getGlobalSymbols(name)) {
                if (other.getAddress().equals(function.getEntryPoint())) continue;
                if (item.has("own_name")) {
                    entry = entry.deepCopy();
                    entry.addProperty("signature", required(entry, "signature").replaceFirst(
                        "\\b" + java.util.regex.Pattern.quote(name) + "(\\s*\\()",
                        java.util.regex.Matcher.quoteReplacement(oldName) + "$1"));
                    name = oldName;
                    break;
                }
                throw new Failure(409, name + " already names " + hex(other.getAddress()));
            }
        }
        if (!oldName.equals(name)) {
            function.setName(name, SourceType.USER_DEFINED);
            JsonObject renamed = new JsonObject();
            renamed.addProperty("from", oldName);
            renamed.addProperty("to", name);
            answer.add("renamed", renamed);
        }
        JsonObject why = new JsonObject();
        why.addProperty("reason", oldName.equals(name) ? reason : reason + " (was " + oldName + ")");
        why.addProperty("by", "agent");
        if (!sameSignature(function, entry)) {
            applySignature(function, entry, why);
            filled.add("signature");
        }
        why(at, why);
        if (!link) {
            applyLocals(function, entry, true, filled, differences, unplaced);
            String plate = string(entry, "plate", "");
            function.setComment(plate.isEmpty() ? null : plate);
            filled.add("plate");
            applyComments(function, entry, true, filled, differences, unplaced);
            applyEntryEquates(function, entry, differences);
        }
        String kind = string(entry, "kind", "");
        if (entry.has("assert") && entry.get("assert").getAsBoolean() && !hasTag(function, ASSERT_TAG)) {
            function.addTag(ASSERT_TAG);
        }
        decompiled.remove(function.getEntryPoint());
        if (item.has("leftovers") && item.get("leftovers").getAsBoolean()) {
            ExportCode.Assessment after = ExportCode.assess(
                function, decompile(function), ExportCode.stepComments(function));
            if (!after.gaps.isEmpty()) {
                JsonArray left = new JsonArray();
                after.gaps.forEach(left::add);
                answer.add("leftovers", left);
            }
        }
        JsonObject mark = new JsonObject();
        mark.addProperty("id", id);
        mark.addProperty("version", version);
        mark.addProperty("kind", kind);
        if (item.has("codes")) mark.add("codes", item.get("codes"));
        // The program holds the entry's text, not only the link to it: a write
        // made on it from here on stands on that text.
        if (!link) mark.addProperty("text", true);
        // Applied after all: the decline it answers is over. Left beside the
        // mark it made the link none at a publish, and a caller's body then
        // called something else than its entry does (issues 208c50d8, f2573d29).
        if (states.link(function, mark)) answer.addProperty("decline_lifted", true);
        answer.addProperty("marked", true);
        if (filled.size() > 0) answer.add("filled", filled);
        if (differences.size() > 0) answer.add("differences", differences);
        if (unplaced.size() > 0) answer.add("unplaced", unplaced);
        return answer;
    }

    /**
     * The names the entry's C prints, so an edit made on its text does not drop
     * them. An operand this project already names keeps its own name: that one
     * is what its next change offers, and the reason answers for it.
     */
    private void applyEntryEquates(Function function, JsonObject entry, JsonArray differences) {
        if (!entry.has("equates")) return;
        ghidra.program.model.symbol.EquateTable table = program.getEquateTable();
        for (JsonElement element : entry.getAsJsonArray("equates")) {
            JsonObject equate = element.getAsJsonObject();
            for (JsonElement place : equate.getAsJsonArray("uses")) {
                JsonArray use = place.getAsJsonArray();
                try {
                    Address at = function.getEntryPoint().add(relative(use.get(0).getAsString()));
                    int operand = use.get(1).getAsInt();
                    boolean named = false;
                    for (ghidra.program.model.symbol.Equate own : table.getEquates(at, operand)) named = true;
                    if (named) continue;
                    JsonObject one = equate.deepCopy();
                    one.remove("uses");
                    one.addProperty("address", hex(at));
                    one.addProperty("operand", operand);
                    applyEquate(one);
                } catch (Exception error) {
                    differences.add("equate " + string(equate, "name", "") + ": " + error.getMessage());
                }
            }
        }
    }

    private static JsonObject review(JsonObject entry) {
        JsonObject copy = entry.deepCopy();
        copy.remove("body");
        copy.remove("constants");
        // The function as it read when it was recorded: no part of the review.
        copy.remove("function");
        // What its C prints, recorded with it from the same reading.
        copy.remove("equates");
        return copy;
    }

    /**
     * Where a local lives, as the two readings spell it: a stack slot is one
     * variable and has no first use of its own — the program writes -1 and the
     * decompiler gives the address of the first use — so the slot alone names
     * it; a register may hold several in a function, and the first use tells
     * them apart.
     */
    private static String place(ghidra.program.model.listing.VariableStorage storage, long firstUse) {
        String place = storage.toString();
        return place.startsWith("Stack") ? place : place + "@" + firstUse;
    }

    /** A storage in the decompiler's own space — a hash or unique address — is not a module's. */
    private static boolean unshared(ghidra.program.model.listing.VariableStorage storage) {
        if (storage == null) return false;
        if (storage.isHashStorage() || storage.isUniqueStorage()) return true;
        for (ghidra.program.model.pcode.Varnode piece : storage.getVarnodes()) {
            if (piece.getAddress().getAddressSpace().getType()
                    == ghidra.program.model.address.AddressSpace.TYPE_UNIQUE) return true;
        }
        return false;
    }

    /** The function's signature, convention and parameter storage are the entry's already. */
    /**
     * The convention an entry names, if it names one. An entry whose function
     * analysis left at `unknown` says nothing about the convention, and writing
     * that onto another module's function would put the decompiler's warning there.
     */
    private static String namedConvention(JsonObject entry) {
        String convention = string(entry, "calling_convention", null);
        return "unknown".equals(convention) ? null : convention;
    }

    private static boolean sameSignature(Function function, JsonObject entry) {
        if (!function.getPrototypeString(false, false).equals(string(entry, "signature", null))) return false;
        // An entry recorded before a storage dropped the convention still names
        // it: the storage below decides, and applying it again would change nothing.
        boolean dropped = function.hasCustomVariableStorage()
            && function.getCallingConventionName().equals(Function.DEFAULT_CALLING_CONVENTION_STRING);
        String wanted = namedConvention(entry);
        if (!dropped && wanted != null && !function.getCallingConventionName().equals(wanted)) return false;
        JsonArray params = entry.has("params") ? entry.getAsJsonArray("params") : new JsonArray();
        Parameter[] current = function.getParameters();
        if (params.size() != current.length) return false;
        for (int index = 0; index < current.length; index++) {
            String place = params.get(index).getAsJsonObject().get("storage").getAsString();
            if (!current[index].getVariableStorage().toString().equals(place)) return false;
        }
        return true;
    }

    private void applySignature(Function function, JsonObject entry, JsonObject why) throws Exception {
        JsonObject request = why.deepCopy();
        request.addProperty("address", hex(function.getEntryPoint()));
        request.addProperty("signature", required(entry, "signature"));
        setSignature(request);
        String convention = namedConvention(entry);
        if (convention != null && !convention.equals(function.getCallingConventionName())) {
            useConvention(function, convention);
        }
        JsonArray params = entry.has("params") ? entry.getAsJsonArray("params") : new JsonArray();
        Parameter[] current = function.getParameters();
        if (params.size() != current.length) {
            throw new Failure(400, "the signature gave " + current.length + " parameters, the entry lists "
                              + params.size());
        }
        boolean moved = false;
        JsonArray storage = new JsonArray();
        for (int index = 0; index < current.length; index++) {
            String place = params.get(index).getAsJsonObject().get("storage").getAsString();
            storage.add(place);
            if (!current[index].getVariableStorage().toString().equals(place)) moved = true;
        }
        if (moved) {
            JsonObject places = new JsonObject();
            places.add("storage", storage);
            applyStorage(function, places);
        }
    }

    private void applyLocals(Function function, JsonObject entry, boolean whole, JsonArray filled,
                             JsonArray differences, JsonArray unplaced) throws Exception {
        JsonArray locals = entry.has("locals") ? entry.getAsJsonArray("locals") : new JsonArray();
        if (whole) {
            // The entry's review is the function's: a local it does not name
            // is the old review's, and stays nowhere.
            java.util.Set<String> kept = new java.util.HashSet<>();
            for (JsonElement element : locals) {
                JsonObject theirs = element.getAsJsonObject();
                kept.add(theirs.get("storage").getAsString() + "@"
                         + relative(theirs.get("first_use").getAsString()));
            }
            for (ghidra.program.model.listing.Variable local : function.getLocalVariables()) {
                ghidra.program.model.listing.VariableStorage held = local.getVariableStorage();
                if (held.isHashStorage() || held.isUniqueStorage()) continue;
                if (kept.contains(held.toString() + "@" + local.getFirstUseOffset())) continue;
                filled.add("removed local " + local.getName());
                function.removeVariable(local);
            }
        }
        // A register local is found by its first use, never by its storage:
        // a frame laid out again (issue 4a9a4484 — EFIAPI as __cdecl, a
        // callee's prototype) moves the value to another register pair while
        // the instruction that first sets it stays, and a name added on the
        // entry's storage would sit on a slot the program no longer uses.
        // What no local starts at now is reported, never added. A stack
        // local's first use is the whole function (0), and its slot is the
        // frame's, which a convention does not move: it keeps its storage.
        java.util.List<JsonObject> byFirstUse = new java.util.ArrayList<>();
        for (JsonElement element : locals) {
            JsonObject theirs = element.getAsJsonObject();
            String place = theirs.get("storage").getAsString(), name = theirs.get("name").getAsString();
            int firstUse = (int) relative(theirs.get("first_use").getAsString());
            if (firstUse != 0) {
                if (!whole) {
                    // A review's own locals stay; only a placeholder takes the entry's name.
                    boolean exact = false;
                    for (ghidra.program.model.listing.Variable local : function.getLocalVariables()) {
                        if (local.getVariableStorage().toString().equals(place) && local.getFirstUseOffset() == firstUse) {
                            exact = true;
                        }
                    }
                    if (!exact) {
                        unplaced.add("local " + name + " at " + place + ": not set — a review's own locals stay");
                        continue;
                    }
                } else {
                    JsonObject move = new JsonObject();
                    move.addProperty("name", name);
                    move.addProperty("storage", place);
                    move.addProperty("first_use", hex(function.getEntryPoint().add(firstUse)));
                    if (theirs.has("type")) move.addProperty("type", theirs.get("type").getAsString());
                    byFirstUse.add(move);
                    continue;
                }
            }
            DataType type;
            try {
                type = type(theirs.get("type").getAsString());
            } catch (Failure failure) {
                unplaced.add("local " + name + ": " + failure.getMessage());
                continue;
            }
            ghidra.program.model.listing.Variable held = null;
            for (ghidra.program.model.listing.Variable local : function.getLocalVariables()) {
                if (local.getVariableStorage().toString().equals(place) && local.getFirstUseOffset() == firstUse) {
                    held = local;
                }
            }
            try {
                if (held == null) {
                    function.addLocalVariable(new ghidra.program.model.listing.LocalVariableImpl(
                        name, firstUse, type, storage(place, type.getLength()), program), SourceType.USER_DEFINED);
                    filled.add("local " + name);
                    continue;
                }
                boolean sameName = held.getName().equals(name);
                boolean sameType = held.getDataType().getDisplayName().equals(type.getDisplayName());
                if (sameName && sameType) continue;
                boolean ownName = !placeholder(held.getName()), ownType = !undefined(held.getDataType());
                if (!sameName && (whole || !ownName)) held.setName(name, SourceType.USER_DEFINED);
                else if (!sameName) differences.add("local " + held.getName() + ": entry " + name);
                if (!sameType && (whole || !ownType)) held.setDataType(type, SourceType.USER_DEFINED);
                else if (!sameType) differences.add("local " + held.getName() + " type: entry " + type.getDisplayName());
                if ((!sameName && (whole || !ownName)) || (!sameType && (whole || !ownType))) filled.add("local " + name);
            } catch (Failure failure) {
                unplaced.add("local " + name + " at " + place + ": " + failure.getMessage());
            } catch (Exception error) {
                unplaced.add("local " + name + " at " + place + ": " + error.getMessage());
            }
        }
        if (byFirstUse.isEmpty()) return;
        applyMoves(function, byFirstUse);
        for (JsonObject move : byFirstUse) {
            String name = move.get("name").getAsString(), place = move.get("storage").getAsString();
            if (move.has("refused")) {
                unplaced.add("local " + name + " at " + place + ": " + move.get("refused").getAsString());
                continue;
            }
            filled.add("local " + name);
            if (move.has("type_refused")) {
                unplaced.add("local " + name + " type: " + move.get("type_refused").getAsString());
            }
        }
    }

    private void applyComments(Function function, JsonObject entry, boolean whole, JsonArray filled,
                               JsonArray differences, JsonArray unplaced) throws Exception {
        Address start = function.getEntryPoint();
        if (whole) {
            // A version's comments replace the last one's: none is left behind.
            InstructionIterator code = program.getListing().getInstructions(function.getBody(), true);
            while (code.hasNext()) {
                Instruction instruction = code.next();
                for (CommentType type : new CommentType[] { CommentType.PRE, CommentType.EOL, CommentType.POST }) {
                    instruction.setComment(type, null);
                }
            }
        }
        JsonArray comments = entry.has("comments") ? entry.getAsJsonArray("comments") : new JsonArray();
        int set = 0, differ = 0;
        for (JsonElement element : comments) {
            JsonObject theirs = element.getAsJsonObject();
            Address at = start.add(relative(theirs.get("offset").getAsString()));
            Instruction instruction = program.getListing().getInstructionAt(at);
            if (instruction == null || !function.getBody().contains(at)) {
                unplaced.add("comment at " + theirs.get("offset").getAsString());
                continue;
            }
            CommentType type = CommentType.valueOf(theirs.get("kind").getAsString().toUpperCase(java.util.Locale.ROOT));
            String text = theirs.get("text").getAsString(), own = instruction.getComment(type);
            if (own == null || own.isBlank()
                    || ExportCode.writtenByAnalysis(at, type.name().toLowerCase(java.util.Locale.ROOT), own)) {
                instruction.setComment(type, text);
                set++;
            } else if (!own.equals(text)) {
                differ++;
            }
        }
        if (set > 0) filled.add(set + " comments");
        if (differ > 0) differences.add(differ + " comments");
    }

    /**
     * `POST /v1/library/mark`: after a publish, the functions the registry
     * took or matched carry the version it holds now — `{"items": [{address,
     * id, version}]}` — so the next change to one is made on that version.
     * A function's codes stay when it keeps its entry. `writes` is the count
     * the publish read the program at: a function written on since is edited,
     * on the version the publish made.
     */
    private JsonObject libraryMarkAll(JsonObject body) throws Exception {
        JsonArray items = body.has("items") ? body.getAsJsonArray("items") : new JsonArray();
        long read = body.has("writes") && !body.get("writes").isJsonNull() ? body.get("writes").getAsLong() : Long.MAX_VALUE;
        int marked = 0, changed = 0;
        for (JsonElement element : items) {
            JsonObject item = element.getAsJsonObject();
            Function function = program.getFunctionManager().getFunctionAt(address(required(item, "address")));
            if (function == null) continue;
            String before = libraryState(function);
            String id = required(item, "id");
            // An entry the review declined does not mark its function again.
            if (states.declined(function).contains(id)) continue;
            if (ExportCode.bodyHash(function) == null) continue;
            JsonObject held = libraryMark(function);
            JsonObject mark = new JsonObject();
            mark.addProperty("id", id);
            mark.addProperty("version", integer(item, "version", 1));
            mark.addProperty("kind", string(item, "kind", markKind(function, held)));
            // The registry took it: it is no candidate now.
            JsonObject candidate = libraryCandidate(function);
            if (candidate != null) {
                if (candidate.has("assert_routine")) function.addTag(ASSERT_TAG);
            }
            if (held != null && id.equals(string(held, "id", "")) && held.has("codes")) mark.add("codes", held.get("codes"));
            // What a publish marks is what this module offered: the program
            // holds that review's text, not only a link to it.
            mark.addProperty("text", true);
            long written = states.written(function);
            states.link(function, mark);
            if (written > read) states.wrote(function, written);
            marked++;
            if (!java.util.Objects.equals(before, libraryState(function))) changed++;
        }
        JsonObject answer = identity();
        answer.addProperty("marked", marked);
        // How many functions read otherwise in an artifact now: the host
        // exports again when any do.
        answer.addProperty("changed", changed);
        return answer;
    }

    /**
     * What a project's export says of a function and the registry, for the
     * publish to read: the entry it links to, `entry` while the function is what
     * was linked and `edited` once a write made a draft of the entry's next
     * version. No store holds this: a publish stores the link.
     */
    private String libraryState(Function function) {
        JsonObject mark = libraryMark(function);
        if (mark == null) return null;
        JsonObject state = new JsonObject();
        state.add("id", mark.get("id"));
        state.add("version", mark.get("version"));
        state.addProperty("state", states.of(function) == LibraryStates.State.LINKED ? "entry" : "edited");
        if (mark.has("codes")) state.add("codes", mark.get("codes"));
        return COMPACT.toJson(state);
    }

    /** The function's mark and whether it is still the entry: what a reader is told to read. */
    private void addLibraryMark(JsonObject answer, Function function) {
        if (libraryMark(function) == null) return;
        try {
            answer.add("library_entry", JsonParser.parseString(libraryState(function)));
            ghidra.feature.fid.hash.FidHashQuad hash = ExportCode.bodyHash(function);
            if (hash != null) answer.addProperty("body_key", bodyKey(hash));
            String bytes = ExportCode.referenceBytes(function);
            if (bytes != null) answer.addProperty("reference_bytes", bytes);
        } catch (Exception error) {
            // A state that is not JSON says nothing a reader can act on.
        }
    }

    /** Every function's `library_entry` written where the exporter reads it. */
    private void refreshLibraryStates() throws Exception {
        StringPropertyMap written = propertyMap(ExportCode.LIBRARY_STATE);
        for (Function function : program.getFunctionManager().getFunctions(true)) {
            String state = libraryState(function);
            String held = written.getString(function.getEntryPoint());
            if (java.util.Objects.equals(state, held)) continue;
            if (state == null) written.remove(function.getEntryPoint()); else written.add(function.getEntryPoint(), state);
        }
    }

    /**
     * The marks in one transaction, then the program saved: a publish leaves
     * no unsaved change behind it, and marking is part of the publish.
     */
    private JsonObject libraryMarkRequest(HttpExchange exchange) throws Exception {
        requireLease(exchange);
        JsonObject body = body(exchange);
        long before = program.getModificationNumber();
        int transaction = program.startTransaction("library marks");
        boolean done = false;
        JsonObject answer;
        try {
            answer = libraryMarkAll(body);
            done = true;
        } finally {
            endTransaction(transaction, done, before);
        }
        if (program.isChanged()) saveProgram("library marks");
        return answer;
    }

    /** A function this review proposes for the registry: its kind, in this project only. */
    private JsonObject libraryCandidate(Function function) { return states.candidate(function); }

    /**
     * `POST /v1/library/candidate`: functions proposed for the registry,
     * `{"items": [{address, kind, assert_routine?}], "remove": [address]}`.
     * Nothing is decided here: the next publish offers them all, and the
     * registry takes them, or that publish is refused.
     */
    private JsonObject libraryCandidate(JsonObject body) throws Exception {
        if (body.has("items")) {
            for (JsonElement element : body.getAsJsonArray("items")) {
                JsonObject item = element.getAsJsonObject();
                String kind = required(item, "kind");
                if (!LIBRARY_KINDS.contains(kind)) {
                    throw new Failure(400, kind + " is not a library kind: edk2, amd, intel, ite or toolchain");
                }
                Function function = functionAt(required(item, "address"));
                // It is an entry's already, as the host found: what the project
                // says of it is offered to that entry (F14).
                if (item.has("entry") && !item.get("entry").isJsonNull()) {
                    String plate = function.getComment();
                    if (!states.ownText(function) && (plate == null || plate.isBlank())) {
                        throw new Failure(409, function.getName() + " at " + hex(function.getEntryPoint()) + " is entry "
                            + required(item.getAsJsonObject("entry"), "id") + " of the registry already: no candidate, "
                            + "since the project holds no text of its own to offer. Take the entry's with "
                            + "`ghidra_library_apply` and `take_text`, and write over it");
                    }
                    states.offer(function, item.getAsJsonObject("entry"));
                    continue;
                }
                if (libraryMark(function) != null) {
                    throw new Failure(409, function.getName() + " at " + hex(function.getEntryPoint())
                        + " links to the registry already: a change to it goes to its entry at a publish");
                }
                JsonObject candidate = new JsonObject();
                candidate.addProperty("kind", kind);
                if (item.has("assert_routine") && item.get("assert_routine").getAsBoolean()) {
                    candidate.addProperty("assert_routine", true);
                }
                states.candidate(function, candidate);
            }
        }
        if (body.has("remove")) {
            for (JsonElement element : body.getAsJsonArray("remove")) {
                states.withdraw(functionAt(element.getAsString()));
            }
        }
        JsonArray list = new JsonArray();
        for (Function function : program.getFunctionManager().getFunctions(true)) {
            JsonObject candidate = libraryCandidate(function);
            if (candidate == null) continue;
            candidate.addProperty("address", hex(function.getEntryPoint()));
            candidate.addProperty("name", function.getName());
            list.add(candidate);
        }
        JsonObject answer = identity();
        answer.add("candidates", list);
        return answer;
    }

    /** `POST /v1/library/decline`: the entry `id` is not offered for the function at `address` again. */
    private JsonObject libraryDecline(JsonObject body) throws Exception {
        Function function = functionAt(required(body, "address"));
        String id = required(body, "id");
        if (!id.matches("[0-9a-f-]{1,80}")) throw new Failure(400, id + " is not an entry id");
        JsonObject answer = identity();
        answer.addProperty("address", hex(function.getEntryPoint()));
        // A function declining the entry it is marked with is no longer that
        // entry's: the mark comes off, so a publish offers nothing to it and
        // the function's names and text are the module's (issue 22b4a577).
        // What the review wrote stays as it is; with nothing written, the
        // entry's text stays as the module's start.
        JsonObject mark = libraryMark(function);
        if (mark != null && id.equals(string(mark, "id", ""))) {
            boolean taken = keepText(function, body, "the review declined this entry");
            leaveEntry(function);
            answer.addProperty("unmarked", true);
            answer.addProperty("text", taken ? "taken from the entry" : "the module's own");
        }
        states.decline(function, id);
        // The callers its entry no longer agrees with (D2): all of them or none.
        if (body.has("unlink")) for (JsonElement element : body.getAsJsonArray("unlink")) leave(element.getAsJsonObject());
        JsonArray list = new JsonArray();
        states.declined(function).forEach(list::add);
        answer.add("declined", list);
        return answer;
    }

    /**
     * `POST /v1/library/release`, `{"items": [...]}`: what the registry or the
     * facts say of links, each in a transaction of its own, and one that fails
     * leaves its function as it was. `{address, id, version, entry, reason}`: the
     * function is the module's own (F8, F9, F10, F13), with the entry's text where
     * the program held none. `{address, to, version, kind}`: the entry was split,
     * and an edited function is `to`'s from here on (F12).
     */
    private JsonObject libraryRelease(HttpExchange exchange) throws Exception {
        requireLease(exchange);
        JsonArray list = new JsonArray();
        for (JsonElement element : body(exchange).getAsJsonArray("items")) {
            JsonObject item = element.getAsJsonObject();
            long before = program.getModificationNumber();
            int transaction = program.startTransaction("library release");
            boolean done = false;
            JsonObject answer;
            try {
                answer = leave(item);
                countWrite(before);
                done = true;
            } catch (Exception error) {
                answer = new JsonObject();
                answer.addProperty("address", string(item, "address", ""));
                answer.addProperty("error", error instanceof Failure ? error.getMessage() : error.toString());
            } finally {
                endTransaction(transaction, done, before);
            }
            list.add(answer);
        }
        JsonObject answer = identity();
        answer.add("items", list);
        return answer;
    }

    private JsonObject leave(JsonObject item) throws Exception {
        Function function = functionAt(required(item, "address"));
        JsonObject answer = new JsonObject();
        answer.addProperty("address", hex(function.getEntryPoint()));
        if (item.has("to")) {
            states.move(function, required(item, "to"), integer(item, "version", 1), string(item, "kind", ""));
            answer.addProperty("id", required(item, "to"));
            return answer;
        }
        answer.addProperty("id", required(item, "id"));
        boolean taken = keepText(function, item, string(item, "reason", "no longer this entry's"));
        answer.addProperty("text", taken ? "taken from the entry" : "the module's own");
        leaveEntry(function);
        return answer;
    }

    /**
     * M4 of the contract: a function on its way from an entry to the module
     * never ends without text. One the program holds no text for takes the
     * entry's, which `item` carries, as its start. Answers whether it did.
     */
    private boolean keepText(Function function, JsonObject item, String reason) throws Exception {
        String plate = function.getComment();
        if (states.holdsText(function) || (plate != null && !plate.isBlank())) return false;
        if (!item.has("entry") || item.get("entry").isJsonNull()) {
            throw new Failure(409, function.getName() + " at " + hex(function.getEntryPoint())
                + " reads as its entry's text, which the program does not hold, and the call brought none. Nothing was changed");
        }
        JsonObject whole = item.deepCopy();
        whole.addProperty("mode", "whole");
        whole.addProperty("reason", reason);
        // A further copy of a routine keeps its own name (§7.4).
        whole.addProperty("own_name", true);
        applyEntry(whole);
        return true;
    }

    /** The function is the module's own from here on, and its reasons say so. */
    private void leaveEntry(Function function) throws Exception {
        states.own(function);
        noLongerLibrary(Harvest.REASON, function.getEntryPoint());
        noLongerLibrary(Harvest.SIGNATURE_REASON, function.getEntryPoint());
    }

    /** A reason that cites an entry says the function is no longer that entry's; a review's own stays as it is. */
    private void noLongerLibrary(String property, Address at) throws Exception {
        StringPropertyMap reasons = program.getUsrPropertyManager().getStringPropertyMap(property);
        String reason = reasons == null ? null : reasons.getString(at);
        if (reason != null && reason.startsWith("library registry entry ")) {
            reasons.add(at, "no longer a library function: " + reason);
        }
    }

    /** The review document harvested by the last publish. */
    private void review(HttpExchange exchange) throws Exception {
        if (published == null) throw new Failure(409, "nothing was published by this owner yet");
        exchange.getResponseHeaders().set("Content-Type", "application/json");
        exchange.getResponseHeaders().set("X-Owner-Reviewed", Boolean.toString(published.reviewed));
        exchange.sendResponseHeaders(200, published.bytes.length);
        try (OutputStream body = exchange.getResponseBody()) { body.write(published.bytes); }
    }

    /**
     * The description as the last publish took it, as Markdown; 204 when it
     * had none. The client stores it as an object of its own.
     */
    private void publishedDescription(HttpExchange exchange) throws Exception {
        if (published == null) throw new Failure(409, "nothing was published by this owner yet");
        if (published.description == null) {
            exchange.sendResponseHeaders(204, -1);
            exchange.close();
            return;
        }
        exchange.getResponseHeaders().set("Content-Type", "text/markdown; charset=utf-8");
        exchange.sendResponseHeaders(200, published.description.length);
        try (OutputStream body = exchange.getResponseBody()) { body.write(published.description); }
    }

    /** The description as the program holds it now, with its sections. */
    private JsonObject description() {
        String text = Harvest.description(program);
        JsonObject answer = identity();
        if (text == null) {
            answer.add("text", com.google.gson.JsonNull.INSTANCE);
        } else {
            answer.addProperty("text", text);
        }
        JsonArray sections = new JsonArray();
        Harvest.sections(text).forEach(sections::add);
        answer.add("sections", sections);
        answer.addProperty("bytes", text == null ? 0 : text.getBytes(StandardCharsets.UTF_8).length);
        JsonObject origin = Harvest.origin(program);
        answer.add("origin", origin == null ? com.google.gson.JsonNull.INSTANCE : origin);
        return answer;
    }

    /**
     * Without the whole text where the reader does not want it: `outline=1`
     * answers the headings and the size, `section` that section's body. A
     * description runs to tens of kilobytes, and a section is what is changed.
     */
    private JsonObject description(Map<String, String> query) throws Failure {
        JsonObject answer = description();
        String section = query.get("section");
        if (section != null && !section.isEmpty()) {
            String heading = section.startsWith("## ") ? section.substring(3).trim() : section.trim();
            String body = Harvest.sectionBody(Harvest.description(program), heading);
            if (body == null) throw new Failure(404, "no section \"" + heading + "\"");
            answer.addProperty("section", heading);
            answer.addProperty("text", body);
        } else if ("1".equals(query.get("outline"))) {
            answer.remove("text");
        }
        return answer;
    }

    /**
     * The module's description, whole or one `## ` section of it: `text` is
     * the Markdown, `section` the heading whose body it replaces, `delete`
     * removes, and `before` or `after` names the section it goes beside.
     * `old_text` and `new_text` change one string inside a section, so one line
     * is changed without sending the rest; it must occur exactly once.
     */
    /** The `## ` section holding a `### ` subsection of this name when no `## ` section has it; else null. */
    private static String subsectionHolder(String description, String heading) {
        if (description == null) return null;
        String holder = null, found = null;
        for (String line : description.split("\n")) {
            if (line.startsWith("## ")) {
                holder = line.substring(3).trim();
                if (holder.equals(heading)) return null;
            } else if (line.startsWith("### ") && line.substring(4).trim().equals(heading) && found == null) {
                found = holder == null ? "(before any section)" : holder;
            }
        }
        return found;
    }

    /**
     * The origin a write gives: `{category, confidence, vendor?}`, checked;
     * JSON null removes it. `vendor` names whose changes or whose code, so it
     * is taken for `vendor` and `edk2_modified` only; `unknown` takes no
     * confidence, since nothing was concluded.
     */
    private static JsonObject origin(JsonElement given) throws Failure {
        if (given == null || given.isJsonNull()) return null;
        if (!given.isJsonObject()) throw new Failure(400, "origin is an object: {category, confidence, vendor}");
        JsonObject in = given.getAsJsonObject();
        for (String key : in.keySet()) {
            if (!java.util.List.of("category", "confidence", "vendor").contains(key)) {
                throw new Failure(400, "origin takes category, confidence and vendor, not `" + key + "`");
            }
        }
        String category = in.has("category") && !in.get("category").isJsonNull() ? in.get("category").getAsString() : null;
        if (category == null || !Harvest.ORIGIN_CATEGORIES.contains(category)) {
            throw new Failure(400, "origin.category is one of " + String.join(", ", Harvest.ORIGIN_CATEGORIES));
        }
        String confidence = in.has("confidence") && !in.get("confidence").isJsonNull()
            ? in.get("confidence").getAsString() : null;
        if ("unknown".equals(category)) {
            if (confidence != null) throw new Failure(400, "an unknown origin takes no confidence: nothing was concluded");
        } else if (confidence == null || !Harvest.ORIGIN_CONFIDENCES.contains(confidence)) {
            throw new Failure(400, "origin.confidence is " + String.join(" or ", Harvest.ORIGIN_CONFIDENCES)
                + ": established when the code was compared with the source or the origin is named in the module's"
                + " own bytes, inferred otherwise");
        }
        String vendor = in.has("vendor") && !in.get("vendor").isJsonNull() ? in.get("vendor").getAsString().trim() : null;
        if (vendor != null && vendor.isEmpty()) vendor = null;
        if (vendor != null && !category.equals("vendor") && !category.equals("edk2_modified")) {
            throw new Failure(400, "origin.vendor names the vendor of a `vendor` or `edk2_modified` module only");
        }
        if (vendor != null && (vendor.length() > 32 || vendor.contains("\n"))) {
            throw new Failure(400, "origin.vendor is a name, at most 32 characters on one line");
        }
        JsonObject out = new JsonObject();
        out.addProperty("category", category);
        if (confidence != null) out.addProperty("confidence", confidence);
        if (vendor != null) out.addProperty("vendor", vendor);
        return out;
    }

    private JsonObject setDescription(JsonObject body) throws Exception {
        // The origin first: checked before anything is written, and alone it
        // changes nothing else.
        boolean givesOrigin = body.has("origin");
        JsonObject origin = givesOrigin ? origin(body.get("origin")) : null;
        boolean onlyOrigin = givesOrigin && body.keySet().stream().allMatch("origin"::equals);
        if (onlyOrigin) {
            Harvest.setOrigin(program, origin);
            JsonObject answer = description();
            answer.remove("text");
            return answer;
        }
        if (body.has("old_text") || body.has("new_text")) replaceInSection(body);
        boolean delete = body.has("delete") && body.get("delete").getAsBoolean();
        String text = body.has("text") && !body.get("text").isJsonNull() ? body.get("text").getAsString() : null;
        boolean blank = text == null || text.isBlank();
        String before = string(body, "before", null), after = string(body, "after", null);
        boolean placed = before != null || after != null;
        if (before != null && after != null) throw new Failure(400, "give `before` or `after`, not both");
        if (placed && delete) throw new Failure(400, "`delete` takes no place");
        if (placed && (string(body, "section", null) == null || string(body, "section", null).isEmpty())) {
            throw new Failure(400, "`before` and `after` place a `section`");
        }
        // Removing is said in so many words: an empty text is as often a
        // mistake, and it would take the section with it unannounced.
        if (delete && !blank) throw new Failure(400, "`delete` removes; it takes no text");
        if (!delete && blank && !(placed && text == null)) {
            throw new Failure(400, "text is empty and nothing was changed: `delete: true` removes"
                + " a section or the whole description");
        }
        String section = string(body, "section", null);
        String next;
        if (section == null || section.isEmpty()) {
            next = delete ? null : Harvest.normalized(text);
        } else {
            String heading = section.startsWith("## ") ? section.substring(3).trim() : section.trim();
            // A section is a `## ` heading. A `###` given here would land as a
            // new `## ` section beside the one it was meant to change.
            if (heading.startsWith("#")) {
                throw new Failure(400, "section names a `## ` heading; a `###` subsection is changed through the `## ` "
                    + "section that holds it, or with `old_text` and `new_text`");
            }
            String holder = subsectionHolder(Harvest.description(program), heading);
            if (holder != null) {
                throw new Failure(409, "\"" + heading + "\" is a `###` subsection of `## " + holder + "`, not a section: "
                    + "change it through that section, or with `old_text` and `new_text`");
            }
            if (heading.isEmpty() || heading.contains("\n")) throw new Failure(400, "section is one heading's words");
            String now = Harvest.description(program);
            if (placed) {
                String anchor = (before != null ? before : after).replaceFirst("^## ", "").trim();
                if (anchor.equals(heading)) throw new Failure(400, "a section cannot go beside itself");
                if (!Harvest.sections(now).contains(anchor)) throw new Failure(404, "no section \"" + anchor + "\"");
                if (blank && !Harvest.sections(now).contains(heading)) {
                    throw new Failure(404, "no section \"" + heading + "\" to move: give its `text`");
                }
            }
            next = blank && placed ? now : Harvest.replaceSection(now, heading, delete ? "" : text);
            if (placed) next = Harvest.moveSection(next, heading, before != null ? before.replaceFirst("^## ", "").trim()
                                                                                 : after.replaceFirst("^## ", "").trim(), before == null);
            if (delete && java.util.Objects.equals(next, Harvest.normalized(now))) {
                throw new Failure(404, "no section \"" + heading + "\"");
            }
        }
        if (next != null && next.getBytes(StandardCharsets.UTF_8).length > Harvest.DESCRIPTION_LIMIT) {
            throw new Failure(413, "a description is at most " + Harvest.DESCRIPTION_LIMIT / 1024 + " KiB");
        }
        Harvest.setDescription(program, next);
        if (givesOrigin) Harvest.setOrigin(program, origin);
        // The caller has the text it sent, and a whole description is tens of
        // kilobytes: what the write did is enough, and a read gives the rest.
        JsonObject answer = description();
        answer.remove("text");
        if (section != null && !section.isEmpty()) answer.addProperty("section", section);
        if (delete) answer.addProperty("removed", section == null || section.isEmpty() ? "description" : section);
        return answer;
    }

    // MARK: - The module's interfaces

    private static final java.util.regex.Pattern GUID =
        java.util.regex.Pattern.compile("[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}");

    /** The record with the lists still unanswered: what `ghidra_interfaces` reads. */
    private JsonObject interfaces() {
        JsonObject answer = identity();
        JsonObject record = Harvest.interfaces(program);
        JsonArray unanswered = new JsonArray();
        for (String list : Harvest.INTERFACE_LISTS) {
            if (record != null && record.has(list)) answer.add(list, record.get(list));
            else { answer.add(list, com.google.gson.JsonNull.INSTANCE); unanswered.add(list); }
        }
        answer.add("unanswered", unanswered);
        return answer;
    }

    /**
     * Answers one list or more: each one given replaces the list it names, a
     * JSON null takes the answer back, and a list not given stays as it was.
     * Every entry is checked before anything is written; one wrong entry
     * refuses the whole call.
     */
    /**
     * The UEFI pass's typing again, in this program: the PEI Services pointer
     * below the IDT, protocol and PPI pointers by their GUID, the SMST, and
     * what follows from them — only where a place has no type yet, never a
     * name or a type a review set (`ApplyUefi.retype`). `{"guids": path,
     * "phase": "pei"|"dxe", "skip": [entry, …]}` — `skip` the functions it
     * leaves as they are, the library's links; the archive is the one this
     * owner opened with.
     * Answers how many places it typed.
     */
    private JsonObject retypeUefi(JsonObject body) throws Exception {
        String guids = required(body, "guids");
        String phase = string(body, "phase", "dxe");
        String types = options.get("types");
        if (types == null || !new File(types).isFile()) throw new Failure(409, "this owner was opened with no EDK2 archive");
        if (!new File(guids).isFile()) throw new Failure(400, "no GUID table at " + guids);
        ApplyUefi pass = new ApplyUefi();
        java.io.StringWriter log = new java.io.StringWriter();
        pass.set(new ghidra.app.script.GhidraState(null, null, program, null, null, null),
                 ghidra.util.task.TaskMonitor.DUMMY, new java.io.PrintWriter(log));
        java.util.Set<Address> skip = new java.util.HashSet<>();
        if (body.has("skip") && body.get("skip").isJsonArray()) {
            for (JsonElement entry : body.getAsJsonArray("skip")) skip.add(address(entry.getAsString()));
        }
        int typed = pass.retype(new File(types), new File(guids), phase.equalsIgnoreCase("pei"), skip);
        System.out.println("OWNER retype: " + log.toString().trim());
        JsonObject answer = new JsonObject();
        answer.addProperty("typed", typed);
        answer.addProperty("log", log.toString().trim());
        return answer;
    }

    /**
     * The bytes of the file the program was imported from, as Ghidra keeps
     * them: what a module made before the store kept its bytes gives the
     * store for its code index. The host checks them against the module's
     * name — a TE image was imported as the PE it stands for, and does not
     * match. {@code {name, length, base64}}.
     */
    private JsonObject sourceBytes() throws Failure {
        java.util.List<ghidra.program.database.mem.FileBytes> all = program.getMemory().getAllFileBytes();
        if (all.isEmpty()) throw new Failure(409, "the program keeps no bytes of the file it was imported from");
        ghidra.program.database.mem.FileBytes file = all.get(0);
        if (file.getSize() > Integer.MAX_VALUE) throw new Failure(409, "the imported file is too large to read");
        byte[] bytes = new byte[(int) file.getSize()];
        try {
            int read = file.getOriginalBytes(0, bytes);
            if (read != bytes.length) throw new Failure(500, "read " + read + " of " + bytes.length + " bytes of the imported file");
        } catch (java.io.IOException error) {
            throw new Failure(500, error.getMessage());
        }
        JsonObject answer = new JsonObject();
        answer.addProperty("name", file.getFilename());
        answer.addProperty("length", bytes.length);
        answer.addProperty("base64", java.util.Base64.getEncoder().encodeToString(bytes));
        return answer;
    }

    /**
     * An EC module's image as the program holds it: the bytes of its `flash`
     * block, base64, from where the block starts. The host reads the flash
     * references past the extent from them (`GhidraHost.ecReapply`).
     */
    private JsonObject ecImage() throws Failure {
        MemoryBlock flash = program.getMemory().getBlock("flash");
        if (flash == null || !flash.isInitialized()) throw new Failure(409, "the program has no `flash` block: not an EC module");
        if (flash.getSize() > Integer.MAX_VALUE) throw new Failure(409, "the flash block is too large to read");
        byte[] bytes = new byte[(int) flash.getSize()];
        try {
            int read = flash.getBytes(flash.getStart(), bytes);
            if (read != bytes.length) throw new Failure(500, "read " + read + " of " + bytes.length + " bytes of the flash block");
        } catch (ghidra.program.model.mem.MemoryAccessException error) {
            throw new Failure(500, error.getMessage());
        }
        JsonObject answer = new JsonObject();
        answer.addProperty("start", hex(flash.getStart()));
        answer.addProperty("length", bytes.length);
        answer.addProperty("base64", java.util.Base64.getEncoder().encodeToString(bytes));
        return answer;
    }

    /**
     * What an EC module's creation adds for the flash past the image extent
     * — the references, `FlashRef_<ADDR>` labels and their plates — added to
     * a project made before it did, by the same code (`ApplyItEc.flashReferences`).
     * `{extent, host_update_size, refs_past_extent: [{address, from}]}`, as
     * the host computes it from the image. It only adds; the answer lists
     * what it added and what it kept, and why. With the maps (`registers`,
     * `registers_replaced`, `irq_notes`, `irq_handlers`), also the names
     * and plates the pass placed (`ApplyItEc.refreshNames`).
     */
    private JsonObject ecReapply(JsonObject body) throws Exception {
        if (program.getLanguage().getProcessor().toString().equals("8051")) {
            // An 8051 EC module: the Keil switches, as creation's `post` step
            // reads them (ApplyIte8051.keilCases). The call fixups it adds
            // change the compiler spec, which a decompiler takes at open.
            JsonObject answer = identity();
            JsonObject cases = ApplyIte8051.keilCases(program, TaskMonitor.DUMMY);
            for (String key : cases.keySet()) answer.add(key, cases.get(key));
            decompiler.closeProgram();
            decompiler.setOptions(ExportCode.decompileOptions(program));
            decompiler.openProgram(program);
            decompilers.reopen();
            return answer;
        }
        if (!body.has("extent") || !body.has("refs_past_extent") || !body.get("refs_past_extent").isJsonArray()) {
            throw new Failure(400, "give `extent` and `refs_past_extent`: [{address, from}]");
        }
        if (program.getMemory().getBlock("flash") == null) throw new Failure(409, "the program has no `flash` block: not an EC module");
        JsonObject answer = identity();
        // The block over the flash data area, when the project has none.
        answer.add("eflash_data", ApplyItEc.eflashDataBlock(program, body));
        JsonObject applied = ApplyItEc.flashReferences(program, body);
        for (String key : applied.keySet()) answer.add(key, applied.get(key));
        // The layout's parts the pass places, where the project has none.
        if (body.has("layout") && body.get("layout").isJsonObject()) {
            JsonObject laid = ApplyItEc.layoutAdditions(program, body.getAsJsonObject("layout"), body);
            for (String key : laid.keySet()) answer.add(key, laid.get(key));
        }
        // gp as one value over the program, when only the reset code writes it.
        if (body.has("layout") && body.get("layout").isJsonObject()) {
            JsonObject gp = ApplyItEc.globalPointer(program, body.getAsJsonObject("layout"));
            for (String key : gp.keySet()) answer.add(key, gp.get(key));
        }
        // The register labels and ISR plates the pass placed, brought to
        // the maps as they are now, unless a review changed them.
        if (body.has("registers") || body.has("irq_handlers")) {
            JsonObject names = ApplyItEc.refreshNames(program, body);
            for (String key : names.keySet()) answer.add(key, names.get(key));
        }
        // The chip's register types, where the data is still the pass's.
        if (body.has("register_bits")) {
            JsonObject typed = ApplyItEc.chipTypes(program, body);
            for (String key : typed.keySet()) answer.add(key, typed.get(key));
        }
        // The standby sites: only a Ghidra whose NDS32 language goes on after
        // standby (nds32-standby-1) reads code past them.
        String patch = languagePatch();
        if (patch != null && java.util.Arrays.asList(patch.split("\\+")).contains("nds32-standby-1")) {
            JsonObject standby = ApplyItEc.standbySites(program, TaskMonitor.DUMMY);
            for (String key : standby.keySet()) answer.add(key, standby.get(key));
        } else {
            answer.addProperty("standby", "this Ghidra has no nds32-standby-1: standby sites left as they are");
        }
        return answer;
    }

    private JsonObject setInterfaces(JsonObject body) throws Exception {
        for (String key : body.keySet()) {
            if (!Harvest.INTERFACE_LISTS.contains(key)) {
                throw new Failure(400, "`" + key + "` is not a list of the record: installs, locates, notifies");
            }
        }
        if (body.size() == 0) throw new Failure(400, "give installs, locates or notifies; an empty list is an answer");
        JsonObject record = Harvest.interfaces(program);
        record = record == null ? new JsonObject() : record.deepCopy();
        for (String list : Harvest.INTERFACE_LISTS) {
            if (!body.has(list)) continue;
            JsonElement given = body.get(list);
            if (given.isJsonNull()) { record.remove(list); continue; }
            if (!given.isJsonArray()) throw new Failure(400, "`" + list + "` is a list, or null to take it back");
            JsonArray checked = new JsonArray();
            int index = 0;
            for (JsonElement element : given.getAsJsonArray()) {
                checked.add(interfaceEntry(list, index++, element));
            }
            record.add(list, checked);
        }
        Harvest.setInterfaces(program, record);
        return interfaces();
    }

    // MARK: - The review's groups

    /** The longest group name the owner takes, in characters. */
    private static final int GROUP_NAME_LIMIT = 64;
    private static final java.util.List<String> GROUP_FIELDS =
        java.util.List.of("name", "description", "functions", "variables", "types", "add", "remove", "delete");
    /** A group's members by kind: the field the owner keeps each in, and the one a call names it by. */
    private static final java.util.Map<String, String> GROUP_KINDS = java.util.Map.of(
        "functions", "functions", "variables", "addresses", "types", "types");

    /**
     * The review's groups — the subsystems a review gathers the module's
     * code into, as a source file would — each `{name, description,
     * functions, variables, types}`, and `stale`, the members that are no
     * longer there — a function deleted, a variable left unnamed, a type
     * removed — which the next write to the group drops.
     */
    private JsonObject groups() {
        JsonObject answer = identity();
        JsonArray listed = new JsonArray();
        for (JsonElement element : Harvest.groups(program)) listed.add(listedGroup(element.getAsJsonObject()));
        answer.add("groups", listed);
        return answer;
    }

    /** One kept group as `groups` lists it. */
    private JsonObject listedGroup(JsonObject kept) {
        JsonObject group = new JsonObject();
        group.add("name", kept.get("name"));
        if (kept.has("description")) group.add("description", kept.get("description"));
        JsonArray stale = new JsonArray();
        for (var kind : java.util.List.of("functions", "variables", "types")) {
            JsonArray members = groupMembers(kept, kind);
            group.add(kind, members);
            for (JsonElement member : members) {
                if (!groupMemberHeld(kind, member.getAsString())) stale.add(member);
            }
        }
        if (stale.size() > 0) group.add("stale", stale);
        return group;
    }

    /**
     * What a group write answers: the group written, as `groups` lists it
     * (none when it was deleted), and by name the other groups it changed —
     * `changed`, those a member left for it, `deleted`, those it left empty
     * or deleted. Not every group: a review's groups run to kilobytes.
     */
    private JsonObject groupAnswer(JsonObject written, JsonArray changed, JsonArray deleted) {
        JsonObject answer = identity();
        if (written != null) answer.add("group", listedGroup(written));
        if (changed.size() > 0) answer.add("changed", changed);
        if (deleted.size() > 0) answer.add("deleted", deleted);
        return answer;
    }

    /** A kept group's members of one kind; a group kept before functions and types joined has none. */
    private static JsonArray groupMembers(JsonObject kept, String kind) {
        JsonElement members = kept.get(GROUP_KINDS.get(kind));
        return members != null && members.isJsonArray() ? members.getAsJsonArray().deepCopy() : new JsonArray();
    }

    /** Whether a member is still there: a function's entry, a named global, a type the program holds. */
    private boolean groupMemberHeld(String kind, String member) {
        try {
            return switch (kind) {
                case "functions" -> program.getFunctionManager().getFunctionAt(address(member)) != null;
                case "variables" -> holdsVariable(member);
                default -> {
                    DataType type = find(program.getDataTypeManager(), member);
                    yield type != null && type.getDataTypeManager() == program.getDataTypeManager();
                }
            };
        } catch (Failure unreadable) {
            return false;
        }
    }

    /** Whether an address holds a global variable a group can name: defined data with a name the review gave or kept. */
    private boolean holdsVariable(String text) {
        try {
            Address address = address(text);
            if (program.getListing().getDefinedDataAt(address) == null) return false;
            ghidra.program.model.symbol.Symbol symbol = program.getSymbolTable().getPrimarySymbol(address);
            return symbol != null && !symbol.isDynamic();
        } catch (Failure unreadable) {
            return false;
        }
    }

    /**
     * One group made, changed or deleted. `name` names it; `description`
     * says what the subsystem does (null takes it out); `functions`,
     * `variables` and `types` set its members of that kind, `add` and
     * `remove` — objects of the same three lists — change them; `delete`
     * deletes it. A member is in one group: one added here leaves the group
     * it was in, and a group left with no member is deleted.
     */
    private JsonObject setGroup(JsonObject body) throws Exception {
        for (String key : body.keySet()) {
            if (!GROUP_FIELDS.contains(key)) {
                throw new Failure(400, "`" + key + "` is not a field: " + String.join(", ", GROUP_FIELDS));
            }
        }
        String name = body.has("name") && body.get("name").isJsonPrimitive() ? body.get("name").getAsString().trim() : "";
        if (name.isEmpty()) throw new Failure(400, "give the group's `name`");
        if (name.length() > GROUP_NAME_LIMIT || name.contains("\n")) {
            throw new Failure(400, "a group's name is one line of at most " + GROUP_NAME_LIMIT + " characters");
        }
        boolean delete = body.has("delete") && body.get("delete").getAsBoolean();
        if (delete && body.size() > 2) throw new Failure(400, "`delete` takes only the group's `name`");
        java.util.Map<String, java.util.List<String>> setting = new java.util.LinkedHashMap<>();
        java.util.Map<String, java.util.List<String>> adding = new java.util.LinkedHashMap<>();
        java.util.Map<String, java.util.List<String>> removing = new java.util.LinkedHashMap<>();
        for (String kind : GROUP_KINDS.keySet()) {
            if (body.has(kind)) setting.put(kind, groupList(body.get(kind), kind, true));
        }
        for (var change : java.util.List.of(java.util.Map.entry("add", adding), java.util.Map.entry("remove", removing))) {
            if (!body.has(change.getKey())) continue;
            JsonElement given = body.get(change.getKey());
            if (!given.isJsonObject()) {
                throw new Failure(400, "`" + change.getKey() + "` is an object of lists: functions, variables, types");
            }
            for (String key : given.getAsJsonObject().keySet()) {
                if (!GROUP_KINDS.containsKey(key)) {
                    throw new Failure(400, "`" + change.getKey() + "." + key + "` is not a kind: functions, variables, types");
                }
                change.getValue().put(key, groupList(given.getAsJsonObject().get(key), key, change.getKey().equals("add")));
            }
        }
        for (String kind : setting.keySet()) {
            if (adding.containsKey(kind) || removing.containsKey(kind)) {
                throw new Failure(400, "give `" + kind + "` for the whole group, or `add` and `remove` to change it");
            }
        }
        for (String kind : adding.keySet()) {
            java.util.List<String> both = new java.util.ArrayList<>(adding.get(kind));
            both.retainAll(removing.getOrDefault(kind, java.util.List.of()));
            if (!both.isEmpty()) throw new Failure(400, String.join(", ", both) + " is both in `add` and in `remove`");
        }

        JsonArray groups = Harvest.groups(program).deepCopy();
        JsonObject group = null;
        for (JsonElement element : groups) {
            if (element.getAsJsonObject().get("name").getAsString().equals(name)) group = element.getAsJsonObject();
        }
        if (delete) {
            if (group == null) throw new Failure(404, "no group named " + name);
            groups.remove(group);
            Harvest.setGroups(program, groups);
            JsonArray deleted = new JsonArray();
            deleted.add(name);
            return groupAnswer(null, new JsonArray(), deleted);
        }
        boolean made = group == null;
        if (made) {
            group = new JsonObject();
            group.addProperty("name", name);
            groups.add(group);
        }
        java.util.Map<String, java.util.List<String>> joining = new java.util.HashMap<>();
        int total = 0;
        for (String kind : GROUP_KINDS.keySet()) {
            java.util.LinkedHashSet<String> members = new java.util.LinkedHashSet<>();
            if (!setting.containsKey(kind)) {
                // A member that is no longer there is dropped here.
                for (JsonElement member : groupMembers(group, kind)) {
                    if (groupMemberHeld(kind, member.getAsString())) members.add(member.getAsString());
                }
            }
            java.util.List<String> joined = new java.util.ArrayList<>(setting.getOrDefault(kind, java.util.List.of()));
            joined.addAll(adding.getOrDefault(kind, java.util.List.of()));
            members.addAll(joined);
            joining.put(kind, joined);
            java.util.Set<String> held = new java.util.HashSet<>();
            for (JsonElement member : groupMembers(group, kind)) held.add(member.getAsString());
            for (String member : removing.getOrDefault(kind, java.util.List.of())) {
                // A stale member is taken as removed already.
                if (!members.remove(member) && !held.contains(member)) {
                    throw new Failure(400, member + " is not in the group " + name);
                }
            }
            JsonArray kept = new JsonArray();
            java.util.stream.Stream<String> ordered = kind.equals("types") ? members.stream().sorted()
                : members.stream().sorted(java.util.Comparator.comparingLong(text -> Long.parseUnsignedLong(text.substring(2), 16)));
            ordered.forEach(kept::add);
            group.add(GROUP_KINDS.get(kind), kept);
            total += kept.size();
        }
        if (made && total == 0) throw new Failure(400, "a new group needs its members: functions, variables or types");
        if (body.has("description")) {
            JsonElement given = body.get("description");
            if (given.isJsonNull() || given.getAsString().trim().isEmpty()) group.remove("description");
            else if (given.getAsString().contains("*/")) {
                // The group's node opens with the description as a C comment.
                throw new Failure(400, "a group's description cannot hold `*/`: it is written as a C comment");
            } else group.addProperty("description", given.getAsString().trim());
        }

        // A member joined here leaves the group it was in.
        JsonArray kept = new JsonArray();
        JsonArray changed = new JsonArray(), deleted = new JsonArray();
        for (JsonElement element : groups) {
            JsonObject other = element.getAsJsonObject();
            int left = 0;
            boolean lost = false;
            for (String kind : GROUP_KINDS.keySet()) {
                JsonArray members = groupMembers(other, kind);
                if (other != group) {
                    JsonArray staying = new JsonArray();
                    for (JsonElement member : members) {
                        if (!joining.get(kind).contains(member.getAsString())) staying.add(member);
                    }
                    lost |= staying.size() < members.size();
                    members = staying;
                    if (other.has(GROUP_KINDS.get(kind)) || members.size() > 0) other.add(GROUP_KINDS.get(kind), members);
                }
                left += members.size();
            }
            if (left > 0) {
                kept.add(other);
                if (lost) changed.add(other.get("name"));
            } else deleted.add(other.get("name"));
        }
        Harvest.setGroups(program, kept);
        return groupAnswer(kept.contains(group) ? group : null, changed, deleted);
    }

    /**
     * A list of members of one kind, as the owner keeps them: a function's
     * entry and a variable's address as the exporter writes them, a type by
     * its name. Members that join are checked: a function, a named global,
     * a type the program holds; a member taken out need not be there.
     */
    private java.util.List<String> groupList(JsonElement given, String kind, boolean joining) throws Failure {
        if (given == null || !given.isJsonArray()) throw new Failure(400, "`" + kind + "` is a list");
        java.util.List<String> members = new java.util.ArrayList<>();
        for (JsonElement element : given.getAsJsonArray()) {
            String text = element.getAsString().trim();
            String member = switch (kind) {
                case "functions" -> {
                    // An address inside a body stands for its function, as in a rename.
                    Address at = address(text);
                    if (program.getFunctionManager().getFunctionAt(at) == null) {
                        Function containing = program.getFunctionManager().getFunctionContaining(at);
                        if (containing != null) at = containing.getEntryPoint();
                        else if (joining) throw new Failure(400, text + " is no function's entry");
                    }
                    yield hex(at);
                }
                case "variables" -> hex(address(text));
                default -> {
                    DataType type = find(program.getDataTypeManager(), text);
                    if (type != null && type.getDataTypeManager() == program.getDataTypeManager()) yield type.getName();
                    if (joining) throw new Failure(400, text + " is no type the module holds: define it with ghidra_type first");
                    yield text;
                }
            };
            if (joining && kind.equals("variables") && !holdsVariable(member)) {
                throw new Failure(400, text + " holds no global variable: name it with ghidra_set_data first");
            }
            if (!members.contains(member)) members.add(member);
        }
        return members;
    }

    /**
     * A write that names a thing and puts it in a group in one call: the
     * group named by `group` gets the thing the write named, as `add` would
     * — it leaves the group it was in. The answer says `group`. The write and
     * the group are one transaction: a refused group undoes the write.
     */
    private Change grouped(Change change, String kind) {
        return body -> {
            String group = null;
            JsonElement given = body.remove("group");
            if (given != null && !given.isJsonNull()) group = given.getAsString().trim();
            if (group != null && !group.isEmpty() && body.has("dry_run") && body.get("dry_run").getAsBoolean()) {
                throw new Failure(400, "a dry run writes nothing, a group neither: give `group` with the write itself");
            }
            boolean equate = body.has("value") || body.has("functions") || body.has("items") || body.has("enum");
            JsonObject answer;
            try {
                answer = change.apply(body);
            } finally {
                // The write's log line shows the group it asked for.
                if (given != null) body.add("group", given);
            }
            if (group == null || group.isEmpty()) return answer;
            String member = switch (kind) {
                case "functions" -> answer.has("entry") ? answer.get("entry").getAsString() : string(body, "address", null);
                case "variables" -> answer.has("address") ? answer.get("address").getAsString() : string(body, "address", null);
                // An equate joins through its enum: the one the answer names,
                // or, for a list of places, the one the call named.
                default -> !equate ? (answer.has("name") ? answer.get("name").getAsString() : null)
                    : answer.has("enum") && !answer.get("enum").isJsonNull() ? answer.get("enum").getAsString()
                    : string(body, "enum", null);
            };
            if (member == null && equate) throw new Failure(400, "an equate joins a group through its enum: give `enum`");
            if (member == null) throw new Failure(400, "this write names nothing a group takes; set the group with ghidra_group");
            JsonObject join = new JsonObject();
            join.addProperty("name", group);
            JsonObject add = new JsonObject();
            JsonArray list = new JsonArray();
            list.add(member);
            add.add(kind, list);
            join.add("add", add);
            setGroup(join);
            answer.addProperty("group", group);
            return answer;
        };
    }

    // MARK: - The module's records

    /** The fields `ghidra_set_record` takes; `schema` is the host's. */
    private static final java.util.List<String> RECORD_FIELDS =
        java.util.List.of("record", "schema", "status", "note", "not_checked", "branch_notes", "rows", "upsert", "patch", "delete");
    private static final java.util.List<String> RECORD_STATUSES = java.util.List.of("partial", "complete", "none");
    private static final java.util.List<String> ROW_CONFIDENCES = java.util.List.of("established", "inference");

    /**
     * The records the review set — each `{status, note?, rows}` — under
     * `records`, or only `record` when the query names one. A record not set
     * is not listed: the host knows the profile's and answers it unanswered.
     */
    private JsonObject records(Map<String, String> query) {
        JsonObject answer = identity();
        JsonObject all = Harvest.records(program);
        JsonObject listed = new JsonObject();
        String only = query.get("record");
        if (all != null) {
            for (String id : all.keySet()) if (only == null || only.equals(id)) listed.add(id, all.get(id));
        }
        answer.add("records", listed);
        return answer;
    }

    /**
     * Writes one record: `rows` replaces its table, `upsert` puts rows by key,
     * `delete` takes rows by key; `status` and `note` set the record's. A
     * null `status` takes the record back to unanswered and empty. The host
     * gives `schema` — the record's `key`, `columns`, `parameters` and
     * `ref_keys` (each referenced record's key columns) from the module's
     * analysis profile — so this owner keeps no copy of a profile. Every row
     * is checked before anything is written: one wrong value refuses the
     * whole call, as `record[row i].column: expected …`.
     */
    private JsonObject setRecord(JsonObject body) throws Exception {
        String id = required(body, "record");
        for (String field : body.keySet()) {
            if (!RECORD_FIELDS.contains(field)) {
                throw new Failure(400, "`" + field + "` is not a field of a record write: status, note, not_checked, branch_notes, rows, upsert, patch, delete");
            }
        }
        if (!body.has("schema") || !body.get("schema").isJsonObject()) {
            throw new Failure(400, id + ": the call came without the record's schema (the host gives it)");
        }
        JsonObject schema = body.getAsJsonObject("schema");
        JsonArray columns = schema.has("columns") ? schema.getAsJsonArray("columns") : new JsonArray();
        if (columns.size() == 0) throw new Failure(400, id + ": the record has no columns to write");
        java.util.List<String> key = new java.util.ArrayList<>();
        if (schema.has("key")) for (JsonElement column : schema.getAsJsonArray("key")) key.add(column.getAsString());
        JsonObject parameters = schema.has("parameters") ? schema.getAsJsonObject("parameters") : new JsonObject();
        JsonObject refKeys = schema.has("ref_keys") ? schema.getAsJsonObject("ref_keys") : new JsonObject();

        boolean replaces = body.has("rows");
        boolean edits = body.has("upsert") || body.has("patch") || body.has("delete");
        if (replaces && edits) throw new Failure(400, id + ": give rows (the whole table) or upsert/patch/delete (rows by key), not both");
        JsonObject all = Harvest.records(program);
        all = all == null ? new JsonObject() : all.deepCopy();

        if (body.has("status") && body.get("status").isJsonNull()) {
            if (replaces || edits || (body.has("note") && !body.get("note").isJsonNull())) {
                throw new Failure(400, id + ".status: null takes the record back to unanswered and empty; give no rows or note with it");
            }
            all.remove(id);
            Harvest.setRecords(program, all);
            return records(Map.of());
        }
        if (!body.has("status") && !body.has("note") && !body.has("not_checked") && !body.has("branch_notes") && !replaces && !edits) {
            throw new Failure(400, id + ": give status, note, branch_notes, rows, or upsert/patch/delete");
        }

        JsonObject stored = all.has(id) && all.get(id).isJsonObject() ? all.getAsJsonObject(id) : null;
        String status = stored != null && stored.has("status") ? stored.get("status").getAsString() : "unanswered";
        String note = stored != null && stored.has("note") && !stored.get("note").isJsonNull()
            ? stored.get("note").getAsString() : null;
        String notChecked = stored != null && stored.has("not_checked") && !stored.get("not_checked").isJsonNull()
            ? stored.get("not_checked").getAsString() : null;
        JsonObject branchNotes = stored != null && stored.has("branch_notes") && stored.get("branch_notes").isJsonObject()
            ? stored.getAsJsonObject("branch_notes").deepCopy() : new JsonObject();
        java.util.Map<String, JsonObject> rows = new java.util.LinkedHashMap<>();
        if (stored != null && stored.has("rows")) {
            for (JsonElement row : stored.getAsJsonArray("rows")) {
                rows.put(rowKey(row.getAsJsonObject(), key), row.getAsJsonObject());
            }
        }

        if (replaces) {
            if (!body.get("rows").isJsonArray()) throw new Failure(400, id + ".rows: expected a list of rows");
            rows.clear();
            putRows(id, "rows", body.getAsJsonArray("rows"), columns, key, parameters, refKeys, rows);
        }
        if (body.has("delete")) {
            if (!body.get("delete").isJsonArray()) throw new Failure(400, id + ".delete: expected a list of keys");
            int index = 0;
            for (JsonElement given : body.getAsJsonArray("delete")) {
                String at = id + "[delete " + index++ + "]";
                if (!given.isJsonObject()) throw new Failure(400, at + ": expected an object of the key " + key);
                JsonObject keyRow = new JsonObject();
                for (String field : given.getAsJsonObject().keySet()) {
                    if (!key.contains(field)) throw new Failure(400, at + "." + field + ": expected only the key " + key);
                }
                for (String field : key) {
                    JsonObject column = columnNamed(columns, field);
                    JsonElement value = given.getAsJsonObject().get(field);
                    if (value == null || value.isJsonNull()) {
                        if (column.has("required") && column.get("required").getAsBoolean()) {
                            throw new Failure(400, at + "." + field + ": expected a value (part of the key)");
                        }
                        keyRow.add(field, com.google.gson.JsonNull.INSTANCE);
                    } else {
                        keyRow.add(field, recordValue(column, value, at + "." + field, refKeys));
                    }
                }
                String rowKey = rowKey(keyRow, key);
                if (rows.remove(rowKey) == null) throw new Failure(400, at + ": no row has the key " + rowKey);
            }
        }
        if (body.has("upsert")) {
            if (!body.get("upsert").isJsonArray()) throw new Failure(400, id + ".upsert: expected a list of rows");
            java.util.Map<String, JsonObject> given = new java.util.LinkedHashMap<>();
            putRows(id, "upsert", body.getAsJsonArray("upsert"), columns, key, parameters, refKeys, given);
            rows.putAll(given);
        }

        // `patch`: a recorded row by its key, only the columns given changed —
        // a value replaces, null takes it out; the rest stays as recorded.
        // The row as it comes out is checked as a whole row is.
        if (body.has("patch")) {
            if (!body.get("patch").isJsonArray()) throw new Failure(400, id + ".patch: expected a list of rows");
            JsonArray merged = new JsonArray();
            int index = 0;
            for (JsonElement given : body.getAsJsonArray("patch")) {
                String at = id + "[patch " + index++ + "]";
                if (!given.isJsonObject()) throw new Failure(400, at + ": expected an object: the key's columns and those to change");
                JsonObject change = given.getAsJsonObject();
                JsonObject keyRow = new JsonObject();
                for (String field : key) {
                    JsonObject column = columnNamed(columns, field);
                    JsonElement value = change.get(field);
                    if (value == null || value.isJsonNull()) {
                        if (column.has("required") && column.get("required").getAsBoolean()) {
                            throw new Failure(400, at + "." + field + ": expected a value (part of the key)");
                        }
                        keyRow.add(field, com.google.gson.JsonNull.INSTANCE);
                    } else {
                        keyRow.add(field, recordValue(column, value, at + "." + field, refKeys));
                    }
                }
                String rowKey = rowKey(keyRow, key);
                JsonObject recorded = rows.get(rowKey);
                if (recorded == null) throw new Failure(400, at + ": no row has the key " + rowKey + " (upsert adds one)");
                JsonObject row = recorded.deepCopy();
                for (JsonElement column : columns) {
                    JsonObject described = column.getAsJsonObject();
                    if (described.has("kind") && described.get("kind").getAsString().equals("computed")) {
                        row.remove(described.get("id").getAsString());
                    }
                }
                for (Map.Entry<String, JsonElement> entry : change.entrySet()) {
                    if (entry.getValue().isJsonNull()) row.remove(entry.getKey());
                    else row.add(entry.getKey(), entry.getValue());
                }
                merged.add(row);
            }
            java.util.Map<String, JsonObject> patched = new java.util.LinkedHashMap<>();
            putRows(id, "patch", merged, columns, key, parameters, refKeys, patched);
            rows.putAll(patched);
        }

        if (body.has("status")) {
            String asked = body.get("status").getAsString();
            if (asked.equals("unanswered")) {
                throw new Failure(400, id + ".status: give null to take the record back to unanswered");
            }
            if (!RECORD_STATUSES.contains(asked)) {
                throw new Failure(400, id + ".status: expected partial, complete or none (or null), got " + asked);
            }
            status = asked;
        }
        if (body.has("note")) {
            JsonElement given = body.get("note");
            if (given.isJsonNull()) note = null;
            else if (!given.isJsonPrimitive() || !given.getAsJsonPrimitive().isString()) {
                throw new Failure(400, id + ".note: expected text");
            } else note = given.getAsString().trim().isEmpty() ? null : given.getAsString();
        }
        // What the review has not checked yet — the reader is told not to
        // take the rows as whole there; `note` says what the rows cover.
        if (body.has("not_checked")) {
            JsonElement given = body.get("not_checked");
            if (given.isJsonNull()) notChecked = null;
            else if (!given.isJsonPrimitive() || !given.getAsJsonPrimitive().isString()) {
                throw new Failure(400, id + ".not_checked: expected text");
            } else notChecked = given.getAsString().trim().isEmpty() ? null : given.getAsString();
        }
        // A note per branch of the list — a value of the record's group
        // column: what the review covered and left out there. Given by
        // branch, merged into the stored ones; null or empty text takes one out.
        if (body.has("branch_notes")) {
            JsonArray branches = schema.has("branches") && schema.get("branches").isJsonArray()
                ? schema.getAsJsonArray("branches") : null;
            if (branches == null) throw new Failure(400, id + ".branch_notes: the record has no branches");
            java.util.List<String> allowed = new java.util.ArrayList<>();
            for (JsonElement branch : branches) allowed.add(branch.getAsString());
            JsonElement given = body.get("branch_notes");
            if (!given.isJsonObject()) throw new Failure(400, id + ".branch_notes: expected an object of branch: text");
            for (String branch : given.getAsJsonObject().keySet()) {
                if (!allowed.contains(branch)) {
                    throw new Failure(400, id + ".branch_notes." + branch + ": expected one of " + allowed);
                }
                JsonElement text = given.getAsJsonObject().get(branch);
                if (text.isJsonNull() || (text.isJsonPrimitive() && text.getAsJsonPrimitive().isString()
                        && text.getAsString().trim().isEmpty())) {
                    branchNotes.remove(branch);
                } else if (!text.isJsonPrimitive() || !text.getAsJsonPrimitive().isString()) {
                    throw new Failure(400, id + ".branch_notes." + branch + ": expected text");
                } else {
                    branchNotes.addProperty(branch, text.getAsString());
                }
            }
        }
        // Rows written to a record nobody answered yet: the review goes on.
        if (status.equals("unanswered") && (replaces || edits) && !rows.isEmpty()) {
            status = "partial";
            if (note == null) note = "review continues";
        }
        if (status.equals("partial") && note == null && notChecked != null) note = "";
        if ((status.equals("partial") || status.equals("none")) && note == null) {
            throw new Failure(400, id + ".note: expected a note with status " + status
                + (status.equals("none") ? " (why the module has none)" : " (what is left)"));
        }
        if (status.equals("none") && !rows.isEmpty()) {
            throw new Failure(400, id + ".status: none takes no rows; " + rows.size() + " are recorded — delete them, or say partial or complete");
        }
        if (status.equals("complete") && rows.isEmpty()) {
            throw new Failure(400, id + ".status: complete with no rows — use none with the reason");
        }

        java.util.List<JsonObject> sorted = new java.util.ArrayList<>(rows.values());
        sorted.sort((a, b) -> compareKeys(a, b, key));
        if (status.equals("unanswered") && sorted.isEmpty() && note == null && notChecked == null && branchNotes.size() == 0) {
            all.remove(id);
        } else {
            JsonObject record = new JsonObject();
            record.addProperty("status", status);
            if (note != null && !note.isEmpty()) record.addProperty("note", note);
            if (notChecked != null) record.addProperty("not_checked", notChecked);
            if (branchNotes.size() > 0) record.add("branch_notes", branchNotes);
            JsonArray table = new JsonArray();
            for (JsonObject row : sorted) table.add(row);
            record.add("rows", table);
            all.add(id, record);
        }
        Harvest.setRecords(program, all);
        return records(Map.of());
    }

    /** Checks `given` rows into `into` by key; a key twice is refused. */
    private void putRows(String id, String field, JsonArray given, JsonArray columns, java.util.List<String> key,
                         JsonObject parameters, JsonObject refKeys, java.util.Map<String, JsonObject> into) throws Failure {
        java.util.Map<String, Integer> seen = new java.util.HashMap<>();
        int index = 0;
        for (JsonElement element : given) {
            String at = id + "[" + (field.equals("rows") ? "row " : field + " ") + index + "]";
            JsonObject row = recordRow(element, columns, at, refKeys, true);
            computeColumns(row, columns, parameters);
            String rowKey = rowKey(row, key);
            Integer earlier = seen.put(rowKey, index);
            if (earlier != null) {
                throw new Failure(400, at + ": expected a key of its own; row " + earlier + " has the key " + rowKey + " too");
            }
            into.put(rowKey, row);
            index++;
        }
    }

    private static JsonObject columnNamed(JsonArray columns, String id) throws Failure {
        for (JsonElement column : columns) {
            if (column.getAsJsonObject().get("id").getAsString().equals(id)) return column.getAsJsonObject();
        }
        throw new Failure(500, "the schema names `" + id + "` in its key but has no such column");
    }

    /** One row, checked and in its canonical form: the columns in their order, then `confidence` and `note`. */
    /// Whether the row's own values lift `required` from a column: the
    /// column's `optional_when` names another column and the words that,
    /// written there, leave this one free to be empty or left out.
    private static boolean optionalHere(JsonObject column, JsonObject given) {
        if (!column.has("optional_when") || !column.get("optional_when").isJsonObject()) return false;
        for (Map.Entry<String, JsonElement> entry : column.getAsJsonObject("optional_when").entrySet()) {
            JsonElement other = given.get(entry.getKey());
            if (other == null || !other.isJsonPrimitive() || !other.getAsJsonPrimitive().isString()) continue;
            for (JsonElement word : entry.getValue().getAsJsonArray()) {
                if (word.getAsString().equals(other.getAsString())) return true;
            }
        }
        return false;
    }

    private JsonObject recordRow(JsonElement element, JsonArray columns, String at, JsonObject refKeys,
                                 boolean topLevel) throws Failure {
        if (!element.isJsonObject()) throw new Failure(400, at + ": expected a row (an object)");
        JsonObject given = element.getAsJsonObject();
        java.util.Set<String> known = new java.util.HashSet<>();
        for (JsonElement column : columns) known.add(column.getAsJsonObject().get("id").getAsString());
        for (String field : given.keySet()) {
            if (known.contains(field)) continue;
            if (topLevel && (field.equals("confidence") || field.equals("note"))) continue;
            StringBuilder names = new StringBuilder();
            for (JsonElement column : columns) {
                if (column.getAsJsonObject().get("kind").getAsString().equals("computed")) continue;
                if (names.length() > 0) names.append(", ");
                names.append(column.getAsJsonObject().get("id").getAsString());
            }
            throw new Failure(400, at + "." + field + ": expected one of the record's columns: " + names
                              + (topLevel ? ", confidence, note" : ""));
        }
        JsonObject row = new JsonObject();
        String note = null;
        if (topLevel && given.has("note") && !given.get("note").isJsonNull()) {
            JsonElement value = given.get("note");
            if (!value.isJsonPrimitive() || !value.getAsJsonPrimitive().isString()) throw new Failure(400, at + ".note: expected text");
            if (!value.getAsString().trim().isEmpty()) note = value.getAsString();
        }
        for (JsonElement element2 : columns) {
            JsonObject column = element2.getAsJsonObject();
            String name = column.get("id").getAsString();
            String kind = column.get("kind").getAsString();
            JsonElement value = given.get(name);
            if (kind.equals("computed")) {
                if (value != null) throw new Failure(400, at + "." + name + ": expected nothing — it is computed; leave it out");
                continue;
            }
            if (optionalHere(column, given)) {
                column = column.deepCopy();
                column.addProperty("required", false);
            }
            if (value == null || value.isJsonNull()) {
                if (column.has("required") && column.get("required").getAsBoolean()) {
                    throw new Failure(400, at + "." + name + ": expected a value (required)");
                }
                continue;
            }
            JsonElement checked = recordValue(column, value, at + "." + name, refKeys);
            if (column.has("note_for") && checked.isJsonPrimitive() && checked.getAsJsonPrimitive().isString()) {
                for (JsonElement word : column.getAsJsonArray("note_for")) {
                    if (word.getAsString().equals(checked.getAsString()) && note == null) {
                        throw new Failure(400, at + ".note: expected a note saying how, with " + name + " " + checked.getAsString());
                    }
                }
            }
            row.add(name, checked);
        }
        if (topLevel) {
            JsonElement confidence = given.get("confidence");
            if (confidence == null || confidence.isJsonNull()) {
                throw new Failure(400, at + ".confidence: expected established or inference (required)");
            }
            String text = confidence.isJsonPrimitive() ? confidence.getAsString() : "";
            if (!ROW_CONFIDENCES.contains(text)) {
                throw new Failure(400, at + ".confidence: expected established or inference, got " + confidence);
            }
            row.addProperty("confidence", text);
            if (note != null) row.addProperty("note", note);
        }
        return row;
    }

    /** The computed columns of a checked row, from it and the record's parameters. */
    private static void computeColumns(JsonObject row, JsonArray columns, JsonObject parameters) {
        for (JsonElement element : columns) {
            JsonObject column = element.getAsJsonObject();
            if (!column.get("kind").getAsString().equals("computed") || !column.has("compute")) continue;
            String name = column.get("id").getAsString();
            switch (column.get("compute").getAsString()) {
                case "ec_ram_address" -> {
                    Long base = parameters.has("ec_ram_base") ? integerOf(parameters.get("ec_ram_base")) : null;
                    Long offset = row.has("offset") ? integerOf(row.get("offset")) : null;
                    if (base != null && offset != null) row.addProperty(name, "0x" + Long.toHexString(base + offset).toUpperCase());
                }
                case "smbus_address_8bit" -> {
                    Long address = row.has("address") ? integerOf(row.get("address")) : null;
                    if (address != null) row.addProperty(name, String.format("0x%02X", address * 2));
                }
                default -> { }
            }
        }
    }

    /** An integer given as a JSON number, decimal text or `0x…`; null for anything else. */
    private static Long integerOf(JsonElement value) {
        if (value == null || !value.isJsonPrimitive()) return null;
        com.google.gson.JsonPrimitive primitive = value.getAsJsonPrimitive();
        try {
            if (primitive.isNumber()) {
                java.math.BigDecimal number = primitive.getAsBigDecimal();
                return number.stripTrailingZeros().scale() <= 0 ? number.longValueExact() : null;
            }
            if (primitive.isString()) {
                String text = primitive.getAsString().trim();
                if (text.startsWith("0x") || text.startsWith("0X")) return Long.parseLong(text.substring(2), 16);
                if (text.matches("-?[0-9]+")) return Long.parseLong(text);
            }
        } catch (RuntimeException notAnInteger) {
            return null;
        }
        return null;
    }

    /** One value of `column`, checked and canonical. */
    private JsonElement recordValue(JsonObject column, JsonElement value, String at, JsonObject refKeys) throws Failure {
        String kind = column.get("kind").getAsString();
        java.util.List<String> values = new java.util.ArrayList<>();
        if (column.has("values")) for (JsonElement word : column.getAsJsonArray("values")) values.add(word.getAsString());
        String pattern = column.has("pattern") ? column.get("pattern").getAsString() : null;
        Long min = column.has("min") ? column.get("min").getAsLong() : null;
        Long max = column.has("max") ? column.get("max").getAsLong() : null;
        boolean isString = value.isJsonPrimitive() && value.getAsJsonPrimitive().isString();
        switch (kind) {
            case "text", "pattern" -> {
                if (!isString) throw new Failure(400, at + ": expected text, got " + value);
                String text = value.getAsString();
                if (text.trim().isEmpty()) throw new Failure(400, at + ": expected text, got an empty string");
                if (pattern != null && !text.matches(pattern)) {
                    throw new Failure(400, at + ": expected text matching " + pattern + ", got " + value);
                }
                return new com.google.gson.JsonPrimitive(text);
            }
            case "int", "byte" -> {
                if (isString && values.contains(value.getAsString())) return new com.google.gson.JsonPrimitive(value.getAsString());
                Long number = integerOf(value);
                boolean isByte = kind.equals("byte");
                long low = isByte ? 0 : (min == null ? Long.MIN_VALUE : min);
                long high = isByte ? 0xFF : (max == null ? Long.MAX_VALUE : max);
                String expected = isByte ? "a byte 0x00…0xFF"
                    : "an integer" + (min != null || max != null ? " " + (min == null ? "" : min) + "…" + (max == null ? "" : max) : "")
                      + (values.isEmpty() ? "" : " or " + String.join("/", values));
                if (number == null || number < low || number > high) throw new Failure(400, at + ": expected " + expected + ", got " + value);
                if (isByte) return new com.google.gson.JsonPrimitive(String.format("0x%02X", number));
                if (column.has("hex") && column.get("hex").getAsBoolean()) {
                    return new com.google.gson.JsonPrimitive("0x" + Long.toHexString(number).toUpperCase());
                }
                return new com.google.gson.JsonPrimitive(number);
            }
            case "enum" -> {
                if (!isString || !values.contains(value.getAsString())) {
                    throw new Failure(400, at + ": expected one of " + String.join(", ", values) + ", got " + value);
                }
                return new com.google.gson.JsonPrimitive(value.getAsString());
            }
            case "bool" -> {
                if (!value.isJsonPrimitive() || !value.getAsJsonPrimitive().isBoolean()) {
                    throw new Failure(400, at + ": expected true or false, got " + value);
                }
                return value;
            }
            case "code" -> {
                if (!isString) throw new Failure(400, at + ": expected a code address (\"0x…\"), got " + value);
                Address address;
                try {
                    address = address(value.getAsString());
                } catch (Failure notAnAddress) {
                    throw new Failure(400, at + ": expected a code address (\"0x…\"), got " + value);
                }
                if (program.getFunctionManager().getFunctionContaining(address) == null) {
                    throw new Failure(400, at + ": expected a code address inside a function, got " + value
                                      + " — no function holds it");
                }
                return new com.google.gson.JsonPrimitive(hex(address));
            }
            case "data" -> {
                if (!isString) throw new Failure(400, at + ": expected a data address (\"0x…\"), got " + value);
                Address address;
                try {
                    address = address(value.getAsString());
                } catch (Failure notAnAddress) {
                    throw new Failure(400, at + ": expected a data address (\"0x…\"), got " + value);
                }
                if (!program.getMemory().contains(address)) {
                    throw new Failure(400, at + ": expected a data address in the module's memory, got " + value);
                }
                return new com.google.gson.JsonPrimitive(hex(address));
            }
            case "list" -> {
                if (!value.isJsonArray()) throw new Failure(400, at + ": expected a list, got " + value);
                JsonObject element = column.deepCopy();
                element.addProperty("kind", column.has("of") ? column.get("of").getAsString() : "text");
                element.remove("of");
                JsonArray checked = new JsonArray();
                int index = 0;
                for (JsonElement item : value.getAsJsonArray()) {
                    if (item.isJsonNull()) throw new Failure(400, at + "[" + index + "]: expected a value, got null");
                    checked.add(recordValue(element, item, at + "[" + index++ + "]", refKeys));
                }
                if (checked.size() == 0 && column.has("required") && column.get("required").getAsBoolean()) {
                    throw new Failure(400, at + ": expected at least one entry (required)");
                }
                return checked;
            }
            case "rows" -> {
                if (!value.isJsonArray()) throw new Failure(400, at + ": expected a list of rows, got " + value);
                JsonArray nested = column.has("columns") ? column.getAsJsonArray("columns") : new JsonArray();
                JsonArray checked = new JsonArray();
                int index = 0;
                for (JsonElement item : value.getAsJsonArray()) {
                    checked.add(recordRow(item, nested, at + "[" + index++ + "]", refKeys, false));
                }
                if (checked.size() == 0 && column.has("required") && column.get("required").getAsBoolean()) {
                    throw new Failure(400, at + ": expected at least one row (required)");
                }
                return checked;
            }
            case "ref" -> {
                String target = column.has("ref") ? column.get("ref").getAsString() : null;
                if (target == null || !refKeys.has(target)) throw new Failure(500, at + ": the schema gives no key for " + target);
                JsonArray keyColumns = refKeys.getAsJsonArray(target);
                if (keyColumns.size() == 1) {
                    JsonObject keyColumn = keyColumns.get(0).getAsJsonObject();
                    JsonElement single = value;
                    // One field named as the key's column reads as the value.
                    if (value.isJsonObject() && value.getAsJsonObject().size() == 1
                        && value.getAsJsonObject().has(keyColumn.get("id").getAsString())) {
                        single = value.getAsJsonObject().get(keyColumn.get("id").getAsString());
                    }
                    return recordValue(keyColumn, single, at + " (" + target + "." + keyColumn.get("id").getAsString() + ")", refKeys);
                }
                if (!value.isJsonObject()) {
                    StringBuilder names = new StringBuilder();
                    for (JsonElement keyColumn : keyColumns) {
                        if (names.length() > 0) names.append(", ");
                        names.append(keyColumn.getAsJsonObject().get("id").getAsString());
                    }
                    throw new Failure(400, at + ": expected a row of " + target + " by its key {" + names + "}, got " + value);
                }
                JsonObject checked = recordRow(value, keyColumns, at + " (" + target + ")", refKeys, false);
                for (JsonElement keyColumn : keyColumns) {
                    String name = keyColumn.getAsJsonObject().get("id").getAsString();
                    if (!checked.has(name)) checked.add(name, com.google.gson.JsonNull.INSTANCE);
                }
                return checked;
            }
            case "computed" -> throw new Failure(400, at + ": expected nothing — it is computed; leave it out");
            default -> throw new Failure(500, at + ": the schema has a column of unknown kind " + kind);
        }
    }

    /** A row's key as text: its key columns' canonical values, in key order, as a JSON list. */
    private static String rowKey(JsonObject row, java.util.List<String> key) {
        JsonArray values = new JsonArray();
        for (String column : key) values.add(row.has(column) ? row.get(column) : com.google.gson.JsonNull.INSTANCE);
        return values.toString();
    }

    /** Key order: column by column, nothing first, then numbers (hex text read as one), then text. */
    private static int compareKeys(JsonObject a, JsonObject b, java.util.List<String> key) {
        for (String column : key) {
            JsonElement left = a.get(column);
            JsonElement right = b.get(column);
            boolean leftNone = left == null || left.isJsonNull();
            boolean rightNone = right == null || right.isJsonNull();
            if (leftNone || rightNone) {
                if (leftNone && rightNone) continue;
                return leftNone ? -1 : 1;
            }
            Long leftNumber = integerOf(left);
            Long rightNumber = integerOf(right);
            int order;
            if (leftNumber != null && rightNumber != null) order = Long.compare(leftNumber, rightNumber);
            else if (leftNumber != null) order = -1;
            else if (rightNumber != null) order = 1;
            else order = (left.isJsonPrimitive() ? left.getAsString() : left.toString())
                .compareTo(right.isJsonPrimitive() ? right.getAsString() : right.toString());
            if (order != 0) return order;
        }
        return 0;
    }

    /** One entry, checked and written in its canonical form. */
    private JsonObject interfaceEntry(String list, int index, JsonElement element) throws Failure {
        String where = list + "[" + index + "]";
        if (!element.isJsonObject()) throw new Failure(400, where + " is an object");
        JsonObject given = element.getAsJsonObject();
        java.util.Set<String> allowed = new java.util.HashSet<>(
            java.util.List.of("guid", "name", "kind", "address", "condition", "purpose"));
        if (list.equals("installs")) allowed.add("method");
        if (list.equals("locates")) allowed.add("required");
        if (list.equals("notifies")) allowed.add("callback");
        for (String key : given.keySet()) {
            if (!allowed.contains(key)) throw new Failure(400, where + ": `" + key + "` is not a field of " + list);
        }
        String guid = string(given, "guid", "").trim();
        if (!GUID.matcher(guid).matches()) {
            throw new Failure(400, where + ": guid is written 8-4-4-4-12, as 0AE8CE5D-E448-4437-A8D7-EBF5F194F731");
        }
        String name = string(given, "name", "").trim();
        if (name.isEmpty() || !name.matches("[A-Za-z_][A-Za-z0-9_]*")) {
            throw new Failure(400, where + ": name is the GUID registry's name for it, as gEfiPeiMemoryDiscoveredPpiGuid");
        }
        String kind = string(given, "kind", "");
        if (!kind.equals("ppi") && !kind.equals("protocol")) throw new Failure(400, where + ": kind is ppi or protocol");
        String condition = string(given, "condition", "").trim();
        if (condition.isEmpty()) throw new Failure(400, where + ": condition is `always` or when it happens");
        String purpose = string(given, "purpose", "").trim();
        if (purpose.isEmpty()) {
            throw new Failure(400, where + ": purpose says in a sentence or two why the module needs this and what it "
                + "gives: what the interface is used for here, and anything particular about its use");
        }
        String method = list.equals("installs") ? string(given, "method", "install") : null;
        if (method != null && !java.util.List.of("install", "reinstall", "handoff").contains(method)) {
            throw new Failure(400, where + ": method is install, reinstall or handoff");
        }
        Address address = address(string(given, "address", ""));
        ghidra.program.model.listing.Listing listing = program.getListing();
        Instruction instruction = listing.getInstructionAt(address);
        boolean inCode = instruction != null && program.getFunctionManager().getFunctionContaining(address) != null;
        Data data = listing.getDataAt(address);
        boolean typedData = data != null && data.isDefined();
        if (!inCode && !typedData) {
            String why = instruction != null ? "an instruction outside any function"
                : program.getMemory().contains(address) ? "neither an instruction nor a typed datum"
                : "outside the module";
            throw new Failure(409, where + ": " + hex(address) + " is " + why + ". The address is where the module "
                + "supplies the GUID: the call, in a function, that passes it or its descriptor, or the descriptor "
                + "or list itself, typed with ghidra_set_data first");
        }
        JsonObject entry = new JsonObject();
        entry.addProperty("guid", guid.toUpperCase(java.util.Locale.ROOT));
        entry.addProperty("name", name);
        entry.addProperty("kind", kind);
        entry.addProperty("address", hex(address));
        entry.addProperty("condition", condition);
        entry.addProperty("purpose", purpose);
        if (method != null) entry.addProperty("method", method);
        if (list.equals("locates")) {
            if (!given.has("required") || !given.get("required").isJsonPrimitive()
                || !given.get("required").getAsJsonPrimitive().isBoolean()) {
                throw new Failure(400, where + ": required is true when the module stops or fails without it, false otherwise");
            }
            entry.addProperty("required", given.get("required").getAsBoolean());
        }
        if (list.equals("notifies")) {
            Address callback = address(string(given, "callback", ""));
            if (program.getFunctionManager().getFunctionAt(callback) == null) {
                throw new Failure(409, where + ": callback " + hex(callback) + " is no function's entry; "
                    + "a notify function the table alone names is made with ghidra_function_create");
            }
            entry.addProperty("callback", hex(callback));
        }
        return entry;
    }

    /** Turns `old_text` and `new_text` into the section's new `text`. */
    private void replaceInSection(JsonObject body) throws Failure {
        String old = string(body, "old_text", null), replacement = string(body, "new_text", null);
        String section = string(body, "section", null);
        if (old == null || old.isEmpty() || replacement == null) {
            throw new Failure(400, "give `old_text` and `new_text` together; `old_text` is not empty");
        }
        if (section == null || section.isEmpty()) throw new Failure(400, "`old_text` is looked for in a `section`");
        for (String other : new String[] {"text", "delete", "before", "after"}) {
            if (body.has(other)) throw new Failure(400, "`old_text` takes no `" + other + "`");
        }
        String heading = section.startsWith("## ") ? section.substring(3).trim() : section.trim();
        String now = Harvest.sectionBody(Harvest.description(program), heading);
        if (now == null) throw new Failure(404, "no section \"" + heading + "\"");
        int first = now.indexOf(old);
        if (first < 0) throw new Failure(404, "`old_text` is not in section \"" + heading + "\"");
        if (now.indexOf(old, first + 1) >= 0) {
            throw new Failure(409, "`old_text` occurs more than once in section \"" + heading + "\": nothing was changed");
        }
        body.addProperty("text", now.substring(0, first) + replacement + now.substring(first + old.length()));
    }

    // MARK: - The lease

    private void lease(HttpExchange exchange, JsonObject body) throws Exception {
        OwnerCalls.LeaseRequest asked = OwnerCalls.LeaseRequest.read(body);
        expireLease();
        String holder = asked.holder;
        // The same holder asking again is a host that lost its token — a
        // server restarted while this owner ran on: it takes the lease over.
        if (leaseToken != null && leaseToken.length() > 0 && holder.equals(leaseHolder)) {
            System.out.println("OWNER LEASE TAKEN OVER by " + holder);
            if (program.isChanged()) saveProgram("lease taken over by " + holder);
            leaseToken = null;
        }
        if (leaseToken != null) {
            JsonObject refused = new JsonObject();
            refused.addProperty("error", "the module is leased to " + leaseHolder);
            refused.addProperty("holder", leaseHolder);
            refused.addProperty("expires_in", (leaseExpires - System.currentTimeMillis()) / 1000);
            json(exchange, 409, refused);
            return;
        }
        leaseTtl = Math.max(30, Math.min(asked.ttl, 86400)) * 1000L;
        leaseToken = UUID.randomUUID().toString();
        leaseHolder = holder;
        leaseExpires = System.currentTimeMillis() + leaseTtl;
        System.out.println("OWNER LEASE " + holder);
        JsonObject answer = identity();
        answer.addProperty("token", leaseToken);
        answer.addProperty("expires_in", leaseTtl / 1000);
        json(exchange, 200, OwnerCalls.Lease.read(answer).json());
    }

    private JsonObject release(HttpExchange exchange) throws Exception {
        requireLease(exchange);
        if (program.isChanged()) saveProgram("lease released by " + leaseHolder);
        System.out.println("OWNER RELEASE " + leaseHolder);
        leaseToken = null;
        leaseHolder = null;
        JsonObject answer = identity();
        answer.addProperty("released", true);
        return OwnerCalls.Released.read(answer).json();
    }

    private void expireLease() {
        if (leaseToken == null || System.currentTimeMillis() < leaseExpires) return;
        System.out.println("OWNER EXPIRED " + leaseHolder);
        try {
            if (program.isChanged()) saveProgram("lease of " + leaseHolder + " expired");
        } catch (Exception error) {
            System.err.println("OWNER save on expiry: " + error);
        }
        leaseToken = null;
        leaseHolder = null;
    }

    private void requireLease(HttpExchange exchange) throws Failure {
        expireLease();
        String token = exchange.getRequestHeaders().getFirst("X-Lease");
        if (leaseToken == null) throw new Failure(403, "take the write lease first: POST /v1/lease");
        if (!leaseToken.equals(token)) throw new Failure(403, "the module is leased to " + leaseHolder);
        leaseExpires = System.currentTimeMillis() + leaseTtl;
    }

    // MARK: - Writes

    private interface Change {
        JsonObject apply(JsonObject body) throws Exception;
    }

    /**
     * One change: under the lease, in a transaction of its own that is
     * committed only if the change succeeded. A refused change rolls back
     * itself and nothing before it — the lesson of phase 0.
     */
    /** Ends a transaction begun when the program's number stood at `before`. */
    private void endTransaction(int transaction, boolean commit, long before) {
        // A function type the change brought in from an archive is EFIAPI
        // too, and a UINT8 it brought in is shown in hex.
        if (commit) {
            efiApiFunctionTypes(program);
            hexUint8(program);
        }
        program.endTransaction(transaction, commit);
        if (commit && program.getModificationNumber() != before) noteJournal();
        if (commit) keepWrites();
    }

    /**
     * EDK2's function types carry no convention in the archives — EFIAPI is a
     * macro the parser drops — and a 32-bit program's default is the windows
     * spec's `__stdcall`: every indirect call through a PEI service or a PPI
     * member then read as one that takes its arguments off the stack, and the
     * stack locals after it moved by the arguments' size (issue 4a9a4484).
     * EFIAPI is `__cdecl` on IA32 (ProcessorBind.h). Only a type with no
     * convention is changed; one a review or the image set stays. Answers how
     * many it changed. Inside a transaction.
     */
    static int efiApiFunctionTypes(Program program) {
        if (program.getDefaultPointerSize() != 4
            || program.getCompilerSpec().getCallingConvention("__cdecl") == null) return 0;
        return efiApiFunctionTypes(program.getDataTypeManager());
    }

    /** The same over any manager of 32-bit types: the program's, a shared archive's. */
    static int efiApiFunctionTypes(ghidra.program.model.data.DataTypeManager manager) {
        int changed = 0;
        java.util.Iterator<DataType> types = manager.getAllDataTypes();
        java.util.List<ghidra.program.model.data.FunctionDefinition> unknown = new java.util.ArrayList<>();
        while (types.hasNext()) {
            if (types.next() instanceof ghidra.program.model.data.FunctionDefinition function
                && ghidra.program.model.lang.CompilerSpec.CALLING_CONVENTION_unknown
                    .equals(function.getCallingConventionName())) {
                unknown.add(function);
            }
        }
        for (ghidra.program.model.data.FunctionDefinition function : unknown) {
            try {
                function.setCallingConvention("__cdecl");
                changed++;
            } catch (Exception error) {
                System.err.println("OWNER EFIAPI " + function.getPathName() + ": " + error);
            }
        }
        return changed;
    }

    /** The program option that counts a review's writes. */
    private static final String WRITES = "writes";

    /**
     * How many changes a review made in the program, over all its sessions. The
     * number is the program's own and moves in the transaction of the change:
     * a rollback takes it back, and a program that lost its last minutes has
     * lost it with them. What the host does by itself — its links, a publish's
     * marks, the preparation of an older project — is not counted.
     */
    private long writes() {
        return program.getOptions(Harvest.OPTIONS).getLong(WRITES, 0);
    }

    /** Counts the change of the transaction that is open, if the request is a review's write and changed anything. */
    private void countWrite(long before) {
        if (journalKind == null || program.getModificationNumber() == before) return;
        program.getOptions(Harvest.OPTIONS).setLong(WRITES, writes() + 1);
    }

    /** Every save goes here. */
    private void saveProgram(String why) throws Exception {
        program.save(why, TaskMonitor.DUMMY);
        keepWrites();
        sayOnDisk("SAVED (" + why + ")");
    }

    /**
     * The log's evidence that the program is on the disk: the module, the time
     * and how many writes `ghidra_unpublished` lists. Before the list is read,
     * as the owner starts, there is no count to give.
     */
    private void sayOnDisk(String what) {
        long listed = journal.values().stream().flatMap(kinds -> kinds.values().stream()).mapToLong(Long::longValue).sum();
        System.out.println("OWNER " + what + " " + options.get("module")
            + (journalFile == null ? "" : ", unpublished writes: " + listed)
            + ", " + java.time.Instant.now().truncatedTo(java.time.temporal.ChronoUnit.SECONDS));
        System.out.flush();
    }

    private static final long SAVE_EVERY_SECONDS = 300;

    /** What the review wrote since the last save, to the disk: no publish, and nothing told to anyone. */
    private void saveInWork() {
        try {
            if (program.isChanged()) saveProgram("in work");
        } catch (Exception error) {
            System.err.println("OWNER save in work: " + error);
        }
    }

    /**
     * At open: a project from before the count was the program's own takes it
     * from the file beside it, so what its last publish recorded still
     * compares. After that a file ahead of the program means an owner went away
     * with writes it had not saved: a kill, or a save that failed. They cannot
     * be had back, so it is said once here and stays in a file beside the
     * project.
     */
    private void settleWrites() {
        long written = readWrites();
        if (!program.getOptions(Harvest.OPTIONS).contains(WRITES)) {
            int transaction = program.startTransaction("count of writes");
            try {
                program.getOptions(Harvest.OPTIONS).setLong(WRITES, written);
            } finally {
                program.endTransaction(transaction, true);
            }
        }
        if (written > writes()) {
            String line = java.time.Instant.now() + ": " + (written - writes())
                + " writes were not saved when the last owner ended\n";
            System.out.print("OWNER LOST " + line);
            try {
                Files.writeString(lostFile.toPath(), line, java.nio.file.StandardOpenOption.CREATE,
                                  java.nio.file.StandardOpenOption.APPEND);
            } catch (Exception error) {
                System.err.println("OWNER lost: " + error);
            }
        }
        keepWrites();
    }

    /**
     * The count in a file, for a reader with no owner up and for the next owner
     * to find what this one lost: written as soon as it moves.
     */
    private void keepWrites() {
        if (writesFile == null || writesFile.isFile() && readWrites() == writes()) return;
        try {
            File next = new File(writesFile.getPath() + ".new");
            Files.writeString(next.toPath(), Long.toString(writes()));
            Files.move(next.toPath(), writesFile.toPath(), StandardCopyOption.REPLACE_EXISTING,
                       StandardCopyOption.ATOMIC_MOVE);
        } catch (Exception error) {
            System.err.println("OWNER writes: " + error);
        }
    }

    /** `/v1/rename/function` → `rename_function`; a request that is no review write has no kind. */
    private static String journalKindOf(String path, Map<String, String> query) {
        // Links the host makes of itself are stored and are no review's writes;
        // it says which are (`review=1`).
        if (path.equals("/v1/library/apply") && !"1".equals(query.get("review"))) return null;
        if (!path.startsWith("/v1/") || path.equals("/v1/publish") || path.equals("/v1/lease")
            || path.equals("/v1/save") || path.equals("/v1/stop") || path.startsWith("/v1/preview/")
            || path.equals("/v1/export") || path.equals("/v1/settle")
            // A publish's own last steps: no review wrote them.
            || path.equals("/v1/library/mark") || path.equals("/v1/library/release") || path.equals("/v1/types/merge")) return null;
        return path.substring(4).replace('/', '_').replace('-', '_');
    }

    /**
     * One committed change of the request in progress, under each place its
     * body named — the function holding it, or the address when no function
     * does — or under `module` when it named none (a type, the description).
     * The places are the ones the call was asked for: what a lead assigned.
     */
    private void noteJournal() {
        if (journalKind == null) return;
        java.util.LinkedHashSet<String> groups = new java.util.LinkedHashSet<>();
        if (journalPlaces != null) {
            for (String place : journalPlaces) {
                try {
                    Address at = address(place);
                    Function function = program.getFunctionManager().getFunctionContaining(at);
                    groups.add(hex(function != null ? function.getEntryPoint() : at));
                } catch (Exception error) {
                    // not an address: counted under the module below
                }
            }
        }
        if (groups.isEmpty()) groups.add("module");
        for (String group : groups) {
            journal.computeIfAbsent(group, key -> new java.util.TreeMap<>()).merge(journalKind, 1L, Long::sum);
        }
        keepJournal();
    }

    private static java.util.TreeMap<String, java.util.TreeMap<String, Long>> copyOf(
        java.util.TreeMap<String, java.util.TreeMap<String, Long>> groups) {
        java.util.TreeMap<String, java.util.TreeMap<String, Long>> copy = new java.util.TreeMap<>();
        groups.forEach((place, kinds) -> copy.put(place, new java.util.TreeMap<>(kinds)));
        return copy;
    }

    /**
     * `POST /v1/published`: the last export is a stored revision. What it
     * carried is published; a write made since stays listed. An owner that did
     * not make the export — the host finishes a publish its predecessor began —
     * has taken no write since, and lists none.
     */
    private JsonObject published() throws Exception {
        if (journalExported == null) {
            journal.clear();
        } else {
            journalExported.forEach((place, kinds) -> {
                java.util.TreeMap<String, Long> now = journal.get(place);
                if (now == null) return;
                kinds.forEach((kind, count) -> now.computeIfPresent(kind, (k, n) -> n > count ? n - count : null));
                if (now.isEmpty()) journal.remove(place);
            });
            journalExported = null;
        }
        keepJournal();
        return identity();
    }

    private void clearJournal() {
        journal.clear();
        keepJournal();
    }

    private void keepJournal() {
        if (journalFile == null) return;
        try {
            File next = new File(journalFile.getPath() + ".new");
            Files.writeString(next.toPath(), COMPACT.toJson(journal));
            Files.move(next.toPath(), journalFile.toPath(), StandardCopyOption.REPLACE_EXISTING,
                       StandardCopyOption.ATOMIC_MOVE);
        } catch (Exception error) {
            System.err.println("OWNER journal: " + error);
        }
    }

    private void readJournal() {
        try {
            if (!journalFile.isFile()) return;
            JsonObject kept = JsonParser.parseString(Files.readString(journalFile.toPath())).getAsJsonObject();
            for (Map.Entry<String, JsonElement> group : kept.entrySet()) {
                java.util.TreeMap<String, Long> kinds = new java.util.TreeMap<>();
                for (Map.Entry<String, JsonElement> kind : group.getValue().getAsJsonObject().entrySet()) {
                    kinds.put(kind.getKey(), kind.getValue().getAsLong());
                }
                journal.put(group.getKey(), kinds);
            }
        } catch (Exception error) {
            System.err.println("OWNER journal: " + error);
        }
    }

    /**
     * `GET /v1/unpublished`: the writes since the last publish, grouped by
     * function (entry and current name), by address outside any function, and
     * `module` for those of no address. `function=` or `addresses=a,b` keeps
     * the groups of those places only.
     */
    private JsonObject unpublished(Map<String, String> query) throws Exception {
        java.util.Set<String> only = null;
        String asked = query.getOrDefault("function", query.get("addresses"));
        if (asked != null && !asked.isEmpty()) {
            only = new java.util.HashSet<>();
            for (String place : asked.split(",")) {
                place = place.trim();
                if (place.isEmpty()) continue;
                if (place.equals("module")) { only.add("module"); continue; }
                Address at = address(place);
                Function function = program.getFunctionManager().getFunctionContaining(at);
                only.add(hex(function != null ? function.getEntryPoint() : at));
            }
        }
        JsonArray groups = new JsonArray();
        long total = 0;
        for (Map.Entry<String, java.util.TreeMap<String, Long>> group : journal.entrySet()) {
            if (only != null && !only.contains(group.getKey())) continue;
            JsonObject item = new JsonObject();
            if (group.getKey().equals("module")) {
                item.addProperty("module", true);
            } else {
                Address at = address(group.getKey());
                Function function = program.getFunctionManager().getFunctionAt(at);
                if (function != null) {
                    item.addProperty("entry", group.getKey());
                    item.addProperty("name", function.getName());
                } else {
                    item.addProperty("address", group.getKey());
                }
            }
            JsonObject kinds = new JsonObject();
            for (Map.Entry<String, Long> kind : group.getValue().entrySet()) {
                kinds.addProperty(kind.getKey(), kind.getValue());
                total += kind.getValue();
            }
            item.add("writes", kinds);
            groups.add(item);
        }
        JsonObject answer = identity();
        answer.addProperty("total", total);
        answer.add("groups", groups);
        return answer;
    }

    private long readWrites() {
        try {
            return writesFile.isFile() ? Long.parseLong(Files.readString(writesFile.toPath()).trim()) : 0;
        } catch (Exception error) {
            System.err.println("OWNER writes: " + error);
            return 0;
        }
    }

    /** The body of a call that asks what a write would do: no lease, no transaction, `dry_run` whatever it says. */
    private JsonObject previewBody(HttpExchange exchange) throws Exception {
        JsonObject body = body(exchange);
        if (!body.has("functions")) throw new Failure(400, "a dry run takes `functions`");
        body.addProperty("dry_run", true);
        return body;
    }

    private JsonObject write(HttpExchange exchange, Change change) throws Exception {
        requireLease(exchange);
        JsonObject body = body(exchange);
        requireEntryText(exchange, body);
        journalPlaces = writePlaces(body);
        long before = program.getModificationNumber();
        int transaction = program.startTransaction(exchange.getRequestURI().getPath());
        boolean done = false;
        refusedSlot = null;
        try {
            String path = exchange.getRequestURI().getPath();
            java.util.Map<Address, String> bodies = linkedBodies(path);
            java.util.Set<Address> named = functionsNamed(body);
            JsonObject answer = change.apply(body);
            countWrite(before);
            named.addAll(functionsNamed(body));
            noteWrites(path, named, before);
            noteBodies(path, bodies);
            done = true;
            System.out.println("OWNER CHANGE " + leaseHolder + " " + exchange.getRequestURI().getPath()
                               + " " + body);
            return answer;
        } finally {
            endTransaction(transaction, done, before);
            recordRefusedSlot();
        }
    }

    /** After a refused rename is rolled back: the slot it showed keeps no name. */
    private void recordRefusedSlot() {
        Object[] slot = refusedSlot;
        refusedSlot = null;
        if (slot == null) return;
        long before = program.getModificationNumber();
        int transaction = program.startTransaction("slot the decompiler keeps no name on");
        boolean done = false;
        try {
            ExportCode.recordRefusedName(program, (Address) slot[0], (String) slot[1]);
            done = true;
        } catch (Exception error) {
            System.out.println("OWNER refused slot not recorded: " + error);
        } finally {
            endTransaction(transaction, done, before);
        }
    }

    /**
     * Several changes of one kind in one call — `{"items": [{…}, …]}` — each
     * in a transaction of its own, so one refused entry leaves the others
     * done: a function with fifteen locals is one call, and the answer says
     * which entries applied and why the others did not.
     */
    private JsonObject batch(HttpExchange exchange, Change change) throws Exception {
        requireLease(exchange);
        JsonObject body = body(exchange);
        JsonElement items = body.get("items");
        if (items == null || !items.isJsonArray()) throw new Failure(400, "items is a list of changes");
        JsonArray requests = items.getAsJsonArray();
        if (requests.size() > 200) throw new Failure(400, "items holds at most 200 changes");
        requireEntryText(exchange, body);
        JsonArray answers = new JsonArray();
        for (JsonElement element : requests) {
            if (!element.isJsonObject()) {
                JsonObject refused = new JsonObject();
                refused.addProperty("ok", false);
                refused.addProperty("error", "an item is an object");
                answers.add(refused);
                continue;
            }
            journalPlaces = writePlaces(element.getAsJsonObject());
            long before = program.getModificationNumber();
            int transaction = program.startTransaction("batch item");
            boolean done = false;
            refusedSlot = null;
            try {
                java.util.Set<Address> named = functionsNamed(element.getAsJsonObject());
                JsonObject answer = change.apply(element.getAsJsonObject()).deepCopy();
                countWrite(before);
                noteWrites(exchange.getRequestURI().getPath(), named, before);
                answer.addProperty("ok", true);
                answers.add(answer);
                done = true;
            } catch (Failure failure) {
                JsonObject refused = new JsonObject();
                refused.addProperty("ok", false);
                refused.addProperty("status", failure.status);
                refused.addProperty("error", failure.getMessage());
                answers.add(refused);
            } catch (Exception error) {
                JsonObject refused = new JsonObject();
                refused.addProperty("ok", false);
                refused.addProperty("error", error.toString());
                answers.add(refused);
            } finally {
                endTransaction(transaction, done, before);
                recordRefusedSlot();
            }
        }
        System.out.println("OWNER BATCH " + leaseHolder + " "
                           + exchange.getRequestURI().getPath() + " " + answers.size());
        JsonObject answer = identity();
        answer.add("items", answers);
        return answer;
    }

    /**
     * Each function the write named gets the module's number of writes, and a
     * linked one is edited from here on — also when what the write changed is no
     * part of the entry's description: a temporary's name, a label, an equate.
     * A function is named by any address in its body.
     */
    private void noteWrites(String path, java.util.Set<Address> named, long before) throws Exception {
        if (program.getModificationNumber() == before || !isEdit(path)) return;
        for (Address entry : named) {
            Function function = program.getFunctionManager().getFunctionAt(entry);
            if (function != null) states.wrote(function, writes());
        }
    }

    /**
     * The functions whose bodies hold the addresses a write names, by entry. Asked
     * before the write as well: a write can take the address out of its body.
     */
    private java.util.Set<Address> functionsNamed(JsonObject body) {
        java.util.Set<Address> entries = new java.util.LinkedHashSet<>();
        for (String place : writePlaces(body)) {
            try {
                Function function = program.getFunctionManager().getFunctionContaining(address(place));
                if (function != null) entries.add(function.getEntryPoint());
            } catch (Exception error) {
                // Not an address of this program: the call itself says so.
            }
        }
        return entries;
    }

    /** The calls that can change a function's body, also one they do not name. */
    private static final java.util.Set<String> BODY_WRITES = java.util.Set.of(
        "/v1/create/function", "/v1/delete/function", "/v1/merge/functions", "/v1/function/extend",
        "/v1/set/flow", "/v1/set/code-mode", "/v1/redecode", "/v1/ec/reapply", "/v1/uefi/retype", "/v1/set/data");

    /** The body of every function that links to an entry, before a call that can change one; null for any other call. */
    private java.util.Map<Address, String> linkedBodies(String path) throws Exception {
        if (!BODY_WRITES.contains(path)) return null;
        java.util.Map<Address, String> bodies = new java.util.LinkedHashMap<>();
        for (Function function : program.getFunctionManager().getFunctions(true)) {
            if (states.link(function) != null) bodies.put(function.getEntryPoint(), bodyNow(path, function));
        }
        return bodies;
    }

    /** A datum only cuts a body, which its extent shows; it is written too often to hash every body for it. */
    private static String bodyNow(String path, Function function) throws Exception {
        if (path.equals("/v1/set/data")) return function.getBody().toString();
        ghidra.feature.fid.hash.FidHashQuad hash = ExportCode.bodyHash(function);
        return hash == null ? "" : bodyKey(hash);
    }

    /**
     * F10: a linked function whose body the call changed is edited. One that
     * reads as its entry's text needs that text first: the call is refused and
     * rolled back, and the host sends it again with the text taken.
     */
    private void noteBodies(String path, java.util.Map<Address, String> before) throws Exception {
        if (before == null) return;
        java.util.LinkedHashSet<String> untaken = new java.util.LinkedHashSet<>();
        for (java.util.Map.Entry<Address, String> was : before.entrySet()) {
            Function function = program.getFunctionManager().getFunctionAt(was.getKey());
            if (function == null || bodyNow(path, function).equals(was.getValue())) continue;
            if (states.holdsText(function)) {
                states.wrote(function, writes());
                continue;
            }
            refuseOverOwnText(function, states.link(function));
            untaken.add(hex(function.getEntryPoint()));
        }
        refuseUntaken(untaken);
    }

    /** Whether a write on a linked function edits its entry: its group and its state are the module's own. */
    private static boolean isEdit(String path) {
        return !path.startsWith("/v1/library/") && !path.equals("/v1/set/group");
    }

    /** The addresses a write's body names. */
    /** What a refusal for a link whose text the program does not hold begins with: the host reads it. */
    static final String UNTAKEN_TEXT = "untaken entry text at ";

    /**
     * A function linked to a registry entry reads as the entry's text while it
     * is unchanged, though the program holds only the link: names, plate and
     * comments are Ghidra's defaults underneath. The first write would make it
     * a draft read as the program holds it, and the entry's text would vanish
     * from it (issue 41e8efe7). A write on such a function is refused, naming
     * it, before anything is changed: the host takes the entry's text into the
     * program (`take_text`) and sends the write again.
     */
    private void requireEntryText(HttpExchange exchange, JsonObject body) throws Exception {
        if (!isEdit(exchange.getRequestURI().getPath())) return;
        java.util.LinkedHashSet<String> untaken = new java.util.LinkedHashSet<>();
        for (String place : writePlaces(body)) {
            Address at;
            try {
                at = address(place);
            } catch (Exception error) {
                continue;
            }
            Function function = program.getFunctionManager().getFunctionContaining(at);
            JsonObject mark = function == null ? null : libraryMark(function);
            if (mark == null || states.holdsText(function)) continue;
            refuseOverOwnText(function, mark);
            untaken.add(hex(function.getEntryPoint()));
        }
        refuseUntaken(untaken);
    }

    /**
     * A link put over words of a review: the reader is shown the entry, and a
     * write would stand either on the entry's text or on those words. Which one
     * is the review's to say, and neither goes without it (D1).
     */
    private void refuseOverOwnText(Function function, JsonObject mark) throws Failure {
        if (!states.ownText(function)) return;
        throw new Failure(409, function.getName() + " at " + hex(function.getEntryPoint()) + " is linked to entry "
            + string(mark, "id", "") + ", and the project holds older text of a review under that link. Nothing was written. "
            + "Say first which text to write on: `ghidra_library_apply` with `address` and `take_text` drops the older text "
            + "for the entry's, `ghidra_library_candidate` offers the older text as the entry's next version");
    }

    private static void refuseUntaken(java.util.Set<String> untaken) throws Failure {
        if (untaken.isEmpty()) return;
        throw new Failure(409, UNTAKEN_TEXT + String.join(",", untaken) + ": the function reads as its registry "
            + "entry's text, which the program does not hold; a write on it would leave Ghidra's defaults. "
            + "Take the entry's text with `ghidra_library_apply` and `take_text`, then repeat the write. Nothing was changed");
    }

    private static java.util.List<String> writePlaces(JsonObject body) {
        java.util.List<String> places = new java.util.ArrayList<>();
        for (String key : new String[] {"function", "address"}) {
            if (body.has(key) && body.get(key).isJsonPrimitive()) places.add(body.get(key).getAsString());
        }
        for (String key : new String[] {"functions", "items"}) {
            if (!body.has(key) || !body.get(key).isJsonArray()) continue;
            for (JsonElement element : body.getAsJsonArray(key)) {
                if (element.isJsonPrimitive()) places.add(element.getAsString());
                else if (element.isJsonObject() && element.getAsJsonObject().has("address")) {
                    places.add(element.getAsJsonObject().get("address").getAsString());
                }
            }
        }
        return places;
    }

    /** An equate bound to a member of an enum, as it was before the enum was defined again. */
    private record BoundEquate(String enumName, String member, long value, String equateName) {}

    private java.util.List<BoundEquate> boundEquates(java.util.Map<String, DataType> previous, String c) {
        java.util.Map<Long, ghidra.program.model.data.Enum> byId = new java.util.HashMap<>();
        java.util.List<DataType> types = new java.util.ArrayList<>(previous.values());
        for (String name : declaredNames(c)) {
            DataType named = find(program.getDataTypeManager(), name);
            if (named != null && named.getDataTypeManager() == program.getDataTypeManager()) types.add(named);
        }
        for (DataType type : types) {
            DataType base = type instanceof ghidra.program.model.data.TypeDef def ? def.getBaseDataType() : type;
            if (base instanceof ghidra.program.model.data.Enum e && e.getUniversalID() != null) {
                byId.put(e.getUniversalID().getValue(), e);
            }
        }
        java.util.List<BoundEquate> bound = new java.util.ArrayList<>();
        if (byId.isEmpty()) return bound;
        java.util.Iterator<ghidra.program.model.symbol.Equate> all = program.getEquateTable().getEquates();
        while (all.hasNext()) {
            ghidra.program.model.symbol.Equate equate = all.next();
            if (!equate.isEnumBased() || !equate.isValidUUID() || equate.getEnumUUID() == null) continue;
            ghidra.program.model.data.Enum e = byId.get(equate.getEnumUUID().getValue());
            if (e == null) continue;
            String member = e.getName(equate.getValue());
            bound.add(new BoundEquate(e.getName(), member, equate.getValue(), equate.getName()));
        }
        return bound;
    }

    /**
     * Each bound equate moved to the enum of the same name as it is now: its
     * operands keep the member where the member keeps its name and value.
     * The rest are listed in `orphaned`, by operand address.
     */
    private int rebindEquates(java.util.List<BoundEquate> bound, JsonArray orphaned) {
        int kept = 0;
        ghidra.program.model.symbol.EquateTable table = program.getEquateTable();
        for (BoundEquate was : bound) {
            ghidra.program.model.symbol.Equate old = table.getEquate(was.equateName());
            if (old == null) continue;
            DataType now = find(program.getDataTypeManager(), was.enumName());
            if (now instanceof ghidra.program.model.data.TypeDef def) now = def.getBaseDataType();
            ghidra.program.model.data.Enum e = now instanceof ghidra.program.model.data.Enum found ? found : null;
            boolean same = e != null && was.member() != null && e.contains(was.member())
                && e.getValue(was.member()) == was.value();
            if (!same) {
                for (ghidra.program.model.symbol.EquateReference reference : old.getReferences()) {
                    JsonObject place = new JsonObject();
                    place.addProperty("address", hex(reference.getAddress()));
                    place.addProperty("value", "0x" + Long.toHexString(was.value()).toUpperCase());
                    if (was.member() != null) place.addProperty("member", was.member());
                    place.addProperty("enum", was.enumName());
                    orphaned.add(place);
                }
                continue;
            }
            String formatted = ghidra.program.database.symbol.EquateManager
                .formatNameForEquate(e.getUniversalID(), was.value());
            if (formatted.equals(old.getName())) { kept += old.getReferenceCount(); continue; }
            ghidra.program.model.symbol.Equate moved = table.getEquate(formatted);
            try {
                if (moved == null) moved = table.createEquate(formatted, was.value());
            } catch (Exception error) {
                continue;
            }
            for (ghidra.program.model.symbol.EquateReference reference : old.getReferences()) {
                if (reference.getDynamicHashValue() != 0) {
                    moved.addReference(reference.getDynamicHashValue(), reference.getAddress());
                } else {
                    moved.addReference(reference.getAddress(), reference.getOpIndex());
                }
                kept++;
            }
            table.removeEquate(old.getName());
        }
        return kept;
    }

    private JsonObject renameFunction(JsonObject body) throws Exception {
        Address at = address(required(body, "address"));
        Function function = program.getFunctionManager().getFunctionAt(at);
        if (function == null) {
            // A label at the address is what a caller usually meant: a rename
            // here would silently rename the function around it (see the
            // skill's `ghidra_label`). Refused, with where the name belongs.
            Symbol atAddress = program.getSymbolTable().getPrimarySymbol(at);
            if (atAddress != null && atAddress.getSymbolType() == ghidra.program.model.symbol.SymbolType.LABEL) {
                throw new Failure(409, hex(at) + " is a label, not a function's entry: name it with "
                                  + (program.getListing().getInstructionAt(at) != null
                                     ? "`ghidra_label` (/v1/rename/label)" : "`ghidra_set_data` and `name`: it is a datum"));
            }
            function = program.getFunctionManager().getFunctionContaining(at);
        }
        if (function == null) {
            throw new Failure(404, "no function at " + hex(at) + (program.getListing().getInstructionAt(at) == null
                ? ": a datum is named with `ghidra_set_data` and `name`" : ""));
        }
        // A review's word on whether the function is a stub, over the
        // exporter's rule: `stub`, `not_stub`, or `auto` for the rule.
        String stub = string(body, "stub", null);
        if (stub != null) {
            if (!stub.equals("stub") && !stub.equals("not_stub") && !stub.equals("auto")) {
                throw new Failure(400, "stub is `stub`, `not_stub` or `auto`, not " + stub);
            }
            function.removeTag("stub");
            function.removeTag("not_stub");
            if (!stub.equals("auto")) function.addTag(stub);
        }
        if (stub != null && !body.has("name")) {
            JsonObject answer = identity();
            answer.addProperty("entry", hex(function.getEntryPoint()));
            answer.addProperty("name", function.getName());
            answer.addProperty("matched", function.getEntryPoint().equals(at) ? "entry" : "containing");
            addTags(answer, function);
            return answer;
        }
        String name = required(body, "name");
        // Ghidra takes `*Name` for a name; C, the panel and a reader do not.
        if (!name.matches("[A-Za-z_][A-Za-z0-9_]*")) throw new Failure(400, name + " is not a C identifier");
        // Ghidra would make a duplicate `Foo_1`; a client gets the refusal.
        for (Symbol other : program.getSymbolTable().getGlobalSymbols(name)) {
            if (!other.getAddress().equals(function.getEntryPoint())) {
                throw new Failure(409, name + " already names " + hex(other.getAddress()));
            }
        }
        // The name it already has, with no reason given, says nothing of the
        // reason it already has: a new name's silence does, since that reason
        // was for the old name.
        boolean sameName = function.getName().equals(name);
        try {
            function.setName(name, SourceType.USER_DEFINED);
        } catch (Exception error) {
            throw new Failure(400, error.getMessage());
        }
        if (!sameName || body.has("reason")) why(function.getEntryPoint(), body);
        JsonObject answer = identity();
        answer.addProperty("entry", hex(function.getEntryPoint()));
        answer.addProperty("name", function.getName());
        // Where the address really pointed, when it was not the entry: a
        // client that meant a label sees it here without rereading the C.
        answer.addProperty("matched", function.getEntryPoint().equals(at) ? "entry" : "containing");
        if (stub != null) addTags(answer, function);
        return answer;
    }

    /**
     * The label at `address` named: a jump target the decompiler prints as
     * `LAB_<address>` is a step of the flow — an error exit, a loop's head,
     * the place a structure starts being read — and its name belongs on the
     * label, not on the function around it. A function's entry is refused
     * (that is `renameFunction`'s call), and so is an address no instruction
     * starts at: a label marks code.
     */
    private JsonObject renameLabel(JsonObject body) throws Exception {
        Address at = address(required(body, "address"));
        String name = string(body, "name", null);
        if (program.getFunctionManager().getFunctionAt(at) != null) {
            throw new Failure(409, hex(at) + " is a function's entry: rename the function with /v1/rename/function");
        }
        if (program.getListing().getInstructionAt(at) == null) {
            throw new Failure(404, "no instruction starts at " + hex(at) + ": a label marks code; a datum is named with `ghidra_set_data` and `name`");
        }
        // An empty name takes the label away — a name given to a jump target
        // by mistake leaves nothing behind, as an empty comment clears one.
        if (name != null && name.isEmpty()) {
            Symbol symbol = program.getSymbolTable().getPrimarySymbol(at);
            if (symbol == null || symbol.getSymbolType() != ghidra.program.model.symbol.SymbolType.LABEL) {
                throw new Failure(404, "no label at " + hex(at) + " to delete");
            }
            String removed = symbol.getName();
            try {
                symbol.delete();
            } catch (Exception error) {
                throw new Failure(409, error.getMessage());
            }
            JsonObject answer = identity();
            answer.addProperty("address", hex(at));
            answer.addProperty("deleted", removed);
            return answer;
        }
        if (name == null) throw new Failure(400, "give a name, or an empty one to delete the label");
        if (!name.matches("[A-Za-z_][A-Za-z0-9_]*")) throw new Failure(400, name + " is not a C identifier");
        for (Symbol other : program.getSymbolTable().getGlobalSymbols(name)) {
            if (!other.getAddress().equals(at)) {
                throw new Failure(409, name + " already names " + hex(other.getAddress()));
            }
        }
        try {
            Symbol primary = program.getSymbolTable().getPrimarySymbol(at);
            if (primary != null && !primary.isDynamic()) primary.setName(name, SourceType.USER_DEFINED);
            else program.getSymbolTable().createLabel(at, name, SourceType.USER_DEFINED);
        } catch (Exception error) {
            throw new Failure(400, error.getMessage());
        }
        why(at, body);
        JsonObject answer = identity();
        answer.addProperty("address", hex(at));
        answer.addProperty("name", name);
        return answer;
    }

    /**
     * The function's Ghidra tags, sorted.
     */
    private static void addTags(JsonObject answer, Function function) {
        JsonArray tags = new JsonArray();
        java.util.TreeSet<String> sorted = new java.util.TreeSet<>();
        for (ghidra.program.model.listing.FunctionTag held : function.getTags()) {
            if (held != null) sorted.add(held.getName());
        }
        for (String name : sorted) tags.add(name);
        answer.add("tags", tags);
    }

    /** Takes every library tag off the function: `library` and `library.<kind>`. */
    private static void removeLibraryTags(Function function) {
        java.util.List<String> held = new java.util.ArrayList<>();
        for (ghidra.program.model.listing.FunctionTag tag : function.getTags()) {
            if (tag != null && tag.getName().toLowerCase(java.util.Locale.ROOT).startsWith("library")) {
                held.add(tag.getName());
            }
        }
        for (String name : held) function.removeTag(name);
    }

    /**
     * A function at `address` where Ghidra made none: code reached only
     * through a table — a services table's slot, a PPI's member — that no
     * call names. The instructions are disassembled first when they are not
     * yet, and the constants the body builds become references, as the
     * analysis makes them for its own functions — for one already there too,
     * which is otherwise answered as it is; `name`, when given, names it as a
     * rename would.
     */
    private JsonObject createFunction(JsonObject body) throws Exception {
        Address at = address(required(body, "address"));
        Function function = program.getFunctionManager().getFunctionAt(at);
        boolean created = false;
        java.util.Map<Address, Long> bodiesBefore = null;
        if (function == null) {
            // A function made inside another function's body splits it: the
            // jump the body already had into the address becomes a call of
            // nothing, and the second body is a fragment of the first. The
            // refusal names the function that holds the address; a body that
            // really is two is put together with merge, or removed with delete,
            // and then made again.
            Function holding = program.getFunctionManager().getFunctionContaining(at);
            if (holding != null) {
                throw new Failure(409, hex(at) + " is inside " + holding.getName() + " at "
                    + hex(holding.getEntryPoint())
                    + "; a function is not made inside another — merge the two with /v1/merge/functions "
                    + "or remove the split with /v1/delete/function first");
            }
            if (program.getListing().getInstructionAt(at) == null) {
                if (program.getListing().getDefinedDataContaining(at) != null) {
                    throw new Failure(409, hex(at) + " is defined data, not code");
                }
                new ghidra.app.cmd.disassemble.DisassembleCommand(at, null, true).applyTo(program, TaskMonitor.DUMMY);
                if (program.getListing().getInstructionAt(at) == null) {
                    throw new Failure(400, "no instruction decodes at " + hex(at));
                }
            }
            bodiesBefore = bodySizes();
            ghidra.app.cmd.function.CreateFunctionCmd command = new ghidra.app.cmd.function.CreateFunctionCmd(at);
            if (!command.applyTo(program, TaskMonitor.DUMMY)) {
                throw new Failure(400, "Ghidra made no function at " + hex(at)
                    + (command.getStatusMsg() == null ? "" : ": " + command.getStatusMsg()));
            }
            function = program.getFunctionManager().getFunctionAt(at);
            created = true;
        }
        // The references the analysis's constant propagation gives the
        // functions it found itself — a register address built in two
        // instructions (`sethi a1,0xf01` then `sbi a0,[a1+0x609]`) — which a
        // function made here would otherwise lack (issue a34de635): xrefs to
        // the register find no write from it. Also for one already there, so
        // asking again gives a function made before this its references; one
        // that is there is not added twice.
        int referencesBefore = referencesFrom(function);
        new ghidra.app.plugin.core.analysis.ConstantPropagationAnalyzer()
            .analyzeLocation(program, at, function.getBody(), TaskMonitor.DUMMY);
        int referencesAdded = referencesFrom(function) - referencesBefore;
        if (referencesAdded > 0) decompiled.remove(function.getEntryPoint());
        // Another function that ends by jumping here jumps into a function
        // now: Ghidra still reads the jump as flow inside its own body and
        // decompiles this whole body into it (issue 5872c498). It is a tail
        // call, and is marked so.
        JsonArray tailCalls = created ? markTailCalls(function) : new JsonArray();
        if (body.has("name") && !body.get("name").isJsonNull()) {
            JsonObject rename = body.deepCopy();
            rename.addProperty("address", hex(at));
            renameFunction(rename);
        }
        JsonObject answer = identity();
        answer.addProperty("entry", hex(function.getEntryPoint()));
        answer.addProperty("name", function.getName());
        answer.addProperty("created", created);
        answer.addProperty("size", function.getBody().getNumAddresses());
        if (referencesAdded > 0) answer.addProperty("references_added", referencesAdded);
        if (tailCalls.size() > 0) answer.add("tail_calls", tailCalls);
        if (bodiesBefore != null) {
            // A neighbour whose body the new function took bytes from, or
            // that lost its body to the tail-call marks, is said by name.
            JsonArray shrunk = new JsonArray();
            for (java.util.Map.Entry<Address, Long> was : bodiesBefore.entrySet()) {
                Function other = program.getFunctionManager().getFunctionAt(was.getKey());
                long now = other == null ? 0 : other.getBody().getNumAddresses();
                if (now >= was.getValue() || was.getKey().equals(at)) continue;
                JsonObject item = new JsonObject();
                item.addProperty("entry", hex(was.getKey()));
                item.addProperty("name", other == null ? null : other.getName());
                item.addProperty("size_before", was.getValue());
                item.addProperty("size", now);
                if (other == null) item.addProperty("removed", true);
                shrunk.add(item);
            }
            if (shrunk.size() > 0) answer.add("bodies_shrunk", shrunk);
        }
        return answer;
    }

    /** How many references the instructions of `function`'s body make. */
    private int referencesFrom(Function function) {
        int count = 0;
        var references = program.getReferenceManager();
        for (Address source : references.getReferenceSourceIterator(function.getBody(), true)) {
            count += references.getReferencesFrom(source).length;
        }
        return count;
    }

    /**
     * The unconditional jumps between `function` and another function's entry
     * marked as calls that return (`CALL_RETURN`): tail calls. Both ways —
     * another body's jump to this entry, and this body's jump to another
     * entry — since either function can be the one made second. Answers each
     * jump, the function it is in and where it goes.
     */
    private JsonArray markTailCalls(Function function) throws Exception {
        JsonArray marked = new JsonArray();
        Address entry = function.getEntryPoint();
        for (ghidra.program.model.symbol.Reference reference : program.getReferenceManager().getReferencesTo(entry)) {
            if (!reference.getReferenceType().isJump() || reference.getReferenceType().isConditional()) continue;
            Address from = reference.getFromAddress();
            Function holding = program.getFunctionManager().getFunctionContaining(from);
            if (holding == null || holding.equals(function)) continue;
            markTailCall(from, holding, entry, marked);
        }
        for (ghidra.program.model.listing.Instruction instruction : program.getListing().getInstructions(function.getBody(), true)) {
            ghidra.program.model.symbol.FlowType flow = instruction.getFlowType();
            if (!flow.isJump() || flow.isConditional()) continue;
            for (Address target : instruction.getFlows()) {
                Function called = program.getFunctionManager().getFunctionAt(target);
                if (called == null || called.equals(function)) continue;
                markTailCall(instruction.getAddress(), function, target, marked);
            }
        }
        return marked;
    }

    private void markTailCall(Address from, Function holding, Address target, JsonArray marked) {
        ghidra.program.model.listing.Instruction jump = program.getListing().getInstructionAt(from);
        if (jump == null || jump.getFlowOverride() != ghidra.program.model.listing.FlowOverride.NONE) return;
        jump.setFlowOverride(ghidra.program.model.listing.FlowOverride.CALL_RETURN);
        decompiled.remove(holding.getEntryPoint());
        JsonObject item = new JsonObject();
        item.addProperty("address", hex(from));
        item.addProperty("function", holding.getName());
        item.addProperty("entry", hex(holding.getEntryPoint()));
        item.addProperty("to", hex(target));
        marked.add(item);
    }

    /**
     * How a jump's flow is read: `call_return` makes a jump a tail call — a
     * call of its target that returns for the function — and `none` gives the
     * instruction back its own flow. A jump into another function's entry
     * that Ghidra reads as flow inside the body decompiles that body into the
     * jumping function's C; this is the correction (issue 5872c498).
     */
    private JsonObject setFlow(JsonObject body) throws Exception {
        Address at = address(required(body, "address"));
        ghidra.program.model.listing.Instruction instruction = program.getListing().getInstructionAt(at);
        if (instruction == null) throw new Failure(404, "no instruction at " + hex(at));
        String asked = required(body, "override").trim().toLowerCase(java.util.Locale.ROOT);
        ghidra.program.model.listing.FlowOverride override = switch (asked) {
            case "call_return" -> ghidra.program.model.listing.FlowOverride.CALL_RETURN;
            case "none" -> ghidra.program.model.listing.FlowOverride.NONE;
            default -> throw new Failure(400, "override is call_return or none, not " + asked);
        };
        ghidra.program.model.symbol.FlowType own = instruction.getPrototype().getFlowType(instruction.getInstructionContext());
        if (override != ghidra.program.model.listing.FlowOverride.NONE && !(own.isJump() && !own.isConditional())) {
            throw new Failure(400, hex(at) + " is " + instruction + ", not an unconditional jump");
        }
        instruction.setFlowOverride(override);
        Function holding = program.getFunctionManager().getFunctionContaining(at);
        if (holding != null) decompiled.remove(holding.getEntryPoint());
        JsonObject answer = identity();
        answer.addProperty("address", hex(at));
        answer.addProperty("instruction", instruction.toString());
        answer.addProperty("override", override == ghidra.program.model.listing.FlowOverride.NONE ? "none" : "call_return");
        if (holding != null) {
            answer.addProperty("function", holding.getName());
            answer.addProperty("entry", hex(holding.getEntryPoint()));
        }
        return answer;
    }

    /**
     * A function removed: the bytes it covered are not this module's code any
     * more. `create/function` refuses to make one inside another function's
     * body, because that split it; removing a split — or a body that was never
     * a function — is this. The instructions stay disassembled.
     */
    private JsonObject deleteFunction(JsonObject body) throws Exception {
        Address at = address(required(body, "address"));
        Function function = program.getFunctionManager().getFunctionContaining(at);
        if (function == null) throw new Failure(404, "no function holds " + hex(at));
        Address entry = function.getEntryPoint();
        String name = function.getName();
        long size = function.getBody().getNumAddresses();
        java.util.Map<Address, String> thunks = thunksOf(function);
        program.getFunctionManager().removeFunction(entry);
        states.deleted(entry);
        decompiled.remove(entry);
        JsonObject answer = identity();
        answer.addProperty("entry", hex(entry));
        answer.addProperty("name", name);
        answer.addProperty("size", size);
        answer.addProperty("deleted", true);
        JsonArray thunksGone = thunksGone(thunks);
        if (thunksGone.size() > 0) answer.add("thunks_removed", thunksGone);
        answer.addProperty("matched", at.equals(entry) ? "entry" : "containing");
        return answer;
    }

    /**
     * The function's local variables let go and the function decompiled
     * again: the candidate for a function the decompiler refuses — two symbols
     * assigned to one variable — where the names it kept, its own and the
     * review's, stand in the way. The review's names go with them; the answer
     * lists what was cleared, each with its storage, first use and type so that
     * it can be given back, and whether the C now decompiles at all. `names`
     * lets only those go.
     */
    private JsonObject clearLocals(JsonObject body) throws Exception {
        Function function = functionAt(required(body, "address"));
        refuseThunkVariables(function, "reset");
        java.util.Set<String> only = null;
        if (body.has("names")) {
            only = new java.util.LinkedHashSet<>();
            for (JsonElement name : body.getAsJsonArray("names")) only.add(name.getAsString());
            java.util.Set<String> held = new java.util.HashSet<>();
            for (ghidra.program.model.listing.Variable local : function.getLocalVariables()) held.add(local.getName());
            for (String name : only) {
                if (!held.contains(name)) throw new Failure(404, function.getName() + " keeps no local " + name + "; nothing was changed");
            }
        }
        java.util.List<String> cleared = new java.util.ArrayList<>();
        JsonArray clearedLocals = new JsonArray();
        for (ghidra.program.model.listing.Variable local : function.getLocalVariables()) {
            if (only != null && !only.contains(local.getName())) continue;
            cleared.add(local.getName());
            JsonObject item = new JsonObject();
            item.addProperty("name", local.getName());
            item.addProperty("storage", local.getVariableStorage().toString());
            item.addProperty("first_use", firstUseOf(function, local));
            item.addProperty("type", local.getDataType().getDisplayName());
            clearedLocals.add(item);
            function.removeVariable(local);
        }
        decompiled.remove(function.getEntryPoint());
        boolean decompiles = true;
        String error = null;
        try {
            DecompileResults results = decompile(function);
            decompiles = results != null && results.decompileCompleted() && results.getHighFunction() != null;
            if (!decompiles && results != null && results.getErrorMessage() != null) {
                error = results.getErrorMessage();
            }
        } catch (Exception failure) {
            decompiles = false;
            error = failure.getMessage();
        }
        JsonObject answer = identity();
        answer.addProperty("entry", hex(function.getEntryPoint()));
        answer.addProperty("name", function.getName());
        answer.addProperty("cleared", cleared.size());
        JsonArray names = new JsonArray();
        for (String name : cleared) names.add(name);
        answer.add("names", names);
        answer.add("locals", clearedLocals);
        answer.addProperty("decompiles", decompiles);
        if (error != null) answer.addProperty("error", error);
        if (!decompiles) answer.add("suspects", decompileSuspects(function));
        return answer;
    }

    /**
     * Two functions made one: the first's body takes the second's, and the
     * second is removed. A body a conditional jump split off the function it
     * belongs to is put back this way — the way back from a split that an
     * `analyzeHeadless` run made before `create/function` refused them.
     */
    private JsonObject mergeFunctions(JsonObject body) throws Exception {
        Function into = functionAt(required(body, "into"));
        Function from = functionAt(required(body, "from"));
        if (into.getEntryPoint().equals(from.getEntryPoint())) {
            throw new Failure(400, "a function cannot be merged into itself");
        }
        // A thunk stands for its target and goes with it: removing the target
        // would remove the function asked to take its body.
        if (into.isThunk() && from.equals(into.getThunkedFunction(false))) {
            throw new Failure(409, into.getName() + " at " + hex(into.getEntryPoint()) + " is a thunk of "
                + from.getName() + " at " + hex(from.getEntryPoint()) + ": Ghidra removes a thunk with its target, "
                + "so the target's body cannot move into it. The thunk's C is the target's already: name and "
                + "sign the target. A jump the stub ends in that is meant as a call is ghidra_flow_override's. "
                + "Nothing was changed");
        }
        if (into.getBody().contains(from.getEntryPoint())
            || into.getBody().intersects(from.getBody())) {
            throw new Failure(409, from.getName() + " at " + hex(from.getEntryPoint())
                + " is already part of " + into.getName() + " at " + hex(into.getEntryPoint()));
        }
        ghidra.program.model.address.AddressSet merged =
            new ghidra.program.model.address.AddressSet(into.getBody());
        merged.add(from.getBody());
        // `from` goes first: while it stands, its own body is an overlap. A
        // refusal after this rolls the removal back with the transaction.
        Address gone = from.getEntryPoint();
        String goneName = from.getName();
        Address kept = into.getEntryPoint();
        String keptName = into.getName();
        java.util.Map<Address, String> thunks = thunksOf(from);
        program.getFunctionManager().removeFunction(gone);
        states.deleted(gone);
        // Removing a function can drop the object held for its neighbour: read
        // again, a stale one answers "Object has been deleted" to setBody.
        into = program.getFunctionManager().getFunctionAt(kept);
        if (into == null) throw new Failure(409, keptName + " at " + hex(kept) + " went with " + goneName + "; nothing was changed");
        java.util.Iterator<Function> overlapping = program.getFunctionManager().getFunctionsOverlapping(merged);
        while (overlapping.hasNext()) {
            Function other = overlapping.next();
            if (!other.getEntryPoint().equals(into.getEntryPoint())) {
                throw new Failure(409, "the bodies of " + into.getName() + " and " + goneName
                    + " cannot be merged: " + other.getName() + " at " + hex(other.getEntryPoint())
                    + " holds part of them");
            }
        }
        try {
            into.setBody(merged);
        } catch (Exception error) {
            throw new Failure(409, "the bodies cannot be merged: " + error.getMessage());
        }
        decompiled.remove(into.getEntryPoint());
        decompiled.remove(gone);
        JsonObject answer = identity();
        answer.addProperty("entry", hex(into.getEntryPoint()));
        answer.addProperty("name", into.getName());
        answer.addProperty("size", into.getBody().getNumAddresses());
        answer.addProperty("merged", hex(gone));
        JsonArray thunksGone = thunksGone(thunks);
        if (thunksGone.size() > 0) answer.add("thunks_removed", thunksGone);
        return answer;
    }

    /**
     * A body the analysis ended early, at an instruction it took for the end
     * of the flow (INT1 in a simulator backdoor), runs on to `end`: the
     * instruction is told it falls through and the bytes join the body. Only
     * decoded instructions no function holds may join.
     */
    private JsonObject extendFunction(JsonObject body) throws Exception {
        Function function = functionAt(required(body, "function"));
        Address end = address(required(body, "end"));
        Address start = function.getBody().getMaxAddress().next();
        if (start == null || end.compareTo(start) <= 0) {
            throw new Failure(400, hex(end) + " is not past the end of " + function.getName());
        }
        AddressSet range = new AddressSet(start, end.subtract(1));
        java.util.Iterator<Function> overlapping = program.getFunctionManager().getFunctionsOverlapping(range);
        if (overlapping.hasNext()) {
            Function other = overlapping.next();
            throw new Failure(409, other.getName() + " at " + hex(other.getEntryPoint()) + " holds part of the range");
        }
        Address cursor = start;
        while (cursor.compareTo(end) < 0) {
            Instruction instruction = program.getListing().getInstructionAt(cursor);
            if (instruction == null) {
                throw new Failure(409, "no instruction starts at " + hex(cursor) + ": decode it with ghidra_redecode first");
            }
            cursor = instruction.getMaxAddress().next();
        }
        if (cursor.compareTo(end) != 0) throw new Failure(409, "an instruction runs past " + hex(end));
        Instruction last = program.getListing().getInstructionContaining(function.getBody().getMaxAddress());
        if (last == null) throw new Failure(409, function.getName() + " does not end in an instruction");
        if (last.getFallThrough() == null) last.setFallThrough(start);
        AddressSet grown = new AddressSet(function.getBody());
        grown.add(range);
        function.setBody(grown);
        decompiled.remove(function.getEntryPoint());
        JsonObject answer = identity();
        answer.addProperty("entry", hex(function.getEntryPoint()));
        answer.addProperty("size", function.getBody().getNumAddresses());
        answer.addProperty("falls_through", hex(last.getMinAddress()));
        return answer;
    }

    /**
     * The code in [start, end) read as 16-bit or as 32-bit x86. A 32-bit
     * program decodes the reset vector's real-mode code as 32-bit, which
     * reads it wrongly: the operand and address size live in the x86
     * context (`opsize`, `addrsize`), not in the bytes. The instructions in
     * the range are cleared, the context set, the range disassembled again
     * from `start` without leaving it, and every function that lost or
     * gained instructions has its body fixed. The segment model is left as
     * it is: an address is still an offset, not segment × 16 + offset.
     */
    /** The mode an instruction was decoded in: 16, 32 or 64; 0 where the language has no such context. */
    private int codeBits(Instruction instruction) {
        ghidra.program.model.listing.ProgramContext context = program.getProgramContext();
        ghidra.program.model.lang.Register longMode = context.getRegister("longMode");
        if (longMode != null) {
            java.math.BigInteger mode = instruction.getValue(longMode, false);
            if (mode != null && mode.signum() != 0) return 64;
        }
        ghidra.program.model.lang.Register addrsize = context.getRegister("addrsize");
        if (addrsize == null) return 0;
        java.math.BigInteger size = instruction.getValue(addrsize, false);
        if (size == null) return 0;
        return size.signum() == 0 ? 16 : 32;
    }

    private JsonObject setCodeMode(JsonObject body) throws Exception {
        Address start = address(required(body, "start"));
        Address end = address(required(body, "end"));
        int bits = integer(body, "bits", 0);
        // An X64 program decodes in long mode: 16- and 32-bit code there (an
        // AP's startup, an S3 resume) leaves it, and 64 goes back to it.
        ghidra.program.model.lang.Register longMode = program.getProgramContext().getRegister("longMode");
        if (bits != 16 && bits != 32 && !(bits == 64 && longMode != null)) {
            throw new Failure(400, longMode != null ? "bits is 16, 32 or 64" : "bits is 16 or 32");
        }
        if (end.compareTo(start) <= 0) throw new Failure(400, "end is past start: the range is [start, end)");
        Address last = end.subtract(1);
        if (!program.getMemory().contains(start, last)) {
            throw new Failure(400, hex(start) + ".." + hex(end) + " is not all in the program's memory");
        }
        ghidra.program.model.lang.Register addrsize = program.getProgramContext().getRegister("addrsize");
        ghidra.program.model.lang.Register opsize = program.getProgramContext().getRegister("opsize");
        if (addrsize == null || opsize == null) {
            throw new Failure(400, program.getLanguageID() + " has no x86 operand-size context");
        }
        ghidra.program.model.address.AddressSet range = new ghidra.program.model.address.AddressSet(start, last);

        // Instructions that reach into the range from before it go too:
        // their bytes are the range's.
        java.util.Set<Address> touched = new java.util.TreeSet<>();
        Instruction before = program.getListing().getInstructionContaining(start);
        Address clearFrom = before != null ? before.getMinAddress() : start;
        Instruction after = program.getListing().getInstructionContaining(last);
        Address clearTo = after != null ? after.getMaxAddress() : last;
        for (Instruction instruction : program.getListing().getInstructions(
                 new ghidra.program.model.address.AddressSet(clearFrom, clearTo), true)) {
            Function owner = program.getFunctionManager().getFunctionContaining(instruction.getMinAddress());
            if (owner != null) touched.add(owner.getEntryPoint());
        }
        if (program.getListing().getDefinedDataContaining(start) != null
            || program.getListing().getDefinedData(range, true).hasNext()) {
            throw new Failure(409, "defined data lies in " + hex(start) + ".." + hex(end) + ": clear it first");
        }
        java.util.List<KeptMarks> kept = keepMarks(new ghidra.program.model.address.AddressSet(clearFrom, clearTo));
        program.getListing().clearCodeUnits(clearFrom, clearTo, false);

        // Long mode's default operand size is 32 bits (REX.W makes 64), its
        // addresses 64.
        program.getProgramContext().setValue(addrsize, start, last,
            java.math.BigInteger.valueOf(bits == 16 ? 0 : bits == 32 ? 1 : 2));
        program.getProgramContext().setValue(opsize, start, last, java.math.BigInteger.valueOf(bits == 16 ? 0 : 1));
        if (longMode != null) {
            program.getProgramContext().setValue(longMode, start, last, java.math.BigInteger.valueOf(bits == 64 ? 1 : 0));
        }

        ghidra.app.cmd.disassemble.DisassembleCommand disassemble =
            new ghidra.app.cmd.disassemble.DisassembleCommand(new ghidra.program.model.address.AddressSet(start), range, true);
        disassemble.applyTo(program, TaskMonitor.DUMMY);
        // What the range lost before `start` and after its last instruction
        // is decoded again in the mode that was there.
        if (clearFrom.compareTo(start) < 0) {
            new ghidra.app.cmd.disassemble.DisassembleCommand(clearFrom, null, true).applyTo(program, TaskMonitor.DUMMY);
        }
        // The bytes an instruction past the range held are decoded again too,
        // in the mode that is there, as `redecode` does.
        if (clearTo.compareTo(last) > 0 && program.getListing().getInstructionContaining(end) == null) {
            new ghidra.app.cmd.disassemble.DisassembleCommand(end, null, true).applyTo(program, TaskMonitor.DUMMY);
        }
        JsonArray marksLost = restoreMarks(kept);

        Function atStart = program.getFunctionManager().getFunctionAt(start);
        if (atStart != null) touched.add(start);
        JsonArray functions = new JsonArray();
        for (Address entry : touched) {
            Function function = program.getFunctionManager().getFunctionAt(entry);
            if (function == null) continue;
            ghidra.app.cmd.function.CreateFunctionCmd.fixupFunctionBody(program, function, TaskMonitor.DUMMY);
            functions.add(hex(entry));
        }
        int decoded = 0;
        for (Instruction instruction : program.getListing().getInstructions(range, true)) decoded++;
        if (decoded == 0) throw new Failure(400, "no instruction decodes at " + hex(start) + " as " + bits + "-bit code");
        changeReason(Harvest.CODE_REASON, start, body);

        JsonObject answer = identity();
        answer.addProperty("start", hex(start));
        answer.addProperty("end", hex(end));
        answer.addProperty("bits", bits);
        answer.addProperty("instructions", decoded);
        answer.add("functions", functions);
        if (marksLost.size() > 0) answer.add("marks_lost", marksLost);
        return answer;
    }

    /**
     * A name for a constant an instruction holds — an I/O port, a register
     * index, a magic value — as a Ghidra equate on that operand, which the
     * listing and the decompiler show instead of the number. `value` picks
     * the operand when `operand` is not given. An empty `name` removes the
     * equate there. A name already standing for another value is refused:
     * one name, one value.
     *
     * With `enum`, the name is a member of that enum — made in the program,
     * or brought from the shared review archive, when the program has none —
     * and `comment` is the member's: what the name stands for and where it
     * comes from, which the artifact carries to the reader. A member another
     * review commented keeps that comment unless a new one is given. Without
     * `enum`, a name the program's enums already hold is that member.
     */
    private JsonObject setEquate(JsonObject body) throws Exception {
        if (body.has("functions")) return setEquateInFunctions(body);
        if (body.has("items")) return setEquateItems(body);
        JsonObject answer = applyEquate(body);
        String name = string(body, "name", "");
        if (name.isEmpty()) return answer;
        Address at = address(required(body, "address"));
        noteWhetherCPrintsIt(answer, java.util.List.of(at), name);
        carryNarrowedToC(body, answer, at, name);
        return answer;
    }

    /**
     * A member narrower than its operand (0x80 for `movi a1,-0x80`) is the
     * byte the C stores a line later, where the operand's equate does not
     * reach: the same name goes on that constant of the C too. For one call
     * and for each item of a list alike (issue f509c69c).
     */
    private void carryNarrowedToC(JsonObject body, JsonObject answer, Address at, String name) throws Exception {
        if (!answer.has("in_c")) noteWhetherCPrintsIt(answer, java.util.List.of(at), name);
        if (answer.has("in_c") && !answer.get("in_c").getAsBoolean() && answer.has("narrowed_from")) {
            long member = Long.parseUnsignedLong(answer.get("value").getAsString().substring(2), 16);
            CConstant constant = null;
            try {
                constant = cConstant(at, member);
            } catch (Failure ambiguous) {
                answer.addProperty("hint", answer.get("hint").getAsString() + "; " + ambiguous.getMessage());
            }
            if (constant != null) {
                JsonObject onC = applyEquateOnC(body, at, constant, member, name, string(body, "enum", null),
                                                string(body, "comment", null), string(body, "enum_comment", null));
                answer.addProperty("c_address", onC.get("address").getAsString());
                answer.remove("in_c");
                answer.remove("hint");
                noteWhetherCPrintsIt(answer, java.util.List.of(at), name);
            }
        }
    }

    /**
     * Several operands in one call, and one transaction: each item is what a
     * single call takes, and what the call itself gives is the default of each.
     */
    private JsonObject setEquateItems(JsonObject body) throws Exception {
        JsonArray answers = new JsonArray();
        java.util.Map<String, java.util.List<Address>> places = new java.util.LinkedHashMap<>();
        for (JsonElement element : body.getAsJsonArray("items")) {
            JsonObject one = body.deepCopy();
            one.remove("items");
            for (Map.Entry<String, JsonElement> field : element.getAsJsonObject().entrySet()) one.add(field.getKey(), field.getValue());
            JsonObject answer = applyEquate(one);
            answer.addProperty("address", required(one, "address"));
            String name = string(one, "name", "");
            if (!name.isEmpty() && answer.has("narrowed_from")) {
                carryNarrowedToC(one, answer, address(required(one, "address")), name);
            }
            if (!name.isEmpty()) places.computeIfAbsent(name, key -> new java.util.ArrayList<>()).add(address(required(one, "address")));
            answers.add(answer);
        }
        JsonObject answer = identity();
        answer.add("items", answers);
        JsonArray notInC = new JsonArray();
        for (Map.Entry<String, java.util.List<Address>> place : places.entrySet()) {
            JsonObject check = new JsonObject();
            noteWhetherCPrintsIt(check, place.getValue(), place.getKey());
            if (check.has("in_c") && !check.get("in_c").getAsBoolean()) notInC.add(place.getKey());
        }
        answer.add("not_in_c", notInC);
        return answer;
    }

    /**
     * An equate stands on the instruction; the C prints it only where the
     * decompiler keeps that constant, and may print something else: an enum
     * member the operand's type already chose. `in_c` says which of the two
     * happened, so that an answer of ok is not taken for the C reading so.
     */
    private void noteWhetherCPrintsIt(JsonObject answer, java.util.List<Address> places, String name) {
        java.util.regex.Pattern word = java.util.regex.Pattern.compile("\\b" + java.util.regex.Pattern.quote(name) + "\\b");
        java.util.Set<Function> functions = new java.util.LinkedHashSet<>();
        for (Address place : places) {
            Function function = program.getFunctionManager().getFunctionContaining(place);
            if (function != null) functions.add(function);
        }
        if (functions.isEmpty()) return;
        for (Function function : functions) {
            decompiled.remove(function.getEntryPoint());
            DecompileResults results = decompile(function);
            if (results == null || results.getDecompiledFunction() == null
                    || !word.matcher(results.getDecompiledFunction().getC()).find()) {
                answer.addProperty("in_c", false);
                answer.addProperty("hint", "the equate stands on the instruction, but the C of " + function.getName()
                    + " does not print " + name + ": the decompiler folded that constant into another expression,"
                    + " printed it as a member of the type it inferred there, or keeps it at another width than"
                    + " the equate's value; read the C and name the constant it prints (ghidra_equate with `value`)");
                return;
            }
        }
        answer.addProperty("in_c", true);
    }

    /**
     * Whether `scalar` is the scale of an index register in a memory operand
     * (`RDI*0x1`), which the operand's objects list beside its displacement.
     */
    static boolean isScale(Instruction instruction, int operand, ghidra.program.model.scalar.Scalar scalar) {
        return ExportCode.isScale(instruction, operand, scalar);
    }

    private JsonObject applyEquate(JsonObject body) throws Exception {
        Address at = address(required(body, "address"));
        Instruction instruction = program.getListing().getInstructionAt(at);
        if (instruction == null) throw new Failure(404, "no instruction at " + hex(at));
        String name = string(body, "name", "");
        if (!name.isEmpty() && !name.matches("[A-Za-z_][A-Za-z0-9_]*")) {
            throw new Failure(400, name + " is not a C identifier");
        }
        String enumName = string(body, "enum", null);
        if (enumName != null && !enumName.matches("[A-Za-z_][A-Za-z0-9_]*")) {
            throw new Failure(400, enumName + " is not a C identifier");
        }
        String comment = string(body, "comment", null);
        String enumComment = string(body, "enum_comment", null);
        String valueText = string(body, "value", null);
        Long value = null;
        if (valueText != null) {
            value = immediateValue(valueText);
        }
        int operand = integer(body, "operand", -1);

        // The operand and its scalar: the one asked for, or the one holding the value.
        // Unless an operand is named, only an immediate: the same number as a
        // displacement in `[reg+1]` is another thing, and is named by `operand`.
        ghidra.program.model.scalar.Scalar scalar = null;
        boolean inDisplacement = false;
        for (int index = 0; index < instruction.getNumOperands() && scalar == null; index++) {
            if (operand >= 0 && index != operand) continue;
            if (operand < 0 && !isImmediate(instruction, index) && !immediateTakenForAddress(instruction, index)) {
                for (Object object : instruction.getOpObjects(index)) {
                    if (object instanceof ghidra.program.model.scalar.Scalar candidate && (value == null
                        || holds(candidate, value))) {
                        inDisplacement = true;
                    }
                }
                continue;
            }
            boolean scaleSkipped = false;
            for (Object object : instruction.getOpObjects(index)) {
                if (!(object instanceof ghidra.program.model.scalar.Scalar candidate)) continue;
                // `[RAX + RDI*0x1 + 0x121c]` holds the index's scale and the
                // displacement: a name asked for with no value is the
                // displacement's, never the scale's (issue b2de98c2). The
                // scale comes first; a displacement equal to it stays.
                if (value == null && !scaleSkipped && isScale(instruction, index, candidate)) {
                    scaleSkipped = true;
                    continue;
                }
                if (value == null || holds(candidate, value)) {
                    scalar = candidate;
                    operand = index;
                    break;
                }
            }
        }
        // A constant the decompiler made of several operands — two 32-bit
        // compares merged into one 64-bit one — is held by no operand: it is
        // named on the C's constant itself, by the decompiler's hash of it, as
        // Ghidra's own Set Equate does in the decompiler window.
        CConstant constant = null;
        if (scalar == null && !inDisplacement && value != null && operand < 0) {
            constant = cConstant(at, value);
            // NDS32 (and any sethi/ori, lui/ori ISA) builds a 32-bit value in
            // several instructions, and the analysis' DATA reference on the
            // register that ends the chain makes the C print it as
            // `symbol + n` — no constant of the value is left to name. The
            // reference goes (as a named value drops it anyway) and the C is
            // read again; a refusal below rolls it back (issue a79c591d).
            if (constant == null) {
                Function holder = program.getFunctionManager().getFunctionContaining(at);
                if (dropCarriedAddress(holder, value) > 0) {
                    decompiled.remove(holder.getEntryPoint());
                    constant = cConstant(at, value);
                }
            }
            // The decompiler's constant-pointer rule turns a value that falls
            // inside a named datum into `symbol + n` (`_dlmb = TaskEventPending
            // + 1` for the DLMB value 0x80001 written by `mtsr`): no constant
            // is left in that C to hash. The same function decompiled without
            // pointer inference still holds the constant; its hash is the
            // constant's place, and the equate on it keeps it a value in the
            // ordinary C (equates-1.patch) (issue a79c591d).
            if (constant == null) constant = cConstantNoPointers(at, value);
        }
        if (constant != null) return applyEquateOnC(body, at, constant, value, name, enumName, comment, enumComment);
        if (scalar == null && inDisplacement) {
            throw new Failure(409, "`" + instruction + "` at " + hex(at) + " holds "
                              + (value == null ? "a constant" : valueText)
                              + " only inside a memory operand, not as an immediate: give `operand` (and `value`, "
                              + "where the operand holds a scale too) if that is meant");
        }
        if (scalar == null) {
            String asAddress = value == null ? null : cAddressOf(at, value);
            throw new Failure(409, "no operand of `" + instruction + "` at " + hex(at) + " holds "
                              + (value == null ? "a constant" : valueText)
                              + (value == null ? "" : asAddress != null
                                 ? ", and the C holds it only as an address (" + asAddress + "): no constant of "
                                   + valueText + " is left to name; nothing was changed"
                                 : ", and the decompiled C holds no constant " + valueText + " either")
                              + equatesHeldAt(program.getEquateTable(), at));
        }
        long held = scalar.getUnsignedValue();
        long signed = scalar.getSignedValue();
        // `movi a0,-0x80` whose register a byte store (`sbi`) writes out is
        // the byte 0x80 the C prints, whatever the enum's width or members:
        // a new or empty four-byte enum would otherwise take 0xFFFFFF80.
        long stored = held, storedSigned = signed;
        int storeWidth = signed < 0 ? storeWidth(instruction) : 0;
        if (storeWidth > 0 && signed >= -(1L << (storeWidth * 8 - 1))) {
            stored = held & ((1L << (storeWidth * 8)) - 1);
            storedSigned = stored;
        }

        ghidra.program.model.symbol.EquateTable table = program.getEquateTable();
        JsonObject answer = identity();
        answer.addProperty("address", hex(at));
        answer.addProperty("operand", operand);
        answer.addProperty("value", "0x" + Long.toHexString(held).toUpperCase());
        if (name.isEmpty()) {
            // Said only when there was one: a removal that finds none must
            // not read as one that took something away.
            boolean present = !table.getEquates(at, operand).isEmpty();
            dropEquates(table, at, operand);
            answer.addProperty("removed", present);
            if (!present) {
                answer.addProperty("note", "no equate on operand " + operand + " at " + hex(at) + ": nothing removed"
                    + equatesHeldAt(table, at));
            }
            return answer;
        }

        // A name the program's enums already hold is that member.
        ghidra.program.model.data.Enum owner = null;
        if (enumName != null) {
            owner = enumFor(enumName, held);
        } else {
            for (DataType type : allTypes()) {
                if (type instanceof ghidra.program.model.data.Enum values && values.contains(name)) {
                    owner = values;
                    break;
                }
            }
        }
        ghidra.program.model.symbol.Equate equate;
        if (owner != null) {
            // A plain equate of this name moves to the member below — only
            // when it stands for the same value, or its other operands would
            // read as a value they do not hold.
            ghidra.program.model.symbol.Equate same = table.getEquate(name);
            if (same != null && same.getValue() != held && same.getValue() != signed && same.getValue() != stored) {
                throw new Failure(409, name + " already stands for 0x" + Long.toHexString(same.getValue()).toUpperCase()
                    + " on " + same.getReferenceCount() + " operand(s), not 0x" + Long.toHexString(held).toUpperCase()
                    + "; nothing was changed");
            }
            long member = member(owner, name, stored, storedSigned, comment);
            if (enumComment != null) owner.setDescription(enumComment.isBlank() ? null : enumComment);
            Harvest.recordType(program, owner.getName(), ExportCode.typeC(owner));
            String formatted = ghidra.program.database.symbol.EquateManager
                .formatNameForEquate(owner.getUniversalID(), member);
            dropEquates(table, at, operand);
            equate = table.getEquate(formatted);
            if (equate == null) equate = table.createEquate(formatted, member);
            // The same name given before without its enum moves to the member.
            ghidra.program.model.symbol.Equate plain = table.getEquate(name);
            if (plain != null) {
                for (ghidra.program.model.symbol.EquateReference reference : plain.getReferences()) {
                    if (reference.getDynamicHashValue() != 0) {
                        equate.addReference(reference.getDynamicHashValue(), reference.getAddress());
                    } else {
                        equate.addReference(reference.getAddress(), reference.getOpIndex());
                    }
                }
                table.removeEquate(name);
            }
            answer.addProperty("enum", owner.getName());
            answer.addProperty("value", "0x" + Long.toHexString(equate.getValue()).toUpperCase());
            if (equate.getValue() != held && equate.getValue() != signed) {
                answer.addProperty("narrowed_from", "0x" + Long.toHexString(held).toUpperCase());
            }
            String kept = owner.getComment(name);
            if (kept != null && !kept.isEmpty()) answer.addProperty("comment", kept);
        } else {
            if (comment != null) throw new Failure(400, "a comment is a member's: name the enum");
            equate = table.getEquate(name);
            if (equate != null && equate.getValue() != held && equate.getValue() != signed) {
                throw new Failure(409, name + " already stands for 0x" + Long.toHexString(equate.getValue()).toUpperCase());
            }
            dropEquates(table, at, operand);
            if (equate == null) equate = table.createEquate(name, held);
        }
        int dropped = dropFalseAddress(instruction, operand);
        if (dropped > 0) {
            dropped += dropCarriedAddress(program.getFunctionManager().getFunctionContaining(at),
                                          instruction.getScalar(operand).getUnsignedValue());
            answer.addProperty("address_references_dropped", dropped);
        }
        equate.addReference(at, operand);
        answer.addProperty("name", equate.getDisplayName());
        answer.addProperty("references", equate.getReferenceCount());
        return answer;
    }

    /**
     * Whether an operand holds `value`: as it is, signed, or — for a value
     * given in 32 bits — sign-extended to 64, as X64 encodes `CMP RAX,
     * 0xFFFFFFFE` and `MOV RCX,-2`.
     */
    static boolean holds(ghidra.program.model.scalar.Scalar scalar, long value) {
        if (scalar.getUnsignedValue() == value || scalar.getSignedValue() == value) return true;
        return Long.compareUnsigned(value, 0xFFFFFFFFL) <= 0 && scalar.bitLength() > 32
            && scalar.getSignedValue() == (long) (int) value;
    }

    /** A constant of the decompiled C, where Ghidra's equate table finds it: by hash. */
    private record CConstant(Address at, long hash) {}

    /**
     * The constant `value` in the C of the function holding `at`: the one the
     * p-code at `at` uses, else the function's only one. None when the C
     * holds no such constant; several where `at` does not single one out are
     * refused, naming where each is.
     */
    private CConstant cConstant(Address at, long value) throws Exception {
        Function function = program.getFunctionManager().getFunctionContaining(at);
        if (function == null) return null;
        return cConstant(at, value, function, decompile(function));
    }

    /** `cConstant` on the C decompiled with no constant taken for a pointer. */
    private CConstant cConstantNoPointers(Address at, long value) throws Exception {
        Function function = program.getFunctionManager().getFunctionContaining(at);
        if (function == null) return null;
        ghidra.app.decompiler.DecompInterface probe = new ghidra.app.decompiler.DecompInterface();
        try {
            ghidra.app.decompiler.DecompileOptions options = ExportCode.decompileOptions(program);
            options.setInferConstantPointers(false);
            probe.setOptions(options);
            probe.toggleCCode(true);
            probe.toggleSyntaxTree(true);
            probe.openProgram(program);
            return cConstant(at, value, function, probe.decompileFunction(function, 120, TaskMonitor.DUMMY));
        } finally {
            probe.dispose();
        }
    }

    private CConstant cConstant(Address at, long value, Function function, DecompileResults results) throws Exception {
        HighFunction high = results == null ? null : results.getHighFunction();
        if (high == null) return null;
        java.util.List<ghidra.program.model.pcode.Varnode> here = new java.util.ArrayList<>();
        java.util.List<ghidra.program.model.pcode.Varnode> anywhere = new java.util.ArrayList<>();
        java.util.Iterator<ghidra.program.model.pcode.PcodeOpAST> ops = high.getPcodeOps();
        while (ops.hasNext()) {
            ghidra.program.model.pcode.PcodeOpAST op = ops.next();
            for (ghidra.program.model.pcode.Varnode input : op.getInputs()) {
                if (input == null || !input.isConstant()) continue;
                int size = input.getSize();
                long mask = size >= 8 ? -1L : (1L << (size * 8)) - 1;
                if (input.getOffset() != value && (input.getOffset() & mask) != value) continue;
                anywhere.add(input);
                if (op.getSeqnum().getTarget().equals(at)) here.add(input);
            }
        }
        // A constant loaded at `at` (`movi a1,-0x80`) and stored by the next
        // instruction that reads that register (`sbi a1,[...]`) stands in the
        // C at the store: that place singles it out when several hold it.
        java.util.List<ghidra.program.model.pcode.Varnode> used = new java.util.ArrayList<>();
        if (here.isEmpty() && anywhere.size() > 1) {
            Address user = firstReaderOfResult(at);
            if (user != null) {
                for (ghidra.program.model.pcode.Varnode each : anywhere) {
                    ghidra.program.model.pcode.PcodeOp op = each.getLoneDescend();
                    if (op != null && op.getSeqnum().getTarget().equals(user)) used.add(each);
                }
            }
        }
        java.util.List<ghidra.program.model.pcode.Varnode> pick = !here.isEmpty() ? here : !used.isEmpty() ? used : anywhere;
        if (pick.isEmpty()) return null;
        if (pick.size() > 1) {
            java.util.Set<String> places = new java.util.TreeSet<>();
            for (ghidra.program.model.pcode.Varnode each : pick) {
                ghidra.program.model.pcode.PcodeOp user = each.getLoneDescend();
                places.add(user == null ? "?" : hex(user.getSeqnum().getTarget()));
            }
            throw new Failure(409, "the C of " + function.getName() + " holds 0x" + Long.toHexString(value).toUpperCase()
                + " in " + pick.size() + " places (" + String.join(", ", places)
                + "), and no operand at " + hex(at) + " holds it: give the address of the one meant");
        }
        ghidra.program.model.pcode.DynamicHash hash = new ghidra.program.model.pcode.DynamicHash(pick.get(0), high);
        if (hash.getHash() == 0) {
            throw new Failure(409, "the decompiler cannot single out its constant 0x" + Long.toHexString(value).toUpperCase()
                + " in " + function.getName() + "; nothing was changed");
        }
        return new CConstant(hash.getAddress(), hash.getHash());
    }

    /**
     * The first instruction after `at`, in its fall-through, that reads a
     * register the instruction at `at` writes; null past a few instructions,
     * a branch, or a write to that register first.
     */
    private Address firstReaderOfResult(Address at) {
        Instruction instruction = program.getListing().getInstructionAt(at);
        if (instruction == null) return null;
        java.util.Set<ghidra.program.model.lang.Register> written = new java.util.HashSet<>();
        for (Object result : instruction.getResultObjects()) {
            if (result instanceof ghidra.program.model.lang.Register register) written.add(register);
        }
        if (written.isEmpty()) return null;
        Instruction next = instruction;
        for (int step = 0; step < 8; step++) {
            Address following = next.getFallThrough();
            if (following == null) return null;
            next = program.getListing().getInstructionAt(following);
            if (next == null) return null;
            for (Object input : next.getInputObjects()) {
                if (input instanceof ghidra.program.model.lang.Register register && written.contains(register)) {
                    return next.getAddress();
                }
            }
            for (Object result : next.getResultObjects()) {
                if (result instanceof ghidra.program.model.lang.Register register && written.contains(register)) return null;
            }
            if (next.getFlowType().isJump() || next.getFlowType().isTerminal()) return null;
        }
        return null;
    }

    /**
     * Where the C of the function holding `at` computes `value` as an address
     * — a constant base plus a constant offset (`TaskEventPending + 1`) — for
     * a refusal to say so. Null when it does not.
     */
    private String cAddressOf(Address at, long value) {
        try {
            Function function = program.getFunctionManager().getFunctionContaining(at);
            if (function == null) return null;
            DecompileResults results = decompile(function);
            HighFunction high = results == null ? null : results.getHighFunction();
            if (high == null) return null;
            java.util.Iterator<ghidra.program.model.pcode.PcodeOpAST> ops = high.getPcodeOps();
            while (ops.hasNext()) {
                ghidra.program.model.pcode.PcodeOpAST op = ops.next();
                int code = op.getOpcode();
                if (code != ghidra.program.model.pcode.PcodeOp.PTRSUB && code != ghidra.program.model.pcode.PcodeOp.PTRADD
                    && code != ghidra.program.model.pcode.PcodeOp.INT_ADD) continue;
                long sum = 0;
                boolean constants = true;
                for (int index = 0; index < op.getNumInputs(); index++) {
                    ghidra.program.model.pcode.Varnode input = op.getInput(index);
                    if (input == null) { constants = false; break; }
                    long term = input.isConstant() ? input.getOffset()
                        : input.getDef() != null && input.getDef().getOpcode() == ghidra.program.model.pcode.PcodeOp.PTRSUB
                          && input.getDef().getInput(0).isConstant() && input.getDef().getInput(1).isConstant()
                          ? input.getDef().getInput(0).getOffset() + input.getDef().getInput(1).getOffset() : -1;
                    if (term == -1) { constants = false; break; }
                    // PTRADD's third input is the element size, a multiplier.
                    if (code == ghidra.program.model.pcode.PcodeOp.PTRADD && index == 1) {
                        ghidra.program.model.pcode.Varnode size = op.getInput(2);
                        if (size == null || !size.isConstant()) { constants = false; break; }
                        sum += term * size.getOffset();
                        break;
                    }
                    sum += term;
                }
                if (constants && (sum & 0xFFFFFFFFL) == (value & 0xFFFFFFFFL)) return hex(op.getSeqnum().getTarget());
            }
        } catch (Exception ignored) {
            return null;
        }
        return null;
    }

    /** `applyEquate` for a constant only the C holds: the same rules, the reference by hash. */
    private JsonObject applyEquateOnC(JsonObject body, Address asked, CConstant constant, long value, String name,
                                      String enumName, String comment, String enumComment) throws Exception {
        ghidra.program.model.symbol.EquateTable table = program.getEquateTable();
        JsonObject answer = identity();
        answer.addProperty("address", hex(constant.at()));
        answer.addProperty("value", "0x" + Long.toHexString(value).toUpperCase());
        answer.addProperty("in_c_only", true);
        if (name.isEmpty()) {
            dropEquatesOnC(table, constant);
            answer.addProperty("removed", true);
            return answer;
        }
        ghidra.program.model.data.Enum owner = null;
        if (enumName != null) {
            owner = enumFor(enumName, value);
        } else {
            for (DataType type : allTypes()) {
                if (type instanceof ghidra.program.model.data.Enum values && values.contains(name)) {
                    owner = values;
                    break;
                }
            }
        }
        ghidra.program.model.symbol.Equate equate;
        if (owner != null) {
            ghidra.program.model.symbol.Equate same = table.getEquate(name);
            if (same != null && same.getValue() != value) {
                throw new Failure(409, name + " already stands for 0x" + Long.toHexString(same.getValue()).toUpperCase()
                    + " on " + same.getReferenceCount() + " operand(s), not 0x" + Long.toHexString(value).toUpperCase()
                    + "; nothing was changed");
            }
            long member = member(owner, name, value, value, comment);
            if (enumComment != null) owner.setDescription(enumComment.isBlank() ? null : enumComment);
            Harvest.recordType(program, owner.getName(), ExportCode.typeC(owner));
            String formatted = ghidra.program.database.symbol.EquateManager
                .formatNameForEquate(owner.getUniversalID(), member);
            dropEquatesOnC(table, constant);
            equate = table.getEquate(formatted);
            if (equate == null) equate = table.createEquate(formatted, member);
            answer.addProperty("enum", owner.getName());
            String kept = owner.getComment(name);
            if (kept != null && !kept.isEmpty()) answer.addProperty("comment", kept);
        } else {
            if (comment != null) throw new Failure(400, "a comment is a member's: name the enum");
            equate = table.getEquate(name);
            if (equate != null && equate.getValue() != value) {
                throw new Failure(409, name + " already stands for 0x" + Long.toHexString(equate.getValue()).toUpperCase());
            }
            dropEquatesOnC(table, constant);
            if (equate == null) equate = table.createEquate(name, value);
        }
        equate.addReference(constant.hash(), constant.at());
        Function function = program.getFunctionManager().getFunctionContaining(asked);
        if (function != null) decompiled.remove(function.getEntryPoint());
        int dropped = dropCarriedAddress(function, value);
        if (dropped > 0) answer.addProperty("address_references_dropped", dropped);
        answer.addProperty("name", equate.getDisplayName());
        answer.addProperty("references", equate.getReferenceCount());
        return answer;
    }

    private static void dropEquatesOnC(ghidra.program.model.symbol.EquateTable table, CConstant constant)
            throws Exception {
        for (ghidra.program.model.symbol.Equate other : table.getEquates(constant.at())) {
            for (ghidra.program.model.symbol.EquateReference reference : other.getReferences(constant.at())) {
                if (reference.getDynamicHashValue() != constant.hash()) continue;
                other.removeReference(constant.hash(), constant.at());
                if (other.getReferenceCount() == 0) table.removeEquate(other.getName());
                break;
            }
        }
    }

    /**
     * What equates the address does hold, as a clause for a call that
     * missed: the usual reason is another operand, or the C's constant (a
     * dynamic hash, not an operand). Empty when it holds none.
     */
    private static String equatesHeldAt(ghidra.program.model.symbol.EquateTable table, Address at) {
        StringBuilder others = new StringBuilder();
        for (ghidra.program.model.symbol.Equate other : table.getEquates(at)) {
            for (ghidra.program.model.symbol.EquateReference use : other.getReferences(at)) {
                if (others.length() > 0) others.append(", ");
                others.append(other.getDisplayName()).append(use.getOpIndex() >= 0
                    ? " on operand " + use.getOpIndex() : " on the C constant");
            }
        }
        return others.length() > 0 ? "; this address holds " + others : "";
    }

    private static void dropEquates(ghidra.program.model.symbol.EquateTable table, Address at, int operand)
            throws Exception {
        for (ghidra.program.model.symbol.Equate other : table.getEquates(at, operand)) {
            other.removeReference(at, operand);
            if (other.getReferenceCount() == 0) table.removeEquate(other.getName());
        }
    }

    private java.util.List<DataType> allTypes() {
        java.util.List<DataType> all = new java.util.ArrayList<>();
        program.getDataTypeManager().getAllDataTypes(all);
        return all;
    }

    /**
     * The program's enum of that name; else the shared archive's, brought in;
     * else a new one in /ByteRipper, four bytes wide, or eight for a value
     * that needs them.
     */
    private ghidra.program.model.data.Enum enumFor(String name, long held) throws Exception {
        ghidra.program.model.data.DataTypeManager manager = program.getDataTypeManager();
        DataType found = find(manager, name);
        if (found == null && reviewImports() != null) {
            DataType shared = find(reviewImports(), name);
            if (shared instanceof ghidra.program.model.data.Enum) {
                found = manager.resolve(shared, DataTypeConflictHandler.DEFAULT_HANDLER);
            }
        }
        if (found == null) {
            // Unsigned: a 64-bit status code (0xA000000000000002) is negative as a long.
            int size = Long.compareUnsigned(held, 0xFFFFFFFFL) > 0 ? 8 : 4;
            found = manager.resolve(new ghidra.program.model.data.EnumDataType(
                new ghidra.program.model.data.CategoryPath("/ByteRipper"), name, size, manager),
                DataTypeConflictHandler.DEFAULT_HANDLER);
        }
        if (found instanceof ghidra.program.model.data.TypeDef def) found = def.getBaseDataType();
        if (!(found instanceof ghidra.program.model.data.Enum values)) {
            throw new Failure(409, name + " is a " + TypeText.kind(found) + ", not an enum");
        }
        return values;
    }

    /**
     * Makes `name` a member of `owner` for the value the operand holds, or
     * checks the member that is there; answers the member's value. A member
     * the shared archive's enum of the same name holds brings its comment.
     * One value, one name in an enum: an equate shows the first name of its
     * value, so a second would show as the first.
     */
    /**
     * The width of the store that writes out the one register `load` sets,
     * when that store is narrower than the register: 1 for `movi a0,-0x80`
     * followed by `sbi a0,[a1]`, and for a read-modify-write that carries
     * the value through bitwise operations and a narrowing into the store
     * (`movi a1,-0x80; or33 a1,a0; zeb33 a1,a1; sbi a1,[a2]`, issue
     * 3b4c00cb). Follows the fall-through a few instructions and gives up
     * (0) where the value is read otherwise, every register holding it is
     * rewritten, or the flow leaves the straight line.
     */
    private int storeWidth(Instruction load) {
        ghidra.program.model.lang.Register register = null;
        for (ghidra.program.model.pcode.PcodeOp op : load.getPcode()) {
            ghidra.program.model.pcode.Varnode out = op.getOutput();
            if (out == null || !out.isRegister()) continue;
            ghidra.program.model.lang.Register written = program.getRegister(out.getAddress(), out.getSize());
            if (written == null) return 0;
            if (register != null && !register.equals(written.getBaseRegister())) return 0;
            register = written.getBaseRegister();
        }
        if (register == null) return 0;
        int full = register.getMinimumByteSize();
        java.util.Set<ghidra.program.model.lang.Register> holding = new java.util.HashSet<>();
        holding.add(register);
        int narrowest = full;
        Instruction next = load;
        for (int step = 0; step < 12; step++) {
            if (!next.getFlowType().isFallthrough() || next.getFallThrough() == null) return 0;
            next = program.getListing().getInstructionAt(next.getFallThrough());
            if (next == null) return 0;
            java.util.Map<ghidra.program.model.pcode.Varnode, Integer> derived = new java.util.HashMap<>();
            for (ghidra.program.model.pcode.PcodeOp op : next.getPcode()) {
                int code = op.getOpcode();
                int width = 0;
                for (int index = 0; index < op.getNumInputs(); index++) {
                    if (code == ghidra.program.model.pcode.PcodeOp.STORE && index != 2) continue;
                    ghidra.program.model.pcode.Varnode input = op.getInput(index);
                    Integer known = derived.get(input);
                    if (known != null) width = Math.max(width, known);
                    else if (heldBy(holding, input)) width = Math.max(width, Math.min(input.getSize(), narrowest));
                }
                ghidra.program.model.pcode.Varnode out = op.getOutput();
                if (code == ghidra.program.model.pcode.PcodeOp.STORE) {
                    if (width > 0) {
                        int stored = Math.min(width, op.getInput(2).getSize());
                        return stored < full ? stored : 0;
                    }
                    continue;
                }
                if (width > 0) {
                    boolean bitwise = code == ghidra.program.model.pcode.PcodeOp.COPY
                        || code == ghidra.program.model.pcode.PcodeOp.INT_OR
                        || code == ghidra.program.model.pcode.PcodeOp.INT_AND
                        || code == ghidra.program.model.pcode.PcodeOp.INT_XOR
                        || code == ghidra.program.model.pcode.PcodeOp.INT_ZEXT
                        || code == ghidra.program.model.pcode.PcodeOp.SUBPIECE
                           && op.getInput(1).isConstant() && op.getInput(1).getOffset() == 0;
                    if (!bitwise || out == null) return 0;
                    int carried = Math.min(width, out.getSize());
                    if (code == ghidra.program.model.pcode.PcodeOp.INT_ZEXT) carried = Math.min(width, op.getInput(0).getSize());
                    if (out.isUnique()) {
                        derived.put(out, carried);
                    } else if (out.isRegister()) {
                        ghidra.program.model.lang.Register to = program.getRegister(out.getAddress(), out.getSize());
                        if (to == null) return 0;
                        holding.add(to.getBaseRegister());
                        narrowest = Math.min(narrowest, carried);
                    } else {
                        return 0;
                    }
                } else if (out != null && out.isRegister()) {
                    ghidra.program.model.lang.Register to = program.getRegister(out.getAddress(), out.getSize());
                    if (to != null) holding.remove(to.getBaseRegister());
                    if (holding.isEmpty()) return 0;
                }
            }
        }
        return 0;
    }

    private boolean heldBy(java.util.Set<ghidra.program.model.lang.Register> holding, ghidra.program.model.pcode.Varnode varnode) {
        for (ghidra.program.model.lang.Register register : holding) if (holds(register, varnode)) return true;
        return false;
    }

    private boolean holds(ghidra.program.model.lang.Register register, ghidra.program.model.pcode.Varnode varnode) {
        if (varnode == null || !varnode.isRegister()) return false;
        ghidra.program.model.lang.Register at = program.getRegister(varnode.getAddress(), varnode.getSize());
        return at != null && register.equals(at.getBaseRegister());
    }

    private long member(ghidra.program.model.data.Enum owner, String name, long held, long signed,
                        String comment) throws Exception {
        // In the enum's own width: X64 sign-extends `MOV RCX,-2` to 64 bits,
        // and a four-byte enum holds that as 0xFFFFFFFE, as Ia32's operand
        // gives it.
        int width = owner.getLength();
        // An enum whose members all fit a byte (or two) names byte values
        // however wide Ghidra made it: NDS32 `movi a0,-0x80` before `sbi`
        // holds 0xFFFFFFFF80, and the member is 0x80, never 0xFFFFFF80
        // (issue c81f9348). Only a negative operand is narrowed, and only
        // where its sign-extension from that width is the operand.
        if (width > 2 && signed < 0 && owner.getCount() > 0) {
            long widest = 0;
            for (long each : owner.getValues()) {
                long bits = each & ((1L << (width * 8)) - 1);
                widest = Math.max(widest, width >= 8 ? each : bits);
            }
            int fitting = Long.compareUnsigned(widest, 0xFFL) <= 0 ? 1 : Long.compareUnsigned(widest, 0xFFFFL) <= 0 ? 2 : 0;
            if (fitting > 0 && signed >= -(1L << (fitting * 8 - 1))) width = fitting;
        }
        long mask = width >= 8 ? -1L : (1L << (width * 8)) - 1;
        long narrow = held & mask;
        boolean fits = width >= 8 || Long.compareUnsigned(held, mask) <= 0
            || (signed < 0 && signed >= -(1L << (width * 8 - 1)));
        if (owner.contains(name)) {
            long member = owner.getValue(name);
            if ((member & mask) != narrow || !fits) {
                throw new Failure(409, owner.getName() + "." + name + " is 0x"
                                  + Long.toHexString(member & mask).toUpperCase() + ", not 0x" + Long.toHexString(held).toUpperCase());
            }
            if (comment != null && !comment.equals(owner.getComment(name))) {
                owner.remove(name);
                owner.add(name, member, comment);
            }
            return member;
        }
        if (!fits) {
            throw new Failure(409, owner.getName() + " is " + width + " bytes wide; 0x"
                              + Long.toHexString(held).toUpperCase() + " does not fit; an enum"
                              + " this call makes for a new name is eight bytes wide for such a value");
        }
        // Stored unsigned, as a C definition's member is (d8b45e1d); an enum
        // Ghidra holds as signed takes the negative form only.
        long member = narrow;
        if (width < 8 && owner.isSigned() && narrow >= (1L << (width * 8 - 1))) member = narrow - (1L << (width * 8));
        String twin = owner.getName(narrow);
        if (twin == null && width < 8 && narrow >= (1L << (width * 8 - 1))) {
            twin = owner.getName(narrow - (1L << (width * 8)));
        }
        if (twin != null) {
            throw new Failure(409, owner.getName() + " already names 0x" + Long.toHexString(narrow).toUpperCase()
                              + " " + twin + "; one value has one name in an enum");
        }
        String text = comment;
        if (text == null && reviewImports() != null
                && find(reviewImports(), owner.getName()) instanceof ghidra.program.model.data.Enum shared
                && shared.contains(name) && (shared.getValue(name) & mask) == narrow) {
            text = shared.getComment(name);
        }
        owner.add(name, member, text == null ? "" : text);
        return member;
    }

    /**
     * The instructions in [start, end) decoded again from `start`, in the mode
     * already there: the correction for a boundary the analysis got wrong, where
     * it decoded from a byte inside an instruction. An instruction reaching into
     * the range goes too, and what it lost is decoded again. A function whose
     * entry now falls inside an instruction was cut at a false boundary: one
     * Ghidra named is removed, and one a review named is reported, because the
     * name is the review's to move. Bodies around the range are fixed afterwards,
     * so a routine that was cut in two reads whole.
     */
    private JsonObject redecode(JsonObject body) throws Exception {
        Address start = address(required(body, "start"));
        Address end = address(required(body, "end"));
        if (end.compareTo(start) <= 0) throw new Failure(400, "end is past start: the range is [start, end)");
        Address last = end.subtract(1);
        if (!program.getMemory().contains(start, last)) {
            throw new Failure(400, hex(start) + ".." + hex(end) + " is not all in the program's memory");
        }
        ghidra.program.model.address.AddressSet range = new ghidra.program.model.address.AddressSet(start, last);
        if (program.getListing().getDefinedData(range, true).hasNext()
            || program.getListing().getDefinedDataContaining(start) != null) {
            throw new Failure(409, "defined data lies in " + hex(start) + ".." + hex(end) + ": clear it first");
        }
        Instruction before = program.getListing().getInstructionContaining(start);
        Address clearFrom = before != null ? before.getMinAddress() : start;
        Instruction after = program.getListing().getInstructionContaining(last);
        Address clearTo = after != null ? after.getMaxAddress() : last;

        java.util.Set<Address> touched = new java.util.TreeSet<>();
        Instruction previous = program.getListing().getInstructionBefore(clearFrom);
        if (previous != null) {
            Function owner = program.getFunctionManager().getFunctionContaining(previous.getMinAddress());
            if (owner != null) touched.add(owner.getEntryPoint());
        }
        ghidra.program.model.address.AddressSet cleared = new ghidra.program.model.address.AddressSet(clearFrom, clearTo);
        for (Instruction instruction : program.getListing().getInstructions(cleared, true)) {
            Function owner = program.getFunctionManager().getFunctionContaining(instruction.getMinAddress());
            if (owner != null) touched.add(owner.getEntryPoint());
        }
        java.util.List<KeptMarks> kept = keepMarks(cleared);
        program.getListing().clearCodeUnits(clearFrom, clearTo, false);
        new ghidra.app.cmd.disassemble.DisassembleCommand(new ghidra.program.model.address.AddressSet(start), range, true)
            .applyTo(program, TaskMonitor.DUMMY);
        JsonArray decoded = new JsonArray();
        for (Instruction instruction : program.getListing().getInstructions(range, true)) {
            JsonObject item = new JsonObject();
            item.addProperty("address", hex(instruction.getMinAddress()));
            item.addProperty("text", instruction.toString());
            decoded.add(item);
        }
        // Refused rather than left half done: the transaction rolls the clear back.
        if (decoded.size() == 0) throw new Failure(400, "no instruction decodes at " + hex(start));
        if (clearFrom.compareTo(start) < 0) {
            new ghidra.app.cmd.disassemble.DisassembleCommand(clearFrom, null, true).applyTo(program, TaskMonitor.DUMMY);
        }
        if (clearTo.compareTo(last) > 0 && program.getListing().getInstructionContaining(end) == null) {
            new ghidra.app.cmd.disassemble.DisassembleCommand(end, null, true).applyTo(program, TaskMonitor.DUMMY);
        }

        JsonArray removed = new JsonArray();
        JsonArray inside = new JsonArray();
        for (Address entry : new java.util.ArrayList<>(touched)) {
            if (entry.compareTo(clearFrom) < 0 || entry.compareTo(clearTo) > 0) continue;
            if (program.getListing().getInstructionAt(entry) != null
                || program.getListing().getInstructionContaining(entry) == null) continue;
            Function function = program.getFunctionManager().getFunctionAt(entry);
            if (function == null) continue;
            if (function.getSymbol().getSource() == SourceType.DEFAULT) {
                program.getFunctionManager().removeFunction(entry);
                states.deleted(entry);
                touched.remove(entry);
                removed.add(hex(entry));
            } else {
                inside.add(hex(entry) + " " + function.getName());
            }
        }
        JsonArray functions = new JsonArray();
        for (Address entry : touched) {
            Function function = program.getFunctionManager().getFunctionAt(entry);
            if (function == null) continue;
            ghidra.app.cmd.function.CreateFunctionCmd.fixupFunctionBody(program, function, TaskMonitor.DUMMY);
            functions.add(hex(entry));
        }
        JsonArray marksLost = restoreMarks(kept);
        changeReason(Harvest.CODE_REASON, start, body);

        JsonObject answer = identity();
        answer.addProperty("start", hex(start));
        answer.addProperty("end", hex(end));
        answer.add("instructions", decoded);
        if (marksLost.size() > 0) answer.add("marks_lost", marksLost);
        answer.add("functions", functions);
        if (removed.size() > 0) answer.add("functions_removed", removed);
        if (inside.size() > 0) answer.add("entries_inside_instructions", inside);
        return answer;
    }

    /**
     * Where the program still uses `type`: another type built on it, a datum,
     * a function's return, parameter or local. At most `limit` places, each
     * said in a few words.
     */
    private java.util.List<String> typeUsedBy(DataType type, int limit) {
        java.util.List<String> uses = new java.util.ArrayList<>();
        java.util.Map<DataType, Boolean> memo = new java.util.IdentityHashMap<>();
        java.util.Iterator<DataType> all = program.getDataTypeManager().getAllDataTypes();
        while (all.hasNext() && uses.size() < limit) {
            DataType other = all.next();
            if (other == type) continue;
            if (!(other instanceof ghidra.program.model.data.Pointer) && !(other instanceof ghidra.program.model.data.Array)
                && builtOn(other, type, memo)) uses.add("type " + other.getName());
        }
        for (Data datum : program.getListing().getDefinedData(true)) {
            if (uses.size() >= limit) break;
            if (builtOn(datum.getDataType(), type, memo)) uses.add("data at " + hex(datum.getMinAddress()));
        }
        for (Function function : program.getFunctionManager().getFunctions(true)) {
            if (uses.size() >= limit) break;
            if (builtOn(function.getReturnType(), type, memo)) {
                uses.add("return of " + function.getName());
                continue;
            }
            for (ghidra.program.model.listing.Variable variable : function.getAllVariables()) {
                if (builtOn(variable.getDataType(), type, memo)) {
                    uses.add(variable.getName() + " in " + function.getName());
                    break;
                }
            }
        }
        return uses;
    }

    /** Whether `type` is `target` or is made of it: pointer, array, typedef, field, signature. */
    private static boolean builtOn(DataType type, DataType target, java.util.Map<DataType, Boolean> memo) {
        if (type == null) return false;
        if (type == target || type.isEquivalent(target) && type.getName().equals(target.getName())) return true;
        Boolean known = memo.get(type);
        if (known != null) return known;
        memo.put(type, false);
        boolean found = false;
        if (type instanceof ghidra.program.model.data.Pointer pointer) found = builtOn(pointer.getDataType(), target, memo);
        else if (type instanceof ghidra.program.model.data.Array array) found = builtOn(array.getDataType(), target, memo);
        else if (type instanceof ghidra.program.model.data.TypeDef typedef) found = builtOn(typedef.getDataType(), target, memo);
        else if (type instanceof ghidra.program.model.data.Composite composite) {
            for (ghidra.program.model.data.DataTypeComponent field : composite.getDefinedComponents()) {
                if (builtOn(field.getDataType(), target, memo)) { found = true; break; }
            }
        } else if (type instanceof ghidra.program.model.data.FunctionDefinition signature) {
            found = builtOn(signature.getReturnType(), target, memo);
            for (ghidra.program.model.data.ParameterDefinition parameter : signature.getArguments()) {
                if (found) break;
                found = builtOn(parameter.getDataType(), target, memo);
            }
        }
        memo.put(type, found);
        return found;
    }

    /** The thunks that point at `function`: Ghidra removes them with it. */
    private java.util.Map<Address, String> thunksOf(Function function) {
        java.util.Map<Address, String> thunks = new java.util.TreeMap<>();
        Address[] addresses = function.getFunctionThunkAddresses(false);
        if (addresses != null) {
            for (Address address : addresses) {
                Function thunk = program.getFunctionManager().getFunctionAt(address);
                if (thunk != null) thunks.put(address, thunk.getName());
            }
        }
        return thunks;
    }

    /** Of the thunks kept by `thunksOf`, those that are gone now. */
    private JsonArray thunksGone(java.util.Map<Address, String> thunks) {
        JsonArray gone = new JsonArray();
        for (java.util.Map.Entry<Address, String> thunk : thunks.entrySet()) {
            if (program.getFunctionManager().getFunctionAt(thunk.getKey()) != null) continue;
            JsonObject item = new JsonObject();
            item.addProperty("entry", hex(thunk.getKey()));
            item.addProperty("name", thunk.getValue());
            gone.add(item);
        }
        return gone;
    }

    /** Every function's body size, by entry. */
    private java.util.Map<Address, Long> bodySizes() {
        java.util.Map<Address, Long> sizes = new java.util.HashMap<>();
        for (Function function : program.getFunctionManager().getFunctions(true)) {
            sizes.put(function.getEntryPoint(), function.getBody().getNumAddresses());
        }
        return sizes;
    }

    /** A function's stored locals, as `name@storage`. */
    private java.util.Set<String> storedLocals(Function function) {
        java.util.Set<String> locals = new java.util.LinkedHashSet<>();
        for (ghidra.program.model.listing.Variable local : function.getLocalVariables()) {
            locals.add(local.getName() + "@" + local.getVariableStorage());
        }
        return locals;
    }

    /**
     * The stored locals a retype took away: a wider type takes the storage
     * of the locals it now covers, and Ghidra removes them. Their names are
     * the review's, so they are said.
     */
    private JsonArray localsRemoved(Function function, java.util.Set<String> before, String applied) {
        java.util.Set<String> now = storedLocals(function);
        JsonArray removed = new JsonArray();
        for (String local : before) {
            if (now.contains(local)) continue;
            int at = local.indexOf('@');
            String name = local.substring(0, at);
            if (name.equals(applied)) continue;
            boolean renamedOnly = false;
            for (String other : now) if (other.startsWith(name + "@")) renamedOnly = true;
            if (renamedOnly) continue;
            JsonObject item = new JsonObject();
            item.addProperty("name", name);
            item.addProperty("storage", local.substring(at + 1));
            removed.add(item);
        }
        return removed;
    }

    /**
     * What a review set on one instruction that a clear of the listing takes
     * with it: the equates on its operands, a flow override, a fall-through
     * override. Kept before `redecode` and `code_mode` clear a range and put
     * back on the instruction decoded again at the same address with the same
     * mnemonic; what has no such instruction to go back on is reported, never
     * dropped without a word.
     */
    private record KeptMarks(Address at, String mnemonic, java.util.List<Object[]> equates,
                             ghidra.program.model.listing.FlowOverride flow, boolean fallThroughSet,
                             Address fallThrough) {}

    private java.util.List<KeptMarks> keepMarks(ghidra.program.model.address.AddressSetView cleared) {
        java.util.List<KeptMarks> kept = new java.util.ArrayList<>();
        ghidra.program.model.symbol.EquateTable table = program.getEquateTable();
        for (Instruction instruction : program.getListing().getInstructions(cleared, true)) {
            Address at = instruction.getMinAddress();
            java.util.List<Object[]> equates = new java.util.ArrayList<>();
            for (ghidra.program.model.symbol.Equate equate : table.getEquates(at)) {
                for (ghidra.program.model.symbol.EquateReference reference : equate.getReferences(at)) {
                    equates.add(new Object[] { equate.getName(), equate.getValue(), (int) reference.getOpIndex(),
                                               reference.getDynamicHashValue() });
                }
            }
            ghidra.program.model.listing.FlowOverride flow = instruction.getFlowOverride();
            boolean fallThroughSet = instruction.isFallThroughOverridden();
            Address fallThrough = fallThroughSet ? instruction.getFallThrough() : null;
            if (equates.isEmpty() && flow == ghidra.program.model.listing.FlowOverride.NONE && !fallThroughSet) continue;
            kept.add(new KeptMarks(at, instruction.getMnemonicString(), equates, flow, fallThroughSet, fallThrough));
        }
        return kept;
    }

    /** Puts kept marks back; answers what found no instruction to go back on. */
    private JsonArray restoreMarks(java.util.List<KeptMarks> kept) throws Exception {
        JsonArray lost = new JsonArray();
        ghidra.program.model.symbol.EquateTable table = program.getEquateTable();
        for (KeptMarks marks : kept) {
            Instruction now = program.getListing().getInstructionAt(marks.at());
            boolean same = now != null && now.getMnemonicString().equals(marks.mnemonic());
            JsonArray gone = new JsonArray();
            for (Object[] equate : marks.equates()) {
                String name = (String) equate[0];
                long value = (Long) equate[1];
                int operand = (Integer) equate[2];
                long hash = (Long) equate[3];
                if (hash != 0) {
                    // A name on the C's constant: the same instruction keeps the
                    // same p-code, so the hash finds the constant again.
                    if (!same) { gone.add("equate " + name + " on the C's constant"); continue; }
                    ghidra.program.model.symbol.Equate target = table.getEquate(name);
                    if (target == null) target = table.createEquate(name, value);
                    boolean there = false;
                    for (ghidra.program.model.symbol.EquateReference reference : target.getReferences(marks.at())) {
                        if (reference.getDynamicHashValue() == hash) there = true;
                    }
                    if (!there) target.addReference(hash, marks.at());
                    continue;
                }
                if (!same || operand >= now.getNumOperands()) {
                    gone.add("equate " + name + " on operand " + operand);
                    continue;
                }
                ghidra.program.model.symbol.Equate target = table.getEquate(name);
                if (target == null) target = table.createEquate(name, value);
                boolean there = false;
                for (ghidra.program.model.symbol.EquateReference reference : target.getReferences(marks.at())) {
                    if (reference.getOpIndex() == operand) there = true;
                }
                if (!there) target.addReference(marks.at(), operand);
            }
            if (marks.flow() != ghidra.program.model.listing.FlowOverride.NONE) {
                if (same) now.setFlowOverride(marks.flow());
                else gone.add("flow override " + marks.flow());
            }
            if (marks.fallThroughSet()) {
                if (same) now.setFallThrough(marks.fallThrough());
                else gone.add("fall-through " + (marks.fallThrough() == null ? "none" : hex(marks.fallThrough())));
            }
            if (gone.size() == 0) continue;
            JsonObject item = new JsonObject();
            item.addProperty("address", hex(marks.at()));
            item.addProperty("was", marks.mnemonic());
            item.addProperty("now", now == null ? null : now.toString());
            item.add("lost", gone);
            lost.add(item);
        }
        return lost;
    }

    /** Why a change other than a name was made, kept apart from the name's reason. */
    private void changeReason(String property, Address address, JsonObject body) throws Exception {
        String reason = string(body, "reason", null);
        if (reason != null && !reason.isBlank()) propertyMap(property).add(address, reason);
    }

    /** Who made a name and why, beside the reason ApplyUefi gives its own. */
    private void why(Address address, JsonObject body) throws Exception {
        String reason = string(body, "reason", null);
        String by = string(body, "by", "agent");
        if (!by.equals("agent") && !by.equals("person")) throw new Failure(400, "by is agent or person");
        StringPropertyMap reasons = propertyMap(Harvest.REASON);
        if (!java.util.Objects.equals(reasons.getString(address), reason)) {
            if (reason != null) reasons.add(address, reason); else reasons.remove(address);
        }
        StringPropertyMap authors = propertyMap(Harvest.BY);
        if (!by.equals(authors.getString(address))) authors.add(address, by);
    }

    private StringPropertyMap propertyMap(String name) throws Exception {
        StringPropertyMap map = program.getUsrPropertyManager().getStringPropertyMap(name);
        return map != null ? map : program.getUsrPropertyManager().createStringPropertyMap(name);
    }


    /** A local as the decompiler shows it now. */
    private record LiveLocal(HighSymbol symbol, String name, String storage, String firstUse, boolean named,
                             DataType type) {}

    private java.util.List<LiveLocal> liveLocals(Function function) {
        java.util.List<LiveLocal> locals = new java.util.ArrayList<>();
        DecompileResults results = decompile(function);
        HighFunction high = results == null ? null : results.getHighFunction();
        if (high == null) return null;
        Iterator<HighSymbol> symbols = high.getLocalSymbolMap().getSymbols();
        while (symbols.hasNext()) {
            HighSymbol symbol = symbols.next();
            if (symbol.isParameter() || symbol instanceof ghidra.program.model.pcode.EquateSymbol) continue;
            Address first = symbol.getPCAddress();
            locals.add(new LiveLocal(symbol, symbol.getName(), symbol.getStorage().toString(),
                                     first == null ? null : hex(first),
                                     symbol.getSymbol() != null && !placeholder(symbol.getName()),
                                     symbol.getDataType()));
        }
        return locals;
    }

    /**
     * The local a recorded name belongs on now: the one whose first use is
     * the recorded one. Several there — a value read as two pieces — are told
     * apart by the recorded storage, then by the recorded type's size; nil
     * when nothing, or nothing alone, is there.
     */
    private LiveLocal localFor(java.util.List<LiveLocal> live, String storage, String firstUse, DataType recordedType,
                               String[] why) {
        java.util.List<LiveLocal> there = new java.util.ArrayList<>();
        for (LiveLocal local : live) {
            if (firstUse.equalsIgnoreCase(local.firstUse())) there.add(local);
        }
        if (there.isEmpty()) { why[0] = "lost"; return null; }
        if (there.size() == 1) return there.get(0);
        for (LiveLocal local : there) if (local.storage().equals(storage)) return local;
        if (recordedType != null) {
            java.util.List<LiveLocal> sized = new java.util.ArrayList<>();
            for (LiveLocal local : there) {
                if (local.type() != null && local.type().getLength() == recordedType.getLength()) sized.add(local);
            }
            if (sized.size() == 1) return sized.get(0);
        }
        why[0] = "ambiguous";
        return null;
    }

    private DataType recordedType(String text) {
        if (text == null || text.startsWith("undefined")) return null;
        try { return type(text); } catch (Exception unknown) { return null; }
    }

    /**
     * The moved names set on their targets (a registry entry's locals placed
     * by first use); each item
     * says what became of it. Answers how many put-aside slots were left unnamed.
     */
    private int applyMoves(Function function, java.util.List<JsonObject> moves) throws Exception {
        java.util.Set<String> names = new java.util.HashSet<>();
        for (JsonObject move : moves) names.add(move.get("name").getAsString());
        // Put aside: a name still on another slot would refuse its target.
        int aside = 0;
        for (ghidra.program.model.listing.Variable variable : function.getLocalVariables()) {
            if (!names.contains(variable.getName())) continue;
            variable.setName("__remap_" + (aside++), SourceType.USER_DEFINED);
        }
        decompiled.remove(function.getEntryPoint());
        for (JsonObject move : moves) {
            String name = move.get("name").getAsString();
            String firstUse = move.get("first_use").getAsString();
            String storage = move.get("storage").getAsString();
            String typeText = move.has("type") ? move.get("type").getAsString() : null;
            DataType type = recordedType(typeText);
            java.util.List<LiveLocal> live = liveLocals(function);
            LiveLocal target = live == null ? null : localFor(live, storage, firstUse, type, new String[1]);
            if (target == null) {
                move.addProperty("refused", "no local starts at " + firstUse + " any more");
                continue;
            }
            boolean typed = type != null && (target.type() == null
                || !target.type().getDisplayName().equals(type.getDisplayName()));
            try {
                HighFunctionDBUtil.updateDBVariable(target.symbol(), name, typed ? type : null, SourceType.USER_DEFINED);
            } catch (Exception refused) {
                if (!typed) {
                    move.addProperty("refused", refused.getMessage());
                    decompiled.remove(function.getEntryPoint());
                    continue;
                }
                move.addProperty("type_refused", refused.getMessage());
                decompiled.remove(function.getEntryPoint());
                live = liveLocals(function);
                target = live == null ? null : localFor(live, storage, firstUse, type, new String[1]);
                if (target == null) {
                    move.addProperty("refused", "no local starts at " + firstUse + " any more");
                    continue;
                }
                try {
                    HighFunctionDBUtil.updateDBVariable(target.symbol(), name, null, SourceType.USER_DEFINED);
                } catch (Exception again) {
                    move.addProperty("refused", again.getMessage());
                    decompiled.remove(function.getEntryPoint());
                    continue;
                }
            }
            decompiled.remove(function.getEntryPoint());
        }
        // Read back: the name on the local of its first use.
        java.util.List<LiveLocal> after = liveLocals(function);
        for (JsonObject move : moves) {
            if (move.has("refused")) continue;
            String name = move.get("name").getAsString();
            String firstUse = move.get("first_use").getAsString();
            boolean there = false;
            if (after != null) {
                for (LiveLocal local : after) {
                    if (local.named() && local.name().equals(name) && firstUse.equalsIgnoreCase(local.firstUse())) {
                        there = true;
                        JsonObject now = new JsonObject();
                        now.addProperty("name", local.name());
                        now.addProperty("storage", local.storage());
                        now.addProperty("type", local.type() == null ? null : local.type().getDisplayName());
                        move.add("after", now);
                    }
                }
            }
            if (there) move.addProperty("restored", true);
            else move.addProperty("refused", "read back: the name is not on the local of " + firstUse);
        }
        // What was put aside and not taken again leaves its slot unnamed.
        int cleared = 0;
        for (ghidra.program.model.listing.Variable variable : function.getLocalVariables()) {
            if (!variable.getName().startsWith("__remap_")) continue;
            function.removeVariable(variable);
            cleared++;
        }
        decompiled.remove(function.getEntryPoint());
        return cleared;
    }

    /**
     * A parameter (by ordinal, or by storage) or a local (by storage and, for
     * a register, its first use), named and perhaps typed through the
     * decompiler, which commits it to the program. Ghidra's own names for
     * unnamed locals renumber, so they are never accepted as an address.
     */
    /** The locals a review named, with where each is: `storage @ first use`. */
    private java.util.Map<String, String> userNamedLocals(Function function) {
        java.util.Map<String, String> named = new java.util.LinkedHashMap<>();
        for (ghidra.program.model.listing.Variable variable : function.getLocalVariables()) {
            if (variable.getSource() != SourceType.USER_DEFINED) continue;
            named.put(variable.getName(), variable.getVariableStorage() + " @ " + firstUseOf(function, variable));
        }
        return named;
    }

    /**
     * The parameters as they stand: `Type (ECX:4)`, in order. A local named
     * on a register a parameter also holds, from the entry on — RCX:8 over a
     * custom ECX:4 — is a conflict Ghidra settles by deleting the parameter
     * (issue 6d64f49d); comparing this before and after a write finds that.
     */
    private static java.util.List<String> parameterPlaces(Function function) {
        java.util.List<String> places = new java.util.ArrayList<>();
        for (Parameter parameter : function.getParameters()) {
            places.add(parameter.getName() + " (" + parameter.getVariableStorage() + ")");
        }
        return places;
    }

    /**
     * A local the decompiler splits out of a parameter's registers — the
     * bytes of a 24-bit address passed in a0, a1 and a2 — is named by the
     * hash of one of its values defined in the body, not by its register:
     * a register local from the entry on would take the parameter's place,
     * and Ghidra deletes the parameter. The hash names the whole variable
     * and the parameter stays. False when the local is not such a split.
     */
    private boolean nameInsideParameter(Function function, HighFunction high, HighSymbol match, String name,
                                        DataType type) throws Exception {
        if (match.isParameter() || match.getHighVariable() == null) return false;
        // Only a local from the entry on takes the parameter's place; one the
        // code reuses the register for later is a register local as before.
        Address first = match.getPCAddress();
        if (first != null && !first.equals(function.getEntryPoint())) return false;
        ghidra.program.model.listing.VariableStorage at = match.getStorage();
        if (!at.isRegisterStorage() && !at.isCompoundStorage()) return false;
        boolean overlaps = false;
        for (Parameter parameter : function.getParameters()) {
            if (parameter.getVariableStorage().intersects(at)) { overlaps = true; break; }
        }
        if (!overlaps) return false;
        // The earliest value of it the body defines, by a plain operation: a
        // phi's or an INDIRECT's hash follows the blocks and the calls around
        // it, and would let the name fall off at the next decompile.
        ghidra.program.model.pcode.Varnode defined = null;
        ghidra.program.model.pcode.DynamicHash chosen = null;
        for (ghidra.program.model.pcode.Varnode instance : match.getHighVariable().getInstances()) {
            ghidra.program.model.pcode.PcodeOp def = instance.getDef();
            if (def == null || def.getSeqnum().getTarget().equals(function.getEntryPoint())) continue;
            int code = def.getOpcode();
            if (code == ghidra.program.model.pcode.PcodeOp.MULTIEQUAL
                || code == ghidra.program.model.pcode.PcodeOp.INDIRECT) continue;
            ghidra.program.model.pcode.DynamicHash hash = new ghidra.program.model.pcode.DynamicHash(instance, high);
            if (hash.getHash() == 0 || hash.getAddress() == null) continue;
            if (chosen == null || hash.getAddress().compareTo(chosen.getAddress()) < 0) {
                chosen = hash;
                defined = instance;
            }
        }
        if (chosen == null) {
            throw new Failure(409, match.getName() + " (" + at + ") is a piece of a parameter the body never sets"
                + " on its own, so it has no value of its own to name; say in the plate what it is."
                + " Nothing was changed");
        }
        DataType held = (type != null ? type : match.getDataType()).clone(program.getDataTypeManager());
        if (held.getLength() != defined.getSize()) {
            throw new Failure(400, "the value is " + defined.getSize() + " bytes and " + held.getDisplayName() + " is "
                + held.getLength() + ": a piece of a parameter cannot change size. Nothing was changed");
        }
        ghidra.program.model.listing.VariableStorage storage = new ghidra.program.model.listing.VariableStorage(program,
            ghidra.program.model.address.AddressSpace.HASH_SPACE.getAddress(chosen.getHash()), defined.getSize());
        int firstUse = (int) chosen.getAddress().subtract(function.getEntryPoint());
        function.addLocalVariable(new ghidra.program.model.listing.LocalVariableImpl(name, firstUse, held, storage, program),
            SourceType.USER_DEFINED);
        return true;
    }

    /** Refuses a write that took a parameter away; the transaction rolls back. */
    private static void requireParametersKept(Function function, java.util.List<String> before, String what)
            throws Failure {
        java.util.List<String> lost = new java.util.ArrayList<>(before);
        lost.removeAll(parameterPlaces(function));
        if (lost.isEmpty() || function.getParameterCount() >= before.size()) return;
        throw new Failure(409, what + " would delete the parameter " + String.join(", ", lost)
            + ": Ghidra keeps no local on a register a parameter holds from the entry, and settles the overlap by"
            + " dropping the parameter. Nothing was changed; name the parameter by ordinal, or name the local"
            + " at a later first use, and say what the register holds after that in an eol comment");
    }

    /** A stack offset as Ghidra prints it: -0x1d8. */
    private static String signedHex(long value) {
        return (value < 0 ? "-0x" : "0x") + Long.toHexString(Math.abs(value));
    }

    private JsonObject renameVariable(JsonObject body) throws Exception {
        Function function = functionAt(required(body, "function"));
        refuseThunkVariables(function, "named");
        String name = string(body, "name", null);
        String storage = string(body, "storage", null);
        String firstUse = string(body, "first_use", null);
        Integer ordinal = body.has("ordinal") && !body.get("ordinal").isJsonNull() ? body.get("ordinal").getAsInt() : null;
        // `shared`: the slot is named, not one symbol on it. The decompiler
        // can show several symbols on one storage — a value read as two
        // halves — and Ghidra holds one variable per storage, so the name is
        // the slot's, and every use of it reads by that name.
        boolean shared = body.has("shared") && body.get("shared").getAsBoolean();
        if (storage == null && ordinal == null) throw new Failure(400, "name the variable by storage (and first_use) or ordinal");
        DataType type = body.has("type") && !body.get("type").isJsonNull() ? type(body.get("type").getAsString()) : null;
        if (name == null && type == null) throw new Failure(400, "give a name, a type, or both");
        // Ghidra would sanitize an empty or odd name into one of its own
        // (`local_RAX_-1`), so a name that is not a C identifier is refused.
        if (name != null && !name.matches("[A-Za-z_][A-Za-z0-9_]*")) {
            throw new Failure(400, "\"" + name + "\" is not a C identifier: leave `name` out to set only the type");
        }
        DecompileResults results = decompile(function);
        HighFunction high = results == null ? null : results.getHighFunction();
        if (high == null) {
            String why = results == null ? null : results.getErrorMessage();
            throw new Failure(409, "the function does not decompile" + (why == null || why.isBlank() ? "" : ": " + why.trim())
                + "; ghidra_function_locals_reset with `names` lets the locals in the way go and keeps the rest");
        }
        if (shared) {
            if (ordinal != null) throw new Failure(400, "`shared` names a storage; a parameter is named by ordinal");
            if (storage == null) throw new Failure(400, "`shared` needs a storage");
            // A hash or `unique:` storage is the decompiler's own temporary —
            // `HASH:00000000:1` — made afresh by each decompile and shared by
            // whatever values it could not place. Naming one moves it and
            // leaves the other uses behind; it is not a slot the module holds.
            if (storage.startsWith("HASH:") || storage.startsWith("unique:")) {
                throw new Failure(409, storage + " is the decompiler's own temporary, not a slot the module holds:"
                    + " it is made afresh by each decompile and cannot be named as one — name the stack variable"
                    + " it is a split of, or say in the plate what the value is");
            }
            java.util.List<HighSymbol> group = new java.util.ArrayList<>();
            Iterator<HighSymbol> symbols = high.getLocalSymbolMap().getSymbols();
            while (symbols.hasNext()) {
                HighSymbol symbol = symbols.next();
                if (symbol instanceof ghidra.program.model.pcode.EquateSymbol) continue;
                if (!symbol.getStorage().toString().equals(storage)) continue;
                if (symbol.isParameter()) {
                    throw new Failure(409, storage + " also carries the parameter " + symbol.getName()
                        + "; name the parameter by ordinal — a register the caller passes is not the slot's");
                }
                group.add(symbol);
            }
            if (group.isEmpty()) throw new Failure(404, "no such variable in " + function.getName());
            JsonArray reported = new JsonArray();
            for (HighSymbol symbol : group) {
                JsonObject item = new JsonObject();
                Address first = symbol.getPCAddress();
                item.addProperty("first_use", first == null ? null : hex(first));
                item.addProperty("name", symbol.getName());
                reported.add(item);
            }
            String applied = name != null ? name : group.get(0).getName();
            // Ghidra holds one variable per storage, and the decompiler can show
            // several symbols on one. Named one at a time, each rename can move
            // the slot to a hash of its own, and the uses left on the old one are
            // read again and named in the next round. If a round cannot name
            // one, the call is refused and the transaction rolls back: the
            // storage is named whole, or nothing changes.
            String where = storage;
            java.util.Set<String> sharedBefore = type != null ? storedLocals(function) : null;
            for (int round = 0; round < 6; round++) {
                HighFunction current = decompile(function).getHighFunction();
                HighSymbol goal = null;
                if (current != null) {
                    Iterator<HighSymbol> scan = current.getLocalSymbolMap().getSymbols();
                    while (scan.hasNext()) {
                        HighSymbol symbol = scan.next();
                        if (symbol.isParameter()) continue;
                        if (symbol instanceof ghidra.program.model.pcode.EquateSymbol) continue;
                        String at = symbol.getStorage().toString();
                        if (!at.equals(where) && !at.equals(storage)) continue;
                        if (symbol.getName().equals(applied)) continue;
                        goal = symbol;
                        break;
                    }
                }
                if (goal == null) break;
                java.util.List<String> parametersBefore = parameterPlaces(function);
                try {
                    HighFunctionDBUtil.updateDBVariable(goal, applied, type, SourceType.USER_DEFINED);
                } catch (Exception error) {
                    throw new Failure(409, "the storage cannot be named as one: " + error.getMessage()
                        + " — nothing was changed");
                }
                requireParametersKept(function, parametersBefore, "naming " + storage);
                decompiled.remove(function.getEntryPoint());
                HighFunction after = decompile(function).getHighFunction();
                if (after != null) {
                    Iterator<HighSymbol> now = after.getLocalSymbolMap().getSymbols();
                    while (now.hasNext()) {
                        HighSymbol symbol = now.next();
                        if (symbol.isParameter() || !symbol.getName().equals(applied)) continue;
                        where = symbol.getStorage().toString();
                        break;
                    }
                }
            }
            // Every use has to read by the name now. One left unnamed on the
            // slot means the storage was split, not named, and the call is
            // refused rather than answered as applied.
            if (type != null) requireTypeTaken(function, applied, type);
            DecompileResults afterResults = decompile(function);
            HighFunction after = afterResults == null ? null : afterResults.getHighFunction();
            if (after == null) throw stoppedDecompiling(afterResults, applied, storage, null);
            java.util.List<String> left = new java.util.ArrayList<>();
            String nowStorage = storage;
            if (after != null) {
                Iterator<HighSymbol> now = after.getLocalSymbolMap().getSymbols();
                while (now.hasNext()) {
                    HighSymbol symbol = now.next();
                    if (symbol.isParameter()) continue;
                    if (symbol instanceof ghidra.program.model.pcode.EquateSymbol) continue;
                    String at = symbol.getStorage().toString();
                    if (at.equals(where)) nowStorage = at;
                    if (!at.equals(storage) && !at.equals(where)) continue;
                    if (!symbol.getName().equals(applied)) left.add(symbol.getName());
                }
            }
            if (!left.isEmpty()) {
                throw new Failure(409, "the storage " + storage + " is still read by "
                    + String.join(", ", left) + " under other names; nothing was changed");
            }
            JsonObject answer = identity();
            answer.addProperty("function", hex(function.getEntryPoint()));
            answer.addProperty("name", applied);
            answer.addProperty("storage", nowStorage);
            answer.addProperty("storage_unchanged", nowStorage.equals(storage));
            answer.add("symbols", reported);
            answer.addProperty("applied", true);
            if (sharedBefore != null) {
                JsonArray removed = localsRemoved(function, sharedBefore, applied);
                if (removed.size() > 0) answer.add("locals_removed", removed);
            }
            return answer;
        }
        HighSymbol match = null;
        // A value set apart from the named variable it was merged into: that
        // variable keeps its name over the rest, as it should.
        boolean takenFromHolder = false;
        // One value of an unnamed temporary that holds several (`tempPieces`),
        // asked for by where it is written: named on its own hash.
        ghidra.program.model.pcode.Varnode piece = null;
        Address pieceAt = null;
        Iterator<HighSymbol> symbols = high.getLocalSymbolMap().getSymbols();
        while (symbols.hasNext()) {
            HighSymbol symbol = symbols.next();
            if (symbol instanceof ghidra.program.model.pcode.EquateSymbol) continue;
            boolean fits;
            ghidra.program.model.pcode.Varnode value = null;
            Address valueAt = null;
            if (ordinal != null) {
                fits = symbol.isParameter() && symbol.getCategoryIndex() == ordinal;
            } else {
                // A first use, when given, has to match whatever the variable is:
                // a parameter shares its register with locals of the body.
                fits = symbol.getStorage().toString().equals(storage)
                    && (firstUse == null
                        || (symbol.getPCAddress() != null && hex(symbol.getPCAddress()).equalsIgnoreCase(firstUse)));
                // A temporary holding several values is asked for by one of
                // them, its own start included: that value is the one named.
                // Any value of a web (joined values) asks for the web.
                TempWebs webs = firstUse != null && symbol.getStorage().toString().equals(storage)
                    ? tempWebs(high, symbol) : null;
                if (webs != null && !webs.startOf().isEmpty()) {
                    Address start = null;
                    for (java.util.Map.Entry<Address, Address> each : webs.startOf().entrySet()) {
                        if (hex(each.getKey()).equalsIgnoreCase(firstUse)) start = each.getValue();
                    }
                    if (webs.starts().size() >= 2) {
                        fits = start != null;
                        value = start == null ? null : webs.starts().get(start);
                        valueAt = start;
                    } else if (start != null) {
                        fits = true;
                    }
                }
            }
            if (!fits) continue;
            if (match == null) {
                piece = value;
                pieceAt = valueAt;
            }
            if (match != null) {
                // Two decompiler pieces can share a storage and a first use —
                // one byte read twice, say. A function holds one variable per
                // storage, so no argument here can single one of them out; the
                // refusal says that instead of asking for a first_use that was
                // given.
                throw new Failure(409, firstUse == null
                    ? "several variables are stored in " + storage + "; give first_use"
                    : "several variables in " + function.getName() + " share the storage " + storage
                        + " and the first use " + firstUse
                        + "; Ghidra holds one variable per storage, so they cannot be named apart"
                        + " — say what each is in the plate comment");
            }
            match = symbol;
        }
        if (match == null && storage != null && storage.startsWith("HASH:") && firstUse != null) {
            // A value of a temporary listed with others (`tempPieces`) that
            // the decompiler joined to one named earlier in the same batch:
            // it is that variable now, and its name is the one it shows.
            HighSymbol holder = valueHolder(high, firstUse);
            // A value the decompiler only merged by type (`valueWebs`) is
            // not bound to the holder: a name of its own sets it apart on its
            // own hash, its type locked, as a listed value of the unnamed
            // temporary is. A value of the holder's own web is the holder,
            // renamed as a whole (issue d132224e).
            TempWebs holderWebs = holder == null || placeholder(holder.getName()) ? null
                : valueWebs(high, holder.getHighVariable());
            Address valueStart = null;
            if (holderWebs != null) {
                for (java.util.Map.Entry<Address, Address> each : holderWebs.startOf().entrySet()) {
                    if (hex(each.getKey()).equalsIgnoreCase(firstUse)) valueStart = each.getValue();
                }
            }
            Address holderStart = holderWebs == null || holder.getPCAddress() == null ? null
                : holderWebs.startOf().get(holder.getPCAddress());
            if (name != null && valueStart != null && !name.equals(holder.getName())) {
                match = holder;
                if (holderStart != null && !holderStart.equals(valueStart)) {
                    piece = holderWebs.starts().get(valueStart);
                    pieceAt = valueStart;
                    takenFromHolder = true;
                }
            } else if (holder != null && !placeholder(holder.getName())) {
                if (name != null && !name.equals(holder.getName())) {
                    throw new Failure(409, "the value written at " + firstUse + " is part of " + holder.getName()
                        + " (" + holder.getStorage() + ") now: the decompiler joined it to that variable when it was"
                        + " named, so it cannot take a name of its own. Nothing was changed");
                }
                JsonObject answer = identity();
                answer.addProperty("function", hex(function.getEntryPoint()));
                answer.addProperty("name", holder.getName());
                answer.addProperty("storage", holder.getStorage().toString());
                answer.addProperty("first_use", firstUse);
                answer.addProperty("joined", true);
                answer.addProperty("unchanged", true);
                if (type == null) return answer;
                // A type for it goes the way a named one's does: on the
                // variable, by Ghidra's own commit, not on a table entry the
                // decompiler reads as one copy's (follow-up to 1df1ef78).
                match = holder;
            }
        }
        if (match == null) {
            // A variable the decompiler no longer shows — left behind by a
            // retyping — still sits in the function's table and holds its
            // name. The refusal of a rename names it; the table is where the
            // rename of it lands, so the name can be freed.
            // A `first_use` has to be the variable's own: a storage alone would
            // hand a register's name to whichever local or parameter comes
            // first, and answer as if that had been asked for.
            ghidra.program.model.listing.Variable stale = null;
            if (storage != null) {
                java.util.List<ghidra.program.model.listing.Variable> onStorage = new java.util.ArrayList<>();
                for (ghidra.program.model.listing.Variable variable : function.getLocalVariables()) {
                    if (!variable.getVariableStorage().toString().equals(storage)) continue;
                    if (firstUse == null || firstUseOf(function, variable).equalsIgnoreCase(firstUse)) onStorage.add(variable);
                }
                if (onStorage.size() > 1) {
                    throw new Failure(409, "several variables are stored in " + storage + "; give first_use: "
                        + candidates(function, high, storage));
                }
                if (!onStorage.isEmpty()) stale = onStorage.get(0);
                if (stale == null && firstUse == null) {
                    for (Parameter parameter : function.getParameters()) {
                        if (parameter.getVariableStorage().toString().equals(storage)) { stale = parameter; break; }
                    }
                }
            }
            if (stale == null) {
                throw new Failure(404, firstUse == null || storage == null
                    ? "no such variable in " + function.getName()
                    : "no variable in " + function.getName() + " is stored in " + storage + " with the first use "
                        + firstUse + "; nothing was changed. A retype can merge or move locals: "
                        + candidates(function, high, storage));
            }
            try {
                if (name != null) stale.setName(name, SourceType.USER_DEFINED);
                if (type != null) stale.setDataType(type, SourceType.USER_DEFINED);
            } catch (Exception error) {
                throw new Failure(400, error.getMessage() + holderOf(name != null ? name : stale.getName(), function));
            }
            if (type != null) requireTypeTaken(function, stale.getName(), type);
            decompiled.remove(function.getEntryPoint());
            JsonObject answer = identity();
            answer.addProperty("function", hex(function.getEntryPoint()));
            answer.addProperty("name", stale.getName());
            answer.addProperty("storage", stale.getVariableStorage().toString());
            answer.addProperty("first_use", stale instanceof Parameter ? null : firstUseOf(function, stale));
            answer.addProperty("parameter", stale instanceof Parameter);
            // Found in the table, not among the decompiler's symbols as asked:
            // whether the C shows it is what the decompiler says now, after the
            // rename — a first use read differently can land here on a
            // variable the C prints, and `stale` would then be a false alarm.
            answer.addProperty("stale", !decompilerShows(function, stale.getName()));
            return answer;
        }
        // A type the variable already has is no change. Given anyway, it locks
        // the type on one piece of a register the decompiler had merged: with
        // a tail call's status also in EAX, the name then lands on the status
        // (issue 537ef101). The name alone keeps the pieces together.
        // The same type means the same name too: UINT64 over Ghidra's own
        // ulonglong is a change the C prints, and was dropped under an ok
        // (issue 57972088). What is dropped is said: `type_unchanged`.
        String typeUnchanged = null;
        if (type != null && match.getDataType() != null && sameNamedType(match.getDataType(), type)) {
            // Recorded is not used: the program can hold the type on a symbol
            // the decompiler prints with a placeholder and a warning. Answered
            // as unchanged, a review would read the placeholder as typed.
            if (typeWarning(results, match.getName())) {
                throw new Failure(409, "the program records the type " + type.getDisplayName() + " for "
                    + match.getName() + ", but the decompiler does not use it: its C says \"WARNING: Unable to use type"
                    + " for symbol " + match.getName() + "\" and keeps a placeholder type. Nothing was changed;"
                    + " ghidra_function_locals_reset with `names` lets the variable go, then type the value it comes from");
            }
            typeUnchanged = match.getDataType().getDisplayName();
            type = null;
            if (name == null) {
                JsonObject answer = identity();
                answer.addProperty("function", hex(function.getEntryPoint()));
                answer.addProperty("name", match.getName());
                answer.addProperty("storage", match.getStorage().toString());
                Address first = match.getPCAddress();
                answer.addProperty("first_use", first == null ? null : hex(first));
                answer.addProperty("parameter", match.isParameter());
                answer.addProperty("unchanged", true);
                return answer;
            }
        }
        String unnameable = unnameableReason(match);
        if (unnameable != null) {
            throw new Failure(409, match.getName() + " (" + match.getStorage() + (match.getPCAddress() == null ? ""
                : " at " + hex(match.getPCAddress())) + ") cannot be named: " + unnameable + ". Nothing was changed");
        }
        String applied = name != null ? name : match.getName();
        String asked = match.getName();
        String askedStorage = match.getStorage().toString();
        java.util.Set<String> localsBefore = type != null ? storedLocals(function) : null;
        // Counted before the write: it gives the symbol its new key in place.
        Address askedFirstUse = piece != null ? pieceAt : match.getPCAddress();
        boolean byPlace = askedFirstUse != null && !match.isNameLocked();
        int unnamedBefore = byPlace ? unnamedAt(high, askedStorage, askedFirstUse, applied) : 0;
        java.util.Map<String, String> namedBefore = userNamedLocals(function);
        java.util.Set<String> shownBefore = new java.util.HashSet<>();
        for (Iterator<HighSymbol> shown = high.getLocalSymbolMap().getSymbols(); shown.hasNext(); ) {
            shownBefore.add(shown.next().getName());
        }
        java.util.List<String> parametersBefore = parameterPlaces(function);
        try {
            // A value's own type goes with a name alone: unlocked, the
            // decompiler merges it by type with the values it was listed
            // apart from, under whichever name it meets first (issue d132224e).
            if (piece != null) nameTempPiece(function, high, piece, applied, type != null ? type : match.getDataType());
            else if (!nameInsideParameter(function, high, match, applied, type)) {
                HighFunctionDBUtil.updateDBVariable(match, applied, type, SourceType.USER_DEFINED);
            }
        } catch (NullPointerException error) {
            // Ghidra's own state, not the request: never a Java message for
            // the caller (issue 29280951).
            throw new Failure(409, "Ghidra could not name " + asked + " (" + askedStorage
                + (askedFirstUse == null ? "" : " at " + hex(askedFirstUse)) + "): the decompiler holds no variable"
                + " it can keep the name on. Nothing was changed; say what it is in an eol comment");
        } catch (Failure refused) {
            throw refused;
        } catch (Exception error) {
            throw new Failure(400, error.getMessage() + holderOf(applied, function));
        }
        requireParametersKept(function, parametersBefore,
            "naming " + askedStorage + (askedFirstUse == null ? "" : " at " + hex(askedFirstUse)));
        // Ghidra holds one variable per register at a first use: naming a
        // pair (EDX:4,EAX:4) drops a name on its piece (EDX:4) there, and the
        // other way round (issue 60431b90). A name the write took away is
        // refused, and the transaction rolls back.
        // A stack slot typed as the whole buffer takes in the slots that lie
        // wholly inside its new extent: they are its fields now, and are
        // answered as `absorbed` (issue aff3367c). A slot it only partly
        // covers is still a name the write took away.
        java.util.Map<String, String> namedAfter = userNamedLocals(function);
        java.util.List<String> dropped = new java.util.ArrayList<>();
        JsonArray absorbed = new JsonArray(), replaced = new JsonArray();
        boolean stackWrite = match.getStorage().isStackStorage();
        long extentStart = stackWrite ? match.getStorage().getStackOffset() : 0;
        long extentEnd = extentStart + (type != null ? type.getLength() : match.getStorage().size());
        java.util.regex.Pattern stackSlot = java.util.regex.Pattern.compile("Stack\\[(-?)0x([0-9a-fA-F]+)\\]:(\\d+) @ .*");
        for (java.util.Map.Entry<String, String> before : namedBefore.entrySet()) {
            if (before.getKey().equals(asked) || before.getKey().equals(applied)) continue;
            if (namedAfter.containsKey(before.getKey())) continue;
            java.util.regex.Matcher slot = stackSlot.matcher(before.getValue());
            if (stackWrite && slot.matches()) {
                long start = Long.parseLong(slot.group(2), 16) * (slot.group(1).isEmpty() ? 1 : -1);
                long end = start + Long.parseLong(slot.group(3));
                if (start >= extentStart && end <= extentEnd) {
                    JsonObject item = new JsonObject();
                    item.addProperty("name", before.getKey());
                    item.addProperty("storage", before.getValue().substring(0, before.getValue().indexOf(" @ ")));
                    absorbed.add(item);
                    continue;
                }
            }
            // A name a retype left in the function's table, which its C no
            // longer shows, gives way to the local that took its place
            // (issue 56a8c916); it is answered, so nothing goes unsaid.
            if (!stackWrite && !shownBefore.contains(before.getKey())) {
                JsonObject item = new JsonObject();
                item.addProperty("name", before.getKey());
                item.addProperty("storage", before.getValue());
                replaced.add(item);
                continue;
            }
            dropped.add(before.getKey() + " (" + before.getValue() + ")");
        }
        if (!dropped.isEmpty()) {
            String where = "naming " + askedStorage + (askedFirstUse == null ? "" : " at " + hex(askedFirstUse));
            throw new Failure(409, stackWrite
                ? where + " would drop " + String.join(", ", dropped) + ": the new extent [" + signedHex(extentStart)
                    + ", " + signedHex(extentEnd) + ") covers these stack slots only in part, so they cannot stay"
                    + " and cannot become its fields. Nothing was changed; give the buffer a type that ends where"
                    + " a slot ends, or let the slot go with ghidra_function_locals_reset first"
                : where + " would drop " + String.join(", ", dropped) + ": Ghidra holds one variable per register at a"
                    + " first use, so a register pair and its piece there cannot both be named. Nothing was changed;"
                    + " name one of them and say what the other is in an eol comment");
        }
        if (type != null) requireTypeTaken(function, applied, type);
        // The storage as it is now: a decompiler temporary becomes HASH:… once
        // it is named, and that is what names it from here on.
        decompiled.remove(function.getEntryPoint());
        JsonObject answer = identity();
        answer.addProperty("function", hex(function.getEntryPoint()));
        answer.addProperty("name", applied);
        if (typeUnchanged != null) answer.addProperty("type_unchanged", typeUnchanged);
        if (absorbed.size() > 0) answer.add("absorbed", absorbed);
        if (replaced.size() > 0) answer.add("replaced_hidden", replaced);
        if (localsBefore != null) {
            JsonArray removed = localsRemoved(function, localsBefore, applied);
            if (removed.size() > 0) answer.add("locals_removed", removed);
        }
        DecompileResults afterResults = decompile(function);
        HighFunction after = afterResults == null ? null : afterResults.getHighFunction();
        if (after == null) throw stoppedDecompiling(afterResults, applied, askedStorage, askedFirstUse);
        if (after != null) {
            // The decompiler can leave a name out again, as it does for an
            // `in_` value read before this function writes it: not applied.
            boolean taken = false;
            for (Iterator<HighSymbol> scan = after.getLocalSymbolMap().getSymbols(); scan.hasNext(); ) {
                if (scan.next().getName().equals(applied)) { taken = true; break; }
            }
            // A symbol in the map is not a name in the C: one committed on a
            // hash no varnode of this decompile has — a zero-hash temporary's
            // — sits in the map with nothing printed under it, and the C keeps
            // the placeholder (issue bf1f1b38).
            if (taken && afterResults.getDecompiledFunction() != null) {
                // Comments out first: a plate can name the variable it is about.
                String c = afterResults.getDecompiledFunction().getC();
                c = c == null ? "" : c.replaceAll("(?s)/\\*.*?\\*/", " ").replaceAll("//[^\\n]*", " ");
                taken = java.util.regex.Pattern.compile("(?<![A-Za-z0-9_])" + java.util.regex.Pattern.quote(applied)
                    + "(?![A-Za-z0-9_])").matcher(c == null ? "" : c).find();
            }
            if (!taken) {
                // A frame slot the decompiler keeps no name on is its piece
                // from here on, not a local left to name (issue 025eb415):
                // recorded once the refused change is rolled back.
                boolean frameSlot = askedStorage.startsWith("Stack[-") && askedFirstUse != null && placeholder(asked);
                if (frameSlot) refusedSlot = new Object[] {askedFirstUse, askedStorage};
                throw new Failure(409, "the decompiler did not keep the name " + applied + " on " + match.getName()
                    + " (" + match.getStorage() + "); nothing was changed — say what it is in a comment"
                    + (frameSlot ? ". The slot no longer counts as a local left to name" : ""));
            }
            // The name can land on another symbol: a zero hash gives Ghidra
            // nothing of its own to commit against, and the symbol stored at
            // that first use takes it. The one asked for then still shows.
            // A name of the decompiler's own with a first use is told by its
            // storage and that first use, never by its name: the decompiler
            // numbers its temporaries afresh, so naming uVar1 makes uVar2 the
            // new uVar1, and extraout_ECX_00 the new extraout_ECX (issue
            // 90a63322). What counts there is whether one fewer unnamed symbol
            // sits on that storage at that first use. A name a review gave,
            // and a stack local named by its offset, keep their names, and
            // are told by them.
            if (!applied.equals(asked) && !takenFromHolder) {
                String holder = null;
                boolean still = byPlace
                    ? unnamedAt(after, askedStorage, askedFirstUse, applied) >= unnamedBefore
                    : false;
                for (Iterator<HighSymbol> scan = after.getLocalSymbolMap().getSymbols(); scan.hasNext(); ) {
                    HighSymbol symbol = scan.next();
                    if (!byPlace && symbol.getName().equals(asked) && symbol.getStorage().toString().equals(askedStorage)) {
                        still = true;
                    }
                    if (symbol.getName().equals(applied)) {
                        Address held = symbol.getPCAddress();
                        holder = symbol.getStorage() + (held == null ? "" : " at " + hex(held));
                    }
                }
                if (still) {
                    // The holder's storage is the hash of the variable the name
                    // went to; the write is undone, so it exists no more and
                    // naming it again finds nothing (issue 90a63322).
                    throw new Failure(409, "the name " + applied + " landed on another variable (" + holder + "), not on "
                        + asked + " (" + askedStorage + "). The write was undone, so nothing was changed, and that "
                        + "storage was made by the write itself: it does not exist now, and naming it finds nothing. "
                        + "This can depend on the order: name the function's other "
                        + "variables and try again, and only if it is still refused say what " + asked + " is in a comment");
                }
            }
            Iterator<HighSymbol> now = after.getLocalSymbolMap().getSymbols();
            while (now.hasNext()) {
                HighSymbol symbol = now.next();
                if (!symbol.getName().equals(applied)) continue;
                answer.addProperty("storage", symbol.getStorage().toString());
                Address first = symbol.getPCAddress();
                answer.addProperty("first_use", first == null ? null : hex(first));
                answer.addProperty("parameter", symbol.isParameter());
                // The type it holds now, so an ok can be read back in the answer itself.
                if (symbol.getDataType() != null) answer.addProperty("type", symbol.getDataType().getDisplayName());
            }
        }
        return answer;
    }

    /**
     * The refusal of a name the function no longer decompiles with: two names
     * on values the decompiler joins into one variable stop it ("Symbols …
     * assigned to the same variable"). Answered as applied, every later write
     * in the function failed (issue 3da5af2b); refused, it rolls back.
     */
    private Failure stoppedDecompiling(DecompileResults results, String name, String storage, Address firstUse) {
        String why = results == null ? null : results.getErrorMessage();
        return new Failure(409, "with the name " + name + " on " + storage
            + (firstUse == null ? "" : " at " + hex(firstUse)) + " the function does not decompile"
            + (why == null || why.isBlank() ? "" : ": " + why.trim())
            + ". Nothing was changed. If the decompiler says two names are on the same variable, it joins the two values:"
            + " keep the name the first one has and say what this one is in an eol comment");
    }

    /**
     * The decompiler can decline a type it was given: the symbol stays as it
     * was, and an unusable one is left in the program with a warning at the top
     * of the C. Answered as applied, that would be a success with no effect, so
     * the call is refused here and its transaction rolls all of it back.
     */
    private void requireTypeTaken(Function function, String name, DataType type) throws Failure {
        decompiled.remove(function.getEntryPoint());
        DecompileResults results = decompile(function);
        HighFunction high = results == null ? null : results.getHighFunction();
        DataType now = null;
        HighSymbol held = null;
        if (high != null) {
            Iterator<HighSymbol> symbols = high.getLocalSymbolMap().getSymbols();
            while (symbols.hasNext()) {
                HighSymbol symbol = symbols.next();
                if (symbol.getName().equals(name)) { now = symbol.getDataType(); held = symbol; break; }
            }
        }
        // The symbol can report the type it was given while the decompiler
        // could not use it: a zero-hash temporary holds it in the program, and
        // the C warns and keeps its placeholder (issue 7ed6937e). The warning
        // decides as much as the type does.
        boolean warned = typeWarning(results, name);
        boolean declined = warned || (now != null && !sameType(now, type));
        // The answer below rolls back: what was just decompiled is of the
        // program as it will no longer be.
        decompiled.remove(function.getEntryPoint());
        if (declined) {
            throw new Failure(409, "the decompiler did not take the type " + type.getDisplayName() + " for " + name
                + (warned ? ": its C says \"WARNING: Unable to use type for symbol " + name + "\" and keeps a placeholder type"
                    : now == null ? "" : ": it still reads as " + now.getDisplayName())
                + " — nothing was changed; " + typeSourceHint(held, name));
        }
    }

    /**
     * Why a local the decompiler shows cannot be named, or null when it can
     * (issue 29280951). A temporary the decompiler maps only after its types
     * are settled — a value merged from several definitions, say — gets the
     * hash 0 and no variable: a name has no varnode to be keyed by, cannot be
     * found again by the next decompile, and Ghidra's rename dies on it.
     */
    static String unnameableReason(HighSymbol symbol) {
        if (symbol == null || symbol.getHighVariable() != null) return null;
        ghidra.program.model.listing.VariableStorage storage = symbol.getStorage();
        if (storage == null || !(storage.isHashStorage() || storage.isUniqueStorage())) return null;
        Address first = symbol.getPCAddress();
        return "the decompiler gives this local no storage it can keep (" + storage
            + ", a temporary with no variable behind it), so a name cannot stick to it — say what it is in an eol"
            + " comment" + (first == null ? "" : " at " + hex(first)) + ", or type or name the value it is computed from";
    }

    /**
     * Where a value whose own type the decompiler refuses comes from, said as
     * what to type instead (issue c223d7e0). The warning is the decompiler's
     * late mapping of a hash symbol: the temporary it names only exists after
     * the types are settled, so a type on its hash can never take, and the
     * type has to sit on the value that defines it.
     */
    static String typeSourceHint(HighSymbol symbol, String name) {
        String fallback = "type the value it comes from, or say in a comment what it is";
        if (symbol == null) return fallback;
        ghidra.program.model.pcode.HighVariable variable = symbol.getHighVariable();
        ghidra.program.model.pcode.Varnode rep = variable == null ? null : variable.getRepresentative();
        ghidra.program.model.pcode.PcodeOp def = rep == null ? null : rep.getDef();
        if (def == null) return fallback;
        String at = def.getSeqnum() == null ? "" : " at " + hex(def.getSeqnum().getTarget());
        String prefix = "the decompiler only finds " + name + " after its types are settled, so a type on it cannot take. ";
        switch (def.getOpcode()) {
            case ghidra.program.model.pcode.PcodeOp.CALL: {
                ghidra.program.model.pcode.Varnode target = def.getInput(0);
                String callee = target == null ? "the callee" : hex(target.getAddress());
                return prefix + "It is the return value of the call" + at + " to " + callee
                    + ": type that function's return instead";
            }
            case ghidra.program.model.pcode.PcodeOp.CALLIND:
                return prefix + "It is the return value of the indirect call" + at
                    + ": type the return of the function pointer called there instead";
            case ghidra.program.model.pcode.PcodeOp.LOAD:
                return prefix + "It is read from memory" + at
                    + ": type the pointer it is read through (or the field it is read from) instead";
            case ghidra.program.model.pcode.PcodeOp.COPY:
            case ghidra.program.model.pcode.PcodeOp.CAST:
            case ghidra.program.model.pcode.PcodeOp.INT_ZEXT:
            case ghidra.program.model.pcode.PcodeOp.INT_SEXT:
            case ghidra.program.model.pcode.PcodeOp.SUBPIECE: {
                ghidra.program.model.pcode.HighVariable source = def.getInput(0) == null ? null : def.getInput(0).getHigh();
                String from = source == null || source.getName() == null ? "its source" : source.getName();
                return prefix + "It is " + def.getMnemonic() + " of " + from + at + ": type " + from + " instead";
            }
            default:
                return prefix + "It is computed" + at + " (" + def.getMnemonic()
                    + "), with no variable or call of its own to type: say in a comment what it is";
        }
    }

    /** Whether the decompiled C says it could not use the type recorded for `name`. */
    private static boolean typeWarning(DecompileResults results, String name) {
        var c = results == null ? null : results.getDecompiledFunction();
        return c != null && java.util.regex.Pattern.compile(
            "Unable to use type for symbol " + java.util.regex.Pattern.quote(name) + "(?![A-Za-z0-9_])").matcher(c.getC()).find();
    }

    /**
     * How many symbols other than `name` the decompiled function holds on
     * `storage` with the first use `firstUse` and a name of the decompiler's
     * own — the temporaries a rename there is meant to take one from.
     */
    private static int unnamedAt(HighFunction high, String storage, Address firstUse, String name) {
        int count = 0;
        for (Iterator<HighSymbol> scan = high.getLocalSymbolMap().getSymbols(); scan.hasNext(); ) {
            HighSymbol symbol = scan.next();
            if (symbol.isParameter() || symbol.getName().equals(name)) continue;
            if (!symbol.getStorage().toString().equals(storage)) continue;
            boolean there = firstUse == null ? symbol.getPCAddress() == null : firstUse.equals(symbol.getPCAddress());
            // A temporary holding several values is there at each of their starts.
            if (!there && firstUse != null) there = tempPieces(high, symbol).containsKey(firstUse);
            if (!there) continue;
            if (!symbol.isNameLocked()) count++;
        }
        return count;
    }

    /**
     * The values one unnamed decompiler temporary holds, by the address each
     * is written at, when it holds more than one. The decompiler gives such a
     * temporary no hash of its own (`HASH:00000000:1`) and one symbol over
     * values it merged — each read of a port in a read-modify-write — and
     * naming the symbol names one of them. Each value's address is where its
     * own hash places it, which is where it is written: it stays the same as
     * the others are named, so it tells one value from the next across a
     * batch. A value with no hash of its own is left out. Empty for anything
     * else.
     */
    private static java.util.TreeMap<Address, ghidra.program.model.pcode.Varnode> tempPieces(
            HighFunction high, HighSymbol symbol) {
        java.util.TreeMap<Address, ghidra.program.model.pcode.Varnode> pieces = tempWebs(high, symbol).starts();
        if (pieces.size() < 2) pieces.clear();
        return pieces;
    }

    /**
     * An unnamed zero-hash temporary's values, by web: `starts` holds each
     * web's first value by its address, `startOf` maps every value's address
     * to its web's start. Empty for anything else.
     */
    private record TempWebs(java.util.TreeMap<Address, ghidra.program.model.pcode.Varnode> starts,
                            java.util.Map<Address, Address> startOf) {}

    private static TempWebs tempWebs(HighFunction high, HighSymbol symbol) {
        java.util.TreeMap<Address, ghidra.program.model.pcode.Varnode> pieces = new java.util.TreeMap<>();
        java.util.Map<Address, Address> startOf = new java.util.HashMap<>();
        TempWebs none = new TempWebs(pieces, startOf);
        if (high == null || symbol.isParameter() || symbol.isNameLocked()) return none;
        ghidra.program.model.listing.VariableStorage storage = symbol.getStorage();
        if (!storage.isHashStorage() || storage.getFirstVarnode().getOffset() != 0) return none;
        return valueWebs(high, symbol.getHighVariable());
    }

    /**
     * The webs of one decompiler variable's values, as `tempWebs` tells them,
     * for any variable: values in different webs of one variable are there
     * only because the decompiler merges unrelated temporaries of one type
     * whose lives do not overlap (its merge by data type, issue d132224e).
     * Such a merge is not required, and the decompiler does not weigh names
     * in it: a value named on its own hash stays apart only with its type
     * locked; named alone, it takes in every value of its type it may, and a
     * second name on one of them loses to the first.
     */
    private static TempWebs valueWebs(HighFunction high, ghidra.program.model.pcode.HighVariable variable) {
        java.util.TreeMap<Address, ghidra.program.model.pcode.Varnode> pieces = new java.util.TreeMap<>();
        java.util.Map<Address, Address> startOf = new java.util.HashMap<>();
        TempWebs none = new TempWebs(pieces, startOf);
        if (variable == null || variable.getInstances() == null) return none;
        // Values that meet at a join (a MULTIEQUAL or INDIRECT whose result
        // is the same variable) are one variable in the C — `x = A;` on one
        // path, `x = B;` on the other, then a read of x — and the decompiler
        // puts them back together however they are named (issue 1df1ef78).
        // Such a web is one piece, listed at its first value.
        ghidra.program.model.pcode.Varnode[] values = variable.getInstances();
        java.util.Map<ghidra.program.model.pcode.Varnode, Integer> index = new java.util.IdentityHashMap<>();
        for (int i = 0; i < values.length; i++) index.put(values[i], i);
        int[] web = new int[values.length];
        for (int i = 0; i < web.length; i++) web[i] = i;
        java.util.function.IntUnaryOperator root = i -> { while (web[i] != i) i = web[i]; return i; };
        for (int i = 0; i < values.length; i++) {
            ghidra.program.model.pcode.PcodeOp def = values[i].getDef();
            if (def == null || (def.getOpcode() != ghidra.program.model.pcode.PcodeOp.MULTIEQUAL
                    && def.getOpcode() != ghidra.program.model.pcode.PcodeOp.INDIRECT)) continue;
            for (ghidra.program.model.pcode.Varnode input : def.getInputs()) {
                Integer j = index.get(input);
                if (j != null) web[root.applyAsInt(j)] = root.applyAsInt(i);
            }
        }
        java.util.Map<Integer, Address> webStart = new java.util.HashMap<>();
        java.util.Map<Address, Integer> valueWeb = new java.util.HashMap<>();
        for (int i = 0; i < values.length; i++) {
            ghidra.program.model.pcode.Varnode value = values[i];
            ghidra.program.model.pcode.PcodeOp def = value.getDef();
            if (def == null || def.getOpcode() == ghidra.program.model.pcode.PcodeOp.MULTIEQUAL
                    || def.getOpcode() == ghidra.program.model.pcode.PcodeOp.INDIRECT) continue;
            ghidra.program.model.pcode.DynamicHash hash = new ghidra.program.model.pcode.DynamicHash(value, high);
            if (hash.getHash() == 0 || hash.getAddress() == null) continue;
            int w = root.applyAsInt(i);
            valueWeb.put(hash.getAddress(), w);
            Address held = webStart.get(w);
            if (held != null && held.compareTo(hash.getAddress()) <= 0) continue;
            if (held != null) pieces.remove(held);
            webStart.put(w, hash.getAddress());
            pieces.put(hash.getAddress(), value);
        }
        for (java.util.Map.Entry<Address, Integer> each : valueWeb.entrySet()) {
            startOf.put(each.getKey(), webStart.get(each.getValue()));
        }
        return none;
    }

    /** The local symbol whose variable holds a value written at `at` (by its own hash's address). */
    private static HighSymbol valueHolder(HighFunction high, String at) {
        for (Iterator<HighSymbol> scan = high.getLocalSymbolMap().getSymbols(); scan.hasNext(); ) {
            HighSymbol symbol = scan.next();
            if (symbol.isParameter() || symbol.getHighVariable() == null) continue;
            if (symbol.getHighVariable().getInstances() == null) continue;
            for (ghidra.program.model.pcode.Varnode value : symbol.getHighVariable().getInstances()) {
                if (value.getDef() == null) continue;
                ghidra.program.model.pcode.DynamicHash hash = new ghidra.program.model.pcode.DynamicHash(value, high);
                if (hash.getAddress() != null && hex(hash.getAddress()).equalsIgnoreCase(at)) return symbol;
            }
        }
        return null;
    }

    /**
     * Names one value of a temporary that holds several (`tempPieces`): a
     * local on that value's own hash, at the address it is written — what
     * Ghidra commits for a temporary it names, but for the value asked for
     * rather than the one the decompiler took to stand for them all.
     */
    private void nameTempPiece(Function function, HighFunction high, ghidra.program.model.pcode.Varnode piece,
                               String name, DataType type) throws Exception {
        ghidra.program.model.pcode.DynamicHash hash = new ghidra.program.model.pcode.DynamicHash(piece, high);
        DataType held = type != null ? type : ghidra.program.model.data.Undefined.getUndefinedDataType(piece.getSize());
        held = held.clone(program.getDataTypeManager());
        if (held.getLength() != piece.getSize()) {
            throw new Failure(400, "the value is " + piece.getSize() + " bytes and " + held.getDisplayName() + " is "
                + held.getLength() + ": a temporary's size cannot change. Nothing was changed");
        }
        ghidra.program.model.listing.VariableStorage storage = new ghidra.program.model.listing.VariableStorage(
            program, ghidra.program.model.address.AddressSpace.HASH_SPACE.getAddress(hash.getHash()), piece.getSize());
        int offset = (int) hash.getAddress().subtract(function.getEntryPoint());
        function.addLocalVariable(new ghidra.program.model.listing.LocalVariableImpl(name, offset, held, storage, program),
                                  SourceType.USER_DEFINED);
    }

    /** The same type by the name the C prints as well as by its layout. */
    private static boolean sameNamedType(DataType a, DataType b) {
        return a.isEquivalent(b) && a.getDisplayName().equals(b.getDisplayName());
    }

    private static boolean sameType(DataType a, DataType b) {
        return a.isEquivalent(b) || stripTypedef(a).isEquivalent(stripTypedef(b));
    }

    private static DataType stripTypedef(DataType type) {
        return type instanceof ghidra.program.model.data.TypeDef def ? def.getBaseDataType() : type;
    }

    /**
     * An inline function-pointer parameter, `BOOLEAN (**Table)(void)`, comes
     * out of Ghidra's parser as a function type named after the parameter —
     * `Table * * Table`, and a program type `/functions/Table` that collides
     * with any other `Table` (issue 25962cd2). Its function type is named
     * after the function and the parameter instead, as a structure's member is
     * after the structure and the field.
     */
    private void nameFunctionPointerParameters(FunctionDefinitionDataType signature, String function) {
        ghidra.program.model.data.ParameterDefinition[] parameters = signature.getArguments();
        boolean changed = false;
        for (ghidra.program.model.data.ParameterDefinition parameter : parameters) {
            int depth = 0;
            DataType inner = parameter.getDataType();
            while (inner instanceof ghidra.program.model.data.Pointer pointer && pointer.getDataType() != null) {
                inner = pointer.getDataType();
                depth++;
            }
            if (depth == 0 || !(inner instanceof ghidra.program.model.data.FunctionDefinition definition)
                || parameter.getName() == null || !definition.getName().equals(parameter.getName())) continue;
            DataType copy = definition.copy(program.getDataTypeManager());
            try {
                copy.setName(function + "_" + parameter.getName());
            } catch (Exception error) {
                continue;
            }
            DataType wrapped = program.getDataTypeManager().resolve(copy, DataTypeConflictHandler.REPLACE_HANDLER);
            for (int level = 0; level < depth; level++) {
                wrapped = new ghidra.program.model.data.PointerDataType(wrapped, program.getDataTypeManager());
            }
            parameter.setDataType(wrapped);
            changed = true;
        }
        if (changed) signature.setArguments(parameters);
    }

    private JsonObject setSignature(JsonObject body) throws Exception {
        Function function = functionAt(required(body, "address"));
        String nameBefore = function.getName();
        // A thunk has no prototype of its own: Ghidra keeps one, the target's,
        // so a signature given to the thunk is the target's too. The answer
        // names the target and its prototype before, so the change is not silent.
        Function target = function.isThunk() ? function.getThunkedFunction(true) : null;
        String targetBefore = target == null ? null : target.getPrototypeString(false, false);
        String said = required(body, "signature");
        // A function that never returns says so in C (`__noreturn`,
        // `_Noreturn`, `noreturn`, `__attribute__((noreturn))`), or with
        // `no_return`; Ghidra's parser takes none of the spellings, and the
        // flag is the function's, not its prototype's. A signature that says
        // nothing leaves the flag as it was.
        java.util.regex.Matcher noReturnWord = NO_RETURN.matcher(said);
        Boolean noReturn = noReturnWord.find() ? Boolean.TRUE : null;
        String written = NO_RETURN.matcher(said).replaceAll(" ").trim();
        if (body.has("no_return")) noReturn = body.get("no_return").getAsBoolean();
        String text = edk2(written);
        // Ghidra's signature parser misreads the pointers of the return type
        // when the function's name is already a symbol of the program (`T *`
        // came back as `T`, or as `T **`). The text is parsed under a name
        // nothing has, and the real one is set afterwards.
        java.util.regex.Matcher named = java.util.regex.Pattern
            .compile("([A-Za-z_][A-Za-z0-9_]*)\\s*\\(").matcher(text);
        if (!named.find()) throw new Failure(400, "the signature names no function");
        String name = named.group(1);
        String parsed = text.substring(0, named.start(1)) + " __byteripper_signature"
                        + text.substring(named.end(1));
        importTypes(parsed);
        FunctionDefinitionDataType signature;
        try {
            signature = CParserUtils.parseSignature((ghidra.app.services.DataTypeManagerService) null,
                                                    program, parsed, false);
        } catch (Exception error) {
            throw new Failure(400, "the signature does not parse: " + parseRefusal(error.getMessage(), parsed));
        }
        if (signature == null) throw new Failure(400, "the signature does not parse");
        signature.setName(name);
        nameFunctionPointerParameters(signature, name);
        // EDK2 defines EFIAPI as `__cdecl` on IA32 (ProcessorBind.h): the
        // caller takes the arguments off the stack. Erased as a macro, it left
        // the function with whatever convention analysis guessed — `__stdcall`
        // for SetJump, which ends in `JMP ECX` (issue 4d07e597).
        if (written.matches("(?s).*\\bEFIAPI\\b.*") && program.getDefaultPointerSize() == 4
                && program.getCompilerSpec().getCallingConvention("__cdecl") != null
                && !text.matches("(?s).*\\b__(cdecl|stdcall|fastcall|thiscall|vectorcall)\\b.*")) {
            signature.setCallingConvention("__cdecl");
        }
        ApplyFunctionSignatureCmd command =
            new ApplyFunctionSignatureCmd(function.getEntryPoint(), signature, SourceType.USER_DEFINED);
        if (!command.applyTo(program)) {
            String held = nameInTheWay(function, signature);
            throw new Failure(held == null ? 400 : 409, held != null ? held : command.getStatusMsg());
        }
        // The command renames only a function Ghidra named; a signature's name
        // is the reviewer's either way.
        if (!function.getName().equals(name)) {
            try {
                function.setName(name, SourceType.USER_DEFINED);
            } catch (Exception error) {
                throw new Failure(409, error.getMessage());
            }
        }
        // Nothing on a 32-bit UEFI stack is aligned past 4 bytes, whatever the
        // convention's model says of a UINT64: left as it is, the value reads
        // one slot too high and the C prints `Address._4_4_`. Places given by
        // the caller are the caller's.
        JsonArray aligned = new JsonArray();
        if (!body.has("storage")) {
            JsonArray packed = packedStack(function, aligned);
            if (aligned.size() > 0) body.add("storage", packed);
        }
        String keil = null;
        if (!body.has("storage") && "8051".equals(program.getLanguage().getProcessor().toString())) {
            keil = keilStorage(function, body);
        }
        if (body.has("storage") || body.has("return_storage")) applyStorage(function, body);
        String unsettled = settleConvention(function);
        if (body.has("unaffected")) keepRegisters(function, body.getAsJsonArray("unaffected"));
        // Before the purge is settled: a function that never returns purges nothing.
        if (noReturn != null && function.hasNoReturn() != noReturn) function.setNoReturn(noReturn);
        Integer purgeBefore = settlePurge(function);
        // Why the signature is what it is has a place of its own: the name's
        // reason says where the name came from, and a signature is not that. A
        // signature that changes the name says so there, and what it replaced.
        changeReason(Harvest.SIGNATURE_REASON, function.getEntryPoint(), body);
        if (!function.getName().equals(nameBefore)) {
            JsonObject renaming = new JsonObject();
            renaming.addProperty("reason", "named in its signature (was " + nameBefore + ")");
            if (body.has("by")) renaming.add("by", body.get("by"));
            why(function.getEntryPoint(), renaming);
        }
        JsonObject answer = identity();
        answer.addProperty("entry", hex(function.getEntryPoint()));
        answer.addProperty("signature", function.getPrototypeString(false, false));
        if (aligned.size() > 0) answer.add("aligned", aligned);
        if (unsettled != null) answer.addProperty("convention_stays_unknown", unsettled);
        if (keil != null) answer.addProperty("keil_c51_storage", keil);
        answer.addProperty("calling_convention", function.getCallingConventionName());
        answer.addProperty("no_return", function.hasNoReturn());
        if (function.hasNoReturn()) {
            JsonArray runOn = callersRunningOn(function);
            if (runOn.size() > 0) {
                answer.add("callers_running_on", runOn);
                answer.addProperty("callers_note", "these callers' bodies still hold the instruction after the call: "
                    + "their C stops at it, but the body ends there only after `ghidra_flow_override` or a body fix");
            }
        }
        if (purgeBefore != null) {
            answer.addProperty("stack_purge", function.getStackPurgeSize());
            answer.addProperty("stack_purge_was", purgeBefore);
        }
        JsonArray kept = keptRegisters(function);
        if (kept != null) answer.add("unaffected_kept", kept);
        if (function.hasCustomVariableStorage()) {
            JsonArray storage = new JsonArray();
            for (Parameter parameter : function.getParameters()) storage.add(parameter.getVariableStorage().toString());
            answer.add("storage", storage);
            answer.addProperty("return_storage", function.getReturn().getVariableStorage().toString());
        }
        if (target != null) {
            JsonObject thunk = new JsonObject();
            thunk.addProperty("entry", hex(target.getEntryPoint()));
            thunk.addProperty("name", target.getName());
            thunk.addProperty("signature_before", targetBefore);
            thunk.addProperty("signature", target.getPrototypeString(false, false));
            answer.add("thunk_of", thunk);
            if (!target.getPrototypeString(false, false).equals(targetBefore)) {
                answer.addProperty("note", "this function is a thunk of " + target.getName() + " at "
                    + hex(target.getEntryPoint()) + ", and a thunk shares its target's prototype: the target's "
                    + "signature changed too (was `" + targetBefore + "`). Read its callers again; to keep the "
                    + "target's own signature, sign the target, not the thunk.");
            }
        }
        return answer;
    }

    /** Call sites of `function` whose caller's body goes on past the call. */
    private JsonArray callersRunningOn(Function function) {
        JsonArray found = new JsonArray();
        for (ghidra.program.model.symbol.Reference reference
                : program.getReferenceManager().getReferencesTo(function.getEntryPoint())) {
            if (!reference.getReferenceType().isCall()) continue;
            Address site = reference.getFromAddress();
            Function caller = program.getFunctionManager().getFunctionContaining(site);
            ghidra.program.model.listing.Instruction call = program.getListing().getInstructionAt(site);
            if (caller == null || call == null) continue;
            Address next = call.getMaxAddress().next();
            if (next != null && caller.getBody().contains(next)) {
                JsonObject item = new JsonObject();
                item.addProperty("caller", caller.getName());
                item.addProperty("entry", hex(caller.getEntryPoint()));
                item.addProperty("call", hex(site));
                found.add(item);
            }
        }
        return found;
    }

    /** C's ways of saying a function never returns, as a signature may carry them. */
    private static final java.util.regex.Pattern NO_RETURN = java.util.regex.Pattern.compile(
        "__attribute__\\s*\\(\\(\\s*(?:__)?noreturn(?:__)?\\s*\\)\\)|__declspec\\s*\\(\\s*noreturn\\s*\\)"
        + "|\\b(?:__noreturn|_Noreturn|noreturn|NORETURN)\\b");

    /** What a convention of the program's own adds to the one it is made from. */
    private static final String KEEPS = "_keeps_";

    /**
     * Registers the function leaves as they were beyond what its convention
     * keeps — a helper that never writes EDX, which every x86 convention says
     * a call destroys. A call's effect on registers is the callee's
     * convention's, not the function's, so the program gets one of its own:
     * the function's convention plus these registers as unaffected, kept in
     * the program as a compiler-spec extension (`__stdcall_keeps_EDX`) and
     * shared by every function that keeps the same ones. An empty list goes
     * back to the convention it was made from.
     */
    private void keepRegisters(Function function, JsonArray names) throws Exception {
        ghidra.program.model.lang.CompilerSpec spec = program.getCompilerSpec();
        String current = function.getCallingConventionName();
        String root = current.contains(KEEPS) ? current.substring(0, current.indexOf(KEEPS)) : current;
        ghidra.program.model.lang.PrototypeModel rootModel = spec.getCallingConvention(root);
        if (rootModel == null) rootModel = spec.getDefaultCallingConvention();
        root = rootModel.getName();
        java.util.TreeSet<String> kept = new java.util.TreeSet<>();
        for (com.google.gson.JsonElement item : names) {
            String asked = item.getAsString().trim();
            ghidra.program.model.lang.Register register = program.getRegister(asked.toUpperCase());
            if (register == null) register = program.getRegister(asked);
            if (register == null) throw new Failure(400, "no register " + asked + " in this program's language");
            kept.add(register.getName());
        }
        if (kept.isEmpty()) {
            function.setCallingConvention(root);
            return;
        }
        String name = root + KEEPS + String.join("_", kept);
        if (spec.getCallingConvention(name) == null) {
            ghidra.program.model.pcode.XmlEncode encoder = new ghidra.program.model.pcode.XmlEncode();
            rootModel.encode(encoder, spec.getPcodeInjectLibrary());
            String xml = keeping(encoder.toString(), name, kept);
            try {
                new ghidra.program.database.SpecExtension(program).addReplaceCompilerSpecExtension(xml, TaskMonitor.DUMMY);
            } catch (Exception error) {
                throw new Failure(400, "the convention " + name + " was not taken: " + error.getMessage());
            }
            // The decompiler process took the compiler spec when it opened the
            // program: without opening it again, a call to the function reads
            // as the default convention's.
            decompiler.closeProgram();
            decompiler.setOptions(ExportCode.decompileOptions(program));
            decompiler.openProgram(program);
            decompilers.reopen();
        }
        function.setCallingConvention(name);
    }

    /**
     * Sets a convention an entry names. One of a program's own
     * (`__fastcall_keeps_EDX`) exists only where a review made it, so in
     * another program it is made the same way first: its root convention
     * plus the registers its name lists (issue df74bdc2).
     */
    private void useConvention(Function function, String name) throws Exception {
        if (!name.contains(KEEPS) || program.getCompilerSpec().getCallingConvention(name) != null) {
            function.setCallingConvention(name);
            return;
        }
        String root = name.substring(0, name.indexOf(KEEPS));
        if (program.getCompilerSpec().getCallingConvention(root) == null) {
            throw new Failure(400, "the convention " + name + " is made from " + root + ", which this program's language has not got");
        }
        function.setCallingConvention(root);
        JsonArray registers = new JsonArray();
        for (String register : name.substring(name.indexOf(KEEPS) + KEEPS.length()).split("_")) {
            if (!register.isEmpty()) registers.add(register);
        }
        keepRegisters(function, registers);
    }

    /** The registers a function's own convention adds as unaffected, or null for a plain one. */
    private JsonArray keptRegisters(Function function) {
        String name = function.getCallingConventionName();
        if (name == null || !name.contains(KEEPS)) return null;
        JsonArray kept = new JsonArray();
        for (String register : name.substring(name.indexOf(KEEPS) + KEEPS.length()).split("_")) kept.add(register);
        return kept;
    }

    /**
     * The convention's XML renamed, with the registers out of `killedbycall`
     * and `likelytrash` and into `unaffected`. A result place that uses one
     * goes too — x86's `EDX:EAX` for 64 bits: the output is killed by the
     * call as a whole, so a register in any of its places is destroyed by
     * every call however `killedbycall` reads.
     */
    private String keeping(String xml, String name, java.util.Set<String> kept) throws Exception {
        javax.xml.parsers.DocumentBuilderFactory factory = javax.xml.parsers.DocumentBuilderFactory.newInstance();
        factory.setFeature("http://apache.org/xml/features/disallow-doctype-decl", true);
        org.w3c.dom.Document document = factory.newDocumentBuilder()
            .parse(new org.xml.sax.InputSource(new java.io.StringReader(xml)));
        org.w3c.dom.Element prototype = document.getDocumentElement();
        prototype.setAttribute("name", name);
        org.w3c.dom.Element unaffected = null;
        org.w3c.dom.Element output = null;
        java.util.List<org.w3c.dom.Element> lists = new java.util.ArrayList<>();
        for (org.w3c.dom.Node child = prototype.getFirstChild(); child != null; child = child.getNextSibling()) {
            if (!(child instanceof org.w3c.dom.Element element)) continue;
            switch (element.getTagName()) {
                case "unaffected" -> unaffected = element;
                case "output" -> output = element;
                case "killedbycall", "likelytrash" -> lists.add(element);
                default -> { }
            }
        }
        for (String registerName : kept) {
            ghidra.program.model.lang.Register register = program.getRegister(registerName);
            for (org.w3c.dom.Element list : lists) {
                java.util.List<org.w3c.dom.Node> gone = new java.util.ArrayList<>();
                for (org.w3c.dom.Node entry = list.getFirstChild(); entry != null; entry = entry.getNextSibling()) {
                    if (entry instanceof org.w3c.dom.Element element && names(element, register)) gone.add(entry);
                }
                for (org.w3c.dom.Node entry : gone) list.removeChild(entry);
            }
            if (output != null) {
                java.util.List<org.w3c.dom.Node> gone = new java.util.ArrayList<>();
                for (org.w3c.dom.Node entry = output.getFirstChild(); entry != null; entry = entry.getNextSibling()) {
                    if (!(entry instanceof org.w3c.dom.Element pentry)) continue;
                    for (org.w3c.dom.Node place = pentry.getFirstChild(); place != null; place = place.getNextSibling()) {
                        if (place instanceof org.w3c.dom.Element element && (names(element, register) || joins(element, register))) {
                            gone.add(entry);
                            break;
                        }
                    }
                }
                for (org.w3c.dom.Node entry : gone) output.removeChild(entry);
            }
            if (unaffected == null) {
                unaffected = document.createElement("unaffected");
                prototype.insertBefore(unaffected, lists.isEmpty() ? null : lists.get(0));
            }
            org.w3c.dom.Element entry = document.createElement("register");
            entry.setAttribute("name", register.getName());
            unaffected.appendChild(entry);
        }
        // A list left with no entry goes: the compiler spec's grammar takes
        // `killedbycall` and `likelytrash` only with one, and x86's
        // `likelytrash` holds nothing but ECX (issue 1413016b).
        for (org.w3c.dom.Element list : lists) {
            boolean empty = true;
            for (org.w3c.dom.Node entry = list.getFirstChild(); entry != null; entry = entry.getNextSibling()) {
                if (entry instanceof org.w3c.dom.Element) { empty = false; break; }
            }
            if (empty) prototype.removeChild(list);
        }
        javax.xml.transform.Transformer transformer = javax.xml.transform.TransformerFactory.newInstance().newTransformer();
        transformer.setOutputProperty(javax.xml.transform.OutputKeys.OMIT_XML_DECLARATION, "yes");
        java.io.StringWriter out = new java.io.StringWriter();
        transformer.transform(new javax.xml.transform.dom.DOMSource(document), new javax.xml.transform.stream.StreamResult(out));
        return out.toString();
    }

    /** Whether a `join` place has this register as a piece: `piece1="register:0x8:4"`. */
    private static boolean joins(org.w3c.dom.Element place, ghidra.program.model.lang.Register register) {
        if (!"join".equals(place.getAttribute("space"))) return false;
        org.w3c.dom.NamedNodeMap attributes = place.getAttributes();
        for (int index = 0; index < attributes.getLength(); index++) {
            org.w3c.dom.Node attribute = attributes.item(index);
            if (!attribute.getNodeName().startsWith("piece")) continue;
            String[] parts = attribute.getNodeValue().split(":");
            if (parts.length < 2) continue;
            if (parts[0].equalsIgnoreCase(register.getName())) return true;
            if (!parts[0].equals("register")) continue;
            try {
                if (Long.decode(parts[1]) == register.getOffset()) return true;
            } catch (NumberFormatException error) {
                // not an offset
            }
        }
        return false;
    }

    /** Whether a `<register>` or a register `<addr>` entry is this register. */
    private static boolean names(org.w3c.dom.Element entry, ghidra.program.model.lang.Register register) {
        if (entry.getTagName().equals("register")) return register.getName().equalsIgnoreCase(entry.getAttribute("name"));
        if (!entry.getTagName().equals("addr") && !entry.getTagName().equals("varnode")) return false;
        if (!"register".equals(entry.getAttribute("space"))) return false;
        try {
            return Long.decode(entry.getAttribute("offset")) == register.getOffset()
                && (entry.getAttribute("size").isEmpty()
                    || Integer.decode(entry.getAttribute("size")) == register.getMinimumByteSize());
        } catch (NumberFormatException error) {
            return false;
        }
    }

    /**
     * A signature someone wrote, on a function analysis left at `unknown`: the
     * decompiler would put a warning in its C for as long as it stays so. A
     * convention is taken only if it leaves every place where it was and takes
     * off the stack what the function's own RET does. On IA32 `__cdecl` comes
     * first, as EFIAPI is `__cdecl` there (ProcessorBind.h); `default` is the
     * windows spec's `__stdcall`, which would have a plain RET purge its
     * arguments, and every direct caller's C read the stack wrong after the call.
     * Answers why not, or null.
     */
    private String settleConvention(Function function) throws Exception {
        if (!Function.UNKNOWN_CALLING_CONVENTION_STRING.equals(function.getCallingConventionName())) return null;
        ghidra.program.model.lang.CompilerSpec spec = program.getCompilerSpec();
        java.util.List<String> candidates = new java.util.ArrayList<>();
        if (program.getDefaultPointerSize() == 4 && spec.getCallingConvention("__cdecl") != null) candidates.add("__cdecl");
        candidates.add(Function.DEFAULT_CALLING_CONVENTION_STRING);
        Integer pops = returnPops(function);
        String before = placesOf(function);
        java.util.List<String> why = new java.util.ArrayList<>();
        for (String name : candidates) {
            ghidra.program.model.lang.PrototypeModel model = name.equals(Function.DEFAULT_CALLING_CONVENTION_STRING)
                ? spec.getDefaultCallingConvention() : spec.getCallingConvention(name);
            if (model == null) continue;
            int extrapop = model.getExtrapop();
            if (pops != null && extrapop != ghidra.program.model.lang.PrototypeModel.UNKNOWN_EXTRAPOP
                && extrapop - model.getStackshift() != pops) {
                why.add(model.getName() + " would take " + (extrapop - model.getStackshift())
                        + " bytes off the stack, and the function's RET takes " + pops);
                continue;
            }
            function.setCallingConvention(name);
            String after = placesOf(function);
            if (before.equals(after)) return null;
            function.setCallingConvention(Function.UNKNOWN_CALLING_CONVENTION_STRING);
            why.add(model.getName() + " would move it: " + before + " to " + after);
        }
        return why.isEmpty() ? "no convention of this language fits it" : String.join("; ", why);
    }

    /**
     * What the function's RET instructions take off the stack beyond the return
     * address: `RET` 0, `RET 0xc` 12. Null when it has none, or when two disagree.
     */
    private Integer returnPops(Function function) {
        Integer pops = null;
        for (ghidra.program.model.listing.Instruction instruction
                : program.getListing().getInstructions(function.getBody(), true)) {
            if (!instruction.getFlowType().isTerminal() || !instruction.getMnemonicString().toUpperCase().startsWith("RET")) {
                continue;
            }
            int taken = 0;
            if (instruction.getNumOperands() > 0
                && instruction.getOpObjects(0).length > 0
                && instruction.getOpObjects(0)[0] instanceof ghidra.program.model.scalar.Scalar scalar) {
                taken = (int) scalar.getUnsignedValue();
            }
            if (pops != null && pops != taken) return null;
            pops = taken;
        }
        return pops;
    }

    /**
     * Functions a signature was written on before a signature settled the
     * convention, still at `unknown` with their storage locked: each prints
     * "WARNING: Unknown calling convention -- yet parameter storage is locked" in
     * its C. A publish settles them the way a signature written now does, and
     * leaves one no convention fits as it is. A function that reads as a
     * registry entry is left too: its signature is the entry's, which only a
     * proposal changes. Inside a transaction; answers whether any changed.
     */
    private boolean settleUnknownConventions() {
        int settled = 0;
        for (Function function : program.getFunctionManager().getFunctions(true)) {
            if (function.isThunk() || function.isExternal()
                || function.getSignatureSource() == SourceType.DEFAULT
                || !Function.UNKNOWN_CALLING_CONVENTION_STRING.equals(function.getCallingConventionName())
                || libraryMark(function) != null) continue;
            try {
                if (settleConvention(function) == null) {
                    settlePurge(function);
                    decompiled.remove(function.getEntryPoint());
                    settled++;
                }
            } catch (Exception error) {
                System.err.println("OWNER CONVENTION " + hex(function.getEntryPoint()) + ": " + error);
            }
        }
        if (settled > 0) System.out.println("OWNER CONVENTIONS settled " + settled);
        return settled > 0;
    }

    /**
     * The bytes a function takes off the stack as it returns are kept apart
     * from its convention, as analysis read them, and every caller's C is
     * built from them. A convention whose model fixes them — `__cdecl` takes
     * none — sets them; one that leaves them to the function (`__stdcall`)
     * keeps what analysis found. Answers the size before, or null if unchanged.
     */
    private static Integer settlePurge(Function function) throws Exception {
        ghidra.program.model.lang.PrototypeModel model = function.getCallingConvention();
        int purge;
        if (model != null && model.getExtrapop() != ghidra.program.model.lang.PrototypeModel.UNKNOWN_EXTRAPOP) {
            purge = model.getExtrapop() - model.getStackshift();
        } else {
            // A convention that leaves it to the function, or none — the
            // default one a signature with its own storage takes: the RET
            // says it (issue 4f6bb983). Left alone, a function made by hand
            // keeps an unknown purge, and Ghidra counts every parameter in,
            // the register ones too.
            Integer returns = purgeOfReturns(function);
            if (returns == null) return null;
            purge = returns;
        }
        int before = function.getStackPurgeSize();
        if (before == purge) return null;
        function.setStackPurgeSize(purge);
        return before;
    }

    /**
     * What every RET of the function takes off the stack: 0 for a plain RET,
     * n for RET n. Null when the body has none, or when they disagree.
     */
    static Integer purgeOfReturns(Function function) {
        Integer found = null;
        ghidra.program.model.listing.InstructionIterator instructions =
            function.getProgram().getListing().getInstructions(function.getBody(), true);
        while (instructions.hasNext()) {
            ghidra.program.model.listing.Instruction instruction = instructions.next();
            String mnemonic = instruction.getMnemonicString().toUpperCase(java.util.Locale.ROOT);
            if (!mnemonic.equals("RET") && !mnemonic.equals("RETN")) continue;
            int popped = 0;
            if (instruction.getNumOperands() > 0) {
                ghidra.program.model.scalar.Scalar scalar = instruction.getScalar(0);
                if (scalar == null) return null;
                popped = (int) scalar.getUnsignedValue();
            }
            if (found != null && found != popped) return null;
            found = popped;
        }
        return found;
    }

    private static String placesOf(Function function) {
        StringBuilder places = new StringBuilder(function.getReturn().getVariableStorage().toString());
        for (Parameter parameter : function.getParameters()) places.append(", ").append(parameter.getVariableStorage());
        return places.toString() + ", purge " + function.getStackPurgeSize();
    }

    /**
     * What Ghidra calls a "Parameter name conflict, likely due to concurrent
     * operation", which no concurrency caused: a local of this function
     * already holds the name a new parameter asks for.
     */
    private String nameInTheWay(Function function, FunctionDefinitionDataType signature) {
        for (ghidra.program.model.data.ParameterDefinition asked : signature.getArguments()) {
            for (ghidra.program.model.listing.Variable local : function.getLocalVariables()) {
                if (local.getName().equals(asked.getName())) {
                    return "the parameter name " + asked.getName() + " is held by a local of this function ("
                        + local.getVariableStorage() + "): rename that local first, or name the parameter otherwise";
                }
            }
        }
        return null;
    }

    /**
     * Each parameter's place with the holes a 32-bit convention left closed.
     * A parameter that moves goes in `moved` with the place the convention gave
     * it, what follows a UINT64 moving with it.
     */
    private JsonArray packedStack(Function function, JsonArray moved) {
        JsonArray places = new JsonArray();
        if (program.getDefaultPointerSize() != 4) return places;
        long free = -1;
        for (Parameter parameter : function.getParameters()) {
            ghidra.program.model.listing.VariableStorage storage = parameter.getVariableStorage();
            if (!storage.isStackStorage()) {
                places.add(storage.toString());
                continue;
            }
            long at = storage.getStackOffset();
            long place = free >= 0 && at > free ? free : at;
            String written = String.format("Stack[0x%X]:%d", place, parameter.getLength());
            places.add(written);
            if (place != at) {
                JsonObject item = new JsonObject();
                item.addProperty("name", parameter.getName());
                item.addProperty("convention", storage.toString());
                item.addProperty("storage", written);
                moved.add(item);
            }
            free = (place + Math.max(parameter.getLength(), 4) + 3) & ~3L;
        }
        return places;
    }

    /**
     * Where each parameter and the result really are, for a function no
     * calling convention describes: a linker's clone that takes its argument
     * in EDX, or hands its result back through a pointer in ECX. `storage`
     * has one entry per parameter of the signature just applied, written as
     * `ghidra_function` lists storage — `EDX:4`, `Stack[0x4]:4`, `EDX:4,EAX:4`
     * for a value split over two; `return_storage` the result's, `EAX:4` by
     * default as the convention put it.
     */
    private void applyStorage(Function function, JsonObject body) throws Exception {
        Parameter[] current = function.getParameters();
        java.util.List<ghidra.program.model.listing.Variable> parameters = new java.util.ArrayList<>();
        JsonArray storage = body.has("storage") && body.get("storage").isJsonArray()
            ? body.getAsJsonArray("storage") : null;
        if (storage != null && storage.size() != current.length) {
            throw new Failure(400, "storage names " + storage.size() + " places for " + current.length
                + " parameters of the signature");
        }
        for (int index = 0; index < current.length; index++) {
            ghidra.program.model.listing.VariableStorage place = storage == null
                ? current[index].getVariableStorage()
                : storage(storage.get(index).getAsString(), current[index].getLength());
            parameters.add(new ghidra.program.model.listing.ParameterImpl(
                current[index].getName(), current[index].getDataType(), place, program, SourceType.USER_DEFINED));
        }
        ghidra.program.model.listing.Parameter result = function.getReturn();
        ghidra.program.model.listing.VariableStorage resultPlace = body.has("return_storage")
            ? storage(body.get("return_storage").getAsString(), result.getLength())
            : result.getVariableStorage();
        ghidra.program.model.listing.ReturnParameterImpl returned =
            new ghidra.program.model.listing.ReturnParameterImpl(result.getDataType(), resultPlace, program);
        // A convention that does not give this storage would print in the C
        // against it; the default one prints nothing. "unknown" is no way out:
        // the decompiler writes a warning into the C for it.
        String convention = conventionGives(function.getCallingConventionName(), returned, parameters)
            ? function.getCallingConventionName() : Function.DEFAULT_CALLING_CONVENTION_STRING;
        try {
            function.updateFunction(convention, returned, parameters,
                Function.FunctionUpdateType.CUSTOM_STORAGE, true, SourceType.USER_DEFINED);
        } catch (Exception error) {
            throw new Failure(400, "the storage does not fit: " + error.getMessage());
        }
    }

    /** Keil C51's registers by parameter position: one byte, two, a generic pointer's three, four. */
    private static final String[][] KEIL_PARAMETERS = {
        {"R7", "R6R7", "R1R2R3", "R4R5R6R7"},
        {"R5", "R4R5", "R1R2R3", "R4R5R6R7"},
        {"R3", "R2R3", "R1R2R3", null},
    };

    /**
     * Where Keil C51 passes a signature's parameters and its result, as
     * `storage` and `return_storage` of the call: the first three parameters
     * in registers by position and size — a byte in R7, R5, R3; two bytes in
     * R6:R7, R4:R5, R2:R3; a generic pointer in R1–R3; four bytes in R4–R7 —
     * the result in R7, R6:R7, R1–R3 or R4–R7. A parameter Keil passes in
     * memory (a fourth, one whose registers an earlier one took, a size
     * with no registers, varargs) leaves the places as the convention put
     * them, and the answer says which; nil when Keil's places were given.
     * A `return_storage` given by hand (a bit result in CY) is kept, and the
     * parameters still take Keil's registers (issue 62cc520c).
     */
    private String keilStorage(Function function, JsonObject body) {
        if (function.hasVarArgs()) return "not applied: Keil passes a variadic function's parameters in memory; give `storage`";
        Parameter[] parameters = function.getParameters();
        JsonArray places = new JsonArray();
        java.util.Set<String> taken = new java.util.HashSet<>();
        for (int index = 0; index < parameters.length; index++) {
            int size = parameters[index].getLength();
            int column = size == 1 ? 0 : size == 2 ? 1 : size == 3 ? 2 : size == 4 ? 3 : -1;
            String register = index < KEIL_PARAMETERS.length && column >= 0 ? KEIL_PARAMETERS[index][column] : null;
            String why = index >= KEIL_PARAMETERS.length ? "it is past the third"
                : column < 0 ? "Keil has no registers for " + size + " bytes" : register == null ? "Keil passes a third long in memory" : null;
            if (register != null) {
                for (String part : register.substring(1).split("R")) {
                    if (!taken.add("R" + part)) why = "an earlier parameter holds R" + part;
                }
            }
            if (why != null) {
                return "not applied: Keil passes " + parameters[index].getName() + " in memory (" + why
                    + "); give `storage` for every parameter";
            }
            places.add(register + ":" + size);
        }
        int size = function.getReturn().getLength();
        DataType returned = function.getReturnType();
        String result = returned == null || returned instanceof ghidra.program.model.data.VoidDataType || size == 0 ? "void"
            : size == 1 ? "R7:1" : size == 2 ? "R6R7:2" : size == 3 ? "R1R2R3:3" : size == 4 ? "R4R5R6R7:4" : null;
        // A result given by hand — a carry in PSW — stays as given; the parameters are still Keil's.
        if (body.has("return_storage")) {
            body.add("storage", places);
            return null;
        }
        if (result == null) return "not applied: Keil returns " + size + " bytes in memory; give `return_storage`";
        body.add("storage", places);
        body.addProperty("return_storage", result);
        return null;
    }

    /**
     * A structure's bit fields laid out from the least significant bit of
     * their unit, as Keil C51 lays them out (issue 9e81ef11). Ghidra's parser
     * follows the big-endian data organization of an 8051 program and gives
     * the first field declared the most significant bit, so PSW's carry,
     * declared last, read as its parity bit. Each field keeps its unit — the
     * bytes its declared type covers — and its place from the unit's other
     * end; the structure is no longer packed, so the layout stays as set.
     */
    private boolean lsbFirstBitFields(ghidra.program.model.data.Structure structure) throws Exception {
        boolean any = false;
        for (ghidra.program.model.data.DataTypeComponent each : structure.getDefinedComponents()) {
            any |= each.isBitFieldComponent();
        }
        if (!any) return false;
        ghidra.program.model.data.StructureDataType laid = new ghidra.program.model.data.StructureDataType(
            structure.getCategoryPath(), structure.getName(), structure.getLength(), program.getDataTypeManager());
        for (ghidra.program.model.data.DataTypeComponent each : structure.getDefinedComponents()) {
            if (!each.isBitFieldComponent()) {
                laid.replaceAtOffset(each.getOffset(), each.getDataType(), each.getLength(), each.getFieldName(),
                                     each.getComment());
                continue;
            }
            ghidra.program.model.data.BitFieldDataType field = (ghidra.program.model.data.BitFieldDataType) each.getDataType();
            DataType base = field.getBaseDataType();
            int unit = Math.max(1, base.getLength());
            int unitStart = each.getOffset() / unit * unit;
            // From the most significant bit of the unit, as the parser placed it.
            int fromTop = each.getOffset() * 8 + (each.getLength() * 8 - field.getBitOffset() - field.getBitSize())
                - unitStart * 8;
            laid.insertBitFieldAt(unitStart, unit, fromTop, base, field.getDeclaredBitSize(), each.getFieldName(),
                                  each.getComment());
        }
        laid.setDescription(structure.getDescription());
        // A packed structure lays its fields out again by the data
        // organization, whatever the replacement says.
        structure.setPackingEnabled(false);
        structure.replaceWith(laid);
        for (ghidra.program.model.data.DataTypeComponent each : structure.getDefinedComponents()) {
            if (each.isBitFieldComponent() && structure.isPackingEnabled()) {
                throw new Failure(500, structure.getName() + " stayed packed: its bit fields would read from the top");
            }
        }
        return true;
    }

    /** Whether the named convention puts this return value and these parameters where they are. */
    private boolean conventionGives(String name, ghidra.program.model.listing.ReturnParameterImpl returned,
                                    java.util.List<ghidra.program.model.listing.Variable> parameters) {
        ghidra.program.model.lang.PrototypeModel model = program.getCompilerSpec().getCallingConvention(name);
        if (model == null) return false;
        ghidra.program.model.data.DataType[] types = new ghidra.program.model.data.DataType[parameters.size() + 1];
        types[0] = returned.getDataType();
        for (int index = 0; index < parameters.size(); index++) types[index + 1] = parameters.get(index).getDataType();
        ghidra.program.model.listing.VariableStorage[] places = model.getStorageLocations(program, types, false);
        if (places.length != types.length || !places[0].toString().equals(returned.getVariableStorage().toString())) return false;
        for (int index = 0; index < parameters.size(); index++) {
            if (!places[index + 1].toString().equals(parameters.get(index).getVariableStorage().toString())) return false;
        }
        return true;
    }

    /**
     * `EDX:4`, `Stack[0x4]:4`, `EDX:4,EAX:4` (high part first), or `void`.
     * Where a program has data memory apart from its code — the XDATA and
     * IDATA of an 8051 — also a place there, which Keil passes a fourth
     * parameter in: `0xF00787:1`, or `EXTMEM:0787:1` as Ghidra writes it.
     */
    private ghidra.program.model.listing.VariableStorage storage(String text, int length) throws Exception {
        text = text.trim();
        if (text.isEmpty() || text.equalsIgnoreCase("void")) return ghidra.program.model.listing.VariableStorage.VOID_STORAGE;
        java.util.List<ghidra.program.model.pcode.Varnode> pieces = new java.util.ArrayList<>();
        int total = 0;
        for (String piece : text.split(",")) {
            piece = piece.trim();
            java.util.regex.Matcher stack = java.util.regex.Pattern
                .compile("(?i)stack\\[(-?)(0x[0-9a-f]+|\\d+)\\](?::(\\d+))?").matcher(piece);
            if (stack.matches()) {
                long offset = Long.decode(stack.group(2));
                if (!stack.group(1).isEmpty()) offset = -offset;
                int size = stack.group(3) != null ? Integer.parseInt(stack.group(3)) : length;
                pieces.add(new ghidra.program.model.pcode.Varnode(
                    program.getAddressFactory().getStackSpace().getAddress(offset), size));
                total += size;
                continue;
            }
            Address memory = dataPlace(piece);
            if (memory != null) {
                int size = Integer.parseInt(piece.substring(piece.lastIndexOf(':') + 1));
                pieces.add(new ghidra.program.model.pcode.Varnode(memory, size));
                total += size;
                continue;
            }
            String[] parts = piece.split(":");
            ghidra.program.model.lang.Register register = program.getRegister(parts[0].trim());
            if (register == null) {
                throw new Failure(400, "no register or stack place " + piece + ("8051".equals(program.getLanguage().getProcessor().toString())
                    ? "; a place in XDATA or IDATA is its address and size, as 0xF00787:1 or EXTMEM:0787:1" : ""));
            }
            int size = parts.length > 1 ? Integer.parseInt(parts[1].trim()) : register.getMinimumByteSize();
            pieces.add(new ghidra.program.model.pcode.Varnode(register.getAddress(), size));
            total += size;
        }
        if (length > 0 && total != length) {
            throw new Failure(400, text + " holds " + total + " bytes for a value of " + length);
        }
        return new ghidra.program.model.listing.VariableStorage(program,
            pieces.toArray(new ghidra.program.model.pcode.Varnode[0]));
    }

    /** The data memory a storage piece names with its size, nil for any other piece. */
    private Address dataPlace(String piece) throws Failure {
        java.util.regex.Matcher place = java.util.regex.Pattern
            .compile("(?i)(?:([a-z]+):)?(0x)?([0-9a-f]+):\\d+").matcher(piece);
        if (!place.matches() || (place.group(1) == null) == (place.group(2) == null)) return null;
        Address at;
        if (place.group(1) == null) {
            at = address("0x" + place.group(3));
        } else {
            ghidra.program.model.address.AddressSpace space = program.getAddressFactory().getAddressSpace(place.group(1));
            if (space == null) return null;
            try {
                at = space.getAddress(Long.parseUnsignedLong(place.group(3), 16));
            } catch (Exception error) {
                throw new Failure(400, piece + " is outside " + space.getName());
            }
        }
        if (!at.isMemoryAddress() || at.getAddressSpace().equals(program.getAddressFactory().getDefaultAddressSpace())) {
            throw new Failure(400, piece + " is in the code's memory: a parameter's place is a register, the stack or data memory");
        }
        return at;
    }

    private JsonObject setComment(JsonObject body) throws Exception {
        Address address = address(required(body, "address"));
        CommentType kind;
        try {
            kind = CommentType.valueOf(string(body, "kind", "pre").toUpperCase());
        } catch (IllegalArgumentException error) {
            throw new Failure(400, "kind is pre, post, eol, plate or repeatable");
        }
        CodeUnit unit = program.getListing().getCodeUnitAt(address);
        if (unit == null) throw new Failure(404, "nothing starts at " + hex(address));
        String text = string(body, "text", null);
        if (text != null && text.isEmpty()) text = null;
        // The text it has already is no change, and leaves nothing to publish.
        if (!java.util.Objects.equals(text, unit.getComment(kind))) unit.setComment(kind, text);
        JsonObject answer = identity();
        answer.addProperty("address", hex(address));
        answer.addProperty("kind", kind.name().toLowerCase());
        return answer;
    }

    /**
     * Makes room for a datum where the analysis decoded instructions: refused
     * unless asked, with what stands there; asked, the instructions go and
     * the functions holding them give those bytes up. A function's entry in
     * the range is never cleared: that is `ghidra_function_delete`'s.
     */
    private JsonObject clearCodeForDatum(Address address, DataType type, boolean clear) throws Exception {
        if (type.getLength() <= 0) return null;
        Address last = address.add(type.getLength() - 1);
        Instruction before = program.getListing().getInstructionContaining(address);
        Address from = before != null ? before.getMinAddress() : address;
        java.util.List<Instruction> found = new java.util.ArrayList<>();
        for (Instruction instruction : program.getListing().getInstructions(new AddressSet(from, last), true)) {
            found.add(instruction);
        }
        if (found.isEmpty()) return null;
        Address to = found.get(found.size() - 1).getMaxAddress();
        if (to.compareTo(last) < 0) to = last;
        AddressSet range = new AddressSet(from, to);
        java.util.Set<Function> owners = new java.util.LinkedHashSet<>();
        for (Instruction instruction : found) {
            Function owner = program.getFunctionManager().getFunctionContaining(instruction.getMinAddress());
            if (owner != null) owners.add(owner);
        }
        for (Function owner : owners) {
            if (range.contains(owner.getEntryPoint())) {
                throw new Failure(409, hex(address) + " holds the entry of " + owner.getName()
                    + ": a function has to be deleted before its entry can be data");
            }
        }
        if (!clear) {
            Function owner = owners.isEmpty() ? null : owners.iterator().next();
            throw new Failure(409, "the type covers " + found.size() + " instruction(s) from " + hex(found.get(0).getMinAddress())
                + (owner == null ? "" : ", in the body of " + owner.getName())
                + ": `clear_code: true` removes them and shortens the body");
        }
        JsonArray shortened = new JsonArray();
        for (Function owner : owners) {
            owner.setBody(owner.getBody().subtract(range));
            shortened.add(owner.getName());
        }
        program.getListing().clearCodeUnits(from, to, false);
        JsonObject cleared = new JsonObject();
        cleared.addProperty("instructions", found.size());
        cleared.add("functions_shortened", shortened);
        return cleared;
    }

    private JsonObject setData(JsonObject body) throws Exception {
        JsonObject answerCleared = null;
        JsonArray dataCleared = new JsonArray();
        String replacedType = null;
        Address address = address(required(body, "address"));
        if (body.has("type") && !body.get("type").isJsonNull() && body.get("type").getAsString().isEmpty()) {
            // An empty type removes the datum at the address, or the one it
            // sits inside, leaving its bytes undefined, so they can be decoded
            // as code (issue ed532d1b). `undefined1` is a datum of its own.
            Data datum = program.getListing().getDefinedDataContaining(address);
            if (datum != null) {
                JsonObject item = new JsonObject();
                item.addProperty("address", hex(datum.getMinAddress()));
                item.addProperty("type", datum.getDataType().getDisplayName());
                item.addProperty("size", datum.getLength());
                dataCleared.add(item);
                program.getListing().clearCodeUnits(datum.getMinAddress(), datum.getMaxAddress(), false);
            }
        } else if (body.has("type") && !body.get("type").isJsonNull()) {
            // A datum needs bytes: outside the image there are none, so an
            // MMIO register takes a name only (issue 71557325), and its type
            // is said in a comment where the code reads it.
            if (!program.getMemory().contains(address)) {
                throw new Failure(400, hex(address) + " is outside the image: it takes a name without `type`; "
                    + "say the register's width and meaning in an end-of-line comment where the code reads it");
            }
            DataType type = type(body.get("type").getAsString());
            answerCleared = clearCodeForDatum(address, type, body.has("clear_code") && body.get("clear_code").getAsBoolean());
            // The data the new datum overlaps — one it sits inside included —
            // is cleared by Ghidra; it is said, not dropped without a word.
            int length = Math.max(1, type.getLength());
            Address lastByte = address.add(length - 1);
            java.util.Map<Address, Data> overlapped = new java.util.TreeMap<>();
            Data enclosing = program.getListing().getDefinedDataContaining(address);
            if (enclosing != null) overlapped.put(enclosing.getMinAddress(), enclosing);
            for (Data each : program.getListing().getDefinedData(new AddressSet(address, lastByte), true)) {
                overlapped.put(each.getMinAddress(), each);
            }
            for (Data each : overlapped.values()) {
                if (each.getMinAddress().equals(address) && each.getLength() <= length) {
                    replacedType = each.getDataType().getDisplayName();
                    continue;
                }
                JsonObject item = new JsonObject();
                item.addProperty("address", hex(each.getMinAddress()));
                item.addProperty("type", each.getDataType().getDisplayName());
                item.addProperty("size", each.getLength());
                Symbol label = program.getSymbolTable().getPrimarySymbol(each.getMinAddress());
                if (label != null && !label.isDynamic()) item.addProperty("name", label.getName());
                dataCleared.add(item);
            }
            DataUtilities.createData(program, address, type, -1,
                                     DataUtilities.ClearDataMode.CLEAR_ALL_CONFLICT_DATA);
            if (program.getListing().getDefinedDataAt(address) == null) {
                throw new Failure(409, "no datum was made at " + hex(address));
            }
        }
        String name = string(body, "name", null);
        if (name != null && name.isEmpty()) {
            // An empty name takes a leftover label off the address, as it does
            // on a jump target. Only a label: a function's symbol is the function.
            Symbol primary = program.getSymbolTable().getPrimarySymbol(address);
            if (primary == null || primary.isDynamic()) {
                throw new Failure(404, "no label a review can remove at " + hex(address));
            }
            if (primary.getSymbolType() != ghidra.program.model.symbol.SymbolType.LABEL) {
                throw new Failure(409, hex(address) + " is named by a " + primary.getSymbolType() + ", not a label");
            }
            primary.delete();
        } else if (name != null) {
            Symbol primary = program.getSymbolTable().getPrimarySymbol(address);
            if (primary != null && primary.getSymbolType() == ghidra.program.model.symbol.SymbolType.FUNCTION) {
                throw new Failure(409, hex(address) + " is the entry of the function " + primary.getName()
                    + ": a function is renamed with ghidra_rename; nothing was changed");
            }
            try {
                // The name the analysis gave, given again, is the review's
                // now: setName with an equal name leaves the source as it was,
                // and the review would not list it.
                if (primary != null && !primary.isDynamic() && primary.getName().equals(name)) {
                    if (primary.getSource() != SourceType.USER_DEFINED) primary.setSource(SourceType.USER_DEFINED);
                } else if (primary != null && !primary.isDynamic()) primary.setName(name, SourceType.USER_DEFINED);
                else program.getSymbolTable().createLabel(address, name, SourceType.USER_DEFINED);
            } catch (Exception error) {
                throw new Failure(400, error.getMessage());
            }
        }
        JsonObject answer = identity();
        answer.addProperty("address", hex(address));
        // A name outside the image is how a review names an MMIO register, and
        // the C prints it where the code uses that address; nothing else lists it.
        if (!program.getMemory().contains(address)) answer.addProperty("outside_memory", true);
        Data datum = program.getListing().getDefinedDataAt(address);
        if (datum != null) answer.addProperty("type", datum.getDataType().getDisplayName());
        Symbol named = program.getSymbolTable().getPrimarySymbol(address);
        answer.addProperty("name", named == null ? null : named.getName());
        if (answerCleared != null) answer.add("code_cleared", answerCleared);
        if (replacedType != null && datum != null && !replacedType.equals(datum.getDataType().getDisplayName())) {
            answer.addProperty("replaced_type", replacedType);
        }
        if (dataCleared.size() > 0) answer.add("data_cleared", dataCleared);
        // The decompiler takes a constant with under three bit transitions —
        // 0x1000, 0x3000, 0x3800 — for a mask, not a pointer
        // (ActionConstantPtr::isPointer, bit_transitions), and prints
        // `(EFI_GUID *)0x3000` whatever the datum is called (issue 0e32de90).
        if (named != null && program.getMemory().contains(address)
                && bitTransitions(address.getOffset(), program.getDefaultPointerSize()) < 3) {
            answer.addProperty("prints_as_constant", true);
        }
        return answer;
    }

    /** Ghidra's decompiler's `bit_transitions` (address.cc), word for word. */
    static int bitTransitions(long value, int size) {
        int transitions = 0;
        long last = value & 1;
        for (int i = 1; i < 8 * size; i++) {
            value >>>= 1;
            long current = value & 1;
            if (current != last) { transitions++; last = current; }
            if (value == 0) break;
        }
        return transitions;
    }

    /**
     * `typedef enum { … } NAME;` with the tag `_NAME` written in. Ghidra's C
     * parser names an anonymous enum by where it starts in the text, so two
     * of them, each first in its own call, are the same type to the program:
     * the second replaced the first's values, and the decompiler wrote an
     * EFI_STATUS as DEBUG_* flags. A structure or union is tagged the same.
     */
    static String tagAnonymous(String c) {
        java.util.regex.Matcher open = java.util.regex.Pattern
            .compile("\\btypedef\\s+(struct|union|enum)\\s*\\{").matcher(c);
        java.util.regex.Pattern name = java.util.regex.Pattern.compile("\\s*([A-Za-z_][A-Za-z0-9_]*)");
        StringBuilder out = new StringBuilder();
        int from = 0;
        while (open.find(from)) {
            int brace = open.end() - 1;
            int depth = 0, close = -1;
            for (int i = brace; i < c.length() && close < 0; i++) {
                if (c.charAt(i) == '{') depth++;
                else if (c.charAt(i) == '}' && --depth == 0) close = i;
            }
            if (close < 0) break;
            java.util.regex.Matcher named = name.matcher(c).region(close + 1, c.length());
            out.append(c, from, brace);
            if (named.lookingAt()) out.append('_').append(named.group(1)).append(' ');
            out.append(c, brace, close + 1);
            from = close + 1;
        }
        out.append(c.substring(from));
        return out.toString();
    }

    /**
     * A structure, union, enum or typedef from C, into the program; or, with
     * `name` and no C, a type the program holds. Either way `description`
     * says what the type is, and `comments` gives a field or an enum member
     * its comment — what it holds, and where that is known from — which the
     * artifact carries to the reader. An empty comment removes one.
     */
    private JsonObject addType(JsonObject body) throws Exception {
        // A type a review no longer wants — a probe, a mistake — goes from the
        // program and from the review's list, so the next publish cannot carry
        // it. Archives are read-only here and are refused by the manager check.
        if (body.has("delete") && body.get("delete").getAsBoolean()) {
            if (body.has("shared") && body.get("shared").getAsBoolean()) return withdrawShared(body);
            String name = required(body, "name");
            DataType found = find(program.getDataTypeManager(), name.trim());
            if (found == null || found.getDataTypeManager() != program.getDataTypeManager()) {
                throw new Failure(404, "no type " + name + " of this program to delete; archives are read-only here");
            }
            // Ghidra removes a used type too, and every use turns to bytes
            // under an ok: refused while anything still names it.
            java.util.List<String> uses = typeUsedBy(found, 8);
            if (!uses.isEmpty()) {
                throw new Failure(409, found.getName() + " is still used — " + String.join("; ", uses)
                    + " — retype those first; nothing was deleted");
            }
            try {
                if (!program.getDataTypeManager().remove(found)) {
                    throw new Failure(409, found.getName() + " is still used and cannot be deleted");
                }
            } catch (Failure failure) {
                throw failure;
            } catch (Exception error) {
                throw new Failure(409, error.getMessage());
            }
            Harvest.forgetType(program, found.getName());
            JsonObject answer = identity();
            answer.addProperty("deleted", found.getName());
            return answer;
        }
        String c = string(body, "c", null);
        DataType resolved;
        int commentsKept = 0;
        int cComments = 0;
        JsonArray cUnplaced = null;
        boolean tookShared = false;
        boolean unchanged = false;
        java.util.Map<String, DataType> parserFunctionsBefore = null;
        java.util.List<BoundEquate> boundEquates = java.util.List.of();
        JsonArray equatesOrphaned = new JsonArray();
        int equatesKept = 0;
        JsonArray fromLsb = new JsonArray();
        if (c != null) {
            // Read before the parser touches the manager: CParser adds a type
            // as it parses it, so by the time it returns, the old fields'
            // comments are gone and the old type is no longer what the manager
            // holds.
            java.util.TreeMap<String, DataType> previous = namedTypes(c);
            java.util.Map<String, java.util.Map<String, String>> kept = keptComments(previous);
            java.util.Map<String, String> keptDescriptions = keptDescriptions(previous);
            java.util.Map<DataType, DataType> referenced = onlyReferenced(previous, c);
            // The equates bound to an enum the text defines again: Ghidra
            // binds an equate to the enum's id, and a redefinition is a new id.
            boundEquates = boundEquates(previous, c);
            // The parser numbers its function types from `_func_1` in every
            // parse and writes them into the program as it goes: the
            // program's own `_func_N`, which another structure uses, would
            // take this text's prototype (issue 4a95c0c1).
            parserFunctionsBefore = parserFunctions();
            // The fields may name what only an archive holds — `CHAR8`, a PI
            // structure, another review's type — as a signature may.
            importTypes(c);
            DataType parsed;
            try {
                parsed = new CParser(program.getDataTypeManager(), true, null).parse(tagAnonymous(edk2C(c)));
            } catch (Exception error) {
                java.util.regex.Matcher missing = java.util.regex.Pattern
                    .compile("Undefined data type \"([A-Za-z_][A-Za-z0-9_]*)\"").matcher(String.valueOf(error.getMessage()));
                throw new Failure(400, "the C does not parse: " + error.getMessage()
                    + (missing.find() ? ". " + otherBoards(missing.group(1)) : ""));
            }
            if (parsed == null) throw new Failure(400, "the C declares no type");
            // The C the program already holds: the answer says so, and the
            // fields' comments are still put back — the parser replaced the
            // type on its way through, comments and all.
            unchanged = declaredSame(previous, parsed);
            // A type defined again — a corrected layout — replaces the one in
            // the program, and the parsed C carries no comments: the fields'
            // old comments are put back by name, so a correction is one call,
            // not two. A field the new C dropped keeps nothing. Comments of a
            // type the C only mentions are left where they are.
            java.util.Set<String> declared = new java.util.HashSet<>(declaredNames(c));
            declared.add(parsed.getName());
            if (parsed instanceof ghidra.program.model.data.TypeDef def && def.getBaseDataType() != null) {
                declared.add(def.getBaseDataType().getName());
            }
            kept.keySet().retainAll(declared);
            resolved = functionTypedef(parsed);
            if (resolved == null) {
                resolved = program.getDataTypeManager().resolve(parsed, DataTypeConflictHandler.REPLACE_HANDLER);
            }
            // A function typedef earlier in the same text is the definition as
            // well, as it is when defined alone (issue ddb578ae): the parser
            // stored it as `typedef X X;` over `/functions/X`, and the
            // structure's member points at that wrapper.
            for (DataType earlier : selfNamingFunctionTypedefs(c)) {
                if (earlier != resolved) functionTypedef(earlier);
            }
            resolved = keepCategories(resolved, previous);
            if ("8051".equals(program.getLanguage().getProcessor().toString())) {
                for (String each : declared) {
                    DataType type = find(program.getDataTypeManager(), each);
                    if (type instanceof ghidra.program.model.data.TypeDef def) type = def.getBaseDataType();
                    // A typedef and its tag name one structure: laid out once,
                    // since a second turn puts the fields back.
                    if (type instanceof ghidra.program.model.data.Structure structure
                            && !fromLsb.contains(new com.google.gson.JsonPrimitive(structure.getPathName()))
                            && lsbFirstBitFields(structure)) {
                        fromLsb.add(structure.getPathName());
                    }
                }
            }
            refuseSelfReference(resolved);
            unsignedEnumMembers(resolved, c);
            restoreReferenced(referenced);
            commentsKept = restoreComments(resolved, kept);
            // The parser made every enum four bytes: compared again once each
            // has the width it keeps, so the same C answers unchanged.
            if (enumWidths(resolved, previous, c, enumSize(body))) unchanged = false;
            else if (!unchanged) unchanged = declaredSame(previous, resolved);
            equatesKept = rebindEquates(boundEquates, equatesOrphaned);
            restoreDescriptions(resolved, keptDescriptions);
            // Ghidra's C parser drops comments: one written beside a member
            // in the C is that member's comment, as `comments` would give it.
            // Each body's comments go to the type that body defines, not all
            // to the last one: two structures may share member names (issue
            // ef6db511).
            JsonArray unplaced = new JsonArray();
            for (String declaration : topLevelDeclarations(edk2C(c))) {
                java.util.LinkedHashMap<String, String> comments = memberComments(declaration);
                if (comments.isEmpty()) continue;
                DataType commented = null;
                java.util.List<String> names = declaredNames(declaration);
                for (int n = names.size() - 1; n >= 0 && commented == null; n--) {
                    DataType named = find(program.getDataTypeManager(), names.get(n));
                    if (named != null && named.getDataTypeManager() == program.getDataTypeManager()) commented = named;
                }
                if (commented == null) commented = resolved;
                if (commented instanceof ghidra.program.model.data.TypeDef def && def.getBaseDataType() != null) {
                    commented = def.getBaseDataType();
                }
                for (java.util.Map.Entry<String, String> member : comments.entrySet()) {
                    if (member.getKey().startsWith("\u0000") || !comment(commented, member.getKey(), member.getValue())) {
                        unplaced.add(member.getValue());
                    } else {
                        cComments++;
                    }
                }
            }
            if (unplaced.size() > 0) cUnplaced = unplaced;
        } else if (body.has("take_shared") && body.get("take_shared").getAsBoolean()) {
            resolved = takeShared(required(body, "name").trim());
            tookShared = true;
        } else {
            String name = required(body, "name");
            importTypes(name);
            resolved = find(program.getDataTypeManager(), name.trim());
            if (resolved == null) throw new Failure(404, "no type " + name + " in the program or its archives");
        }
        JsonObject answer = identity();
        if (body.has("description") && !body.get("description").isJsonNull()) {
            String description = body.get("description").getAsString();
            // A typedef keeps no description of its own in Ghidra: the type it names does.
            DataType described = resolved instanceof ghidra.program.model.data.TypeDef def
                ? def.getBaseDataType() : resolved;
            described.setDescription(description.isBlank() ? null : description);
        }
        // How each field's value is shown, checked before anything is written.
        java.util.Map<String, JsonObject> displays = new java.util.LinkedHashMap<>();
        if (body.has("display") && !body.get("display").isJsonNull()) {
            if (!body.get("display").isJsonObject()) throw new Failure(400, "display is an object: field -> display");
            DataType base = resolved instanceof ghidra.program.model.data.TypeDef def ? def.getBaseDataType() : resolved;
            JsonObject given = body.getAsJsonObject("display");
            for (String field : given.keySet()) {
                if (!(base instanceof ghidra.program.model.data.Composite composite)
                        || java.util.Arrays.stream(composite.getDefinedComponents())
                            .noneMatch(component -> field.equals(component.getFieldName()))) {
                    throw new Failure(404, resolved.getName() + " has no field " + field);
                }
                displays.put(field, given.get(field).isJsonNull() ? null : checkedDisplay(field, given.get(field)));
            }
        }
        if (body.has("comments") && body.get("comments").isJsonObject()) {
            JsonObject comments = body.getAsJsonObject("comments");
            DataType base = resolved instanceof ghidra.program.model.data.TypeDef def ? def.getBaseDataType() : resolved;
            java.util.List<String> missing = new java.util.ArrayList<>();
            for (String member : comments.keySet()) {
                String text = comments.get(member).isJsonNull() ? "" : comments.get(member).getAsString();
                if (!comment(base, member, text)) missing.add(member);
            }
            if (!missing.isEmpty()) {
                throw new Failure(404, resolved.getName() + " has no " + String.join(", ", missing));
            }
        }
        // The canonical C, not the text the caller sent: two equivalent
        // definitions must leave the review document byte-identical, or a
        // redefinition for a check reads as a new revision.
        java.util.List<String> memberTypesReplaced = new java.util.ArrayList<>();
        java.util.List<DataType> parserLeft = new java.util.ArrayList<>();
        // Every structure the text defines, not only the one it ends with
        // (issue 4a95c0c1): each is named, and recorded as the review's.
        java.util.List<DataType> alsoDefined = new java.util.ArrayList<>();
        if (c != null) {
            java.util.List<DataType> found = new java.util.ArrayList<>();
            java.util.Set<String> underTypedef = new java.util.HashSet<>();
            for (String name : declaredNames(c)) {
                DataType other = find(program.getDataTypeManager(), name);
                if (other == null || other.getDataTypeManager() != program.getDataTypeManager() || !madeHere(other)) continue;
                if (found.stream().anyMatch(t -> t.getName().equals(other.getName()))) continue;
                found.add(other);
            }
            found.add(resolved);
            for (DataType type : found) {
                if (type instanceof ghidra.program.model.data.TypeDef def && def.getBaseDataType() != null) {
                    underTypedef.add(def.getBaseDataType().getName());
                }
            }
            // A typedef's structure is named and recorded through the typedef.
            for (DataType type : found) {
                if (type == resolved || type.getName().equals(resolved.getName())
                    || underTypedef.contains(type.getName())) continue;
                alsoDefined.add(type);
            }
        }
        for (DataType type : alsoDefined) {
            for (DataType nested : programTypesWithin(type)) {
                nameFunctionPointerMembers(nested, true, memberTypesReplaced, parserLeft);
            }
            nameFunctionPointerMembers(type, true, memberTypesReplaced, parserLeft);
        }
        for (DataType nested : programTypesWithin(resolved)) {
            nameFunctionPointerMembers(nested, c != null, memberTypesReplaced, parserLeft);
        }
        nameFunctionPointerMembers(resolved, c != null, memberTypesReplaced, parserLeft);
        restoreParserFunctions(parserFunctionsBefore);
        removeUnusedParserTypes(parserLeft);
        // Its function types are EFIAPI before its C is recorded, not after.
        efiApiFunctionTypes(program);
        Harvest.recordType(program, resolved.getName(), ExportCode.typeC(resolved));
        recordOtherName(resolved);
        JsonArray others = new JsonArray();
        for (DataType type : alsoDefined) {
            Harvest.recordType(program, type.getName(), ExportCode.typeC(type));
            recordOtherName(type);
            others.add(type.getName());
        }
        for (java.util.Map.Entry<String, JsonObject> display : displays.entrySet()) {
            Harvest.recordDisplay(program, resolved.getName(), display.getKey(), display.getValue());
        }
        if (!displays.isEmpty()) answer.addProperty("display_set", displays.size());
        JsonObject heldDisplays = Harvest.displays(program).get(resolved.getName());
        if (heldDisplays != null) answer.add("display", heldDisplays);
        answer.addProperty("name", resolved.getName());
        if (others.size() > 0) answer.add("also_defined", others);
        answer.addProperty("path", resolved.getPathName());
        answer.addProperty("size", resolved.getLength());
        answer.addProperty("c", ExportCode.typeC(resolved));
        // Always present, zero included: a reader must be able to tell "nothing
        // came back" from "this build has no such field".
        answer.addProperty("comments_kept", commentsKept);
        if (fromLsb.size() > 0) {
            JsonArray names = new JsonArray();
            for (JsonElement path : fromLsb) names.add(path.getAsString().substring(path.getAsString().lastIndexOf('/') + 1));
            answer.add("bit_fields_from_lsb", names);
        }
        if (equatesKept > 0) answer.addProperty("equates_kept", equatesKept);
        // A member renamed or dropped leaves its operands with no name: listed,
        // so the review puts them right with `ghidra_equate`.
        if (equatesOrphaned.size() > 0) answer.add("equates_orphaned", equatesOrphaned);
        if (cComments > 0) answer.addProperty("comments_from_c", cComments);
        if (tookShared) answer.addProperty("taken_from_shared", true);
        if (!memberTypesReplaced.isEmpty()) {
            JsonArray names = new JsonArray();
            memberTypesReplaced.forEach(names::add);
            answer.add("member_types_replaced", names);
        }
        if (cUnplaced != null) answer.add("comments_not_placed", cUnplaced);
        answer.addProperty("unchanged", unchanged);
        return answer;
    }

    /**
     * The shared review types' copy of `name` into the program, in place of
     * the program's own wherever that is used: how a module takes a shared
     * type another module's publish replaced (an applied proposal), since a
     * program that holds a type never takes the shared one by name. The
     * typedef and the type it names go together.
     */
    private DataType takeShared(String name) throws Exception {
        if (reviewArchive == null) throw new Failure(409, "this owner has no shared review types");
        DataType theirs = find(reviewArchive, name);
        if (theirs == null) throw new Failure(404, "the shared review types hold no " + name);
        ghidra.program.model.data.DataTypeManager manager = program.getDataTypeManager();
        DataType own = ownCopy(manager, theirs.getName());
        if (own == null) return manager.resolve(theirs, DataTypeConflictHandler.DEFAULT_HANDLER);
        if (theirs instanceof ghidra.program.model.data.FunctionDefinition
            && own instanceof ghidra.program.model.data.TypeDef def
            && def.getBaseDataType() instanceof ghidra.program.model.data.Pointer pointer
            && pointer.getDataType() instanceof ghidra.program.model.data.FunctionDefinition pointed
            && pointed.getDataTypeManager() == manager) {
            return takeSharedSignature(manager, def, pointed, theirs);
        }
        // The content is replaced in place, not resolved beside it: a copy
        // taken from the shared types keeps their identity, and Ghidra then
        // reads the shared one as held already. In place, every use and the
        // category stay.
        DataType target = theirs instanceof ghidra.program.model.data.TypeDef def && def.getBaseDataType() != null
            ? def.getBaseDataType() : theirs;
        DataType ownTarget = own instanceof ghidra.program.model.data.TypeDef def && def.getBaseDataType() != null
            && def.getBaseDataType().getDataTypeManager() == manager ? def.getBaseDataType() : own;
        try {
            ownTarget.replaceWith(target);
        } catch (IllegalArgumentException error) {
            throw new Failure(409, "the program's " + own.getName() + " is a " + TypeText.kind(ownTarget)
                + " and the shared one a " + TypeText.kind(target) + "; nothing was changed");
        }
        ownTarget.setDescription(target.getDescription());
        return own;
    }

    /**
     * The shared signature `X` taken by a program that holds `X` as a
     * function-pointer typedef, `typedef R (*X)(...)`: Ghidra's typedef of
     * `/functions/X *` (issue d4011ad4). A pointer cannot take a signature's
     * content, so the signature the typedef points at takes the shared one's,
     * and then stands in for the typedef at its every use and in its place:
     * a member declared `X *` becomes one pointer to the signature, which is
     * what the shared C means. A member that held the typedef by value held a
     * pointer, and keeps one.
     */
    private DataType takeSharedSignature(ghidra.program.model.data.DataTypeManager manager,
                                         ghidra.program.model.data.TypeDef own,
                                         ghidra.program.model.data.FunctionDefinition pointed,
                                         DataType theirs) throws Exception {
        pointed.replaceWith(theirs);
        pointed.setDescription(theirs.getDescription());
        ghidra.program.model.data.CategoryPath category = own.getCategoryPath();
        String name = own.getName();
        // Ghidra will not put a signature where a typedef was, since a use by
        // value cannot hold one. A pointer to the typedef becomes a pointer to
        // the signature; then the typedef itself, at a use by value, becomes
        // the pointer it was.
        long ownId = manager.getID(own);
        java.util.List<ghidra.program.model.data.Pointer> pointers = new java.util.ArrayList<>();
        java.util.Iterator<DataType> all = manager.getAllDataTypes();
        while (all.hasNext()) {
            if (all.next() instanceof ghidra.program.model.data.Pointer held && held.getDataType() != null
                && manager.getID(held.getDataType()) == ownId) pointers.add(held);
        }
        for (ghidra.program.model.data.Pointer held : pointers) {
            manager.replaceDataType(held, held.hasLanguageDependantLength()
                ? manager.getPointer(pointed) : manager.getPointer(pointed, held.getLength()), true);
        }
        manager.replaceDataType(own, manager.getPointer(pointed), true);
        DataType placed = pointed;
        if (!placed.getCategoryPath().equals(category) || !placed.getName().equals(name)) {
            placed.setNameAndCategory(category, name);
        }
        return placed;
    }

    /** The program's own type of that name, in any category; null when it holds none. */
    private DataType ownCopy(ghidra.program.model.data.DataTypeManager manager, String name) {
        java.util.List<DataType> held = new java.util.ArrayList<>();
        manager.findDataTypes(name, held);
        for (DataType type : held) if (type.getDataTypeManager() == manager) return type;
        return null;
    }

    /**
     * A type defined again stays in the category it was in: the parser makes
     * every type at the root, and the shared review types live in
     * /ByteRipper, so a correction would otherwise move the program's copy
     * away from the shared one it is (issue 0718ba54). Answers the type the
     * program holds now under the declared name.
     */
    private DataType keepCategories(DataType resolved, java.util.TreeMap<String, DataType> previous) throws Exception {
        ghidra.program.model.data.DataTypeManager manager = program.getDataTypeManager();
        java.util.List<DataType> moved = new java.util.ArrayList<>();
        moved.add(resolved);
        if (resolved instanceof ghidra.program.model.data.TypeDef def && def.getBaseDataType() != null) {
            moved.add(def.getBaseDataType());
        }
        DataType answer = resolved;
        for (DataType type : moved) {
            DataType before = previous.get(type.getName());
            if (before == null || type.getDataTypeManager() != manager) continue;
            ghidra.program.model.data.CategoryPath was = before.getCategoryPath();
            // Only the shared review types' category: an EDK2 type a review
            // defines its own way stays a copy of its own beside the archive's.
            if (!was.getPath().equals("/ByteRipper") && !was.getPath().startsWith("/ByteRipper/")) continue;
            if (was.equals(type.getCategoryPath())) continue;
            DataType there = manager.getDataType(was, type.getName());
            if (there != null && there != type) {
                // The old copy is still there: its uses go to the new one,
                // which takes its place in that category.
                DataType placed = manager.replaceDataType(there, type, true);
                if (type == resolved) answer = placed;
            } else {
                type.setCategoryPath(was);
            }
        }
        return answer;
    }

    /**
     * The comments written beside the members of the types a C declares,
     * by member: one after a member on the line that ends it, or one on the
     * lines before a member. A comment no member takes is keyed by a NUL and
     * its order, which no member name can be.
     */
    /**
     * The members of an enum narrower than eight bytes as the C wrote them.
     * Ghidra's C parser reads `0xC0010063` as an int and stores it as
     * -1073676189, so the type printed back `0xFFFFFFFFC0010063` and differed
     * from the shared copy that holds it positive (issue d8b45e1d). A member
     * the C did not write negative is stored unsigned; one written `-1` stays.
     */
    static void unsignedEnumMembers(DataType type, String c) {
        DataType base = type instanceof ghidra.program.model.data.TypeDef def && def.getBaseDataType() != null
            ? def.getBaseDataType() : type;
        if (!(base instanceof ghidra.program.model.data.Enum values) || values.getLength() >= 8) return;
        java.util.Set<String> negative = negativeEnumLiterals(c);
        long mask = (1L << (values.getLength() * 8)) - 1;
        // Ghidra reads an enum holding any negative member as signed, and then
        // refuses 0xC0010063: every member goes out before any comes back. A
        // member the C wrote negative keeps the enum signed, and all as parsed.
        java.util.Map<String, Long> unsigned = new java.util.LinkedHashMap<>();
        java.util.Map<String, String> comments = new java.util.HashMap<>();
        for (String name : values.getNames()) {
            long value = values.getValue(name);
            if (value >= 0) continue;
            if (negative.contains(name)) return;
            unsigned.put(name, value & mask);
            comments.put(name, values.getComment(name));
        }
        if (unsigned.isEmpty()) return;
        for (String name : unsigned.keySet()) values.remove(name);
        for (java.util.Map.Entry<String, Long> member : unsigned.entrySet()) {
            String comment = comments.get(member.getKey());
            values.add(member.getKey(), member.getValue(), comment == null ? "" : comment);
        }
    }

    /** The members of the C's enum bodies written with a minus: `Name = -1`, `Name = -(2)`. */
    static java.util.Set<String> negativeEnumLiterals(String c) {
        java.util.Set<String> names = new java.util.HashSet<>();
        java.util.regex.Matcher matcher = java.util.regex.Pattern
            .compile("([A-Za-z_][A-Za-z0-9_]*)\\s*=\\s*\\(?\\s*-").matcher(c);
        while (matcher.find()) names.add(matcher.group(1));
        return names;
    }

    /**
     * The C split at the semicolons outside any body: one declaration each, a
     * structure with its typedef name together. Comments and preprocessor
     * lines are carried along; a brace or a semicolon inside a comment does
     * not count.
     */
    static java.util.List<String> topLevelDeclarations(String c) {
        java.util.List<String> declarations = new java.util.ArrayList<>();
        int depth = 0;
        int start = 0;
        for (int i = 0; i < c.length(); i++) {
            char ch = c.charAt(i);
            if (ch == '/' && i + 1 < c.length() && (c.charAt(i + 1) == '*' || c.charAt(i + 1) == '/')) {
                int end = c.charAt(i + 1) == '*' ? c.indexOf("*/", i + 2) : c.indexOf('\n', i + 2);
                if (end < 0) end = c.length();
                i = c.charAt(i + 1) == '*' ? end + 1 : end - 1;
                continue;
            }
            if (ch == '{') depth++;
            else if (ch == '}') depth = Math.max(0, depth - 1);
            else if (ch == ';' && depth == 0) {
                declarations.add(c.substring(start, i + 1));
                start = i + 1;
            }
        }
        if (start < c.length() && !c.substring(start).isBlank()) declarations.add(c.substring(start));
        return declarations;
    }

    static java.util.LinkedHashMap<String, String> memberComments(String c) {
        java.util.LinkedHashMap<String, String> found = new java.util.LinkedHashMap<>();
        java.util.regex.Pattern pointer = java.util.regex.Pattern.compile("\\(\\s*\\*\\s*([A-Za-z_][A-Za-z0-9_]*)\\s*\\)");
        java.util.regex.Pattern last = java.util.regex.Pattern.compile("([A-Za-z_][A-Za-z0-9_]*)\\s*$");
        int depth = 0;
        int line = 0;
        StringBuilder member = new StringBuilder();
        String previous = null;     // the member last ended
        int previousLine = -1;      // the line its separator is on
        java.util.List<String> waiting = new java.util.ArrayList<>();
        int unplaced = 0;
        for (int i = 0; i < c.length(); i++) {
            char ch = c.charAt(i);
            if (ch == '\n') { line++; if (depth == 1) member.append(' '); continue; }
            if (ch == '/' && i + 1 < c.length() && (c.charAt(i + 1) == '*' || c.charAt(i + 1) == '/')) {
                boolean block = c.charAt(i + 1) == '*';
                int end = block ? c.indexOf("*/", i + 2) : c.indexOf('\n', i + 2);
                if (end < 0) end = c.length();
                String text = c.substring(i + 2, end).trim();
                int startLine = line;
                for (int k = i; k < end; k++) if (c.charAt(k) == '\n') line++;
                i = block ? end + 1 : end - 1;
                // `/* 0x08 */` before a member is the offset the printed C
                // marks it with, not its comment: C read back from
                // ghidra_type_definition is sent as it is (issue 2e20705f).
                if (depth != 1 || text.isEmpty() || text.matches("\\+?0[xX][0-9A-Fa-f]+")) continue;
                if (previous != null && previousLine == startLine && member.toString().isBlank()) {
                    found.merge(previous, text, (a, b) -> a + " " + b);
                } else {
                    waiting.add(text);
                }
                continue;
            }
            if (ch == '{') { depth++; if (depth == 1) { member.setLength(0); previous = null; } else member.append(ch); continue; }
            if (ch == '}') {
                depth--;
                if (depth == 0) {
                    String name = memberName(member.toString(), pointer, last);
                    if (name != null) for (String text : waiting) found.merge(name, text, (a, b) -> a + " " + b);
                    else for (String text : waiting) found.put("\u0000" + (unplaced++), text);
                    waiting.clear();
                    member.setLength(0);
                    previous = null;
                } else member.append(ch);
                continue;
            }
            if (depth == 1 && (ch == ',' || ch == ';')) {
                String name = memberName(member.toString(), pointer, last);
                if (name != null) {
                    for (String text : waiting) found.merge(name, text, (a, b) -> a + " " + b);
                    waiting.clear();
                    previous = name;
                    previousLine = line;
                }
                member.setLength(0);
                continue;
            }
            if (depth >= 1) member.append(ch);
        }
        for (String text : waiting) found.put("\u0000" + (unplaced++), text);
        return found;
    }

    private static String memberName(String text, java.util.regex.Pattern pointer, java.util.regex.Pattern last) {
        String member = text.trim();
        if (member.isEmpty()) return null;
        java.util.regex.Matcher function = pointer.matcher(member);
        if (function.find()) return function.group(1);
        int equals = member.indexOf('=');
        if (equals >= 0) member = member.substring(0, equals);
        member = member.replaceAll("\\[[^\\]]*\\]", "").replaceAll(":\\s*\\d+\\s*$", "").trim();
        java.util.regex.Matcher name = last.matcher(member);
        return name.find() ? name.group(1) : null;
    }

    /**
     * `typedef RET NAME(…)` is the function definition NAME: the parser makes a
     * typedef of that name over a function of the same name, and resolved as
     * it is, that typedef lands at the root beside the definition the program
     * already holds — a field's pointer named into `/functions` — and shadows
     * it. The definition the program holds takes the new signature instead,
     * and every self-naming typedef over it, the parser's or an earlier
     * call's, is replaced by it wherever it is used. Null for any other C.
     */
    private DataType functionTypedef(DataType parsed) throws Exception {
        if (!(parsed instanceof ghidra.program.model.data.TypeDef def)
            || !(def.getBaseDataType() instanceof ghidra.program.model.data.FunctionDefinition function)
            || !def.getName().equals(function.getName())) return null;
        ghidra.program.model.data.DataTypeManager manager = program.getDataTypeManager();
        java.util.List<DataType> named = new java.util.ArrayList<>();
        manager.findDataTypes(def.getName(), named);
        ghidra.program.model.data.FunctionDefinition target = null;
        for (DataType type : named) {
            if (type.getDataTypeManager() != manager
                || !(type instanceof ghidra.program.model.data.FunctionDefinition held)) continue;
            // The one a field was named into before the parser's copy.
            if (target == null || held.getCategoryPath().getPath().equals("/functions")) target = held;
        }
        if (target == null) {
            target = (ghidra.program.model.data.FunctionDefinition) manager.resolve(function,
                DataTypeConflictHandler.REPLACE_HANDLER);
        } else if (!target.isEquivalent(function)) {
            target.replaceWith(function);
        }
        for (DataType type : named) {
            if (type == target || type.getDataTypeManager() != manager) continue;
            boolean selfNaming = type instanceof ghidra.program.model.data.TypeDef shadow
                && shadow.getBaseDataType() instanceof ghidra.program.model.data.FunctionDefinition;
            if (selfNaming || type instanceof ghidra.program.model.data.FunctionDefinition) {
                manager.replaceDataType(type, target, false);
            }
        }
        // A wrapper an archive brought in can outlive the replace (issue
        // 78ba6eb8): what still stands under the name, beside the definition,
        // goes, its uses already moved to the definition.
        java.util.List<DataType> left = new java.util.ArrayList<>();
        manager.findDataTypes(def.getName(), left);
        for (DataType type : left) {
            if (type != target && type.getDataTypeManager() == manager
                && type instanceof ghidra.program.model.data.TypeDef shadow
                && shadow.getBaseDataType() instanceof ghidra.program.model.data.FunctionDefinition) {
                manager.replaceDataType(type, target, false);
                if (manager.contains(type)) manager.remove(type);
            }
        }
        return target;
    }

    /**
     * Refuses a typedef that reaches itself through typedefs, pointers and
     * arrays: `typedef X * X;` is no type, and stored it reads as one
     * (issue 07cb5e92). The write is refused, so nothing of it is kept.
     */
    private static void refuseSelfReference(DataType resolved) throws Failure {
        if (!(resolved instanceof ghidra.program.model.data.TypeDef def)) return;
        ghidra.program.model.data.DataTypeManager manager = resolved.getDataTypeManager();
        long id = manager == null ? -1 : manager.getID(resolved);
        DataType at = def.getDataType();
        for (int depth = 0; at != null && depth < 64; depth++) {
            if (at == resolved || (id >= 0 && at.getDataTypeManager() == manager && manager.getID(at) == id)) {
                throw new Failure(400, resolved.getName() + " would be a typedef of itself; write `typedef R (*"
                    + resolved.getName() + ")(…);` for a function pointer. Nothing was changed");
            }
            if (at instanceof ghidra.program.model.data.TypeDef next) at = next.getDataType();
            else if (at instanceof ghidra.program.model.data.Pointer pointer) at = pointer.getDataType();
            else if (at instanceof ghidra.program.model.data.Array array) at = array.getDataType();
            else return;
        }
    }

    /** The program's typedefs `typedef X X;` over a function definition X, for an X the C names. */
    private java.util.List<DataType> selfNamingFunctionTypedefs(String c) {
        java.util.Set<String> words = new java.util.HashSet<>();
        java.util.regex.Matcher word = java.util.regex.Pattern.compile("[A-Za-z_][A-Za-z0-9_]*").matcher(c);
        while (word.find()) words.add(word.group());
        java.util.List<DataType> found = new java.util.ArrayList<>();
        java.util.Iterator<DataType> all = program.getDataTypeManager().getAllDataTypes();
        while (all.hasNext()) {
            DataType type = all.next();
            if (type instanceof ghidra.program.model.data.TypeDef def
                && def.getBaseDataType() instanceof ghidra.program.model.data.FunctionDefinition function
                && def.getName().equals(function.getName()) && words.contains(def.getName())) {
                found.add(type);
            }
        }
        return found;
    }

    /**
     * The program's types a C names, by name, read before the C is parsed: the
     * parser replaces a type it defines as it goes, so a lookup afterwards
     * finds the new one.
     */
    /** The program's `_func_N` function types, each as a copy of what it is now. */
    private java.util.Map<String, DataType> parserFunctions() {
        java.util.Map<String, DataType> found = new java.util.HashMap<>();
        java.util.Iterator<DataType> all = program.getDataTypeManager().getAllDataTypes();
        while (all.hasNext()) {
            DataType type = all.next();
            if (type instanceof ghidra.program.model.data.FunctionDefinition
                && type.getName().matches("_func_\\d+")) {
                found.put(type.getPathName(), type.copy(null));
            }
        }
        return found;
    }

    /**
     * A `_func_N` the program held before the parse takes back its own
     * prototype: the members of this text have their named types by now, and
     * whatever else used it reads as it did.
     */
    private void restoreParserFunctions(java.util.Map<String, DataType> before) {
        if (before == null) return;
        for (java.util.Map.Entry<String, DataType> entry : before.entrySet()) {
            DataType live = program.getDataTypeManager().getDataType(entry.getKey());
            if (!(live instanceof ghidra.program.model.data.FunctionDefinition now) || live.isDeleted()) continue;
            if (entry.getValue() instanceof ghidra.program.model.data.FunctionDefinition was
                && !sameSignature(now, was)) {
                live.replaceWith(was);
            }
        }
    }

    /** The `size` of a type call: 0 when absent; 1 to 8 bytes, or refused. */
    private static int enumSize(JsonObject body) throws Failure {
        if (!body.has("size") || body.get("size").isJsonNull()) return 0;
        try {
            int size = body.get("size").getAsInt();
            if (size >= 1 && size <= 8) return size;
        } catch (RuntimeException notANumber) {
            // Said below.
        }
        throw new Failure(400, "size is an enum's width in bytes, 1 to 8, not " + body.get("size"));
    }

    /**
     * Each enum the C defines keeps the width it had before: the parser
     * makes every enum four bytes. The one the text ends with takes `size`
     * when the call gives one — C cannot say three bytes, which a 24-bit
     * value passed in three byte registers needs. Resized in place, so its
     * id, and the equates bound to it, stay. A kept width a member no longer
     * fits is refused rather than widened silently: a parameter typed with
     * the enum would no longer match its storage. Whether a width now
     * differs from what it was before the call.
     */
    private boolean enumWidths(DataType resolved, java.util.Map<String, DataType> previous, String c, int size)
            throws Failure {
        DataType last = resolved instanceof ghidra.program.model.data.TypeDef def ? def.getBaseDataType() : resolved;
        if (size != 0 && !(last instanceof ghidra.program.model.data.Enum)) {
            throw new Failure(400, "`size` is for an enum; " + resolved.getName() + " is not one");
        }
        java.util.LinkedHashSet<ghidra.program.model.data.Enum> defined = new java.util.LinkedHashSet<>();
        for (String name : declaredNames(c)) {
            DataType named = find(program.getDataTypeManager(), name);
            if (named instanceof ghidra.program.model.data.TypeDef def) named = def.getBaseDataType();
            if (named instanceof ghidra.program.model.data.Enum e && e.getDataTypeManager() == program.getDataTypeManager()) {
                defined.add(e);
            }
        }
        if (last instanceof ghidra.program.model.data.Enum e) defined.add(e);
        boolean changed = false;
        for (ghidra.program.model.data.Enum e : defined) {
            DataType before = previous.get(e.getName());
            if (before instanceof ghidra.program.model.data.TypeDef def) before = def.getBaseDataType();
            int was = before instanceof ghidra.program.model.data.Enum old ? old.getLength() : 0;
            int width = e == last && size != 0 ? size : was;
            if (width == 0) continue;
            if (width != e.getLength()) {
                // Built at the width and filled member by member: Ghidra's
                // setLength takes only the power of two its values need, so
                // 0x2BC00 would be refused three bytes it fits.
                ghidra.program.model.data.EnumDataType resized = new ghidra.program.model.data.EnumDataType(
                    e.getCategoryPath(), e.getName(), width);
                try {
                    for (String member : e.getNames()) resized.add(member, e.getValue(member), e.getComment(member));
                } catch (IllegalArgumentException tooNarrow) {
                    throw new Failure(400, e == last && size != 0
                        ? e.getName() + " has a member that does not fit " + width + " byte(s)"
                        : e.getName() + " was " + width + " byte(s) wide and a member no longer fits;"
                          + " define it alone with `size` for its new width");
                }
                e.replaceWith(resized);
            }
            if (was != 0 && width != was) changed = true;
        }
        return changed;
    }

    /** The structures, unions, enums and typedefs a C gives a body or a name to. */
    private static java.util.List<String> declaredNames(String c) {
        java.util.List<String> names = new java.util.ArrayList<>();
        String text = c.replaceAll("(?s)/\\*.*?\\*/", " ").replaceAll("//[^\\n]*", " ");
        java.util.regex.Matcher tags = java.util.regex.Pattern
            .compile("\\b(?:struct|union|enum)\\s+(?:__attribute__\\s*\\(\\(.*?\\)\\)\\s*)*([A-Za-z_][A-Za-z0-9_]*)\\s*\\{").matcher(text);
        while (tags.find()) if (!names.contains(tags.group(1))) names.add(tags.group(1));
        java.util.regex.Matcher typedefs = java.util.regex.Pattern
            .compile("\\}\\s*(?:__attribute__\\s*\\(\\(.*?\\)\\)\\s*)*([A-Za-z_][A-Za-z0-9_]*)\\s*[;,]").matcher(text);
        while (typedefs.find()) if (!names.contains(typedefs.group(1))) names.add(typedefs.group(1));
        return names;
    }

    private java.util.TreeMap<String, DataType> namedTypes(String c) {
        java.util.TreeMap<String, DataType> found = new java.util.TreeMap<>();
        java.util.regex.Matcher words = java.util.regex.Pattern.compile("[A-Za-z_][A-Za-z0-9_]*").matcher(c);
        while (words.find()) {
            DataType existing = find(program.getDataTypeManager(), words.group());
            if (existing == null || existing.getDataTypeManager() != program.getDataTypeManager()) continue;
            // A copy, not the type: resolve changes a replaced type in place,
            // so a reference taken here would show the new layout when the C
            // is compared after parsing.
            found.putIfAbsent(existing.getName(), existing.copy(null));
            if (existing instanceof ghidra.program.model.data.TypeDef def && def.getBaseDataType() != null
                && def.getBaseDataType().getDataTypeManager() == program.getDataTypeManager()) {
                found.putIfAbsent(def.getBaseDataType().getName(), def.getBaseDataType().copy(null));
            }
        }
        return found;
    }

    /**
     * The program's structures and unions with fields that the C names but
     * gives no body — `struct _NAME *This` in a prototype — each with a copy
     * of what it holds now (issue 9a4b1fa7). The parser makes an empty
     * structure of such a reference, and resolving it empties the program's.
     */
    private java.util.Map<DataType, DataType> onlyReferenced(java.util.TreeMap<String, DataType> previous, String c) {
        java.util.Map<DataType, DataType> found = new java.util.LinkedHashMap<>();
        String text = c.replaceAll("(?s)/\\*.*?\\*/", " ").replaceAll("//[^\\n]*", " ");
        for (DataType copy : previous.values()) {
            if (!(copy instanceof ghidra.program.model.data.Composite composite) || composite.getNumComponents() == 0) continue;
            String name = java.util.regex.Pattern.quote(copy.getName());
            if (java.util.regex.Pattern.compile("\\b(?:struct|union)\\s+" + name + "\\s*\\{").matcher(text).find()) continue;
            DataType live = find(program.getDataTypeManager(), copy.getName());
            if (live instanceof ghidra.program.model.data.TypeDef def) live = def.getBaseDataType();
            if (live instanceof ghidra.program.model.data.Composite held && held.getName().equals(copy.getName())
                && live.getDataTypeManager() == program.getDataTypeManager()) {
                found.put(live, copy);
            }
        }
        return found;
    }

    /** A referenced structure the parse left empty gets its fields back, in place. */
    private void restoreReferenced(java.util.Map<DataType, DataType> referenced) {
        for (java.util.Map.Entry<DataType, DataType> entry : referenced.entrySet()) {
            DataType live = entry.getKey();
            if (live.isDeleted() || !(live instanceof ghidra.program.model.data.Composite held)
                || held.getNumComponents() > 0) continue;
            live.replaceWith(entry.getValue());
            live.setDescription(entry.getValue().getDescription());
        }
    }

    /**
     * The comments of the types a C names, by type and field. Comments sit on
     * the structure or enum a typedef names, and a C names both: one entry per
     * such type, or a field would be counted once per spelling.
     */
    private java.util.Map<String, java.util.Map<String, String>> keptComments(java.util.TreeMap<String, DataType> named) {
        java.util.Map<String, java.util.Map<String, String>> kept = new java.util.LinkedHashMap<>();
        for (DataType type : named.values()) {
            DataType base = type instanceof ghidra.program.model.data.TypeDef def && def.getBaseDataType() != null
                ? def.getBaseDataType() : type;
            java.util.Map<String, String> comments = fieldComments(base);
            if (!comments.isEmpty()) kept.putIfAbsent(base.getName(), comments);
        }
        return kept;
    }

    /**
     * The descriptions of the types a C names, by name. A type defined again
     * with the same C keeps its description the way it keeps its fields'
     * comments: the parsed C carries neither.
     */
    private java.util.Map<String, String> keptDescriptions(java.util.TreeMap<String, DataType> named) {
        java.util.Map<String, String> kept = new java.util.TreeMap<>();
        for (DataType type : named.values()) {
            DataType base = type instanceof ghidra.program.model.data.TypeDef def && def.getBaseDataType() != null
                ? def.getBaseDataType() : type;
            String description = base.getDescription();
            if (description != null && !description.isEmpty()) kept.putIfAbsent(base.getName(), description);
        }
        return kept;
    }

    /** Puts a kept description back, unless the call gives one of its own. */
    private static void restoreDescriptions(DataType resolved, java.util.Map<String, String> kept) {
        if (resolved == null) return;
        DataType base = resolved instanceof ghidra.program.model.data.TypeDef def && def.getBaseDataType() != null
            ? def.getBaseDataType() : resolved;
        String description = kept.get(base.getName());
        if (description == null) return;
        String now = base.getDescription();
        if (now != null && !now.isEmpty()) return;
        base.setDescription(description);
    }

    /** Do the types a C declares match the ones the program held before it was parsed? */
    private static boolean declaredSame(java.util.TreeMap<String, DataType> previous, DataType parsed) {
        DataType named = previous.get(parsed.getName());
        if (named == null || !sameShape(named, parsed)) return false;
        if (!(parsed instanceof ghidra.program.model.data.TypeDef def) || def.getBaseDataType() == null) return true;
        DataType base = def.getBaseDataType();
        DataType before = previous.get(base.getName());
        return before != null && sameShape(before, base);
    }

    /**
     * The same type in shape: fields, names and offsets. Comments and the
     * description are not the C's, so a type whose comments a review has set
     * still matches the C that declares it.
     */
    private static boolean sameShape(DataType a, DataType b) {
        DataType left = a instanceof ghidra.program.model.data.TypeDef defA && defA.getBaseDataType() != null
            ? defA.getBaseDataType() : a;
        DataType right = b instanceof ghidra.program.model.data.TypeDef defB && defB.getBaseDataType() != null
            ? defB.getBaseDataType() : b;
        if (left instanceof ghidra.program.model.data.Composite mine
            && right instanceof ghidra.program.model.data.Composite theirs) {
            return sameShape(mine, theirs, new java.util.HashSet<>());
        }
        return left.isEquivalent(right);
    }

    /** The comments a structure's fields, or an enum's members, hold, by name. */
    /**
     * A field's display, strictly: only the known keys, each of its type.
     * kind number|enum|hex|text; unit text; scale and offset numbers;
     * signed boolean; base 10 or 16; none a list of integers.
     */
    static JsonObject checkedDisplay(String field, com.google.gson.JsonElement element) throws Failure {
        if (!element.isJsonObject()) throw new Failure(400, "display of " + field + " is an object");
        JsonObject display = element.getAsJsonObject();
        JsonObject out = new JsonObject();
        for (String key : display.keySet()) {
            com.google.gson.JsonElement value = display.get(key);
            String where = "display of " + field + ": " + key;
            switch (key) {
                case "kind" -> {
                    String kind = value.isJsonPrimitive() && value.getAsJsonPrimitive().isString() ? value.getAsString() : "";
                    if (!java.util.Set.of("number", "enum", "hex", "text").contains(kind)) {
                        throw new Failure(400, where + " is number, enum, hex or text");
                    }
                    out.addProperty(key, kind);
                }
                case "unit" -> {
                    if (!value.isJsonPrimitive() || !value.getAsJsonPrimitive().isString()) throw new Failure(400, where + " is text");
                    out.addProperty(key, value.getAsString());
                }
                case "scale", "offset" -> {
                    if (!value.isJsonPrimitive() || !value.getAsJsonPrimitive().isNumber()) throw new Failure(400, where + " is a number");
                    out.add(key, value);
                }
                case "signed" -> {
                    if (!value.isJsonPrimitive() || !value.getAsJsonPrimitive().isBoolean()) throw new Failure(400, where + " is true or false");
                    out.add(key, value);
                }
                case "base" -> {
                    if (!value.isJsonPrimitive() || !value.getAsJsonPrimitive().isNumber()
                            || (value.getAsInt() != 10 && value.getAsInt() != 16) || value.getAsDouble() != value.getAsInt()) {
                        throw new Failure(400, where + " is 10 or 16");
                    }
                    out.addProperty(key, value.getAsInt());
                }
                case "none" -> {
                    if (!value.isJsonArray()) throw new Failure(400, where + " is a list of integers");
                    JsonArray list = new JsonArray();
                    for (com.google.gson.JsonElement item : value.getAsJsonArray()) {
                        if (!item.isJsonPrimitive() || !item.getAsJsonPrimitive().isNumber()
                                || item.getAsDouble() != Math.rint(item.getAsDouble())) {
                            throw new Failure(400, where + " is a list of integers");
                        }
                        list.add(item.getAsLong());
                    }
                    out.add(key, list);
                }
                default -> throw new Failure(400, "display of " + field + " has no key " + key
                    + " (kind, unit, scale, offset, signed, base, none)");
            }
        }
        if (!out.has("kind")) throw new Failure(400, "display of " + field + " needs kind");
        return out;
    }

    private static java.util.Map<String, String> fieldComments(DataType type) {
        DataType base = type instanceof ghidra.program.model.data.TypeDef def ? def.getBaseDataType() : type;
        java.util.Map<String, String> comments = new java.util.LinkedHashMap<>();
        if (base instanceof ghidra.program.model.data.Composite composite) {
            for (ghidra.program.model.data.DataTypeComponent component : composite.getDefinedComponents()) {
                String comment = component.getComment();
                if (comment != null && !comment.isEmpty()) comments.put(ExportCode.fieldName(component), comment);
            }
        } else if (base instanceof ghidra.program.model.data.Enum values) {
            for (String member : values.getNames()) {
                String comment = values.getComment(member);
                if (comment != null && !comment.isEmpty()) comments.put(member, comment);
            }
        }
        return comments;
    }

    /** Puts kept comments back on the types that replaced them; answers how many landed. */
    private int restoreComments(DataType resolved, java.util.Map<String, java.util.Map<String, String>> kept) {
        int restored = 0;
        for (java.util.Map.Entry<String, java.util.Map<String, String>> entry : kept.entrySet()) {
            DataType type = find(program.getDataTypeManager(), entry.getKey());
            if (type == null || type.getDataTypeManager() != program.getDataTypeManager()) continue;
            DataType base = type instanceof ghidra.program.model.data.TypeDef def ? def.getBaseDataType() : type;
            for (java.util.Map.Entry<String, String> comment : entry.getValue().entrySet()) {
                if (comment(base, comment.getKey(), comment.getValue())) restored++;
            }
        }
        return restored;
    }

    /**
     * What holds a name in a function's namespace, for a rename Ghidra refused
     * because the name was taken: the refusal alone names neither address nor
     * kind, and a symbol no decompiled variable shows is otherwise invisible.
     */
    private static String firstUseOf(Function function, ghidra.program.model.listing.Variable variable) {
        return hex(function.getEntryPoint().addWrap(variable.getFirstUseOffset()));
    }

    /** What a storage holds now, for a refusal: the decompiler's symbols and the table's variables. */
    private String candidates(Function function, HighFunction high, String storage) {
        java.util.Set<String> found = new java.util.LinkedHashSet<>();
        Iterator<HighSymbol> symbols = high.getLocalSymbolMap().getSymbols();
        while (symbols.hasNext()) {
            HighSymbol symbol = symbols.next();
            if (!symbol.getStorage().toString().equals(storage)) continue;
            Address first = symbol.getPCAddress();
            found.add(symbol.getName() + (symbol.isParameter() ? " (parameter " + symbol.getCategoryIndex() + ")"
                : " (first_use " + (first == null ? "none" : hex(first)) + ")"));
        }
        for (ghidra.program.model.listing.Variable variable : function.getLocalVariables()) {
            if (!variable.getVariableStorage().toString().equals(storage)) continue;
            found.add(variable.getName() + " (first_use " + firstUseOf(function, variable) + ")");
        }
        return found.isEmpty() ? "that storage holds nothing now" : "that storage holds " + String.join(", ", found);
    }

    private String holderOf(String name, Function function) {
        if (name == null) return "";
        StringBuilder holders = new StringBuilder();
        java.util.Iterator<ghidra.program.model.symbol.Symbol> symbols =
            program.getSymbolTable().getSymbols(name, function).iterator();
        while (symbols.hasNext()) {
            ghidra.program.model.symbol.Symbol symbol = symbols.next();
            holders.append(holders.length() == 0 ? " — the name is already held by " : "; ")
                   .append(symbol.getSymbolType().toString().toLowerCase(java.util.Locale.ROOT))
                   .append(" at ").append(hex(symbol.getAddress()));
            // The address alone is the storage space's, which no call takes;
            // the variable's storage is what to rename it by.
            if (symbol.getObject() instanceof ghidra.program.model.listing.Variable variable) {
                holders.append(" (storage ").append(variable.getVariableStorage());
                if (!(variable instanceof Parameter)) holders.append(", first_use ").append(firstUseOf(function, variable));
                holders.append(")");
            }
        }
        return holders.toString();
    }

    /** A field's or an enum member's comment; false when the type has no such member. */
    private static boolean comment(DataType type, String member, String text) {
        String value = text.isBlank() ? null : text;
        if (type instanceof ghidra.program.model.data.Composite composite) {
            for (ghidra.program.model.data.DataTypeComponent component : composite.getDefinedComponents()) {
                if (member.equals(ExportCode.fieldName(component))) {
                    component.setComment(value);
                    return true;
                }
            }
            return false;
        }
        if (type instanceof ghidra.program.model.data.Enum values && values.contains(member)) {
            long number = values.getValue(member);
            values.remove(member);
            values.add(member, number, value == null ? "" : value);
            return true;
        }
        return false;
    }

    /**
     * A type by name as the program holds it, as the shared review archive
     * holds it now — read afresh, since another owner may have published
     * into it since this one opened — and as EDK2's archive holds it, each
     * as C and as fields with their offsets: what a review needs to bring
     * its own definition in line with the one `publish` reported.
     */
    private JsonObject readType(Map<String, String> query) throws Exception {
        String name = query.get("name");
        if (name == null || name.isBlank()) throw new Failure(400, "name the type: ?name=");
        name = name.trim();
        JsonObject answer = identity();
        answer.addProperty("name", name);
        // A typedef and the structure it names differ by one underscore, and a
        // reader who has the tag asks by it: `_NAME` finds what `NAME` names
        // and the other way round.
        String alternate = name.startsWith("_") ? name.substring(1) : "_" + name;
        DataType here = findAny(program.getDataTypeManager(), name, alternate);
        answer.add("program", TypeText.describe(here));
        // The review's displays of its fields, read back as they were set.
        if (here != null && answer.get("program").isJsonObject()) {
            JsonObject displays = Harvest.displays(program).get(here.getName());
            if (displays != null && displays.size() > 0) answer.getAsJsonObject("program").add("display", displays);
        }
        DataType inShared = null;
        if (isArchive(reviewTypes)) {
            File copy = File.createTempFile("review-types-", ".gdt");
            try {
                try (FileChannel channel = lockChannel(); FileLock lock = channel.lock()) {
                    Files.copy(reviewTypes.toPath(), copy.toPath(), StandardCopyOption.REPLACE_EXISTING);
                    JsonObject withdrawn = readWithdrawn();
                    String taken = withdrawn.has(name) ? name : withdrawn.has(alternate) ? alternate : null;
                    if (taken != null) answer.add("withdrawn", withdrawn.get(taken));
                }
                FileDataTypeManager shared = FileDataTypeManager.openFileArchive(copy, false);
                try {
                    inShared = findAny(shared, name, alternate);
                    answer.add("shared", TypeText.describe(inShared));
                    if (here != null && inShared != null) {
                        // The same as the publish's merge reads it — a typedef
                        // that only renames its function is that function, a
                        // member's type name is compared as well — and with
                        // the same texts. Not Ghidra's `isEquivalent` first: a
                        // copy taken from the shared types keeps their
                        // identity, and it answered true for that copy laid
                        // out again (0x28 against 0x18).
                        answer.addProperty("same", sameShape(here, inShared, new java.util.HashSet<>())
                            && sameTexts(here, inShared) && !memberTypesRenamed(here, inShared));
                    }
                } finally {
                    shared.close();
                }
            } finally {
                copy.delete();
            }
        } else {
            answer.add("shared", com.google.gson.JsonNull.INSTANCE);
        }
        if (inShared != null && boardTypes()) {
            JsonObject origins = readOrigins(reviewTypes);
            String writer = originOf(origins, inShared.getName());
            if (writer.isEmpty()) writer = originOf(origins, twin(inShared.getName()));
            if (!writer.isEmpty() && !writer.equals(string(identity(), "module", ""))) {
                answer.addProperty("shared_from", writer);
                answer.addProperty("shared_note", "another board's: its values and comments are that board's. "
                    + "Check them against this one before taking the type");
            }
        }
        DataType inEdk2 = archive == null ? null : findAny(archive, name, alternate);
        answer.add("edk2", TypeText.describe(inEdk2));
        DataType anywhere = here != null ? here : inShared != null ? inShared : inEdk2;
        answer.addProperty("found", anywhere != null);
        if (anywhere != null) {
            if (!anywhere.getName().equals(name)) answer.addProperty("resolved", anywhere.getName());
        } else {
            // Nothing by either spelling: say so, and list what is close, so a
            // miss is not read as "the type is gone".
            answer.add("near", near(name));
        }
        return answer;
    }

    /** A type by its name or its tag; the first found, or null. */
    private static DataType findAny(ghidra.program.model.data.DataTypeManager manager, String name, String alternate) {
        DataType found = find(manager, name);
        return found != null ? found : find(manager, alternate);
    }

    /** The program's type names close to one that was not found — the tag's underscore aside. */
    private JsonArray near(String name) {
        String needle = (name.startsWith("_") ? name.substring(1) : name).toLowerCase(java.util.Locale.ROOT);
        JsonArray near = new JsonArray();
        Iterator<DataType> all = program.getDataTypeManager().getAllDataTypes();
        while (all.hasNext() && near.size() < 10) {
            DataType type = all.next();
            if (type instanceof ghidra.program.model.data.BuiltInDataType) continue;
            String plain = type.getName().startsWith("_") ? type.getName().substring(1) : type.getName();
            if (plain.toLowerCase(java.util.Locale.ROOT).contains(needle)) near.add(type.getName());
        }
        return near;
    }

    /**
     * The type of that name. Ghidra's lookup ignores a `.conflict` suffix and
     * answers the base type first, so a copy asked for by its own name came
     * back as its base (issue 0d3b3e59): the exact name wins, and a
     * `.conflict` name nobody holds is nothing.
     */
    private static DataType find(ghidra.program.model.data.DataTypeManager manager, String name) {
        java.util.List<DataType> found = new java.util.ArrayList<>();
        manager.findDataTypes(name, found);
        for (DataType type : found) {
            if (type.getName().equals(name)) return type;
        }
        if (name.matches(".*\\.conflict\\d*")) return null;
        return found.isEmpty() ? null : found.get(0);
    }

    /**
     * The shared review types a program takes a type from as soon as a write
     * names it. An EC's program takes none by itself: they say what another
     * board means by the name, and a review asks for one with `take_shared`.
     */
    private FileDataTypeManager reviewImports() {
        return boardTypes() ? null : reviewArchive;
    }

    /** What a refusal for an unknown type adds where another board shares one by that name; else nothing. */
    private String otherBoards(String name) {
        if (!boardTypes() || reviewArchive == null || find(reviewArchive, name) == null) return "";
        return "The shared review types hold a `" + name + "` of another board: read it with "
            + "`ghidra_type_definition`, check its values and comments against this board, and take it with "
            + "`ghidra_type` and `take_shared` if they hold here too. ";
    }

    /**
     * Brings into the program every type `text` names that the program does
     * not hold but the EDK2 archive does — `VOID`, a protocol, a PI table —
     * so a signature or a variable can be written the way EDK2 spells it.
     */
    private void importTypes(String text) {
        ecBaseTypes();
        if (archive == null && reviewImports() == null) return;
        java.util.regex.Matcher words = java.util.regex.Pattern.compile("[A-Za-z_][A-Za-z0-9_]*").matcher(text);
        while (words.find()) {
            String word = words.group();
            java.util.List<DataType> here = new java.util.ArrayList<>();
            program.getDataTypeManager().findDataTypes(word, here);
            if (!here.isEmpty()) continue;
            // Another review's type first, then EDK2's.
            for (FileDataTypeManager source : new FileDataTypeManager[] {reviewImports(), archive}) {
                if (source == null) continue;
                java.util.List<DataType> there = new java.util.ArrayList<>();
                source.findDataTypes(word, there);
                if (!there.isEmpty()) {
                    program.getDataTypeManager().resolve(there.get(0), DataTypeConflictHandler.DEFAULT_HANDLER);
                    break;
                }
            }
        }
    }

    /**
     * An EC program (NDS32 or 8051) has no EDK2 archive: its base types (`UINT8`,
     * `BOOLEAN`, `UINTN`…) are typedefs at the root, which the EC pass adds as
     * the module is made. A project made before that gets them here, at its
     * first write that reads a type — in the write's transaction, never from
     * a read.
     */
    private void ecBaseTypes() {
        String processor = program.getLanguage().getProcessor().toString();
        if (!"NDS32".equalsIgnoreCase(processor) && !"8051".equals(processor)) return;
        if (program.getCurrentTransactionInfo() == null) return;
        ApplyItEc.baseTypes(program);
    }

    /** The EDK2 base names a C parse can read in this program: held, or in an archive it imports from. */
    private java.util.List<String> baseTypeNames() {
        java.util.List<String> names = new java.util.ArrayList<>();
        for (String[] base : ApplyItEc.BASE_TYPES) {
            boolean known = find(program.getDataTypeManager(), base[0]) != null;
            for (FileDataTypeManager source : new FileDataTypeManager[] {reviewImports(), archive}) {
                if (!known && source != null) known = find(source, base[0]) != null;
            }
            if (known) names.add(base[0]);
        }
        names.add("VOID");
        return names;
    }

    /**
     * The words of a parse refusal: the parser stops at a type it does not
     * know with `Encountered <IDENTIFIER> "BOOL"`, which says nothing of a
     * type; when that word is no type here, the refusal says so and lists the
     * base names that are.
     */
    private static final java.util.Set<String> C_WORDS = java.util.Set.of("void", "char", "short", "int", "long",
        "float", "double", "bool", "_Bool", "signed", "unsigned", "const", "volatile", "struct", "union", "enum");

    /** A type by that name in the program or an archive it imports from. */
    private boolean knownType(String name) {
        if (C_WORDS.contains(name)) return true;
        if (find(program.getDataTypeManager(), name) != null) return true;
        for (FileDataTypeManager source : new FileDataTypeManager[] {reviewImports(), archive}) {
            if (source != null && find(source, name) != null) return true;
        }
        return false;
    }

    private static String maskedWord(String text, int length, String said, boolean unknown) {
        java.util.regex.Matcher column = java.util.regex.Pattern.compile("column (\\d+)").matcher(said);
        int at = column.find() ? Integer.parseInt(column.group(1)) - 1 : 0;
        java.util.regex.Matcher identifier = java.util.regex.Pattern.compile("[A-Za-z_][A-Za-z0-9_]*").matcher(text);
        String found = null, before = null, previous = null;
        int distance = Integer.MAX_VALUE;
        while (identifier.find()) {
            String candidate = identifier.group();
            if (candidate.length() == length && Math.abs(identifier.start() - at) < distance) {
                distance = Math.abs(identifier.start() - at);
                found = candidate;
                before = previous;
            }
            previous = candidate;
        }
        if (unknown && "__byteripper_signature".equals(found)) return before;
        return found;
    }

    private String parseRefusal(String message, String text) {
        String said = message == null ? "" : message.replaceAll("\\s+", " ").trim();
        java.util.regex.Matcher word = java.util.regex.Pattern
            .compile("<IDENTIFIER>\\W*\"\\s*([A-Za-z_][A-Za-z0-9_]*)").matcher(said);
        String name = word.find() ? word.group(1) : null;
        // Ghidra's parser hides the token's text behind as many `t`s; the
        // word of that length nearest the column is the one it met. Met at
        // the function's name, it took the word before for a name: that word
        // is what it does not know.
        if (name != null && name.matches("t+")) {
            String met = maskedWord(text, name.length(), said, false);
            if (met != null) said = said.replace("\"" + name, "\"" + met.replace("__byteripper_signature", "<the function's name>"));
            name = maskedWord(text, name.length(), said, true);
        }
        // A type the parser does not know before a `*` reads to it as a
        // parameter's name, and it stops at the `*`: the words where a
        // type stands are looked up instead.
        if (name == null || knownType(name)) {
            name = null;
            java.util.regex.Matcher place = java.util.regex.Pattern
                .compile("(?:^|[(,])\\s*(?:(?:const|volatile|struct|union|enum|signed|unsigned)\\s+)*([A-Za-z_][A-Za-z0-9_]*)")
                .matcher(text);
            while (name == null && place.find()) {
                if (!knownType(place.group(1)) && !C_WORDS.contains(place.group(1))) name = place.group(1);
            }
            if (name == null) return said;
        }
        return "unknown type `" + name + "` (" + said + "). " + otherBoards(name) + "The base types this module has: "
            + String.join(", ", baseTypeNames())
            + ", and C's own (void, char, short, int, long, long long, their unsigned forms, bool)";
    }

    /**
     * EDK2's spelling without its macros, which are not types: `VOID` is
     * `void`, `CONST` is `const`, and `IN`, `OUT`, `OPTIONAL`, `EFIAPI` say
     * nothing a C parser reads.
     */
    static String edk2(String text) {
        return text.replaceAll("\\bVOID\\b", "void")
                   .replaceAll("\\bCONST\\b", "const")
                   .replaceAll("\\b(IN|OUT|OPTIONAL|EFIAPI)\\b", " ")
                   .replaceAll("\\s+", " ").trim();
    }

    /**
     * A type's C in EDK2's spelling, as the parser reads it: the macros of
     * `edk2` in the code, a comment left as it was written, and the lines
     * where they were — a prototype in a member reads as a signature does
     * (issue bab008b6).
     */
    static String edk2C(String c) {
        StringBuilder out = new StringBuilder();
        java.util.regex.Matcher comments = java.util.regex.Pattern
            .compile("(?s)/\\*.*?\\*/|//[^\\n]*|\"(?:\\\\.|[^\"\\\\])*\"").matcher(c);
        int at = 0;
        while (comments.find()) {
            out.append(edk2Code(c.substring(at, comments.start()))).append(comments.group());
            at = comments.end();
        }
        return out.append(edk2Code(c.substring(at))).toString();
    }

    private static String edk2Code(String code) {
        return code.replaceAll("\\bVOID\\b", "void")
                   .replaceAll("\\bCONST\\b", "const")
                   .replaceAll("\\b(IN|OUT|OPTIONAL|EFIAPI)\\b", " ");
    }

    private DataType type(String text) throws Failure {
        text = edk2(text);
        if (text.startsWith("/")) return typeAtPath(text);
        importTypes(text);
        String paired = pointerTypedefPath(text);
        if (paired != null) return typeAtPath(paired);
        try {
            DataType type = new DataTypeParser(program.getDataTypeManager(), program.getDataTypeManager(),
                                               null, DataTypeParser.AllowedDataTypes.ALL).parse(text);
            if (type == null) throw new Failure(400, "no type " + text);
            return type;
        } catch (Failure failure) {
            throw failure;
        } catch (Exception error) {
            throw new Failure(400, "no type " + text + ": " + ambiguity(text, error.getMessage()));
        }
    }

    /**
     * A type by its full path, with any `*` after it. EDK2's function pointers
     * are held twice under one name, the typedef and its function type, and
     * only the path says which is meant. The parser does not read paths.
     */
    private DataType typeAtPath(String text) throws Failure {
        java.util.regex.Matcher parts = java.util.regex.Pattern
            .compile("^(/[^*\\[]*?)\\s*((?:\\*\\s*)*)((?:\\[\\s*[0-9A-Fa-fxX]+\\s*\\]\\s*)*)$").matcher(text);
        if (!parts.matches()) throw new Failure(400, "no type " + text);
        ghidra.program.model.data.DataTypeManager manager = program.getDataTypeManager();
        DataType type = manager.getDataType(parts.group(1));
        for (FileDataTypeManager source : new FileDataTypeManager[] {reviewImports(), archive}) {
            if (type != null || source == null) continue;
            DataType there = source.getDataType(parts.group(1));
            if (there != null) type = manager.resolve(there, DataTypeConflictHandler.DEFAULT_HANDLER);
        }
        if (type == null) throw new Failure(400, "no type " + text);
        for (char mark : parts.group(2).toCharArray()) {
            if (mark == '*') type = new ghidra.program.model.data.PointerDataType(type, manager);
        }
        // `T[2][3]` is two of three T: the last bound is the innermost.
        java.util.List<Integer> bounds = new java.util.ArrayList<>();
        java.util.regex.Matcher bound = java.util.regex.Pattern.compile("\\[\\s*([0-9A-Fa-fxX]+)\\s*\\]").matcher(parts.group(3));
        while (bound.find()) {
            int count;
            try { count = Integer.decode(bound.group(1)); } catch (NumberFormatException error) { count = 0; }
            if (count <= 0) throw new Failure(400, "no type " + text + ": an array of " + bound.group(1));
            bounds.add(count);
        }
        for (int at = bounds.size() - 1; at >= 0; at--) {
            type = new ghidra.program.model.data.ArrayDataType(type, bounds.get(at), type.getLength(), manager);
        }
        return type;
    }

    /**
     * `typedef R (*X)(…)` holds X twice: the pointer typedef and the function
     * definition it points to, under /functions. That pair is no ambiguity —
     * the bare name means the typedef (issue 50d8733a). Answers the text with
     * the typedef's path in place of the name, or null when the name is not
     * such a pair or the text is not `X`, `*`s and `[N]`s.
     */
    private String pointerTypedefPath(String text) {
        java.util.regex.Matcher parts = java.util.regex.Pattern
            .compile("^([A-Za-z_][A-Za-z0-9_]*)(\\s*(?:\\*\\s*)*(?:\\[\\s*[0-9A-Fa-fxX]+\\s*\\]\\s*)*)$").matcher(text);
        if (!parts.matches()) return null;
        java.util.List<DataType> held = new java.util.ArrayList<>();
        program.getDataTypeManager().findDataTypes(parts.group(1), held);
        if (held.size() != 2) return null;
        for (int at = 0; at < 2; at++) {
            DataType one = held.get(at), other = held.get(1 - at);
            if (one instanceof ghidra.program.model.data.TypeDef def
                && def.getDataType() instanceof ghidra.program.model.data.Pointer pointer
                && other instanceof ghidra.program.model.data.FunctionDefinition
                && pointer.getDataType() != null
                && pointer.getDataType().isEquivalent(other)) {
                return def.getPathName() + parts.group(2).trim();
            }
        }
        return null;
    }

    /**
     * Ghidra's parser answers "unrecognized" for a name it holds twice with
     * different definitions, since it has nobody to ask which. Said as it is,
     * with the holders, because the name plainly does exist.
     */
    private String ambiguity(String text, String message) {
        java.util.regex.Matcher words = java.util.regex.Pattern.compile("[A-Za-z_][A-Za-z0-9_]*").matcher(text);
        while (words.find()) {
            java.util.List<DataType> held = new java.util.ArrayList<>();
            program.getDataTypeManager().findDataTypes(words.group(), held);
            if (held.size() < 2) continue;
            java.util.List<String> paths = new java.util.ArrayList<>();
            for (DataType type : held) paths.add(type.getPathName());
            return "the program holds " + words.group() + " " + held.size() + " times, differently: "
                + String.join(", ", paths) + " — name the one meant by its path, or delete a copy that is wrong";
        }
        return message;
    }

    // MARK: - Program

    /**
     * An offset from a function's entry as an entry holds it: `%X` of a long, so
     * code before the entry, a loop head the body jumps back to, reads as
     * 0xFFFFFFFFFFFFFFFA, which `Long.decode` refuses.
     */
    private static long relative(String text) {
        return text.startsWith("0x") || text.startsWith("0X")
            ? Long.parseUnsignedLong(text.substring(2), 16) : Long.decode(text);
    }

    /**
     * A thunk has no variables of its own: Ghidra answers its parameters,
     * locals and their namespace with its target's, so a name given to a
     * thunk's local lands in the target — or clashes there, and the refusal
     * blamed a name the thunk never held — and a reset would clear the
     * target's names. The thunk's C is the decompiler's view of one call; no
     * store keeps it, as a thunk has no body to review.
     */
    private void refuseThunkVariables(Function function, String verb) throws Failure {
        if (!function.isThunk()) return;
        Function target = function.getThunkedFunction(true);
        String to = target == null ? "its target" : target.getName() + " (" + hex(target.getEntryPoint()) + ")";
        throw new Failure(409, function.getName() + " is a thunk of " + to + ": Ghidra keeps a thunk's parameters and "
            + "locals as its target's, so they cannot be " + verb + " here, and the store keeps no C for a thunk. "
            + "Name the variables in the target; nothing was changed");
    }

    private Function functionAt(String text) throws Failure {
        Address address = address(text);
        Function function = program.getFunctionManager().getFunctionAt(address);
        if (function == null) function = program.getFunctionManager().getFunctionContaining(address);
        if (function == null) throw new Failure(404, "no function at " + text);
        return function;
    }

    private Address address(String text) throws Failure {
        String digits = text.startsWith("0x") || text.startsWith("0X") ? text.substring(2) : text;
        try {
            long offset = Long.parseUnsignedLong(digits, 16);
            return ExportCode.addressMap.at(program, offset);
        } catch (Exception error) {
            throw new Failure(400, text + " is not an address");
        }
    }

    /**
     * A function's decompilation, kept until the program changes: a rename
     * changes the C of the function and of every caller, so any change
     * empties the whole cache, and a function is decompiled again only when
     * it is read.
     */
    /** Whether the decompiled function holds a variable of this name. */
    private boolean decompilerShows(Function function, String name) {
        DecompileResults results = decompile(function);
        HighFunction high = results == null ? null : results.getHighFunction();
        if (high == null) return false;
        Iterator<HighSymbol> symbols = high.getLocalSymbolMap().getSymbols();
        while (symbols.hasNext()) {
            if (symbols.next().getName().equals(name)) return true;
        }
        return false;
    }

    private DecompileResults decompile(Function function) {
        long now = program.getModificationNumber();
        if (now != decompiledAt) {
            decompiled.clear();
            decompiledAt = now;
        }
        return decompiled.computeIfAbsent(function.getEntryPoint(),
            entry -> decompilers.decompile(function, 120, TaskMonitor.DUMMY));
    }

    private JsonObject reference(Reference reference) {
        JsonObject item = new JsonObject();
        item.addProperty("from", hex(reference.getFromAddress()));
        item.addProperty("to", hex(reference.getToAddress()));
        item.addProperty("type", reference.getReferenceType().getName());
        Function from = program.getFunctionManager().getFunctionContaining(reference.getFromAddress());
        if (from != null) item.addProperty("function", hex(from.getEntryPoint()));
        return item;
    }

    // MARK: - Plumbing

    private static String hex(Address address) {
        return "0x" + Long.toHexString(ExportCode.linear(address)).toUpperCase();
    }

    private static String hexBytes(byte[] bytes) {
        StringBuilder builder = new StringBuilder();
        for (byte value : bytes) {
            if (builder.length() > 0) builder.append(' ');
            builder.append(String.format("%02X", value & 0xFF));
        }
        return builder.toString();
    }

    private static JsonObject body(HttpExchange exchange) throws Failure {
        try {
            String text = new String(exchange.getRequestBody().readAllBytes(), StandardCharsets.UTF_8);
            if (text.isBlank()) return new JsonObject();
            JsonElement element = JsonParser.parseString(text);
            if (!element.isJsonObject()) throw new Failure(400, "the body is not a JSON object");
            return element.getAsJsonObject();
        } catch (Failure failure) {
            throw failure;
        } catch (Exception error) {
            throw new Failure(400, "the body is not JSON: " + error.getMessage());
        }
    }

    private static String required(JsonObject body, String name) throws Failure {
        String value = string(body, name, null);
        if (value == null || value.isEmpty()) throw new Failure(400, name + " is required");
        return value;
    }

    /** An equate's `value`: decimal or 0x hex, either with a leading minus (`-0x80`). */
    static long immediateValue(String text) throws Failure {
        try {
            boolean negative = text.startsWith("-");
            String digits = negative ? text.substring(1) : text;
            long value = digits.startsWith("0x") || digits.startsWith("0X")
                ? Long.parseUnsignedLong(digits.substring(2), 16) : Long.parseLong(digits);
            return negative ? -value : value;
        } catch (NumberFormatException | IndexOutOfBoundsException error) {
            throw new Failure(400, text + " is not a number");
        }
    }

    private static String string(JsonObject body, String name, String fallback) {
        JsonElement value = body.get(name);
        return value == null || value.isJsonNull() ? fallback : value.getAsString();
    }

    private static int integer(JsonObject body, String name, int fallback) throws Failure {
        JsonElement value = body.get(name);
        if (value == null || value.isJsonNull()) return fallback;
        try {
            return value.getAsInt();
        } catch (Exception error) {
            throw new Failure(400, name + " is not a number");
        }
    }

    private static int integer(Map<String, String> query, String name, int fallback) throws Failure {
        String value = query.get(name);
        if (value == null) return fallback;
        try {
            return Math.max(0, Integer.parseInt(value));
        } catch (NumberFormatException error) {
            throw new Failure(400, name + " is not a number");
        }
    }

    private static Map<String, String> query(String raw) {
        Map<String, String> map = new HashMap<>();
        if (raw == null || raw.isEmpty()) return map;
        for (String pair : raw.split("&")) {
            String[] parts = pair.split("=", 2);
            map.put(URLDecoder.decode(parts[0], StandardCharsets.UTF_8),
                    parts.length > 1 ? URLDecoder.decode(parts[1], StandardCharsets.UTF_8) : "");
        }
        return map;
    }

    private void json(HttpExchange exchange, int status, JsonObject answer) throws Exception {
        byte[] bytes = (gson.toJson(answer) + "\n").getBytes(StandardCharsets.UTF_8);
        exchange.getResponseHeaders().set("Content-Type", "application/json");
        exchange.sendResponseHeaders(status, bytes.length);
        try (OutputStream body = exchange.getResponseBody()) { body.write(bytes); }
    }

    private void error(HttpExchange exchange, int status, String message) {
        try {
            JsonObject answer = new JsonObject();
            answer.addProperty("error", message);
            json(exchange, status, answer);
        } catch (Exception ignored) {
            exchange.close();
        }
    }
}
