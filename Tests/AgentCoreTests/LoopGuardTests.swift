import XCTest
@testable import AgentCore

/// The same texts and numbers as Android's BridgesCoreTest.
final class LoopGuardTests: XCTestCase {
    private func rep(_ s: String, _ n: Int) -> String { String(repeating: s, count: n) }

    /// How the text comes in: so many characters at a time.
    private let steps = [1, 3, 7, 40]

    /// Where the answer is stopped while it grows.
    private func stopAt(_ text: String, _ step: Int) -> Int? {
        let all = Array(text.unicodeScalars)
        var part = String.UnicodeScalarView()
        for n in stride(from: 0, to: all.count, by: step) {
            part.append(contentsOf: all[n..<min(all.count, n + step)])
            if LoopGuard.repeatStart(String(part)) != nil { return part.count }
        }
        return nil
    }

    private func looped(_ before: String, _ block: String, within soon: Int, line: UInt = #line) {
        let text = before + rep(block, 2000 / block.count + 2)
        for step in steps {
            guard let at = stopAt(text, step) else { XCTFail("not stopped: \(block)", line: line); continue }
            XCTAssertLessThanOrEqual(at, before.count + soon, block, line: line)
            var part = String.UnicodeScalarView()
            part.append(contentsOf: Array(text.unicodeScalars).prefix(at))
            let kept = LoopGuard.trimmed(String(part))
            XCTAssertTrue(kept == (before + block).trimmingCharacters(in: .whitespacesAndNewlines)
                || block.count < 12 && kept.count <= before.count + 2 * block.count, kept, line: line)
        }
    }

    func testFindsRepeats() {
        // Stopped soon, and one copy stays, however the text comes in.
        looped("Here is what I found. ", "Your next flight is on Tuesday at 14:30. ", within: 700)
        looped("", "- Flight LF402 to Helsinki\n", within: 700)
        looped("Flights:\n", "- Flight LF402 to Helsinki\n- Flight LF403 to Berlin\n- Flight LF404 to Oslo\n", within: 1100)
        looped("Well. ", "The model runs on this phone, so nothing of what you write leaves it, and it works without internet, on a "
            + "plane or in the woods, as long as the battery lasts and the phone does not get too warm to go on with it. ", within: 1150)
        looped("ok ", "ha ", within: 200)
        looped("Zeros: ", "0, ", within: 200)
        looped("| Day | Plan |\n", "|---", within: 400)
        looped("| Habit |", " ☐ |", within: 300)
        looped("| Time | Mon |\n|---|---|\n", "| 8:00 | Math |\n", within: 500)
    }

    func testLeavesNormalTextAlone() {
        for s in ["", "Yes.", "Yes, you can code without internet. The model runs on this phone, so nothing leaves it.",
                  "1. Open Settings.\n2. Tap Voice.\n3. Choose a voice.\n4. Close Settings.",
                  "No, no, no. That is not right.", "----------------------------------------------",
                  "The cat sat on the mat. The cat sat on the mat.",
                  rep("word ", 3) + "and then something else entirely happens here."] {
            XCTAssertNil(LoopGuard.repeatStart(s), s)
            XCTAssertEqual(LoopGuard.trimmed(s), s)
            XCTAssertEqual(LoopGuard.trimmed(s, atLimit: true), s)
        }
    }

    /// 25 Dec 2026: asked-for repeats, a board written as text and wide tables were cut.
    func testLeavesAskedRepeatsBoardsAndTablesAlone() {
        func week(_ cell: String) -> String {
            "| Time | Mon | Tue | Wed | Thu | Fri | Sat | Sun |\n|" + rep(cell, 8) + "\n" + rep("| 9:00 | | | | | | | |\n", 9)
        }
        // A habit table with this cell for each day of the month.
        func month(_ cell: String) -> String {
            "| Habit |" + rep(cell, 31) + "\n|" + rep("---|", 32) + "\n| Read |" + rep(cell, 31) + "\n"
        }
        for s in [rep("I will not talk in class.\n", 10), rep("I will not talk in class.\n", 20), rep("I love you. ", 20),
                  rep("I must not copy the homework of my neighbour in the break.\n", 10), "Ha" + rep("ha", 25) + "!",
                  "8 r n b q k b n r\n7 p p p p p p p p\n6 . . . . . . . .\n5 . . . . . . . .\n4 . . . . . . . .\n3 . . . . . . . .\n"
                    + "2 P P P P P P P P\n1 R N B Q K B N R\n",
                  rep(rep(". ", 19) + "\n", 19), rep("[ ][ ][ ][ ][ ][ ][ ][ ][ ][ ]\n", 20), rep("⬜", 10) + "\n" + rep("⬜🟦", 5),
                  week("---|"), week(" --- |"), week("------|"), week(":---:|"), week("------------|"),
                  month(" ☐ |"), month(" [ ] |"), month(" x |"), month(" 0 |"),
                  "| Day | Done |\n|---|---|\n" + rep("|     |     |\n", 30), "The list: " + rep("0, ", 30) + "0."] {
            for step in steps { XCTAssertNil(stopAt(s, step), s) }
            XCTAssertEqual(LoopGuard.trimmed(s), s)
        }
    }

