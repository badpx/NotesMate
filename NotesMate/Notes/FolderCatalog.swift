import Foundation

typealias NotesFolder = SaveDestination

/// Enumerates Notes folders through AppleScript.
enum FolderCatalog {
    static func fetch(execute: (String) throws -> String = NotesSaver.runScript) throws -> [NotesFolder] {
        parse(try execute(catalogScript))
    }

    /// Tab/newline are not allowed in Notes account and folder names, so a delimited
    /// plain-text result is lossless and avoids parsing AppleScript list literals.
    static let catalogScript = """
        with timeout of 30 seconds
            tell application "Notes"
                set output to ""
                repeat with acc in accounts
                    repeat with f in folders of acc
                        set output to output & (name of acc) & tab & (id of f) & tab & (name of f) & linefeed
                    end repeat
                end repeat
                return output
            end tell
        end timeout
        """

    static func parse(_ output: String) -> [NotesFolder] {
        output.split(separator: "\n", omittingEmptySubsequences: true).compactMap { line in
            let fields = line.split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false)
            guard fields.count == 3, !fields[1].isEmpty else { return nil }
            return NotesFolder(id: String(fields[1]), name: String(fields[2]), group: String(fields[0]))
        }
    }

}
