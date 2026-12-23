import Foundation

@main
struct ScriptReviewTests {
    static func check(_ condition: Bool, _ message: String) {
        guard condition else { fatalError(message) }
    }

    static func rejects(_ text: String) throws -> Bool {
        do {
            _ = try ScriptReview(text)
            return false
        } catch {
            return true
        }
    }

    static func main() async throws {
        let source = "printf 'café\\n'\n"
        let review = try ScriptReview(source)
        check(review.text == source, "review text changed")
        check(review.bytes == Data(source.utf8), "UTF-8 bytes changed")

        var confirmations = 0
        var executed: Data?
        let output = try await review.run { preview in
            confirmations += 1
            check(preview == source, "confirmation did not receive reviewed text")
        } execute: { bytes in
            executed = bytes
            return "ok"
        }
        check(output == "ok", "output was not returned")
        check(confirmations == 1, "confirmation was not requested once")
        check(executed == Data(source.utf8), "executed bytes differ from reviewed source")

        var didExecuteAfterCancel = false
        do {
            _ = try await review.run { _ in
                confirmations += 1
                throw ScriptError("cancelled")
            } execute: { _ in
                didExecuteAfterCancel = true
                return "unexpected"
            }
            fatalError("cancelled review unexpectedly succeeded")
        } catch let error as ScriptError {
            check(error.errorDescription == "cancelled", "cancel reason changed")
        }
        check(confirmations == 2, "cancel path skipped confirmation")
        check(!didExecuteAfterCancel, "script ran after cancellation")

        _ = try await review.run { _ in confirmations += 1 } execute: { _ in "again" }
        check(confirmations == 3, "repeat run skipped confirmation")

        _ = try ScriptReview(String(repeating: "x", count: 4096))
        check(try rejects(String(repeating: "x", count: 4097)), "4097-byte script was accepted")
        check(try rejects(" \n\t "), "blank script was accepted")
        check(try rejects("echo ok\u{0000}"), "NUL was accepted")
        check(try rejects("echo ok\u{200B}"), "zero-width character was accepted")
        check(try rejects("echo ok\u{202E}"), "bidirectional format character was accepted")
        check(try rejects("echo ok\r\n"), "CRLF line ending was accepted")
        _ = try ScriptReview("printf 'ok\\n'\t\necho done")

        print("ScriptReview tests passed")
    }
}
