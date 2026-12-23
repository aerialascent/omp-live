import AppKit
import SwiftUI

/// A tiny box for answers the pill can't take. Nobody can type in a Live Activity, and a long list doesn't fit.
/// It opens where the dropdown was and looks just like it. One question at a time.
@MainActor
final class AnswerBox: NSObject, NSWindowDelegate {
    struct Item {
        var ask: PillAttributes.Ask // What the pill shows of it
        var question: SessionRecord.Question
        var picked: [Int]           // Ticked on the pill so far
    }

    private(set) var item: Item?
    private var panel: Panel?
    private var entry = Entry()
    private var clicks: Any?

    /// The next question takes the place of the one before it.
    func show(_ item: Item, chat: String, look: PillAttributes.Look, send: @escaping (Answer) -> Void) {
        // A second click keeps what you typed
        if self.item?.ask.id != item.ask.id || self.item?.ask.number != item.ask.number {
            self.item = item
            entry = Entry(text: item.question.start, picks: Set(item.picked))
            let state = PillAttributes.ContentState(phase: .question, frame: 0, ask: item.ask, look: look)
            let dropdown = Dropdown.size(state)
            let field = AnswerField(item: item, state: state, width: dropdown.width, entry: entry, send: send,
                                    cancel: { [weak self] in self?.close() },
                                    resize: { [weak self] in self?.fit($0) })
            let host = NSHostingView(rootView: field)
            if let panel { Self.fill(panel, with: host) } else { open(host, over: Self.find(dropdown, for: item.ask)) }
            panel?.title = chat // Not on screen, but VoiceOver says it
        }
        panel?.makeKeyAndOrderFront(nil)
        panel?.orderFrontRegardless() // Or it can open behind the app you're in
    }

    func close() { panel?.close() }

