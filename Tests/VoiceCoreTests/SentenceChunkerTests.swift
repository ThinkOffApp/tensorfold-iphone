import XCTest
@testable import VoiceCore

final class SentenceChunkerTests: XCTestCase {
    /// Feeds the text in pieces of 1 to 4 characters, as a token stream would, and returns everything spoken.
    private func spoken(_ text: String) -> [String] {
        var chunker = SentenceChunker()
        var out: [String] = []
        var i = text.startIndex
        var k = 0
        while i < text.endIndex {
            let j = text.index(i, offsetBy: [3, 1, 4, 2][k % 4], limitedBy: text.endIndex) ?? text.endIndex
            out += chunker.push(String(text[i..<j]))
            i = j
            k += 1
        }
        if let rest = chunker.flush() { out.append(rest) }
        return out
    }

    func testFirstPieceEndsAfterSixWordsWithoutPunctuation() {
        XCTAssertEqual(spoken("The sky appears blue because of a thing called Rayleigh scattering. It is light."),
                       ["The sky appears blue because of", "a thing called Rayleigh scattering.", "It is light."])
    }

    func testAnEarlyCommaStillWins() {
        XCTAssertEqual(spoken("Well then my friend, the sky is blue. Yes."), ["Well then my friend,", "the sky is blue.", "Yes."])
    }

    func testAShortFirstSentenceIsNotCut() {
        XCTAssertEqual(spoken("Hello there. How are you today my good old friend of mine?"),
                       ["Hello there.", "How are you today my good old friend of mine?"])
    }

    func testOnlyTheFirstPieceIsCutByWords() {
        XCTAssertEqual(spoken("One two three four five six seven eight nine ten. Next sentence has many words in it too okay."),
                       ["One two three four five six", "seven eight nine ten.", "Next sentence has many words in it too okay."])
    }

    func testMarkdownIsStrippedFromAnEarlyPiece() {
        XCTAssertEqual(spoken("**Navigation and communication gear comes first** in every pack. Done."),
                       ["Navigation and communication gear comes first", "in every pack.", "Done."])
    }

    func testNumbersAreNotCountedAsWords() {
        XCTAssertEqual(spoken("It is 3.5 metres long and very heavy indeed. Ok."), ["It is 3.5 metres long and very", "heavy indeed.", "Ok."])
    }

    func testFewerThanSixWordsWaitForTheEnd() {
        XCTAssertEqual(spoken("Just five words right here"), ["Just five words right here"])
    }

    func testOtherLanguages() {
        XCTAssertEqual(spoken("Taivas näyttää siniseltä koska valo siroaa ilmakehässä voimakkaasti. Niin."),
                       ["Taivas näyttää siniseltä koska valo siroaa", "ilmakehässä voimakkaasti.", "Niin."])
    }

    func testResetArmsTheFirstPieceAgain() {
        var chunker = SentenceChunker()
        _ = chunker.push("a b c d e f g ")
        chunker.reset()
        XCTAssertEqual(chunker.push("One two three four five six seven "), ["One two three four five six"])
    }

    func testFencedCodeIsAnnouncedOnceAndNotRead() {
        XCTAssertEqual(spoken("Here is the game.\n```html\n<canvas id=\"c\"></canvas>\n<script>\nlet x = 0;\n</script>\n```\nTap to start."),
                       ["Here is the game.", SentenceChunker.codeNote, "Tap to start."])
    }

    func testUnfencedHtmlIsNotRead() {
        XCTAssertEqual(spoken("<!DOCTYPE html><html><head><style>body{margin:0;padding:0;overflow:hidden}</style>\n</head></html>\n"),
                       [SentenceChunker.codeNote])
    }

    func testCssAndScriptLinesAreNotRead() {
        XCTAssertEqual(spoken("Try this.\nbody { margin: 0; }\nconst c = document.getElementById('c');\nDone."),
                       ["Try this.", SentenceChunker.codeNote, "Done."])
    }

    func testOrdinaryProseIsUnchanged() {
        XCTAssertEqual(spoken("Helsinki is the capital. It has about 680,000 people; it is by the sea."),
                       ["Helsinki is the capital.", "It has about 680,000 people; it is by the sea."])
    }

    func testANewAnswerAnnouncesCodeAgain() {
        var c = SentenceChunker()
        _ = c.push("```js\nlet a = 1;\n```\n")
        _ = c.flush()
        XCTAssertEqual(c.push("```js\n"), [SentenceChunker.codeNote])
    }

    func testProseThatLooksABitLikeCodeIsRead() {
        XCTAssertEqual(spoken("It opens at ten; the last entry is at six."), ["It opens at ten;", "the last entry is at six."])
        XCTAssertEqual(spoken("I would pack a warm jacket, if you travel in winter (it gets cold)."),
                       ["I would pack a warm jacket,", "if you travel in winter (it gets cold)."])
        for prose in ["The museum is open on weekdays (Monday to Friday);", "for most people (about 80%) it works", "let me know (or call)",
                      "return it by Friday (before noon)", "while you wait (ten minutes)", "if (like me) you are late",
                      "It opens at ten [1];", "The [National Museum](https://x.fi) opens at ten;", "Der Eintritt ist für Schüler(innen) frei;",
                      "Bring your own ticket(s) along;", "He was late -- very late;", "breakfast: porridge and berries;", "aamiainen: puuroa ja marjoja;",
                      "let the dough rest for an hour;", "It costs $5 or $6 at the door;", "That is **really** quite cheap;"] {
            XCTAssertFalse(SentenceChunker.looksLikeCode(prose), prose)
        }
        for code in ["let x = 0;", "x++;", "draw();", "return x;", "color: red;", "if (x > 3) go", "for (let i = 0; i < n; i++)", "function draw(t)",
                     "const c = document", "while (true) {", "ctx.fillRect(0, 0, 10, 10);", "break;",
                     "color:red;", "margin:0 auto;", "font-family: Arial, Helvetica, sans-serif;", "\"use strict\";", "int count;", "using namespace std;",
                     "SELECT * FROM users;", "return fib(n - 1) + fib(n - 2)", "if n <= 1:", "for i in range(10):", "while i < len(items):",
                     "for (const x of items) show(x)", "if (ready) go()", "import React from \"react\";", "return f(n);"] {
            XCTAssertTrue(SentenceChunker.looksLikeCode(code), code)
        }
    }