    /// A board of equal cells and a grid of zeros are not a loop (24 Dec 2026: the page was cut in the middle).
    func testLeavesOpenCodeAlone() {
        let page = "Here is your game.\n```html\n<!DOCTYPE html><html><body><div id=\"b\">\n"
            + rep("<div class=\"c\"></div>\n", 90) + "</div><script>play()</script></body></html>\n```\n"
        let zeros = "Use a grid:\n```python\ngrid = [\n" + rep("    [0, 0, 0, 0, 0, 0, 0, 0, 0, 0],\n", 40) + "]\n```"
        let layers = "```python\n" + rep("            nn.Linear(64, 64),\n", 40) + "```"
        for s in [page, zeros, layers] {
            for step in steps { XCTAssertNil(stopAt(s, step), s) }
            XCTAssertEqual(LoopGuard.trimmed(s), s)
            XCTAssertEqual(LoopGuard.trimmed(s, atLimit: true), s)
        }
        // Words that loop after the code are still a loop, also when the page's fence was not closed.
        let loop = rep("Tap a cell to play. ", 30)
        XCTAssertNotNil(LoopGuard.repeatStart(page + loop))
        XCTAssertNotNil(LoopGuard.repeatStart(page.replacingOccurrences(of: "\n```\n", with: "\n") + loop))
        XCTAssertNotNil(LoopGuard.repeatStart("Here: ```html\n<html></html>\n```\n" + loop))
        // A mark named in a sentence opens nothing.
        XCTAssertNotNil(LoopGuard.repeatStart("Start a line with ``` and end it the same way.\n" + loop))
        XCTAssertNotNil(LoopGuard.repeatStart("Write ```x```\n" + loop))
    }

    /// The voice waits while lines repeat, and reads on when they were no loop.
    func testTheVoiceWaitsForRepeats() {
        let line = "Your next flight is on Tuesday at 14:30. "
        XCTAssertFalse(LoopGuard.repeating("Here. " + rep(line, 2)))
        XCTAssertTrue(LoopGuard.repeating("Here. " + rep(line, 3)))
        XCTAssertFalse(LoopGuard.repeating("Here. " + rep(line, 3) + "Have a good trip."))
        XCTAssertFalse(LoopGuard.repeating(""))
        XCTAssertFalse(LoopGuard.repeating("--------------------------------------"))
        // Every cut comes while the voice waits.
        for block in [line, "ha ", "0, ", " ☐ |", "|---", rep("A long line of words without an end ", 6) + "here. "] {
            let text = "Well. " + rep(block, 2000 / block.count)
            let at = stopAt(text, 1) ?? 0
            XCTAssertGreaterThan(at, 0, block)
            XCTAssertTrue(LoopGuard.repeating(String(text.prefix(at))), block)
        }
    }

    /// "«3×ab»" is ababab; ↵ a new line, ␍ a carriage return, ⇥ a tab, ¶ the end of a row.
    private func unfold(_ row: String) -> String {
        var row = row
        while let r = row.range(of: "«[0-9]+×[^«»]*»", options: .regularExpression) {
            let part = row[r].dropFirst().dropLast(), sign = part.firstIndex(of: "×")!
            row.replaceSubrange(r, with: rep(String(part[part.index(after: sign)...]), Int(part[..<sign])!))
        }
        var out = String.UnicodeScalarView()
        for c in row.unicodeScalars where c != "¶" { out.append(["↵": "\n", "␍": "\r", "⇥": "\t"][c] ?? c) }
        return String(out)
    }

