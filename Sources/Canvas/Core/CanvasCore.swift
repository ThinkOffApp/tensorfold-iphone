import Foundation

/// Canvas: with it on, the model answers with one self-contained HTML page, which the app runs offline
/// (Sources/Canvas/CanvasView.swift). This part finds the page in a reply and locks it down; it needs no UI.
public enum CanvasCore {
    /// Added to each question while Canvas is on (as on Android, ChatActivity.CANVAS_TURN).
    public static let turnSuffix = "\n\n(Canvas is on: answer with one self-contained HTML page in a single "
        + "```html code block, using HTML5 canvas and vanilla JavaScript, not Python, with no external libraries "
        + "or network requests. Size the canvas to window.innerWidth x window.innerHeight and make it work with touch. "
        + "Keep the page compact: at most 100 lines, no comments, no explanation after the code block.)"

    /// Added instead when a page was not plainly asked for: with Canvas left on for the face, every question got a page,
    /// and the first spoken word came after 42 s (17 Dec 2026: "it's making html of everything?"). The sentence
    /// before the page is spoken while the page is being written.
    /// Part of the system message, which is read before the first question, when Canvas is on then: with each question it
    /// cost about 2 s before the first word on the iPhone Duo. A short mark on each question, with the rule for it in the
    /// system message, made the model talk about the mark ("The user is asking for a short story, and the message ends
    /// with (Canvas)"), so there is none.
    /// With a 3D thing asked for, the model may give a scene instead (HologramCore.rule); Canvas shows it in 3D.
    public static let standingRule = "You can show pages on this screen. When asked to make, draw or change something to look at, "
        + "play or use, like a page, game, animation or chart, write one short sentence saying what you make, then one "
        + "self-contained HTML page in a single ```html code block, using HTML5 canvas and vanilla JavaScript with no external "
        + "libraries or network requests, sized to window.innerWidth x window.innerHeight, working with touch, at most 100 lines, "
        + "no comments, nothing after the code block." + (HologramCore.offered ? " " + HologramCore.rule : "")
        + " Everything else you answer briefly in plain words, without HTML or code."
    /// The same with one question, when Canvas was switched on after the system message was read.
    public static let choiceSuffix = "\n\n(" + standingRule + ")"
    public static let offStatus = "Canvas is off now: no HTML pages unless asked for code"
    /// The model has been given the standing rule in this chat.
    nonisolated(unsafe) public static var ruleGiven = false

    /// The code of a reply that is still being written or done: the page that opens when it is done, else what is inside
    /// its last code block, else nothing.
    public static func codeShown(_ reply: String, writing: Bool = false) -> String {
        if !writing {
            let found = findPages(in: reply, writing: false)
            if let page = found.all.last?.body ?? found.snippet { return String(reply[page]) }
        }
        var code: Substring = "", rest = reply[...]
        while let open = rest.range(of: "```"), let line = rest[open.upperBound...].firstIndex(where: \.isNewline) {
            let body = rest[rest.index(after: line)...]
            let close = body.range(of: "```")
            code = close.map { body[..<$0.lowerBound] } ?? body
            rest = close.map { body[$0.upperBound...] } ?? ""
        }
        return String(code)
    }

    /// The part of a reply to a Canvas question that is said aloud: the words before its code.
    public static func spoken(_ reply: String) -> String {
        var end = reply.endIndex
        for mark in ["```", "<!doctype", "<html", "{\""] {   // {" : a 3D scene written without a fence
            if let r = reply.range(of: mark, options: .caseInsensitive), r.lowerBound < end { end = r.lowerBound }
        }
        // The first characters of a mark that is still being written wait for the rest.
        var words = reply[..<end]
        if end == reply.endIndex {
            while let last = words.last, last == "`" || last == "<" || last == "!" && words.hasSuffix("<!") { words.removeLast() }
        }
        return String(words)
    }

    /// Reply budget while Canvas is on. Measured on Qwen4-35B-A3B (Mac, the app's engine, 12 Dec 2026): at 1024 a tap
    /// game was cut off mid-script; with the compact-page request three pages took 1446, 844 and 784 tokens, all
    /// complete and running. 2048 since 19 Dec 2026, the same reply room as Android (EngineSetup.REPLY_ROOM): the daily
    /// Voronoi starter was cut off at 1536 on the iPhone Duo (blank page) and took 1601 tokens on the Fold8. A turn that
    /// would not fit the 4096 context starts again from the newest part of the chat (ChatSession.keepNewestContext).
    public static let replyTokens = 2048

