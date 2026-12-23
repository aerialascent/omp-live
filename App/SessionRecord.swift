import Foundation

/// One small file per running omp, written by omp-live.js.
struct SessionRecord: Decodable {
    struct Question: Decodable {
        var text: String
        var options: [String]
        var multi: Bool
    }
    struct Ask: Decodable {
        var id: String
        var questions: [Question]
    }

    private enum CodingKeys: String, CodingKey {
        case phase, updated, ttl, pid, start, name, model, effort, tokens, guessing, agents, ask, asked
    }

    var session = ""    // The file's name
    var phase: PillAttributes.Phase
    var updated: Double // When the phase or the question last changed
    var ttl: Double     // Seconds, 0 = until something changes
    var pid: Int32      // The omp process
    var start: Double   // When this turn began
    var name: String
    var model: String
    var effort: String
    var tokens: Int     // Written this turn
    var guessing: Bool  // Part of the tokens is an estimate, the reply is still being written
    var agents: Int     // Subagents at work
    var ask: Ask?       // Only if it can be answered with a few buttons
    var asked: Double   // When the question on screen came up, 0 = there is none

    var isLive: Bool {
        if ttl > 0, Date().timeIntervalSince1970 - updated > ttl { return false }
        return kill(pid, 0) == 0 || errno != ESRCH
    }
}
