import CodeAnalysis
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import XCTest
@testable import GhidraHost

/// What the app sends a server for the catalogue (TOOL_CONTRACTS §20.2): the
/// create's body is the module's bytes whatever the server is, so a server
/// that does not know the catalogue makes the module it always made, never
/// one of a JSON text; the dump's composition goes in a request of its own,
/// once per server, and such a server's 404 changes nothing. No server: a
/// stubbed one records what came.
final class CatalogRemoteTests: XCTestCase {
    override func tearDown() {
        OlderServer.requests = []
    }

    private func remote(_ base: String) -> GhidraRemote {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [OlderServer.self]
        return GhidraRemote(base: URL(string: base)!, token: "t", session: URLSession(configuration: configuration))
    }

    func testAnOlderServerGetsTheModulesBytesAsTheBodyAndTheCompositionOnce() async throws {
        let image = Data("MZ the module's bytes".utf8)
        let dump = SHA256Digest(data: Data("dump".utf8))
        let composition = CatalogComposition(dump: dump, profile: .uefi, walk: 1, entries: [
            CatalogEntry(module: GhidraHost.moduleDigest(of: image), name: "PeiCore", kind: "PE32")])
        let origin = CatalogOrigin(dump: dump, file: "board.bin", composition: composition)
        let older = remote("http://older.test")
        _ = try await older.openImage(image, name: "PeiCore", document: "d1", node: "0.1", origin: origin)
        _ = try await older.openImage(image, name: "PeiCore", document: "d1", node: "0.1", origin: origin)

        let creates = OlderServer.requests.filter { $0.path.hasSuffix("/modules") }
        XCTAssertEqual(creates.count, 2)
        for create in creates { XCTAssertEqual(create.body, image, "the create's body is the module, nothing else") }
        XCTAssertEqual(creates.first?.query["dump_sha256"], dump.hex)
        let sent = OlderServer.requests.filter { $0.path.hasSuffix("/catalog/composition") }
        XCTAssertEqual(sent.count, 1, "a server that answered 404 is not asked again")
        XCTAssertEqual(try JSONDecoder().decode(CatalogComposition.self, from: sent[0].body), composition)

        // Another server is sent the composition again.
        _ = try await remote("http://another.test").openImage(image, name: "PeiCore", document: "d1", node: "0.1",
                                                               origin: origin)
        XCTAssertEqual(OlderServer.requests.filter { $0.path.hasSuffix("/catalog/composition") }.count, 2)
    }
}

/// A server before the catalogue: `catalog/composition` is not a route; a
/// create answers.
private final class OlderServer: URLProtocol {
    struct Seen { var path: String; var query: [String: String]; var body: Data }
    nonisolated(unsafe) static var requests: [Seen] = []

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        var body = request.httpBody ?? Data()
        if body.isEmpty, let stream = request.httpBodyStream {
            stream.open()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let read = stream.read(&buffer, maxLength: buffer.count)
                if read <= 0 { break }
                body.append(buffer, count: read)
            }
            stream.close()
        }
        let url = request.url!
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        Self.requests.append(Seen(path: url.path, query: Dictionary(items.map { ($0.name, $0.value ?? "") },
                                                                     uniquingKeysWith: { first, _ in first }),
                                  body: body))
        let known = url.path.hasSuffix("/modules")
        let response = HTTPURLResponse(url: url, statusCode: known ? 200 : 404, httpVersion: nil,
                                       headerFields: ["content-type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(known ? "{}".utf8 : #"{"error":"no such route"}"#.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