    func testATagNamedInASentenceIsRead() {
        XCTAssertEqual(spoken("Use the `</p>` tag to close a paragraph. Put it at the end of the text."),
                       ["Use the p tag to close", "a paragraph.", "Put it at the end of the text."])
        for (text, said) in [("A `<br/>` breaks the line.", "A br breaks the line."), ("A `<br />` breaks the line.", "A br breaks the line."),
                             ("`</a>` ends the link.", "a ends the link."), ("Put it in `<ul>` and `</ul>`.", "Put it in ul and ul.")] {
            XCTAssertEqual(spoken(text), [said])
        }
        // Code stays code.
        XCTAssertEqual(spoken("`<p>Hi</p>`"), [SentenceChunker.codeNote])
        XCTAssertEqual(spoken("See ```<br/>``` here."), [SentenceChunker.codeNote])
    }

    /// An answer cut for repeating itself: what was handed over of the copies and is not said yet is taken back.
    func testDropTakesBackTheEnd() {
        var c = SentenceChunker()
        XCTAssertEqual(c.push("It leaves at ten. It leaves at ten. It leaves at t"), ["It leaves at ten.", "It leaves at ten."])
        c.drop("It leaves at ten. It leaves at t".unicodeScalars.count)
        XCTAssertNil(c.flush())
        XCTAssertEqual(c.push("Good. It leaves at ten and more"), ["Good."])
        c.drop(" and more".count)
        XCTAssertEqual(c.flush(), "It leaves at ten")
    }

    /// Signs that join the letter before them are read too, however the text comes in (Hindi, Thai, a skin tone).
    func testJoinedSignsAreHandedOver() {
        for text in ["नमस्ते दुनिया, आप कैसे हैं?", "น้ำดื่มอยู่ที่นี่ ครับ", "Great job 👍🏽 and thanks 👩‍💻!"] {
            let all = Array(text.unicodeScalars)
            for step in [1, 2, 3, 7] {
                var handed = HandedOver(), chunker = SentenceChunker(), said = [String](), written = String.UnicodeScalarView()
                for i in stride(from: 0, to: all.count, by: step) {
                    written.append(contentsOf: all[i..<min(all.count, i + step)])
                    if let more = handed.next(String(written)) { said += chunker.push(more) }
                }
                if let rest = chunker.flush() { said.append(rest) }
                XCTAssertEqual(Array(said.joined(separator: " ").unicodeScalars), all, "\(text) by \(step)")
            }
        }
    }

    /// After a cut, exactly what is gone is taken back, also where one letter is made of several signs.
    func testJoinedSignsAreTakenBack() {
        let line = "नमस्ते दुनिया, आप कैसे हैं? "
        var handed = HandedOver(), chunker = SentenceChunker()
        XCTAssertNil(handed.next(""))
        var said = chunker.push(handed.next(line + line + "नमस्ते")!)
        XCTAssertNil(handed.next(line + line))
        XCTAssertEqual(handed.gone(from: line + line), "नमस्ते".unicodeScalars.count)
        chunker.drop(handed.gone(from: line + line))
        if let rest = chunker.flush() { said.append(rest) }
        XCTAssertEqual(said.joined(separator: " "), (line + line).trimmingCharacters(in: .whitespaces))
    }

    /// "Count from 1 to 400" came as one piece of 998 spoken words, more than Caramel has room for (0.8 review, 27 Dec 2026).
    func testAVeryLongPieceIsCut() {
        let list = "Here are the numbers: " + (1...400).map(String.init).joined(separator: ", ") + "."
        for step in [1, 7, list.count] {
            var c = SentenceChunker(), said: [String] = [], rest = list[...]
            while !rest.isEmpty { said += c.push(String(rest.prefix(step))); rest = rest.dropFirst(step) }
            if let end = c.flush() { said.append(end) }
            XCTAssertLessThan(said.map(\.unicodeScalars.count).max()!, 260)
            XCTAssertEqual(said.joined(separator: " "), list)
        }
        let thai = String(repeating: "ภาษาไทยไม่มีช่องว่าง", count: 60)
        var c = SentenceChunker(), said = c.push(thai)
        if let end = c.flush() { said.append(end) }
        XCTAssertLessThan(said.map(\.unicodeScalars.count).max()!, 440)
        XCTAssertEqual(said.joined(), thai)
    }

    func testAnOrdinaryLongSentenceStaysWhole() {
        var c = SentenceChunker()
        let first = "Yes. ", long = "The app keeps the parts of the model that it needs most in memory, reads the rest from storage while it writes, and guesses the next word ahead, so that even a phone with little memory can answer. "
        XCTAssertEqual(c.push(first + long), ["Yes.", long.trimmingCharacters(in: .whitespaces)])
    }
}
