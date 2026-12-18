import XCTest
@testable import VoiceCore

final class VoiceMoodTests: XCTestCase {
    func testGuess() {
        XCTAssertEqual(VoiceMood.guess("Paris is the capital of France.", current: .normal), .normal)
        XCTAssertEqual(VoiceMood.guess("It has two million people.", current: .happy), .happy)
        XCTAssertEqual(VoiceMood.guess("Sure, happy to help!", current: .normal), .happy)
        XCTAssertEqual(VoiceMood.guess("Wow, that is fast.", current: .normal), .excited)
        XCTAssertEqual(VoiceMood.guess("Unfortunately, many people died!", current: .happy), .serious)
        XCTAssertEqual(VoiceMood.guess("The award was given later.", current: .normal), .normal)
        XCTAssertEqual(VoiceMood.guess("Hmm, let me see.", current: .normal), .thinking)
        XCTAssertEqual(VoiceMood.named("Cheerful"), .happy)
        XCTAssertNil(VoiceMood.named("purple"))
    }
}
