import Foundation

/// Reads a store on a thread of its own.
///
/// A mirror's store asks the server for what it lacks and waits for the answer
/// where it stands (`RemoteStore`'s blocking calls). In a `Task` that would
/// hold one of Swift's own threads, of which there are as many as cores: a
/// server slow to answer, with that many reads waiting, would stop every other
/// task of the app. Dispatch starts further threads for blocked ones, up to
/// a limit of some dozens; each blocking call ends by its own time limit.
///
/// That is so on macOS, where the app and its mirrors are. On Linux Dispatch
/// shares its threads with Swift's and adds further ones for blocked ones only
/// slowly. The server loses nothing by it: its store is its own folder, and a
/// read there waits for no network.
public enum StoreReading {
    private static let queue = DispatchQueue(label: "ByteRipper.StoreReading", attributes: .concurrent)

    public static func run<T: Sendable>(_ read: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            queue.async(qos: .userInitiated) { continuation.resume(with: Result { try read() }) }
        }
    }

    public static func run<T: Sendable>(_ read: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { continuation in
            queue.async(qos: .userInitiated) { continuation.resume(returning: read()) }
        }
    }
}
