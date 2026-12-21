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
        + "no comments, nothing after the code block. " + HologramCore.rule
        + " Everything else you answer briefly in plain words, without HTML or code."
    /// The same with one question, when Canvas was switched on after the system message was read.
    public static let choiceSuffix = "\n\n(" + standingRule + ")"
    public static let offStatus = "Canvas is off now: no HTML pages unless asked for code"
    /// The model has been given the standing rule in this chat.
    nonisolated(unsafe) public static var ruleGiven = false

    /// The code of a reply that is still being written or done: what is inside its last code block, else nothing.
    public static func codeShown(_ reply: String) -> String {
        guard let open = reply.range(of: "```") else { return "" }
        let rest = reply[open.upperBound...]
        let body = rest.firstIndex(of: "\n").map { rest[rest.index(after: $0)...] } ?? ""
        return String(body.range(of: "```").map { body[..<$0.lowerBound] } ?? body)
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

    /// True when the reply's page block was never closed: the reply limit cut it off, so it may not run.
    public static func isCutOff(_ reply: String) -> Bool {
        guard let found = page(in: reply) else { return false }
        return found.block.upperBound == reply.endIndex && !reply[found.body].hasSuffix("```")
            && !reply[found.block].hasSuffix("```")
    }

    /// The page in a reply: the last ```html block (or the last fenced block that looks like HTML); a block cut off
    /// by the reply limit counts too, so a long page still shows what it has. Nil when there is no page.
    public static func html(in reply: String) -> String? {
        if let found = page(in: reply) { return String(reply[found.body]).trimmingCharacters(in: .whitespacesAndNewlines) }
        let t = reply.trimmingCharacters(in: .whitespacesAndNewlines)
        let l = t.lowercased()
        if looksLikeHTML(t[...]) && (l.hasPrefix("<!doctype") || l.hasPrefix("<html")) { return t }
        return nil
    }

    /// The reply as shown in the chat: the page's code block becomes one line, the text around it stays.
    public static func shownText(_ reply: String) -> String {
        guard let found = page(in: reply) else { return reply }
        let before = reply[..<found.block.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
        let after = reply[found.block.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
        let lines = reply[found.body].split(separator: "\n", omittingEmptySubsequences: false).count
        return [before, "[HTML page, \(lines) lines]", after].filter { !$0.isEmpty }.joined(separator: "\n\n")
    }

    /// Where the last page block is: the whole block, fences included, and its code.
    static func page(in reply: String) -> (block: Range<String.Index>, body: Range<String.Index>)? {
        var best: (Range<String.Index>, Range<String.Index>)?
        var pos = reply.startIndex
        while let open = reply.range(of: "```", range: pos..<reply.endIndex) {
            let lineEnd = reply[open.upperBound...].firstIndex(of: "\n") ?? reply.endIndex
            let lang = reply[open.upperBound..<lineEnd].trimmingCharacters(in: .whitespaces).lowercased()
            let bodyStart = lineEnd < reply.endIndex ? reply.index(after: lineEnd) : lineEnd
            let body: Range<String.Index>, blockEnd: String.Index
            if let close = reply.range(of: "```", range: bodyStart..<reply.endIndex) {
                body = bodyStart..<close.lowerBound
                blockEnd = close.upperBound
            } else {
                body = bodyStart..<reply.endIndex
                blockEnd = reply.endIndex
            }
            pos = blockEnd
            let code = reply[body]
            if (lang == "html" || lang == "htm" || (lang.isEmpty && looksLikeHTML(code)))
                && !code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                best = (open.lowerBound..<blockEnd, body)
            }
        }
        return best.map { (block: $0.0, body: $0.1) }
    }

    static func looksLikeHTML(_ s: Substring) -> Bool {
        let l = s.prefix(400).lowercased()
        return l.contains("<!doctype html") || l.contains("<html") || l.contains("<canvas") || l.contains("<body")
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

    /// The page with the policy and a phone viewport in its head, so it cannot load anything from the network.
    public static func lockedDown(_ html: String) -> String {
        let meta = "<meta http-equiv=\"Content-Security-Policy\" content=\"\(policy)\">"
            + "<meta name=\"viewport\" content=\"width=device-width, initial-scale=1, maximum-scale=1, user-scalable=no\">"
        if let head = html.range(of: "<head[^>]*>", options: [.regularExpression, .caseInsensitive]) {
            return html.replacingCharacters(in: head, with: html[head] + meta)
        }
        if let tag = html.range(of: "<html[^>]*>", options: [.regularExpression, .caseInsensitive]) {
            return html.replacingCharacters(in: tag, with: html[tag] + "<head>" + meta + "</head>")
        }
        return "<!DOCTYPE html><html><head>" + meta + "</head><body>" + html + "</body></html>"
    }
}
