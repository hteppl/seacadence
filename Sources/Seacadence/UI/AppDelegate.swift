import AppKit
import SwiftUI

@MainActor
func runApp() {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.setActivationPolicy(.accessory)
    app.delegate = delegate
    withExtendedLifetime(delegate) { app.run() }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSPopoverDelegate {
    private let model = AppModel()
    private let status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let popover = NSPopover()
    private let overlay = Overlay()
    private var window: NSWindow?
    private var refreshTimer: Timer?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.mainMenu = mainMenu()
        status.button?.target = self
        status.button?.action = #selector(togglePanel)
        popover.behavior = .transient
        popover.delegate = self
        model.openWindow = { [weak self] section in self?.openWindow(section) }
        model.mouseOverRecording = { [weak self] in self?.overlay.containsMouse() ?? false }
        model.dictation.phaseChanged = { [weak self] _ in self?.updateStatus() }
        model.launch()
        updateStatus()

        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.sessionDidResignActiveNotification,
                     NSWorkspace.screensDidSleepNotification] {
            center.addObserver(self, selector: #selector(suspend), name: name, object: nil)
        }
        center.addObserver(self, selector: #selector(refresh), name: NSWorkspace.didWakeNotification, object: nil)
        center.addObserver(self, selector: #selector(focusChanged), name: NSWorkspace.didActivateApplicationNotification,
                           object: nil)
        if !model.hasPermissions || CommandLine.arguments.contains("--settings") { openWindow(.settings) }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        openWindow(.settings)
        return true
    }

    func applicationDidBecomeActive(_ notification: Notification) { refresh() }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func applicationWillTerminate(_ notification: Notification) { model.shutDown() }

    @objc private func suspend() { model.suspend() }
    @objc private func refresh() { model.refresh() }
    @objc private func focusChanged(_ notification: Notification) {
        if let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication {
            model.frontApplicationChanged(to: app.processIdentifier)
        }
    }

    private func updateStatus() {
        let listening = model.dictation.phase == .listening
        let image = NSImage(systemSymbolName: listening ? "waveform.circle.fill" : "waveform",
                            accessibilityDescription: listening ? "Seacadence listening" : "Seacadence")
        image?.isTemplate = true
        status.button?.image = image
        status.button?.toolTip = listening ? "Listening · Esc to cancel" : "Seacadence"
        overlay.update(model.dictation)
    }

    @objc private func togglePanel() {
        guard let button = status.button else { return }
        if popover.isShown {
            popover.performClose(nil)
            return
        }
        refresh()
        let controller = NSHostingController(rootView: PanelView(model: model, dictation: model.dictation))
        controller.sizingOptions = .preferredContentSize
        popover.contentViewController = controller
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        controller.view.window?.makeKey()
    }

    func popoverDidClose(_ notification: Notification) { popover.contentViewController = nil }

    private func openWindow(_ section: Section) {
        popover.performClose(nil)
        model.section = section
        refresh()
        if window == nil {
            let frame = NSRect(x: 0, y: 0, width: 660, height: 640)
            let window = NSWindow(contentRect: frame, styleMask: [.titled, .closable, .miniaturizable, .resizable],
                                  backing: .buffered, defer: false)
            window.title = "Seacadence"
            window.isReleasedWhenClosed = false
            window.delegate = self
            let content = NSHostingView(rootView: WindowView(model: model))
            content.sizingOptions = .minSize
            window.contentView = content
            window.center()
            window.setFrameAutosaveName("Seacadence")
            self.window = window
            refreshTimer = Timer.scheduledTimer(timeInterval: 2, target: self, selector: #selector(refresh),
                                                userInfo: nil, repeats: true)
        }
        NSApp.setActivationPolicy(.regular)
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func windowDidResignKey(_ notification: Notification) {
        model.endKeyCapture()
    }

    func windowWillClose(_ notification: Notification) {
        model.endKeyCapture()
        refreshTimer?.invalidate()
        refreshTimer = nil
        window = nil
        NSApp.setActivationPolicy(.accessory)
    }

    private func mainMenu() -> NSMenu {
        let bar = NSMenu()
        let app = NSMenu()
        let edit = NSMenu(title: "Edit")
        app.addItem(withTitle: "Close Window", action: #selector(NSWindow.performClose), keyEquivalent: "w")
        app.addItem(withTitle: "Quit Seacadence", action: #selector(NSApplication.terminate), keyEquivalent: "q")
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll), keyEquivalent: "a")
        for menu in [app, edit] {
            let item = NSMenuItem()
            item.submenu = menu
            bar.addItem(item)
        }
        return bar
    }
}
