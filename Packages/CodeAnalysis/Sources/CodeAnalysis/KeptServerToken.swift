import Foundation

/// The token this Mac keeps for its analysis server, and the address it was
/// given for: two files side by side. The token goes to that address and to no
/// other, so an address mistyped or changed later is not handed it.
public struct KeptServerToken: Sendable {
    public let file: URL
    /// Beside the token: `token-address`, the server as `address(of:)` has it.
    public var addressFile: URL {
        file.deletingLastPathComponent().appendingPathComponent(file.lastPathComponent + "-address", isDirectory: false)
    }

    public init(file: URL) { self.file = file }

    /// `scheme://host:port`, the part of an address that says who is spoken
    /// to; nil for what is no web address.
    public static func address(of url: URL) -> String? {
        guard let scheme = url.scheme?.lowercased(), let host = url.host?.lowercased(), !host.isEmpty,
              let port = url.port ?? ["http": 80, "https": 443][scheme] else { return nil }
        return "\(scheme)://\(host):\(port)"
    }

    public func read() throws -> String? { try text(of: file) }

    /// The address the token was given for; nil where none is written, as
    /// builds before 2026-12-30 left it.
    public func address() throws -> String? { try text(of: addressFile) }

    /// Whether the token may be sent to `url`.
    public func isFor(_ url: URL) -> Bool {
        guard let kept = try? address() else { return false }
        return kept == Self.address(of: url)
    }

    /// Both files 0600, in a folder only this user may enter. In this order:
    /// cut short, it leaves no token, and never one beside another's address.
    public func write(_ token: String, for url: URL) throws {
        guard let address = Self.address(of: url) else { throw CodeAnalysisError.io("\(url): no address of a server") }
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try remove()
        try write(address, to: addressFile)
        try write(token.trimmingCharacters(in: .whitespacesAndNewlines), to: file)
    }

    /// Gives a token without an address the one the app has been using it with.
    public func adopt(_ url: URL) throws {
        guard try read()?.isEmpty == false, !FileManager.default.fileExists(atPath: addressFile.path),
              let address = Self.address(of: url) else { return }
        try write(address, to: addressFile)
    }

    /// The token first: an address alone gives nothing away.
    public func remove() throws {
        for url in [file, addressFile] where FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
    }

    private func text(of url: URL) throws -> String? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return try String(contentsOf: url, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func write(_ text: String, to url: URL) throws {
        guard FileManager.default.createFile(atPath: url.path, contents: Data((text + "\n").utf8),
                                             attributes: [.posixPermissions: 0o600]) else {
            throw CodeAnalysisError.io("\(url.path): cannot be written")
        }
    }
}
