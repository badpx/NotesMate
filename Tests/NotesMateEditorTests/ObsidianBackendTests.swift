import AppKit
import XCTest
@testable import NotesMateEditor

final class MarkdownExporterTests: XCTestCase {
    func export(_ document: EditorDocument) -> String { MarkdownExporter.export(document) { _, i in "![](img\(i).png)" } }

    func testBlocksAndInlineMarks() {
        var bold = InlineStyle(); bold.marks = [.bold]
        var code = InlineStyle(); code.marks = [.code]
        var mixed = InlineStyle(); mixed.marks = [.italic, .strike, .underline]
        let doc = EditorDocument(paragraphs: [
            Paragraph(kind: .heading(1), runs: [InlineRun(text: "Title")]),
            Paragraph(runs: [InlineRun(text: "a "), InlineRun(text: "bold ", style: bold), InlineRun(text: "x*y", style: code)]),
            Paragraph(runs: [InlineRun(text: "styled", style: mixed)]),
            Paragraph(kind: .list(.unordered, 1), runs: [InlineRun(text: "one")]),
            Paragraph(kind: .list(.ordered, 2), runs: [InlineRun(text: "two")]),
            Paragraph(kind: .codeLine, runs: [InlineRun(text: "let *x* = 1")]),
        ])
        XCTAssertEqual(export(doc), """
        # Title

        a **bold** `x*y`\\
        *<u>~~styled~~</u>*

        - one
            1. two

        ```
        let *x* = 1
        ```

        """)
    }

    func testImagesInsideCodeBlockCloseTheFence() {
        let id = UUID()
        let doc = EditorDocument(paragraphs: [
            Paragraph(kind: .codeLine, runs: [InlineRun(text: "a")]),
            Paragraph(kind: .codeLine, runs: [InlineRun(text: "b"), InlineRun(text: "\u{FFFC}", assetID: id), InlineRun(text: "c")]),
            Paragraph(kind: .codeLine, runs: [InlineRun(text: "d")]),
        ], assets: [id: ImageAsset(data: Data(), width: 1, height: 1)])
        XCTAssertEqual(export(doc), "```\na\nb\n```\n\n![](img0.png)\n\n```\nc\nd\n```\n")
    }

    func testPreservesUnicodeWhitespace() {
        var bold = InlineStyle(); bold.marks = [.bold]
        XCTAssertEqual(export(.plain("\u{3000}\u{3000}中文")), "\u{3000}\u{3000}中文\n")
        let doc = EditorDocument(paragraphs: [Paragraph(runs: [InlineRun(text: "a\u{00A0}", style: bold), InlineRun(text: "b")])])
        XCTAssertEqual(export(doc), "**a**&nbsp;b\n")
    }

    func testEscapesHashAndCaretAnywhere() {
        let doc = EditorDocument(paragraphs: [
            Paragraph(kind: .heading(1), runs: [InlineRun(text: "Ticket #")]),
            Paragraph(runs: [InlineRun(text: "Use ^literal #tag")]),
        ])
        XCTAssertEqual(export(doc), "# Ticket \\#\n\nUse \\^literal \\#tag\n")
    }

    func testChildIndentReachesWideParentMarker() {
        let doc = EditorDocument(paragraphs: (1...100).map { Paragraph(kind: .list(.ordered, 1), runs: [InlineRun(text: "item \($0)")]) }
            + [Paragraph(kind: .list(.unordered, 2), runs: [InlineRun(text: "child")]),
               Paragraph(kind: .list(.unordered, 3), runs: [InlineRun(text: "grandchild")])])
        let lines = export(doc).split(separator: "\n")
        XCTAssertEqual(lines.suffix(3), ["100. item 100", "     - child", "         - grandchild"])
    }

