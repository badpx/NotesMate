import AppKit
import ServiceManagement
import SwiftUI

/// Settings actions shared with the status-item menu, so both paths change state the same way.
struct SettingsActions {
    var selectBackend: (BackendKind) -> Void
    var chooseVault: () -> Void
    var authorizeNotes: () -> Void
    var setLaunchAtLogin: (Bool) -> Void
}

final class SettingsModel: ObservableObject {
    @Published private(set) var loginItemStatus = SMAppService.Status.notRegistered
    @Published private(set) var language: String?
    @Published private(set) var backend = BackendKind.appleNotes
    @Published private(set) var vault: URL?
    @Published private(set) var isVaultMissing = false
    @Published private(set) var notesAccess = NotesAutomationPermission.AccessState.notAuthorized
    let actions: SettingsActions
    /// System state is only checked while the window is open, so a closed settings window
    /// never makes app activation wait on the file system or Apple Events.
    var isVisible = false {
        didSet { if isVisible, !oldValue { refresh() } }
    }
    private var isNotesVerified = false
    private var vaultCheck = 0
    private var observers: [NSObjectProtocol] = []

    var isLaunchAtLoginOn: Bool { loginItemStatus == .enabled || loginItemStatus == .requiresApproval }

    init(actions: SettingsActions) {
        self.actions = actions
        let center = NotificationCenter.default
        for name in [EditorLanguage.didChangeNotification, BackendRegistry.didChangeNotification, NSApplication.didBecomeActiveNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                if self?.isVisible == true { self?.refresh() }
            })
        }
        observers.append(center.addObserver(forName: NotesAutomationPermission.didVerifyNotification, object: nil, queue: .main) { [weak self] _ in
            self?.isNotesVerified = true
            self?.updateNotesAccess()
        })
        // Save errors record a lost permission in UserDefaults.
        observers.append(center.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            if self?.isVisible == true { self?.updateNotesAccess() }
        })
    }

    deinit { observers.forEach(NotificationCenter.default.removeObserver) }

    func refresh() {
        loginItemStatus = SMAppService.mainApp.status
        language = EditorLanguage.override
        backend = BackendRegistry.activeKind
        updateNotesAccess()
        guard isVisible else { return }
        vaultCheck += 1
        let check = vaultCheck
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = ObsidianVault.checkConfiguredVault()
            DispatchQueue.main.async {
                guard let self, check == self.vaultCheck else { return }
                self.vault = result.url
                self.isVaultMissing = result.isMissing
            }
        }
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let verified = NotesAutomationPermission.refreshIfNotesIsRunning()
            DispatchQueue.main.async {
                guard let self else { return }
                self.isNotesVerified = verified
                self.updateNotesAccess()
            }
        }
    }

    private func updateNotesAccess() {
        let access = NotesAutomationPermission.accessState(verified: isNotesVerified)
        if access != notesAccess { notesAccess = access }
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        actions.setLaunchAtLogin(enabled)
        refresh()
    }

    func setLanguage(_ language: String?) {
        EditorLanguage.setOverride(language)
        refresh()
    }

    func selectBackend(_ kind: BackendKind) {
        actions.selectBackend(kind)
        // A cancelled vault picker leaves the backend unchanged; redraw the old choice.
        refresh()
    }

    func openLoginItemsSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }

    func showVaultInFinder() {
        guard let vault else { return }
        let scoped = vault.startAccessingSecurityScopedResource()
        defer { if scoped { vault.stopAccessingSecurityScopedResource() } }
        NSWorkspace.shared.activateFileViewerSelecting([vault])
    }
}

struct SettingsView: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        TabView {
            GeneralSettingsView(model: model)
                .tabItem { Label(EditorLanguage.text("General"), systemImage: "gearshape") }
            SaveSettingsView(model: model)
                .tabItem { Label(EditorLanguage.text("Save"), systemImage: "square.and.arrow.down") }
            AboutSettingsView()
                .tabItem { Label(EditorLanguage.text("About"), systemImage: "info.circle") }
        }
        .padding(.top, 8)
        .frame(width: 480, height: 440)
    }
}

