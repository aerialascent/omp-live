import AppIntents
import SwiftUI

extension Color {
    /// The three colors omp paints its logo with.
    static let ompPink = Color(red: 248 / 255, green: 79 / 255, blue: 204 / 255)
    static let ompViolet = Color(red: 147 / 255, green: 98 / 255, blue: 244 / 255)
    static let ompCyan = Color(red: 0, green: 219 / 255, blue: 228 / 255)
}

extension EnvironmentValues {
    /// macOS shrinks the dropdown by itself. The answer box uses the same parts, and has to do it here.
    @Entry var scale: CGFloat = 1
}

extension PillAttributes.Look {
    /// For the logo, painted like omp's own.
    var logo: AnyShapeStyle { paint([.ompPink, .ompViolet, .ompCyan]) }
    /// For icons and buttons. No cyan, it's hard to see on white.
    var accent: AnyShapeStyle { paint([.ompPink, .ompViolet]) }

    private func paint(_ colors: [Color]) -> AnyShapeStyle {
        mono ? AnyShapeStyle(.primary) : AnyShapeStyle(LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing))
    }
}

extension PillAttributes.ContentState {
    var title: String {
        switch phase {
        case .working: return "Working"
        case .done: return "Done"
        case .question:
            guard let ask, ask.total > 1 else { return "Needs you" }
            return "Question \(ask.number + 1) of \(ask.total)"
        }
    }

    var time: String { Self.clock(seconds) }

    static func clock(_ seconds: Int) -> String {
        seconds >= 3600
            ? String(format: "%d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60)
            : String(format: "%d:%02d", seconds / 60, seconds % 60)
    }

    var tokenCount: String {
        let count = switch tokens {
        case 1_000_000...: String(format: "%.2fM", Double(tokens) / 1_000_000)
        case 1000...: String(format: "%.1fk", Double(tokens) / 1000)
        default: "\(tokens)"
        }
        return (guessing ? "~" : "") + count
    }
}

/// macOS draws this at 80% in a 30pt tall pill with 3.75pt margins, so 22 is the most that fits.
struct PillFace: View {
    let state: PillAttributes.ContentState

    var body: some View {
        HStack(spacing: 15) {
            Logo(state: state, size: 14)
            StatusMark(state: state, size: 16)
        }
        .padding(.leading, 11)
        .padding(.trailing, 15.5) // macOS adds its own margin on the left only
    }
}

struct Dropdown: View {
    let state: PillAttributes.ContentState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Changes when something else should be on screen, like the next question.
    private var screen: String {
        state.phase.rawValue + (state.ask.map { " \($0.id) \($0.number)" } ?? "")
    }

    var body: some View {
        VStack(spacing: 11) {
            ZStack(alignment: .top) { // On top of each other, so one fades into the next in place
                if state.phase == .working {
                    Dashboard(state: state).transition(.opacity)
                } else {
                    Card(state: state).id(screen).transition(.opacity)
                }
            }
            if state.ask == nil { // Answers get the space to themselves
                Divider().padding(.leading, 38)
                SettingsRow()
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 18)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: screen)
    }
}

/// Opens the settings window. Laid out like the dashboard's lines, but quieter.
struct SettingsRow: View {
    var body: some View {
        Link(destination: URL(string: "omplive://settings")!) {
            HStack(spacing: 12) {
                Image(systemName: "gearshape.fill").font(.system(size: 17, weight: .medium)).frame(width: 26, height: 26)
                Text("Settings").font(.system(size: 15))
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.system(size: 12, weight: .semibold)).opacity(0.7)
            }
            .foregroundStyle(.secondary)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }
}

/// What omp is up to, one line each. The settings pick which lines show.
struct Dashboard: View {
    let state: PillAttributes.ContentState
    private let iconWidth: CGFloat = 26
    private let gap: CGFloat = 12

    private var rows: [PillAttributes.Look.Row] {
        PillAttributes.Look.Row.allCases.filter {
            guard state.look.rows.contains($0) else { return false }
            switch $0 {
            case .agents: return state.agents > 0
            case .threads: return !state.threads.isEmpty
            default: return true
            }
        }
    }

    var body: some View {
        VStack(spacing: 11) {
            if rows.isEmpty { row("Working", value: "") { Logo(state: state, size: 17) } }
            ForEach(Array(rows.enumerated()), id: \.element) { index, row in
                if index > 0 { Divider().padding(.leading, iconWidth + gap) }
                content(of: row)
            }
        }
    }

    @ViewBuilder private func content(of row: PillAttributes.Look.Row) -> some View {
        switch row {
        case .model:
            self.row("Model", value: state.model.isEmpty ? "omp" : state.model,
                     footer: state.look.effort ? state.effort : "") { Logo(state: state, size: 17) }
        case .tokens: self.row("Tokens", value: state.tokenCount) { symbol("dollarsign.circle.fill") }
        case .agents: self.row("Subagents", value: "\(state.agents)") { symbol("person.2.fill") }
        case .time: self.row("Time", value: state.time) { symbol("stopwatch.fill") }
        case .threads: threads
        }
    }

