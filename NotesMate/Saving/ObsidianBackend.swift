import AppKit

/// The user-chosen vault folder, persisted as a security-scoped bookmark.
enum ObsidianVault {
    static let bookmarkKey = "NotesMate.obsidian.vaultBookmark"
    static let lastNoteKey = "NotesMate.obsidian.lastNote"
    static var defaults: UserDefaults = .standard

    static func remember(_ url: URL) throws {
        let data = try url.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil)
        defaults.set(data, forKey: bookmarkKey)
        defaults.removeObject(forKey: lastNoteKey)
    }

    static func resolve() -> URL? {
        guard let data = defaults.data(forKey: bookmarkKey) else { return nil }
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: data, options: .withSecurityScope,
                                 relativeTo: nil, bookmarkDataIsStale: &stale) else { return nil }
        if stale, url.startAccessingSecurityScopedResource() {
            defer { url.stopAccessingSecurityScopedResource() }
            try? remember(url)
        }
        return url
    }

    static var isConfigured: Bool { defaults.data(forKey: bookmarkKey) != nil }

    /// The most recently saved note, for opening it in Obsidian.
    static var lastNote: URL? {
        get { defaults.string(forKey: lastNoteKey).map { URL(fileURLWithPath: $0) } }
        set { defaults.set(newValue?.path, forKey: lastNoteKey) }
    }

    static func openURL(for target: URL) -> URL? {
        var components = URLComponents()
        components.scheme = "obsidian"
        components.host = "open"
        components.queryItems = [URLQueryItem(name: "path", value: target.path)]
        return components.url
    }
}

/// Where Obsidian puts new attachments, from `.obsidian/app.json` `attachmentFolderPath`.
enum ObsidianAttachmentLocation: Equatable {
    case vaultRoot
    case noteFolder
    case subfolderOfNote(String)
    case vaultFolder(String)

    init(setting: String?) {
        let value = (setting ?? "/").trimmingCharacters(in: .whitespaces)
        if value.isEmpty || value == "/" { self = .vaultRoot }
        else if value == "." || value == "./" { self = .noteFolder }
        else if value.hasPrefix("./") { self = .subfolderOfNote(String(value.dropFirst(2))) }
        else { self = .vaultFolder(value.trimmingCharacters(in: CharacterSet(charactersIn: "/"))) }
    }

    static func read(vault: URL) -> Self {
        let file = vault.appendingPathComponent(".obsidian/app.json")
        guard let data = try? Data(contentsOf: file),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return .vaultRoot }
        return Self(setting: json["attachmentFolderPath"] as? String)
    }

    func directory(vault: URL, noteFolder: URL) -> URL {
        switch self {
        case .vaultRoot: return vault
        case .noteFolder: return noteFolder
        case .subfolderOfNote(let path): return noteFolder.appendingPathComponent(path, isDirectory: true)
        case .vaultFolder(let path): return vault.appendingPathComponent(path, isDirectory: true)
        }
    }
}

final class ObsidianBackend: NoteBackend {
    static let destinationStore = DestinationStore(keys: .init(
        id: "NotesMate.obsidian.folder.id",
        name: "NotesMate.obsidian.folder.name",
        group: "NotesMate.obsidian.folder.vault",
        selectorAvailable: "NotesMate.obsidian.folderSelector.available"))

    struct VaultUnavailable: LocalizedError {
        var errorDescription: String? { EditorLanguage.text("Choose your Obsidian vault folder first.") }
    }

    private let vault: () -> URL?
    private let now: () -> Date

    init(vault: @escaping () -> URL? = ObsidianVault.resolve, now: @escaping () -> Date = Date.init) {
        self.vault = vault
        self.now = now
    }

    let kind = BackendKind.obsidian
    var destinations: DestinationStore { Self.destinationStore }
    var authorizationSettingsURL: URL? { nil }

    var text: BackendText {
        BackendText(
            save: EditorLanguage.text("Save to Obsidian"),
            saving: EditorLanguage.text("Saving to Obsidian"),
            savingHint: EditorLanguage.text("Saving to Obsidian…"),
            saved: EditorLanguage.text("Saved to Obsidian"),
            saveFailed: EditorLanguage.text("Unable to Save to Obsidian"),
            loadingDestinations: EditorLanguage.text("Loading Obsidian folders…"),
            authorizationTitle: EditorLanguage.text("Obsidian Vault Access Required"),
            authorizationAdvice: EditorLanguage.text("\n\nChoose your Obsidian vault again from the NotesMate menu bar menu, then try again."))
    }

    func isAuthorizationError(_ error: Error) -> Bool { error is VaultUnavailable }