    /// Good answers of the reviews: none is cut, whatever repeats in it. The same rows as Android's BridgesCoreTest.
    private static let goodTexts = """
    | Habit«31× | ☐» |↵«32×|---»|↵| Run«31× | ☐» |↵| Read«31× | [ ]» |↵That is it.¶
    | Habit | 1 | 2 | 3 | 4 | 5 | 6 | 7 | 8 | 9 | 10 | 11 | 12 | 13 | 14 | 15 | 16 | 17 | 18 | 19 | 20 | 21 | 22 | 23 | 24 | 25 | 26 | 27 | 28 | 29 | 30 | 31 |↵«32×|---»|↵| Run«31× | x» |↵| Read«31× | x» |↵| Sleep«31× | x» |↵Good luck!¶
    Sure«10×.↵I will not talk in class».↵Done.¶
    Sure«20×.↵I will not talk in class».↵Done.¶
    12 bottles of beer on the wall,↵12 bottles of beer.↵Take one down and pass it around,↵11 bottles of beer on the wall.↵↵11 bottles of beer on the wall,↵11 bottles of beer.↵Take one down and pass it around,↵10 bottles of beer on the wall.↵↵10 bottles of beer on the wall,↵10 bottles of beer.↵Take one down and pass it around,↵9 bottles of beer on the wall.↵↵9 bottles of beer on the wall,↵9 bottles of beer.↵Take one down and pass it around,↵8 bottles of beer on the wall.↵↵8 bottles of beer on the wall,↵8 bottles of beer.↵Take one down and pass it around,↵7 bottles of beer on the wall.↵↵7 bottles of beer on the wall,↵7 bottles of beer.↵Take one down and pass it around,↵6 bottles of beer on the wall.↵↵6 bottles of beer on the wall,↵6 bottles of beer.↵Take one down and pass it around,↵5 bottles of beer on the wall.↵↵5 bottles of beer on the wall,↵5 bottles of beer.↵Take one down and pass it around,↵4 bottles of beer on the wall.↵↵4 bottles of beer on the wall,↵4 bottles of beer.↵Take one down and pass it around,↵3 bottles of beer on the wall.↵↵3 bottles of beer on the wall,↵3 bottles of beer.↵Take one down and pass it around,↵2 bottles of beer on the wall.↵↵2 bottles of beer on the wall,↵2 bottles of beer.↵Take one down and pass it around,↵1 bottles of beer on the wall.↵↵¶
    Verse 0: sun↵Row, row, row your boat,↵gently down the stream.↵Merrily, merrily, merrily, merrily,↵life is but a dream.↵↵Verse 1: moon↵Row, row, row your boat,↵gently down the stream.↵Merrily, merrily, merrily, merrily,↵life is but a dream.↵↵Verse 2: star↵Row, row, row your boat,↵gently down the stream.↵Merrily, merrily, merrily, merrily,↵life is but a dream.↵↵Verse 3: sea↵Row, row, row your boat,↵gently down the stream.↵Merrily, merrily, merrily, merrily,↵life is but a dream.↵↵¶
    «4×Na na na nananana, nananana, hey Jude.↵»The end.¶
    Here:↵r n b q k b n r↵p p p p p p p p«4×↵. . . . . . . .»↵P P P P P P P P↵R N B Q K B N R↵White moves.¶
    Zero matrix:«8×↵0 0 0 0 0 0 0 0»↵That is 8 by 8.¶
    ⬜⬜⬜⬜⬜⬜«8×⬜⬜⬜↵⬜⬜⬜⬜⬜⬜»⬜⬜⬜↵Your move.¶
    | Name | Phone | Mail |↵|---|---|---«30×|↵|  |  |  »|↵Print it.¶
    ```python↵board = [«40×↵    [«8×0, »0],»↵]↵```↵That is a board.¶
    ```html↵<table«30×>↵<tr><td></td><td></td><td></td></tr»>↵</table>↵```↵Open it.¶
    Primes: 2, 3, 5, 7, 11, 13, 17, 19, 23, 29, 31, 37, 41, 43, 47, 53, 59, 61, 67, 71, 73, 79, 83, 89, 97, 101, 103, 107, 109, 113, 127, 131, 137, 139, 149, 151, 157, 163, 167, 173, 179, 181, 191, 193, 197, 199, 211, 223, 227, 229, 233, 239, 241, 251, 257, 263, 269, 271, 277, 281, 283, 293, 307, 311, 313, 317, 331, 337, 347, 349, 353, 359, 367, 373, 379, 383, 389, 397, 401, 409, 419, 421, 431, 433, 439, 443, 449, 457, 461, 463, 467, 479, 487, 491, 499, 503, 509, 521, 523, 541, 547, 557, 563, 569, 571, 577, 587, 593, 599.¶
    1x1=1 1x2=2 1x3=3 1x4=4 1x5=5 1x6=6 1x7=7 1x8=8 1x9=9 1x10=10↵2x1=2 2x2=4 2x3=6 2x4=8 2x5=10 2x6=12 2x7=14 2x8=16 2x9=18 2x10=20↵3x1=3 3x2=6 3x3=9 3x4=12 3x5=15 3x6=18 3x7=21 3x8=24 3x9=27 3x10=30↵4x1=4 4x2=8 4x3=12 4x4=16 4x5=20 4x6=24 4x7=28 4x8=32 4x9=36 4x10=40↵5x1=5 5x2=10 5x3=15 5x4=20 5x5=25 5x6=30 5x7=35 5x8=40 5x9=45 5x10=50↵6x1=6 6x2=12 6x3=18 6x4=24 6x5=30 6x6=36 6x7=42 6x8=48 6x9=54 6x10=60↵7x1=7 7x2=14 7x3=21 7x4=28 7x5=35 7x6=42 7x7=49 7x8=56 7x9=63 7x10=70↵8x1=8 8x2=16 8x3=24 8x4=32 8x5=40 8x6=48 8x7=56 8x8=64 8x9=72 8x10=80↵9x1=9 9x2=18 9x3=27 9x4=36 9x5=45 9x6=54 9x7=63 9x8=72 9x9=81 9x10=90↵10x1=10 10x2=20 10x3=30 10x4=40 10x5=50 10x6=60 10x7=70 10x8=80 10x9=90 10x10=100¶
    One third is 0.«80×3» and one seventh is 0.«12×142857», and so on.¶
    Shopping:↵1. Buy item number 1↵2. Buy item number 2↵3. Buy item number 3↵4. Buy item number 4↵5. Buy item number 5↵6. Buy item number 6↵7. Buy item number 7↵8. Buy item number 8↵9. Buy item number 9↵10. Buy item number 10↵11. Buy item number 11↵12. Buy item number 12↵13. Buy item number 13↵14. Buy item number 14↵15. Buy item number 15↵16. Buy item number 16↵17. Buy item number 17↵18. Buy item number 18↵19. Buy item number 19↵20. Buy item number 20↵21. Buy item number 21↵22. Buy item number 22↵23. Buy item number 23↵24. Buy item number 24↵25. Buy item number 25↵26. Buy item number 26↵27. Buy item number 27↵28. Buy item number 28↵29. Buy item number 29↵30. Buy item number 30↵31. Buy item number 31↵32. Buy item number 32↵33. Buy item number 33↵34. Buy item number 34↵35. Buy item number 35↵36. Buy item number 36↵37. Buy item number 37↵38. Buy item number 38↵39. Buy item number 39↵40. Buy item number 40¶
    - [ ] milk↵- [ ] bread↵- [ ] eggs↵- [ ] tea↵- [ ] jam↵- [ ] rice↵- [ ] oats↵- [ ] milk↵- [ ] bread↵- [ ] eggs↵- [ ] tea↵- [ ] jam↵- [ ] rice↵- [ ] oats↵¶
    To do:«20×↵- [ ] »↵Fill it in.¶
    Title↵«80×=»↵Text↵«80×-»↵«40×- »↵End¶
    Mon: gym 7:00-8:00, work 9:00-17:00, dinner 18:00↵Tue: gym 7:00-8:00, work 9:00-17:00, dinner 18:00↵Wed: gym 7:00-8:00, work 9:00-17:00, dinner 18:00↵Thu: gym 7:00-8:00, work 9:00-17:00, dinner 18:00↵Fri: gym 7:00-8:00, work 9:00-17:00, dinner 18:00↵Sat: gym 7:00-8:00, work 9:00-17:00, dinner 18:00↵Sun: gym 7:00-8:00, work 9:00-17:00, dinner 18:00¶
    | Day | Plan |↵|---|---|↵| 1 | Rest and drink water |↵| 2 | Rest and drink water |↵| 3 | Rest and drink water |↵| 4 | Rest and drink water |↵| 5 | Rest and drink water |↵| 6 | Rest and drink water |↵| 7 | Rest and drink water |↵| 8 | Rest and drink water |↵| 9 | Rest and drink water |↵| 10 | Rest and drink water |↵| 11 | Rest and drink water |↵| 12 | Rest and drink water |↵| 13 | Rest and drink water |↵| 14 | Rest and drink water |↵| 15 | Rest and drink water |↵| 16 | Rest and drink water |↵| 17 | Rest and drink water |↵| 18 | Rest and drink water |↵| 19 | Rest and drink water |↵| 20 | Rest and drink water |↵| 21 | Rest and drink water |↵| 22 | Rest and drink water |↵| 23 | Rest and drink water |↵| 24 | Rest and drink water |↵| 25 | Rest and drink water |↵| 26 | Rest and drink water |↵| 27 | Rest and drink water |↵| 28 | Rest and drink water |↵| 29 | Rest and drink water |↵| 30 | Rest and drink water |↵¶
    H«7×a h»a! That was funny. ¶
    Repeat after me:«12×↵I am calm.»↵Now open your eyes.¶
    A«200× »B↵«30×⇥»C¶
    00:00 - 5°C, cloudy↵01:00 - 5°C, cloudy↵02:00 - 5°C, cloudy↵03:00 - 5°C, cloudy↵04:00 - 5°C, cloudy↵05:00 - 5°C, cloudy↵06:00 - 5°C, cloudy↵07:00 - 5°C, cloudy↵08:00 - 5°C, cloudy↵09:00 - 5°C, cloudy↵10:00 - 5°C, cloudy↵11:00 - 5°C, cloudy↵12:00 - 5°C, cloudy↵13:00 - 5°C, cloudy↵14:00 - 5°C, cloudy↵15:00 - 5°C, cloudy↵16:00 - 5°C, cloudy↵17:00 - 5°C, cloudy↵18:00 - 5°C, cloudy↵19:00 - 5°C, cloudy↵20:00 - 5°C, cloudy↵21:00 - 5°C, cloudy↵22:00 - 5°C, cloudy↵23:00 - 5°C, cloudy¶
    L«11×a l»a↵la la la la la la.↵Then the chorus:↵L«11×a l»a.¶
    Resepti:↵1. Lisää kulho 1 ja sekoita hyvin.↵2. Lisää kulho 2 ja sekoita hyvin.↵3. Lisää kulho 3 ja sekoita hyvin.↵4. Lisää kulho 4 ja sekoita hyvin.↵5. Lisää kulho 5 ja sekoita hyvin.↵6. Lisää kulho 6 ja sekoita hyvin.↵7. Lisää kulho 7 ja sekoita hyvin.↵8. Lisää kulho 8 ja sekoita hyvin.↵9. Lisää kulho 9 ja sekoita hyvin.↵10. Lisää kulho 10 ja sekoita hyvin.↵11. Lisää kulho 11 ja sekoita hyvin.↵12. Lisää kulho 12 ja sekoita hyvin.↵13. Lisää kulho 13 ja sekoita hyvin.↵14. Lisää kulho 14 ja sekoita hyvin.↵15. Lisää kulho 15 ja sekoita hyvin.¶
    Mo Tu We Th Fr Sa Su↵ 1  2  3  4  5  6  7↵ 8  9 10 11 12 13 14↵15 16 17 18 19 20 21↵22 23 24 25 26 27 28¶
    The woods are dark↵And miles to go before I sleep,↵The snow is deep↵And miles to go before I sleep,↵The lake is still↵And miles to go before I sleep,↵The night is long↵And miles to go before I sleep,↵The horse is tired↵And miles to go before I sleep,↵¶
    «20×I am calm. »Good.¶
    DNA: «18×ATGC»TTA done.¶
    1 in binary: «31×0»1, and 170 is«4× 10101010».¶
    | Task | M | T | W | T | F | S | S |↵«8×|---»|↵| Run«7× | No» |↵| Swim«7× | No» |↵| Yoga«7× | No» |↵| Read«7× | No» |↵| Cook«7× | No» |↵¶
    | Habit«31× | No» |↵| Run«31× | Yes» |↵end¶
    | Habit«31× | ✅» | ↵end¶
    | Seat | Free |↵|---|---«20×|↵| Seat | Yes »|↵end¶
    «6×| . »| «9×. | . | . | . |↵«6×| . »| ». | . | . | . |↵end¶
    «16×# »#«11× # # # ↵«16×# »#» # # # ↵end¶
    | Habit«31× | ☐» |↵«32×|---»|↵| Read«31× | ☐» |↵¶
    | Habit«31× | [ ]» |↵«32×|---»|↵| Read«31× | [ ]» |↵¶
    | Habit«31× | x» |↵«32×|---»|↵| Read«31× | x» |↵¶
    | Habit«31× | 0» |↵«32×|---»|↵| Read«31× | 0» |↵¶
    | Habit«31× | No» |↵«32×|---»|↵| Read«31× | No» |↵¶
    | Habit«31× | Yes» |↵«32×|---»|↵| Read«31× | Yes» |↵¶
    | Habit«31× | Not done» |↵«32×|---»|↵| Read«31× | Not done» |↵¶
    | Habit«31× | Completed» |↵«32×|---»|↵| Rea«31×d | Complete»d |↵¶
    | Habit«31× | ✅» |↵«32×|---»|↵| Read«31× | ✅» |↵¶
    | Habit«31× | No» |↵«32×|---»|↵| Run«31× | Yes» |↵¶
    Here.↵```html↵<!DOCTYPE html><html><body«81×>↵<input type="text" maxlength="1" class="cell" inputmode="numeric"»>↵</body></html>↵```↵Open it.¶
    Here.↵```html↵<!DOCTYPE html><html><body«64×>↵<div class="square" onclick="handleSquareClick(this)"></div»>↵</body></html>↵```↵Open it.¶
    Here.↵```html↵<!DOCTYPE html><html><body>↵<table>↵«9×<tr>↵«9×<td><input maxlength="1"></td>↵»</tr>↵»</table>↵</body></html>↵```↵Open it.¶
    Here.↵```html↵<!DOCTYPE html><html><body«12×>↵<div class="card">↵  <img src="photo.jpg" alt="Product photo">↵  <h3>Product name</h3>↵  <p>Short description of the product goes here, two lines long at most on a phone.</p>↵  <button onclick="buy()">Buy now</button>↵</div»>↵</body></html>↵```↵Open it.¶
    Here.↵```html↵<!DOCTYPE html><html><body«16×>↵<div class="card">↵  <img src="photo.jpg" alt="Product photo">↵  <h3>Product name</h3>↵  <p>Short description of the product goes here, two lines long at most on a phone.</p>↵  <button onclick="buy()">Buy now</button>↵</div»>↵</body></html>↵```↵Open it.¶
    Here.↵```html↵<!DOCTYPE html><html><body«24×>↵<div class="card">↵  <img src="photo.jpg" alt="Product photo">↵  <h3>Product name</h3>↵  <p>Short description of the product goes here, two lines long at most on a phone.</p>↵  <button onclick="buy()">Buy now</button>↵</div»>↵</body></html>↵```↵Open it.¶
    Here.↵```html↵<!DOCTYPE html><html><body>↵«20×<tr>↵«20×<td class="cell"></td>↵»</tr>↵»</body></html>↵```↵Open it.¶
    Happy birthday to you! Happy birthday to you! Happy birthday to you! ¶
    Hip hip hooray!↵Hip hip hooray!↵Hip hip hooray!↵¶
    | Seat | Free |↵|---|---|↵| 1 | Yes |↵| 1 | Yes |↵| 1 | Yes |↵¶
    0 0 0 0 «7×0 0 0 0↵0 0 0 0 »0 0 0 0↵¶
    «20×I will not talk in class.↵»¶
    «20×I love you. »¶
    H«25×ah»a!¶
    """

