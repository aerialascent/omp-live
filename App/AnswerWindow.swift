import AppKit
import SwiftUI

/// The window for answers that don't fit on the pill, mostly because they have to be typed.
@MainActor
final class AnswerWindow: NSObject, NSWindowDelegate {
    /// The id of the question it's open for, nothing if it's closed.
    private(set) var ask: String?
    private var window: NSWindow?

    /// Shows all questions at once, with the answers given so far filled in.
    func show(_ ask: SessionRecord.Ask, chat: String, answers: [Answer], look: PillAttributes.Look,
              send: @escaping ([Answer]) -> Void) {
        if self.ask != ask.id {
            window?.delegate = nil // The next one takes its place, so the focus stays here
            window?.close()
            // You just clicked the pill, so the mouse is on the right screen
            let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
            let space = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1024, height: 700)
            let form = AnswerForm(entries: zip(ask.questions, answers).map(AnswerForm.Entry.init), look: look,
                                  maxHeight: space.height - 80) { [weak self] answers in
                guard self?.ask == ask.id else { return } // Sent already
                self?.close()
                send(answers)
            } cancel: { [weak self] in self?.close() }
            let window = Self.make(form, title: chat.isEmpty ? "omp" : chat)
            window.setFrameOrigin(NSPoint(x: space.midX - window.frame.width / 2,
                                          y: space.minY + (space.height - window.frame.height) * 0.6))
            window.delegate = self
            self.window = window
            self.ask = ask.id
        }
        window?.makeKeyAndOrderFront(nil)
        window?.orderFrontRegardless() // Or it can open behind the app you're in
    }

    func close() { window?.close() }

    /// A panel can take the keyboard while your app stays the active one. macOS may refuse to make
    /// this app active after a click on the pill, and your app gets the keyboard back by itself.
    static func make(_ form: AnswerForm, title: String) -> NSWindow {
        let window = NSPanel(contentRect: .zero, styleMask: [.titled, .closable, .nonactivatingPanel],
                             backing: .buffered, defer: false)
        let content = NSHostingController(rootView: form)
        window.contentViewController = content
        window.setContentSize(content.view.fittingSize)
        window.initialFirstResponder = content.view // Or "Other" gets the cursor in a form without text fields
        window.title = title
        for button in [NSWindow.ButtonType.miniaturizeButton, .zoomButton] { window.standardWindowButton(button)?.isHidden = true }
        window.hidesOnDeactivate = false
        window.isReleasedWhenClosed = false
        window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        return window
    }

    /// However it was closed: sent, canceled or answered somewhere else.
    func windowWillClose(_ notification: Notification) {
        window = nil
        ask = nil
        // Only if a link made this app the active one. The settings window stays in front if it's open
        let open = NSApp.windows.contains { $0.isVisible && $0.canBecomeMain }
        if NSApp.isActive, !open { NSApp.hide(nil) }
    }
}

/// Every question with its answers below it.
struct AnswerForm: View {
    /// A question and what's been answered so far.
    struct Entry {
        let question: SessionRecord.Question
        var picks: [Int]
        var text: String
        var other: Bool // "Other" is picked

        init(_ question: SessionRecord.Question, _ answer: Answer) {
            self.question = question
            picks = answer.picks
            text = answer.text
            other = !answer.text.isEmpty && (question.multi || answer.picks.isEmpty)
        }

        var typed: Bool { question.options.isEmpty }
        var answer: Answer {
            let blank = text.allSatisfy(\.isWhitespace)
            return Answer(picks: picks.sorted(), text: (typed || other) && !blank ? text : "")
        }
        var ready: Bool { question.optional || answer != Answer() }

        /// Nothing means "Other".
        func isPicked(_ choice: Int?) -> Bool { choice.map(picks.contains) ?? other }

        mutating func pick(_ choice: Int?) {
            let on = !isPicked(choice)
            if !question.multi {
                if !on, !question.optional { return } // Has to have one
                picks = []
                other = false
            }
            guard let choice else { other = on; return }
            if on { picks.append(choice) } else { picks.removeAll { $0 == choice } }
        }

        /// Typing your own answer picks it too.
        mutating func type(_ new: String) {
            guard new != text else { return }
            text = new
            if !typed, !other, !new.isEmpty { pick(nil) }
        }
    }

    @State var entries: [Entry]
    let look: PillAttributes.Look
    let maxHeight: CGFloat
    let send: ([Answer]) -> Void
    let cancel: () -> Void
    @FocusState private var focus: Int?

