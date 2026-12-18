import AppKit
import KobanCore
import SwiftUI

/// A borderless panel that can take key without activating Koban, so typing works and focus goes
/// back to the user's app the moment it closes.
final class KobanPanel: NSPanel {
    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isFloatingPanel = true
        level = .popUpMenu
        hidesOnDeactivate = false
        isOpaque = false
        backgroundColor = .clear
        // The shell draws its own soft shadow; the window's would follow the transparent margins.
        hasShadow = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        isMovable = false
        animationBehavior = .none
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// Geometry: the shell hangs 6 pt under the menu bar, centred on the status item, inside transparent
/// margins that leave room for its shadow.
enum PanelMetrics {
    static let width: CGFloat = 380
    /// Wider than the shadow reaches (two radii and its offset), or the window edge cuts it into a visible box.
    static let margin: CGFloat = 60
    static let gap: CGFloat = 6
    /// Room above the shell up to the menu bar's bottom edge so the top specular stroke and upward shadow aren't hard-clipped mid-gap.
    static let topMargin: CGFloat = gap
    static let maxHeight: CGFloat = 660
}

@MainActor
final class PanelController {
    private let model: AppModel
    private let anchor: () -> NSRect?
    private let panel = KobanPanel()
    private var monitors: [Any] = []
    private var observers: [NSObjectProtocol] = []
    private var closing: Task<Void, Never>?
    /// Created once; its content is swapped out while the panel is closed.
    private let host = NSHostingView(rootView: AnyView(EmptyView()))
    var onClose: () -> Void = {}
    private(set) var isOpen = false
    /// When a click outside last closed the panel, in event time (seconds since boot).
    private(set) var closedByPressAt: TimeInterval = -.infinity

    init(model: AppModel, anchor: @escaping () -> NSRect?) {
        self.model = model
        self.anchor = anchor
        host.sizingOptions = []
        panel.contentView = host
    }

    func open(capture: Bool) {
        guard !isOpen else { return }
        closing?.cancel()
        isOpen = true
        place()
        // The view tree lives only while the panel is up; closed, it would keep updating (and animating) off screen.
        host.rootView = AnyView(PanelRoot().environment(model))
        model.opensSoFar += 1
        model.seedDayHighs()
        model.refreshSparklines()
        let motion = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let rises = motion && model.opensSoFar == 1
        model.riseSettled = !rises
        model.riseProgress = rises ? 0 : 1
        model.panelPresented = true
        if capture {
            // Screenshot runs show the panel without taking keyboard focus from anyone.
            panel.orderFrontRegardless()
        } else {
            panel.makeKeyAndOrderFront(nil)
            // Otherwise the key view loop hands focus, and a focus ring, to the search button on every open.
            panel.makeFirstResponder(nil)
        }
        if motion { animateShell(opening: true) }
        // SwiftUI animations begun in the same turn the window appears can stall on their first frame and leave
        // content invisible, so the rows start a beat later, and are settled outright once the rise is over.
        if rises {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08 * Motion.slowdown) { [weak self] in
                self?.model.riseProgress = 1
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45 * Motion.slowdown) { [weak self] in
                self?.model.riseSettled = true
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self] in self?.model.coinFlips += 1 }
        installMonitors()
        if model.debug.show != nil { print("KOBAN_WINDOW panel \(panel.windowNumber)") } // for screenshot scripts
        if let keys = model.debug.keys { replay(keys) }
    }

    /// Open: scale 0.96 → 1 from the top edge on a 0.26 / 0.86 spring while fading in. Close: 140 ms fade and a slight shrink.
    /// Core Animation runs these in the render server, so they never depend on the app's frame clock.
    private func animateShell(opening: Bool) {
        guard let layer = host.layer else { return }
        let bounds = layer.bounds
        // The shell hangs from the top edge of the window, centred.
        let top = CGPoint(x: bounds.midX, y: layer.isGeometryFlipped ? bounds.maxY : bounds.minY)
        func scaled(_ factor: CGFloat) -> CATransform3D {
            var t = CATransform3DMakeTranslation(top.x, top.y, 0)
            t = CATransform3DScale(t, factor, factor, 1)
            return CATransform3DTranslate(t, -top.x, -top.y, 0)
        }
        let slow = Motion.slowdown
        let scale: CABasicAnimation
        if opening {
            let spring = CASpringAnimation(keyPath: "transform")
            spring.mass = 1
            spring.stiffness = pow(2 * .pi / (0.26 * slow), 2)
            spring.damping = 2 * 0.86 * sqrt(spring.stiffness)
            spring.duration = min(0.35 * slow, spring.settlingDuration)
            scale = spring
        } else {
            scale = CABasicAnimation(keyPath: "transform")
            scale.duration = 0.14 * slow
            scale.timingFunction = CAMediaTimingFunction(name: .easeIn)
            scale.fillMode = .forwards
            scale.isRemovedOnCompletion = false
        }
        scale.fromValue = scaled(opening ? 0.96 : 1)
        scale.toValue = scaled(opening ? 1 : 0.98)
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = opening ? 0 : 1
        fade.toValue = opening ? 1 : 0
        fade.duration = (opening ? 0.18 : 0.14) * slow
        fade.timingFunction = CAMediaTimingFunction(name: opening ? .easeOut : .easeIn)
        if !opening {
            fade.fillMode = .forwards
            fade.isRemovedOnCompletion = false
        }
        layer.removeAnimation(forKey: "koban.scale")
        layer.removeAnimation(forKey: "koban.fade")
        layer.add(scale, forKey: "koban.scale")
        layer.add(fade, forKey: "koban.fade")
    }