    private func symbol(_ name: String) -> some View {
        Image(systemName: name).font(.system(size: 18, weight: .medium)).foregroundStyle(state.look.accent)
    }

    private func row(_ label: String, value: String, footer: String = "",
                     @ViewBuilder icon: () -> some View) -> some View {
        HStack(spacing: gap) {
            icon().frame(width: iconWidth, height: 26).accessibilityHidden(true)
            Text(label).font(.system(size: 15)).foregroundStyle(.secondary)
            Spacer(minLength: 0)
            VStack(alignment: .trailing, spacing: 0) {
                Text(value).font(.system(size: 18, weight: .semibold))
                if !footer.isEmpty {
                    Text(footer).font(.system(size: 10.5)).foregroundStyle(.secondary)
                }
            }
            .layoutPriority(1)
        }
        .monospacedDigit()
        .lineLimit(1)
    }

    /// A plain list of the open chats.
    private var threads: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("Threads").font(.system(size: 15)).foregroundStyle(.secondary).padding(.bottom, 1)
            ForEach(Array(state.threads.enumerated()), id: \.offset) { _, thread in
                HStack(spacing: gap) {
                    Text(thread.name)
                    Spacer(minLength: 0)
                    Text(status(of: thread)).foregroundStyle(.secondary).layoutPriority(1)
                }
            }
            if state.moreThreads > 0 {
                Text("+\(state.moreThreads) more").foregroundStyle(.secondary)
            }
        }
        .font(.system(size: 14))
        .monospacedDigit()
        .lineLimit(1)
        .padding(.leading, iconWidth + gap)
    }

    private func status(of thread: PillAttributes.Thread) -> String {
        switch thread.phase {
        case .working: PillAttributes.ContentState.clock(thread.seconds)
        case .done: "Done"
        case .question: "Needs you"
        }
    }
}

/// Done, or a question with its answers.
struct Card: View {
    let state: PillAttributes.ContentState
    /// Lines the logo up with the icon in the Settings row, or with the answers if there are any.
    private var column: CGFloat? { state.ask == nil ? 26 : nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            CardHeader(state: state, column: column)
            if let ask = state.ask {
                Text(ask.text)
                    .font(.system(size: 16))
                    .lineLimit(ask.options.isEmpty ? 6 : nil) // The box shows all of it
                    .fixedSize(horizontal: false, vertical: true)
                VStack(spacing: 8) {
                    if ask.options.isEmpty {
                        // Nobody can type in a Live Activity, so the app puts a box in its place that looks the same
                        Link(destination: box(for: ask)) {
                            Text(ask.typed ? "Type your answer" : "Choose an answer")
                                .frame(maxWidth: .infinity)
                                .modifier(AnswerStyle(look: state.look, filled: true))
                        }
                        .buttonStyle(.plain)
                    }
                    ForEach(Array(ask.options.enumerated()), id: \.offset) { index, option in
                        Toggle(isOn: ask.picked.contains(index),
                               intent: AnswerIntent(ask: ask.id, number: ask.number, choice: index)) { Text(option) }
                            .toggleStyle(OptionStyle(multi: ask.multi, look: state.look))
                    }
                    if ask.multi {
                        // Stays clickable with nothing picked yet, so a quick pick and send both count
                        Toggle(isOn: false,
                               intent: AnswerIntent(ask: ask.id, number: ask.number, choice: AnswerIntent.send)) { Text("Send") }
                            .toggleStyle(SendStyle(look: state.look))
                    }
                    let skip = ask.optional && (ask.multi || ask.options.isEmpty)
                    if ask.other || skip {
                        HStack(spacing: 0) {
                            if ask.other {
                                Link(destination: box(for: ask)) { Text("Type your own").modifier(QuietStyle()) }
                                    .buttonStyle(.plain)
                            }
                            if skip {
                                Toggle(isOn: false,
                                       intent: AnswerIntent(ask: ask.id, number: ask.number, choice: AnswerIntent.skip)) { Text("Skip") }
                                    .toggleStyle(SkipStyle())
                            }
                        }
                        .padding(.bottom, -7) // The dropdown's edge already leaves room below
                    }
                }
            } else if state.phase == .question {
                Text("Click to answer in omp").font(.system(size: 15)).foregroundStyle(.secondary).padding(.leading, 38)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func box(for ask: PillAttributes.Ask) -> URL { URL(string: "omplive://answer")!.appending(path: ask.id) }
}

struct CardHeader: View {
    let state: PillAttributes.ContentState
    var column: CGFloat?
    @Environment(\.scale) private var scale

    var body: some View {
        HStack(spacing: 12 * scale) {
            Logo(state: state, size: 18 * scale)
                .frame(width: column, height: column)
            Text(state.title).font(.system(size: 17 * scale, weight: .semibold)).lineLimit(1)
            Spacer(minLength: 8 * scale)
            StatusMark(state: state, size: 21 * scale)
        }
    }
}

/// One answer. These are toggles because macOS flips a toggle the moment it's clicked,
/// while a button only changes once the whole dropdown is redrawn.
struct OptionStyle: ToggleStyle {
    var multi: Bool
    var look: PillAttributes.Look

    func makeBody(configuration: Configuration) -> some View {
        OptionRow(on: configuration.isOn, multi: multi, look: look) { configuration.label.lineLimit(2) }
    }
}

struct OptionRow<Label: View>: View {
    var on: Bool
    var multi: Bool
    var look: PillAttributes.Look
    @ViewBuilder var label: Label
    @Environment(\.scale) private var scale

    var body: some View {
        HStack(spacing: 8 * scale) {
            label.multilineTextAlignment(.leading)
            Spacer(minLength: 8 * scale)
            Image(systemName: on ? "checkmark.circle.fill" : "circle").opacity(multi || on ? 1 : 0)
        }
        .modifier(AnswerStyle(look: look, filled: on && !multi))
    }
}

struct SendStyle: ToggleStyle {
    var look: PillAttributes.Look

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .frame(maxWidth: .infinity)
            .modifier(AnswerStyle(look: look, filled: true))
            .opacity(configuration.isOn ? 0.5 : 1)
    }
}

struct SkipStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.modifier(QuietStyle()).opacity(configuration.isOn ? 0.5 : 1)
    }
}