    /// What comes before a loop ¦ its block ¦ within how many characters it is stopped.
    private static let loops = """
    Here it is. ¦Your next flight is on Tuesday at 14:30. ¦700
    Ok. ¦Your next flight leaves on Tuesday at 14:30 from Berlin and lands in Helsinki at 17:25. ¦1100
    Ok. ¦The meeting with the design team is on Thursday at ten in the small room on floor two. ¦1150
    Sure.↵¦I will not talk in class.↵¦700
    Intro.↵¦Hello there my friend.↵How are you doing today?↵¦700
    Items:↵¦- Buy milk and bread↵¦700
    | A | B |↵|---|---|↵¦| Milk | 2 euros |↵¦700
    | A | B |↵|---|---|↵¦| | |↵¦500
    | Habit |¦ No |¦400
    | Habit ¦| Completed ¦900
    | Habit |¦ ☐ |¦400
    ¦|---¦400
    ¦ha ¦200
    ¦0 ¦200
    ¦10, 20, 30, ¦400
    ¦你好,我是你的朋友。¦300
    Hei. ¦Lento lähtee tiistaina kello 14.30. ¦700
    ¦Great job 🎉👍🏽 ¦500
    ¦नमस्ते दुनिया, आप कैसे हैं? ¦700
    ¦abcabcxyz¦300
    ¦Same line again.␍↵¦500
    ¦**Note:** remember to save your work.↵↵¦700
    ¦The first thing you should do is to check the weather. Then pack your bag with care. After that, call the hotel and ask them about breakfast, which starts at seven and ends at ten on weekdays. ¦1150
    """

