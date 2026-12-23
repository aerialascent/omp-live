import ActivityKit
import AppKit
import os

@MainActor
final class PillController {
    private let home = FileManager.default
        .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appending(path: "OMP Live")
    private var sessions: URL { home.appending(path: "sessions") }
    private var answers: URL { home.appending(path: "answers") }

    private var watchers: [DispatchSourceFileSystemObject] = []
    private var timer: Timer?
    private var activity: Activity<PillAttributes>?
    private var shown: PillAttributes.ContentState?
    private var frame = 0
    private var stopped = false
    private var phases: [String: PillAttributes.Phase]?
    private var settings: PillSettings { SettingsStore.shared.now }
    private var busy = false
    private var again = false
    // The omp process of the chat on the pill, 0 when nothing is shown
    private(set) var shownPid: Int32 = 0
    // After a failed start, how long to hold off and until when
    private var retryWait = 0.0
    private var retryAt = Date.distantPast

    // Answers so far, by question id, because two chats can be asking at once
    private var drafts: [String: Draft] = [:]
    private struct Draft {
        let questions: [SessionRecord.Question]
        var answers: [Answer] = [] { didSet { picked = ticked } }
        var picked: [Int] = [] // Of the question that's up now

        init(_ questions: [SessionRecord.Question]) {
            self.questions = questions
            picked = ticked
        }
        /// What the pill shows of the question that's up now.
        func ask(_ id: String) -> PillAttributes.Ask? {
            guard let question else { return nil }
            let fits = question.fits && !needsOmp
            return .init(id: id, number: answers.count, total: questions.count,
                         text: question.text.short(300), // macOS caps an update at 4 KB
                         options: fits ? question.options.map { $0.short(80) } : [],
                         multi: fits && question.multi, picked: fits ? picked : [],
                         optional: question.optional && !needsOmp, other: fits && question.other)
        }
        /// The pill can't take one of the answers omp needs. omp starts over at the first question,
        /// so it gets all of them. Otherwise you'd click answers for nothing.
        private var needsOmp: Bool { questions.contains { !$0.fits && !$0.optional } }
        var done: Bool { answers.count >= questions.count }
        var question: SessionRecord.Question? { done ? nil : questions[answers.count] }
        var halfway: Bool { !done && !(answers.isEmpty && Set(picked) == Set(ticked)) }
        /// Boxes can be ticked from the start. So can a single choice, but that one still takes a click.
        private var ticked: [Int] { question.map { $0.multi ? $0.picked : [] } ?? [] }
    }
    // Prompts and questions that were already there on the last look
    private var known: Set<String> = []
    // The last time the pill was surely on screen: it had just come up, or someone clicked an answer
    private var seenAt = Date.distantPast
    // The last time the answers on screen were redrawn or replaced
    private var redrawnAt = Date.distantPast

    /// macOS loses a click that lands on an answer right as it's redrawn, and opens the pill's link instead.
    /// That happens about half a second after the update.
    var justRedrewAnswers: Bool { redrawnAt.timeIntervalSinceNow > -1.5 }

