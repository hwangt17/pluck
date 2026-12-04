import AppKit
import SwiftUI

/// The pop-up by the pointer (the hen alone for successes, a card for problems). Never takes focus, shows on the active Space (also over
/// full-screen apps), goes away after `HUDCard.duration`; hovering a card with a button keeps it up.
final class PluckHUD {
    var onButton: (HUDButton) -> Void = { _ in }
    private var panel: NSPanel?
    private var hosting: HUDHostingView?
    private var dismissal: DispatchWorkItem?
    private(set) var card: HUDCard?
    private var generation = 0
    /// Changes when the hen should pop up again (see `HUDWindowContent.token`).
    private var popToken = 0
    private var motion = HenPopMotion()

    var isShowingProgress: Bool { panel?.isVisible == true && card?.stays == true }

    /// `pointer` and `avoid` (the selection, if known) in Cocoa screen coordinates.
    func show(_ card: HUDCard, pointer: CGPoint = NSEvent.mouseLocation, avoid: CGRect? = nil) {
        // A progress pop-up updated in place (Reading… → table found) keeps its hen up; anything else pops a new one.
        if !(card.stays && self.card?.stays == true && panel?.isVisible == true) {
            popToken += 1
            motion = HenPopMotion()
        }
        self.card = card
        generation += 1
        let panel = self.panel ?? makePanel()
        self.panel = panel
        let content = HUDWindowContent(card: card, token: popToken, motion: motion) { [weak self] button in
            self?.hide()
            self?.onButton(button)
        }
        let host = hosting ?? HUDHostingView(rootView: AnyView(content))
        host.sizingOptions = []  // the pop-up sets its own size (see measuredSize)
        host.rootView = AnyView(content)
        host.onHover = { [weak self] inside in self?.hoverChanged(inside) }
        // Only a card with a button takes the pointer; a stale hover from an earlier card mustn't keep this one up.
        if card.button == nil { host.resetHover() }
        hosting = host
        panel.contentView = host
        let size = measuredSize(host.rootView)
        let room = HUDWindowContent.room(for: card)
        let screen = NSScreen.screens.first { NSMouseInRect(pointer, $0.frame, false) } ?? NSScreen.main ?? NSScreen.screens[0]
        let cardSize = CGSize(width: size.width - room * 2, height: size.height - room * 2)
        let origin = hudOrigin(size: cardSize, pointer: pointer, visible: screen.visibleFrame, avoid: avoid)
        let frame = NSRect(x: origin.x - room, y: origin.y - room, width: size.width, height: size.height)
        // Cards without a button let clicks through, so they never get in the way.
        panel.ignoresMouseEvents = card.button == nil
        let reduce = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let wasShown = panel.isVisible && panel.alphaValue > 0.5
        panel.setFrame(frame, display: true)
        if reduce || wasShown {
            panel.alphaValue = 1
            panel.orderFrontRegardless()
        } else {
            panel.alphaValue = 0
            panel.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.16
                panel.animator().alphaValue = 1
            }
        }
        let spoken = [card.eyebrow, card.number, card.sub].compactMap { $0 }.joined(separator: ", ")
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                             userInfo: [.announcement: spoken, .priority: NSAccessibilityPriorityLevel.high.rawValue])
        scheduleDismissal()
    }

    func hide(animated: Bool = true) {
        dismissal?.cancel()
        dismissal = nil
        // AppKit may not send mouseExited when the window leaves under the pointer.
        hosting?.resetHover()
        generation += 1
        let mine = generation
        guard let panel, panel.isVisible else { card = nil; return }
        let wasCompact = card?.compact == true
        card = nil
        if !animated || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            panel.orderOut(nil)
            return
        }
        if wasCompact {
            // The hen hops away and the bubble shrinks; then the (clear) window goes.
            withAnimation(.easeIn(duration: HenPop.exitDuration)) { motion.leaving = true }
            DispatchQueue.main.asyncAfter(deadline: .now() + HenPop.exitDuration + 0.03) { [weak self] in
                if self?.generation == mine { panel.orderOut(nil) }
            }
            return
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.2
            panel.animator().alphaValue = 0
        } completionHandler: { [weak self] in
            // A newer card may have arrived during the fade: leave it up.
            if self?.generation == mine { panel.orderOut(nil) }
        }
    }

    private func scheduleDismissal() {
        dismissal?.cancel()
        guard let card, !card.stays, hosting?.isHovered != true else { return }
        let work = DispatchWorkItem { [weak self] in self?.hide() }
        dismissal = work
        DispatchQueue.main.asyncAfter(deadline: .now() + card.duration, execute: work)
    }

    private func hoverChanged(_ inside: Bool) {
        if inside {
            dismissal?.cancel()
            dismissal = nil
        } else {
            scheduleDismissal()
        }
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false // the card draws its own soft shadow
        panel.level = .statusBar
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        return panel
    }
}

