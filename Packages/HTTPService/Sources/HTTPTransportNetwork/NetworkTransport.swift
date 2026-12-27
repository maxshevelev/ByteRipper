import Foundation
import HTTPTransport
import Network

/// macOS: Network.framework.
public final class NetworkTransport: HTTPTransport, @unchecked Sendable {
    private var listener: NWListener?
    private var connections: [ObjectIdentifier: NetworkConnection] = [:]

    public init() {}

    public func start(address: String, port: UInt16, queue: DispatchQueue,
                      onConnection: @escaping @Sendable (any HTTPTransportConnection) -> Void) async throws -> UInt16 {
        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = true
        guard let port = NWEndpoint.Port(rawValue: port) else { throw HTTPTransportError("port \(port)") }
        parameters.requiredLocalEndpoint = .hostPort(host: NWEndpoint.Host(address), port: port)
        let listener: NWListener
        do {
            listener = try NWListener(using: parameters)
        } catch {
            throw HTTPTransportError("\(error)")
        }
        self.listener = listener
        listener.newConnectionHandler = { [weak self] connection in
            self?.accept(connection, queue: queue, onConnection: onConnection)
        }
        return try await withCheckedThrowingContinuation { continuation in
            // The handler runs on `queue`, which is serial: the flag needs no lock.
            final class Once: @unchecked Sendable { var resumed = false }
            let once = Once()
            listener.stateUpdateHandler = { state in
                guard !once.resumed else { return }
                switch state {
                case .ready:
                    once.resumed = true
                    continuation.resume(returning: listener.port?.rawValue ?? 0)
                case .failed(let error):
                    once.resumed = true
                    continuation.resume(throwing: HTTPTransportError("\(error)"))
                case .cancelled:
                    once.resumed = true
                    continuation.resume(throwing: HTTPTransportError("cancelled"))
                default:
                    break
                }
            }
            listener.start(queue: queue)
        }
    }

    public func start(socket path: String, atMost limit: Int?, queue: DispatchQueue,
                      onConnection: @escaping @Sendable (any HTTPTransportConnection) -> Void) async throws {
        throw HTTPTransportError("a Unix socket is served on Linux only")
    }

    public func stop() {
        listener?.cancel()
        listener = nil
        for connection in connections.values { connection.close() }
        connections.removeAll()
    }

    private func accept(_ accepted: NWConnection, queue: DispatchQueue,
                        onConnection: @Sendable (any HTTPTransportConnection) -> Void) {
        let connection = NetworkConnection(accepted)
        let id = ObjectIdentifier(connection)
        connections[id] = connection
        accepted.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .cancelled:
                queue.async { self?.connections[id] = nil }
            default:
                break
            }
        }
        accepted.start(queue: queue)
        onConnection(connection)
    }
}

final class NetworkConnection: HTTPTransportConnection {
    private let connection: NWConnection

    init(_ connection: NWConnection) { self.connection = connection }

    var peer: String? {
        if case let .hostPort(host, port) = connection.endpoint { return "\(host):\(port)" }
        return nil
    }

    func receive(atMost limit: Int, _ completion: @escaping @Sendable (HTTPTransportRead) -> Void) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: limit) { data, _, isComplete, error in
            completion(error == nil ? .bytes(data ?? Data(), isLast: isComplete) : .failed)
        }
    }

    func send(_ data: Data, _ completion: @escaping @Sendable (Bool) -> Void) {
        connection.send(content: data, completion: .contentProcessed { completion($0 == nil) })
    }

    func close() { connection.cancel() }
}
