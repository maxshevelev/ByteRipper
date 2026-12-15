import Foundation

/// How much the server holds open at once (`Design/SERVER_HEADLESS_PLAN.md`
/// decisions 11 and 12). Only open documents count: a missing row holds no
/// bytes. Decompressed buffers are measured, not capped.
public struct DumpLimits: Equatable, Sendable {
    /// `--max-documents`.
    public var documents = 8
    /// `--max-open-bytes`, over the files' sizes.
    public var openBytes: UInt64 = 512 << 20
    /// `--max-upload-bytes`, for the upload route alone.
    public var uploadBytes: UInt64 = 256 << 20

    public init() {}

    /// A size in the words of a refusal: `512 MiB`.
    static func words(_ bytes: UInt64) -> String {
        bytes >= 1 << 20 && bytes % (1 << 20) == 0 ? "\(bytes >> 20) MiB" : "\(bytes) bytes"
    }
}

/// Why a row holds its id and serves nothing: the file is gone, it is not an
/// upload (a row an earlier build opened by path), or a limit refused it.
public enum MissingReason: Equatable, Sendable {
    case gone
    case notUploaded
    /// The limit, in words: `the limit of 8 open documents`.
    case limit(String)
    /// Listed at start and not read yet: a file on a cloud drive, or one macOS
    /// is asking permission for, can take as long as the answer does. Never
    /// written to `documents.json`.
    case opening

    public var message: String {
        switch self {
        case .gone: return "the file is gone"
        case .opening: return "it is still being opened"
        case .notUploaded: return "it was opened from a path, and the server serves only uploads; upload it again"
        case .limit(let limit): return "opening it would pass \(limit)"
        }
    }
}
