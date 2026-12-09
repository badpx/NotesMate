import AppKit

/// The user-chosen vault folder, persisted as a security-scoped bookmark.
enum ObsidianVault {
    static let bookmarkKey = "NotesMate.obsidian.vaultBookmark"
    static let lastNoteKey = "NotesMate.obsidian.lastNote"
    static var defaults: UserDefaults = .standard
    /// Serializes bookmark writes, so a background stale-bookmark refresh cannot race a vault switch.
    private static let bookmarkLock = NSLock()

    static func remember(_ url: URL) throws {
        let data = try url.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil)
        bookmarkLock.lock()
        defer { bookmarkLock.unlock() }
        defaults.set(data, forKey: bookmarkKey)
        defaults.removeObject(forKey: lastNoteKey)
    }

    /// Replaces a stale bookmark only if it is still the one that was resolved; otherwise the user
    /// chose another vault meanwhile and that choice wins. The vault is unchanged, so its last note is kept.
    static func refreshBookmark(_ original: Data, with url: URL) {
        guard let data = try? url.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil) else { return }
        bookmarkLock.lock()
        defer { bookmarkLock.unlock() }
        if defaults.data(forKey: bookmarkKey) == original { defaults.set(data, forKey: bookmarkKey) }
    }

    static func resolve() -> URL? {
        guard let data = defaults.data(forKey: bookmarkKey) else { return nil }
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: data, options: .withSecurityScope,
                                 relativeTo: nil, bookmarkDataIsStale: &stale) else { return nil }
        if stale, url.startAccessingSecurityScopedResource() {
            defer { url.stopAccessingSecurityScopedResource() }
            refreshBookmark(data, with: url)
        }
        return url
    }

    static var isConfigured: Bool { defaults.data(forKey: bookmarkKey) != nil }

    /// The configured vault and whether its folder is missing. This touches the file system,
    /// which can block on slow or network volumes, so call it off the main thread.
    static func checkConfiguredVault() -> (url: URL?, isMissing: Bool) {
        guard isConfigured else { return (nil, false) }
        guard let url = resolve() else { return (nil, true) }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        var isDirectory: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) && isDirectory.boolValue
        return (url, !exists)
    }

    /// The most recently saved note per vault, so a save that finishes after a vault switch
    /// cannot replace the new vault's note.
    static func lastNote(in vault: URL) -> URL? {
        let notes = defaults.dictionary(forKey: lastNoteKey) as? [String: String]
        return notes?[vault.standardizedFileURL.path].map { URL(fileURLWithPath: $0) }
    }

    static func recordLastNote(_ note: URL, in vault: URL) {
        var notes = defaults.dictionary(forKey: lastNoteKey) as? [String: String] ?? [:]
        notes[vault.standardizedFileURL.path] = note.path
        defaults.set(notes, forKey: lastNoteKey)
    }

    /// The last saved note if it still exists, else the vault, checked inside the bookmark's access scope.
    static func openTarget() -> URL? {
        let vault = resolve()
        let scoped = vault?.startAccessingSecurityScopedResource() ?? false
        defer { if scoped { vault?.stopAccessingSecurityScopedResource() } }
        guard let vault else { return nil }
        if let note = lastNote(in: vault), FileManager.default.fileExists(atPath: note.path) { return openURL(for: note) }
        return openURL(for: vault)
    }

    /// The path after following `..` and symlinks component by component, as the file system would.
    static func physicalPath(_ url: URL) -> String {
        var current = URL(fileURLWithPath: "/")
        for component in url.pathComponents.dropFirst() {
            switch component {
            case ".", "": continue
            case "..": current.deleteLastPathComponent()
            default:
                current.appendPathComponent(component)
                if FileManager.default.fileExists(atPath: current.path) { current = current.resolvingSymlinksInPath() }
            }
        }
        return current.path
    }

    static func isInside(_ url: URL, vault: URL) -> Bool {
        let root = physicalPath(vault), path = physicalPath(url)
        return path == root || path.hasPrefix(root.hasSuffix("/") ? root : root + "/")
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
    let destinations: DestinationStore

    init(vault: @escaping () -> URL? = ObsidianVault.resolve, now: @escaping () -> Date = Date.init,
         store: DestinationStore = ObsidianBackend.destinationStore) {
        self.vault = vault
        self.now = now
        self.destinations = store
    }

    static let destinationLimit = 500
    static let titleByteLimit = 200

    let kind = BackendKind.obsidian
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
        // An unreadable root must fail the scan; an empty list would clear the selected folder.
        func requireReadableRoot() throws {
            var isDirectory: ObjCBool = false
            guard fm.fileExists(atPath: vault.path, isDirectory: &isDirectory), isDirectory.boolValue else { throw VaultUnavailable() }
            _ = try fm.contentsOfDirectory(atPath: vault.path)
        }
        try requireReadableRoot()
        var rootError: Error?
        let root = vault.standardizedFileURL.path
        guard let enumerator = fm.enumerator(at: vault, includingPropertiesForKeys: [.isDirectoryKey],
                                             options: [.skipsHiddenFiles, .skipsPackageDescendants],
                                             errorHandler: { url, error in
                                                 if url.standardizedFileURL.path == root { rootError = error }
                                                 return true
                                             }) else { throw VaultUnavailable() }
        var result: [SaveDestination] = []
        for case let url as URL in enumerator {
            guard (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { continue }
            if enumerator.level >= 4 { enumerator.skipDescendants() }
            let relative = String(url.standardizedFileURL.path.dropFirst(root.count + 1))
            result.append(SaveDestination(id: relative, name: relative, group: vault.lastPathComponent))
            if result.count >= Self.destinationLimit { break }
        }
        if let rootError { throw rootError }
        try requireReadableRoot()
        // The list is capped, so keep a selection that still exists even when it was not enumerated.
        if let target = destinations.target, !result.contains(where: { $0.id == target.id }),
           Self.lookUpFolder(target.id, in: vault) != .missing {
            result.append(SaveDestination(id: target.id, name: target.id, group: vault.lastPathComponent))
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
        // The destination folder is relative to this vault; switching vaults must not redirect the save.
        let vault = vault()
        return PreparedSave(destination: destination) {
            Self.write(document: document, title: title, assets: assets, destination: destination.destination, vault: vault)
        }
    }

    static func title(for document: EditorDocument, date: Date) -> String {
        func text(_ paragraph: Paragraph) -> String {
            paragraph.runs.filter { $0.assetID == nil }.map(\.text).joined()
                .replacingOccurrences(of: "\u{FFFC}", with: "").trimmingCharacters(in: .whitespaces)
        }
        let source = document.paragraphs.first { $0.kind.isHeading && !text($0).isEmpty }
            ?? document.paragraphs.first { !$0.kind.isCode && !text($0).isEmpty }
        let forbidden = CharacterSet(charactersIn: "/\\:*?\"<>|#^[]\u{2028}").union(.newlines).union(.controlCharacters)
        var title = (source.map(text) ?? "").components(separatedBy: forbidden).joined(separator: " ")
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
        if title.count > 60 { title = String(title.prefix(60)) }
        // File names are limited to 255 UTF-8 bytes; leave room for " 12 345.png" style suffixes.
        while title.utf8.count > titleByteLimit { title.removeLast() }
        // Checked last, after every replacement and trim: a leading dot would make the note a hidden file.
        while let first = title.first, first == "." || first.isWhitespace { title.removeFirst() }
        title = title.trimmingCharacters(in: .whitespaces)
        if title.isEmpty {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "yyyy-MM-dd HHmmss"
            title = "NotesMate " + formatter.string(from: date)
        }
        return title
    }

    enum FolderLookup: Equatable {
        case found(URL)
        case missing
        /// The folder may exist but could not be checked, e.g. a parent lost its search permission.
        case inaccessible(String)
    }

    /// A directory inside the vault, after resolving `..` and symlinks. Only a folder that really
    /// does not exist is `.missing`; access errors are reported separately so callers keep the selection.
    static func lookUpFolder(_ relative: String, in vault: URL) -> FolderLookup {
        let candidate = vault.appendingPathComponent(relative, isDirectory: true)
        var info = stat()
        guard stat(candidate.path, &info) == 0 else {
            let code = errno
            if code == ENOENT || code == ENOTDIR { return .missing }
            let error = POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
            return .inaccessible(error.localizedDescription + "\n" + candidate.path)
        }
        guard info.st_mode & S_IFMT == S_IFDIR, ObsidianVault.isInside(candidate, vault: vault) else { return .missing }
        return .found(candidate)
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
        // `&` would start an HTML entity such as `&copy;` inside the link.
        allowed.remove(charactersIn: "()&")
        return parts.map { $0.addingPercentEncoding(withAllowedCharacters: allowed) ?? $0 }.joined(separator: "/")
    }

    /// Writes to a private temporary file first, so a failed write never leaves a partial file
    /// under the final name, then moves it into place without replacing an existing file.
    static func writeNew(_ data: Data, to file: URL) throws {
        let fm = FileManager.default
        let temporary = file.deletingLastPathComponent().appendingPathComponent(".notesmate-\(UUID().uuidString).tmp")
        do {
            try data.write(to: temporary, options: .withoutOverwriting)
            try fm.moveItem(at: temporary, to: file)
        } catch {
            try? fm.removeItem(at: temporary)
            throw error
        }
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
            switch lookUpFolder(destination.id, in: vault) {
            case .found(let candidate): folder = candidate
            case .missing: usedDefault = true
            // Saving to the root instead would clear the draft and the user's folder choice.
            case .inaccessible(let detail): return .failed(detail)
            }
        }
        var written: [URL] = []
        do {
            var attachmentFolder = ObsidianAttachmentLocation.read(vault: vault).directory(vault: vault, noteFolder: folder)
            // Images must stay in the vault even if the configured path uses `..` or an outward symlink.
            if !ObsidianVault.isInside(attachmentFolder, vault: vault) { attachmentFolder = vault }
            var links: [UUID: String] = [:]
            if !assets.isEmpty { try fm.createDirectory(at: attachmentFolder, withIntermediateDirectories: true) }
            for (i, asset) in assets.enumerated() {
                let file = uniqueURL(in: attachmentFolder, base: assets.count == 1 ? title : "\(title) \(i + 1)", ext: "png")
                try writeNew(asset.data, to: file)
                written.append(file)
                links[asset.id] = link(from: folder, to: file)
            }
            let markdown = MarkdownExporter.export(document) { id, _ in "![](\(links[id] ?? ""))" }
            let note = uniqueURL(in: folder, base: title, ext: "md")
            try writeNew(Data(markdown.utf8), to: note)
            written.append(note)
            DispatchQueue.main.async { ObsidianVault.recordLastNote(note, in: vault) }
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
