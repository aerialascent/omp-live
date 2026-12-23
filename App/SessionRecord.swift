import Foundation

/// One small file per running omp, written by omp-live.js.
struct SessionRecord: Decodable {
    struct Question: Decodable {
        var text: String
        var options: [String] // Empty if the answer has to be typed
        var multi: Bool
        var picked: [Int]     // Options that are ticked from the start
        var other: Bool       // You can also type an answer that isn't in the options
        var optional: Bool    // Can be left empty
        var start: String     // Text that's already in the field, for when it's skipped

        /// The pill has buttons for up to six options, and nobody can type in it.
        var fits: Bool { (1...6).contains(options.count) }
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
    var ask: Ask?       // Only if omp takes an answer from outside the terminal
    var asked: Double   // When the question on screen came up, 0 = there is none

    var isLive: Bool {
        if ttl > 0, Date().timeIntervalSince1970 - updated > ttl { return false }
        return kill(pid, 0) == 0 || errno != ESRCH
    }
}

/// The answer to one question. omp-live.js reads a list of these.
struct Answer: Codable, Equatable {
    var picks: [Int] = []
    var text = "" // What was already in the field, if you skip one you'd have to type
}