/// Just the word, so it doesn't compete with the buttons above it.
struct QuietStyle: ViewModifier {
    @Environment(\.scale) private var scale

    func body(content: Content) -> some View {
        content
            .font(.system(size: 14 * scale))
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 7 * scale)
            .contentShape(.rect)
    }
}

struct AnswerStyle: ViewModifier {
    var look: PillAttributes.Look
    var filled: Bool
    static let corner: CGFloat = 11
    @Environment(\.colorScheme) private var scheme
    @Environment(\.scale) private var scale

    func body(content: Content) -> some View {
        content
            .font(.system(size: 15 * scale, weight: .medium))
            .padding(.horizontal, 14 * scale)
            .padding(.vertical, 10 * scale)
            .foregroundStyle(!filled ? .primary : look.mono && scheme == .dark ? Color.black : .white)
            .background(filled ? look.accent : AnyShapeStyle(.primary.opacity(0.1)), in: .rect(cornerRadius: Self.corner * scale))
            .contentShape(.rect)
    }
}

/// omp's pi sign, measured from the picture at the top of its readme.
struct OmpMark: Shape {
    static let size = CGSize(width: 178, height: 170)

    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.addRect(CGRect(x: 0, y: 0, width: 178, height: 36))
        path.addRect(CGRect(x: 24, y: 36, width: 36, height: 90))
        path.addRect(CGRect(x: 97, y: 36, width: 36, height: 134))
        return path.applying(CGAffineTransform(translationX: rect.minX, y: rect.minY)
            .scaledBy(x: rect.width / Self.size.width, y: rect.height / Self.size.height))
    }
}

/// The omp logo. It never turns, it just breathes a little while working.
struct Logo: View {
    let state: PillAttributes.ContentState
    var size: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let small = state.look.pulse && state.phase == .working && !state.frame.isMultiple(of: 2)
        OmpMark()
            .fill(state.look.logo)
            .aspectRatio(OmpMark.size, contentMode: .fit)
            .frame(width: size, height: size)
            .scaleEffect(small ? 0.88 : 1)
            .animation(reduceMotion ? nil : .easeInOut(duration: 1), value: small)
            .accessibilityHidden(true)
    }
}

/// Spinner (or the time) while working, then a check mark or a question mark.
struct StatusMark: View {
    let state: PillAttributes.ContentState
    var size: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            switch state.phase {
            case .working where state.look.timeInPill:
                Text(state.time)
                    .font(.system(size: size * 0.94, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(state.look.accent)
                    .fixedSize()
                    .transition(.opacity)
            case .working:
                Circle()
                    .trim(from: 0, to: 0.7)
                    .stroke(state.look.accent, style: StrokeStyle(lineWidth: size * 0.13, lineCap: .round))
                    .padding(size * 0.12)
                    .frame(width: size, height: size)
                    // Under half a turn per beat, so the system always spins it the right way
                    .rotationEffect(.degrees(Double(state.frame) * 150))
                    .animation(reduceMotion ? nil : .linear(duration: 1), value: state.frame)
                    .transition(.opacity)
            case .done: symbol("checkmark")
            case .question: symbol("questionmark")
            }
        }
        .frame(minWidth: size)
        .frame(height: size)
        .animation(.spring(duration: 0.25), value: state.phase)
        .accessibilityElement()
        .accessibilityLabel(state.title)
    }

    private func symbol(_ name: String) -> some View {
        Image(systemName: name)
            .font(.system(size: size * 0.82, weight: .bold))
            .foregroundStyle(state.look.accent)
            .transition(.scale.combined(with: .opacity))
    }
}
