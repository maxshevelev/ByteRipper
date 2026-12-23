import CodeView
import Workspace
import XCTest
@testable import ByteRipper

/// The places the code panel's Search tab looks in, as a workspace keeps
/// them: by name, with the old scope beside them for a build before them,
/// and a screen written before them read through its scope.
final class WorkspaceSearchPlacesTests: XCTestCase {
    func testPlacesAreKeptByNameWithTheNearestScope() {
        XCTAssertEqual(CodeScreenState.searchPlaceNames(.all), ["description", "code", "comments"])
        XCTAssertEqual(CodeScreenState.searchPlaceNames([.comments]), ["comments"])
        XCTAssertEqual(CodeScreenState.searchScope(.all), "everywhere")
        XCTAssertEqual(CodeScreenState.searchScope(.description), "description")
        XCTAssertEqual(CodeScreenState.searchScope([.code]), "functions")
        XCTAssertEqual(CodeScreenState.searchScope([.description, .comments]), "everywhere",
                       "nothing ticked is left out")
        XCTAssertEqual(CodeScreenState.searchScope([.code, .comments]), "functions")
        XCTAssertEqual(CodeScreenState.searchScope([]), "everywhere")
    }

    func testPlacesComeBackAndAnOldScopeReadsAsItsPlaces() {
        func places(scope: String, _ names: [String]?) -> CodeSearchPlaces {
            CodeScreenState.searchPlaces(CodeScreenState.Search(pattern: "x", scope: scope, places: names))
        }
        XCTAssertEqual(places(scope: "functions", ["description", "comments"]), [.description, .comments])
        XCTAssertEqual(places(scope: "everywhere", []), [])
        XCTAssertEqual(places(scope: "everywhere", nil), .all)
        XCTAssertEqual(places(scope: "functions", nil), [.code, .comments])
        XCTAssertEqual(places(scope: "description", nil), .description)
        XCTAssertEqual(places(scope: "something else", nil), .all)
    }
}
