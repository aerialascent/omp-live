import AppKit
import SwiftUI

@MainActor
final class SettingsWindow: NSObject, NSWindowDelegate {
    private var window: NSWindow?

    func show() {
        if window == nil {
            let window = Self.make(.shared)
            window.delegate = self
            window.center()
            self.window = window
        }
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
        window?.orderFrontRegardless() // Or it can open behind the app you're in
    }

    static func make(_ store: SettingsStore) -> NSWindow {
        let tabs = NSTabViewController()
        tabs.tabStyle = .toolbar
        tabs.canPropagateSelectedChildViewControllerTitle = false // Keep the window's own title
        for page in SettingsPage.allCases {
            let controller = NSHostingController(rootView: SettingsView(store: store, page: page))
            controller.preferredContentSize = SettingsView.size
            let tab = NSTabViewItem(viewController: controller)
            tab.label = page.rawValue
            tab.image = NSImage(systemSymbolName: page.icon, accessibilityDescription: nil)
            tabs.addTabViewItem(tab)
        }
        let window = NSWindow(contentViewController: tabs)
        window.title = "OMP Live Settings"
        window.styleMask = [.titled, .closable, .miniaturizable]
        window.toolbarStyle = .preference
        window.isReleasedWhenClosed = false
        window.setContentSize(SettingsView.size) // The tabs start out at a size of their own
        return window
    }

    /// Let go of it, or the preview keeps animating behind the scenes.
    func windowWillClose(_ notification: Notification) { window = nil }

    /// An app without a Dock icon still needs a menu for Cmd+W, Cmd+Q and shortcuts like Cmd+V to work.
    static func menu() -> NSMenu {
        let menu = NSMenu()
        func add(_ title: String, _ items: [(String, Selector, String)]) {
            let submenu = NSMenu(title: title), item = NSMenuItem()
            for (title, action, key) in items { submenu.addItem(withTitle: title, action: action, keyEquivalent: key) }
            item.submenu = submenu
            menu.addItem(item)
        }
        add("OMP Live", [("Close Window", #selector(NSWindow.performClose(_:)), "w"),
                         ("Quit OMP Live", #selector(NSApplication.terminate(_:)), "q")])
        add("Edit", [("Undo", Selector(("undo:")), "z"),
                     ("Redo", Selector(("redo:")), "Z"), // The capital stands for Shift
                     ("Cut", #selector(NSText.cut(_:)), "x"),
                     ("Copy", #selector(NSText.copy(_:)), "c"),
                     ("Paste", #selector(NSText.paste(_:)), "v"),
                     ("Select All", #selector(NSText.selectAll(_:)), "a")])
        return menu
    }
}