    func testAdjacentRunsDoNotEmitTouchingDelimiters() {
        func style(_ marks: InlineMarks, size: Int) -> InlineStyle { InlineStyle(marks: marks, font: FontIntent(size: size, monospaced: false)) }
        let doc = EditorDocument(paragraphs: [
            Paragraph(runs: [InlineRun(text: "a", style: style([.bold], size: 12)), InlineRun(text: "b", style: style([.bold], size: 20))]),
            Paragraph(runs: [InlineRun(text: "a", style: style([.code], size: 12)), InlineRun(text: "b", style: style([.code], size: 20))]),
            Paragraph(runs: [InlineRun(text: "a", style: style([.bold], size: 12)), InlineRun(text: "b", style: style([.bold, .italic], size: 12))]),
        ])
        XCTAssertEqual(export(doc), "**ab**\\\n`ab`\\\n**a**<strong>*b*</strong>\n")
    }

    func testSpacesAcrossStyleBoundariesAreKept() {
        var bold = InlineStyle(); bold.marks = [.bold]
        var italic = InlineStyle(); italic.marks = [.italic]
        let doc = EditorDocument(paragraphs: [
            Paragraph(runs: [InlineRun(text: "a ", style: bold), InlineRun(text: " b", style: italic)]),
            Paragraph(runs: [InlineRun(text: "a ", style: bold), InlineRun(text: " "), InlineRun(text: " b", style: italic)]),
        ])
        XCTAssertEqual(export(doc), "**a** &nbsp;*b*\\\n**a** &nbsp;&nbsp;*b*\n")
    }

    func testBodyParagraphsKeepHardBreaks() {
        let doc = EditorDocument(paragraphs: ["one", "two", "", "three"].map { Paragraph(runs: [InlineRun(text: $0)]) })
        XCTAssertEqual(export(doc), "one\\\ntwo\n\nthree\n")
    }

    func testListItemsEscapeBlockMarkers() {
        let doc = EditorDocument(paragraphs: [
            Paragraph(kind: .list(.unordered, 1), runs: [InlineRun(text: "# literal")]),
            Paragraph(kind: .list(.unordered, 1), runs: [InlineRun(text: "- literal")]),
        ])
        XCTAssertEqual(export(doc), "- \\# literal\n- \\- literal\n")
    }

    func testEmphasisBetweenWordsAndPunctuationUsesHTML() {
        var bold = InlineStyle(); bold.marks = [.bold]
        var italic = InlineStyle(); italic.marks = [.italic]
        let doc = EditorDocument(paragraphs: [
            Paragraph(runs: [InlineRun(text: "文本"), InlineRun(text: "（重点）", style: bold), InlineRun(text: "继续")]),
            Paragraph(runs: [InlineRun(text: "（重点）", style: bold), InlineRun(text: "a"), InlineRun(text: "b", style: italic), InlineRun(text: "c")]),
        ])
        XCTAssertEqual(export(doc), "文本<strong>（重点）</strong>继续\\\n<strong>（重点）</strong>a*b*c\n")
    }

    func testEscapesMarkdownSyntaxAndLineStarts() {
        XCTAssertEqual(export(.plain("# not heading\n1. not list\n[[link]] *a*")),
                       "\\# not heading\\\n1\\. not list\\\n\\[\\[link\\]\\] \\*a\\*\n")
    }

    func testImagesAndCodeFenceGrowth() {
        let id = UUID()
        let doc = EditorDocument(paragraphs: [
            Paragraph(runs: [InlineRun(text: "\u{FFFC}", assetID: id)]),
            Paragraph(kind: .codeLine, runs: [InlineRun(text: "```")]),
        ], assets: [id: ImageAsset(data: Data(), width: 1, height: 1)])
        XCTAssertEqual(export(doc), "![](img0.png)\n\n````\n```\n````\n")
    }
}

final class ObsidianBackendTests: XCTestCase {
    var vault: URL!

