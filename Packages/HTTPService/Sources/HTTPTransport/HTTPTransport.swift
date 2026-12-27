import Dispatch
import Foundation

/// The sockets under `HTTPServer`: connections taken on one address, bytes in
/// and bytes out. What the bytes mean is the server's.
///
/// Everything a transport calls back, it calls on the queue `start` was given,
/// which is serial: the server keeps its state there and takes no lock.
public protocol HTTPTransport: AnyObject, Sendable {
    init()

    /// Listens on `address`, a literal and never a name, and returns the port
    /// it got; `port` 0 lets the system choose. Throws `HTTPTransportError`.
    func start(address: String, port: UInt16, queue: DispatchQueue,
               onConnection: @escaping @Sendable (any HTTPTransportConnection) -> Void) async throws -> UInt16

    /// Listens on a Unix socket at `path`, which only this user and root may
    /// open. A socket left there by an earlier run is replaced; any other file
    /// is not. With `limit` connections open a further one is closed at once.
    /// Throws `HTTPTransportError`.
    func start(socket path: String, atMost limit: Int?, queue: DispatchQueue,
               onConnection: @escaping @Sendable (any HTTPTransportConnection) -> Void) async throws

    /// Stops listening and closes every connection. Called on the queue.
    func stop()
}

/// One client.
public protocol HTTPTransportConnection: AnyObject, Sendable {
    /// Where the client is, `address:port`.
    var peer: String? { get }

    /// Waits for bytes, `limit` of them at most, and hands them over once.
    func receive(atMost limit: Int, _ completion: @escaping @Sendable (HTTPTransportRead) -> Void)

    /// Sends `data` after everything sent before it; `completion` says whether
    /// it went.
    func send(_ data: Data, _ completion: @escaping @Sendable (Bool) -> Void)

    func close()
}

public enum HTTPTransportRead: Equatable, Sendable {
    /// What arrived. `isLast`: the client will send nothing more; it may still
    /// be reading.
    case bytes(Data, isLast: Bool)
    case failed
}

public struct HTTPTransportError: Error, Equatable, CustomStringConvertible {
    public let description: String

    public init(_ description: String) { self.description = description }
}
