import CryptoKit
import Foundation
import PlatformInterface

/// macOS.
public enum ApplePlatform: PlatformServices {
    public static func hasher(_ algorithm: HashAlgorithm) -> any PlatformHasher {
        switch algorithm {
        case .sha1: return CryptoKitHasher(function: Insecure.SHA1())
        case .sha256: return CryptoKitHasher(function: SHA256())
        case .sha384: return CryptoKitHasher(function: SHA384())
        case .sha512: return CryptoKitHasher(function: SHA512())
        }
    }

    /// What a tool of the system's printed, or nil when it would not start.
    static func output(_ executable: String, _ arguments: [String]) -> (text: String, status: Int32)? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (String(decoding: data, as: UTF8.self), process.terminationStatus)
    }
}

private struct CryptoKitHasher<Function: HashFunction>: PlatformHasher {
    var function: Function

    mutating func update(_ bytes: UnsafeRawBufferPointer) { function.update(bufferPointer: bytes) }
    func finalize() -> [UInt8] { Array(function.finalize()) }
}