    override func setUpWithError() throws {
        vault = FileManager.default.temporaryDirectory.appendingPathComponent("vault-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: vault.appendingPathComponent("Inbox/Sub"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: vault.appendingPathComponent(".obsidian"), withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: vault) }

    lazy var store: DestinationStore = {
        let name = "NotesMate.obsidianTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        addTeardownBlock { defaults.removePersistentDomain(forName: name) }
        return DestinationStore(keys: .init(id: "id", name: "name", group: "group", selectorAvailable: "available"), defaults: defaults)
    }()

    func backend(_ vault: URL?) -> ObsidianBackend {
        ObsidianBackend(vault: { vault }, now: { Date(timeIntervalSince1970: 0) }, store: store)
    }

    func outsideDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("outside-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    func pngCount(in directory: URL) -> Int {
        ((try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []).filter { $0.hasSuffix(".png") }.count
    }

    func testCheckConfiguredVaultReportsMissingFolder() throws {
        let name = "NotesMate.vault.tests.\(UUID().uuidString)"
        let saved = ObsidianVault.defaults
        ObsidianVault.defaults = UserDefaults(suiteName: name)!
        defer {
            ObsidianVault.defaults.removePersistentDomain(forName: name)
            ObsidianVault.defaults = saved
        }
        XCTAssertNil(ObsidianVault.checkConfiguredVault().url)
        XCTAssertFalse(ObsidianVault.checkConfiguredVault().isMissing)
        let folder = try outsideDirectory()
        try ObsidianVault.remember(folder)
        let present = ObsidianVault.checkConfiguredVault()
        XCTAssertEqual(present.url?.standardizedFileURL.path, folder.standardizedFileURL.path)
        XCTAssertFalse(present.isMissing)
        try FileManager.default.removeItem(at: folder)
        XCTAssertTrue(ObsidianVault.checkConfiguredVault().isMissing)
    }

||||||| f1563bf
    func testInaccessibleSelectedFolderFailsInsteadOfFallingBack() throws {
        let inbox = vault.appendingPathComponent("Inbox")
        try FileManager.default.createDirectory(at: inbox.appendingPathComponent("Private"), withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: inbox.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: inbox.path) }
        let target = SaveDestination(id: "Inbox/Private", name: "Inbox/Private", group: "")
        store.target = target
        let result = try backend(vault).prepareSave(.plain("secret"), destination: .init(destination: target, revision: 0)).commit()
        guard case .failed = result else { return XCTFail("Expected failure, got \(result)") }
        XCTAssertFalse(FileManager.default.fileExists(atPath: vault.appendingPathComponent("secret.md").path))
        XCTAssertEqual(ObsidianBackend.lookUpFolder("Inbox/Private", in: vault).isInaccessible, true)
        XCTAssertEqual(ObsidianBackend.lookUpFolder("Gone", in: vault), .missing)
    }

    func testTitleNeverStartsWithADot() {
        for text in ["./.env", ". .env", " ..hidden", "/.x"] {
            let title = ObsidianBackend.title(for: .plain(text), date: Date(timeIntervalSince1970: 0))
            XCTAssertFalse(title.hasPrefix("."), "\(text) -> \(title)")
            XCTAssertFalse(title.isEmpty)
        }
        XCTAssertEqual(ObsidianBackend.title(for: .plain("./.env"), date: Date()), "env")
    }

    func testStaleBookmarkRefreshDoesNotOverrideNewVault() throws {
        let name = "NotesMate.vaultRefresh.\(UUID().uuidString)"
        let previous = ObsidianVault.defaults
        ObsidianVault.defaults = UserDefaults(suiteName: name)!
        defer { ObsidianVault.defaults.removePersistentDomain(forName: name); ObsidianVault.defaults = previous }
        let other = try outsideDirectory()
        try ObsidianVault.remember(vault)
        let original = try XCTUnwrap(ObsidianVault.defaults.data(forKey: ObsidianVault.bookmarkKey))
        try ObsidianVault.remember(other)
        ObsidianVault.refreshBookmark(original, with: vault)
        XCTAssertEqual(ObsidianVault.resolve()?.standardizedFileURL.path, other.standardizedFileURL.path)
        ObsidianVault.recordLastNote(other.appendingPathComponent("n.md"), in: other)
        let current = try XCTUnwrap(ObsidianVault.defaults.data(forKey: ObsidianVault.bookmarkKey))
        ObsidianVault.refreshBookmark(current, with: other)
        XCTAssertNotNil(ObsidianVault.lastNote(in: other), "Refreshing the same vault keeps its last note")
    }

    func testSaveUsesTheVaultCapturedWhenPrepared() throws {
        let other = try outsideDirectory()
        var current: URL? = vault
        let backend = ObsidianBackend(vault: { current }, store: store)
        let plan = try backend.prepareSave(.plain("captured"), destination: .init(destination: nil, revision: 0))
        current = other
        XCTAssertEqual(plan.commit(), .success)
        XCTAssertTrue(FileManager.default.fileExists(atPath: vault.appendingPathComponent("captured.md").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: other.appendingPathComponent("captured.md").path))
    }

    func testSelectedFolderBeyondEnumerationIsKept() throws {
        let deep = "Inbox/Sub/a/b/c/d"
        try FileManager.default.createDirectory(at: vault.appendingPathComponent(deep), withIntermediateDirectories: true)
        store.target = SaveDestination(id: deep, name: deep, group: "")
        XCTAssertTrue(try backend(vault).fetchDestinations().contains { $0.id == deep })
    }

    func testAttachmentPathCannotEscapeVault() throws {
        let outside = try outsideDirectory()
        try FileManager.default.createSymbolicLink(at: vault.appendingPathComponent("Linked"), withDestinationURL: outside)
        for setting in ["../\(outside.lastPathComponent)", "Linked", "Linked/../../\(outside.lastPathComponent)"] {
            try Data("{\"attachmentFolderPath\":\"\(setting)\"}".utf8).write(to: vault.appendingPathComponent(".obsidian/app.json"))
            XCTAssertEqual(try backend(vault).prepareSave(pngDocument(title: "Esc"), destination: .init(destination: nil, revision: 0)).commit(), .success)
        }
        XCTAssertEqual(pngCount(in: outside), 0)
        XCTAssertEqual(pngCount(in: vault), 3)
    }

    func testDestinationSymlinkOutsideVaultFallsBackToRoot() throws {
        let outside = try outsideDirectory()
        try FileManager.default.createSymbolicLink(at: vault.appendingPathComponent("Out"), withDestinationURL: outside)
        let destination = DestinationSelection(destination: SaveDestination(id: "Out", name: "", group: ""), revision: 0)
        XCTAssertEqual(try backend(vault).prepareSave(.plain("x"), destination: destination).commit(), .successUsingDefaultFolder)
        XCTAssertTrue(FileManager.default.fileExists(atPath: vault.appendingPathComponent("x.md").path))
    }

    func testTitleIgnoresImages() {
        let id = UUID()
        let image = Paragraph(runs: [InlineRun(text: "\u{FFFC}", assetID: id)])
        let asset = [id: ImageAsset(data: Data(), width: 1, height: 1)]
        XCTAssertEqual(ObsidianBackend.title(for: EditorDocument(paragraphs: [image, Paragraph(runs: [InlineRun(text: "Real")])], assets: asset), date: Date()), "Real")
        XCTAssertTrue(ObsidianBackend.title(for: EditorDocument(paragraphs: [image], assets: asset), date: Date()).hasPrefix("NotesMate "))
    }

    func testFailedWriteLeavesNoPartialFiles() throws {
        let plan = try backend(vault).prepareSave(pngDocument(title: "Big"), destination: .init(destination: nil, revision: 0))
        var limit = rlimit()
        getrlimit(RLIMIT_FSIZE, &limit)
        let previousSignal = signal(SIGXFSZ, SIG_IGN)
        var small = limit; small.rlim_cur = 16
        setrlimit(RLIMIT_FSIZE, &small)
        let result = plan.commit()
        setrlimit(RLIMIT_FSIZE, &limit)
        signal(SIGXFSZ, previousSignal)
        guard case .failed = result else { return XCTFail("expected failure, got \(result)") }
        let left = try FileManager.default.contentsOfDirectory(atPath: vault.path).filter { $0 != ".obsidian" && $0 != "Inbox" }
        XCTAssertEqual(left, [])
    }

    func testWriteNewNeverReplacesExistingFile() throws {
        let file = vault.appendingPathComponent("keep.md")
        try Data("original".utf8).write(to: file)
        XCTAssertThrowsError(try ObsidianBackend.writeNew(Data("new".utf8), to: file))
        XCTAssertEqual(try String(contentsOf: file), "original")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: vault.path).filter { $0.hasSuffix(".tmp") }, [])
    }

