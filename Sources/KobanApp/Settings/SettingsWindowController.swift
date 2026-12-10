import AppKit
import KobanCore
import SwiftUI

/// Where the settings window is, with back/forward history and the sidebar filter.
@MainActor
@Observable
final class SettingsNavigation {
    private(set) var pane: SettingsPane = .general
    private(set) var back: [SettingsPane] = []
    private(set) var forward: [SettingsPane] = []
    var query = ""

    func go(_ next: SettingsPane) {
        guard next != pane else { return }
        back.append(pane)
        forward.removeAll()
        pane = next
    }

    func goBack() {
        guard let previous = back.popLast() else { return }
        forward.append(pane)
        pane = previous
    }

    func goForward() {
        guard let next = forward.popLast() else { return }
        back.append(pane)
        pane = next
    }
}

/// A Rex-style settings window: unified dark charcoal (or warm white), a sidebar with search, identity
/// and squircle-icon navigation, and a content column of headed cards.
@MainActor
final class SettingsWindowController: NSObject, NSWindowDelegate {
    private let model: AppModel
    private let navigation = SettingsNavigation()
    private lazy var window: NSWindow = {
        let window = NSWindow(contentViewController: makeContent())
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.title = L10n.text("Koban 设置")
        window.toolbarStyle = .unified
        window.isReleasedWhenClosed = false
        window.setContentSize(NSSize(width: 780, height: 580))
        window.contentMinSize = NSSize(width: 780, height: 480)
        window.delegate = self
        if model.debug.isCapture {
            window.level = .floating // keeps screenshots clear of other apps' windows
        } else {
            window.setFrameAutosaveName("KobanSettings")
        }
        window.center()
        return window
    }()

    init(model: AppModel) {
        self.model = model
        super.init()
    }

    private func makeContent() -> NSViewController {
        let host = NSHostingController(rootView: SettingsRoot()
            .environment(model)
            .environment(navigation))
        host.sceneBridgingOptions = [.toolbars]
        return host
    }

    func show(_ pane: SettingsPane?) {
        model.loginItem.refresh()
        if let pane { navigation.go(pane) }
        if window.contentViewController == nil {
            let frame = window.frame
            window.contentViewController = makeContent()
            window.setFrame(frame, display: false)
        }
        if model.debug.isCapture {
            // Screenshot runs never take focus from whatever the user is doing.
            DebugOptions.placeForCapture(window)
            window.orderFrontRegardless()
            print("KOBAN_WINDOW settings \(window.windowNumber)")
            return
        }
        // An accessory app has to come forward on its own before its window can take key.
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    func close() { window.close() }

    /// Closed, the content goes away too, so its live views stop updating in the background.
    func windowWillClose(_ notification: Notification) {
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.window.isVisible else { return }
            self.window.contentViewController = nil
        }
    }

    func windowDidBecomeKey(_ notification: Notification) {
        model.loginItem.refresh()
    }
}

struct SettingsRoot: View {
    @Environment(AppModel.self) private var model
    @Environment(SettingsNavigation.self) private var navigation

    var body: some View {
        HStack(spacing: 0) {
            SettingsSidebar()
                .frame(width: 215)
            Rectangle()
                .fill(.primary.opacity(0.08))
                .frame(width: 0.5)
                .ignoresSafeArea()
            ScrollView {
                pane
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 22)
                    .padding(.top, 10)
                    .padding(.bottom, 28)
            }
            .scrollIndicators(.automatic)
            .id(navigation.pane)
        }
        .background(Palette.window.ignoresSafeArea())
        .environment(\.trend, model.trend)
        .environment(\.smartPrices, model.smartPrices)
        .tint(Palette.gold)
        .toolbar {
            ToolbarItem(placement: .navigation) {
                Color.clear.frame(width: 118, height: 1)
            }
            .hideSharedBackgroundIfAvailable()
            ToolbarItemGroup(placement: .navigation) {
                Button(L10n.text("后退"), systemImage: "chevron.left", action: navigation.goBack)
                    .disabled(navigation.back.isEmpty)
                Button(L10n.text("前进"), systemImage: "chevron.right", action: navigation.goForward)
                    .disabled(navigation.forward.isEmpty)
            }
            ToolbarItem(placement: .navigation) {
                Text(navigation.pane.title)
                    .font(.system(size: 15, weight: .bold))
                    .padding(.leading, 4)
            }
            .hideSharedBackgroundIfAvailable()
        }
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
    }

    @ViewBuilder private var pane: some View {
        switch navigation.pane {
        case .general: GeneralPane(updater: model.updater, loginItem: model.loginItem)
        case .market: MarketPane()
        case .menubar: MenuBarPane()
        case .panel: PanelPane()
        case .appearance: AppearancePane()
        case .watchlist: WatchlistPane()
        case .converter: ConverterPane()
        case .sources: SourcesPane()
        case .about: AboutPane()
        }
    }
}

private struct SettingsSidebar: View {
    @Environment(AppModel.self) private var model
    @Environment(SettingsNavigation.self) private var navigation

    var body: some View {
        @Bindable var navigation = navigation
        let groups = SettingsPane.groups.map { $0.filter { $0.matches(navigation.query) } }.filter { !$0.isEmpty }
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)
                TextField(L10n.text("搜索设置"), text: $navigation.query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13))
                    .onSubmit {
                        if let first = groups.first?.first { navigation.go(first) }
                    }
            }
            .padding(.horizontal, 10)
            .frame(height: 30)
            .background(.primary.opacity(0.07), in: .capsule)
            .padding(.bottom, 14)

            IdentityRow()
                .padding(.bottom, 12)

            VStack(alignment: .leading, spacing: 14) {
                ForEach(groups.indices, id: \.self) { index in
                    VStack(spacing: 2) {
                        ForEach(groups[index]) { pane in
                            SidebarRow(pane: pane)
                        }
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.top, 12)
    }
}

