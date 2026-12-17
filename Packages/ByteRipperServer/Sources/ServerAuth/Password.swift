import Foundation
import HTTPService
import PlatformKit

/// A password as the database keeps it: `pbkdf2-sha256$rounds$salt$key`. The
/// parameters are beside the hash, so they can be raised without a reset.
enum Password {
    static let rounds = 600_000
    static let shortest = 10
    /// More would only make the hash slower for whoever sends it.
    static let longest = 256

    static func hash(_ password: String, rounds: Int = Password.rounds) throws -> String {
        var generator = SystemRandomNumberGenerator()
        let salt = Data((0..<16).map { _ in UInt8.random(in: .min ... .max, using: &generator) })
        let key = try Platform.passwordKey(bytes(password), salt: salt, rounds: rounds)
        return ["pbkdf2-sha256", String(rounds), salt.base64EncodedString(), key.base64EncodedString()]
            .joined(separator: "$")
    }

    static func matches(_ password: String, _ kept: String) -> Bool {
        let parts = kept.split(separator: "$").map(String.init)
        guard parts.count == 4, parts[0] == "pbkdf2-sha256", let rounds = Int(parts[1]), rounds > 0,
              password.utf8.count <= longest * 4, let salt = Data(base64Encoded: parts[2]),
              let key = try? Platform.passwordKey(bytes(password), salt: salt, rounds: rounds) else { return false }
        return HTTPBearer.equal(key.base64EncodedString(), parts[3])
    }

    /// One password typed on two keyboards is the same bytes.
    private static func bytes(_ password: String) -> Data {
        Data(password.precomposedStringWithCanonicalMapping.utf8)
    }
}
