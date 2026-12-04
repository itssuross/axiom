import AxiomCore
import XCTest

final class AxiomVersionTests: XCTestCase {
    func testVersionIsNonEmpty() {
        XCTAssertFalse(AxiomVersion.current.isEmpty)
    }
}
