import Foundation
import SwiftData
import XCTest
@testable import TajikDictionary

final class ReaderForegroundAndLibraryAdmissionTests: XCTestCase {
    func testSameMountedForegroundVisitResumesOnceAfterInterruption() throws {
        let first = try XCTUnwrap(ReaderForegroundVisitAdmission.reconcile(nil,
            visible: true, foreground: true, authorityCurrent: true, routeRetired: false))
        XCTAssertEqual(ReaderForegroundVisitAdmission.reconcile(first,
            visible: true, foreground: true, authorityCurrent: true, routeRetired: false), first)
        let background = ReaderForegroundVisitAdmission.reconcile(first,
            visible: true, foreground: false, authorityCurrent: true, routeRetired: false)
        XCTAssertNil(background)
        let resumed = try XCTUnwrap(ReaderForegroundVisitAdmission.reconcile(background,
            visible: true, foreground: true, authorityCurrent: true, routeRetired: false))
        XCTAssertNotEqual(resumed, first)
        XCTAssertEqual(ReaderForegroundVisitAdmission.reconcile(resumed,
            visible: true, foreground: true, authorityCurrent: true, routeRetired: false), resumed)
        XCTAssertNil(ReaderForegroundVisitAdmission.reconcile(resumed,
            visible: false, foreground: true, authorityCurrent: true, routeRetired: false))
        XCTAssertNil(ReaderForegroundVisitAdmission.reconcile(resumed,
            visible: true, foreground: true, authorityCurrent: false, routeRetired: false))
    }

    func testPositiveReplacementCannotRegainRouteButUncertainObservationDoesNotProveReplacement() {
        let owner = UUID(), other = UUID()
        XCTAssertFalse(ReaderForegroundVisitAdmission.positivelyReplaced(original: owner, observed: nil))
        XCTAssertFalse(ReaderForegroundVisitAdmission.positivelyReplaced(original: nil, observed: owner))
        XCTAssertFalse(ReaderForegroundVisitAdmission.positivelyReplaced(original: owner, observed: owner))
        let retired = ReaderForegroundVisitAdmission.positivelyReplaced(original: owner, observed: other)
        XCTAssertTrue(retired)
        XCTAssertNil(ReaderForegroundVisitAdmission.reconcile(nil,
            visible: true, foreground: true, authorityCurrent: true, routeRetired: retired))
        let firstRepository = NSObject(), nextRepository = NSObject()
        XCTAssertTrue(ReaderForegroundVisitAdmission.positivelyReplaced(
            original: ObjectIdentifier(firstRepository), observed: ObjectIdentifier(nextRepository)))
        XCTAssertFalse(ReaderForegroundVisitAdmission.positivelyReplaced(
            original: ObjectIdentifier(firstRepository), observed: nil))
    }

    @MainActor
    func testPrivateLibraryRowsRejectForeignAndDeletedRecordsWhileEmptyMountedLibraryIsValid() throws {
        let container = try ModelContainer(for: ReaderDocumentRecord.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let mounted = ModelContext(container), foreign = ModelContext(container)
        mounted.autosaveEnabled = false
        foreign.autosaveEnabled = false
        let local = ReaderDocumentRecord(id: "local", title: "local private title",
            format: "txt", bodyText: "local private text")
        let stale = ReaderDocumentRecord(id: "stale", title: "foreign private title",
            format: "txt", bodyText: "foreign private text")
        mounted.insert(local)
        foreign.insert(stale)
        XCTAssertTrue(TodayQueryRowsAdmission.allCurrent([local], context: mounted))
        XCTAssertFalse(TodayQueryRowsAdmission.allCurrent([local, stale], context: mounted))
        XCTAssertFalse(TodayQueryRowsAdmission.allCurrent([stale], context: mounted))
        XCTAssertTrue(TodayQueryRowsAdmission.allCurrent([ReaderDocumentRecord](), context: mounted))
        try mounted.save()
        mounted.delete(local)
        XCTAssertFalse(TodayQueryRowsAdmission.allCurrent([local], context: mounted))
    }
}
