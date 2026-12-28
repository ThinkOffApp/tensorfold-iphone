import Foundation
import PDFKit
import UniformTypeIdentifiers

/// A PDF (or plain text file) picked in Files, read on the iPhone: PDFKit gives each page's text, nothing leaves the
/// phone. The whole text is kept by page so that what fits the context can be chosen when the message is sent.
struct AttachedDocument: Equatable {
    let name: String
    let isPDF: Bool
    /// The text of each page that was read; a plain text file is one page.
    let pages: [String]
    /// Pages in the file. More than `pages` holds when reading stopped at `maxReadChars`.
    let pageCount: Int
    /// False when the file goes on after what `pages` holds.
    let complete: Bool

    static let pageSeparator = "\n\n"
    static let defaultQuestion = "Summarize this document in 5 bullet points."

    /// The shown estimate of a text's length in tokens ("about").
    static func approxTokens(_ chars: Int) -> Int { (chars + 3) / 4 }

    /// Where reading a file stops. Far more than a chat holds (4096 tokens are about 14,000 characters), and little
    /// enough that a file of any size is read in a moment and cannot use up the app's memory.
    static let maxReadChars = 400_000
    static let maxReadBytes = 2 << 20

    struct Fit: Equatable {
        let text: String
        /// Whole pages included (a cut first page counts as 0).
        let pages: Int
        let truncated: Bool
        var approxTokens: Int { AttachedDocument.approxTokens(text.count) }
    }

    /// The document cut to about `maxTokens` tokens: whole pages from the start while they fit, or the start of
    /// the first page (ended at a space) when not even that one does. A text file is cut the same way.
    func fitted(maxTokens: Int) -> Fit {
        let fit = DocumentText.fit(pages, separator: Self.pageSeparator, byPage: isPDF, maxTokens: maxTokens)
        return Fit(text: fit.text, pages: fit.wholePages, truncated: !(fit.all && complete))
    }

    enum LoadError: LocalizedError {
        case unreadable(String)
        case noText(String)
        case locked(String)

        var errorDescription: String? {
            switch self {
            case .unreadable(let name): return "Could not open \(name)."
            case .locked(let name): return "\(name) is protected with a password. Save a copy without the password and attach that."
            case .noText(let name): return "No text found in \(name). Scanned pages are pictures; only PDFs with text can be read."
            }
        }
    }

    /// Reads the file picked in Files. Call it off the main thread: a long PDF takes a moment.
    static func load(from url: URL) throws -> AttachedDocument {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let name = url.lastPathComponent
        let type = (try? url.resourceValues(forKeys: [.contentTypeKey]))?.contentType
            ?? UTType(filenameExtension: url.pathExtension)
        let isPDF = type?.conforms(to: .pdf) ?? (url.pathExtension.lowercased() == "pdf")

        var pages: [String] = []
        var pageCount = 1
        var complete = true
        if isPDF {
            guard let pdf = PDFDocument(url: url) else { throw LoadError.unreadable(name) }
            guard !pdf.isLocked else { throw LoadError.locked(name) }
            pageCount = pdf.pageCount
            var chars = 0
            for i in 0..<pageCount where chars < maxReadChars {
                let page = DocumentText.clean(pdf.page(at: i)?.string ?? "")
                chars += page.count
                pages.append(page)
            }
            complete = pages.count == pageCount
        } else {
            guard let handle = try? FileHandle(forReadingFrom: url) else { throw LoadError.unreadable(name) }
            defer { try? handle.close() }
            // An empty file reads as nil, which is "no text", not "could not open".
            let data: Data
            do { data = try handle.read(upToCount: maxReadBytes + 1) ?? Data() } catch { throw LoadError.unreadable(name) }
            complete = data.count <= maxReadBytes
            pages = [DocumentText.clean(DocumentText.decode(data.prefix(maxReadBytes), cut: !complete))]
        }
        guard pages.contains(where: { !$0.isEmpty }) else { throw LoadError.noText(name) }
        return AttachedDocument(name: name, isPDF: isPDF, pages: pages, pageCount: pageCount, complete: complete)
    }
}
