import Foundation
import PlatformKit

/// The extracts of a store's analyses and reviews, in a folder of the server's
/// own (`Design/TOOL_CONTRACTS.md` M14): found by the object's digest, made
/// when one is missing, one at a time. They are no part of the store: the
/// folder may be deleted, and is made again.
public actor AnalysisExtracts {
    private let folder: URL
    private let log: @Sendable (String) -> Void
    private struct Wanted: Sendable {
        let kind: AnalysisExtract.Kind
        let read: @Sendable () async throws -> Data
    }
    /// What is asked for, those a call waits for before the background's.
    private var asked: [SHA256Digest] = []
    private var background: [SHA256Digest] = []
    private var wanted: [SHA256Digest: Wanted] = [:]
    private var waiting: [SHA256Digest: [UUID: CheckedContinuation<AnalysisExtract, Error>]] = [:]
    private var making = false
    /// How many were made since the start, for tests and the log.
    public private(set) var count = 0

    public init(folder: URL, log: @escaping @Sendable (String) -> Void = { _ in }) {
        self.folder = folder
        self.log = log
    }

    /// The version is in the name too, so what an earlier build made counts as
    /// missing without being read.
    static func name(_ object: SHA256Digest) -> String { "\(object.hex).\(AnalysisExtract.version).extract" }

    private nonisolated func file(_ object: SHA256Digest) -> URL {
        folder.appendingPathComponent(Self.name(object))
    }

    /// The kept one, or nil.
    public nonisolated func kept(_ object: SHA256Digest) -> AnalysisExtract? {
        (try? Data(contentsOf: file(object))).flatMap { AnalysisExtract(file: $0, object: object) }
    }

    /// The extract of `object`, made from what `read` gives when none is kept.
    /// Ends with the reading's failure, or as cancelled with the caller; what
    /// was begun is finished either way.
    public nonisolated func extract(_ object: SHA256Digest, _ kind: AnalysisExtract.Kind,
                                    read: @escaping @Sendable () async throws -> Data) async throws -> AnalysisExtract {
        if let kept = kept(object) { return kept }
        return try await made(object, Wanted(kind: kind, read: read))
    }

    private func made(_ object: SHA256Digest, _ one: Wanted) async throws -> AnalysisExtract {
        let id = UUID()
        return try await withTaskCancellationHandler {
            // Put before this suspends, so a cancellation finds it.
            try await withCheckedThrowingContinuation { continuation in
                waiting[object, default: [:]][id] = continuation
                if wanted[object] == nil { wanted[object] = one }
                if !asked.contains(object) { asked.append(object) }
                makeAll()
            }
        } onCancel: {
            Task { await self.leave(object, id) }
        }
    }

    private func leave(_ object: SHA256Digest, _ id: UUID) {
        waiting[object]?.removeValue(forKey: id)?.resume(throwing: CancellationError())
    }

    /// Made in the background, after all a call waits for.
    public func prepare(_ object: SHA256Digest, _ kind: AnalysisExtract.Kind, read: @escaping @Sendable () async throws -> Data) {
        // Whether it is whole is seen when it is asked for.
        guard wanted[object] == nil, !FileManager.default.fileExists(atPath: file(object).path) else { return }
        wanted[object] = Wanted(kind: kind, read: read)
        background.append(object)
        makeAll()
    }

    private func next() -> SHA256Digest? {
        while !asked.isEmpty || !background.isEmpty {
            let object = asked.isEmpty ? background.removeFirst() : asked.removeFirst()
            if wanted[object] != nil { return object }
        }
        return nil
    }

    private func makeAll() {
        guard !making else { return }
        making = true
        Task.detached(priority: .utility) {
            while let (object, one) = await self.begin() {
                let result: Result<AnalysisExtract, Error>
                do {
                    result = .success(try await self.make(object, one))
                } catch {
                    result = .failure(error)
                }
                Platform.giveBackFreedMemory()
                await self.end(object, result)
            }
        }
    }

    private func begin() -> (SHA256Digest, Wanted)? {
        guard let object = next(), let one = wanted[object] else {
            making = false
            return nil
        }
        return (object, one)
    }

    private nonisolated func make(_ object: SHA256Digest, _ one: Wanted) async throws -> AnalysisExtract {
        if let kept = kept(object) { return kept }
        let data = try await one.read()
        let extract = try Platform.step { try AnalysisExtract(one.kind, of: data) }
        await counted()
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            // Beside it first, so that no other user can read it for a moment.
            let part = folder.appendingPathComponent(object.hex + ".part")
            try? FileManager.default.removeItem(at: part)
            guard FileManager.default.createFile(atPath: part.path, contents: try extract.encoded(object: object),
                                                 attributes: [.posixPermissions: 0o600]) else {
                throw CocoaError(.fileWriteUnknown)
            }
            guard rename(part.path, file(object).path) == 0 else {
                throw CocoaError(.fileWriteUnknown)
            }
        } catch {
            log("an extract of a stored analysis could not be kept, it is made again at the next question")
        }
        return extract
    }

    private func counted() { count += 1 }

    private func end(_ object: SHA256Digest, _ result: Result<AnalysisExtract, Error>) {
        wanted[object] = nil
        for (_, continuation) in waiting.removeValue(forKey: object) ?? [:] { continuation.resume(with: result) }
    }

    /// Deletes every kept one whose object is not among `objects`.
    public func keepOnly(_ objects: Set<SHA256Digest>) {
        let names = Set(objects.map(Self.name))
        for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] where !names.contains(name) {
            guard name.hasSuffix(".extract") || (name.hasSuffix(".part") && !making) else { continue }
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
        }
    }
}
