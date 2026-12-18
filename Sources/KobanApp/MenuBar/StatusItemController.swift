import AppKit
import CoreText
import KobanCore
import Observation
import SwiftUI

/// The menu bar item: a pure `CALayer` + `GlyphAtlas` native ticker inside the status button
/// (zero SwiftUI, zero RenderBox/Metal, zero `NSView.draw` CPU backing-store re-rasterization),
/// the panel it opens, and the right-click menu.
@MainActor
final class StatusItemController: NSObject {
    private let model: AppModel
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private lazy var panel = PanelController(model: model, anchor: { [weak self] in self?.anchorFrame() })
    private var targetLength: CGFloat = 0
    /// Breathing room inside the highlight capsule on each side.
    private let inset: CGFloat = 7
    private let hover = HoverState()
    private var contentView: StatusItemContentView!

    init(model: AppModel) {
        self.model = model
        super.init()

        item.autosaveName = "Koban"
        let button = item.button!
        button.target = self
        button.action = #selector(clicked(_:))
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        button.setAccessibilityLabel("Koban")

        contentView = StatusItemContentView(model: model, hover: hover) { [weak self] width in
            self?.setContentWidth(width)
        }
        contentView.onAppearanceChange = { [weak self] in self?.updateMenuBarAppearance() }
        contentView.frame = button.bounds
        contentView.autoresizingMask = [.width, .height]
        button.addSubview(contentView)
        // The carousel pauses while the pointer rests on the item.
        button.addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))

        panel.onClose = { [weak self] in self?.item.button?.highlight(false) }
        // The menu bar's host process sees a press on the item first, so the panel's watch for clicks
        // elsewhere has already closed it when the press reaches the item (some 15 ms later) and the
        // mouse-up toggles. The toggle reads whether the panel was up when the press began instead.
        // The button acts only on a press that began on it, so the last press seen here is that one.
        NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
            nonisolated(unsafe) let event = event
            MainActor.assumeIsolated {
                guard let self else { return }
                self.panelOpenAtPress = self.panel.isOpen || event.timestamp - self.panel.closedByPressAt < 0.25
            }
            return event
        }

        // Retry the chosen layout whenever what decides the item's width, or the room for it, changes.
        observeChanges({ [weak self, model] () -> (Preferences.MenuBarLayout, [String])? in
            guard self != nil else { return nil }
            return (model.preferences.layout, model.preferences.menuBar)
        }) { [weak self] _ in
            self?.checkRoom(retryWide: true)
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkRoom(retryWide: true) }
        }

        if model.debug.logsFrames {
            Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let window = self?.item.button?.window else { return }
                    print("KOBAN_ITEM \(Int(window.frame.minX)) \(Int(window.frame.minY)) \(Int(window.frame.width)) \(Int(window.frame.height)) \(window.effectiveAppearance.name.rawValue) app=\(NSApp.effectiveAppearance.name.rawValue) fits=\(self?.fits == true) compact=\(self?.model.menuBarCompaction ?? 0) dark=\(self?.model.menuBarIsDark == true)")
                }
            }
        }
    }

    @objc func mouseEntered(with event: NSEvent) { hover.isHovering = true }
    @objc func mouseExited(with event: NSEvent) { hover.isHovering = false }

    /// With a menu bar on every display, the click may land on another display's copy of the item.
    private var clickedFrame: NSRect?

    /// The status item's frame on screen, or nil when the menu bar has hidden it.
    private func anchorFrame() -> NSRect? {
        if let clickedFrame { return clickedFrame }
        guard let window = item.button?.window, window.frame.height > 0, window.screen != nil else { return nil }
        return window.frame
    }

    // MARK: Room

    /// Several pinned assets side by side; only those can fall back to the carousel.
    private var wide: Bool { model.preferences.layout != .carousel && model.preferences.menuBar.count > 1 }

    /// Whether the menu bar shows the item: a parked one has no screen, and one that runs off the screen
    /// or under the notch is not drawn. Only x counts, as the menu bar sits above `screen.frame` beside a notch.
    private var fits: Bool {
        // Without a notch, an item off every screen is not crowded out: on a Mac with several displays
        // the app's own window sits parked off-screen while each menu bar draws a copy of it.
        guard NSScreen.screens.contains(where: { $0.auxiliaryTopLeftArea != nil }) else { return true }
        guard let frame = item.button?.window?.frame, let screen = item.button?.window?.screen,
              frame.minX >= screen.frame.minX, frame.maxX <= screen.frame.maxX else { return false }
        guard let left = screen.auxiliaryTopLeftArea, let right = screen.auxiliaryTopRightArea else { return true }
        // shortcut: a few points of slack, as the menu bar itself places items a hair into the notch; measure if it misfires.
        return frame.maxX <= left.maxX + 4 || frame.minX >= right.minX - 4
    }

    private var roomCheck: Task<Void, Never>?

    /// With no room for the item it steps down, to the carousel and then to the mascot alone (which fits
    /// anywhere, so the app stays reachable), until the next event that may have made room (`retryWide`).
    /// Each step changes the width, which brings the check round again. The saved layout is untouched.
    private func checkRoom(retryWide: Bool) {
        if retryWide { model.menuBarCompaction = 0 }
        // The menu bar places a resized item a moment later; each change restarts the wait.
        roomCheck?.cancel()
        roomCheck = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard let self, !Task.isCancelled else { return }
            if !fits, model.menuBarCompaction < 2 {
                model.menuBarCompaction = model.menuBarCompaction == 0 && wide ? 1 : 2
            }
            updateMenuBarAppearance()
        }
    }

    /// The settings preview mirrors the menu bar, which follows the wallpaper rather than 颜色方案;
    /// with the item hidden, the system appearance stands in.
    private func updateMenuBarAppearance() {
        let dark = if let button = item.button, button.window?.screen != nil {
            button.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        } else {
            UserDefaults.standard.string(forKey: "AppleInterfaceStyle") == "Dark"
        }
        if model.menuBarIsDark != dark { model.menuBarIsDark = dark }
    }

    // MARK: Length

    /// Changes the item's length only when the rendered width really changes.
    private func setContentWidth(_ width: CGFloat) {
        let target = (width + inset * 2).rounded(.up)
        guard target != targetLength else { return }
        targetLength = target
        checkRoom(retryWide: false)
        item.length = target
    }

    // MARK: Clicks

    private var panelOpenAtPress = false

    @objc private func clicked(_ sender: NSStatusBarButton) {
        let event = NSApp.currentEvent
        if event?.type == .rightMouseUp || event?.modifierFlags.contains(.control) == true {
            showMenu()
        } else {
            clickedFrame = event?.window.flatMap { $0.frame.height > 0 && $0.screen != nil ? $0.frame : nil }
            // An accessibility press has no mouse-down before it.
            let wasOpen = event?.type == .leftMouseUp ? panelOpenAtPress : panel.isOpen
            wasOpen ? panel.close() : openPanel(capture: false)
            clickedFrame = nil
        }
    }

    func openPanel(capture: Bool) {
        item.button?.highlight(true)
        panel.open(capture: capture)
    }

    func closePanel() { panel.close() }

    private func showMenu() {
        panel.close()
        let menu = NSMenu()
        let delegate = NSApp.delegate as AnyObject?
        menu.autoenablesItems = false
        func add(_ title: String, _ action: Selector, _ key: String = "") -> NSMenuItem {
            let entry = menu.addItem(withTitle: L10n.text(title), action: action, keyEquivalent: key)
            entry.target = delegate
            return entry
        }
        _ = add("设置…", #selector(AppDelegate.openSettings(_:)), ",")
        add("检查更新…", #selector(AppDelegate.checkForUpdates(_:))).isEnabled = model.updater.isConfigured
        _ = add("关于 Koban", #selector(AppDelegate.openAbout(_:)))
        menu.addItem(.separator())
        let quit = menu.addItem(withTitle: L10n.text("退出 Koban"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        quit.target = NSApp
        item.menu = menu
        item.button?.performClick(nil)
        item.menu = nil
    }
}

/// Whether the pointer rests on the status item.
@MainActor
@Observable
final class HoverState {
    var isHovering = false
}

/// Cached bitmap for the 17pt empty-menu-bar mascot outline glyph.
@MainActor
private enum MascotGlyphCache {
    struct Key: Hashable { let isDark: Bool; let scaleHalf: UInt8 }
    private static var cache: [Key: CGImage] = [:]
    private static let colorSpace = CGColorSpaceCreateDeviceRGB()
    private static let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue

    static func image(size s: CGFloat, isDark: Bool, scale: CGFloat) -> CGImage? {
        let clamped = max(1, min(4, scale))
        let key = Key(isDark: isDark, scaleHalf: UInt8((clamped * 2).rounded()))
        if let hit = cache[key] { return hit }
        let px = max(2, Int(ceil(s * clamped)))
        guard let ctx = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: px * 4, space: colorSpace, bitmapInfo: bitmapInfo) else { return nil }
        ctx.setAllowsAntialiasing(true)
        ctx.setShouldAntialias(true)
        ctx.translateBy(x: 0, y: CGFloat(px))
        ctx.scaleBy(x: clamped, y: -clamped)
        let color = (isDark ? NSColor.white : NSColor.black).cgColor
        let line = max(1.1, s / 13)
        ctx.setStrokeColor(color)
        ctx.setFillColor(color)
        ctx.setLineWidth(line)
        ctx.setLineJoin(.round)
        let headCG = MascotGeometry.head(s).cgPath
        ctx.addPath(headCG)
        ctx.strokePath()
        ctx.saveGState()
        ctx.addRect(CGRect(x: -4, y: -4, width: s + 8, height: s + 8))
        ctx.addPath(headCG)
        ctx.clip(using: .evenOdd)
        for mirrored in [false, true] {
            ctx.addPath(MascotGeometry.ear(s, mirrored: mirrored).cgPath)
            ctx.strokePath()
        }
        ctx.restoreGState()
        let coinW = 0.34 * s, coinH = 0.25 * s
        ctx.fillEllipse(in: CGRect(x: s / 2 - coinW / 2, y: 0.35 * s - coinH / 2, width: coinW, height: coinH))
        guard let img = ctx.makeImage() else { return nil }
        cache[key] = img
        return img
    }
}

/// Pure `CALayer` + `GlyphAtlas` status bar ticker view.
/// Zero SwiftUI, zero Metal, zero `NSView.draw(_:)` backing store allocations: every quote tick
/// only updates a handful of `CALayer.contents` pointers from cached `CGImage` glyphs!
@MainActor
private final class StatusItemContentView: NSView, LiveRefreshable {
    private let model: AppModel
    private let hover: HoverState
    private let onWidth: (CGFloat) -> Void
    var onAppearanceChange: () -> Void = {}

    private var carouselIndex = 0
    private var carouselTask: Task<Void, Never>?
    private var carouselConfig: (active: Bool, seconds: Double) = (false, 0)
    private var lastPrices: [String: Double] = [:]
    private var monoFlash: [String: Tone] = [:]
    private var flashTasks: [String: Task<Void, Never>] = [:]
    private var currentSnapshot: RenderSnapshot?
    private var measuredWidth: CGFloat = 0
    private var lastBoundsSize: CGSize = .zero

    /// Pool of reusable sublayers (glyphs, badges, mascot) — zero allocations per tick!
    private var pool: [CALayer] = []

    private enum Tone: Equatable {
        case primary, secondary, emerald, coral, flat
    }

    private struct TickerSnapshot: Equatable {
        let id: String
        let baseLogoID: String?
        let quoteLogoID: String?
        let fallbackLabel: String
        let labelText: String?
        let priceText: String
        let priceSecondary: Bool
        let changeText: String?
        let changeTone: Tone
        let logoLoadedKey: UInt8
    }

    private struct RenderSnapshot: Equatable {
        let iconOnly: Bool
        let twoLine: Bool
        let showsLogo: Bool
        let offline: Bool
        let isDark: Bool
        let scaleTenths: Int
        let tickers: [TickerSnapshot]
    }

    init(model: AppModel, hover: HoverState, onWidth: @escaping (CGFloat) -> Void) {
        self.model = model
        self.hover = hover
        self.onWidth = onWidth
        super.init(frame: .zero)
        wantsLayer = true
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        observeAndUpdate()
        CATransaction.commit()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        guard bounds.size != lastBoundsSize else { return }
        lastBoundsSize = bounds.size
        if let s = currentSnapshot {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            renderLayers(s)
            CATransaction.commit()
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        onAppearanceChange()
        LiveRefreshScheduler.shared.schedule(self)
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        LiveRefreshScheduler.shared.schedule(self)
    }

    func performCoalescedRefresh() {
        observeAndUpdate()
    }

    private func observeAndUpdate() {
        let snapshot = withObservationTracking {
            buildSnapshot()
        } onChange: { [weak self] in
            if let self { LiveRefreshScheduler.enqueue(self) }
        }
        applySnapshot(snapshot)
    }

    private func buildSnapshot() -> RenderSnapshot {
        let preferences = model.preferences
        let assets = model.menuBarAssets

        let iconOnly = model.menuBarCompaction == 2 || assets.isEmpty
        let effectiveLayout = model.menuBarCompaction == 1 ? .carousel : preferences.layout
        let carousel = !iconOnly && effectiveLayout == .carousel && assets.count > 1
        let paused = preferences.carouselPausesOnHover && hover.isHovering
        updateCarouselTimer(active: carousel && !paused, seconds: preferences.carouselSeconds)

        let visibleAssets: [Asset] = if iconOnly {
            []
        } else if carousel {
            [assets[carouselIndex % assets.count]]
        } else {
            assets
        }

        let isDark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        let twoLine = !iconOnly && !carousel && effectiveLayout == .twoLine
        let showsLogo = preferences.showsLogo
        let showsLabel = preferences.showsLabel
        let showsChange = preferences.showsChange
        let smart = preferences.precision == .smart
        let mono = preferences.menuBarColoring == .mono
        let redUp = preferences.redUp
        let changeDisplay = preferences.changeDisplay
        let extendedHours = preferences.showsExtendedHours
        let offline = model.connection == .offline
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion

        var tickers: [TickerSnapshot] = []
        tickers.reserveCapacity(visibleAssets.count)

        for asset in visibleAssets {
            let quote = model.market.quote(for: asset.id)
            let display = quote?.display(extendedHours: extendedHours)

            if let price = display?.price {
                if mono, !reduceMotion, let old = lastPrices[asset.id], old != price {
                    triggerMonoFlash(for: asset.id, delta: price - old, redUp: redUp)
                }
                lastPrices[asset.id] = price
            }

            let isPair = asset.logos.count >= 2 && !(asset.kind == .crypto && (asset.currency == "USD" || asset.currency == "USDT" || asset.currency == "USDC"))
            let baseID = showsLogo ? asset.logos.first : nil
            let quoteID = showsLogo && isPair ? asset.logos[1] : nil
            var logoLoadedKey: UInt8 = 0
            if let baseID {
                LogoStore.shared.prefetch(baseID)
                if case .image = LogoStore.shared.slot(for: baseID).entry { logoLoadedKey |= 1 }
            }
            if let quoteID {
                LogoStore.shared.prefetch(quoteID)
                if case .image = LogoStore.shared.slot(for: quoteID).entry { logoLoadedKey |= 2 }
            }

            let priceText: String
            let priceSecondary: Bool
            if let quote, let display {
                priceText = PriceText.string(display.price, scale: quote.priceScale, compact: true, smart: smart)
                priceSecondary = false
            } else {
                priceText = "—"
                priceSecondary = true
            }

            let changeText: String?
            let changeTone: Tone
            if showsChange, let quote, let display {
                changeText = changeDisplay == .percent
                    ? PriceText.percent(display.changePercent)
                    : Format.change(display.change, scale: quote.priceScale, smart: smart)
                if mono {
                    changeTone = monoFlash[asset.id] ?? .primary
                } else {
                    changeTone = tone(for: display.change, redUp: redUp)
                }
            } else {
                changeText = nil
                changeTone = .primary
            }

            tickers.append(TickerSnapshot(
                id: asset.id,
                baseLogoID: baseID,
                quoteLogoID: quoteID,
                fallbackLabel: asset.label,
                labelText: (twoLine || showsLabel) ? asset.label : nil,
                priceText: priceText,
                priceSecondary: priceSecondary,
                changeText: changeText,
                changeTone: changeTone,
                logoLoadedKey: logoLoadedKey
            ))
        }

        return RenderSnapshot(
            iconOnly: iconOnly,
            twoLine: twoLine,
            showsLogo: showsLogo,
            offline: offline,
            isDark: isDark,
            scaleTenths: Int((scale * 10).rounded()),
            tickers: tickers
        )
    }

    private func tone(for change: Double, redUp: Bool) -> Tone {
        if change == 0 || !change.isFinite { return .flat }
        return (change > 0) != redUp ? .emerald : .coral
    }

    private func triggerMonoFlash(for id: String, delta: Double, redUp: Bool) {
        monoFlash[id] = tone(for: delta, redUp: redUp)
        flashTasks[id]?.cancel()
        flashTasks[id] = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            guard let self, !Task.isCancelled else { return }
            self.monoFlash.removeValue(forKey: id)
            LiveRefreshScheduler.shared.schedule(self)
        }
    }

    private func updateCarouselTimer(active: Bool, seconds: Double) {
        let next = (active: active, seconds: seconds)
        guard next != carouselConfig else { return }
        carouselConfig = next
        carouselTask?.cancel()
        carouselTask = nil
        guard active, seconds > 0 else { return }
        carouselTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(seconds))
                guard let self, !Task.isCancelled else { return }
                self.carouselIndex &+= 1
                LiveRefreshScheduler.shared.schedule(self)
            }
        }
    }

    private func applySnapshot(_ snapshot: RenderSnapshot) {
        guard snapshot != currentSnapshot else { return }
        currentSnapshot = snapshot
        measuredWidth = measureWidth(for: snapshot)
        onWidth(measuredWidth)
        renderLayers(snapshot)
    }

    private func color(for tone: Tone, isDark: Bool) -> ResolvedColor {
        let set = ThemeColors.forDark(isDark)
        switch tone {
        case .primary: return set.menuPrimary
        case .secondary: return set.menuSecondary
        case .emerald: return set.emerald
        case .coral: return set.coral
        case .flat: return set.flat
        }
    }

    private func measureWidth(for s: RenderSnapshot) -> CGFloat {
        if s.iconOnly || s.tickers.isEmpty { return 17 }
        let atlas = GlyphAtlas.shared
        let itemGap: CGFloat = s.twoLine ? 9 : 10
        var total: CGFloat = 0
        for (i, t) in s.tickers.enumerated() {
            if i > 0 { total += itemGap }
            if s.showsLogo { total += 18 }
            if s.twoLine {
                let priceW = atlas.measureWidth(t.priceText, size: 9.5, weight: .semibold, rounded: true, monospacedDigits: true)
                var bottomW: CGFloat = 0
                if let label = t.labelText {
                    bottomW += atlas.measureWidth(label, size: 7.5, weight: .semibold, rounded: false, monospacedDigits: false)
                }
                if let change = t.changeText {
                    if bottomW > 0 { bottomW += 3 }
                    bottomW += atlas.measureWidth(change, size: 7.5, weight: .semibold, rounded: false, monospacedDigits: true)
                }
                total += max(priceW, bottomW)
            } else {
                var hasContent = false
                if let label = t.labelText {
                    total += atlas.measureWidth(label, size: 11, weight: .medium, rounded: false, monospacedDigits: false)
                    hasContent = true
                }
                if hasContent { total += 4 }
                total += atlas.measureWidth(t.priceText, size: 12, weight: .medium, rounded: true, monospacedDigits: true)
                if let change = t.changeText {
                    total += 4 + atlas.measureWidth(change, size: 11, weight: .medium, rounded: true, monospacedDigits: true)
                }
            }
        }
        return total.rounded(.up)
    }

    private func renderLayers(_ s: RenderSnapshot) {
        guard let root = layer else { return }
        let atlas = GlyphAtlas.shared
        let scale = CGFloat(s.scaleTenths) / 10.0
        var used = 0

        @inline(__always)
        func nextLayer() -> CALayer {
            if used < pool.count {
                let l = pool[used]
                if l.isHidden { l.isHidden = false }
                used += 1
                return l
            }
            let l = CALayer()
            l.contentsGravity = .center
            root.addSublayer(l)
            pool.append(l)
            used += 1
            return l
        }

        /// The baseline (y grows down: the view is flipped) of a line of this font centred on `centerY`.
        func baseline(centerY: CGFloat, size: CGFloat, weight: NSFont.Weight, rounded: Bool) -> CGFloat {
            let m = atlas.metrics(size: size, weight: weight, rounded: rounded, monospacedDigits: true)
            return (centerY - m.lineHeight / 2).rounded() + m.lineHeight - m.baselineOffset
        }

        // Runs of different sizes share a baseline; centring each on its own line box put them 1 pt apart.
        func placeText(
            _ text: String,
            x: CGFloat,
            baseline: CGFloat,
            size: CGFloat,
            weight: NSFont.Weight,
            rounded: Bool,
            mono: Bool,
            color: ResolvedColor
        ) -> CGFloat {
            let m = atlas.metrics(size: size, weight: weight, rounded: rounded, monospacedDigits: mono)
            let y = baseline - m.lineHeight + m.baselineOffset
            var cursor = x
            for ch in text {
                if let entry = atlas.glyph(for: ch, size: size, weight: weight, rounded: rounded, monospacedDigits: mono, color: color, scale: scale) {
                    let l = nextLayer()
                    l.contents = entry.image
                    l.contentsScale = scale
                    l.frame = CGRect(x: cursor - 1, y: y, width: entry.width, height: entry.height)
                    cursor += entry.advance
                }
            }
            return ceil(cursor - x)
        }

        root.opacity = s.offline ? 0.5 : 1.0

        let midY = bounds.height > 0 ? bounds.height / 2 : 11
        let widthForCenter = bounds.width > 0 ? bounds.width : measuredWidth

        if s.iconOnly || s.tickers.isEmpty {
            if let img = MascotGlyphCache.image(size: 17, isDark: s.isDark, scale: scale) {
                let l = nextLayer()
                l.contents = img
                l.contentsScale = scale
                l.frame = CGRect(x: ((widthForCenter - 17) / 2).rounded(), y: (midY - 8.5).rounded(), width: 17, height: 17)
            }
        } else {
            var x = ((widthForCenter - measuredWidth) / 2).rounded()
            let itemGap: CGFloat = s.twoLine ? 9 : 10
            let primary = color(for: .primary, isDark: s.isDark)
            let secondary = color(for: .secondary, isDark: s.isDark)

            for (index, t) in s.tickers.enumerated() {
                if index > 0 { x += itemGap }
                if s.showsLogo {
                    if let badge = LogoStore.shared.composedBadge(
                        baseID: t.baseLogoID,
                        quoteID: t.quoteLogoID,
                        fallback: t.fallbackLabel,
                        size: 14,
                        isDark: s.isDark,
                        scale: scale
                    ) {
                        let l = nextLayer()
                        l.contents = badge
                        l.contentsScale = scale
                        l.frame = CGRect(x: x, y: (midY - 7 + (s.twoLine ? 0.5 : 0)).rounded(), width: 14, height: 14)
                    }
                    x += 18
                }
                if s.twoLine {
                    let top = baseline(centerY: midY - 4.0, size: 9.5, weight: .semibold, rounded: true)
                    let bottom = baseline(centerY: midY + 5.5, size: 7.5, weight: .semibold, rounded: false)
                    let priceW = placeText(t.priceText, x: x, baseline: top, size: 9.5, weight: .semibold, rounded: true, mono: true, color: t.priceSecondary ? secondary : primary)
                    var bx = x
                    if let label = t.labelText {
                        bx += placeText(label, x: bx, baseline: bottom, size: 7.5, weight: .semibold, rounded: false, mono: false, color: secondary)
                    }
                    if let change = t.changeText {
                        if bx > x { bx += 3 }
                        bx += placeText(change, x: bx, baseline: bottom, size: 7.5, weight: .semibold, rounded: false, mono: true, color: color(for: t.changeTone, isDark: s.isDark))
                    }
                    x += max(priceW, bx - x)
                } else {
                    let line = baseline(centerY: midY, size: 12, weight: .medium, rounded: true)
                    if let label = t.labelText {
                        x += placeText(label, x: x, baseline: line, size: 11, weight: .medium, rounded: false, mono: false, color: secondary) + 4
                    }
                    x += placeText(t.priceText, x: x, baseline: line, size: 12, weight: .medium, rounded: true, mono: true, color: t.priceSecondary ? secondary : primary)
                    if let change = t.changeText {
                        x += 4
                        x += placeText(change, x: x, baseline: line, size: 11, weight: .medium, rounded: true, mono: true, color: color(for: t.changeTone, isDark: s.isDark))
                    }
                }
            }
        }

        // Hide any surplus pooled layers without deallocating them.
        for i in used..<pool.count {
            if !pool[i].isHidden { pool[i].isHidden = true }
        }
    }
}