    func testScanOfVanishedVaultFails() throws {
        let gone = try outsideDirectory()
        try FileManager.default.removeItem(at: gone)
        XCTAssertThrowsError(try backend(gone).fetchDestinations())
    }

    func testLastNoteIsRecordedPerVault() throws {
        let name = "NotesMate.obsidianLast.\(UUID().uuidString)"
        let previous = ObsidianVault.defaults
        ObsidianVault.defaults = UserDefaults(suiteName: name)!
        defer { ObsidianVault.defaults.removePersistentDomain(forName: name); ObsidianVault.defaults = previous }
        let other = try outsideDirectory()
        XCTAssertEqual(try backend(vault).prepareSave(.plain("old"), destination: .init(destination: nil, revision: 0)).commit(), .success)
        ObsidianVault.recordLastNote(other.appendingPathComponent("new.md"), in: other)
        let drained = expectation(description: "main")
        DispatchQueue.main.async { drained.fulfill() }
        wait(for: [drained], timeout: 5)
        XCTAssertEqual(ObsidianVault.lastNote(in: other)?.lastPathComponent, "new.md")
        XCTAssertEqual(ObsidianVault.lastNote(in: vault)?.lastPathComponent, "old.md")
    }

    func testLongEmojiTitleFitsFileNameLimit() throws {
        let family = String(repeating: "👨‍👩‍👧‍👦", count: 40)
        XCTAssertEqual(try backend(vault).prepareSave(pngDocument(title: family), destination: .init(destination: nil, revision: 0)).commit(), .success)
        let names = try FileManager.default.contentsOfDirectory(atPath: vault.path).filter { $0.hasPrefix("👨") }
        XCTAssertEqual(names.count, 2)
        XCTAssertTrue(names.allSatisfy { $0.utf8.count <= 255 })
    }

