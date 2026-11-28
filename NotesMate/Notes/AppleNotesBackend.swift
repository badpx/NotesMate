import AppKit

final class AppleNotesBackend: NoteBackend {
    /// Keeps the pre-multi-backend keys so existing selections carry over unchanged.
    static let destinationStore = DestinationStore(keys: .init(
        id: "NotesMate.targetFolder.id",
        name: "NotesMate.targetFolder.name",
        group: "NotesMate.targetFolder.account",
        selectorAvailable: "NotesMate.folderSelector.available"))

    /// 废纸篓文件夹（保存到废纸篓没有意义），中英文系统名都排除。
    static let trashedFolderNames: Set<String> = ["Recently Deleted", "最近删除"]

    private let writer: (NotesSaver.NoteContent) -> SaveResult
    private let loader: () throws -> [NotesFolder]

    init(writer: @escaping (NotesSaver.NoteContent) -> SaveResult = NotesSaver.save,
         loader: @escaping () throws -> [NotesFolder] = { try FolderCatalog.fetch() }) {
        self.writer = writer
        self.loader = loader
    }

    let kind = BackendKind.appleNotes
    var destinations: DestinationStore { Self.destinationStore }
    var authorizationSettingsURL: URL? { NotesAutomationPermission.settingsURL }

    var text: BackendText {
        BackendText(
            save: EditorLanguage.text("Save to Notes"),
            saving: EditorLanguage.text("Saving to Notes"),
            savingHint: EditorLanguage.text("Saving to Notes…"),
            saved: EditorLanguage.text("Saved to Apple Notes"),
            saveFailed: EditorLanguage.text("Unable to Save to Notes"),
            loadingDestinations: EditorLanguage.text("Loading Notes folders…"),
            authorizationTitle: EditorLanguage.text("Permission to Control Notes Required"),
            authorizationAdvice: EditorLanguage.text("\n\nAllow NotesMate to control Notes in System Settings, then try again."))
    }

    static func content(for document: EditorDocument, target: DestinationSelection = .init(destination: nil, revision: 0)) -> NotesSaver.NoteContent {
        let images = document.assetOrder.compactMap { document.assets[$0].flatMap { NSImage(data: $0.data) } }
        return NotesSaver.NoteContent(bodyHTML: HTMLExporter.export(document).bodyHTML, images: images, target: target)
    }

    func prepareSave(_ document: EditorDocument, destination: DestinationSelection) -> PreparedSave {
        let content = Self.content(for: document, target: destination)
        let writer = writer
        return PreparedSave(destination: destination) { writer(content) }
    }

    func fetchDestinations() throws -> [SaveDestination] {
        try loader().filter { !Self.trashedFolderNames.contains($0.name) }
    }

    func isAuthorizationError(_ error: Error) -> Bool {
        (error as? NotesSaver.ScriptError).map { NotesAutomationPermission.isAuthorizationError($0.number) } ?? false
    }
}
