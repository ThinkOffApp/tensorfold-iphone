import Foundation

/// Google Drive, read-only: find the user's files and read Google Docs, Google Sheets and plain text files as text.
///
/// Scope: `drive.readonly`. It is the narrowest one that lets the model find and read the user's own documents:
/// `drive.file` sees only files this app created or the user picked in a Google picker (there is no picker on the
/// phone), and `drive.metadata.readonly` gives names but no contents. `drive.readonly` is a RESTRICTED scope, like
/// `gmail.readonly`: a public release needs Google's verification and the yearly security assessment (CASA).
///
/// The same tool names, arguments, limits and texts as DriveCore.java on Android. Only the search words and a file
/// id leave the phone, straight to Google.
public enum DriveCore {
    public static let scope = "https://www.googleapis.com/auth/drive.readonly"
    public static let title = "Google Drive"
    public static let apiBase = "https://www.googleapis.com/drive/v3"

    public static let maxFiles = 5
    public static let longestQuery = 200
    /// drive_read downloads at most this much (UTF-8 bytes; the download stops just after it).
    public static let maxTextBytes = 200 * 1024
    /// Of that, the model reads at most this many characters (UTF-16 units, as on Android): the phone's model has a
    /// 4096-token context, so a whole 200 KB text would not fit in it.
    public static let maxModelChars = 6000

    public static let toolNames: Set<String> = ["drive_search", "drive_read"]

    /// The tool lines the model reads while Google Drive is connected (and Premium is active).
    public static let toolLines = "\ndrive_search: q (words to find in the user's Google Drive files; empty for the newest; read-only)\n"
        + "drive_read: id (read one file's text by its id from drive_search; read-only)"

    static let docMime = "application/vnd.google-apps.document"
    static let sheetMime = "application/vnd.google-apps.spreadsheet"
    static let folderMime = "application/vnd.google-apps.folder"

    // MARK: - Arguments

    /// drive_search's words, trimmed, at most longestQuery. "" lists the newest files.
    public static func query(_ raw: String) -> String {
        String(raw.trimmingCharacters(in: .whitespacesAndNewlines).prefix(longestQuery))
    }

    /// A file id from drive_search: letters, digits, '_' and '-', at most 128. Nil if none.
    public static func fileId(_ raw: String) -> String? {
        let t = String(raw.filter { ($0.isASCII && ($0.isLetter || $0.isNumber)) || $0 == "_" || $0 == "-" }.prefix(128))
        return t.isEmpty ? nil : t
    }

