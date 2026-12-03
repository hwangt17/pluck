import AppKit
import Carbon
import SwiftUI

/// The panel a left click on the menu bar hen opens: hangs under the icon, takes keys without
/// activating Pluck (so the app you were in stays the paste target), and closes on Esc, on a click
/// elsewhere, or when it loses focus.
final class MenuPanelController: NSObject, NSWindowDelegate {
    /// ↩ in the panel: paste the last entry.
    var onReturn: () -> Void = {}
    /// ⌘, in the panel.
    var onSettings: () -> Void = {}
    /// After the panel closed, for whatever reason.
    var onClose: () -> Void = {}

    private let panel = MenuPanelWindow()
    private let hosting = NSHostingView(rootView: PanelView(model: PanelModel(historyPaused: false, screenAccess: true, last: nil,
                                                                                  historyCount: 0, todayCount: 0, keys: [:])))
    private var outsideClicks: Any?
    private weak var anchorButton: NSStatusBarButton?
    private var closedAt = Date.distantPast

    override init() {
        super.init()
        panel.contentView = hosting
        panel.delegate = self
        panel.onKey = { [weak self] key in
            guard let self else { return false }
            switch key {
            case .escape: self.close(); return true
            case .returnKey: self.onReturn(); return true
            case .settings: self.onSettings(); return true
            }
        }
    }

    var isVisible: Bool { panel.isVisible }

    /// Opens the panel, or closes it when it's open. A click on the icon that itself closed the
    /// panel (by taking focus from it) doesn't reopen it.
    func toggle(model: PanelModel, actions: PanelActions, under button: NSStatusBarButton?) {
        if panel.isVisible { close(); return }
        if Date().timeIntervalSince(closedAt) < 0.25 { return }
        show(model: model, actions: actions, under: button)
    }

    func show(model: PanelModel, actions: PanelActions, under button: NSStatusBarButton?) {
        hosting.rootView = PanelView(model: model, actions: actions)
        anchorButton = button
        layout()
        panel.makeKeyAndOrderFront(nil)
        panel.invalidateShadow()
        button?.highlight(true)
        if outsideClicks == nil {
            outsideClicks = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
                self?.close()
            }
        }
    }

    /// Redraws an open panel (after Pause, for example) without moving it.
    func update(model: PanelModel, actions: PanelActions) {
        guard panel.isVisible else { return }
        hosting.rootView = PanelView(model: model, actions: actions)
        layout()
    }

    func close() {
        guard panel.isVisible else { return }
        panel.orderOut(nil)
        closedAt = Date()
        anchorButton?.highlight(false)
        if let outsideClicks { NSEvent.removeMonitor(outsideClicks) }
        outsideClicks = nil
        onClose()
    }

    func windowDidResignKey(_ notification: Notification) { close() }

    private func layout() {
        // The panel sets its own size. A hosting view that also sizes the window can loop until AppKit
        // aborts (crash 3 Dec 18:17), so measure with a detached copy and switch the live one's sizing off.
        hosting.sizingOptions = []
        let size = measuredSize(hosting.rootView)
        var anchor: NSRect?
        var screen = NSScreen.main ?? NSScreen.screens[0]
        if let button = anchorButton, let window = button.window {
            anchor = window.convertToScreen(button.convert(button.bounds, to: nil))
            screen = window.screen ?? screen
        }
        let visible = screen.visibleFrame
        let top = (anchor?.minY ?? visible.maxY) - 6
        var x = anchor.map { $0.midX - size.width / 2 } ?? (visible.maxX - size.width - 12)
        x = min(max(x, visible.minX + 8), visible.maxX - size.width - 8)
        panel.setFrame(NSRect(x: x, y: max(visible.minY, top - size.height), width: size.width, height: size.height), display: true)
    }
}

/// Borderless and transparent (the SwiftUI view draws the rounded panel), but can be key.
final class MenuPanelWindow: NSPanel {
    enum Key { case escape, returnKey, settings }
    var onKey: (Key) -> Bool = { _ in false }

    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        isFloatingPanel = true
        level = .statusBar
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
        isMovable = false
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
    }

    override var canBecomeKey: Bool { true }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown {
            let modifiers = event.modifierFlags.intersection([.shift, .control, .option, .command])
            let key: Key?
            switch (Int(event.keyCode), modifiers) {
            case (kVK_Escape, []): key = .escape
            case (kVK_Return, []), (kVK_ANSI_KeypadEnter, []): key = .returnKey
            case (kVK_ANSI_Comma, .command): key = .settings
            default: key = nil
            }
            if let key, onKey(key) { return }
        }
        super.sendEvent(event)
    }
}
