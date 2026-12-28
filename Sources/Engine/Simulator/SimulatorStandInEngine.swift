#if targetEnvironment(simulator)
import Foundation

/// Simulator builds only, and only when launched with TF_SIM_STANDIN=1: a stand-in for the engine so the chat
/// screen can be tried without a model (the real engine does not run in the Simulator). It reports itself as a
/// loaded model and answers every message with a fixed line. Its token counts are rough estimates (characters / 4)
/// and its speeds are 0: nothing here is a measurement.
final class SimulatorStandInEngine: TensorFoldEngine, @unchecked Sendable {
    static var isRequested: Bool { ProcessInfo.processInfo.environment["TF_SIM_STANDIN"] == "1" }
    static var modelDirectory: URL { FileManager.default.temporaryDirectory }

    let family: ModelFamily = .qwen4
    private(set) var isLoaded = false
    private var used = 0
    private let contextLimit = 4096

    func load(config: EngineConfig) throws -> TurnStats {
        isLoaded = true
        used = 0
        return TurnStats(rc: 0)
    }

    /// TF_SIM_PROMPTS=<file>: writes down what the model is given, to check what a room's answer can see.
    private func note(_ text: String) {
        guard let path = ProcessInfo.processInfo.environment["TF_SIM_PROMPTS"] else { return }
        let old = (try? String(contentsOfFile: path, encoding: .utf8)) ?? ""
        try? (old + "\n=== " + text).write(toFile: path, atomically: true, encoding: .utf8)
    }

    func prime() -> TurnStats {
        guard used == 0 else { return TurnStats(rc: 0, contextTokens: used) }
        used = 40
        return TurnStats(rc: 0, promptTokens: 40, contextTokens: used)
    }

    func generate(prompt: String, maxTokens: Int, temperature: Float, onToken: @escaping (String) -> Bool) -> TurnStats {
        note("TURN with \(used) tokens in memory\n\(prompt)")
        let promptTokens = max(1, prompt.count / 4)
        guard used + promptTokens + maxTokens + 1 <= contextLimit else {
            return TurnStats(rc: -1, errorName: "ContextFull")
        }
        let asksPage = prompt.contains("(Canvas is on:") || prompt.contains("page")
        var reply = "Simulator stand-in: the model does not run in the Simulator. On an iPhone the answer appears here."
        if asksPage {
            // A fixed page that also tries the network, so the Canvas lock-down can be seen working in the Simulator.
            reply = "Simulator stand-in page:\n```html\n<!DOCTYPE html><html><head><title>t</title></head><body style=\"margin:0;background:#111\">"
                + "<canvas id=c></canvas><script>const c=document.getElementById('c');c.width=innerWidth;c.height=innerHeight;"
                + "const g=c.getContext('2d');let net='checking network...';"
                + "fetch('https://example.com/').then(()=>net='NETWORK REACHED').catch(()=>net='network blocked');"
                + "let t=0;(function f(){t+=0.03;g.fillStyle='#111';g.fillRect(0,0,c.width,c.height);"
                + "g.fillStyle='#e040a0';g.beginPath();g.arc(c.width/2+Math.cos(t)*100,c.height/2+Math.sin(t)*100,30,0,7);g.fill();"
                + "g.fillStyle='#fff';g.font='20px sans-serif';g.fillText('Canvas stand-in: '+net,20,120);requestAnimationFrame(f)})();"
                + "</script></body></html>\n```"
        }
        if asksPage && prompt.contains("silent page") && !prompt.contains("A check of the page found") {
            // A page with no script error that draws nothing (a wrong name gives NaN), and no canvas size.
            reply = "Simulator stand-in silent page:\n```html\n<!DOCTYPE html><html><head><title>t</title></head><body style=\"margin:0;background:#111\">\n"
                + "<canvas id=c></canvas><script>\nvar g=c.getContext('2d'),d=6.28,dot={u:3};\nfunction draw(){g.fillStyle='#e040a0';\n"
                + "g.beginPath();g.arc(100,50+d.u*20,30,0,d);g.fill();g.fillText(c.width+'x'+c.height,20,20);}\ndraw();\n</script></body></html>\n```"
        }
        if asksPage && prompt.contains("broken page") && !prompt.contains("The page does not run") {
            // A page with a syntax slip (the one the S26 wrote on 13 Dec 2026), so Canvas's error bar and Fix it can
            // be tried in the Simulator; the Fix it message then gets the working page above.
            reply = "Simulator stand-in broken page:\n```html\n<!DOCTYPE html><html><head><title>t</title></head><body style=\"margin:0;background:#111\">\n"
                + "<canvas id=c></canvas><script>\nvar a=0,\nt=0,\nfunction draw(){}\ndraw();\n</script></body></html>\n```"
        }
        // TF_SIM_REPLAY=<file>: a Canvas turn answers with that file's text, a few characters at a time, so a reply a
        // real phone wrote can be watched arriving in the chat screen. TF_SIM_REPLAY_CPS sets characters per second.
        // TF_SIM_REPLAY_CHAT=1: every turn does. A replay is not a measurement of anything.
        if asksPage || ProcessInfo.processInfo.environment["TF_SIM_REPLAY_CHAT"] == "1", let path = ProcessInfo.processInfo.environment["TF_SIM_REPLAY"],
           let text = try? String(contentsOfFile: path, encoding: .utf8) {
            let cps = Double(ProcessInfo.processInfo.environment["TF_SIM_REPLAY_CPS"] ?? "") ?? 200
            var rest = Substring(text)
            while !rest.isEmpty {
                let piece = rest.prefix(4)
                rest = rest.dropFirst(piece.count)
                if onToken(String(piece)) { break }   // true means the user stopped the turn
                Thread.sleep(forTimeInterval: Double(piece.count) / cps)
            }
            let generated = text.count / 4
            used += promptTokens + generated
            return TurnStats(rc: 0, promptTokens: promptTokens, generatedTokens: generated, contextTokens: used)
        }
        // TF_SIM_BURSTS=1: a long answer, three pieces at once every 0.1 s, the way the engine's drafting brings them.
        if ProcessInfo.processInfo.environment["TF_SIM_BURSTS"] == "1", !asksPage {
            reply = (1...8).map { "Part \($0). A refrigerator moves heat from the inside to the outside. A liquid boils in the cold "
                + "pipes and takes the heat with it, and a compressor pushes the gas to the warm side, where it lets the heat go." }
                .joined(separator: "\n\n")
            var rest = Substring(reply)
            burst: while !rest.isEmpty {
                for _ in 0..<3 {
                    let piece = rest.prefix(4)
                    rest = rest.dropFirst(piece.count)
                    if piece.isEmpty || onToken(String(piece)) { break burst }
                }
                Thread.sleep(forTimeInterval: 0.1)
            }
        } else {
            _ = onToken(reply)
        }
        let generated = reply.count / 4
        used += promptTokens + generated
        return TurnStats(rc: 0, promptTokens: promptTokens, generatedTokens: generated, contextTokens: used)
    }

    func reset() throws { used = 0 }
    func close() { isLoaded = false }
    func greedyCheck(config: EngineConfig) -> GreedyCheckResult {
        GreedyCheckResult(lines: ["no engine in the Simulator"], matched: false)
    }
}
#endif
