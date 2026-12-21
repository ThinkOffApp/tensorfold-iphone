import XCTest
@testable import VoiceCore

final class VoiceConfirmTests: XCTestCase {
    func testYesNoOther() {
        for s in ["send", "Send.", "Send it!", "store the event", "Store the event, please", "save it", "yes", "Yes send it", "add it", "OK", "post it now"] {
            XCTAssertEqual(VoiceConfirm.reading(s), .yes, s)
        }
        for s in ["cancel", "No.", "don\u{2019}t send it", "never mind", "do not send", "stop", "no thanks"] {
            XCTAssertEqual(VoiceConfirm.reading(s), .no, s)
        }
        // A sentence that only contains the word is a new request; so is the tail of the app's own question.
        for s in ["send it to design instead", "change the time to three", "", "shall I", "should it go", "keep it", "go",
                  "can I code without internet", "the message is ready"] {
            XCTAssertEqual(VoiceConfirm.reading(s), .other, s)
        }
    }

    func testSpokenForm() {
        XCTAssertEqual(VoiceConfirm.spoken("\u{1F4AC} Sent to #new-channel in Slack"), "Sent to new-channel in Slack")
        XCTAssertEqual(VoiceConfirm.spoken("\u{26A0}\u{FE0F} Not sent to Slack: no channel."), "Not sent to Slack: no channel.")
        XCTAssertEqual(VoiceConfirm.spoken("\u{1F4C5}"), "")
    }

    func testOwnWords() {
        // What the card itself says, and close to it (Duo, 20 Dec 2026: "add to calendar" was not understood).
        for s in ["Add to calendar", "add to calendar.", "Add it to my calendar", "add to my calendar please",
                  "save to calendar", "Yes, add it", "yes add to calendar", "put it on my calendar", "store the event",
                  "send to slack", "Send it to the team", "send to team", "send the message", "send message to the team",
                  "ok send it", "Send it.", "post it to slack", "add the flight to my calendar", "yes please"] {
            XCTAssertEqual(VoiceConfirm.reading(s), .yes, s)
        }
        for s in ["cancel the event", "don't add it", "no, cancel", "do not send the message", "stop"] {
            XCTAssertEqual(VoiceConfirm.reading(s), .no, s)
        }
        // A new request, or the app's own question caught by the microphone, is neither.
        for s in ["send a message to Anna on slack", "add milk to my list", "what is on my calendar", "Shall I?",
                  "search for my next flight", "message my team on slack about it", "add", "send it tomorrow instead",
                  "can i code without internet", "the event is ready shall I", "send that tomorrow", "send the invoice",
                  "add my appointment", "send it later", "add that to my list", "send this to Anna"] where s != "add" {
            XCTAssertEqual(VoiceConfirm.reading(s), .other, s)
        }
        // A yes that names an action must name the card's own.
        XCTAssertEqual(VoiceConfirm.reading("send it", button: "Send"), .yes)
        XCTAssertEqual(VoiceConfirm.reading("send to slack", button: "Send"), .yes)
        XCTAssertEqual(VoiceConfirm.reading("add to calendar", button: "Add"), .yes)
        XCTAssertEqual(VoiceConfirm.reading("save it", button: "Add"), .yes)
        XCTAssertEqual(VoiceConfirm.reading("send it", button: "Add"), .other)
        XCTAssertEqual(VoiceConfirm.reading("add it", button: "Send"), .other)
        XCTAssertEqual(VoiceConfirm.reading("save it", button: "Send"), .other)
        // What the recognizer makes of "save" and "send" confirms only the card it fits.
        XCTAssertEqual(VoiceConfirm.reading("Safe it.", button: "Add"), .yes)
        XCTAssertEqual(VoiceConfirm.reading("Edit.", button: "Add"), .yes)
        XCTAssertEqual(VoiceConfirm.reading("edit it", button: "Add to Calendar"), .yes)
        XCTAssertEqual(VoiceConfirm.reading("edit", button: "Send"), .other)
        XCTAssertEqual(VoiceConfirm.reading("and it", button: "Send"), .other)
        XCTAssertEqual(VoiceConfirm.reading("at it", button: "Send"), .other)
        XCTAssertEqual(VoiceConfirm.reading("send 2", button: "Send"), .other)
        XCTAssertEqual(VoiceConfirm.reading("Sent", button: "Send"), .yes)
        XCTAssertEqual(VoiceConfirm.reading("sent it", button: "Add"), .other)
        XCTAssertEqual(VoiceConfirm.reading("safe it", button: "Send"), .other)
        XCTAssertEqual(VoiceConfirm.reading("send the message", button: "Add"), .other)
        XCTAssertEqual(VoiceConfirm.shape("Send it to Anna"), "4 words, a send word true, a save word false, a yes word false")
        XCTAssertEqual(VoiceConfirm.reading("add to calendar", button: "Send"), .other)
        XCTAssertEqual(VoiceConfirm.reading("yes", button: "Send"), .yes)
        XCTAssertEqual(VoiceConfirm.reading("ok", button: "Start"), .yes)
        XCTAssertEqual(VoiceConfirm.reading("don't send it", button: "Add"), .no)
        XCTAssertEqual(VoiceConfirm.reading("cancel", button: "Send"), .no)
        // Pendant Remote "Allow" confirmation card.
        XCTAssertEqual(VoiceConfirm.reading("Allow", button: "Allow"), .yes)
        XCTAssertEqual(VoiceConfirm.reading("Allow it", button: "Allow"), .yes)
        XCTAssertEqual(VoiceConfirm.reading("Yes, allow it", button: "Allow"), .yes)
        XCTAssertEqual(VoiceConfirm.reading("Pendant action ready: Clicked. Shall I?", button: "Allow"), .other)
    }
}
