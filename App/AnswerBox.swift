import AppKit
import SwiftUI

/// A tiny box for answers the pill can't take. Nobody can type in a Live Activity, and a long list doesn't fit.
/// It opens where you clicked and has one question at a time.
@MainActor
final class AnswerBox: NSObject, NSWindowDelegate {
    struct Item {
        var ask: String
        var number: Int
        var total: Int
        var question: SessionRecord.Question
        var picked: [Int]    // Ticked on the pill so far
        var hasOptions: Bool // False if the pill already shows them, then this is just for typing
    }

    private(set) var item: Item?
    private var panel: Panel?
    private var entry = Entry()
    private var clicks: Any?

    /// The next question takes the place of the one before it.
    func show(_ item: Item, chat: String, look: PillAttributes.Look, send: @escaping (Answer) -> Void) {
        // A second click keeps what you typed
        if self.item?.ask != item.ask || self.item?.number != item.number {
            self.item = item
            entry = Entry(text: item.question.start, picks: Set(item.picked))
            let field = AnswerField(item: item, look: look, entry: entry, send: send,
                                    cancel: { [weak self] in self?.close() },
                                    resize: { [weak self] in self?.fit($0) })
            let host = NSHostingView(rootView: field)
            if let panel { Self.fill(panel, with: host) } else { open(host, options: item.hasOptions) }
            panel?.title = chat // Not on screen, but VoiceOver says it
        }
        panel?.makeKeyAndOrderFront(nil)
        panel?.orderFrontRegardless() // Or it can open behind the app you're in
    }

    func close() { panel?.close() }

    private func open(_ host: NSHostingView<AnswerField>, options: Bool) {
        let size = host.fittingSize
        let panel = Self.make(host)
        // The text field, or the first option, goes right below the mouse
        let mouse = NSEvent.mouseLocation
        let top = options ? mouse.y + 40 : mouse.y + size.height - 31
        panel.setFrame(NSRect(x: mouse.x - size.width / 2, y: top - size.height, width: size.width, height: size.height), display: false)
        panel.delegate = self
        self.panel = panel
        fit(size)
        // Clicking somewhere else closes it, unless you've started on an answer
        clicks = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            MainActor.assumeIsolated { if let self, !self.started { self.close() } }
        }
    }

    private var started: Bool { item.map { entry.text != $0.question.start || entry.picks != Set($0.picked) } ?? false }

    /// Grows downward, and never off the screen.
    private func fit(_ size: CGSize) {
        guard let panel, size.height > 0 else { return }
        var frame = NSRect(x: panel.frame.minX, y: panel.frame.maxY - size.height, width: size.width, height: size.height)
        let middle = NSPoint(x: panel.frame.midX, y: panel.frame.midY)
        let screen = NSScreen.screens.first { $0.frame.contains(middle) }
            ?? NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        if let space = screen?.visibleFrame.insetBy(dx: 8, dy: 8) {
            frame.origin.x = max(space.minX, min(frame.minX, space.maxX - frame.width))
            frame.origin.y = min(max(space.minY, frame.minY), space.maxY - frame.height)
        }
        if frame != panel.frame { panel.setFrame(frame, display: true); panel.invalidateShadow() }
    }

    /// A panel can take the keyboard while your app stays the active one. macOS may refuse to make
    /// this app active after a click on the pill, and your app gets the keyboard back by itself.
    static func make(_ host: NSHostingView<AnswerField>) -> Panel {
        let panel = Panel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        let back = NSVisualEffectView()
        back.material = .popover
        back.state = .active
        back.maskImage = .rounded(AnswerField.corner)
        panel.contentView = back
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
        guard let back = panel.contentView else { return }
        back.subviews.forEach { $0.removeFromSuperview() }
        host.sizingOptions = [] // fit() does it, from the top
        host.frame = back.bounds
        host.autoresizingMask = [.width, .height]
        back.addSubview(host)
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

private extension NSImage {
    static func rounded(_ radius: CGFloat) -> NSImage {
        let side = radius * 2 + 1
        let image = NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            return true
        }
        image.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
        image.resizingMode = .stretch
        return image
    }
}

/// One question and the field for it.
struct AnswerField: View {
    static let corner: CGFloat = 18

    let item: AnswerBox.Item
    let look: PillAttributes.Look
    @Bindable var entry: AnswerBox.Entry
    let send: (Answer) -> Void
    let cancel: () -> Void
    let resize: (CGSize) -> Void
    @FocusState private var focused: Bool

    private var question: SessionRecord.Question { item.question }
    private var list: Bool { item.hasOptions && !question.options.isEmpty }
    private var field: Bool { question.options.isEmpty || question.other }

