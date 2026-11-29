import Foundation

enum BackendKind: String, CaseIterable {
    case appleNotes = "apple-notes"
}

/// A backend-owned save location. Only the owning backend interprets `id`.
struct SaveDestination: Equatable, Hashable {
    let id: String
    let name: String
    /// Grouping shown in the destination menu, such as a Notes account.
    let group: String
}

/// A destination captured together with its store revision, so a save can be
/// reconciled against later user changes without reading the live selection.
struct DestinationSelection: Equatable {
    let destination: SaveDestination?
    let revision: UInt64
}

enum SaveResult: Equatable {
    case success
    case successUsingDefaultFolder
    case unauthorized(String)
    case failed(String)
    case outcomeUnknown(String)

    var succeeded: Bool { self == .success || self == .successUsingDefaultFolder }
    var errorDetail: String? {
        switch self {
        case .success, .successUsingDefaultFolder: return nil
        case .unauthorized(let detail), .failed(let detail), .outcomeUnknown(let detail): return detail
        }
    }
    var needsAuthorization: Bool {
        if case .unauthorized = self { return true }
        return false
    }
}

/// Content and destination frozen on the main thread; `commit` runs on the save queue
/// and must not read editor or selection state.
struct PreparedSave {
    let destination: DestinationSelection
    let commit: () -> SaveResult
}

/// Backend-specific user-facing wording, resolved in the current editor language.
struct BackendText {
    let save: String
    let saving: String
    let savingHint: String
    let saved: String
    let saveFailed: String
    let loadingDestinations: String
    let authorizationTitle: String
    let authorizationAdvice: String
}

protocol NoteBackend: AnyObject {
    var kind: BackendKind { get }
    var text: BackendText { get }
    var destinations: DestinationStore { get }
    var authorizationSettingsURL: URL? { get }

    /// Called on the main thread with a committed editor snapshot.
    func prepareSave(_ document: EditorDocument, destination: DestinationSelection) throws -> PreparedSave
    /// Called off the main thread.
    func fetchDestinations() throws -> [SaveDestination]
    func isAuthorizationError(_ error: Error) -> Bool
}

enum BackendRegistry {
    private static let appleNotes = AppleNotesBackend()

    static func backend(for kind: BackendKind) -> NoteBackend {
        switch kind {
        case .appleNotes: return appleNotes
        }
    }

    static var active: NoteBackend { backend(for: .appleNotes) }
}