    func fetchDestinations() throws -> [SaveDestination] {
        guard let vault = vault() else { throw VaultUnavailable() }
        let scoped = vault.startAccessingSecurityScopedResource()
        defer { if scoped { vault.stopAccessingSecurityScopedResource() } }
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(at: vault, includingPropertiesForKeys: [.isDirectoryKey],
                                             options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { throw VaultUnavailable() }
        let root = vault.standardizedFileURL.path
        var result: [SaveDestination] = []
        for case let url as URL in enumerator {
            guard (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { continue }
            if enumerator.level >= 4 { enumerator.skipDescendants() }
            let relative = String(url.standardizedFileURL.path.dropFirst(root.count + 1))
            result.append(SaveDestination(id: relative, name: relative, group: vault.lastPathComponent))
            if result.count >= 500 { break }
        }
        return result.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    struct Asset { let id: UUID; let data: Data }

    func prepareSave(_ document: EditorDocument, destination: DestinationSelection) throws -> PreparedSave {
        var assets: [Asset] = []
        for id in document.assetOrder where !assets.contains(where: { $0.id == id }) {
            guard let asset = document.assets[id] else { throw NotesSaver.ScriptError(number: 0, message: EditorLanguage.text("Image data is missing. The note was not saved.")) }
            let data = asset.type == "public.png" ? asset.data : NSImage(data: asset.data).flatMap(NotesSaver.pngData)
            guard let data else { throw NotesSaver.ScriptError(number: 0, message: EditorLanguage.text("Unable to encode the image attachment.")) }
            assets.append(Asset(id: id, data: data))
        }
        let title = Self.title(for: document, date: now())
        let vault = vault
        return PreparedSave(destination: destination) {
            Self.write(document: document, title: title, assets: assets, destination: destination.destination, vault: vault())
        }
    }

    static func title(for document: EditorDocument, date: Date) -> String {
        let source = document.paragraphs.first { $0.kind.isHeading && !$0.text.trimmingCharacters(in: .whitespaces).isEmpty }
            ?? document.paragraphs.first { !$0.kind.isCode && !$0.text.trimmingCharacters(in: .whitespaces).isEmpty }
        let forbidden = CharacterSet(charactersIn: "/\\:*?\"<>|#^[]\u{2028}").union(.newlines).union(.controlCharacters)
        var title = (source?.text ?? "").components(separatedBy: forbidden).joined(separator: " ")
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
        while title.hasPrefix(".") { title.removeFirst() }
        if title.count > 60 { title = String(title.prefix(60)).trimmingCharacters(in: .whitespaces) }
        if title.isEmpty {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "yyyy-MM-dd HHmmss"
            title = "NotesMate " + formatter.string(from: date)
        }
        return title
    }

    static func uniqueURL(in directory: URL, base: String, ext: String) -> URL {
        let fm = FileManager.default
        var candidate = directory.appendingPathComponent("\(base).\(ext)")
        var n = 2
        while fm.fileExists(atPath: candidate.path) {
            candidate = directory.appendingPathComponent("\(base) \(n).\(ext)")
            n += 1
        }
        return candidate
    }

    /// Relative link from the note's folder, percent-encoded for Markdown.
    static func link(from folder: URL, to file: URL) -> String {
        let from = folder.standardizedFileURL.pathComponents
        let to = file.standardizedFileURL.pathComponents
        var common = 0
        while common < min(from.count, to.count - 1), from[common] == to[common] { common += 1 }
        let parts = Array(repeating: "..", count: from.count - common) + to[common...]
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "()")
        return parts.map { $0.addingPercentEncoding(withAllowedCharacters: allowed) ?? $0 }.joined(separator: "/")
    }

    static func write(document: EditorDocument, title: String, assets: [Asset],
                      destination: SaveDestination?, vault: URL?) -> SaveResult {
        guard let vault else { return .unauthorized(VaultUnavailable().localizedDescription) }
        let scoped = vault.startAccessingSecurityScopedResource()
        defer { if scoped { vault.stopAccessingSecurityScopedResource() } }
        let fm = FileManager.default
        var isDirectory: ObjCBool = false
        guard fm.fileExists(atPath: vault.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            return .unauthorized(VaultUnavailable().localizedDescription + "\n" + vault.path)
        }
        var folder = vault
        var usedDefault = false
        if let destination {
            let candidate = vault.appendingPathComponent(destination.id, isDirectory: true)
            if fm.fileExists(atPath: candidate.path, isDirectory: &isDirectory), isDirectory.boolValue,
               candidate.standardizedFileURL.path.hasPrefix(vault.standardizedFileURL.path + "/") {
                folder = candidate
            } else { usedDefault = true }
        }
        var written: [URL] = []
        do {
            let attachmentFolder = ObsidianAttachmentLocation.read(vault: vault).directory(vault: vault, noteFolder: folder)
            var links: [UUID: String] = [:]
            if !assets.isEmpty { try fm.createDirectory(at: attachmentFolder, withIntermediateDirectories: true) }
            for (i, asset) in assets.enumerated() {
                let file = uniqueURL(in: attachmentFolder, base: assets.count == 1 ? title : "\(title) \(i + 1)", ext: "png")
                try asset.data.write(to: file, options: .withoutOverwriting)
                written.append(file)
                links[asset.id] = link(from: folder, to: file)
            }
            let markdown = MarkdownExporter.export(document) { id, _ in "![](\(links[id] ?? ""))" }
            let note = uniqueURL(in: folder, base: title, ext: "md")
            try Data(markdown.utf8).write(to: note, options: .withoutOverwriting)
            written.append(note)
            DispatchQueue.main.async { ObsidianVault.lastNote = note }
            return usedDefault ? .successUsingDefaultFolder : .success
        } catch {
            var detail = error.localizedDescription
            for file in written.reversed() where (try? fm.removeItem(at: file)) == nil {
                detail += EditorLanguage.format("\nCould not remove the incomplete file: {0}", file.path)
            }
            return .failed(detail)
        }
    }
}