    private var answer: Answer {
        let blank = entry.text.allSatisfy(\.isWhitespace)
        return Answer(picks: question.multi ? entry.picks.sorted() : [], text: field && !blank ? entry.text : "")
    }
    /// Only an optional text can be sent empty. The rest has Skip for that.
    private var ready: Bool { answer != Answer() || question.optional && question.options.isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                scrolling(150) {
                    Text(question.text)
                        .font(.system(size: 14, weight: .medium))
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                if item.total > 1 {
                    Text("\(item.number + 1) of \(item.total)").font(.system(size: 12)).foregroundStyle(.secondary).monospacedDigit().padding(.top, 2)
                }
            }
            .padding(.horizontal, 3)
            if list {
                scrolling(268) { // Half an option at the end shows there are more
                    VStack(spacing: 5) { ForEach(question.options.indices, id: \.self) { option($0) } }
                }
            }
            if field { input }
            if list, question.multi || question.optional { footer }
        }
        .padding(12)
        .frame(width: 320)
        .fixedSize(horizontal: false, vertical: true)
        .onGeometryChange(for: CGSize.self) { $0.size } action: { resize($0) }
        .frame(maxHeight: .infinity, alignment: .top)
        .overlay { RoundedRectangle(cornerRadius: Self.corner).strokeBorder(.primary.opacity(0.12)) }
        .tint(look.mono ? .primary : .ompViolet)
        .background { // Esc
            Button("", action: cancel).keyboardShortcut(.cancelAction).opacity(0).accessibilityHidden(true)
        }
        .onAppear { focused = field }
    }

    private func submit() { if ready { send(answer) } }

    private var input: some View {
        let hint = !question.hint.isEmpty ? question.hint : list || item.question.other ? "Type your own" : question.optional ? "Optional" : "Type your answer"
        return HStack(alignment: .bottom, spacing: 8) {
            TextField("", text: $entry.text, prompt: Text(hint).foregroundStyle(.gray), axis: .vertical)
                .textFieldStyle(.plain)
                .font(.system(size: 15))
                .lineLimit(1...8)
                .focused($focused)
                .onSubmit(submit)
                .onKeyPress(.return, phases: .down) { press in
                    guard question.long, press.modifiers.contains(.shift) else { return .ignored }
                    NSApp.sendAction(#selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)), to: nil, from: nil)
                    return .handled
                }
                .accessibilityLabel(question.text)
                .padding(.vertical, 2)
            if !(list && question.multi) { // Then it has a Send button below
                Button(action: submit) {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.system(size: 21))
                        .foregroundStyle(ready ? look.accent : AnyShapeStyle(.tertiary))
                }
                .buttonStyle(.plain)
                .disabled(!ready)
                .accessibilityLabel("Send")
            }
        }
        .padding(.leading, 11)
        .padding(.trailing, 7)
        .padding(.vertical, 7)
        .background(.primary.opacity(0.06), in: .rect(cornerRadius: 11))
        .overlay { RoundedRectangle(cornerRadius: 11).strokeBorder(focused ? look.accent : AnyShapeStyle(.primary.opacity(0.12)), lineWidth: 1.5) }
        .help(question.long ? "Shift-Return starts a new line" : "")
    }

    /// One click answers it, or ticks it if you can pick several.
    private func option(_ index: Int) -> some View {
        let on = question.multi && entry.picks.contains(index)
        return Button {
            if question.multi { entry.picks.formSymmetricDifference([index]) } else { send(Answer(picks: [index])) }
        } label: {
            HStack(spacing: 8) {
                Text(question.options[index]).lineLimit(3).multilineTextAlignment(.leading)
                Spacer(minLength: 0)
                if question.multi {
                    Image(systemName: on ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(on ? look.accent : AnyShapeStyle(.secondary))
                }
            }
            .font(.system(size: 14))
            .padding(.horizontal, 11)
            .padding(.vertical, 7)
        }
        .buttonStyle(OptionButton())
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private var footer: some View {
        HStack {
            if question.optional {
                Button("Skip") { send(Answer()) }.buttonStyle(.plain).foregroundStyle(.secondary).padding(.leading, 3)
            }
            Spacer(minLength: 0)
            if question.multi {
                Button(action: submit) {
                    Text("Send")
                        .fontWeight(.medium)
                        .foregroundStyle(look.mono ? AnyShapeStyle(.background) : AnyShapeStyle(.white))
                        .padding(.horizontal, 16)
                        .padding(.vertical, 6)
                        .background(look.accent, in: .capsule)
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.defaultAction)
                .disabled(!ready)
                .opacity(ready ? 1 : 0.4)
            }
        }
        .font(.system(size: 14))
    }

    /// As tall as what's in it, up to a point.
    private func scrolling(_ most: CGFloat, @ViewBuilder content: () -> some View) -> some View {
        ScrollView(content: content)
            .scrollBounceBehavior(.basedOnSize)
            .frame(maxHeight: most)
            .fixedSize(horizontal: false, vertical: true)
    }
}

private struct OptionButton: ButtonStyle {
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(.primary.opacity(configuration.isPressed ? 0.2 : hovered ? 0.13 : 0.07), in: .rect(cornerRadius: 9))
            .contentShape(.rect)
            .onHover { hovered = $0 }
    }
}
