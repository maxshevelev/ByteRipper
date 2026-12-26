import CodeAnalysis
import Foundation
import PlatformKit

/// What `GhidraHost` refuses, in the words the client shows.
public struct GhidraHostError: Error, Equatable, Sendable, CustomStringConvertible {
    public enum Kind: String, Sendable {
        /// No Ghidra, no JDK, or a build that failed.
        case install
        /// No project, or the module's bytes do not match.
        case project
        /// The owner did not start, or does not answer.
        case owner
        /// The owner refused a call; `status` is its HTTP status.
        case refused
    }

    public let kind: Kind
    public let status: Int
    public private(set) var message: String
    /// The rights a server's 403 names as lacking, by name — `ghidra.use` —
    /// so a client can say which without reading the sentence.
    public let rights: [String]
    /// The refusal by name, from the call's own list (`Design/TOOL_CONTRACTS.md`
    /// §4) — `overlap` — for code to read instead of the sentence.
    public let code: String?
    /// The names an owner's refusal lists as a field (a `taken_type`'s held
    /// types), for code to read instead of the sentence.
    public var names: [String] = []
    /// The same refusal with more said after it.
    func adding(_ more: [String]) -> GhidraHostError {
        guard !more.isEmpty else { return self }
        var error = self
        error.message = ([message] + more).joined(separator: "; ")
        return error
    }

    /// A `taken_type` the writer's way may open (§16.1 L2).
    public var writersWay = false
    /// The revision a done stored before it was refused.
    public var storedRevision: Int?

    public init(_ kind: Kind, _ message: String, status: Int = 0, rights: [String] = [], code: String? = nil) {
        self.kind = kind
        self.message = message
        self.status = status
        self.rights = rights
        self.code = code
    }

    public var description: String { message }
}

/// A Ghidra installation and the JDK that runs it — the home is given, read
/// from `GHIDRA_HOME`, or taken as the newest `ghidra_*` install.
public struct GhidraInstall: Equatable, Sendable {
    public let home: URL
    public let version: String
    public let jdk: URL

    public var analyzeHeadless: URL { home.appendingPathComponent("support/analyzeHeadless") }

    /// The environment Ghidra's own launch scripts run in: `JAVA_HOME` named,
    /// so they use the JDK this install was found with.
    public var environment: [String: String] {
        var variables = ProcessInfo.processInfo.environment
        variables["JAVA_HOME"] = jdk.path
        return variables
    }

    /// Makes the folder Ghidra caches files in for a user, whole. Every Ghidra
    /// process makes it at its start if it is missing, and of two that start
    /// at once on a new machine one fails: "Failed to init global cache".
    static func prepareCache(user: String, in root: URL = URL(fileURLWithPath: "/var/tmp", isDirectory: true)) {
        guard !user.isEmpty, !user.contains("/") else { return }
        try? FileManager.default.createDirectory(
            at: root.appendingPathComponent("\(user)-ghidra/fscache2/new", isDirectory: true),
            withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    }

    public var java: URL { jdk.appendingPathComponent("bin/java") }

    /// The language patches this install was compiled with (x86, NDS32), as
    /// `Scripts/make-patched-ghidra.sh` marks it — what the owner's `hello`
    /// says; nil for a stock Ghidra.
    public var languagePatch: String? { patch("byteripper-language-patch") }

    /// The language patches this install carries for one processor (`x86`,
    /// `NDS32`): what a module of that processor is made with.
    public func languagePatch(for processor: String) -> String? {
        LanguagePatches.for(processor, in: languagePatch)
    }

    /// The decompiler patches this install was built with, joined by `+`
    /// (`stack-params-1+equates-1+enum-values-2+volatile-bitfields-1+volatile-reads-1+brace-else-1+split-store-1`); nil for a stock Ghidra.
    /// Not part of a project's environment: it changes the C printed, not the
    /// program kept.
    public var decompilerPatch: String? { patch("byteripper-decompiler-patch") }

    private func patch(_ name: String) -> String? {
        let marker = home.appendingPathComponent(name)
        guard let text = try? String(contentsOf: marker, encoding: .utf8) else { return nil }
        let line = text.split(separator: "\n").first.map { $0.trimmingCharacters(in: .whitespaces) }
        return line?.isEmpty == false ? line : nil
    }

    /// The oldest Ghidra this build runs on, and the JDK it needs: 12.2 runs
    /// on no JDK older than 25. The releases before it are not supported —
    /// the owner compiles against the install's own jars, and a build nobody
    /// tests is worse than a refusal that says which install to name.
    public static let oldestVersion = "12.2"
    public static let jdkFloor = 25

    /// The install named, else `GHIDRA_HOME`, else the newest `ghidra_*` in
    /// the usual places; and the JDK that runs it.
    public static func find(home explicit: URL? = nil,
                            environment: [String: String] = ProcessInfo.processInfo.environment) throws -> GhidraInstall {
        let home = try findHome(explicit, environment: environment)
        let version = version(of: home)
        if isTooOld(version) {
            throw GhidraHostError(.install, "Ghidra \(version) at \(home.path): this build runs on "
                                  + "\(oldestVersion) or newer — name a newer install, or set GHIDRA_HOME")
        }
        return GhidraInstall(home: home, version: version, jdk: try findJDK(environment: environment))
    }

    /// Whether a version is before `oldestVersion`. A version that cannot be
    /// read — an install whose properties are missing — is not refused: the
    /// refusal is for a Ghidra known to be older, not for one not understood.
    static func isTooOld(_ version: String) -> Bool {
        let parts = version.split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
        guard parts.count >= 2 else { return false }
        let wanted = oldestVersion.split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
        return [parts[0], parts[1]].lexicographicallyPrecedes(wanted)
    }

    static func isGhidra(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.appendingPathComponent("support/analyzeHeadless").path)
    }