    func testAmpersandInAttachmentLinkIsEncoded() throws {
        XCTAssertEqual(try backend(vault).prepareSave(pngDocument(title: "A&copy;"), destination: .init(destination: nil, revision: 0)).commit(), .success)
        XCTAssertEqual(try String(contentsOf: vault.appendingPathComponent("A&copy;.md")), "# A&amp;copy;\n\n![](A%26copy;.png)\n")
    }

    func testRefreshRequestsStayUniqueAcrossStates() {
        var old = DestinationRefreshState(store: store)
        let stale = old.begin()
        var replacement = DestinationRefreshState(store: store)
        let fresh = replacement.begin()
        XCTAssertFalse(replacement.isCurrent(stale))
        XCTAssertTrue(replacement.isCurrent(fresh))
    }

    func pngDocument(title: String) -> EditorDocument {
        let image = NSImage(size: NSSize(width: 2, height: 2))
        image.lockFocus(); NSColor.red.setFill(); NSRect(x: 0, y: 0, width: 2, height: 2).fill(); image.unlockFocus()
        let id = UUID()
        return EditorDocument(paragraphs: [
            Paragraph(kind: .heading(1), runs: [InlineRun(text: title)]),
            Paragraph(runs: [InlineRun(text: "\u{FFFC}", assetID: id)]),
        ], assets: [id: ImageAsset(data: NotesSaver.pngData(for: image)!, width: 2, height: 2)])
    }

