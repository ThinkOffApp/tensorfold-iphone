// Runs a page's script once without a screen, so a slip in it is found and mended before the page opens (16 Dec 2026: the
// Duo's first graph had two missing brackets and drew nothing).
import Foundation
import JavaScriptCore

enum ProgramCheck {
    struct Fault: Equatable {
        /// 1-based, in the whole page.
        var line: Int
        var message: String
        var column = 0
        /// The script could not even be read; nothing of it ran.
        var isSyntax: Bool { message.hasPrefix("SyntaxError") }
    }

    /// The page with the figures put in as `data`, before its own script. That one becomes a function: a browser refuses
    /// a whole script for `const top` or `const name`, names its window has already (16 Dec 2026: a black page), and quietly
    /// ignores `var top = 120`, so that every height was not a number (the same day: a graph without its line).
    static func page(_ html: String, figures: String) -> String {
        let script = "<script>var data=\(points(figures));</script>\n"
        guard let at = html.range(of: "<script[^>]*>", options: [.regularExpression, .caseInsensitive]) else { return html }
        guard let end = html.range(of: "</script>", options: [.caseInsensitive, .backwards], range: at.upperBound..<html.endIndex),
              html.range(of: "<script", options: .caseInsensitive, range: at.upperBound..<html.endIndex) == nil else {
            return html.replacingCharacters(in: at, with: script + html[at])
        }
        return html[..<at.lowerBound] + script + html[at] + "(function(){" + html[at.upperBound..<end.lowerBound] + "\n})();" + html[end.lowerBound...]
    }

