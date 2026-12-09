import Foundation

/// Persists one backend's chosen save destination and folder-selector availability.
final class DestinationStore {
    struct Keys {
        let id: String
        let name: String
        let group: String
        let selectorAvailable: String
    }

    private let keys: Keys
    private var revision: UInt64 = 0
    /// Injectable for tests; production code uses the standard suite.
    var defaults: UserDefaults

    init(keys: Keys, defaults: UserDefaults = .standard) {
        self.keys = keys
        self.defaults = defaults
    }

    var selection: DestinationSelection { DestinationSelection(destination: target, revision: revision) }

    /// The destination new notes are saved into; `nil` means the backend default.
    var target: SaveDestination? {
        get {
            guard let id = defaults.string(forKey: keys.id) else { return nil }
            return SaveDestination(id: id,
                                   name: defaults.string(forKey: keys.name) ?? "",
                                   group: defaults.string(forKey: keys.group) ?? "")
        }
        set {
            revision &+= 1
            defaults.set(newValue?.id, forKey: keys.id)
            defaults.set(newValue?.name, forKey: keys.name)
            defaults.set(newValue?.group, forKey: keys.group)
        }
    }

    /// Called on the main thread after a save fell back to the default destination.
    func invalidate(_ captured: DestinationSelection) {
        guard selection == captured else { return }
        target = nil
    }

    /// A new installation waits until the first successful save before reading destinations.
    /// Existing installations keep their previously available selector.
    var isSelectorAvailable: Bool { defaults.bool(forKey: keys.selectorAvailable) }

    func prepareForLaunch(hadOpenedEditorBefore: Bool) {
        guard defaults.object(forKey: keys.selectorAvailable) == nil else { return }
        defaults.set(hadOpenedEditorBefore, forKey: keys.selectorAvailable)
    }

    func recordSuccessfulSave() {
        defaults.set(true, forKey: keys.selectorAvailable)
    }
}

/// Main-thread request ordering and selection reconciliation, independent of SwiftUI.
struct DestinationRefreshState {
    struct Request {
        let generation: UInt64
        let selection: DestinationSelection
    }
    let store: DestinationStore
    /// Shared so a request from a replaced state (backend or vault switch) can never look current.
    private static var lastGeneration: UInt64 = 0
    private var generation: UInt64 = 0

    init(store: DestinationStore) { self.store = store }

    mutating func begin() -> Request {
        Self.lastGeneration &+= 1
        generation = Self.lastGeneration
        return Request(generation: generation, selection: store.selection)
    }

    func isCurrent(_ request: Request) -> Bool { request.generation == generation }

    func reconcile(_ list: [SaveDestination], for request: Request) {
        guard isCurrent(request), store.selection == request.selection,
              let target = request.selection.destination else { return }
        // Stable IDs survive renames; persist the current metadata too.
        let updated = list.first { $0.id == target.id }
        if updated != target { store.target = updated }
    }
}
