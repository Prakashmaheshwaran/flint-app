#if canImport(AppIntents) && canImport(FamilyControls)
import XCTest
import FamilyControls
@testable import Flint
@testable import FlintCore

final class FlintAppGroupQueryTests: XCTestCase {
    func testEntitiesThrowsWhenRequestedAppGroupWasDeleted() async throws {
        let work = FlintAppGroup(id: "g-work", name: "Work", selection: FamilyActivitySelection())
        let query = FlintAppGroupQuery(loadGroups: { [work] })

        let found = try await query.entities(for: ["g-work"])
        XCTAssertEqual(found.map(\.id), ["g-work"])
        XCTAssertEqual(found.map(\.name), ["Work"])

        let empty = try await query.entities(for: [])
        XCTAssertTrue(empty.isEmpty)

        for requested in [["g-deleted"], ["g-work", "g-deleted"]] {
            do {
                _ = try await query.entities(for: requested)
                XCTFail("Expected missing-group error for \(requested) instead of returning []")
            } catch let error as FlintAppGroupQueryError {
                XCTAssertEqual(error, .missingGroup)
                XCTAssertNotNil(error.errorDescription)
            }
        }
    }

    func testEntitiesThrowsUnavailableWhenGroupStoreCannotBeRead() async {
        let query = FlintAppGroupQuery(loadGroups: { nil })
        do {
            _ = try await query.entities(for: ["g-work"])
            XCTFail("Expected .unavailable")
        } catch let error as FlintAppGroupQueryError {
            XCTAssertEqual(error, .unavailable)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }
}
#endif