    private func open(_ host: NSHostingView<AnswerField>, over dropdown: NSRect) {
        let panel = Self.make(host)
        panel.setFrame(dropdown, display: false)
        panel.delegate = self
        self.panel = panel
        fit(host.fittingSize)
        // Clicking somewhere else closes it, unless you've started on an answer
        clicks = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            MainActor.assumeIsolated { if let self, !self.started { self.close() } }
        }
    }

    /// Where the dropdown is on screen. It's still fading out when its link gets here, so its window can be found.
    private static func find(_ size: CGSize, for ask: PillAttributes.Ask) -> NSRect {
        let mouse = NSEvent.mouseLocation
        let owners = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.MenuBarAgent").map(\.processIdentifier)
        let window = frames(of: owners)
            .filter { $0.contains(mouse) && $0.width > size.width - 3 && $0.height > size.height - 3 && $0.width < size.width + 200 }
            .min { $0.width * $0.height < $1.width * $1.height }
        let place = place(size, in: window, mouse: mouse, for: ask)
        log.notice("Box at \(place.debugDescription, privacy: .public), dropdown's window \(window?.debugDescription ?? "not found", privacy: .public)")
        return place
    }

    /// The window can have room around the dropdown. The click narrows it down, because it was on the button.
    static func place(_ size: CGSize, in window: NSRect?, mouse: NSPoint, for ask: PillAttributes.Ask) -> NSRect {
        let screen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main
        let middle = window?.midX ?? mouse.x
        let bottom = window.map { $0.midY - size.height / 2 } ?? (screen?.visibleFrame.maxY ?? mouse.y) - 6 - size.height
        // From the dropdown's bottom edge to its button
        let below: CGFloat = !ask.options.isEmpty ? 9 : ask.optional ? 40 : 14
        return NSRect(x: middle - size.width / 2, y: max(mouse.y - below - 31, min(bottom, mouse.y - below)), width: size.width, height: size.height)
    }

    /// The windows these programs have on screen. The list counts from the top, windows from the bottom.
    private static func frames(of owners: [pid_t]) -> [NSRect] {
        let top = NSScreen.screens.first?.frame.maxY ?? 0
        let windows = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[CFString: Any]] ?? []
        return windows.compactMap { window in
            guard let owner = window[kCGWindowOwnerPID] as? pid_t, owners.contains(owner), let bounds = window[kCGWindowBounds] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: bounds) else { return nil }
            return NSRect(x: frame.minX, y: top - frame.maxY, width: frame.width, height: frame.height)
        }
    }

    private var started: Bool { item.map { entry.text != $0.question.start || entry.picks != Set($0.picked) } ?? false }

    /// Grows downward from the middle, and never off the screen.
    private func fit(_ size: CGSize) {
        guard let panel, size.height > 0 else { return }
        var frame = NSRect(x: panel.frame.midX - size.width / 2, y: panel.frame.maxY - size.height, width: size.width, height: size.height)
        let middle = NSPoint(x: panel.frame.midX, y: panel.frame.midY)
        let screen = NSScreen.screens.first { $0.frame.contains(middle) }
            ?? NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        if let space = screen?.visibleFrame.insetBy(dx: 5, dy: 5) {
            frame.origin.x = max(space.minX, min(frame.minX, space.maxX - frame.width))
            frame.origin.y = max(space.minY, frame.minY)
        }
        if frame != panel.frame { panel.setFrame(frame, display: true); panel.invalidateShadow() }
    }

    /// A panel can take the keyboard while your app stays the active one. macOS may refuse to make
    /// this app active after a click on the pill, and your app gets the keyboard back by itself.
    static func make(_ host: NSHostingView<AnswerField>) -> Panel {
        let panel = Panel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        let glass = NSGlassEffectView() // What macOS puts behind the dropdown
        glass.cornerRadius = 24
        panel.contentView = glass
        fill(panel, with: host)
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.level = .statusBar
        panel.isMovableByWindowBackground = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        return panel
    }

    /// A new view for each question, so nothing is left of the one before.
    private static func fill(_ panel: Panel, with host: NSHostingView<AnswerField>) {
        guard let glass = panel.contentView as? NSGlassEffectView else { return }
        host.sizingOptions = [] // fit() does it, from the top
        host.frame = glass.bounds
        host.autoresizingMask = [.width, .height]
        glass.contentView = host
        // SwiftUI only puts the cursor in the field when a window opens, not for the next question
        host.layoutSubtreeIfNeeded()
        if let field = host.firstField { panel.makeFirstResponder(field) }
    }

    /// However it was closed: sent, canceled or answered somewhere else.
    func windowWillClose(_ notification: Notification) {
        if let clicks { NSEvent.removeMonitor(clicks) }
        clicks = nil
        panel = nil
        item = nil
        // Only if a link made this app the active one. The settings window stays in front if it's open
        let open = NSApp.windows.contains { $0.isVisible && $0.canBecomeMain }
        if NSApp.isActive, !open { NSApp.hide(nil) }
    }

    /// Without a title bar, a window normally can't take the keyboard.
    final class Panel: NSPanel {
        override var canBecomeKey: Bool { true }
    }

    /// What's in the box right now.
    @Observable @MainActor
    final class Entry {
        var text: String
        var picks: Set<Int>
        init(text: String = "", picks: Set<Int> = []) { self.text = text; self.picks = picks }
    }
}

private extension NSView {
    var firstField: NSView? { self is NSTextField || self is NSTextView ? self : subviews.lazy.compactMap(\.firstField).first }
}

extension Dropdown {
    static let scale: CGFloat = 0.8

    /// How big macOS draws it: as wide as it likes to be, within limits, then shrunk.
    static func size(_ state: PillAttributes.ContentState) -> CGSize {
        let width = min(max(NSHostingView(rootView: Dropdown(state: state)).fittingSize.width, 260), 408)
        let height = NSHostingView(rootView: Dropdown(state: state).frame(width: width)).fittingSize.height
        return CGSize(width: width * scale, height: height * scale)
    }
}

/// The dropdown's question card, with a field where its button was.
struct AnswerField: View {
    let item: AnswerBox.Item
    let state: PillAttributes.ContentState
    let width: CGFloat
    @Bindable var entry: AnswerBox.Entry
    let send: (Answer) -> Void
    let cancel: () -> Void
    let resize: (CGSize) -> Void
    @FocusState private var focused: Bool

    private let scale = Dropdown.scale
    private var look: PillAttributes.Look { state.look }
    private var question: SessionRecord.Question { item.question }
    private var field: Bool { question.options.isEmpty || question.other }