    func close() {
        guard isOpen else { return }
        isOpen = false
        removeMonitors()
        model.endEditing()
        model.panelPresented = false
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion { animateShell(opening: false) }
        closing = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(Int(150 * Motion.slowdown)))
            guard !Task.isCancelled else { return }
            panel.orderOut(nil)
            host.layer?.removeAllAnimations()
            host.rootView = AnyView(EmptyView())
            model.searchActive = false
            model.searchText = ""
            model.keyboardRow = nil
            model.spotlightID = nil
        }
        onClose()
    }

    private func place() {
        let bar = model.debug.panelX == nil ? anchor() : nil
        var screen = NSScreen.screens.first { screen in bar.map { screen.frame.contains(NSPoint(x: $0.midX, y: $0.midY)) } ?? false } ?? NSScreen.screens[0]
        var menuBarBottom = bar?.minY ?? screen.visibleFrame.maxY
        if let x = model.debug.panelX {
            // Screenshot runs: whichever display holds x, hung as if from the main menu bar.
            screen = NSScreen.screens.first { $0.frame.minX <= x && x < $0.frame.maxX } ?? NSScreen.screens[0]
            menuBarBottom = min(screen.visibleFrame.maxY, NSScreen.screens[0].visibleFrame.maxY)
        }
        // Hidden item: hang from the right end of the menu bar.
        let centerX = model.debug.panelX ?? bar?.midX ?? (screen.visibleFrame.maxX - 220)
        let minX = screen.visibleFrame.minX + 8, maxX = screen.visibleFrame.maxX - 8 - PanelMetrics.width
        let shellX = min(max(centerX - PanelMetrics.width / 2, minX), maxX)
        let height = min(PanelMetrics.maxHeight, menuBarBottom - screen.visibleFrame.minY - 20) + PanelMetrics.topMargin + PanelMetrics.margin
        let frame = NSRect(
            x: shellX - PanelMetrics.margin,
            y: menuBarBottom - height,
            width: PanelMetrics.width + PanelMetrics.margin * 2,
            height: height)
        panel.setFrame(frame, display: false)
    }

    // MARK: Dismissal and keys

    private func installMonitors() {
        removeMonitors()
        // Screenshot runs ignore the user's clicks elsewhere, as they ignore losing key.
        if !model.debug.isCapture, let monitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown], handler: { [weak self] event in
            let time = event.timestamp
            MainActor.assumeIsolated {
                guard let self, self.isOpen else { return }
                self.closedByPressAt = time
                self.close()
            }
        }) { monitors.append(monitor) }
        // Local monitors run on the main thread; the event never leaves it.
        if let monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown], handler: { [weak self] event in
            nonisolated(unsafe) let event = event
            let consumed = MainActor.assumeIsolated {
                guard let self, event.window === self.panel else { return false }
                return self.handle(KeyInput(event: event, window: self.panel))
            }
            return consumed ? nil : event
        }) { monitors.append(monitor) }
        if let monitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved], handler: { [weak self] event in
            nonisolated(unsafe) let event = event
            MainActor.assumeIsolated {
                guard let self, event.window === self.panel else { return }
                let x = event.locationInWindow.x - PanelMetrics.margin
                self.model.pointer.update((x / PanelMetrics.width) * 2 - 1)
            }
            return event
        }) { monitors.append(monitor) }
        panel.acceptsMouseMovedEvents = true
        observers.append(NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: panel, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { if self?.model.debug.isCapture == false { self?.close() } }
        })
    }

    private func removeMonitors() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors.removeAll()
        observers.forEach(NotificationCenter.default.removeObserver)
        observers.removeAll()
    }

    /// The panel's keyboard: ⌘F/⌘K search, digits type into the converter, arrows walk the list, Esc steps back.
    func handle(_ key: KeyInput) -> Bool {
        let editor = key.editor
        if key.command {
            switch key.characters {
            case "f", "k":
                withAnimation(Motion.spring) { model.searchActive = true }
                return true
            case ",":
                close()
                model.showSettings(nil)
                return true
            case "w":
                close()
                return true
            case "q":
                NSApp.terminate(nil)
                return true
            case "c":
                if let editor, editor.selectedRange().length > 0 { editor.copy(nil); return true }
                copyFocused()
                return true
            case "v":
                if let editor { editor.paste(nil); return true }
                model.pasteAmount(NSPasteboard.general.string(forType: .string) ?? "")
                return true
            case "x":
                editor?.cut(nil)
                return editor != nil
            case "a":
                editor?.selectAll(nil)
                return editor != nil
            case "z":
                editor?.undoManager?.undo()
                return editor != nil
            default:
                return false
            }
        }
        // Esc while composing pinyin or kana belongs to the input method.
        if editor?.hasMarkedText() == true { return false }
        if key.keyCode == 53 {
            withAnimation(Motion.spring) {
                if model.searchActive {
                    model.searchActive = false
                    model.searchText = ""
                } else if model.isEditingAmount {
                    model.endEditing()
                } else if model.spotlightID != nil {
                    model.spotlightID = nil
                } else {
                    close()
                }
            }
            return true
        }
        if editor != nil { return false }
        switch key.keyCode {
        case 36, 76:
            if model.isEditingAmount {
                model.endEditing()
            } else if let row = model.keyboardRow {
                withAnimation(Motion.spring) { model.spotlightID = model.spotlightID == row ? nil : row }
            }
            return true
        case 49:
            if let row = model.keyboardRow {
                withAnimation(Motion.spring) { model.spotlightID = model.spotlightID == row ? nil : row }
                return true
            }
            return false
        case 51, 117:
            guard model.preferences.showsTray else { return false }
            model.deleteAmountCharacter()
            return true
        case 125, 126:
            moveKeyboardRow(key.keyCode == 125 ? 1 : -1)
            return true
        default:
            guard model.preferences.showsTray, let character = key.characters.first,
                  character.isNumber || character == "." || character == "," else { return false }
            model.typeAmount(character)
            return true
        }
    }

    private func moveKeyboardRow(_ step: Int) {
        let ids = PanelOrder.rows(model).map(\.id)
        guard !ids.isEmpty else { return }
        let index = (model.keyboardRow ?? model.spotlightID).flatMap(ids.firstIndex(of:)).map { $0 + step } ?? (step > 0 ? 0 : ids.count - 1)
        model.keyboardRow = ids[min(max(index, 0), ids.count - 1)]
    }

    /// ⌘C with nothing selected copies the converter's source amount, or the highlighted row's price.
    private func copyFocused() {
        if let id = model.keyboardRow ?? model.spotlightID, let asset = model.preferences.watchlist.first(where: { $0.id == id }) {
            model.copyPrice(asset)
        } else if let text = model.converterText(model.source) {
            model.copy(text)
        }
    }

    /// `-KobanKeys "2 5 0 ⏎"`: drives the same handler from inside the app, for checks without touching the system.
    private func replay(_ script: String) {
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(600))
            for token in script.split(separator: " ") {
                _ = handle(KeyInput(token: String(token)))
                try? await Task.sleep(for: .milliseconds(120))
            }
        }
    }
}

