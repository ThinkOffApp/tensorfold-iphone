import XCTest
@testable import VoiceCore

final class SpokenNumbersTests: XCTestCase {
    func testNumbersBecomeWords() {
        let cases = [
            "I have 3 cats.": "I have three cats.",
            "It is 21°C outside.": "It is twenty-one degrees Celsius outside.",
            "About 40% of people": "About forty percent of people",
            "It costs $5 today": "It costs five dollars today",
            "It costs $5 million.": "It costs five million dollars.",
            "About $3.5 billion and €1 million": "About three point five billion dollars and one million euros",
            "Some 8 million people": "Some eight million people",
            "It is $1 more": "It is one dollar more",
            "Pi is 3.14, roughly.": "Pi is three point one four, roughly.",
            "In 1969 we landed": "In nineteen sixty-nine we landed",
            "The year 2026.": "The year twenty twenty-six.",
            "Some 384,400 kilometers": "Some three hundred eighty-four thousand four hundred kilometers",
            "Qwen4 and B2 stay": "Qwen4 and B2 stay",
            "No numbers here": "No numbers here",
        ]
        for (text, said) in cases { XCTAssertEqual(SpokenNumbers.words(text), said) }
    }
}
