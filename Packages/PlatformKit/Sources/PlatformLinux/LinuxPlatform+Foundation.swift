import CZlib
import Foundation
import FoundationNetworking
import PlatformInterface

extension LinuxPlatform {
    // Windows of minus 15 bits: zlib's way to say raw DEFLATE.
    public static func deflate(_ data: Data) throws -> Data {
        var stream = z_stream()
        guard deflateInit2_(&stream, Z_DEFAULT_COMPRESSION, Z_DEFLATED, -15, 8, Z_DEFAULT_STRATEGY,
                            ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK
        else { throw PlatformError("cannot compress") }
        defer { deflateEnd(&stream) }
        return try run(&stream, over: data, failing: "cannot compress") { CZlib.deflate(&$0, $1 ? Z_FINISH : Z_NO_FLUSH) }
    }

    public static func inflate(_ data: Data) throws -> Data {
        var stream = z_stream()
        guard inflateInit2_(&stream, -15, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK
        else { throw PlatformError("cannot decompress") }
        defer { inflateEnd(&stream) }
        return try run(&stream, over: data, failing: "the compressed data is damaged") { stream, _ in
            CZlib.inflate(&stream, Z_NO_FLUSH)
        }
    }

    /// Runs `step`, told whether the input it has is the last of it, until the
    /// stream says it has ended.
    private static func run(_ stream: inout z_stream, over data: Data, failing: String,
                            _ step: (inout z_stream, Bool) -> Int32) throws -> Data {
        var input = [UInt8](data)
        var output = Data()
        var chunk = [UInt8](repeating: 0, count: 1 << 16)
        try input.withUnsafeMutableBufferPointer { source in
            var taken = 0
            while true {
                // zlib counts its input in 32 bits.
                let piece = min(source.count - taken, 1 << 30)
                stream.next_in = source.baseAddress.map { $0 + taken }
                stream.avail_in = uInt(piece)
                let (status, produced) = chunk.withUnsafeMutableBufferPointer { target in
                    stream.next_out = target.baseAddress
                    stream.avail_out = uInt(target.count)
                    let status = step(&stream, taken + piece == source.count)
                    return (status, target.count - Int(stream.avail_out))
                }
                taken += piece - Int(stream.avail_in)
                output.append(contentsOf: chunk.prefix(produced))
                if status == Z_STREAM_END { return }
                // `Z_BUF_ERROR` with room for more output: the input ran out.
                guard status == Z_OK else { throw PlatformError(failing) }
            }
        }
        return output
    }

    /// Not for the server's process: a cancel ends the request here, and on Linux
    /// (Swift 6.2.4) that can leave every `URLSession` of the process without answers.
    public static func lines(of request: URLRequest, in session: URLSession) async throws
        -> (lines: AsyncThrowingStream<String, any Error>, response: URLResponse) {
        let reader = LineReader()
        // A session of its own: pieces reach a session's delegate alone.
        let own = URLSession(configuration: session.configuration, delegate: reader, delegateQueue: nil)
        let task = own.dataTask(with: request)
        reader.lines.1.onTermination = { _ in task.cancel() }
        task.resume()
        own.finishTasksAndInvalidate()
        let response = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { reader.answered($0) }
        } onCancel: { task.cancel() }
        return (reader.lines.0, response)
    }
}

private final class LineReader: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    let lines = AsyncThrowingStream.makeStream(of: String.self, throwing: (any Error).self)
    private let lock = NSLock()
    private var head: Result<URLResponse, any Error>?
    private var waiting: CheckedContinuation<URLResponse, any Error>?
    /// What arrived after the last line end. The delegate's queue alone.
    private var rest = Data()

    /// Resumes `continuation` once there is a head, or no hope of one.
    func answered(_ continuation: CheckedContinuation<URLResponse, any Error>) {
        let head = lock.withLock { () -> Result<URLResponse, any Error>? in
            if self.head == nil { waiting = continuation }
            return self.head
        }
        if let head { continuation.resume(with: head) }
    }

    private func settle(_ result: Result<URLResponse, any Error>) {
        let continuation = lock.withLock { () -> CheckedContinuation<URLResponse, any Error>? in
            guard head == nil else { return nil }
            head = result
            defer { waiting = nil }
            return waiting
        }
        continuation?.resume(with: result)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void) {
        settle(.success(response))
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        rest.append(data)
        while let end = rest.firstIndex(of: UInt8(ascii: "\n")) {
            give(rest[rest.startIndex..<end])
            rest = Data(rest[(end + 1)...])
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        if !rest.isEmpty { give(rest[...]) }
        settle(.failure(error ?? PlatformError("no answer")))
        lines.1.finish(throwing: error)
    }

    private func give(_ bytes: Data) {
        var line = String(decoding: bytes, as: UTF8.self)
        if line.hasSuffix("\r") { line.removeLast() }
        if !line.isEmpty { lines.1.yield(line) }
    }
}

extension LinuxPlatform {
    /// Nothing is kept past its last use here.
    public static func step<T>(_ body: () throws -> T) rethrows -> T { try body() }

    public static func giveBackFreedMemory() { _ = trimHeap(0) }
}

/// glibc's `malloc_trim`, whose header the Glibc module leaves out.
@_silgen_name("malloc_trim")
private func trimHeap(_ pad: Int) -> Int32
