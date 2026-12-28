import Foundation
import HTTPService
import PlatformKit

/// The site's page, its style, its script and its texts, read once at start: a
/// missing one stops the server rather than serving a broken page. None holds
/// anything of an account.
struct SitePages: Sendable {
    /// One page, which draws what its address names.
    static let pages = ["/", "/tokens", "/usage", "/records", "/profile"]
    static let types = ["css": "text/css; charset=utf-8", "js": "text/javascript; charset=utf-8", "png": "image/png"]
    static let assets = ["site.css", "site.js", "en.js", "icon.png"]

    static let routes = (pages + assets.map { "/assets/\($0)" }).map { (method: "GET", pattern: $0) }

    private let page: Data
    private let files: [String: Data]

    init(bundle: Bundle = .module) throws {
        func read(_ name: String) throws -> Data {
            guard let folder = bundle.url(forResource: "Pages", withExtension: nil),
                  let data = try? Data(contentsOf: folder.appendingPathComponent(name)) else {
                throw HTTPError(.internalError, "the site's \(name) is not in \(bundle.bundlePath)")
            }
            return data
        }
        let files = Dictionary(uniqueKeysWithValues: try Self.assets.map { ($0, try read($0)) })
        // The page names the files by what is in them, so that a browser keeps
        // them, and asks anew after an update.
        let version = Platform.sha256Hex(of: Self.assets.reduce(into: Data()) { $0 += files[$1]! }).prefix(12)
        self.files = files
        page = Data(String(decoding: try read("index.html"), as: UTF8.self).replacingOccurrences(of: "{version}", with: version).utf8)
    }

    func add(to router: inout HTTPRouter) {
        for path in Self.pages {
            router.add("GET", path, access: .open) { [page] _ in
                HTTPResponse(.ok, headers: ["content-type": "text/html; charset=utf-8", "cache-control": "no-store"], body: page)
            }
        }
        for (name, data) in files {
            let headers = ["content-type": Self.types[(name as NSString).pathExtension]!, "cache-control": "public, max-age=86400"]
            router.add("GET", "/assets/\(name)", access: .open) { _ in HTTPResponse(.ok, headers: headers, body: data) }
        }
    }
}
