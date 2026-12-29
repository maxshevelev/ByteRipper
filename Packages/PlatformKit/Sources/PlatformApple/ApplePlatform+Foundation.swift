import Foundation
import PlatformInterface

extension ApplePlatform {
    // Foundation's `zlib` algorithm is raw DEFLATE.
    public static func deflate(_ data: Data) throws -> Data {
        try (data as NSData).compressed(using: .zlib) as Data
    }

    public static func inflate(_ data: Data) throws -> Data {
        try (data as NSData).decompressed(using: .zlib) as Data
    }

    public static func lines(of request: URLRequest, in session: URLSession) async throws
        -> (lines: AsyncThrowingStream<String, any Error>, response: URLResponse) {
        let (bytes, response) = try await session.bytes(for: request, delegate: NoRedirects.shared)
        let lines = AsyncThrowingStream<String, any Error> { continuation in
            let reading = Task {
                do {
                    for try await line in bytes.lines { continuation.yield(line) }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in reading.cancel() }
        }
        return (lines, response)
    }
}

extension ApplePlatform {
    public static func step<T>(_ body: () throws -> T) rethrows -> T { try autoreleasepool(invoking: body) }

    /// The system takes freed memory back by itself.
    public static func giveBackFreedMemory() {}
}