/// Like Rex's "Server · Running": the cat, the feed and its state. Click for the 行情 pane.
private struct IdentityRow: View {
    @Environment(AppModel.self) private var model
    @Environment(SettingsNavigation.self) private var navigation
    @State private var hovering = false

    var body: some View {
        let summary = model.summary
        Button {
            navigation.go(.market)
        } label: {
            HStack(spacing: 10) {
                MascotView(mood: summary.mood, blinks: true)
                    .frame(width: 34, height: 34)
                VStack(alignment: .leading, spacing: 1) {
                    Text(L10n.text("行情源"))
                        .font(.system(size: 13, weight: .semibold))
                    HStack(spacing: 5) {
                        LiveDot(live: summary.feedLive)
                        Text(model.connection == .live ? L10n.format("已连接 · %@", summary.feedText) : summary.feedText)
                    }
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 6)
            .background(.primary.opacity(hovering ? 0.05 : 0), in: .rect(cornerRadius: 9, style: .continuous))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { hovering in withAnimation(Motion.hover) { self.hovering = hovering } }
    }
}

private struct SidebarRow: View {
    let pane: SettingsPane
    @Environment(SettingsNavigation.self) private var navigation
    @State private var hovering = false

    var body: some View {
        let selected = navigation.pane == pane
        Button {
            navigation.go(pane)
        } label: {
            HStack(spacing: 10) {
                SquircleIcon(symbol: pane.symbol, colors: pane.colors)
                Text(pane.title)
                    .font(.system(size: 13, weight: selected ? .semibold : .medium))
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 7)
            .frame(height: 32)
            .background {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(selected ? AnyShapeStyle(Palette.sidebarSelection) : AnyShapeStyle(.primary.opacity(hovering ? 0.04 : 0)))
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { hovering in withAnimation(Motion.hover) { self.hovering = hovering } }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

extension SettingsPane {
    /// Sidebar groups, separated by extra space.
    static let groups: [[SettingsPane]] = [[.general, .market, .sources], [.menubar, .panel, .appearance], [.watchlist, .converter], [.about]]

    var title: String {
        switch self {
        case .general: L10n.text("通用")
        case .market: L10n.text("行情")
        case .menubar: L10n.text("状态栏")
        case .panel: L10n.text("面板")
        case .appearance: L10n.text("外观")
        case .watchlist: L10n.text("自选")
        case .converter: L10n.text("换算")
        case .sources: L10n.text("数据源")
        case .about: L10n.text("关于")
        }
    }

    var symbol: String {
        switch self {
        case .general: "gearshape.fill"
        case .market: "waveform.path.ecg"
        case .menubar: "menubar.rectangle"
        case .panel: "rectangle.on.rectangle"
        case .appearance: "paintpalette.fill"
        case .watchlist: "star.fill"
        case .converter: "arrow.left.arrow.right"
        case .sources: "antenna.radiowaves.left.and.right"
        case .about: "info"
        }
    }

    var colors: [Color] {
        func c(_ hex: UInt32) -> Color { Color(nsColor: NSColor(hex: hex)) }
        switch self {
        case .general: return [c(0x9AA0AA), c(0x5E636D)]
        case .market: return [c(0x3DDC97), c(0x12A56A)]
        case .menubar: return [c(0x4DA3FF), c(0x1E6FE0)]
        case .panel: return [c(0x7F7BFF), c(0x4B44D6)]
        case .appearance: return [c(0xFF8A5C), c(0xC94BE0)]
        case .watchlist: return [c(0xFFD15A), c(0xE39B12)]
        case .converter: return [c(0x3FD2C7), c(0x108F97)]
        case .sources: return [c(0x5A6474), c(0x2C333E)]
        case .about: return [c(0xB4B8BF), c(0x7C818A)]
        }
    }

    /// Words the sidebar search also matches, beyond the title.
    var keywords: [String] {
        switch self {
        case .general: [L10n.text("更新"), L10n.text("登录时启动"), L10n.text("招财猫"), L10n.text("退出")]
        case .market: [L10n.text("刷新频率"), L10n.text("连接"), L10n.text("走势图"), L10n.text("盘前"), L10n.text("盘后"), L10n.text("夜盘")]
        case .menubar: [L10n.text("排列"), L10n.text("轮播"), L10n.text("双行"), L10n.text("单色"), L10n.text("固定")]
        case .panel: [L10n.text("换算托盘"), L10n.text("密度"), L10n.text("蜡烛图"), L10n.text("微光")]
        case .appearance: [L10n.text("颜色方案"), L10n.text("深色"), L10n.text("浅色"), L10n.text("涨跌颜色"), L10n.text("价格精度")]
        case .watchlist: [L10n.text("导入"), L10n.text("搜索"), "TradingView", L10n.text("账号"), L10n.text("同步")]
        case .converter: [L10n.text("货币"), L10n.text("默认金额")]
        case .sources: ["TradingView", L10n.text("腾讯"), L10n.text("长桥"), "Longbridge", L10n.text("连接"), L10n.text("代理"), L10n.text("网络"), L10n.text("图标")]
        case .about: [L10n.text("版本"), L10n.text("许可证")]
        }
    }

    func matches(_ query: String) -> Bool {
        let query = query.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return true }
        return ([title] + keywords).contains { $0.localizedCaseInsensitiveContains(query) }
    }
}

private extension ToolbarContent {
    @ToolbarContentBuilder
    func hideSharedBackgroundIfAvailable() -> some ToolbarContent {
        if #available(macOS 26, *) {
            sharedBackgroundVisibility(.hidden)
        } else {
            self
        }
    }
}
