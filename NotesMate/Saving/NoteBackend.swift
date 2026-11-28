import Foundation

enum BackendKind: String, CaseIterable {
    case appleNotes = "apple-notes"
    case obsidian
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
    static let didChangeNotification = Notification.Name("NotesMate.backend.didChange")
    private static let activeKey = "NotesMate.backend.active"
    private static let appleNotes = AppleNotesBackend()
    private static let obsidian = ObsidianBackend()
    static var defaults: UserDefaults = .standard

    static func backend(for kind: BackendKind) -> NoteBackend {
        switch kind {
        case .appleNotes: return appleNotes
        case .obsidian: return obsidian
        }
    }

    static var activeKind: BackendKind {
        defaults.string(forKey: activeKey).flatMap(BackendKind.init(rawValue:)) ?? .appleNotes
    }

    static var active: NoteBackend { backend(for: activeKind) }

    static func activate(_ kind: BackendKind) {
        guard kind != activeKind else { return }
        defaults.set(kind.rawValue, forKey: activeKey)
        NotificationCenter.default.post(name: didChangeNotification, object: nil)
    }
}