    /// One-tap changes offered under a reply with a page: each is sent as the next message, as if typed.
    public static let remixes: [(label: String, icon: String)] = [
        ("Make it a game", "gamecontroller"),
        ("Add sound", "speaker.wave.2"),
        ("Make it harder", "flame"),
        ("Change colours", "paintpalette"),
    ]

    /// True for a message that changes the page before it (a remix chip, Fix it) rather than asking for a new one:
    /// a shared page is named after the question that started it.
    public static func isFollowUp(_ prompt: String) -> Bool {
        remixes.contains { $0.label == prompt } || prompt.hasPrefix("The page does not run.")
            || prompt.hasPrefix("The page runs without a script error")
    }

    /// The message for a change to a page when the model starts without the chat: the whole page, the question it was
    /// made for and the change. Given back as chat text, a long page lost its beginning and the model wrote another one.
    public static func changePrompt(page: String, asked: String, change: String) -> String {
        "This is the page you made" + (asked.isEmpty ? "" : " for \"\(asked.prefix(300))\"") + ":\n```html\n" + page
            + "\n```\n\n" + change + "\nKeep the rest of the page as it is and answer with the whole page." + turnSuffix
    }

    /// The message for a typed request about the open page when the model no longer has that page: the page, then the
    /// request as it was typed. It may also ask for another page or for no page, so the rule for all of them goes along.
    /// "make it bigger" in a full chat was given a page without its beginning (glm's review, 25 Dec 2026; as on Android).
    public static func typedPrompt(page: String, request: String) -> String {
        "This is the page on the Canvas now:\n```html\n" + page + "\n```\n\n" + request
            + "\n\n(If this asks for a change, keep the rest of the page as it is and answer with the whole page.)" + choiceSuffix
    }

    /// The page a remix or Fix it changes: the open one, else the newest in the chat. One that was cut off (stopped, or at
    /// the reply limit) gives way to the whole page it was to change, when the chat has it. Fix it is about the open page
    /// whatever it is: the error is from there. `chat`: the messages of both sides, oldest first.
    public static func pageToChange(open: String?, chat: [(user: Bool, text: String)], change: String) -> String? {
        let open = open.flatMap { $0.isEmpty ? nil : $0 }
        if let open, isFollowUp(change), !remixes.contains(where: { $0.label == change }) { return open }
        var half = open, found = open == nil
        for m in chat.reversed() {
            if m.user {
                // The page before a new question was another one.
                if found, half != nil, !isFollowUp(m.text) { break }
                continue
            }
            guard let page = html(in: m.text), found || page == open else { continue }
            found = true
            if !isCutOff(m.text) { return page }
            half = half ?? page
        }
        return half
    }

    /// The end of a reply being written is inside a page or a 3D scene.
    public static func isOpen(_ reply: String) -> Bool {
        if let page = findPages(in: reply, writing: true).all.last {
            return !page.closed && reply[page.body].range(of: "</html>", options: .caseInsensitive) == nil
        }
        return reply.range(of: "{\"").map { HologramCore.balancedEnd(reply, from: $0.lowerBound) == nil } ?? false
    }

    /// The shared file's name: the first words of the question ("Make fireworks I can launch.html"), letters, digits
    /// and spaces only, at most 6 words and 40 characters; "Canvas page.html" when nothing is left.
    public static func shareFileName(prompt: String) -> String {
        let cleaned = String(prompt.unicodeScalars.map {
            CharacterSet.alphanumerics.contains($0) ? Character($0) : " "
        })
        var name = cleaned.split(separator: " ").prefix(6).joined(separator: " ")
        if name.count > 40 { name = String(name.prefix(40)).trimmingCharacters(in: .whitespaces) }
        return (name.isEmpty ? "Canvas page" : name) + ".html"
    }

    /// The line a shared page carries at its foot. Only in the shared file; the page shown in the app has none.
    public static let shareFooter = "Made on my phone with LocalFrontier · localfrontier.app"

    /// The footer as HTML: the dot as an entity, since a page may name no character set.
    static var shareFooterMarkup: String { shareFooter.replacingOccurrences(of: "·", with: "&middot;") }

