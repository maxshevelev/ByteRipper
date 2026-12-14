import Foundation
import PlatformInterface

extension ApplePlatform {
    public static func trash(_ item: URL) throws -> URL? {
        var trashed: NSURL?
        try FileManager.default.trashItem(at: item, resultingItemURL: &trashed)
        return trashed as URL?
    }

    public static func zip(_ folder: URL, into archive: URL) throws {
        try ditto(["-c", "-k", "--norsrc", folder.path, archive.path])
    }

    public static func unzip(_ archive: URL, into folder: URL) throws {
        try ditto(["-x", "-k", archive.path, folder.path])
    }

    private static func ditto(_ arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        process.arguments = arguments
        let error = Pipe()
        process.standardError = error
        process.standardOutput = FileHandle.nullDevice
        try process.run()
        let said = error.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw PlatformError("ditto \(arguments.joined(separator: " ")): "
                                + (String(data: said, encoding: .utf8) ?? "status \(process.terminationStatus)"))
        }
    }

    public static var tar: URL { URL(fileURLWithPath: "/usr/bin/tar") }

    /// bsdtar's: its patterns need no switch to be read as patterns.
    public static func tarExtraction(of archive: URL, into folder: URL,
                                     including: [String], excluding: [String]) -> [String] {
        ["-xzf", archive.path, "-C", folder.path, "--strip-components", "1"]
            + including.flatMap { ["--include", $0] } + excluding.flatMap { ["--exclude", $0] }
    }

    public static func installedJDK(atLeast version: Int) -> URL? {
        guard let found = output("/usr/libexec/java_home", ["-v", "\(version)+"]), found.status == 0 else { return nil }
        let path = found.text.trimmingCharacters(in: .whitespacesAndNewlines)
        return path.isEmpty ? nil : URL(fileURLWithPath: path)
    }
}