/// One key press, from an event or from a replay token.
struct KeyInput {
    var characters: String
    var keyCode: UInt16
    var command = false
    weak var editor: NSTextView?

    @MainActor init(event: NSEvent, window: NSWindow) {
        characters = event.charactersIgnoringModifiers?.lowercased() ?? ""
        keyCode = event.keyCode
        command = event.modifierFlags.contains(.command)
        editor = window.firstResponder as? NSTextView
    }

    init(token: String) {
        switch token {
        case "esc": characters = ""; keyCode = 53
        case "ret": characters = "\r"; keyCode = 36
        case "del": characters = ""; keyCode = 51
        case "down": characters = ""; keyCode = 125
        case "up": characters = ""; keyCode = 126
        case "space": characters = " "; keyCode = 49
        case let command where command.hasPrefix("cmd-"):
            characters = String(command.dropFirst(4)); keyCode = 0; self.command = true
        default: characters = token; keyCode = 0
        }
    }
}

/// The order rows appear in: pinned first, then the rest.
@MainActor
enum PanelOrder {
    static func rows(_ model: AppModel) -> [Asset] {
        model.pinnedAssets + model.otherAssets
    }

    static func pinned(_ model: AppModel) -> [Asset] {
        model.pinnedAssets
    }

    static func others(_ model: AppModel) -> [Asset] {
        model.otherAssets
    }
}
