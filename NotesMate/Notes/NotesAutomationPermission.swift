import AppKit
import Carbon

enum NotesAutomationPermission {
    private static let needsAuthorizationKey = "NotesMate.notesAutomation.needsAuthorization"
    private static let isAuthorizedKey = "NotesMate.notesAutomation.isAuthorized"
    static let settingsURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation")!
    /// Posted (on any thread) after a running Notes app accepted an Apple Event or permission check.
    static let didVerifyNotification = Notification.Name("NotesMate.notesAutomation.didVerify")

    enum AccessState: Equatable {
        case authorized
        /// The cached result says authorized, but Notes isn't running so it can't be confirmed now.
        case previouslyAuthorized
        case notAuthorized
    }

    static func accessState(verified: Bool, defaults: UserDefaults = .standard) -> AccessState {
        if shouldShowAuthorizationMenu(in: defaults) { return .notAuthorized }
        return verified ? .authorized : .previouslyAuthorized
    }

    static var needsAuthorization: Bool {
        needsAuthorization(in: .standard)
    }

    static var shouldShowAuthorizationMenu: Bool {
        shouldShowAuthorizationMenu(in: .standard)
    }

    static func shouldShowAuthorizationMenu(in defaults: UserDefaults) -> Bool {
        !defaults.bool(forKey: isAuthorizedKey) || needsAuthorization(in: defaults)
    }

    static func needsAuthorization(in defaults: UserDefaults) -> Bool {
        defaults.bool(forKey: needsAuthorizationKey)
    }

    static func isAuthorizationError(_ number: Int) -> Bool {
        number == Int(errAEEventNotPermitted) || number == Int(errAEEventWouldRequireUserConsent)
    }

    static func recordScriptError(_ number: Int, defaults: UserDefaults = .standard) {
        if isAuthorizationError(number) {
            defaults.set(true, forKey: needsAuthorizationKey)
            defaults.removeObject(forKey: isAuthorizedKey)
        }
    }

    static func recordScriptSuccess(defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: needsAuthorizationKey)
        defaults.set(true, forKey: isAuthorizedKey)
        NotificationCenter.default.post(name: didVerifyNotification, object: nil)
    }

    @discardableResult
    static func determine(for notes: NSRunningApplication, askUserIfNeeded: Bool) -> OSStatus {
        var pid = notes.processIdentifier
        var target = AEAddressDesc()
        let creationStatus = AECreateDesc(DescType(typeKernelProcessID), &pid, MemoryLayout<pid_t>.size, &target)
        guard creationStatus == noErr else { return OSStatus(creationStatus) }
        defer { AEDisposeDesc(&target) }
        let status = AEDeterminePermissionToAutomateTarget(&target, AEEventClass(typeWildCard), AEEventID(typeWildCard), askUserIfNeeded)
        if status == noErr {
            recordScriptSuccess()
        } else {
            recordScriptError(Int(status))
        }
        return status
    }

    /// Reconcile the cached menu state without triggering a permission prompt.
    /// Apple requires the target application to be running for this check.
    /// Returns whether the check ran, i.e. whether the cached state is now confirmed.
    @discardableResult
    static func refreshIfNotesIsRunning() -> Bool {
        guard let notes = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.Notes").first else { return false }
        determine(for: notes, askUserIfNeeded: false)
        return true
    }
}
