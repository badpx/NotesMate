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
    @Published private(set) var launchAtLogin = false
    @Published private(set) var language: String?
    @Published private(set) var backend = BackendKind.appleNotes
    @Published private(set) var vault: URL?
    @Published private(set) var isVaultMissing = false
    @Published private(set) var isNotesAuthorized = false
    let actions: SettingsActions
    private var observers: [NSObjectProtocol] = []

    init(actions: SettingsActions) {
        self.actions = actions
        let center = NotificationCenter.default
        for name in [EditorLanguage.didChangeNotification, BackendRegistry.didChangeNotification, NSApplication.didBecomeActiveNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in self?.refresh() })
        }
        // Notes permission is re-checked in the background whenever the app becomes active.
        observers.append(center.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.refreshNotesAuthorization()
        })
        refresh()
    }

    deinit { observers.forEach(NotificationCenter.default.removeObserver) }

    func refresh() {
        objectWillChange.send()
        launchAtLogin = SMAppService.mainApp.status == .enabled
        language = EditorLanguage.override
        backend = BackendRegistry.activeKind
        if ObsidianVault.isConfigured, let url = ObsidianVault.resolve() {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            var isDirectory: ObjCBool = false
            vault = url
            isVaultMissing = !FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) || !isDirectory.boolValue
        } else {
            vault = nil
            isVaultMissing = ObsidianVault.isConfigured
        }
        refreshNotesAuthorization()
    }

    private func refreshNotesAuthorization() {
        let authorized = !NotesAutomationPermission.shouldShowAuthorizationMenu
        if authorized != isNotesAuthorized { isNotesAuthorized = authorized }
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
                get: { model.launchAtLogin },
                set: { model.setLaunchAtLogin($0) }
            ))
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
                    if model.isNotesAuthorized {
                        Label(EditorLanguage.text("Authorized"), systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                    } else {
                        Text(EditorLanguage.text("Not Authorized")).foregroundStyle(.secondary)
                    }
                }
                if !model.isNotesAuthorized {
                    HStack {
                        Spacer()
                        Button(EditorLanguage.text("Authorize Access to Notes")) { model.actions.authorizeNotes() }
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
        model.refresh()
        NSApp.activate(ignoringOtherApps: true)
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
    }

    func windowDidBecomeKey(_ notification: Notification) {
        model.refresh()
    }
}