    /// The [["25 Nov", 23585.8], ...] part of the figures; "[]" when there is none.
    static func points(_ figures: String) -> String {
        guard let o = try? JSONSerialization.jsonObject(with: Data(figures.utf8)) as? [String: Any], let p = o["points"] as? [[Any]] else { return "[]" }
        // Written out here: JSONSerialization makes 23585.8 into 23585.799999999999.
        return "[" + p.filter { $0.count == 2 }.compactMap { a in
            (a[1] as? NSNumber).map { "[\"\(String(describing: a[0]).filter { $0 != "\"" && $0 != "<" && $0 != "\\" })\",\($0.doubleValue)]" }
        }.joined(separator: ",") + "]"
    }

    /// What the model is told about the figures: the page has them all, so it need not write them again.
    static func summary(_ figures: String) -> String {
        guard let o = try? JSONSerialization.jsonObject(with: Data(figures.utf8)) as? [String: Any], let name = o["name"] as? String,
              let p = o["points"] as? [[Any]], let first = p.first, let last = p.last, p.allSatisfy({ $0.count == 2 }) else { return figures }
        func pair(_ a: [Any]) -> String { "[\"\(a[0])\", \(a[1])]" }
        func value(_ a: [Any]) -> Double { (a[1] as? NSNumber)?.doubleValue ?? 0 }
        let low = p.min { value($0) < value($1) }!, high = p.max { value($0) < value($1) }!
        return "\(name), \(p.count) trading days, first \(pair(first)), last \(pair(last)), lowest \(pair(low)), highest \(pair(high))"
    }

    /// A browser with nothing behind it. Drawing with a missing or impossible number is a mistake: a real one draws nothing then.
    /// Its own names stay inside: a page's `const ctx` next to a `var ctx` here was taken for a mistake.
    private static let browser = """
    (function(g){
    var any=new Proxy(function(){},{get:function(t,k){return k===Symbol.toPrimitive?function(){return 1}:k==='length'?0:any},\
    set:function(){return true},apply:function(){return any}});
    var need={moveTo:2,lineTo:2,arc:5,fillRect:4,strokeRect:4,clearRect:4,rect:4,fillText:3,strokeText:3,quadraticCurveTo:4,bezierCurveTo:6,\
    createLinearGradient:4,roundRect:4};
    function call(k){return function(){var a=arguments,n=need[k]||0,from=/Text$/.test(k)?1:0;
    if(a.length<n)throw new TypeError(k+' needs '+n+' values, it got '+a.length);
    for(var i=from;i<n;i++)if(!isFinite(a[i]))throw new TypeError('value '+(i+1)+' of '+k+' is not a number');
    if(from&&(a[0]===undefined||/undefined|NaN/.test(String(a[0]))))throw new TypeError('the text is '+a[0]);g.__drawn=(g.__drawn||0)+1;return any}}
    var ctx=new Proxy({},{get:function(t,k){return k in t?t[k]:k==='measureText'?function(){return {width:50}}:call(k)},\
    set:function(t,k,v){t[k]=v;return true}});
    var canvas={width:400,height:400,clientWidth:400,clientHeight:400,style:{},getContext:function(){return ctx},addEventListener:function(){},\
    getBoundingClientRect:function(){return {left:0,top:0,width:400,height:400}}},frames=0,nothing=function(){};
    Object.defineProperty(g,'top',{value:g,writable:false,configurable:false});
    g.window=g;g.innerWidth=400;g.innerHeight=400;g.devicePixelRatio=2;g.addEventListener=nothing;
    g.document={getElementById:function(){return canvas},querySelector:function(){return canvas},createElement:function(){return canvas},\
    body:{style:{},appendChild:nothing,clientWidth:400,clientHeight:400},documentElement:{style:{}},addEventListener:nothing};
    g.performance={now:function(){return frames*50}};
    g.requestAnimationFrame=function(f){if(frames++<80)f(frames*50);return frames};
    g.setTimeout=function(f){if(frames++<80)f();return 1};
    g.setInterval=function(f){for(var i=0;i<60;i++)f();return 1};
    g.clearInterval=g.clearTimeout=g.cancelAnimationFrame=nothing;
    })(this);
    """

    /// The first mistake of the page's scripts, or nil when they run. `html` already has its figures in it.
    static func fault(in html: String) -> Fault? {
        guard let js = JSContext() else { return nil }
        var fault: Fault?
        js.evaluateScript(browser)
        js.exceptionHandler = { _, e in
            guard fault == nil else { return }
            var line = Int(e?.forProperty("line")?.toInt32() ?? 0)
            // Thrown by the stand-in browser: the line of the page that called it is further up the stack.
            if let stack = e?.forProperty("stack")?.toString(), let at = stack.range(of: "page.js:") {
                line = Int(stack[at.upperBound...].prefix { $0.isNumber }) ?? line
            }
            fault = Fault(line: line, message: e?.toString() ?? "error", column: Int(e?.forProperty("column")?.toInt32() ?? 0))
        }
        var rest = html.startIndex
        var found = false
        while let open = html.range(of: "<script[^>]*>", options: [.regularExpression, .caseInsensitive], range: rest..<html.endIndex) {
            let close = html.range(of: "</script>", options: .caseInsensitive, range: open.upperBound..<html.endIndex)
            let code = String(html[open.upperBound..<(close?.lowerBound ?? html.endIndex)])
            let before = html[..<open.upperBound].filter { $0 == "\n" }.count
            found = true
            js.evaluateScript(code, withSourceURL: URL(string: "page.js"))
            if var f = fault {
                f.line = before + max(1, f.line)
                return f
            }
            guard let close else { return Fault(line: before + 1, message: "the script never ends") }
            rest = close.upperBound
        }
        guard found else { return Fault(line: 1, message: "the page has no script") }
        return js.objectForKeyedSubscript("__drawn").toInt32() > 0 ? nil : Fault(line: 1, message: "the page draws nothing")
    }

    static func line(_ n: Int, of html: String) -> String? {
        let lines = html.components(separatedBy: "\n")
        return lines.indices.contains(n - 1) ? lines[n - 1] : nil
    }

    static func replacing(line n: Int, of html: String, with new: String) -> String {
        var lines = html.components(separatedBy: "\n")
        guard lines.indices.contains(n - 1) else { return html }
        lines[n - 1] = new
        return lines.joined(separator: "\n")
    }

    /// Puts in the brackets the model left out. It copies its own line back when asked (16 Dec 2026, six times in a row), so
    /// every place in the line is tried, from the end, and one is kept only when the script then gets further.
    static func closingBrackets(in page: String) -> (html: String, added: Int) {
        var html = page
        var added = 0
        while added < 12, let bad = fault(in: html), bad.isSyntax {
            var best: (html: String, fault: Fault)?
            var fixed: String?
            // The mistake can be at the end of the line before the one it is noticed in.
            search: for n in [bad.line, bad.line - 1] {
                guard let text = line(n, of: html), text.count < 400, !text.contains("<") || !text.lowercased().contains("script") else { continue }
                for at in text.indices.reversed() {
                    for bracket in [")", "]", "}"] {
                        let candidate = replacing(line: n, of: html, with: String(text[..<at]) + bracket + String(text[at...]))
                        guard let after = fault(in: candidate) else { fixed = candidate; break search }
                        if further(after, than: best?.fault ?? bad) { best = (candidate, after) }
                    }
                }
            }
            guard let next = fixed ?? best?.html else { break }
            html = next
            added += 1
        }
        return (html, added)
    }

    private static func further(_ a: Fault, than b: Fault) -> Bool {
        if a.isSyntax != b.isSyntax { return !a.isSyntax }
        return a.line != b.line ? a.line > b.line : a.isSyntax && a.column > b.column + 1
    }

    /// The line in the model's answer: in its code block, or the whole answer.
    static func mended(_ reply: String) -> String? {
        let parts = reply.components(separatedBy: "```")
        var code = parts.count > 1 ? parts[1] : reply
        if parts.count > 1, let nl = code.firstIndex(of: "\n"), code[..<nl].allSatisfy({ $0.isLetter }) { code = String(code[code.index(after: nl)...]) }
        code = code.trimmingCharacters(in: CharacterSet(charactersIn: "` \n"))
        return code.isEmpty || code.count > 600 ? nil : code   // its lines stay apart: a // comment would swallow the next one
    }
}