private struct GeneralSettingsView: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        Form {
            Toggle(EditorLanguage.text("Launch at Login"), isOn: Binding(
                get: { model.isLaunchAtLoginOn },
                set: { model.setLaunchAtLogin($0) }
            ))
            if model.loginItemStatus == .requiresApproval {
                Label(EditorLanguage.text("Waiting for approval in System Settings."), systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                HStack {
                    Spacer()
                    Button(EditorLanguage.text("Open Login Items Settings…")) { model.openLoginItemsSettings() }
                }
            }
            Picker(EditorLanguage.text("Language"), selection: Binding(
                get: { model.language ?? "" },
                set: { model.setLanguage($0.isEmpty ? nil : $0) }
            )) {
                Text(EditorLanguage.text("Follow System Language")).tag("")
                Divider()
                ForEach(EditorLanguage.supported, id: \.self) { code in
                    Text(EditorLanguage.nativeNames[code] ?? code).tag(code)
                }
            }
        }
        .formStyle(.grouped)
    }
}

private struct SaveSettingsView: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        Form {
            Section {
                Picker(EditorLanguage.text("Save To"), selection: Binding(
                    get: { model.backend },
                    set: { model.selectBackend($0) }
                )) {
                    Text(EditorLanguage.text("Apple Notes")).tag(BackendKind.appleNotes)
                    Text(EditorLanguage.text("Obsidian")).tag(BackendKind.obsidian)
                }
                .pickerStyle(.radioGroup)
            } footer: {
                Text(EditorLanguage.text("Choose the save folder from the editor toolbar."))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            Section(EditorLanguage.text("Obsidian")) {
                LabeledContent(EditorLanguage.text("Vault")) {
                    Text(model.vault?.path ?? EditorLanguage.text("Not Selected"))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                        .help(model.vault?.path ?? "")
                }
                if model.isVaultMissing {
                    Label(EditorLanguage.text("The vault folder could not be found. Choose it again."), systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                }
                HStack {
                    Spacer()
                    Button(EditorLanguage.text("Show in Finder")) { model.showVaultInFinder() }
                        .disabled(model.vault == nil || model.isVaultMissing)
                    Button(EditorLanguage.text("Choose Vault…")) { model.actions.chooseVault() }
                }
            }

            Section(EditorLanguage.text("Apple Notes")) {
                LabeledContent(EditorLanguage.text("Access to Notes")) {
                    switch model.notesAccess {
                    case .authorized:
                        Label(EditorLanguage.text("Authorized"), systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                    case .previouslyAuthorized:
                        Text(EditorLanguage.text("Previously Authorized")).foregroundStyle(.secondary)
                    case .notAuthorized:
                        Text(EditorLanguage.text("Not Authorized")).foregroundStyle(.secondary)
                    }
                }
                if model.notesAccess == .previouslyAuthorized {
                    Text(EditorLanguage.text("Notes isn't running, so access can't be checked right now."))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                if model.notesAccess != .authorized {
                    HStack {
                        Spacer()
                        Button(EditorLanguage.text(model.notesAccess == .previouslyAuthorized ? "Check Again" : "Authorize Access to Notes")) {
                            model.actions.authorizeNotes()
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
    }
}

private struct AboutSettingsView: View {
    private var version: String {
        let info = Bundle.main.infoDictionary
        return EditorLanguage.format("Version {0} ({1})",
                                     info?["CFBundleShortVersionString"] as? String ?? "–",
                                     info?["CFBundleVersion"] as? String ?? "–")
    }

    var body: some View {
        VStack(spacing: 10) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 96, height: 96)
            Text(AppIdentity.productName).font(.title2.bold())
            Text(version).foregroundStyle(.secondary).textSelection(.enabled)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

final class SettingsWindowController: NSWindowController, NSWindowDelegate {
    private let model: SettingsModel
    private var languageObserver: NSObjectProtocol?

    init(actions: SettingsActions) {
        model = SettingsModel(actions: actions)
        let window = NSWindow(contentViewController: NSHostingController(rootView: SettingsView(model: model)))
        window.styleMask = [.titled, .closable]
        window.title = EditorLanguage.text("Settings")
        window.isReleasedWhenClosed = false
        window.center()
        super.init(window: window)
        window.delegate = self
        languageObserver = NotificationCenter.default.addObserver(forName: EditorLanguage.didChangeNotification, object: nil, queue: .main) { [weak window] _ in
            window?.title = EditorLanguage.text("Settings")
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    deinit { languageObserver.map(NotificationCenter.default.removeObserver) }

    func show() {
        model.isVisible = true
        NSApp.activate(ignoringOtherApps: true)
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
    }

    func windowDidBecomeKey(_ notification: Notification) {
        model.refresh()
    }

    func windowWillClose(_ notification: Notification) {
        model.isVisible = false
    }
}