    /// Drive's own query for files.list: the words as full text (names and contents), never folders or the bin.
    /// The words are quoted for Drive, so they cannot change the query.
    public static func listQuery(_ words: String) -> String {
        let base = "trashed = false and mimeType != '\(folderMime)'"
        if words.isEmpty { return base }
        let quoted = words.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "'", with: "\\'")
        return "fullText contains '\(quoted)' and " + base
    }

    // MARK: - Files

    public struct File: Equatable, Sendable {
        public let id: String
        public let name: String
        public let mimeType: String
        /// YYYY-MM-DD.
        public let modified: String

        public init(id: String, name: String, mimeType: String, modified: String) {
            self.id = id
            self.name = name
            self.mimeType = mimeType
            self.modified = modified
        }
    }

    /// How drive_read gets a file's text.
    public enum ReadKind: Equatable, Sendable {
        /// A Google Doc or Sheet: exported by Google as this type.
        case export(String)
        /// A plain text file: downloaded as it is.
        case download
        /// Anything else: can't be read as text.
        case none
    }

    public static func readKind(_ mimeType: String) -> ReadKind {
        switch mimeType {
        case docMime: return .export("text/plain")
        case sheetMime: return .export("text/csv")
        default: return mimeType.hasPrefix("text/") ? .download : .none
        }
    }

    /// The type in words.
    public static func typeName(_ mimeType: String) -> String {
        switch mimeType {
        case docMime: return "Google Doc"
        case sheetMime: return "Google Sheet"
        case "application/vnd.google-apps.presentation": return "Google Slides"
        case "application/vnd.google-apps.form": return "Google Form"
        case "application/vnd.google-apps.drawing": return "Google Drawing"
        case "application/vnd.google-apps.shortcut": return "shortcut"
        case folderMime: return "folder"
        case "application/pdf": return "PDF"
        case "text/plain": return "text file"
        case "text/csv": return "CSV file"
        case "text/markdown", "text/x-markdown": return "Markdown file"
        case "application/vnd.openxmlformats-officedocument.wordprocessingml.document", "application/msword": return "Word document"
        case "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet", "application/vnd.ms-excel": return "Excel file"
        case "application/vnd.openxmlformats-officedocument.presentationml.presentation": return "PowerPoint file"
        default:
            if mimeType.hasPrefix("image/") { return "image" }
            if mimeType.hasPrefix("video/") { return "video" }
            if mimeType.hasPrefix("audio/") { return "audio" }
            if mimeType.hasPrefix("text/") { return "text file" }
            return mimeType.isEmpty ? "file" : GmailCore.compact(mimeType, limit: 60)
        }
    }

    private static func file(_ obj: [String: Any]) -> File? {
        guard let id = obj["id"] as? String, !id.isEmpty else { return nil }
        let name = GmailCore.compact(obj["name"] as? String ?? "", limit: 120)
        return File(id: id, name: name.isEmpty ? "(no name)" : name, mimeType: obj["mimeType"] as? String ?? "",
                    modified: String((obj["modifiedTime"] as? String ?? "").prefix(10)))
    }

    /// files.list: up to maxFiles files. Nil when the answer is not Drive's.
    public static func parseFiles(_ data: Data) -> [File]? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return Array((obj["files"] as? [[String: Any]] ?? []).compactMap(file).prefix(maxFiles))
    }

    /// files.get (metadata).
    public static func parseFile(_ data: Data) -> File? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return file(obj)
    }

    /// The text of a download, at most `limit` bytes of it, never cut inside a character: the byte order mark
    /// dropped (Docs exports start with one), line ends as "\n", then at most `maxChars` characters.
    /// `cut` is true when there was more.
    public static func capText(_ bytes: [UInt8], limit: Int = maxTextBytes, maxChars: Int = maxModelChars) -> (text: String, cut: Bool) {
        var end = bytes.count
        let cut = bytes.count > limit
        if cut {
            end = limit
            // bytes[end] is the first byte left out: back up while it is the middle of a character.
            while end > 0 && (bytes[end] & 0xC0) == 0x80 { end -= 1 }
        }
        var text = String(decoding: bytes[0..<end], as: UTF8.self)
        if text.unicodeScalars.first == "\u{FEFF}" { text.unicodeScalars.removeFirst() }
        text = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        text = text.trimmingCharacters(in: CharacterSet(charactersIn: " \t\n"))
        let units = Array(text.utf16)
        guard units.count > maxChars else { return (text, cut) }
        var keep = maxChars
        // Never half of a surrogate pair (an emoji).
        if keep > 0, UTF16.isLeadSurrogate(units[keep - 1]) { keep -= 1 }
        let first = String(decoding: units[0..<keep], as: UTF16.self)
        return (first.trimmingCharacters(in: CharacterSet(charactersIn: " \t\n")), true)
    }

    // MARK: - Texts (the same on Android)

    public static func formatSearch(query: String, files: [File]) -> String {
        if files.isEmpty {
            return query.isEmpty ? "No Google Drive files found." : "No Google Drive files matched \"\(query)\"."
        }
        let count = "\(files.count) \(files.count == 1 ? "file" : "files")"
        var lines = [query.isEmpty ? "Newest Google Drive files (\(count)):" : "Google Drive search \"\(query)\" (\(count)):"]
        for (i, f) in files.enumerated() {
            lines.append("\(i + 1). [id=\(f.id)] Name: \(f.name) | Type: \(typeName(f.mimeType)) | Modified: \(f.modified)")
        }
        lines.append("Call drive_read with an id to read a file's text.")
        return lines.joined(separator: "\n")
    }

    public static func formatRead(_ f: File, text: String, cut: Bool) -> String {
        let type = f.mimeType == sheetMime ? "Google Sheet (first sheet, as CSV)" : typeName(f.mimeType)
        return ["Drive file [id=\(f.id)]", "Name: \(f.name)", "Type: \(type)", "Modified: \(f.modified)", "",
                text.isEmpty ? "(the file is empty)" : text].joined(separator: "\n")
            + (cut ? "\n(first part of a longer file)" : "")
    }

    /// drive_read on a file that is not a Doc, a Sheet or plain text.
    public static func cannotRead(_ f: File) -> String {
        "Not done: \"\(f.name)\" is a \(typeName(f.mimeType)), which can't be read as text "
            + "(drive_read reads Google Docs, Google Sheets and plain text files). Tell the user."
    }

    public static func shownSearch(count: Int, query: String) -> String {
        "📄 Drive: \(count) \(count == 1 ? "file" : "files")" + (query.isEmpty ? "" : " for \"\(GmailCore.compact(query, limit: 60))\"")
    }

    public static func shownRead(name: String, readable: Bool) -> String {
        (readable ? "📄 Read file: " : "📄 Can't read as text: ") + GmailCore.compact(name, limit: 80)
    }

    // MARK: - Network (straight to Google with the user's token)

    public static func search(accessToken: String, query: String) async throws -> [File] {
        var pairs = [
            ("q", listQuery(query)),
            ("pageSize", String(maxFiles)),
            ("spaces", "drive"),
            ("fields", "files(id,name,mimeType,modifiedTime)"),
        ]
        // Drive refuses a sort with full-text words (they come by relevance); the newest first without them.
        if query.isEmpty { pairs.append(("orderBy", "modifiedTime desc")) }
        let data = try await GoogleHTTP.get("\(apiBase)/files?" + GoogleScopes.query(pairs), token: accessToken, service: .drive)
        guard let files = parseFiles(data) else { throw GoogleFailure.badResponse(.drive) }
        return files
    }

    public static func metadata(accessToken: String, id: String) async throws -> File {
        guard let safe = fileId(id) else { throw GoogleFailure.notFound(.drive) }
        let query = GoogleScopes.query([("fields", "id,name,mimeType,modifiedTime"), ("supportsAllDrives", "true")])
        let data = try await GoogleHTTP.get("\(apiBase)/files/\(safe)?" + query, token: accessToken, service: .drive)
        guard let f = parseFile(data) else { throw GoogleFailure.badResponse(.drive) }
        return f
    }

    /// The file's text, capped (capText). Nil when the type can't be read as text.
    public static func readText(accessToken: String, file: File) async throws -> (text: String, cut: Bool)? {
        guard let safe = fileId(file.id) else { throw GoogleFailure.notFound(.drive) }
        let url: String
        switch readKind(file.mimeType) {
        case .export(let mime):
            url = "\(apiBase)/files/\(safe)/export?" + GoogleScopes.query([("mimeType", mime)])
        case .download:
            url = "\(apiBase)/files/\(safe)?" + GoogleScopes.query([("alt", "media"), ("supportsAllDrives", "true")])
        case .none:
            return nil
        }
        let bytes = try await GoogleHTTP.getCapped(url, token: accessToken, service: .drive, limit: maxTextBytes)
        return capText(bytes)
    }

    /// The account's address (Drive's about.user). Shown in Settings only, never logged.
    public static func fetchAccountEmail(accessToken: String) async throws -> String {
        let data = try await GoogleHTTP.get("\(apiBase)/about?fields=user(emailAddress)", token: accessToken, service: .drive, timeout: 15)
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let user = obj["user"] as? [String: Any], let email = user["emailAddress"] as? String, !email.isEmpty else {
            throw GoogleFailure.badResponse(.drive)
        }
        return email
    }
}
