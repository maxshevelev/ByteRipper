import XCTest
@testable import CodeAnalysis

final class TokenTransportTests: XCTestCase {
    func testPlainHTTPStaysInTheHouse() {
        let taken = ["localhost", "LOCALHOST", "bserver", "BServer", "my-server_2", "3dprinter", "127.0.0.1", "127.9.9.9", "10.0.0.1",
                     "172.16.0.1", "172.31.255.255", "192.168.1.5", "100.64.0.0", "100.95.225.95", "100.127.255.255",
                     "[::1]", "[0:0:0:0:0:0:0:1]", "[fd7a:115c:a1e0::1]", "[FD00::1]", "[::ffff:192.168.1.5]", "[::ffff:7f00:1]"]
        let refused = ["example.com", "bserver.taila1bfc9.ts.net", "bserver.local", "bserver.", "localhost.", "127.0.0.1.", "a..b",
                       "8.8.8.8", "9.255.255.255", "11.0.0.1", "172.15.0.1", "172.32.0.1", "192.167.1.1", "192.169.1.1",
                       "100.63.255.255", "100.128.0.0", "169.254.1.1", "0.0.0.0",
                       "127.1", "127.0.1", "0177.0.0.1", "010.0.0.1", "0x7f.1", "0x7f.0.0.1", "2130706433", "0x7f000001", "0X7F000001", "0x",
                       "10.0.0.1.example.com", "10.0.0.256", "+10.0.0.1", "%31%30.0.0.1", "%62server",
                       "name@10.0.0.1", "name:word@bserver", "10.0.0.1@8.8.8.8", "@bserver",
                       "[2001:db8::1]", "[::ffff:8.8.8.8]", "[::10.0.0.1]", "[64:ff9b::10.0.0.1]", "[fe80::1]", "[::]", "[fe80::1%25en0]"]
        for (hosts, answer) in [(taken, true), (refused, false)] {
            for host in hosts {
                for end in ["", ":8780", ":8780/x?y"] {
                    // What is no address at all goes nowhere.
                    let url = URL(string: "http://\(host)\(end)")
                    XCTAssertEqual(url.map(TokenTransport.allows) ?? false, answer, "http://\(host)\(end)")
                }
            }
        }
    }

    /// `URL` writes such a host in ASCII when it is made: what is judged is
    /// what the connection uses.
    func testAHostInOtherLettersIsJudgedAsTheConnectionReadsIt() {
        for (text, host) in [("http://１０.0.0.1", "10.0.0.1"), ("http://bücher", "xn--bcher-kva"), ("http://８.8.8.8", "8.8.8.8"),
                             ("http://bücher.example", "xn--bcher-kva.example")] {
            guard let url = URL(string: text) else { continue }
            XCTAssertEqual(url.host, host)
            XCTAssertEqual(TokenTransport.allows(url), TokenTransport.allows(URL(string: "http://\(host)")!), text)
        }
    }

    func testHTTPSGoesAnywhereAndNothingElseDoes() {
        for text in ["https://example.com", "HTTPS://bserver.taila1bfc9.ts.net", "https://8.8.8.8:8443"] {
            XCTAssertTrue(TokenTransport.allows(URL(string: text)!), text)
        }
        for text in ["ftp://bserver", "file:///x", "bserver:8780", "https:///x", "http:///x"] {
            XCTAssertFalse(URL(string: text).map(TokenTransport.allows) ?? false, text)
        }
    }

    /// The command line holds to it for every token file, and asks nothing
    /// where no token would travel.
    func testTheCommandLineSendsNoTokenInTheClear() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("TokenTransportTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let kept = KeptServerToken(file: folder.appendingPathComponent("token"))
        XCTAssertNoThrow(try CASCommand.remote("http://example.com", tokenFile: nil, kept: kept.file))
        try kept.write("secret", for: URL(string: "http://example.com")!)
        for named in [nil, kept.file.path] {
            XCTAssertThrowsError(try CASCommand.remote("http://example.com", tokenFile: named, kept: kept.file)) {
                XCTAssertTrue("\($0)".contains("https://"), "\($0)")
            }
        }
        XCTAssertNoThrow(try CASCommand.remote("http://bserver:8780", tokenFile: kept.file.path))
    }
}
