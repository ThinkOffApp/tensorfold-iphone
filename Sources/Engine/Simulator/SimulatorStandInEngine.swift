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

    func prime() -> TurnStats {
        guard used == 0 else { return TurnStats(rc: 0, contextTokens: used) }
        used = 40
        return TurnStats(rc: 0, promptTokens: 40, contextTokens: used)
    }

    func generate(prompt: String, maxTokens: Int, temperature: Float, onToken: @escaping (String) -> Bool) -> TurnStats {
        let promptTokens = max(1, prompt.count / 4)
        guard used + promptTokens + maxTokens + 1 <= contextLimit else {
            return TurnStats(rc: -1, errorName: "ContextFull")
        }
        let reply = "Simulator stand-in: the model does not run in the Simulator. On an iPhone the answer appears here."
        _ = onToken(reply)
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
