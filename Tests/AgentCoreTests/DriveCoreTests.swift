import Foundation
import XCTest
@testable import AgentCore

final class DriveCoreTests: XCTestCase {
    func testScopeIsDriveReadOnly() {
        XCTAssertEqual(DriveCore.scope, "https://www.googleapis.com/auth/drive.readonly")
        XCTAssertEqual(GoogleService.drive.scope, DriveCore.scope)
    }

    func testQueryAndIds() {
        XCTAssertEqual(DriveCore.query("  budget 2027 "), "budget 2027")
        XCTAssertEqual(DriveCore.query(String(repeating: "x", count: 300)).count, 200)
        XCTAssertEqual(DriveCore.fileId(" 1AbC-d_E "), "1AbC-d_E")
        XCTAssertEqual(DriveCore.fileId("1Ab/../C?x=1"), "1AbCx1")
        XCTAssertNil(DriveCore.fileId(" / "))
    }

    func testListQueryQuotesTheWords() {
        XCTAssertEqual(DriveCore.listQuery(""), "trashed = false and mimeType != 'application/vnd.google-apps.folder'")
        XCTAssertEqual(DriveCore.listQuery("Ann's plan"),
                       "fullText contains 'Ann\\'s plan' and trashed = false and mimeType != 'application/vnd.google-apps.folder'")
        XCTAssertEqual(DriveCore.listQuery("a\\' or name contains '"),
                       "fullText contains 'a\\\\\\' or name contains \\'' and trashed = false and mimeType != 'application/vnd.google-apps.folder'")
    }

    func testReadKinds() {
        XCTAssertEqual(DriveCore.readKind("application/vnd.google-apps.document"), .export("text/plain"))
        XCTAssertEqual(DriveCore.readKind("application/vnd.google-apps.spreadsheet"), .export("text/csv"))
        XCTAssertEqual(DriveCore.readKind("text/plain"), .download)
        XCTAssertEqual(DriveCore.readKind("text/markdown"), .download)
        XCTAssertEqual(DriveCore.readKind("application/pdf"), .none)
        XCTAssertEqual(DriveCore.readKind("application/vnd.google-apps.presentation"), .none)
        XCTAssertEqual(DriveCore.typeName("application/vnd.google-apps.spreadsheet"), "Google Sheet")
        XCTAssertEqual(DriveCore.typeName("image/png"), "image")
    }

    func testTextCap() {
        let small = DriveCore.capText(Array("\u{FEFF}Hello\r\nworld\r\n".utf8))
        XCTAssertEqual(small.text, "Hello\nworld")
        XCTAssertFalse(small.cut)
        // The model reads at most 6,000 characters; 6,000 exactly is whole.
        XCTAssertEqual(DriveCore.maxModelChars, 6000)
        let exact = DriveCore.capText(Array(repeating: UInt8(ascii: "a"), count: 6000))
        XCTAssertFalse(exact.cut)
        XCTAssertEqual(exact.text.count, 6000)
        let long = DriveCore.capText(Array(repeating: UInt8(ascii: "a"), count: 6001))
        XCTAssertTrue(long.cut)
        XCTAssertEqual(long.text.count, 6000)
        // A download stopped at 200 KB is cut too, and still gives 6,000 characters.
        let over = DriveCore.capText(Array(repeating: UInt8(ascii: "a"), count: DriveCore.maxTextBytes + 1))
        XCTAssertTrue(over.cut)
        XCTAssertEqual(over.text.count, 6000)
        // Never half an emoji: one surrogate pair across the limit is left out whole.
        let emoji = DriveCore.capText(Array((String(repeating: "a", count: 5999) + "😀b").utf8))
        XCTAssertTrue(emoji.cut)
        XCTAssertEqual(emoji.text, String(repeating: "a", count: 5999))
        // Never inside a character: "ä" is two bytes, and the cap falls between them.
        let umlauts = Array(String(repeating: "ä", count: 10).utf8)
        let cut = DriveCore.capText(umlauts, limit: 5)
        XCTAssertEqual(cut.text, "ää")
        XCTAssertTrue(cut.cut)
        XCTAssertEqual(DriveCore.maxTextBytes, 204_800)
    }

