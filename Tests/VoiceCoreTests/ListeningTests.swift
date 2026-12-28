import XCTest
@testable import VoiceCore

final class ListeningTests: XCTestCase {
    func testPiecesBecomeOneText() {
        var h = HeardText()
        XCTAssertEqual(h.add("Mikä", final: false), "Mikä")
        XCTAssertEqual(h.add("Mikä on sää", final: false), "Mikä on sää")
        XCTAssertEqual(h.add("Mikä on sää?", final: true), "Mikä on sää?")
        XCTAssertEqual(h.add(" Lisää", final: false), "Mikä on sää? Lisää")
        XCTAssertEqual(h.add(" Lisää kokous", final: true), "Mikä on sää? Lisää kokous")
        XCTAssertEqual(h.add(".", final: true), "Mikä on sää? Lisää kokous.")
        XCTAssertEqual(h.add("", final: true), "Mikä on sää? Lisää kokous.")
    }

    func testLanguagesWithoutSpaces() {
        var h = HeardText()
        _ = h.add("今日は", final: true)
        XCTAssertEqual(h.add("天気", final: true), "今日は天気")
    }

    private let supported = ["ar_SA", "de_AT", "de_DE", "en_AU", "en_GB", "en_US", "fi_FI", "fr_CA", "fr_FR", "nb_NO", "pt_BR", "pt_PT", "sv_SE", "zh_CN", "zh_TW"]

    func testOwnLanguagesFirstOneRowEach() {
        let c = ListeningChoices.list(supported: supported, preferred: ["en-GB", "fi-FI", "xx-YY"])
        XCTAssertEqual(c.prefix(2).map(\.id), ["en-GB", "fi-FI"])
        XCTAssertEqual(c[1].name, "Suomi")
        XCTAssertEqual(Set(c.map { ListeningChoices.base($0.id) }).count, c.count)
        XCTAssertEqual(c.count, 9)
        XCTAssertEqual(c.first { $0.id.hasPrefix("de") }?.id, "de-DE")
        XCTAssertEqual(c.first { $0.id.hasPrefix("fr") }?.id, "fr-FR")
        XCTAssertEqual(c.first { $0.id.hasPrefix("pt") }?.id, "pt-PT")
    }

    func testEnglishIsAlwaysNearTheTop() {
        // A Finnish region with English as the language: "en-FI" has no recognizer of its own.
        XCTAssertEqual(ListeningChoices.list(supported: supported, preferred: ["en-FI", "fi-FI"]).prefix(2).map(\.id), ["en-US", "fi-FI"])
        XCTAssertEqual(ListeningChoices.list(supported: supported, preferred: ["fi-FI"]).prefix(2).map(\.id), ["fi-FI", "en-US"])
        XCTAssertTrue(ListeningChoices.list(supported: [], preferred: ["fi-FI"]).isEmpty)
    }

    func testTraditionalChineseKeepsItsRegion() {
        let s = supported + ["zh_HK"]
        for (own, want) in [("zh-Hant-TW", "zh-TW"), ("zh-Hant-HK", "zh-HK"), ("zh-Hant-FI", "zh-TW"), ("zh-Hans-FI", "zh-CN"), ("zh-Hans-CN", "zh-CN")] {
            XCTAssertEqual(ListeningChoices.list(supported: s, preferred: [own, "en-FI"]).first?.id, want, own)
        }
    }

    func testFinnishAnswersToACard() {
        for w in ["Kyllä", "Joo.", "Kyllä kiitos", "Selvä", "Lähetä se", "Joo, lähetä!"] { XCTAssertEqual(VoiceConfirm.reading(w, button: "Send"), .yes, w) }
        for w in ["Kyllä", "Lisää se", "Joo, tallenna"] { XCTAssertEqual(VoiceConfirm.reading(w, button: "Add"), .yes, w) }
        for w in ["Ei", "Ei kiitos", "Peruuta", "Älä lähetä sitä", "Älä lisää"] { XCTAssertEqual(VoiceConfirm.reading(w, button: "Send"), .no, w) }
        for w in ["Älä lähetä viestiä", "Ei, älä lähetä sitä", "Ei älä lähetä", "Joo peruuta", "Peruuta viesti", "Ei lähetä", "Ei vielä", "En halua",
                  "Ei tarvitse", "Lopeta", "Älä tallenna tapahtumaa", "Älä lähetä vielä"] { XCTAssertEqual(VoiceConfirm.reading(w, button: "Send"), .no, w) }
        for w in ["Kyllä, lähetä viesti", "Joo, lähetä viesti", "Joo, tee se", "Okei", "Okei lähetä", "Kyllä kyllä"] {
            XCTAssertEqual(VoiceConfirm.reading(w, button: "Send"), .yes, w)
        }
        XCTAssertEqual(VoiceConfirm.reading("Lisää se kalenteriin", button: "Add"), .yes)
        for w in ["Lähetä se huomenna", "Peruuta kokous", "Lisää", "Kyllä lähetä 2", "Kyllä mutta älä lähetä"] {
            XCTAssertNotEqual(VoiceConfirm.reading(w, button: "Send"), .yes, w)
        }
        XCTAssertEqual(VoiceConfirm.reading("Peruuta kokous", button: "Send"), .other)
        XCTAssertEqual(VoiceConfirm.reading("Lähetä se", button: "Add"), .other)
        XCTAssertEqual(VoiceConfirm.reading("Lisää se", button: "Send"), .other)
        XCTAssertEqual(VoiceConfirm.reading("Lisää maitoa ostoslistalle", button: "Add"), .other)
        XCTAssertEqual(VoiceConfirm.reading("Lähetä viesti Annalle", button: "Send"), .other)
    }
}