    func start() async {
        for folder in [sessions, answers, Click.folder] {
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                     attributes: [.posixPermissions: 0o700])
        }
        SettingsStore.shared.changed = { [weak self] in self?.refresh(beat: false) }
        _ = Click.take() // Clicks from before the app started are too old to count
        for old in Activity<PillAttributes>.activities {
            await old.end(nil, dismissalPolicy: .immediate)
        }
        watchers = [
            watch(sessions) { [weak self] in self?.refresh(beat: false) },
            watch(Click.folder) { [weak self] in
                self?.seenAt = Date()
                for click in Click.take() { self?.answer(ask: click.ask, number: click.number, choice: click.choice) }
            },
        ]
        refresh(beat: false)
    }

    private func watch(_ folder: URL, _ changed: @escaping @MainActor () -> Void) -> DispatchSourceFileSystemObject {
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: open(folder.path, O_EVTONLY),
                                                               eventMask: .write, queue: .main)
        source.setEventHandler { MainActor.assumeIsolated { changed() } }
        source.resume()
        return source
    }

    /// Takes the pill down before the app closes. macOS would keep an empty one up forever.
    func stop() async {
        stopped = true
        timer?.invalidate()
        while busy { try? await Task.sleep(for: .milliseconds(20)) }
        for left in Activity<PillAttributes>.activities {
            await left.end(nil, dismissalPolicy: .immediate)
        }
        log.notice("Closing, pill is down")
    }

    private func refresh(beat: Bool) {
        if stopped { return }
        if busy { again = again || !beat; return }
        busy = true
        Task {
            await sync(beat: beat)
            busy = false
            if again { again = false; refresh(beat: false) }
        }
    }

    /// An omp that was already open during an update still writes its questions the old way.
    /// Those show without buttons.
    private func read(_ data: Data) -> SessionRecord? {
        if let record = try? JSONDecoder().decode(SessionRecord.self, from: data) { return record }
        guard var old = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        old["ask"] = nil
        return (try? JSONSerialization.data(withJSONObject: old))
            .flatMap { try? JSONDecoder().decode(SessionRecord.self, from: $0) }
    }

    /// Every open chat that has something to show.
    private func liveRecords() -> [SessionRecord] {
        let files = (try? FileManager.default.contentsOfDirectory(at: sessions, includingPropertiesForKeys: nil)) ?? []
        var records: [SessionRecord] = []
        for file in files where file.pathExtension == "json" {
            guard let data = try? Data(contentsOf: file) else { continue }
            var found = read(data)
            // Nothing came up, so nothing is waiting. An omp from before an update says this for a reply that ends in "?"
            if found?.phase == .question, found?.asked == 0 { found?.phase = .done }
            if found?.phase == .done { found?.ttl = settings.doneSeconds }
            // If omp crashed or the Mac restarted, another process can have its number by now
            if var record = found, record.isLive, startTime(of: record.pid) < record.updated + 60 {
                record.session = file.deletingPathExtension().lastPathComponent
                records.append(record)
            } else {
                try? FileManager.default.removeItem(at: file)
            }
        }
        return records
    }

    private func rank(_ record: SessionRecord) -> Int {
        switch record.phase { case .done: 0; case .working: 1; case .question: 2 }
    }

    /// Longest running first, finished ones last.
    private func threads(in records: [SessionRecord]) -> [PillAttributes.Thread] {
        records.sorted { (-rank($0), $0.start, $0.session) < (-rank($1), $1.start, $1.session) }.map {
            let seconds = $0.phase == .working ? max(0, Int(Date().timeIntervalSince1970 - $0.start)) : 0
            return .init(name: $0.name, phase: $0.phase, seconds: seconds)
        }
    }

    /// How many chats are working, or 0 if there's just one and the pill can show its time.
    private func chatsWorking(in records: [SessionRecord]) -> Int {
        let working = records.filter { record in
            // Or answered from the pill, and omp is picking it up
            record.phase == .working || record.ask.flatMap { drafts[$0.id] }?.done == true
        }
        guard working.count == 1 else { return working.count }
        // The last one stays a "1" for a moment, so you can see that another one finished
        let justFinished = records.contains {
            $0.phase == .done && $0.updated > working[0].start && Date().timeIntervalSince1970 - $0.updated < 5
        }
        return justFinished ? 1 : 0
    }

    /// Plays a sound when a chat finishes or starts asking, if that's turned on.
    private func playSounds(for records: [SessionRecord]) {
        let old = phases
        phases = Dictionary(records.map { ($0.session, $0.phase) }) { $1 }
        guard let old else { return } // Just launched, nothing changed yet
        let changed = records.filter { old[$0.session] != $0.phase }
        if settings.soundWhenAsked, changed.contains(where: { $0.phase == .question }) {
            log.notice("Sound: needs you")
            NSSound(named: "Ping")?.play()
        } else if settings.soundWhenDone, changed.contains(where: { $0.phase == .done && old[$0.session] != nil }) {
            log.notice("Sound: done")
            NSSound(named: "Glass")?.play()
        }
    }

    private func contentState(for record: SessionRecord, in records: [SessionRecord]) -> PillAttributes.ContentState {
        var state = PillAttributes.ContentState(phase: record.phase, frame: frame, look: settings.look)
        if let ask = record.ask, !ask.questions.isEmpty, settings.answersInPill || drafts[ask.id]?.answers.isEmpty == false {
            let draft = drafts[ask.id] ?? Draft(ask.questions)
            drafts[ask.id] = draft
            state.ask = draft.ask(ask.id)
            if draft.done { state.phase = .working } // Answered, omp is picking it up
        }
        if state.phase == .working {
            state.tokens = record.tokens
            state.guessing = record.guessing
            state.model = record.model
            state.effort = record.effort
            state.agents = record.agents
            if settings.look.rows.contains(.threads) {
                let all = threads(in: records)
                state.threads = Array(all.prefix(5))
                state.moreThreads = all.count - state.threads.count
            }
            state.seconds = max(0, Int(Date().timeIntervalSince1970 - record.start))
            state.chatsWorking = chatsWorking(in: records)
        }
        return state
    }

    /// A new prompt or question in this chat, and the pill may be covered. The menu bar often has room for
    /// one Live Activity and the newest gets it, so music that starts later hides the pill.
    private func shouldComeBack(for record: SessionRecord, in records: [SessionRecord]) -> Bool {
        let prompt = { (record: SessionRecord) in "\(record.session) prompt \(record.start)" }
        let question = { (record: SessionRecord) in "\(record.session) question \(record.asked)" }
        let old = known
        known = Set(records.map(prompt) + records.filter { $0.phase == .question }.map(question))
        switch record.phase {
        case .done: return false
        case .working: if old.contains(prompt(record)) { return false }
        case .question: if old.contains(question(record)) { return false }
        }
        // Coming back closes an open dropdown, so not while someone is using it
        return seenAt.timeIntervalSinceNow < -10
    }

    /// The timer draws new numbers every second, so they aren't worth a redraw in between.
    /// A redraw can swallow the next click, and macOS shows a tick by itself. So new ticks alone
    /// wait until the clicking has stopped, and then get drawn in case the dropdown is opened again.
    private func canWait(_ state: PillAttributes.ContentState, beat: Bool) -> Bool {
        guard var old = shown else { return false }
        if !beat, old.withoutNumbers == state.withoutNumbers { return true }
        old.ask?.picked = state.ask?.picked ?? []
        return old == state && seenAt.timeIntervalSinceNow > -3
    }

    private func answer(ask: String, number: Int, choice: Int) {
        // Ignore a second click on a question that has already moved on
        guard var draft = drafts[ask], number == draft.answers.count, let question = draft.question else { return }
        if choice == AnswerIntent.skip {
            guard question.optional else { return }
            draft.answers.append(Answer(text: question.options.isEmpty ? question.start : ""))
        } else if choice == AnswerIntent.send {
            // A click on a checkbox can get lost, so nothing picked never counts as an answer. That's what Skip is for
            guard question.multi, !draft.picked.isEmpty else { return }
            draft.answers.append(Answer(picks: draft.picked.sorted()))
        } else {
            guard question.options.indices.contains(choice) else { return }
            if question.multi {
                if let index = draft.picked.firstIndex(of: choice) { draft.picked.remove(at: index) } else { draft.picked.append(choice) }
            } else {
                draft.answers.append(Answer(picks: [choice]))
            }
        }
        drafts[ask] = draft
        if draft.done {
            do {
                try JSONEncoder().encode(draft.answers).write(to: answers.appending(path: "\(ask).json"), options: .atomic)
                log.notice("Answered from the pill")
            } catch {
                drafts[ask] = nil // Ask again, omp is still waiting
                log.error("Could not save the answer: \(error.localizedDescription, privacy: .public)")
            }
        }
        refresh(beat: false)
    }

    private func sync(beat: Bool) async {
        let records = liveRecords()
        playSounds(for: records)
        for id in drafts.keys where !records.contains(where: { $0.ask?.id == id }) {
            drafts[id] = nil
            try? FileManager.default.removeItem(at: answers.appending(path: "\(id).json"))
        }
        // A question beats working, working beats done. After that, the newest chat wins,
        // but a question someone is half way through answering stays up.
        let held = { (record: SessionRecord) in record.ask.flatMap { self.drafts[$0.id] }?.halfway == true ? 1 : 0 }
        guard let record = records.max(by: { (rank($0), held($0), $0.updated) < (rank($1), held($1), $1.updated) }) else {
            timer?.invalidate(); timer = nil
            if let activity { await activity.end(nil, dismissalPolicy: .immediate); log.notice("Ended") }
            activity = nil; shown = nil; shownPid = 0
            return
        }
        if timer == nil {
            timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.refresh(beat: true) }
            }
            timer?.tolerance = 0.05
        }
        if record.phase == .working, beat { frame += 1 }

        shownPid = record.pid
        let comeBack = shouldComeBack(for: record, in: records)
        let state = contentState(for: record, in: records).fitted()
        let content = ActivityContent(state: state, staleDate: nil)
        if let activity, activity.activityState == .active, !comeBack {
            guard state != shown, !canWait(state, beat: beat) else { return }
            if shown?.ask != nil { redrawnAt = Date() }
            await activity.update(content)
        } else {
            // Asking while it's turned off can only fail. The timer looks again every second,
            // so the pill comes up by itself once it's on.
            guard ActivityAuthorizationInfo().areActivitiesEnabled, Date() >= retryAt else { shownPid = 0; return }
            guard let started = await startActivity(content) else {
                retryWait = min(max(retryWait * 2, 2), 60)
                retryAt = Date().addingTimeInterval(retryWait)
                shownPid = 0
                return
            }
            retryWait = 0
            let old = activity
            activity = started
            seenAt = Date()
            await old?.end(nil, dismissalPolicy: .immediate) // Only now, so there is no gap
        }
        if shown?.phase != state.phase { log.notice("Phase \(state.phase.rawValue, privacy: .public)") }
        shown = state
    }
}