    func testListsVisibleSubfoldersOnly() throws {
        XCTAssertEqual(try backend(vault).fetchDestinations().map(\.id), ["Inbox", "Inbox/Sub"])
    }

    func testWritesNoteAndAttachmentIntoConfiguredFolder() throws {
        try Data(#"{"attachmentFolderPath":"./assets"}"#.utf8).write(to: vault.appendingPathComponent(".obsidian/app.json"))
        let destination = DestinationSelection(destination: SaveDestination(id: "Inbox", name: "Inbox", group: ""), revision: 0)
        let plan = try backend(vault).prepareSave(pngDocument(title: "Trip: Plan"), destination: destination)
        XCTAssertEqual(plan.commit(), .success)
        let note = vault.appendingPathComponent("Inbox/Trip Plan.md")
        XCTAssertEqual(try String(contentsOf: note), "# Trip: Plan\n\n![](assets/Trip%20Plan.png)\n")
        XCTAssertTrue(FileManager.default.fileExists(atPath: vault.appendingPathComponent("Inbox/assets/Trip Plan.png").path))
        // Never overwrites: a second save gets a numbered name.
        XCTAssertEqual(try backend(vault).prepareSave(pngDocument(title: "Trip: Plan"), destination: destination).commit(), .success)
        XCTAssertTrue(FileManager.default.fileExists(atPath: vault.appendingPathComponent("Inbox/Trip Plan 2.md").path))
    }

    func testVaultRootAttachmentsLinkUpward() throws {
        let destination = DestinationSelection(destination: SaveDestination(id: "Inbox/Sub", name: "", group: ""), revision: 0)
        XCTAssertEqual(try backend(vault).prepareSave(pngDocument(title: "Deep"), destination: destination).commit(), .success)
        XCTAssertEqual(try String(contentsOf: vault.appendingPathComponent("Inbox/Sub/Deep.md")), "# Deep\n\n![](../../Deep.png)\n")
    }

    func testMissingFolderFallsBackToVaultRoot() throws {
        let destination = DestinationSelection(destination: SaveDestination(id: "Gone", name: "", group: ""), revision: 0)
        XCTAssertEqual(try backend(vault).prepareSave(.plain("hello"), destination: destination).commit(), .successUsingDefaultFolder)
        XCTAssertTrue(FileManager.default.fileExists(atPath: vault.appendingPathComponent("hello.md").path))
    }

    func testMissingVaultIsAuthorizationFailure() throws {
        let result = try backend(nil).prepareSave(.plain("x"), destination: .init(destination: nil, revision: 0)).commit()
        XCTAssertTrue(result.needsAuthorization)
        XCTAssertTrue(backend(nil).isAuthorizationError(ObsidianBackend.VaultUnavailable()))
    }

    func testTitleSanitizingAndFallback() {
        XCTAssertEqual(ObsidianBackend.title(for: .plain("  a/b:c?  \nmore"), date: Date()), "a b c")
        XCTAssertEqual(ObsidianBackend.title(for: .plain("..hidden"), date: Date()), "hidden")
        XCTAssertTrue(ObsidianBackend.title(for: .plain("   "), date: Date()).hasPrefix("NotesMate "))
    }

    func testAttachmentSettingParsing() {
        XCTAssertEqual(ObsidianAttachmentLocation(setting: nil), .vaultRoot)
        XCTAssertEqual(ObsidianAttachmentLocation(setting: "./"), .noteFolder)
        XCTAssertEqual(ObsidianAttachmentLocation(setting: "./img"), .subfolderOfNote("img"))
        XCTAssertEqual(ObsidianAttachmentLocation(setting: "Files/"), .vaultFolder("Files"))
    }

    func testOpenURLEncodesPath() {
        XCTAssertEqual(ObsidianVault.openURL(for: URL(fileURLWithPath: "/a b/c.md"))?.absoluteString, "obsidian://open?path=/a%20b/c.md")
    }
}

private extension ObsidianBackend.FolderLookup {
    var isInaccessible: Bool { if case .inaccessible = self { return true } else { return false } }
}
