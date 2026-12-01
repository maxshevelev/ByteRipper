import CodeView
import Workspace
import XCTest
@testable import ByteRipper

/// The places the code panel's Search tab looks in, as a workspace keeps
/// them: by name, with the old scope beside them for a build before them,
/// and a screen written before them read through its scope.
final class WorkspaceSearchPlacesTests: XCTestCase {
    func testPlacesAreKeptByNameWithTheNearestScope() {
        XCTAssertEqual(MainViewController.searchPlaceNames(.all), ["description", "code", "comments"])
        XCTAssertEqual(MainViewController.searchPlaceNames([.comments]), ["comments"])
        XCTAssertEqual(MainViewController.searchScope(.all), "everywhere")
        XCTAssertEqual(MainViewController.searchScope(.description), "description")
        XCTAssertEqual(MainViewController.searchScope([.code]), "functions")
        XCTAssertEqual(MainViewController.searchScope([.description, .comments]), "everywhere",
                       "nothing ticked is left out")
        XCTAssertEqual(MainViewController.searchScope([.code, .comments]), "functions")
        XCTAssertEqual(MainViewController.searchScope([]), "everywhere")
    }

    func testPlacesComeBackAndAnOldScopeReadsAsItsPlaces() {
        func places(scope: String, _ names: [String]?) -> CodeSearchPlaces {
            MainViewController.searchPlaces(CodeScreenState.Search(pattern: "x", scope: scope, places: names))
        }
        XCTAssertEqual(places(scope: "functions", ["description", "comments"]), [.description, .comments])
        XCTAssertEqual(places(scope: "everywhere", []), [])
        XCTAssertEqual(places(scope: "everywhere", nil), .all)
        XCTAssertEqual(places(scope: "functions", nil), [.code, .comments])
        XCTAssertEqual(places(scope: "description", nil), .description)
        XCTAssertEqual(places(scope: "something else", nil), .all)
    }
}
