import Crypto
import CryptoExtras
import Foundation
import PlatformInterface

/// Linux with glibc: swift-crypto for the hashes, `/proc` for what macOS asks
/// the kernel for.
public enum LinuxPlatform: PlatformServices {
    public static func hasher(_ algorithm: HashAlgorithm) -> any PlatformHasher {
        switch algorithm {
        case .sha1: return CryptoHasher(function: Insecure.SHA1())
        case .sha256: return CryptoHasher(function: SHA256())
        case .sha384: return CryptoHasher(function: SHA384())
        case .sha512: return CryptoHasher(function: SHA512())
        }
    }

    public static func passwordKey(_ password: Data, salt: Data, rounds: Int) throws -> Data {
        // The rounds are the caller's and kept with the hash: the library's own
        // floor would refuse a published test vector.
        try KDF.Insecure.PBKDF2.deriveKey(from: password, salt: salt, using: .sha256, outputByteCount: 32,
                                          unsafeUncheckedRounds: rounds)
            .withUnsafeBytes { Data($0) }
    }

    /// A file of `/proc`, whole: its size reads as zero, so it is read to the
    /// end and not by its size.
    static func proc(_ path: String) -> Data? {
        guard let handle = FileHandle(forReadingAtPath: "/proc/" + path) else { return nil }
        defer { try? handle.close() }
        return try? handle.readToEnd() ?? Data()
    }

    static func procText(_ path: String) -> String? {
        proc(path).map { String(decoding: $0, as: UTF8.self) }
    }
}

private struct CryptoHasher<Function: HashFunction>: PlatformHasher {
    var function: Function

    mutating func update(_ bytes: UnsafeRawBufferPointer) { function.update(bufferPointer: bytes) }
    func finalize() -> [UInt8] { Array(function.finalize()) }
}
