import Foundation
import PlatformInterface

extension LinuxPlatform {
    /// The home trash of the freedesktop.org specification: the item under
    /// `files`, where it came from and when under `info`.
    public static func trash(_ item: URL) throws -> URL? {
        let data = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/share")
        return try trash(item, into: data.appendingPathComponent("Trash", isDirectory: true))
    }

    static func trash(_ item: URL, into trash: URL) throws -> URL {
        let files = trash.appendingPathComponent("files", isDirectory: true)
        let info = trash.appendingPathComponent("info", isDirectory: true)
        for folder in [files, info] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
        }
        var name = item.lastPathComponent
        if FileManager.default.fileExists(atPath: files.appendingPathComponent(name).path) {
            name += "." + UUID().uuidString
        }
        let stamp = DateFormatter()
        stamp.locale = Locale(identifier: "en_US_POSIX")
        stamp.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        let path = item.standardizedFileURL.path
            .addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? item.path
        let record = info.appendingPathComponent(name + ".trashinfo")
        try Data("[Trash Info]\nPath=\(path)\nDeletionDate=\(stamp.string(from: Date()))\n".utf8).write(to: record)
        let target = files.appendingPathComponent(name)
        do {
            try FileManager.default.moveItem(at: item, to: target)
        } catch {
            try? FileManager.default.removeItem(at: record)
            throw error
        }
        return target
    }

    public static func zip(_ folder: URL, into archive: URL) throws {
        try run("zip", ["-q", "-r", "-X", archive.path, "."], in: folder)
    }

    public static func unzip(_ archive: URL, into folder: URL) throws {
        try run("unzip", ["-q", archive.path, "-d", folder.path])
    }

    private static func run(_ tool: String, _ arguments: [String], in folder: URL? = nil) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/" + tool)
        process.arguments = arguments
        process.currentDirectoryURL = folder
        // Names in an archive are UTF-8 whatever the service's locale is.
        process.environment = ProcessInfo.processInfo.environment.merging(["LC_ALL": "C.UTF-8"]) { $1 }
        let said = Pipe()
        process.standardError = said
        process.standardOutput = said
        do { try process.run() } catch { throw PlatformError("\(tool) is not installed") }
        let text = String(decoding: said.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw PlatformError("\(tool) \(arguments.joined(separator: " ")): "
                                + (text.isEmpty ? "status \(process.terminationStatus)" : text))
        }
    }

    public static var tar: URL { URL(fileURLWithPath: "/usr/bin/tar") }

    /// GNU tar's: a pattern is a name unless it is told otherwise, and an
    /// exclusion counts for the patterns after it.
    public static func tarExtraction(of archive: URL, into folder: URL,
                                     including: [String], excluding: [String]) -> [String] {
        ["-xzf", archive.path, "-C", folder.path, "--strip-components=1", "--wildcards", "--wildcards-match-slash"]
            + excluding.map { "--exclude=" + $0 } + including
    }

    public static func installedJDK(atLeast version: Int) -> URL? {
        var homes = ((try? FileManager.default.contentsOfDirectory(atPath: "/usr/lib/jvm")) ?? [])
            .map { URL(fileURLWithPath: "/usr/lib/jvm/" + $0) }
        homes += (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map {
            // <home>/bin/javac, through the links a distribution puts before it.
            URL(fileURLWithPath: String($0) + "/javac").resolvingSymlinksInPath()
                .deletingLastPathComponent().deletingLastPathComponent()
        }
        let found = homes.compactMap { home -> (home: URL, version: Int)? in
            guard FileManager.default.isExecutableFile(atPath: home.appendingPathComponent("bin/javac").path),
                  let release = try? String(contentsOf: home.appendingPathComponent("release"), encoding: .utf8),
                  let number = javaVersion(release), number >= version else { return nil }
            return (home, number)
        }
        return found.max { $0.version < $1.version }?.home
    }

    /// `JAVA_VERSION="25.0.1"` in a JDK's `release` file.
    static func javaVersion(_ release: String) -> Int? {
        for line in release.split(separator: "\n") where line.hasPrefix("JAVA_VERSION=\"") {
            return Int(line.dropFirst("JAVA_VERSION=\"".count).prefix { $0.isNumber })
        }
        return nil
    }
}
