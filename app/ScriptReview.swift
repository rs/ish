import Foundation

struct ScriptError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

// Immutable across the asynchronous review. Nothing is loaded from a path,
// a URL, the clipboard or a mutable intent parameter after confirmation.
struct ScriptReview {
    let text: String
    let bytes: Data

    init(_ input: String) throws {
        guard input.utf8.count <= 4096 else {
            throw ScriptError("Scripts can contain up to 4,096 UTF-8 bytes.")
        }
        guard !input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ScriptError("Enter a shell script to run.")
        }
        for scalar in input.unicodeScalars where scalar != "\n" && scalar != "\t" {
            let category = scalar.properties.generalCategory
            guard !scalar.properties.isDefaultIgnorableCodePoint,
                  category != .control, category != .format,
                  category != .lineSeparator, category != .paragraphSeparator else {
                throw ScriptError("Remove hidden control characters and use Unix line endings.")
            }
        }
        text = input
        bytes = Data(input.utf8)
    }

    func run(confirm: (String) async throws -> Void,
             execute: (Data) async throws -> String) async throws -> String {
        try Task.checkCancellation()
        try await confirm(text)
        try Task.checkCancellation()
        return try await execute(bytes)
    }
}