    /// The page as shared: the footer line, fixed to the bottom of the screen and not taking taps, put before the
    /// last </body> (or at the end of a page without one).
    public static func shared(_ html: String) -> String {
        let footer = "<div style=\"position:fixed;left:0;right:0;bottom:4px;text-align:center;font:11px -apple-system,"
            + "system-ui,sans-serif;color:rgba(255,255,255,.6);text-shadow:0 1px 2px #000;pointer-events:none;"
            + "z-index:2147483647\">\(shareFooterMarkup)</div>"
        if let end = html.range(of: "</body>", options: [.caseInsensitive, .backwards]) {
            return html.replacingCharacters(in: end, with: footer + html[end])
        }
        return html + "\n" + footer + "\n"
    }

    /// True when the page was cut off or stopped: it has no end of its own, so it may not run.
    public static func isCutOff(_ reply: String) -> Bool {
        findPages(in: reply, writing: false).all.last.map { !complete(reply[$0.body], closed: $0.closed) } ?? false
    }

    /// The page in a reply: the last one, or the last ```html block when none is a whole page; one cut off by the reply
    /// limit counts too, so a long page still shows what it has. Nil when there is no page.
    public static func html(in reply: String) -> String? {
        let found = findPages(in: reply, writing: false)
        guard let body = found.all.last?.body ?? found.snippet else { return nil }
        let code = reply[body].trimmingCharacters(in: .whitespacesAndNewlines)
        return code.isEmpty ? nil : code
    }

