import AppKit
import Carbon
import ServiceManagement

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem!
    private var panelController: PanelController!
    private var settingsWindowController: SettingsWindowController?
    private var hotKeys: [EventHotKeyRef] = []
    private var hotKeyHandler: EventHandlerRef?
    private static let newNoteHotKeyID = EventHotKeyID(signature: 0x4E4D4E55, id: 1)
    private static let openNotesHotKeyID = EventHotKeyID(signature: 0x4E4D4E55, id: 2)
    private static let didShowFirstLaunchEditorKey = "didShowFirstLaunchEditor"
    private static let firstLaunchAnchorRetryLimit = 50

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        EditorLanguage.migrateLegacyOverride()

        AppleNotesBackend.destinationStore.prepareForLaunch(hadOpenedEditorBefore: UserDefaults.standard.bool(forKey: Self.didShowFirstLaunchEditorKey))

        panelController = PanelController()

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = statusItem.button {
            let icon = NSImage(named: "StatusIcon")
            icon?.size = NSSize(width: 18, height: 18)
            icon?.isTemplate = true
            icon?.accessibilityDescription = AppIdentity.productName
            button.image = icon
            button.action = #selector(statusItemClicked(_:))
            button.target = self
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        registerHotKeys()
        refreshNotesAutomationPermission()
        // The status item may need more than one run-loop turn to acquire a window
        // and its final menu-bar frame. Never show or persist an unanchored panel.
        DispatchQueue.main.async { [weak self] in self?.showFirstLaunchEditorWhenReady() }
    }

    private func showFirstLaunchEditorWhenReady(attempt: Int = 0) {
        guard !UserDefaults.standard.bool(forKey: Self.didShowFirstLaunchEditorKey) else { return }
        if panelController.isVisible {
            UserDefaults.standard.set(true, forKey: Self.didShowFirstLaunchEditorKey)
            return
        }
        if let button = statusItem.button {
            let welcome = EditorLanguage.format("Hello, welcome to {0}.\nCapture ideas and save to Apple Notes.", AppIdentity.productName)
            if panelController.show(relativeTo: button, welcomeMessage: welcome) {
                UserDefaults.standard.set(true, forKey: Self.didShowFirstLaunchEditorKey)
                return
            }
        }
        guard attempt < Self.firstLaunchAnchorRetryLimit else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
            self?.showFirstLaunchEditorWhenReady(attempt: attempt + 1)
        }
    }

    private func recordManualFirstLaunchOpen() {
        if panelController.isVisible {
            UserDefaults.standard.set(true, forKey: Self.didShowFirstLaunchEditorKey)
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if panelController.isSaving {
            panelController.prepareToQuit { [weak self] ready in
                guard let self else { sender.reply(toApplicationShouldTerminate: false); return }
                sender.reply(toApplicationShouldTerminate: ready || self.confirmQuitWithoutDraft())
            }
            return .terminateLater
        }
        return panelController.prepareToQuit() || confirmQuitWithoutDraft() ? .terminateNow : .terminateCancel
    }

    private func confirmQuitWithoutDraft() -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = EditorLanguage.text("Draft could not be saved locally. Keep the app open to avoid losing changes.")
        alert.addButton(withTitle: EditorLanguage.text("Cancel"))
        alert.addButton(withTitle: EditorLanguage.text("Quit NotesMate"))
        alert.window.level = .statusBar
        NSApp.activate(ignoringOtherApps: true)
        return alert.runModal() != .alertFirstButtonReturn
    }

    func applicationWillTerminate(_ notification: Notification) {
        for hotKey in hotKeys { UnregisterEventHotKey(hotKey) }
        if let hotKeyHandler { RemoveEventHandler(hotKeyHandler) }
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        refreshNotesAutomationPermission()
    }

    private func refreshNotesAutomationPermission() {
        DispatchQueue.global(qos: .utility).async {
            NotesAutomationPermission.refreshIfNotesIsRunning()
        }
    }

    private func registerHotKeys() {
        var eventType = EventTypeSpec(eventClass: OSType(kEventClassKeyboard),
                                      eventKind: UInt32(kEventHotKeyPressed))
        let handlerStatus = InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
            guard let event, let context else { return OSStatus(eventNotHandledErr) }
            var identifier = EventHotKeyID()
            let status = GetEventParameter(event, EventParamName(kEventParamDirectObject),
                                           EventParamType(typeEventHotKeyID), nil,
                                           MemoryLayout<EventHotKeyID>.size, nil, &identifier)
            guard status == noErr,
                  identifier.signature == AppDelegate.newNoteHotKeyID.signature else {
                return OSStatus(eventNotHandledErr)
            }
            let delegate = Unmanaged<AppDelegate>.fromOpaque(context).takeUnretainedValue()
            switch identifier.id {
            case AppDelegate.newNoteHotKeyID.id:
                delegate.toggleNoteWindow()
            case AppDelegate.openNotesHotKeyID.id:
                DispatchQueue.main.async { [weak delegate] in delegate?.openNotes(nil) }
            default:
                return OSStatus(eventNotHandledErr)
            }
            return noErr
        }, 1, &eventType, Unmanaged.passUnretained(self).toOpaque(), &hotKeyHandler)

        var failures: [String] = []
        for (keyCode, identifier, label) in [
            (kVK_ANSI_N, Self.newNoteHotKeyID, EditorLanguage.text("New Note ⌃⌘N")),
            (kVK_ANSI_O, Self.openNotesHotKeyID, EditorLanguage.text("Open Notes ⌃⌘O")),
        ] {
            var hotKey: EventHotKeyRef?
            let status = handlerStatus == noErr
                ? RegisterEventHotKey(UInt32(keyCode), UInt32(controlKey | cmdKey), identifier,
                                      GetApplicationEventTarget(), 0, &hotKey)
                : handlerStatus
            if status == noErr, let hotKey {
                hotKeys.append(hotKey)
            } else {
                failures.append(EditorLanguage.format("{0} (error: {1})", label, String(status)))
            }
        }
        // 一个快捷键注册失败时，仍保留另一个可用的快捷键。
        if hotKeys.isEmpty, let hotKeyHandler {
            RemoveEventHandler(hotKeyHandler)
            self.hotKeyHandler = nil
        }
        guard !failures.isEmpty else { return }
        let message = failures.joined(separator: "\n")
        DispatchQueue.main.async {
            NSApp.activate(ignoringOtherApps: true)
            let alert = NSAlert()
            alert.messageText = EditorLanguage.text("Unable to Register Shortcuts")
            alert.informativeText = EditorLanguage.format("These shortcuts may be in use by another app:\n{0}\nYou can still use the menu bar icon’s context menu.", message)
            alert.addButton(withTitle: EditorLanguage.text("OK"))
            alert.runModal()
        }
    }

    private func toggleNoteWindow() {
        DispatchQueue.main.async { [weak self] in
            guard let self, let button = self.statusItem.button else { return }
            self.panelController.toggle(relativeTo: button)
            self.recordManualFirstLaunchOpen()
        }
    }

    @objc private func newNote(_ sender: Any?) {
        // 等菜单关闭后再激活面板，避免菜单跟踪结束时夺走输入焦点。
        DispatchQueue.main.async { [weak self] in
            guard let self, let button = self.statusItem.button else { return }
            self.panelController.show(relativeTo: button)
            self.recordManualFirstLaunchOpen()
        }
    }

    @objc private func statusItemClicked(_ sender: NSStatusBarButton) {
        guard let event = NSApp.currentEvent else { return }
        if event.type == .rightMouseUp {
            showContextMenu()
        } else {
            panelController.toggle(relativeTo: sender)
            recordManualFirstLaunchOpen()
        }
    }

    private func showContextMenu() {
        let menu = NSMenu()

        let newNoteItem = NSMenuItem(
            title: EditorLanguage.text("New Note"),
            action: #selector(newNote(_:)),
            keyEquivalent: "n"
        )
        newNoteItem.keyEquivalentModifierMask = [.control, .command]
        newNoteItem.target = self
        menu.addItem(newNoteItem)

        let usesObsidian = BackendRegistry.activeKind == .obsidian
        let openNotesItem = NSMenuItem(
            title: EditorLanguage.text(usesObsidian ? "Open Obsidian" : "Open Notes"),
            action: #selector(openNotes(_:)),
            keyEquivalent: "o"
        )
        openNotesItem.keyEquivalentModifierMask = [.control, .command]
        openNotesItem.target = self
        menu.addItem(openNotesItem)
        if !usesObsidian, NotesAutomationPermission.shouldShowAuthorizationMenu {
            let permissionItem = NSMenuItem(
                title: EditorLanguage.text("Authorize Access to Notes"),
                action: #selector(authorizeNotes(_:)),
                keyEquivalent: ""
            )
            permissionItem.target = self
            menu.addItem(permissionItem)
        }
        menu.addItem(.separator())

        let backendItem = NSMenuItem(title: EditorLanguage.text("Save To"), action: nil, keyEquivalent: "")
        let backendMenu = NSMenu()
        for (kind, title) in [(BackendKind.appleNotes, "Apple Notes"), (.obsidian, "Obsidian")] {
            let item = NSMenuItem(title: EditorLanguage.text(title), action: #selector(selectBackend(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = kind.rawValue
            item.state = BackendRegistry.activeKind == kind ? .on : .off
            backendMenu.addItem(item)
        }
        backendMenu.addItem(.separator())
        let vaultItem = NSMenuItem(title: EditorLanguage.text("Choose Obsidian Vault…"),
                                   action: #selector(chooseObsidianVault(_:)), keyEquivalent: "")
        vaultItem.target = self
        backendMenu.addItem(vaultItem)
        backendItem.submenu = backendMenu
        menu.addItem(backendItem)
        menu.addItem(.separator())

        let launchItem = NSMenuItem(
            title: EditorLanguage.text("Launch at Login"),
            action: #selector(toggleLaunchAtLogin(_:)),
            keyEquivalent: ""
        )
        launchItem.target = self
        switch SMAppService.mainApp.status {
        case .enabled: launchItem.state = .on
        case .requiresApproval: launchItem.state = .mixed
        default: launchItem.state = .off
        }
        menu.addItem(launchItem)

        #if DEBUG
        menu.addItem(.separator())
        let languageItem = NSMenuItem(title: EditorLanguage.text("Language"), action: nil, keyEquivalent: "")
        let languageMenu = NSMenu()
        let systemItem = NSMenuItem(
            title: EditorLanguage.text("Follow System Language"),
            action: #selector(selectDebugLanguage(_:)),
            keyEquivalent: ""
        )
        systemItem.target = self
        systemItem.state = EditorLanguage.override == nil ? .on : .off
        languageMenu.addItem(systemItem)
        languageMenu.addItem(.separator())
        for code in EditorLanguage.supported {
            let item = NSMenuItem(title: EditorLanguage.nativeNames[code] ?? code, action: #selector(selectDebugLanguage(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = code
            item.state = EditorLanguage.override == code ? .on : .off
            languageMenu.addItem(item)
        }
        languageItem.submenu = languageMenu
        menu.addItem(languageItem)
        menu.addItem(.separator())
        #endif

        let settingsItem = NSMenuItem(
            title: EditorLanguage.text("Settings…"),
            action: #selector(openSettings(_:)),
            keyEquivalent: ","
        )
        settingsItem.target = self
        menu.addItem(settingsItem)
        menu.addItem(.separator())

        let quitItem = NSMenuItem(
            title: EditorLanguage.text("Quit NotesMate"),
            action: #selector(quit(_:)),
            keyEquivalent: "q"
        )
        quitItem.target = self
        menu.addItem(quitItem)

        statusItem.menu = menu
        statusItem.button?.performClick(nil)
        statusItem.menu = nil
    }

    #if DEBUG
    @objc private func selectDebugLanguage(_ sender: NSMenuItem) {
        let language = sender.representedObject as? String
        DispatchQueue.main.async { EditorLanguage.setOverride(language) }
    }
    #endif

    @objc func openSettings(_ sender: Any?) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if self.settingsWindowController == nil {
                self.settingsWindowController = SettingsWindowController(actions: SettingsActions(
                    selectBackend: { [weak self] in self?.activateBackend($0) },
                    chooseVault: { [weak self] in self?.chooseObsidianVault(nil) },
                    authorizeNotes: { [weak self] in self?.authorizeNotes(nil) },
                    setLaunchAtLogin: { [weak self] in self?.setLaunchAtLogin($0) }
                ))
            }
            self.settingsWindowController?.show()
        }
    }

    @objc private func authorizeNotes(_ sender: Any?) {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Notes") else {
            showOpenNotesError(EditorLanguage.text("Apple Notes could not be found."))
            return
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        NSWorkspace.shared.openApplication(at: url, configuration: configuration) { [weak self] notes, error in
            if let error {
                DispatchQueue.main.async { self?.showOpenNotesError(error.localizedDescription) }
                return
            }
            guard let notes else { return }
            DispatchQueue.global(qos: .userInitiated).async {
                let status = NotesAutomationPermission.determine(for: notes, askUserIfNeeded: true)
                if status != noErr {
                    DispatchQueue.main.async {
                        NSWorkspace.shared.open(NotesAutomationPermission.settingsURL)
                    }
                }
            }
        }
    }

    @objc private func selectBackend(_ sender: NSMenuItem) {
        guard let kind = (sender.representedObject as? String).flatMap(BackendKind.init(rawValue:)) else { return }
        DispatchQueue.main.async { [weak self] in self?.activateBackend(kind) }
    }

    private func activateBackend(_ kind: BackendKind) {
        if kind == .obsidian, !ObsidianVault.isConfigured {
            chooseObsidianVault(nil)
        } else {
            BackendRegistry.activate(kind)
        }
    }

    @objc private func chooseObsidianVault(_ sender: Any?) {
        DispatchQueue.main.async { [weak self] in
            NSApp.activate(ignoringOtherApps: true)
            let panel = NSOpenPanel()
            panel.canChooseDirectories = true
            panel.canChooseFiles = false
            panel.allowsMultipleSelection = false
            panel.canCreateDirectories = true
            panel.message = EditorLanguage.text("Choose your Obsidian vault folder.")
            panel.prompt = EditorLanguage.text("Choose")
            guard panel.runModal() == .OK, let url = panel.url else { return }
            do {
                try ObsidianVault.remember(url)
            } catch {
                self?.showAlert(title: EditorLanguage.text("Unable to Use This Folder"), message: error.localizedDescription)
                return
            }
            let store = ObsidianBackend.destinationStore
            store.target = nil
            store.recordSuccessfulSave()
            if BackendRegistry.activeKind == .obsidian {
                NotificationCenter.default.post(name: BackendRegistry.didChangeNotification, object: nil)
            } else {
                BackendRegistry.activate(.obsidian)
            }
        }
    }

    private func openObsidian() {
        let target = ObsidianVault.openTarget() ?? URL(string: "obsidian://open")!
        guard NSWorkspace.shared.urlForApplication(toOpen: target) != nil else {
            showAlert(title: EditorLanguage.text("Unable to Open Obsidian"), message: EditorLanguage.text("Obsidian could not be found."))
            return
        }
        NSWorkspace.shared.open(target)
    }

    private func showAlert(title: String, message: String) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.alertStyle = .warning
        alert.addButton(withTitle: EditorLanguage.text("OK"))
        alert.runModal()
    }

    @objc private func openNotes(_ sender: Any?) {
        if BackendRegistry.activeKind == .obsidian { openObsidian(); return }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Notes") else {
            showOpenNotesError(EditorLanguage.text("Apple Notes could not be found."))
            return
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        NSWorkspace.shared.openApplication(at: url, configuration: configuration) { [weak self] _, error in
            guard let error else { return }
            DispatchQueue.main.async { self?.showOpenNotesError(error.localizedDescription) }
        }
    }

    private func showOpenNotesError(_ message: String) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = EditorLanguage.text("Unable to Open Notes")
        alert.informativeText = message
        alert.alertStyle = .warning
        alert.addButton(withTitle: EditorLanguage.text("OK"))
        alert.runModal()
    }

    @objc private func toggleLaunchAtLogin(_ sender: NSMenuItem) {
        setLaunchAtLogin(!isLaunchAtLoginRegistered)
    }

    /// A registration waiting for approval in System Settings counts as on, so turning it off withdraws it.
    private var isLaunchAtLoginRegistered: Bool {
        let status = SMAppService.mainApp.status
        return status == .enabled || status == .requiresApproval
    }

    private func setLaunchAtLogin(_ enabled: Bool) {
        guard enabled != isLaunchAtLoginRegistered else { return }
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            NSApp.activate(ignoringOtherApps: true)
            let alert = NSAlert()
            alert.messageText = EditorLanguage.text("Unable to Update Launch at Login")
            alert.informativeText = error.localizedDescription
            alert.alertStyle = .warning
            alert.addButton(withTitle: EditorLanguage.text("OK"))
            alert.runModal()
        }
    }

    @objc private func quit(_ sender: Any?) {
        NSApp.terminate(nil)
    }
}