    private var answer: Answer {
        let blank = entry.text.allSatisfy(\.isWhitespace)
        return Answer(picks: question.multi ? entry.picks.sorted() : [], text: field && !blank ? entry.text : "")
    }
    /// Only an optional text can be sent empty. The rest has Skip for that.
    private var ready: Bool { answer != Answer() || question.optional && question.options.isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: 16 * scale) {
            CardHeader(state: state)
            scrolling(168) {
                Text(question.text)
                    .font(.system(size: 16 * scale))
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.trailing, -2) // So rounding can't start a new line
            }
            VStack(spacing: 8 * scale) {
                if !question.options.isEmpty {
                    // Half an option at the end shows there are more
                    scrolling(item.ask.options.isEmpty ? 277 : .infinity) {
                        VStack(spacing: 8 * scale) { ForEach(question.options.indices, id: \.self) { option($0) } }
                    }
                }
                if field { input }
                if question.multi {
                    Button(action: submit) {
                        Text("Send").frame(maxWidth: .infinity).modifier(AnswerStyle(look: look, filled: true))
                    }
                    .buttonStyle(HoverStyle())
                    .keyboardShortcut(.defaultAction)
                    .disabled(!ready)
                    .opacity(ready ? 1 : 0.5)
                }
                if question.optional {
                    Button { send(Answer()) } label: { Text("Skip").modifier(QuietStyle()) }
                        .buttonStyle(HoverStyle())
                        .padding(.bottom, -7 * scale)
                }
            }
        }
        .padding(.horizontal, 20 * scale)
        .padding(.vertical, 18 * scale)
        .frame(width: width)
        .fixedSize(horizontal: false, vertical: true)
        .onGeometryChange(for: CGSize.self) { $0.size } action: { resize($0) }
        .frame(maxHeight: .infinity, alignment: .top)
        .environment(\.scale, scale)
        .tracking(-0.2) // Small text is normally spaced wider than text that was shrunk
        .tint(look.mono ? .primary : .ompViolet)
        .background { // Esc
            Button("", action: cancel).keyboardShortcut(.cancelAction).opacity(0).accessibilityHidden(true)
        }
        .onAppear { focused = field }
    }

    private func submit() { if ready { send(answer) } }

    /// As big as the button it stands in for, until you type more than a line.
    private var input: some View {
        let hint = !question.hint.isEmpty ? question.hint : question.other ? "Type your own" : "Type your answer"
        return HStack(alignment: .bottom, spacing: 6) {
            TextField("", text: $entry.text, prompt: Text(hint).foregroundStyle(.gray), axis: .vertical)
                .textFieldStyle(.plain)
                .lineLimit(1...8)
                .focused($focused)
                .onSubmit(submit)
                .onKeyPress(.return, phases: .down) { press in
                    guard question.long, press.modifiers.contains(.shift) else { return .ignored }
                    NSApp.sendAction(#selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)), to: nil, from: nil)
                    return .handled
                }
                .accessibilityLabel(question.text)
            if !question.multi { // Then it has a Send button below
                Button(action: submit) {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.system(size: 19))
                        .foregroundStyle(ready ? look.accent : AnyShapeStyle(.tertiary))
                }
                .buttonStyle(.plain)
                .disabled(!ready)
                .accessibilityLabel("Send")
                .frame(width: 19, height: 15) // No taller than the text
                .padding(.trailing, -5)
            }
        }
        .modifier(AnswerStyle(look: look, filled: false))
        .overlay {
            RoundedRectangle(cornerRadius: AnswerStyle.corner * scale)
                .strokeBorder(focused ? look.accent : AnyShapeStyle(.clear), lineWidth: 1.5)
        }
        .help(question.long ? "Shift-Return starts a new line" : "")
    }

    /// One click answers it, or ticks it if you can pick several.
    private func option(_ index: Int) -> some View {
        let on = question.multi && entry.picks.contains(index)
        return Button {
            if question.multi { entry.picks.formSymmetricDifference([index]) } else { send(Answer(picks: [index])) }
        } label: {
            OptionRow(on: on, multi: question.multi, look: look) { Text(question.options[index]).lineLimit(4) }
        }
        .buttonStyle(HoverStyle())
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    /// As tall as what's in it, up to a point.
    private func scrolling(_ most: CGFloat, @ViewBuilder content: () -> some View) -> some View {
        ScrollView(content: content)
            .scrollBounceBehavior(.basedOnSize)
            .frame(maxHeight: most)
            .fixedSize(horizontal: false, vertical: true)
    }
}

private struct HoverStyle: ButtonStyle {
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.6 : hovered ? 0.8 : 1)
            .onHover { hovered = $0 }
    }
}
