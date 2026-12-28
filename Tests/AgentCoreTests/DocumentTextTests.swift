import XCTest
@testable import AgentCore

final class DocumentTextTests: XCTestCase {
    private let words = "Hyvää päivää, käyttö on tärkeää. Größe 5 €"

    func testReadsOlderEncodings() {
        XCTAssertEqual(DocumentText.decode(words.data(using: .windowsCP1252)!, cut: false), words)
        XCTAssertEqual(DocumentText.decode(Data(words.utf8), cut: false), words)
        XCTAssertEqual(DocumentText.decode(Data([0xEF, 0xBB, 0xBF]) + Data(words.utf8), cut: false), words)
        XCTAssertEqual(DocumentText.decode(Data([0xFF, 0xFE]) + words.data(using: .utf16LittleEndian)!, cut: false), words)
        XCTAssertEqual(DocumentText.decode(Data([0xFE, 0xFF]) + words.data(using: .utf16BigEndian)!, cut: false), words)
        // 0x81 has no letter in Windows-1252: Latin-1 reads it.
        XCTAssertEqual(DocumentText.decode(Data([0x81, 0xE4]), cut: false).unicodeScalars.last, "ä")
        XCTAssertEqual(DocumentText.decode(Data(), cut: false), "")
    }

    func testACutCharacterIsNotAnotherEncoding() {
        let utf8 = Data("päivää €".utf8)
        for drop in 1...2 { XCTAssertEqual(DocumentText.decode(utf8.dropLast(drop), cut: true), "päivää ") }
        XCTAssertEqual(DocumentText.decode(Data([0xFF, 0xFE, 0x41, 0x00, 0x42]), cut: true), "A")
        // A single damaged byte in a UTF-8 file loses that letter only.
        XCTAssertEqual(DocumentText.decode(Data("käyttö ".utf8) + Data([0xE4]) + Data(" tärkeää".utf8), cut: false), "käyttö \u{FFFD} tärkeää")
    }

    /// Texts cut to a budget must stay under it in real tokens. Characters per token measured with the Qwen4 tokenizer:
    /// a table of dates, account numbers and amounts 1.03, Finnish 3.2.
    func testATableOfNumbersIsCutByItsDigits() {
        let row = "12.03.2026;FI21 1234 5600 0007 85;K-Market;-45,90\n"
        let table = String(repeating: row, count: 300)
        let fit = DocumentText.fit([table], separator: "\n\n", byPage: false, maxTokens: 3000)
        XCTAssertFalse(fit.all)
        XCTAssertLessThan(fit.text.count, 3700)
        XCTAssertGreaterThan(fit.text.count, 2500)
        XCTAssertLessThanOrEqual(ChatArchive.tokens(fit.text), 3000)
        let finnish = String(repeating: "Hallitus päätti tiistaina uudesta rahoituksesta. ", count: 400)
        let cut = DocumentText.fit([finnish], separator: "\n\n", byPage: false, maxTokens: 3000).text
        XCTAssertLessThanOrEqual(cut.count, 9000)
        XCTAssertGreaterThan(cut.count, 8800)
        XCTAssertTrue(finnish.hasPrefix(cut))
    }

    /// Real tokens of these sentences with the Qwen4 tokenizer. The estimate may be a little low (the turn is sent again
    /// with less) but not several times too high: Russian was cut to a third of what fits.
    func testOtherScriptsAreNotCountedByTheLetter() {
        for (text, real) in [
            ("Правительство во вторник приняло решение о новом финансировании, которое касается прежде всего медицинских услуг в небольших городах. ", 25),
            ("Влада је у уторак одлучила о новом финансирању, које се посебно односи на здравствене услуге малих градова. ", 36),
            ("دولت روز سه‌شنبه بودجه جدیدی را تصویب کرد که به ویژه به خدمات بهداشتی شهرهای کوچک مربوط می‌شود. ", 33),
            ("सरकारने मंगळवारी नवीन निधीचा निर्णय घेतला, जो विशेषतः लहान शहरांच्या आरोग्य सेवांशी संबंधित आहे. ", 45),
            ("政府は火曜日、特に小さな都市の医療サービスに関する新しい資金を決定しました。", 18),
            ("政府周二决定了一项新的资金安排，特别涉及小城市的医疗服务。", 14)] {
            let ratio = Double(ChatArchive.tokens(text)) / Double(real)
            XCTAssertGreaterThan(ratio, 0.8, text)
            XCTAssertLessThan(ratio, 1.6, text)
        }
        let russian = String(repeating: "Правительство во вторник приняло решение о новом финансировании небольших городов. ", count: 120)
        XCTAssertTrue(DocumentText.fit([russian], separator: "\n\n", byPage: false, maxTokens: 3100).all)
    }

    func testWholePagesFirst() {
        let page = String(repeating: "word ", count: 60)   // 300 characters, 100 tokens
        let fit = { DocumentText.fit([page, page, page], separator: "\n\n", byPage: true, maxTokens: $0) }
        XCTAssertEqual(fit(400).wholePages, 3); XCTAssertTrue(fit(400).all)
        XCTAssertEqual(fit(250).wholePages, 2); XCTAssertFalse(fit(250).all)
        XCTAssertEqual(fit(250).text, page + "\n\n" + page)
        XCTAssertEqual(fit(50).wholePages, 0)
        XCTAssertTrue(page.hasPrefix(fit(50).text)); XCTAssertGreaterThan(fit(50).text.count, 100)
        XCTAssertEqual(fit(0).text, "")
        // A first page without text (a scanned cover) does not hide the rest.
        XCTAssertTrue(DocumentText.fit(["", page], separator: "\n\n", byPage: true, maxTokens: 50).text.contains("word"))
    }

    func testRunsOfSpacesBecomeOne() {
        XCTAssertEqual(DocumentText.clean("Name     Age\t\tCity\nAda \u{00A0}\u{00A0} 36  \t\n\n\n\n  Turku\r\nend \u{0007}"),
                       "Name Age\t\tCity\nAda 36\n\nTurku\nend")
        XCTAssertEqual(DocumentText.clean("a \t  b\t\td\n\tx  y"), "a\tb\t\td\n\tx y")   // an empty cell stays a cell
        // A table lined up with spaces costs far less than before.
        let table = String(repeating: "Helsinki            658 864            Finland\n", count: 100)
        XCTAssertLessThan(ChatArchive.tokens(DocumentText.clean(table)), ChatArchive.tokens(table) * 2 / 3)
    }
}
