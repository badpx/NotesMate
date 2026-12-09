import SwiftUI

@main
struct NotesMateApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        Settings {
            EmptyView()
        }
        .commands {
            // A menu-bar-only app cannot reliably bring the SwiftUI Settings scene forward,
            // so ⌘, opens the app's own settings window.
            CommandGroup(replacing: .appSettings) {
                Button(EditorLanguage.text("Settings…")) { appDelegate.openSettings(nil) }
                    .keyboardShortcut(",", modifiers: .command)
            }
        }
    }
}
