import AppKit
@testable import NotesMateEditor

extension NoteEditorModel {
    /// Routes the next save through an Apple Notes backend with an injected writer.
    func saveAsync(using writer: @escaping (NotesSaver.NoteContent) -> SaveResult,
                   completion: @escaping (SaveResult) -> Void) {
        backend = AppleNotesBackend(writer: writer)
        saveAsync(completion: completion)
    }

    @discardableResult
    func save(using writer: @escaping (NotesSaver.NoteContent) -> SaveResult) -> SaveResult? {
        backend = AppleNotesBackend(writer: writer)
        return save()
    }
}
