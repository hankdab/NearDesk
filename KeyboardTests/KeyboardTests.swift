#if targetEnvironment(simulator) && DEBUG
import XCTest
import UIKit
import NearDeskKit
@testable import NearDesk

final class KeyboardTests: XCTestCase {
    @MainActor private func exercise(_ body: (RemoteTextView, () -> [KeyboardInput]) -> Void) throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive })
        let window = try XCTUnwrap(scene.windows.first { $0.isKeyWindow })
        let editor = RemoteTextView(frame: CGRect(x: 0, y: 70, width: 240, height: 38), textContainer: nil)
        var typed: [KeyboardInput] = []
        editor.deliver = { typed.append($0) }
        window.addSubview(editor)
        defer { editor.discard(); editor.removeFromSuperview() }
        XCTAssertTrue(editor.becomeFirstResponder())
        body(editor, { typed })
    }

    @MainActor func testPinyinNeverSentBeforeCandidateIsCommitted() throws {
        try exercise { editor, result in
            editor.setMarkedText("ni", selectedRange: NSRange(location: 2, length: 0))
            editor.commitIfReady()
            XCTAssertNotNil(editor.markedTextRange)
            editor.setMarkedText("nihao", selectedRange: NSRange(location: 5, length: 0))
            editor.commitIfReady()
            XCTAssertTrue(result().isEmpty)
            editor.insertText("你好")
            editor.commitIfReady()
            editor.commitIfReady()
            XCTAssertEqual(result(), [.text("你好")])
            XCTAssertTrue(editor.text.isEmpty)
        }
    }

    @MainActor func testIMEDeletionDoesNotDeleteOnMacAndDismissalDropsComposition() throws {
        try exercise { editor, result in
            editor.setMarkedText("zhong", selectedRange: NSRange(location: 5, length: 0))
            editor.deleteBackward()
            editor.commitIfReady()
            XCTAssertTrue(result().isEmpty)
            editor.discard()
            editor.unmarkText()
            editor.commitIfReady()
            editor.deleteBackward()
            XCTAssertTrue(result().isEmpty)
        }
    }

    @MainActor func testCommittedInputEnterAndBackspace() throws {
        try exercise { editor, result in
            editor.insertText("Duo🙂")
            editor.commitIfReady()
            editor.deleteBackward()
            editor.insertText("\n")
            editor.insertText("确认")
            editor.commitIfReady()
            XCTAssertEqual(result(), [.text("Duo🙂"), .backspace, .enter, .text("确认")])
        }
    }

    @MainActor func testRapidOrderedInsertionAndDeletionWithoutRunLoopDelay() throws {
        try exercise { editor, result in
            for scalar in ["d", "u", "o", "7"] { editor.insertText(scalar) }
            editor.deleteBackward()
            editor.insertText("\n")
            XCTAssertEqual(result(), [.text("d"), .text("u"), .text("o"), .text("7"), .backspace, .enter])
        }
    }

    @MainActor func testRemoteDeleteWorksWithAnEmptyCompositionBuffer() throws {
        try exercise { editor, result in
            XCTAssertTrue(editor.text.isEmpty)
            XCTAssertTrue(editor.hasText)
            editor.deleteBackward()
            editor.insertText("字")
            editor.commitIfReady()
            XCTAssertTrue(editor.text.isEmpty)
            XCTAssertTrue(editor.hasText)
            editor.deleteBackward()
            editor.deleteBackward()
            XCTAssertEqual(result(), [.backspace, .text("字"), .backspace, .backspace])
            editor.discard()
            XCTAssertFalse(editor.hasText)
            editor.deleteBackward()
            XCTAssertEqual(result().count, 4)
        }
    }

    @MainActor func testUnmarkAndInvalidCommit() throws {
        try exercise { editor, result in
            editor.setMarkedText("测试", selectedRange: NSRange(location: 2, length: 0))
            editor.commitIfReady()
            XCTAssertTrue(result().isEmpty)
            editor.unmarkText()
            editor.commitIfReady()
            editor.insertText("two\nlines")
            editor.commitIfReady()
            XCTAssertEqual(result(), [.text("测试")])
        }
    }
}
#endif
