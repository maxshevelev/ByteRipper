import CodeAnalysis
import Foundation
import GhidraHost
import HTTPService
import XCTest
@testable import ByteRipperServer

/// How the last publish ended, read over the route (`Design/TOOL_CONTRACTS.md`
/// §8.6, rule 9): a refusal's words are inside an answer there, and name the
/// server's folders no more than the refusal does. No Ghidra: `StandInOwner`.
final class PublishReportRouteTests: XCTestCase {
    func testARefusedPublishIsReportedWithoutTheServersFolders() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("PublishReportRouteTests-\(UUID().uuidString)", isDirectory: true)
        let projects = directory.appendingPathComponent("projects", isDirectory: true)
        let before = GhidraRoutes.projectsRoot
        GhidraRoutes.projectsRoot = projects
        defer {
            GhidraRoutes.projectsRoot = before
            try? FileManager.default.removeItem(at: directory)
        }
        let secret = "cannot write \(projects.path)/x/module.rep in \(NSHomeDirectory())/x"
        let owner = try await StandInOwner("Module", projects: projects, publishFails: secret)
        defer { owner.end() }
        let module = owner.module

        let host = GhidraHost(configuration: .init(projectsRoot: projects,
                                                   ghidraHome: directory.appendingPathComponent("none"), holder: "local"),
                              writer: try ContentStore(root: directory.appendingPathComponent("store")))
        let router = GhidraRoutes.routes(host: host, published: {})
        let path = "/ghidra/v1/modules/\(module.hex)"
        func ask(_ method: String, _ rest: String) async -> (status: Int, text: String) {
            var request = HTTPRequest(method: method, path: path + rest)
            request.principal = .init(id: "1", name: "studio", rights: [.ghidraUse, .casWrite, .casRead])
            let response = await router.handle(request)
            return (response.status.code, String(decoding: response.body, as: UTF8.self))
        }
        let taken = await ask("POST", "/lease")
        XCTAssertEqual(taken.status, 200, taken.text)
        let refused = await ask("POST", "/publish")
        XCTAssertNotEqual(refused.status, 200)
        XCTAssertTrue(refused.text.contains("cannot write"), refused.text)

        let read = await ask("GET", "/unpublished")
        XCTAssertEqual(read.status, 200, read.text)
        XCTAssertTrue(read.text.contains("cannot write"), "the reason is told: \(read.text)")
        for text in [refused.text, read.text] {
            XCTAssertFalse(text.contains(projects.path), text)
            XCTAssertFalse(text.contains(NSHomeDirectory()), text)
        }
    }
}
