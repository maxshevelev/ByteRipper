import CodeAnalysis
import Foundation
import HTTPService

/// The lists every client reads when it connects — the analyses, the GUIDs,
/// the library's index, the translations — made once after a change and kept as gzip,
/// so that a request neither walks the store nor encodes and compresses
/// megabytes anew. Each has a tag of its content: who holds the list as it is
/// gets a 304 without it.
actor ReadyLists {
    enum List { case analyses, guids, library, translations }

    /// A list as it was read. One that may lack something is given to those who
    /// wait for it, as it always was, and is not `kept`.
    struct Made: Sendable {
        let data: Data
        var kept = true
    }

    private struct Ready: Sendable {
        let tag: String
        let gzip: Data
        let kept: Bool
    }

    private var kept: [List: (version: String, making: Task<Ready, Error>)] = [:]

    /// `version` names what the list is made from, read before the call: the
    /// feed's count for the analyses, so that whoever was told of a change is
    /// never given a list from before it, and a registry's own file (`stamp`).
    /// The server watches `analyses/` alone: a history another program writes in
    /// `reviews/` with nothing there is in the list from the next rescan on.
    /// Those who ask while a list is made wait for that one.
    nonisolated func answer(_ request: HTTPRequest, _ list: List, version: String,
                            make: @escaping @Sendable () throws -> Made) async throws -> HTTPResponse {
        let ready = try await ready(list, version: version, make: make)
        // A client's own cache may keep it, and asks each time whether it still holds.
        var headers = ["etag": ready.tag, "cache-control": "private, no-cache", "vary": "accept-encoding"]
        if Self.holds(request.headers["if-none-match"], ready.tag) {
            return HTTPResponse(.notModified, headers: headers)
        }
        headers["content-type"] = "application/json"
        guard CASService.acceptsGzip(request.headers["accept-encoding"]) else {
            guard let plain = Gzip.decompress(ready.gzip) else { throw HTTPError(.internalError, "the list cannot be read") }
            return HTTPResponse(.ok, headers: headers, body: plain)
        }
        headers["content-encoding"] = "gzip"
        return HTTPResponse(.ok, headers: headers, body: ready.gzip)
    }

    private func ready(_ list: List, version: String, make: @escaping @Sendable () throws -> Made) async throws -> Ready {
        if let held = kept[list], held.version == version { return try await held.making.value }
        let making = Task.detached {
            let made = try make()
            // Weak: one tag for the list, plain or compressed.
            return Ready(tag: "W/\"\(SHA256Digest(data: made.data).hex)\"", gzip: try Gzip.compress(made.data), kept: made.kept)
        }
        kept[list] = (version, making)
        let made = await making.result
        // The next request tries again.
        if (try? made.get())?.kept != true, kept[list]?.making == making { kept[list] = nil }
        return try made.get()
    }

    /// Which file stands at `url` now. Every write of the store puts a new one
    /// in the old one's place, whoever makes it: no feed has to have seen it.
    static func stamp(_ url: URL) -> String {
        guard let file = try? FileManager.default.attributesOfItem(atPath: url.path) else { return "none" }
        let changed = (file[.modificationDate] as? Date)?.timeIntervalSinceReferenceDate ?? 0
        return "\(file[.systemFileNumber] ?? 0) \(file[.size] ?? 0) \(changed)"
    }

    /// Whether an `If-None-Match` names the tag, by the weak comparison.
    static func holds(_ header: String?, _ tag: String) -> Bool {
        func bare(_ text: String) -> String { text.hasPrefix("W/") ? String(text.dropFirst(2)) : text }
        return header?.split(separator: ",").contains { item in
            let item = item.trimmingCharacters(in: .whitespaces)
            return item == "*" || bare(item) == bare(tag)
        } ?? false
    }
}
