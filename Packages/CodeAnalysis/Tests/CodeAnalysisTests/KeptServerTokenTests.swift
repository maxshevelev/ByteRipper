import XCTest
@testable import CodeAnalysis

/// The token goes to the address it was given for and to no other.
final class KeptServerTokenTests: XCTestCase {
    private var folder: URL!
    private var kept: KeptServerToken!

    override func setUp() {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("KeptServerTokenTests-\(UUID().uuidString)")
        kept = KeptServerToken(file: folder.appendingPathComponent("Server/token"))
    }

    override func tearDown() { try? FileManager.default.removeItem(at: folder) }

    private func url(_ text: String) -> URL { URL(string: text)! }

    func testAnAddressIsItsSchemeHostAndPort() {
        for (text, address) in [("http://bserver:8780", "http://bserver:8780"), ("HTTPS://Host.Example/", "https://host.example:443"),
                                ("https://host.example:443/x?y", "https://host.example:443"), ("http://host", "http://host:80"),
                                ("http://name@host:1", "http://host:1"), ("http://[::1]:80", KeptServerToken.address(of: url("http://[::1]"))!)] {
            XCTAssertEqual(KeptServerToken.address(of: url(text)), address, text)
        }
        for text in ["ftp://host", "file:///x", "host:80"] { XCTAssertNil(KeptServerToken.address(of: url(text)), text) }
    }

    func testATokenIsForTheAddressItWasGivenFor() throws {
        XCTAssertFalse(kept.isFor(url("https://a.example")))
        try kept.write(" secret\n", for: url("https://a.example"))
        XCTAssertEqual(try kept.read(), "secret")
        XCTAssertTrue(kept.isFor(url("https://A.example:443/")))
        for other in ["http://a.example", "https://a.example:8443", "https://b.example", "https://a.example.evil.example",
                      "https://a.example@b.example"] {
            XCTAssertFalse(kept.isFor(url(other)), other)
        }
        try kept.write("another", for: url("http://b:1"))
        XCTAssertFalse(kept.isFor(url("https://a.example")))
        XCTAssertTrue(kept.isFor(url("http://b:1")))
        for file in [kept.file, kept.addressFile] {
            let mode = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? NSNumber
            XCTAssertEqual(mode?.intValue, 0o600)
        }
        XCTAssertThrowsError(try kept.write("third", for: url("ftp://c")))
        XCTAssertEqual(try kept.read(), "another", "a refusal changes nothing")
        try kept.remove()
        XCTAssertNil(try kept.read())
        XCTAssertNil(try kept.address())
    }

    /// Only a token that has no address is given one, and only once.
    func testAnEarlierBuildsTokenTakesTheAddressItWasUsedWith() throws {
        try kept.adopt(url("https://a.example"))
        XCTAssertNil(try kept.address(), "no token, no address")
        try kept.write("secret", for: url("https://a.example"))
        try FileManager.default.removeItem(at: kept.addressFile)
        XCTAssertFalse(kept.isFor(url("https://a.example")))
        try kept.adopt(url("https://a.example"))
        try kept.adopt(url("https://b.example"))
        XCTAssertTrue(kept.isFor(url("https://a.example")))
        XCTAssertFalse(kept.isFor(url("https://b.example")))
    }

    func testTheCommandLineSendsTheKeptTokenToItsAddressAlone() throws {
        try kept.write("secret", for: url("https://a.example"))
        XCTAssertNoThrow(try CASCommand.remote("https://a.example", tokenFile: nil, kept: kept.file))
        XCTAssertThrowsError(try CASCommand.remote("https://b.example", tokenFile: nil, kept: kept.file)) {
            XCTAssertTrue("\($0)".contains("https://a.example:443"), "\($0)")
        }
        XCTAssertNoThrow(try CASCommand.remote("https://b.example", tokenFile: kept.file.path), "a file that is named goes where it is sent")
        try FileManager.default.removeItem(at: kept.addressFile)
        XCTAssertNoThrow(try CASCommand.remote("https://b.example", tokenFile: nil, kept: kept.file), "as before the addresses")
        try kept.write("secret", for: url("https://a.example"))
        try FileManager.default.removeItem(at: kept.file)
        XCTAssertNoThrow(try CASCommand.remote("https://b.example", tokenFile: nil, kept: kept.file), "an address without a token holds nothing back")
    }
}