    /// Whole when the reply ended by itself; one copy when it ran into its token limit.
    private static let atLimit = """
    «3×Happy birthday to you! »¦Happy birthday to you!
    «3×Hip hip hooray!↵»¦Hip hip hooray!
    «8×0 0 0 0 0 0 0 0↵»¦0 0 0 0 0 0 0 0
    | Seat | Free |↵|---|---|↵«3×| 1 | Yes |↵»¦| Seat | Free |↵|---|---|↵| 1 | Yes |
    """

    func testTheTextsOfTheReviews() {
        for row in Self.goodTexts.components(separatedBy: "\n") {
            let s = unfold(row)
            for step in steps { XCTAssertNil(stopAt(s, step), row) }
            XCTAssertEqual(LoopGuard.trimmed(s), s, row)
        }
        for row in Self.loops.components(separatedBy: "\n") {
            let part = unfold(row).components(separatedBy: "¦")
            looped(part[0], part[1], within: Int(part[2])!)
        }
    }

    /// Three equal lines are an answer, unless the reply ran into its limit.
    func testOnlyTheLimitMakesAFewCopiesALoop() {
        for row in Self.atLimit.components(separatedBy: "\n") {
            let part = unfold(row).components(separatedBy: "¦")
            XCTAssertEqual(LoopGuard.trimmed(part[0]), part[0], row)
            XCTAssertEqual(LoopGuard.trimmed(part[0], atLimit: true), part[1], row)
        }
        let month = "| Habit |" + rep(" No |", 31) + "\n"
        XCTAssertEqual(LoopGuard.trimmed(month, atLimit: true), month)
    }