    /// With Canvas on, the model sometimes puts a plain answer in an html block ("html / Oslo"): shown as words. As on Android.
    public static func unfenced(_ reply: String) -> String {
        guard reply.range(of: "```htm", options: .caseInsensitive) != nil else { return reply }
        return reply.replacingOccurrences(of: "(?i)```html?[ \\t]*\\r?\\n([^<]*?)\\s*(?:```|\\z)", with: "$1", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The reply as shown in the chat: the page's code becomes a line or two that say how far it is, the words around it
    /// stay (23 Dec 2026: "Nothing works. Coding just prints html", and five minutes later "Ok it did work just
    /// took some time"). The same words as Android's CanvasCore.pageShown.
    public static func shownText(_ reply: String, writing: Bool = false) -> String {
        let found = findPages(in: reply, writing: writing)
        if found.all.isEmpty {
            return found.half < reply.endIndex ? reply[..<found.half].trimmingCharacters(in: .whitespacesAndNewlines) : reply
        }
        var parts: [String] = [], from = reply.startIndex
        for (i, page) in found.all.enumerated() {
            parts.append(String(reply[from..<page.block.lowerBound]))
            from = page.block.upperBound
            if i < found.all.count - 1 { continue }   // a draft: only the last page counts
            let code = reply[page.body], count = lineCount(code)
            if !writing {
                parts.append((complete(code, closed: page.closed) ? "✅ Your page is ready: " : "⚠️ The page isn't finished: ") + count)
            } else if page.closed {
                parts.append("🛠 Your page is written: " + count)
            } else {
                parts.append("🛠 Building your page: \(count) so far\n" + (code.range(of: "<script", options: .caseInsensitive) != nil
                    ? "Now how it works." : "First how it looks. This can take a few minutes."))
            }
        }
        parts.append(String(reply[from..<max(from, found.half)]))
        return parts.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }.joined(separator: "\n\n")
    }

    /// The page being written, in a few words for under the face (stage.note), or "".
    public static func pageNote(_ reply: String) -> String {
        findPages(in: reply, writing: true).all.last.map { "Building your page: " + lineCount(reply[$0.body]) } ?? ""
    }

    private static func lineCount(_ code: Substring) -> String {
        let n = code.trimmingCharacters(in: .whitespacesAndNewlines).split(omittingEmptySubsequences: false) { $0.isNewline }.count
        return n <= 1 ? "1 line" : "\(n) lines"
    }

    /// The page has its own end, or is a closed block of a page that names no html or body.
    private static func complete(_ code: Substring, closed: Bool) -> Bool {
        let l = code.lowercased()
        return l.contains("</html>") || l.contains("</body>") || (closed && !l.contains("<html") && !l.contains("<body"))
    }

    /// One page in a reply: the whole block, its code, and whether its fence (or its own end) was written.
    struct Page { var block, body: Range<String.Index>; var closed: Bool }

    /// The pages in a reply, in order, other code blocks left out. `half`: where a mark begins that may become a page, at
    /// the end of a reply still being written, else its end. `snippet`: the last ```html block that is no page.
    static func findPages(in reply: String, writing: Bool) -> (all: [Page], half: String.Index, snippet: Range<String.Index>?) {
        // Without a code fence: its first tag starts a line, and no words follow that tag.
        let bareStart = "(?im)^[ \\t]*(?:<!doctype html[^>\\n]*>|<html(?:\\s[^>\\n]*)?>)(?=[ \\t]*(?:<|\\r?$))"
        var all: [Page] = [], snippet: Range<String.Index>?, pos = reply.startIndex
        let end = reply.endIndex
        while pos < end {
            let fence = reply.range(of: "```", range: pos..<end)
            if let bare = reply.range(of: bareStart, options: .regularExpression, range: pos..<(fence?.lowerBound ?? end)) {
                let close = reply.range(of: "</html>", options: .caseInsensitive, range: bare.lowerBound..<end)
                let stop = close?.upperBound ?? fence?.lowerBound ?? end
                let l = reply[bare.lowerBound..<stop].lowercased()
                // Finished, it must be a page and not a list of tags in words.
                if writing || close != nil || l.contains("</body>") || l.contains("<script") || l.contains("<style")
                    || l.range(of: "^\\s*<!doctype html[^>]*>\\s*<html", options: .regularExpression) != nil {
                    // A closing fence without an opening one belongs to the page.
                    let stray = reply.range(of: "^\\s*```[ \\t]*(?=\\r?\\n|$)", options: .regularExpression, range: stop..<end)
                    pos = stray?.upperBound ?? stop
                    all.append(Page(block: bare.lowerBound..<pos, body: bare.lowerBound..<stop, closed: close != nil))
                } else {
                    pos = stop
                }
                continue
            }
            guard let fence, let lineEnd = reply[fence.upperBound...].firstIndex(where: \.isNewline) else { break }
            let lang = reply[fence.upperBound..<lineEnd].trimmingCharacters(in: .whitespaces).lowercased()
                .prefix { $0.isASCII && ($0.isLetter || $0.isNumber) }
            let bodyStart = reply.index(after: lineEnd)
            let close = reply.range(of: "```", range: bodyStart..<end)
            let body = bodyStart..<(close?.lowerBound ?? end)
            pos = close?.upperBound ?? end
            let html = lang == "html" || lang == "htm", open = writing && close == nil
            if !html && !lang.isEmpty { continue }
            let tagged = (html ? reply[body] : reply[body].prefix(400)).range(
                of: "(?i)<(?:!doctype html|html|body|canvas|script|style|svg)[\\s>]", options: .regularExpression) != nil
            // A few lines of HTML that are no page are an answer, shown as code like any other.
            if tagged || (html && open) {
                all.append(Page(block: fence.lowerBound..<pos, body: body, closed: close != nil))
            } else if html {
                snippet = body
            } else if open {
                let begun = reply[body].prefix(80).trimmingCharacters(in: .whitespacesAndNewlines)
                if begun.count < 60 && (begun.isEmpty || begun.hasPrefix("<")) { return (all, fence.lowerBound, snippet) }
            }
        }
        let half = writing ? reply.range(of: "(?i)(?:^|\\n)[ \\t]*(?:`{1,2}|```[^\\n`]*|<|<![a-z]*|<!doctype[^>\\n]*>?[ \\t]*"
            + "|<h(?:t(?:ml?)?)?|<html(?:\\s[^>\\n]*)?>?[ \\t]*)$", options: .regularExpression, range: pos..<end)?.lowerBound : nil
        return (all, half ?? end, snippet)
    }

    /// Runs before the page's own scripts and reports to the app, which shows the report under the page with a Fix it
    /// button. A model-written page with one slip in its script otherwise draws nothing and says nothing (S26, 13 Dec
    /// 2026: three of five pages). It reports the page's first uncaught script error (message and line), and two
    /// mistakes that make no script error, both seen in one page that stayed black: a canvas the page never sized
    /// gets the window size here, and a drawing call with NaN or undefined is reported as "Canvas check: ..." with
    /// the line of the call. Same script as on Android (ChatActivity.CANVAS_CHECKS). Failed loads have no message
    /// and are left out.
    public static let errorHandlerName = "canvasError"
    public static let checkPrefix = "Canvas check: "
    public static let errorHook =
        "(function(){function __cvsay(m,l){if(said)return;said=1;try{window.webkit.messageHandlers.canvasError.postMessage({messa" 
        + "ge:'Canvas check: '+m,line:l||0});}catch(x){}}var said=0;function __cvln(){try{var s=String(new Error().stack).split(Str" 
        + "ing.fromCharCode(10));for(var i=0;i<s.length;i++){if(s[i].indexOf('__cv')>=0)continue;var m=/:([0-9]+):[0-9]+[)]? *$/.ex" 
        + "ec(s[i]);if(m)return +m[1];}}catch(e){}return 0;}function __cvsize(c){if(!c.hasAttribute('width')&&!c.hasAttribute('heig" 
        + "ht')){c.width=innerWidth;c.height=innerHeight;}}new MutationObserver(function(ms){for(var k=0;k<ms.length;k++){var a=ms[" 
        + "k].addedNodes;for(var i=0;i<a.length;i++){var e=a[i];if(e.tagName==='CANVAS')__cvsize(e);else if(e.querySelectorAll){var" 
        + " q=e.querySelectorAll('canvas');for(var j=0;j<q.length;j++)__cvsize(q[j]);}}}}).observe(document,{childList:true,subtree" 
        + ":true});var P=window.CanvasRenderingContext2D&&CanvasRenderingContext2D.prototype;if(P)['arc','moveTo','lineTo','fillRec" 
        + "t','strokeRect','rect','ellipse','quadraticCurveTo','bezierCurveTo','translate'].forEach(function(n){var f=P[n];if(!f)re" 
        + "turn;P[n]=function __cvw(){if(!said)for(var i=0;i<arguments.length;i++){var v=arguments[i];if(v===undefined||(typeof v==" 
        + "='number'&&!isFinite(v))){__cvsay(n+'() is called with '+v+' as argument '+(i+1)+', so it draws nothing',__cvln());break" 
        + ";}}return f.apply(this,arguments);};});window.addEventListener('error',function(e){if(said||!e||!e.message)return;said=1" 
        + ";try{window.webkit.messageHandlers.canvasError.postMessage({message:String(e.message),line:e.lineno||0});}catch(x){}},tr" 
        + "ue);})();"

    /// The message Fix it sends (as on Android, ChatActivity.canvasFixPrompt): the browser's message, the line it
    /// names and the line before it when they are short (a syntax slip is often at the end of the line before), and
    /// what to do.
    public static func fixPrompt(html: String, error: String, line: Int) -> String {
        let check = error.hasPrefix(checkPrefix)
        var text = check
            ? "The page runs without a script error but does not draw right. A check of the page found: "
                + String(error.dropFirst(checkPrefix.count).prefix(200))
            : "The page does not run. The browser reports: " + String(error.prefix(200))
        if line > 0 {
            let lines = html.split(separator: "\n", omittingEmptySubsequences: false)
            text += " at line \(line)"
            if line <= lines.count {
                let src = lines[line - 1].trimmingCharacters(in: .whitespaces)
                if !src.isEmpty && src.count <= 160 { text += ": `\(src)`" }
                let before = line >= 2 ? lines[line - 2].trimmingCharacters(in: .whitespaces) : ""
                if !before.isEmpty && before.count <= 160 { text += " (the line before it: `\(before)`)" }
            }
        }
        return text + (check ? ". Find where that value comes from and fix it" : ". Fix this error")
            + ", check the rest of the script for the same kind of mistake, and reply with the full corrected page."
    }

    /// Content-Security-Policy put first in the page: inline script, style and data/blob media only, no network.
    public static let policy = "default-src 'none'; script-src 'unsafe-inline' 'unsafe-eval'; style-src 'unsafe-inline'; "
        + "img-src data: blob:; media-src data: blob:; font-src data:; connect-src 'none'; form-action 'none'"

    /// The page with the policy and a phone viewport first in it, so it cannot load anything from the network. Before
    /// every tag of the page: a policy counts only in the head, and looking for the page's own head found "<header>"
    /// in the body, or a "<head>" in a comment (0.8 review, 27 Dec 2026). WebKit opens the head for it and takes over
    /// what the page's own html and head tags say.
    public static func lockedDown(_ html: String) -> String {
        let meta = "<meta http-equiv=\"Content-Security-Policy\" content=\"\(policy)\">"
            + "<meta name=\"viewport\" content=\"width=device-width, initial-scale=1, maximum-scale=1, user-scalable=no\">"
        // The doctype stays in front, or the page is laid out by the rules of old browsers.
        if let type = html.range(of: "^\\s*(?:<!--[\\s\\S]*?-->\\s*)*<!doctype[^>]*>", options: [.regularExpression, .caseInsensitive]) {
            return html[type] + meta + html[type.upperBound...]
        }
        // A whole page without one is laid out as its writer left it; only a bare piece gets the modern rules.
        return (html.range(of: "<html", options: .caseInsensitive) == nil ? "<!DOCTYPE html>" : "") + meta + html
    }
}