    static func findHome(_ explicit: URL?, environment: [String: String]) throws -> URL {
        if let explicit {
            guard isGhidra(explicit) else {
                throw GhidraHostError(.install, "\(explicit.path): no support/analyzeHeadless there")
            }
            return explicit
        }
        if let named = environment["GHIDRA_HOME"].map({ URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) }),
           isGhidra(named) {
            return named
        }
        let home = FileManager.default.homeDirectoryForCurrentUser
        let roots = [home.appendingPathComponent("Projects/ghidra"), home.appendingPathComponent("ghidra"),
                     URL(fileURLWithPath: "/Applications"), URL(fileURLWithPath: "/opt")]
        var candidates: [URL] = []
        for root in roots {
            let entries = (try? FileManager.default.contentsOfDirectory(
                at: root, includingPropertiesForKeys: nil)) ?? []
            candidates += entries.filter { $0.lastPathComponent.hasPrefix("ghidra_") && isGhidra($0) }
        }
        // The newest by the numbers in the folder's name.
        func numbers(_ url: URL) -> [Int] {
            url.lastPathComponent.split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
        }
        guard let newest = candidates.max(by: { numbers($0).lexicographicallyPrecedes(numbers($1)) }) else {
            throw GhidraHostError(.install, "no Ghidra found: name its folder, or set GHIDRA_HOME to the folder "
                                  + "that holds support/analyzeHeadless")
        }
        return newest
    }

    static func version(of home: URL) -> String {
        let properties = (try? String(contentsOf: home.appendingPathComponent("Ghidra/application.properties"),
                                      encoding: .utf8)) ?? ""
        for line in properties.split(separator: "\n") where line.hasPrefix("application.version=") {
            return String(line.dropFirst("application.version=".count)).trimmingCharacters(in: .whitespaces)
        }
        return "unknown"
    }

    static func findJDK(environment: [String: String]) throws -> URL {
        if let named = environment["JAVA_HOME"], !named.isEmpty {
            return URL(fileURLWithPath: named)
        }
        guard let found = Platform.installedJDK(atLeast: jdkFloor) else {
            throw GhidraHostError(.install, "no JDK \(jdkFloor) or newer: install one, or set JAVA_HOME")
        }
        return found
    }

    /// Every jar of the install, which is the owner's classpath.
    public func classpath() -> [String] {
        let root = home.appendingPathComponent("Ghidra")
        guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil) else { return [] }
        var jars: [String] = []
        for case let url as URL in walker
        where url.pathExtension == "jar" && url.deletingLastPathComponent().lastPathComponent == "lib" {
            jars.append(url.path)
        }
        return jars.sorted()
    }
}