/// Takes the first click (the pop-up is never key) and reports hovering from any app.
final class HUDHostingView: NSHostingView<AnyView> {
    var onHover: (Bool) -> Void = { _ in }
    private(set) var isHovered = false
    private var area: NSTrackingArea?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func resetHover() { isHovered = false }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let area { removeTrackingArea(area) }
        let new = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(new)
        area = new
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        isHovered = true
        onHover(true)
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        isHovered = false
        onHover(false)
    }
}

/// "Show text" from the from-pixels pop-up: the text Pluck read, to check and fix before pasting.
final class TextCheckWindow: NSObject, NSWindowDelegate {
    private var window: NSPanel?
    private var textView: NSTextView?
    /// Called with the (possibly edited) text when the user presses Copy.
    var onCopy: (String) -> Void = { _ in }

    func show(_ text: String) {
        let window = self.window ?? make()
        self.window = window
        textView?.string = text
        textView?.setSelectedRange(NSRange(location: 0, length: 0))
        window.center()
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        if let textView { window.makeFirstResponder(textView) }
    }

    @objc private func copyText() {
        onCopy(textView?.string ?? "")
        window?.orderOut(nil)
    }

    private func make() -> NSPanel {
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 520, height: 340), styleMask: [.titled, .closable, .resizable, .utilityWindow],
                            backing: .buffered, defer: false)
        panel.title = "Check the text Pluck read"
        panel.isReleasedWhenClosed = false
        panel.delegate = self
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        let note = NSTextField(wrappingLabelWithString: "Read from pixels. In code, l/1 and O/0 can swap: fix anything that looks wrong, then copy.")
        note.font = .systemFont(ofSize: 12)
        note.textColor = .secondaryLabelColor
        let scroll = NSTextView.scrollableTextView()
        let text = scroll.documentView as? NSTextView
        text?.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        text?.isRichText = false
        text?.isAutomaticQuoteSubstitutionEnabled = false
        text?.isAutomaticDashSubstitutionEnabled = false
        text?.isAutomaticSpellingCorrectionEnabled = false
        text?.isAutomaticTextReplacementEnabled = false
        textView = text
        let copy = NSButton(title: "Copy", target: self, action: #selector(copyText))
        copy.keyEquivalent = "\r"
        copy.keyEquivalentModifierMask = .command
        copy.toolTip = "Copy (⌘Return)"
        for view in [note, scroll, copy] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            panel.contentView?.addSubview(view)
        }
        let content = panel.contentView!
        NSLayoutConstraint.activate([
            note.topAnchor.constraint(equalTo: content.topAnchor, constant: 12),
            note.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 14),
            note.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -14),
            scroll.topAnchor.constraint(equalTo: note.bottomAnchor, constant: 8),
            scroll.leadingAnchor.constraint(equalTo: note.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: note.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: copy.topAnchor, constant: -10),
            copy.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -14),
            copy.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -12)
        ])
        return panel
    }
}

/// The size SwiftUI wants for `view`, measured in a hosting view outside any window. A window's own
/// hosting view has its sizing switched off (its fittingSize is then zero), so it can't be asked.
func measuredSize<V: View>(_ view: V) -> CGSize {
    let probe = NSHostingView(rootView: view)
    probe.layoutSubtreeIfNeeded()
    return probe.fittingSize
}