    func testParseAndFormat() {
        let json = """
        {"files": [
          {"id": "1abc", "name": "Budget 2027", "mimeType": "application/vnd.google-apps.spreadsheet", "modifiedTime": "2026-12-01T09:12:33.000Z"},
          {"id": "2def", "name": "Trip notes.txt", "mimeType": "text/plain", "modifiedTime": "2026-11-30T20:00:00.000Z"},
          {"name": "no id, left out"}
        ]}
        """.data(using: .utf8)!
        let files = DriveCore.parseFiles(json)!
        XCTAssertEqual(files.count, 2)
        XCTAssertNil(DriveCore.parseFiles(Data("<html>".utf8)))
        XCTAssertEqual(DriveCore.formatSearch(query: "budget", files: files), """
        Google Drive search "budget" (2 files):
        1. [id=1abc] Name: Budget 2027 | Type: Google Sheet | Modified: 2026-12-01
        2. [id=2def] Name: Trip notes.txt | Type: text file | Modified: 2026-11-30
        Call drive_read with an id to read a file's text.
        """)
        XCTAssertTrue(DriveCore.formatSearch(query: "", files: files).hasPrefix("Newest Google Drive files (2 files):"))
        XCTAssertEqual(DriveCore.formatSearch(query: "x", files: []), "No Google Drive files matched \"x\".")
        XCTAssertEqual(DriveCore.formatSearch(query: "", files: []), "No Google Drive files found.")

        XCTAssertEqual(DriveCore.formatRead(files[0], text: "a,b\n1,2", cut: false), """
        Drive file [id=1abc]
        Name: Budget 2027
        Type: Google Sheet (first sheet, as CSV)
        Modified: 2026-12-01

        a,b
        1,2
        """)
        XCTAssertTrue(DriveCore.formatRead(files[1], text: "", cut: true)
            .hasSuffix("(the file is empty)\n(first part of a longer file)"))
        let pdf = DriveCore.File(id: "3", name: "Scan", mimeType: "application/pdf", modified: "2026-01-01")
        XCTAssertEqual(DriveCore.cannotRead(pdf), "Not done: \"Scan\" is a PDF, which can't be read as text "
                       + "(drive_read reads Google Docs, Google Sheets and plain text files). Tell the user.")
        XCTAssertEqual(DriveCore.shownSearch(count: 1, query: ""), "📄 Drive: 1 file")
        XCTAssertEqual(DriveCore.shownRead(name: "Scan", readable: false), "📄 Can't read as text: Scan")
    }

    func testToolCallsAndSystemBlock() {
        let on = AgentToolsCore.systemBlock(webSearch: false, places: false, drive: true)
        XCTAssertTrue(on.contains("\ndrive_search: q"))
        XCTAssertTrue(on.contains("\ndrive_read: id"))
        XCTAssertFalse(on.contains("calendar_events"))
        XCTAssertFalse(AgentToolsCore.systemBlock(webSearch: false, places: false).contains("drive_"))
        XCTAssertEqual(AgentToolsCore.validate(AgentToolsCore.Call(name: "drive_search", args: ["q": " budget "])),
                       .success(.driveSearch(query: "budget")))
        XCTAssertEqual(AgentToolsCore.validate(AgentToolsCore.Call(name: "drive_search", args: ["query": "budget"])),
                       .success(.driveSearch(query: "budget")))
        XCTAssertEqual(AgentToolsCore.validate(AgentToolsCore.Call(name: "drive_search", args: [:])), .success(.driveSearch(query: "")))
        XCTAssertEqual(AgentToolsCore.validate(AgentToolsCore.Call(name: "drive_read", args: ["id": "1abc"])), .success(.driveRead(id: "1abc")))
        if case .failure(let e) = AgentToolsCore.validate(AgentToolsCore.Call(name: "drive_read", args: [:])) {
            XCTAssertEqual(e.message, "the file id is empty")
        } else { XCTFail() }
    }
}
