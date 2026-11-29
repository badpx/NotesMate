import AppKit
import SwiftUI

// Same production view/editor, isolated draft and an inspectable local export instead of Notes.
let app = NSApplication.shared
app.setActivationPolicy(.regular)
let root = URL(fileURLWithPath: CommandLine.arguments.dropFirst().first ?? "/private/tmp/NotesMateEditorHarness")
let drafts = DraftStore(directory: root)
let model = NoteEditorModel(drafts: drafts)
let panel = NSPanel(contentRect: NSRect(x: 300, y: 200, width: 460, height: 540),
                    styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
panel.title = "NotesMate Editor Harness"
panel.minSize = NSSize(width: 280, height: 240)
/// Writes an inspectable local HTML export instead of saving to Notes.
final class HarnessBackend: NoteBackend {
    let kind = BackendKind.appleNotes
    let destinations = AppleNotesBackend.destinationStore
    var authorizationSettingsURL: URL? { nil }
    var text: BackendText { AppleNotesBackend().text }
    func prepareSave(_ document: EditorDocument, destination: DestinationSelection) -> PreparedSave {
        let html = HTMLExporter.export(document).bodyHTML
        return PreparedSave(destination: destination) {
            // Optional local-only latency injection for observing the saving indicator.
            if let value = try? String(contentsOf: root.appendingPathComponent("save-delay")),
               let seconds = Double(value.trimmingCharacters(in: .whitespacesAndNewlines)) {
                Thread.sleep(forTimeInterval: min(30, max(0, seconds)))
            }
            do {
                try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
                try html.write(to: root.appendingPathComponent("export.html"), atomically: true, encoding: .utf8)
                return .success
            } catch { return .failed(error.localizedDescription) }
        }
    }
    func fetchDestinations() throws -> [SaveDestination] { [] }
    func isAuthorizationError(_ error: Error) -> Bool { false }
}
model.backend = HarnessBackend()
let view = NoteEditorView(isPinned: true, onClose: { model.flushPendingPersist(); app.terminate(nil) },
    onPinChanged: { _ in }, onSaved: { panel.title = "NotesMate Editor Harness — saved locally" }, model: model)
panel.contentView = NSHostingView(rootView: view)
let menu = NSMenu()
let item = NSMenuItem(); menu.addItem(item)
let appMenu = NSMenu()
appMenu.addItem(withTitle: "Quit", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
item.submenu = appMenu
app.mainMenu = menu
panel.makeKeyAndOrderFront(nil)
app.activate(ignoringOtherApps: true)
DispatchQueue.main.async { panel.makeFirstResponder(model.bridge.textView) }
app.run()
