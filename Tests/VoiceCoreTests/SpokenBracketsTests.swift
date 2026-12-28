import XCTest
@testable import VoiceCore

final class SpokenBracketsTests: XCTestCase {
    func testBrackets() {
        for (text, said) in [
            ("a sharp knife (be careful) to cut", "a sharp knife, be careful, to cut"),
            ("(This is a rough estimate.) The trip", "This is a rough estimate. The trip"),
            ("apples or pears) to the bowl", "apples or pears, to the bowl"),
            ("add the fruit (apples", "add the fruit, apples"),
            ("Bring your key(s) and card.", "Bring your keys and card."),
            ("It costs twenty (twenty) euros.", "It costs twenty euros."),
            ("Call me (or write).", "Call me, or write."),
            ("Is it open (today)?", "Is it open, today?"),
            ("Two (a), three (b), four.", "Two, a, three, b, four."),
            ("No brackets, 1,000 of them.", "No brackets, 1,000 of them."),
            ("About 1,000 (one in ten) left", "About 1,000, one in ten, left"),
            ("()", ""),
            ("The World Health Organization (WHO) was founded.", "The World Health Organization was founded."),
            ("Two central processing units (CPUs) here", "Two central processing units here"),
            ("Ask the office (EU) first", "Ask the office, EU, first"),
            ("You can add butter (or olive oil) to the pan (if you like).", "You can add butter, or olive oil, to the pan, if you like."),
            ("Fruit (e.g", "Fruit, e.g"),
        ] { XCTAssertEqual(SpokenBrackets.words(text), said) }
    }

    func testNothingLeftForTheVoiceToTakeAsAStyle() {
        for text in ["(happy) hello", "((nested) one) two", ")(", "a ( b ) c ( d"] {
            let said = SpokenBrackets.words(text)
            XCTAssertFalse(said.contains("(") || said.contains(")"), said)
        }
    }
}