private extension PillAttributes.ContentState {
    /// What's left when nothing but the counts and times is different.
    var withoutNumbers: Self {
        var state = self
        state.tokens = 0
        state.guessing = false
        state.seconds = 0
        for index in state.threads.indices { state.threads[index].seconds = 0 }
        return state
    }
}

private extension String {
    /// Never cut without showing it.
    func short(_ most: Int) -> String { count > most ? prefix(most - 1) + "…" : self }
}

/// macOS only lets an app start a Live Activity while one of its windows is on screen.
/// A clear 1px panel counts and never takes focus, so show one just for the request.
@MainActor
private func startActivity(_ content: ActivityContent<PillAttributes.ContentState>) async -> Activity<PillAttributes>? {
    let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 1, height: 1),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    panel.isReleasedWhenClosed = false
    panel.backgroundColor = .clear
    panel.ignoresMouseEvents = true
    panel.orderFrontRegardless()
    defer { panel.close() }

    // The system takes a moment to notice the window
    for attempt in 1...20 {
        try? await Task.sleep(for: .milliseconds(50))
        do {
            let activity = try Activity.request(attributes: PillAttributes(), content: content)
            log.notice("Started on try \(attempt)")
            return activity
        } catch ActivityAuthorizationError.visibility {
            continue
        } catch {
            log.error("Could not start: \(String(describing: error), privacy: .public)")
            return nil
        }
    }
    log.error("Could not start: still not visible")
    return nil
}
