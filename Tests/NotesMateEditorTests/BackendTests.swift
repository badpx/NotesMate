import AppKit
import XCTest
@testable import NotesMateEditor

private final class FakeBackend: NoteBackend {
    struct Failure: LocalizedError { var errorDescription: String? { "prepare failed" } }
    let kind = BackendKind.appleNotes
    let destinations: DestinationStore
    var authorizationSettingsURL: URL? { nil }
    var text: BackendText { BackendText(save: "", saving: "", savingHint: "", saved: "", saveFailed: "",
                                        loadingDestinations: "", authorizationTitle: "", authorizationAdvice: "") }
    var result: SaveResult = .success
    var failPrepare = false
    var prepared: [(EditorDocument, DestinationSelection)] = []

    init(store: DestinationStore) { destinations = store }

    func prepareSave(_ document: EditorDocument, destination: DestinationSelection) throws -> PreparedSave {
        if failPrepare { throw Failure() }
        prepared.append((document, destination))
        let result = result
        return PreparedSave(destination: destination) { result }
    }
    func fetchDestinations() throws -> [SaveDestination] { [] }
    func isAuthorizationError(_ error: Error) -> Bool { false }
}

final class BackendTests: XCTestCase {
    func store() -> DestinationStore {
        let name = "NotesMate.backend.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        addTeardownBlock { defaults.removePersistentDomain(forName: name) }
        return DestinationStore(keys: .init(id: "id", name: "name", group: "group", selectorAvailable: "available"), defaults: defaults)
    }

    func model(_ backend: NoteBackend) -> NoteEditorModel {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        return NoteEditorModel(drafts: DraftStore(directory: directory), restore: false, backend: backend)
    }

    func testAppleNotesKeepsLegacyDestinationKeys() {
        let name = "NotesMate.legacy.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set("x-coredata://A/ICFolder/p1", forKey: "NotesMate.targetFolder.id")
        defaults.set("收件箱", forKey: "NotesMate.targetFolder.name")
        defaults.set("iCloud", forKey: "NotesMate.targetFolder.account")
        defaults.set(true, forKey: "NotesMate.folderSelector.available")
        let store = AppleNotesBackend.destinationStore
        let previous = store.defaults
        store.defaults = defaults
        defer { store.defaults = previous }
        XCTAssertEqual(store.target, SaveDestination(id: "x-coredata://A/ICFolder/p1", name: "收件箱", group: "iCloud"))
        XCTAssertTrue(store.isSelectorAvailable)
        XCTAssertTrue(BackendRegistry.active.destinations === store)
    }

    func testStoresAreIsolatedByKeys() {
        let a = store(), b = store()
        a.target = SaveDestination(id: "1", name: "One", group: "")
        XCTAssertNil(b.target)
        XCTAssertNotEqual(a.selection.revision, b.selection.revision)
    }

    func testModelSavesThroughInjectedBackendWithFrozenDestination() {
        let store = store()
        let folder = SaveDestination(id: "f", name: "F", group: "G")
        store.target = folder
        let backend = FakeBackend(store: store)
        let model = model(backend)
        model.bridge.load(.plain("hello"))
        XCTAssertEqual(model.save(), .success)
        XCTAssertEqual(backend.prepared.first?.0.text, "hello")
        XCTAssertEqual(backend.prepared.first?.1.destination, folder)
        XCTAssertTrue(model.isEmpty)
    }

    func testPrepareFailureKeepsDraftAndReportsError() {
        let backend = FakeBackend(store: store())
        backend.failPrepare = true
        let model = model(backend)
        model.bridge.load(.plain("keep"))
        XCTAssertEqual(model.save(), .failed("prepare failed"))
        XCTAssertEqual(model.lastSaveError, .failed("prepare failed"))
        XCTAssertEqual(model.bridge.document.text, "keep")
    }

    func testDefaultFallbackInvalidatesOnlyTheSavingBackendsUnchangedSelection() {
        let store = store()
        store.target = SaveDestination(id: "gone", name: "Gone", group: "")
        let backend = FakeBackend(store: store)
        backend.result = .successUsingDefaultFolder
        let model = model(backend)
        model.bridge.load(.plain("x"))
        model.save()
        XCTAssertNil(store.target)
    }

    func testFailedSaveKeepsTheBackendItStartedWith() {
        let saving = FakeBackend(store: store())
        saving.result = .unauthorized("denied")
        let model = model(saving)
        model.bridge.load(.plain("x"))
        let done = expectation(description: "saved")
        model.saveAsync { _ in done.fulfill() }
        model.backend = FakeBackend(store: store())
        wait(for: [done], timeout: 5)
        XCTAssertTrue(model.lastSaveBackend === saving)
        XCTAssertEqual(model.lastSaveError, .unauthorized("denied"))
    }

    func testAppleNotesFiltersTrashedFolders() throws {
        let backend = AppleNotesBackend(loader: {
            [SaveDestination(id: "1", name: "Recently Deleted", group: "iCloud"),
             SaveDestination(id: "2", name: "最近删除", group: "iCloud"),
             SaveDestination(id: "3", name: "Ideas", group: "iCloud")]
        })
        XCTAssertEqual(try backend.fetchDestinations().map(\.id), ["3"])
    }
}
