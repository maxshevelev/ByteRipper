import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Follows no redirect: the redirecting answer is the answer. For a request
/// that carries a token, which `URLSession` would otherwise send to whatever
/// address the answer names.
public final class NoRedirects: NSObject, URLSessionTaskDelegate, Sendable {
    public static let shared = NoRedirects()

    public func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                           newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    /// A task of `session` for `request`, not yet started. `answered` comes on a
    /// queue of the session's.
    public static func task(for request: URLRequest, in session: URLSession,
                            answered: @escaping @Sendable (Result<(Data, URLResponse), any Error>) -> Void) -> URLSessionTask {
        let task = session.dataTask(with: request) { data, response, error in
            if let data, let response, error == nil {
                answered(.success((data, response)))
            } else {
                answered(.failure(error ?? URLError(.badServerResponse)))
            }
        }
        task.delegate = shared
        return task
    }

    /// Not `URLSession.data(for:delegate:)`: on Linux (Swift 6.2.4) that one
    /// does not ask its delegate about a redirect, and follows it.
    public static func data(for request: URLRequest, in session: URLSession) async throws -> (Data, URLResponse) {
        let waiting = Waiting()
        let task = Self.task(for: request, in: session) { waiting.answered($0) }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                waiting.wait(continuation)
                task.resume()
            }
        } onCancel: { task.cancel() }
    }

    /// Brings the answer and the one who waits for it together, whichever comes
    /// first: a call given up before it was sent may end before anyone waits.
    final class Waiting: @unchecked Sendable {
        typealias Answer = Result<(Data, URLResponse), any Error>
        private let lock = NSLock()
        private var answer: Answer?
        private var continuation: CheckedContinuation<(Data, URLResponse), any Error>?

        func wait(_ continuation: CheckedContinuation<(Data, URLResponse), any Error>) {
            let answer = lock.withLock { () -> Answer? in
                if self.answer == nil { self.continuation = continuation }
                return self.answer
            }
            if let answer { continuation.resume(with: answer) }
        }

        func answered(_ answer: Answer) {
            let continuation = lock.withLock { () -> CheckedContinuation<(Data, URLResponse), any Error>? in
                self.answer = answer
                defer { self.continuation = nil }
                return self.continuation
            }
            continuation?.resume(with: answer)
        }
    }
}