    /// A room reply (200 tokens) or one face to face (160) ends before a loop is long enough for the guard.
    func testAShortReplyKeepsOneCopyAtItsEnd() {
        let line = "Your next flight leaves on Tuesday at 14:30 from Berlin and lands in Helsinki at 17:25."
        for copies in 3...8 {
            for part in ["", " ", " Your next flight lea"] {
                let reply = "I looked it up. " + rep(line + " ", copies - 1) + line + part
                XCTAssertNil(LoopGuard.repeatStart(reply))
                XCTAssertEqual(LoopGuard.trimmed(reply, atLimit: true), "I looked it up. " + line, reply)
            }
        }
        let bare = Array(repeating: line, count: 3)
        XCTAssertEqual(LoopGuard.trimmed(bare.joined(separator: " "), atLimit: true), line)
        XCTAssertEqual(LoopGuard.trimmed(bare.joined(separator: "\n"), atLimit: true), line)
        XCTAssertEqual(LoopGuard.trimmed("ok " + rep("ha ", 8), atLimit: true).count, "ok ha".count)
        XCTAssertEqual(LoopGuard.trimmed("ok " + rep("ha ", 6), atLimit: true), "ok " + rep("ha ", 6))
        // Twice is no loop, and a table's cells are none here either.
        for s in ["I looked it up. " + line + " " + line, "| Habit |" + rep(" ☐ |", 31) + "\n", "| Day | Done |\n|---|---|\n" + rep("|     |     |\n", 5)] {
            XCTAssertEqual(LoopGuard.trimmed(s, atLimit: true), s)
        }
    }
}
