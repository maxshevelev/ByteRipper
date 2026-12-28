import Foundation
import HTTPTransport
import NIOCore
import NIOPosix

/// Linux: SwiftNIO.
public final class NIOTransport: HTTPTransport, @unchecked Sendable {
    // The process's own, which is never shut down: an answer still being
    // written when the server goes needs its loop to fail on.
    private let group = MultiThreadedEventLoopGroup.singleton
    // On the server's queue, like everything the protocol asks of it.
    private var listener: (any Channel)?
    private var connections: [ObjectIdentifier: NIOConnection] = [:]
    private var stopped = false

    public init() {}

    public func start(address: String, port: UInt16, queue: DispatchQueue,
                      onConnection: @escaping @Sendable (any HTTPTransportConnection) -> Void) async throws -> UInt16 {
        let bootstrap = bootstrap(queue: queue, onConnection: onConnection)
            .serverChannelOption(ChannelOptions.socketOption(.so_reuseaddr), value: 1)
        do {
            let listener = try await bootstrap.bind(host: address, port: Int(port)).get()
            try keep(listener, on: queue)
            return UInt16(listener.localAddress?.port ?? 0)
        } catch {
            throw HTTPTransportError("\(error)")
        }
    }

    public func start(socket path: String, atMost limit: Int?, queue: DispatchQueue,
                      onConnection: @escaping @Sendable (any HTTPTransportConnection) -> Void) async throws {
        do {
            let listener = try await bootstrap(atMost: limit, queue: queue, onConnection: onConnection)
                .bind(unixDomainSocketPath: path, cleanupExistingSocketFile: true).get()
            do {
                try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path)
            } catch {
                listener.close(promise: nil)
                throw error
            }
            try keep(listener, on: queue)
        } catch {
            throw HTTPTransportError("\(error)")
        }
    }

    /// A stop that came while the system bound it finds no listener to close:
    /// it is closed here.
    private func keep(_ listener: any Channel, on queue: DispatchQueue) throws {
        try queue.sync {
            guard !stopped else {
                listener.close(promise: nil)
                throw HTTPTransportError("stopped")
            }
            self.listener = listener
        }
    }

    private func bootstrap(atMost limit: Int? = nil, queue: DispatchQueue,
                           onConnection: @escaping @Sendable (any HTTPTransportConnection) -> Void) -> ServerBootstrap {
        let active: @Sendable (NIOConnection) -> Void = { [weak self] connection in
            let id = ObjectIdentifier(connection)
            queue.async { [weak self] in
                // Accepted just before the stop, and asked for after it.
                guard let self, !self.stopped else { return connection.close() }
                if let limit, self.connections.count >= limit { return connection.close() }
                self.connections[id] = connection
                onConnection(connection)
                connection.whenClosed { [weak self] in
                    queue.async { [weak self] in self?.connections[id] = nil }
                }
            }
        }
        return ServerBootstrap(group: group)
            .serverChannelOption(ChannelOptions.backlog, value: 256)
            // Read when the server asks and not before: a body is held back at
            // the client while the route before it works.
            .childChannelOption(ChannelOptions.autoRead, value: false)
            // A client that has said all it will still reads the answer.
            .childChannelOption(ChannelOptions.allowRemoteHalfClosure, value: true)
            .childChannelInitializer { channel in
                channel.pipeline.addHandler(Inbound(NIOConnection(channel, queue: queue), active: active))
            }
    }

    public func stop() {
        stopped = true
        // Waited for, so that the port is free once the server has stopped.
        try? listener?.close().wait()
        listener = nil
        for connection in connections.values { connection.close() }
        connections.removeAll()
    }
}

/// A client's bytes between the event loop they arrive on and the queue they
/// are asked for on. What is mutable is touched on the event loop alone.
final class NIOConnection: HTTPTransportConnection, @unchecked Sendable {
    private let channel: any Channel
    private let queue: DispatchQueue
    let peer: String?

    private var arrived = Data()
    private var ended = false
    private var failed = false
    private var waiting: (limit: Int, completion: @Sendable (HTTPTransportRead) -> Void)?

    init(_ channel: any Channel, queue: DispatchQueue) {
        self.channel = channel
        self.queue = queue
        peer = channel.remoteAddress.flatMap { address in
            address.ipAddress.map { "\($0):\(address.port ?? 0)" }
        }
    }

    func receive(atMost limit: Int, _ completion: @escaping @Sendable (HTTPTransportRead) -> Void) {
        channel.eventLoop.execute {
            self.waiting = (limit, completion)
            self.deliver()
        }
    }

    func send(_ data: Data, _ completion: @escaping @Sendable (Bool) -> Void) {
        let queue = self.queue
        channel.writeAndFlush(ByteBuffer(bytes: data)).whenComplete { result in
            let went = if case .success = result { true } else { false }
            queue.async { completion(went) }
        }
    }

    func close() { channel.close(promise: nil) }

    func whenClosed(_ body: @escaping @Sendable () -> Void) {
        channel.closeFuture.whenComplete { _ in body() }
    }

    // MARK: On the event loop

    /// Answers the read that waits with what there is, or asks for more.
    private func deliver() {
        guard let waiting else { return }
        let read: HTTPTransportRead
        if !arrived.isEmpty {
            let piece = Data(arrived.prefix(waiting.limit))
            arrived = Data(arrived.dropFirst(piece.count))
            read = .bytes(piece, isLast: false)
        } else if failed {
            read = .failed
        } else if ended {
            read = .bytes(Data(), isLast: true)
        } else {
            channel.read()
            return
        }
        self.waiting = nil
        queue.async { waiting.completion(read) }
    }

    fileprivate func took(_ buffer: ByteBuffer) {
        arrived.append(contentsOf: buffer.readableBytesView)
    }

    fileprivate func tookAll() { deliver() }

    fileprivate func clientEnded() {
        ended = true
        deliver()
    }

    fileprivate func clientGone() {
        if !ended { failed = true }
        deliver()
    }
}

private final class Inbound: ChannelInboundHandler, Sendable {
    typealias InboundIn = ByteBuffer

    private let connection: NIOConnection

    private let active: @Sendable (NIOConnection) -> Void

    init(_ connection: NIOConnection, active: @escaping @Sendable (NIOConnection) -> Void) {
        self.connection = connection
        self.active = active
    }

    /// The server hears of a client now and not before: a read asked of a
    /// channel that is not active yet is lost.
    func channelActive(context: ChannelHandlerContext) {
        active(connection)
        context.fireChannelActive()
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) { connection.took(unwrapInboundIn(data)) }
    func channelReadComplete(context: ChannelHandlerContext) { connection.tookAll() }

    func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
        if case .some(.inputClosed) = event as? ChannelEvent {
            connection.clientEnded()
        } else {
            context.fireUserInboundEventTriggered(event)
        }
    }

    func channelInactive(context: ChannelHandlerContext) { connection.clientGone() }

    func errorCaught(context: ChannelHandlerContext, error: any Error) {
        connection.clientGone()
        context.close(promise: nil)
    }
}