    private var ready: Bool { entries.allSatisfy(\.ready) }
    private var hasLong: Bool { entries.contains { $0.typed && $0.question.long } }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    HStack(spacing: 11) {
                        Logo(state: .init(phase: .question, frame: 0, look: look), size: 26)
                        Text(entries.count == 1 ? "omp has a question" : "omp has \(entries.count) questions")
                            .font(.system(size: 17, weight: .semibold))
                    }
                    ForEach(entries.indices, id: \.self) { question($0) }
                }
                .padding(24)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollIndicatorsFlash(onAppear: true)
            Divider()
            footer
        }
        .tint(look.mono ? .primary : .ompViolet)
        .frame(width: 460)
        .frame(maxHeight: maxHeight)
        .fixedSize(horizontal: false, vertical: true)
        .onSubmit(submit) // Return in a text field
        .onAppear {
            focus = entries.firstIndex { $0.typed && $0.text.isEmpty } ?? entries.firstIndex(where: \.typed)
        }
    }

    private var footer: some View {
        HStack(spacing: 10) {
            if hasLong { Text("⌘↩ to send").font(.callout).foregroundStyle(.secondary).accessibilityHidden(true) }
            Spacer()
            Button("Cancel", action: cancel)
                .buttonStyle(FormButton(look: look, filled: false))
                .keyboardShortcut(.cancelAction)
            Button("Send", action: submit)
                .buttonStyle(FormButton(look: look, filled: true))
                .keyboardShortcut(.defaultAction)
                .disabled(!ready)
                .background { // In a long text, Return starts a new line
                    Button("", action: submit).keyboardShortcut(.return, modifiers: .command)
                        .disabled(!ready).opacity(0).accessibilityHidden(true)
                }
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 16)
    }

    private func submit() { if ready { send(entries.map(\.answer)) } }

    private func question(_ index: Int) -> some View {
        let question = entries[index].question
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text(question.text)
                    .font(.system(size: 15, weight: .medium))
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if question.optional { Text("Optional").font(.system(size: 13)).foregroundStyle(.secondary) }
            }
            if question.options.isEmpty {
                field(index)
            } else if question.options.count > 6, !question.multi {
                menu(index)
            } else {
                list(index)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(question.text)
    }

    @ViewBuilder private func field(_ index: Int) -> some View {
        let question = entries[index].question
        Group {
            if question.long {
                TextEditor(text: text(index))
                    .scrollContentBackground(.hidden)
                    .padding(.horizontal, -5) // Its text starts a bit to the right
                    .frame(height: entries.count == 1 ? 200 : 100)
                    .overlay(alignment: .topLeading) {
                        if entries[index].text.isEmpty {
                            Text(question.hint).foregroundStyle(.gray).allowsHitTesting(false).accessibilityHidden(true)
                        }
                    }
                    .onKeyPress(.tab) { NSApp.currentEvent?.window?.selectNextKeyView(nil); return .handled }
            } else {
                TextField("", text: text(index), prompt: Text(question.hint).foregroundStyle(.gray)).textFieldStyle(.plain)
            }
        }
        .focused($focus, equals: index)
        .accessibilityLabel(question.text)
        .modifier(Box(look: look, focused: focus == index))
    }

    private func list(_ index: Int) -> some View {
        let question = entries[index].question
        return VStack(spacing: 0) {
            ForEach(question.options.indices, id: \.self) { choice in
                row(index, choice, question.options[choice])
            }
            if question.other {
                HStack(spacing: 0) {
                    row(index, nil, "Other").fixedSize()
                    otherField(index).padding(.trailing, 14)
                }
            }
        }
        .padding(.vertical, 5)
        .background(.primary.opacity(0.05), in: .rect(cornerRadius: 11))
    }

    private func row(_ index: Int, _ choice: Int?, _ label: String) -> some View {
        let entry = entries[index]
        let on = entry.isPicked(choice)
        let mark = entry.question.multi ? (on ? "checkmark.square.fill" : "square") : (on ? "largecircle.fill.circle" : "circle")
        return Button {
            entries[index].pick(choice)
            if choice == nil, entries[index].other { focus = index }
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Image(systemName: mark)
                    .foregroundStyle(on ? look.accent : AnyShapeStyle(.secondary))
                    .frame(width: 16)
                Text(label).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .font(.system(size: 15))
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? [.isToggle, .isSelected] : .isToggle)
    }

    private func otherField(_ index: Int) -> some View {
        TextField("", text: text(index), prompt: Text("Type your own").foregroundStyle(.gray))
            .textFieldStyle(.plain)
            .font(.system(size: 15))
            .focused($focus, equals: index)
            .accessibilityLabel("Other")
    }

    /// For long lists of options.
    private func menu(_ index: Int) -> some View {
        let question = entries[index].question
        return VStack(spacing: 8) {
            Picker(question.text, selection: choice(index)) {
                if question.optional || entries[index].picks.isEmpty { Text("Choose…").tag(Choice.none) }
                ForEach(question.options.indices, id: \.self) { Text(question.options[$0]).tag(Choice.option($0)) }
                if question.other {
                    Divider()
                    Text("Other").tag(Choice.other)
                }
            }
            .labelsHidden()
            .controlSize(.extraLarge)
            .buttonSizing(.flexible)
            if entries[index].other { otherField(index).modifier(Box(look: look, focused: focus == index)) }
        }
    }

    private enum Choice: Hashable { case none, option(Int), other }

    private func choice(_ index: Int) -> Binding<Choice> {
        Binding {
            entries[index].other ? .other : entries[index].picks.first.map(Choice.option) ?? .none
        } set: { new in
            entries[index].picks = []
            entries[index].other = new == .other
            if case .option(let choice) = new { entries[index].picks = [choice] }
            if new == .other { focus = index }
        }
    }

    private func text(_ index: Int) -> Binding<String> {
        Binding { entries[index].text } set: { entries[index].type($0) }
    }
}

/// What a text field sits in.
private struct Box: ViewModifier {
    var look: PillAttributes.Look
    var focused: Bool

    func body(content: Content) -> some View {
        content
            .font(.system(size: 15))
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(.primary.opacity(0.05), in: .rect(cornerRadius: 11))
            .overlay {
                RoundedRectangle(cornerRadius: 11)
                    .strokeBorder(focused ? look.accent : AnyShapeStyle(.primary.opacity(0.12)), lineWidth: focused ? 2 : 1)
            }
    }
}

private struct FormButton: ButtonStyle {
    var look: PillAttributes.Look
    var filled: Bool
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .frame(minWidth: 60)
            .modifier(AnswerStyle(look: look, filled: filled && enabled))
            .opacity(!enabled ? 0.5 : configuration.isPressed ? 0.7 : 1)
    }
}
