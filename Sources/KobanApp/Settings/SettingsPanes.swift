import KobanCore
import SwiftUI
import UniformTypeIdentifiers

// MARK: 通用

struct GeneralPane: View {
    @ObservedObject var updater: AppUpdater
    @ObservedObject var loginItem: LoginItem
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var preferences = model.preferences
        VStack(alignment: .leading, spacing: 24) {
            SettingsCard {
                HStack(spacing: 12) {
                    ZStack(alignment: .bottomTrailing) {
                        MascotView(mood: .happy, blinks: false)
                            .frame(width: 40, height: 40)
                        Image(systemName: checked ? "checkmark.circle.fill" : updater.isConfigured ? "arrow.triangle.2.circlepath.circle.fill" : "hammer.circle.fill")
                            .font(.system(size: 15))
                            .foregroundStyle(.white, checked ? Palette.emerald : Palette.flat)
                            .background(Circle().fill(Palette.card).padding(-1.5))
                            .offset(x: 3, y: 3)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(checked ? L10n.text("Koban 已是最新版本") : "Koban " + (version ?? L10n.text("开发版本")))
                            .font(.system(size: 13.5, weight: .semibold))
                        Text([version.map { L10n.format("版本 %@（%@）", $0, build ?? "–") }, lastChecked].compactMap { $0 }.joined(separator: " · "))
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    PillButton(title: L10n.text("立即检查"), action: updater.checkForUpdates)
                        .disabled(!updater.isConfigured || !updater.canCheckForUpdates)
                }
                .padding(14)
                ToggleRow(title: L10n.text("自动检查更新"), subtitle: updater.isConfigured ? nil : L10n.text("这个版本没有配置更新源，正式版会自动检查更新。"), isOn: $updater.automaticallyChecksForUpdates)
                    .disabled(!updater.isConfigured)
            }

            SettingsSection(title: L10n.text("启动")) {
                SettingsCard {
                    ToggleRow(title: L10n.text("登录时启动"), isOn: Binding(get: { loginItem.isEnabled || loginItem.needsApproval }, set: loginItem.setEnabled))
                    if loginItem.needsApproval {
                        SettingRow(title: L10n.text("需要你的允许"), subtitle: L10n.text("需要在系统设置的“登录项”中允许 Koban。")) {
                            PillButton(title: L10n.text("打开系统设置…"), action: LoginItem.openLoginItemsSettings)
                        }
                    }
                    if let error = loginItem.lastError {
                        SettingRow(title: L10n.text("无法更改登录项"), subtitle: error) { EmptyView() }
                    }
                }
            }

            SettingsSection(title: L10n.text("个性")) {
                SettingsCard {
                    ToggleRow(title: L10n.text("显示招财猫"), subtitle: L10n.text("面板顶部的招财猫会随行情变换表情；关闭后只显示状态点。"), isOn: $preferences.showsMascot)
                }
            }

            SettingsCard {
                SettingRow(title: L10n.text("退出 Koban"), subtitle: L10n.text("状态栏里的行情会一起关闭。")) {
                    PillButton(title: L10n.text("退出")) { NSApp.terminate(nil) }
                }
            }
        }
    }

    /// Sparkle only records a check that completed, and it would have offered any newer version.
    private var checked: Bool { updater.isConfigured && updater.lastUpdateCheckDate != nil }
    private var version: String? { Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String }
    private var build: String? { Bundle.main.infoDictionary?["CFBundleVersion"] as? String }

    private var lastChecked: String {
        guard updater.isConfigured else { return L10n.text("这个版本没有配置更新源。") }
        guard let date = updater.lastUpdateCheckDate else { return L10n.text("还没有检查过") }
        return L10n.format("上次检查：%@", date.formatted(.relative(presentation: .named)))
    }
}

// MARK: 行情

struct MarketPane: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var preferences = model.preferences
        VStack(alignment: .leading, spacing: 24) {
            SettingsSection(title: L10n.text("刷新"), subtitle: L10n.text("更快更灵敏，更慢更省电。")) {
                SettingsCard {
                    SettingRow(title: L10n.text("刷新频率"), subtitle: L10n.text("行情推送到状态栏和面板的频率。")) {
                        CapsulePicker(options: Preferences.refreshChoices.map { ($0, $0 == 1 ? L10n.text("实时") : L10n.format("%d 秒", Int($0)), nil) }, selection: $preferences.refreshSeconds)
                    }
                    SettingRow(title: L10n.text("走势图刷新间隔"), subtitle: L10n.text("面板打开时，迷你走势图和图表最多多久重新读取一次。")) {
                        CapsulePicker(options: Preferences.chartRefreshChoices.map { ($0, L10n.format("%d 分钟", Int($0)), nil) }, selection: $preferences.chartRefreshMinutes)
                    }
                }
            }

            SettingsSection(title: L10n.text("显示")) {
                SettingsCard {
                    ToggleRow(
                        title: L10n.text("显示盘前盘后与夜盘价格"),
                        subtitle: L10n.text("美股在盘前、盘后和夜盘时段显示实时价格与涨跌，并同步到 1 日及更短的走势图。"),
                        isOn: $preferences.showsExtendedHours
                    )
                    ToggleRow(
                        title: L10n.text("显示盘前盘后与延迟标记"),
                        subtitle: L10n.text("在行情旁标出 已收盘、盘前、盘后、夜盘 和 延迟 N 分钟。"),
                        isOn: $preferences.showsSessionBadges
                    )
                }
            }
        }
    }
}

/// 数据源: the sources side by side, each switched on or off, put in order, and signed in to or
/// reconnected from its own row; then the network they are reached through.
struct SourcesPane: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            SourceOrderSection()
            ProxySection()
        }
    }
}

/// 取价顺序: one row per source with its coverage, state, own action and switch; drag to reorder.
private struct SourceOrderSection: View {
    @Environment(AppModel.self) private var model
    @State private var signInTask: Task<Void, Never>?
    @State private var signInError: String?
    @State private var tvSignInTask: Task<Void, Never>?
    @State private var tvError: String?
    @State private var confirmingSignOut = false

    var body: some View {
        @Bindable var preferences = model.preferences
        SettingsSection(title: L10n.text("取价顺序"), subtitle: L10n.text("每个品种按顺序取第一个有实时价的数据源，没有就往下找，走势图也一样。只开一个就只用它。拖动可调整顺序。")) {
            SettingsCard {
                ForEach(preferences.sourceOrder) { source in
                    row(source)
                        .reorderable(source.rawValue, in: $preferences.sourceOrder, id: \.rawValue)
                }
            }
            .alert(L10n.text("退出 TradingView 账号？"), isPresented: $confirmingSignOut) {
                Button(L10n.text("退出登录"), role: .destructive, action: tvSignOut)
                Button(L10n.text("取消"), role: .cancel) {}
            } message: {
                Text(L10n.text("行情照常来自 TradingView，已加入 Koban 的资产也会保留。"))
            }
            Footnote(text: L10n.text("腾讯和长桥不标明延迟，只开它们时延迟行情不会标出。腾讯没有加密货币，日股、金价和多数外汇没有走势图；长桥需要开通 OpenAPI，Koban 只读取行情，不读取账户和交易。搜索总是查腾讯，TradingView 连着时也一起查。Koban 与 TradingView、腾讯、长桥均无关联。"))
        }
    }

    private func row(_ source: DataSource) -> some View {
        let preferences = model.preferences
        let account = model.longbridge
        let needsSignIn = source == .longbridge && account.state != .signedIn
        let on = Binding(
            get: { preferences.enabledSources.contains(source) && !needsSignIn },
            set: { enabled in
                if enabled { preferences.enabledSources.insert(source) } else { preferences.enabledSources.remove(source) }
            }
        )
        return HStack(spacing: 10) {
            Image(systemName: "line.3.horizontal")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.tertiary)
            SourceIcon(source: source, size: 26)
            VStack(alignment: .leading, spacing: 2) {
                Text(source.title)
                    .font(.system(size: 13, weight: .medium))
                Text(subtitle(source, on: on.wrappedValue))
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let problem = source == .longbridge ? signInError ?? account.problem : source == .tradingView ? tvError : nil {
                    Text(problem)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 8)
            switch source {
            case .tradingView where on.wrappedValue && model.market.connection != .live:
                PillButton(title: L10n.text("重新连接")) { model.market.reconnect() }
            // The account is optional: prices need none; it brings in TradingView watchlists (自选 › 从 TradingView 导入).
            case .tradingView where model.account.state == .signingIn:
                ProgressView().controlSize(.small)
                PillButton(title: L10n.text("取消")) {
                    tvSignInTask?.cancel()
                    model.account.cancelSignIn()
                }
            case .tradingView where model.account.state == .signedIn:
                PillButton(title: L10n.text("退出登录")) { confirmingSignOut = true }
            case .tradingView:
                PillButton(title: L10n.text("登录账号…"), action: tvSignIn)
                    .help(L10n.text("可选：登录后可以在「自选」页导入你的 TradingView 自选表。行情不需要登录。"))
            case .longbridge where account.state == .signingIn:
                ProgressView().controlSize(.small)
                PillButton(title: L10n.text("取消")) {
                    signInTask?.cancel()
                    account.cancelSignIn()
                }
            case .longbridge where account.state == .signedOut:
                PillButton(title: L10n.text("登录…"), prominent: true, action: signIn)
            case .longbridge:
                PillButton(title: L10n.text("退出登录")) { account.signOut() }
            default:
                EmptyView()
            }
            if !needsSignIn {
                Toggle(source.title, isOn: on)
                    .labelsHidden()
                    .toggleStyle(SteadySwitch())
                    // The last one on stays on.
                    .disabled(on.wrappedValue && preferences.activeSources == [source])
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(minHeight: 54)
    }

    private func subtitle(_ source: DataSource, on: Bool) -> String {
        let coverage = switch source {
        case .tradingView: L10n.text("全部品种，部分交易所延迟")
        case .tencent: L10n.text("股票、外汇、金价，不用登录")
        case .longbridge: L10n.text("美股、港股、A 股，用长桥证券账号登录")
        }
        guard on else { return coverage }
        let state: Market.Connection = switch source {
        case .tradingView: model.market.connection
        case .tencent: model.market.tencentState
        case .longbridge: model.market.longbridgeState
        }
        if source == .longbridge, state == .live, model.longbridge.covered > 0 {
            return coverage + " · " + L10n.format("正在为 %d 只股票提供价格", model.longbridge.covered)
        }
        if source == .tradingView, state == .live, model.account.state == .signedIn {
            return coverage + " · " + L10n.text("已连接") + " · " + L10n.text("账号已登录，可在「自选」页导入自选表")
        }
        // Tencent and Longbridge are only asked once a source ahead of them lacks a live price.
        let waiting = source == .tradingView ? L10n.text("连接中") : L10n.text("待命")
        return coverage + " · " + (state == .live ? L10n.text("已连接") : state == .connecting ? waiting : L10n.text("连不上"))
    }

    private func tvSignIn() {
        tvError = nil
        tvSignInTask = Task {
            do {
                try await model.account.signIn()
                try await model.account.refreshLists()
            } catch is CancellationError {
            } catch AccountError.cancelled {
            } catch {
                tvError = error.localizedDescription
            }
        }
    }

    private func tvSignOut() {
        model.account.signOut()
        UserDefaults.standard.removeObject(forKey: TradingViewPane.followedKey)
        tvError = nil
    }

    private func signIn() {
        signInError = nil
        signInTask = Task {
            do {
                try await model.longbridge.signIn()
                model.preferences.useFirst(.longbridge)
            } catch is CancellationError {
            } catch AccountError.cancelled {
            } catch {
                signInError = LongbridgeAccount.describe(error)
            }
        }
    }
}

extension DataSource {
    var title: String {
        switch self {
        case .tradingView: "TradingView"
        case .tencent: L10n.text("腾讯")
        case .longbridge: L10n.text("长桥")
        }
    }
}

/// Each source's own app icon (TradingView, 腾讯自选股, Longbridge), bundled in `SourceIcons`;
/// a plain glyph when running unbundled from the build directory.
private struct SourceIcon: View {
    let source: DataSource
    let size: CGFloat

    var body: some View {
        if let url = Bundle.main.url(forResource: source.rawValue, withExtension: "png", subdirectory: "SourceIcons"),
           let image = NSImage(contentsOf: url) {
            Image(nsImage: image)
                .resizable()
                .interpolation(.high)
                .frame(width: size, height: size)
                .clipShape(.rect(cornerRadius: size * 0.225, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: size * 0.225, style: .continuous)
                        .strokeBorder(.primary.opacity(0.12), lineWidth: 0.5)
                }
                .accessibilityHidden(true)
        } else {
            SquircleIcon(symbol: "chart.xyaxis.line", colors: SettingsPane.sources.colors, size: size)
        }
    }
}

/// 网络: no proxy of its own (the system's), or a manual HTTP / SOCKS5 one applied with 应用.
private struct ProxySection: View {
    @Environment(AppModel.self) private var model
    @State private var kind: Proxy.Kind?
    @State private var host = ""
    @State private var port = ""

    var body: some View {
        let saved = model.preferences.proxy
        SettingsSection(title: L10n.text("网络"), subtitle: L10n.text("连不上行情、图表或图标时，可以让 Koban 经代理访问。")) {
            SettingsCard {
                SettingRow(title: L10n.text("代理")) {
                    CapsulePicker(options: [(nil, L10n.text("系统"), nil), (.http, "HTTP", nil), (.socks5, "SOCKS5", nil)], selection: $kind)
                }
                if kind != nil {
                    SettingRow(title: L10n.text("地址与端口"), subtitle: L10n.text("例如 Clash 的 127.0.0.1 和 7890。")) {
                        HStack(spacing: 6) {
                            TextField(L10n.text("地址"), text: $host, prompt: Text("127.0.0.1"))
                                .capsuleField(width: 110)
                                .onSubmit(apply)
                            TextField(L10n.text("端口"), text: $port, prompt: Text("7890"))
                                .capsuleField(width: 56)
                                .onSubmit(apply)
                            PillButton(title: L10n.text("应用"), prominent: true, action: apply)
                                .fixedSize()
                                .disabled(draft?.isValid != true || draft == saved)
                        }
                    }
                }
                ToggleRow(
                    title: L10n.text("图标总是走备用源"),
                    subtitle: L10n.text("TradingView 的图标服务器打不开时打开：图标直接经 images.weserv.nl 转发，不再先等原地址超时。"),
                    isOn: Bindable(model.preferences).logosViaMirror
                )
            }
            Footnote(text: saved.map { L10n.format("正在经 %@ 代理 %@:%d 连接。", $0.kind == .http ? "HTTP" : "SOCKS5", $0.host, $0.port) }
                ?? L10n.text("跟随系统设置里的代理。"))
        }
        .onAppear {
            kind = saved?.kind
            host = saved?.host ?? ""
            port = saved.map { String($0.port) } ?? ""
        }
        .onChange(of: kind) { _, kind in
            if kind == nil { model.preferences.proxy = nil } else { apply() }
        }
    }

    private var draft: Proxy? {
        kind.map { Proxy(kind: $0, host: host.trimmingCharacters(in: .whitespaces), port: Int(port) ?? 0) }
    }

    private func apply() {
        guard let draft, draft.isValid, draft != model.preferences.proxy else { return }
        model.preferences.proxy = draft
    }
}

// MARK: 状态栏

struct MenuBarPane: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var preferences = model.preferences
        let pinned = preferences.menuBar.compactMap { id in preferences.watchlist.first { $0.id == id } }
        let unpinned = preferences.watchlist.filter { !preferences.menuBar.contains($0.id) }
        VStack(alignment: .leading, spacing: 24) {
            WallpaperPreview(dark: model.menuBarIsDark)

            SettingsSection(title: L10n.text("排列")) {
                SettingsCard {
                    TilePicker(options: [(.row, L10n.text("并排")), (.carousel, L10n.text("轮播")), (.twoLine, L10n.text("双行"))], selection: $preferences.layout) { layout in
                        MenuBarThumbnail(layout: layout)
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    if model.menuBarCompaction > 0 {
                        Text(L10n.text(model.menuBarCompaction == 1 ? "状态栏空间不足，已临时改为轮播。" : "状态栏空间不足，已临时只显示图标。"))
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 14)
                            .padding(.bottom, 12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    if preferences.layout == .carousel {
                        SettingRow(title: L10n.text("轮播间隔")) {
                            HStack(spacing: 10) {
                                carouselSlider(value: $preferences.carouselSeconds)
                                    .frame(width: 180)
                                    .labelsHidden()
                                Text(L10n.format("%d 秒", Int(preferences.carouselSeconds)))
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                                    .frame(width: 40, alignment: .trailing)
                            }
                        }
                        ToggleRow(title: L10n.text("悬停时暂停"), subtitle: L10n.text("指针停在状态栏上时不切换。"), isOn: $preferences.carouselPausesOnHover)
                    }
                }
            }

            SettingsSection(title: L10n.text("显示元素")) {
                SettingsCard {
                    ToggleRow(title: L10n.text("显示图标"), isOn: $preferences.showsLogo)
                    ToggleRow(title: L10n.text("显示名称"), isOn: $preferences.showsLabel)
                    ToggleRow(title: L10n.text("显示涨跌"), isOn: $preferences.showsChange)
                    SettingRow(title: L10n.text("涨跌显示")) {
                        CapsulePicker(options: [(.percent, L10n.text("百分比"), "percent"), (.amount, L10n.text("涨跌额"), "plusminus")], selection: $preferences.changeDisplay)
                    }
                    SettingRow(title: L10n.text("涨跌配色"), subtitle: L10n.text("单色时文字随状态栏的颜色，跳动时短暂闪一下涨跌色。")) {
                        CapsulePicker(options: [(.color, L10n.text("彩色"), "paintpalette"), (.mono, L10n.text("单色"), "circle.lefthalf.filled")], selection: $preferences.menuBarColoring)
                    }
                }
            }

            SettingsSection(title: L10n.text("固定在状态栏"), subtitle: L10n.text("拖动可调整顺序。")) {
                SettingsCard {
                    if pinned.isEmpty {
                        SettingRow(title: L10n.text("还没有固定的项目"), subtitle: L10n.text("状态栏会只显示招财猫图标。")) { EmptyView() }
                    }
                    ForEach(pinned) { asset in
                        AssetListRow(asset: asset) {
                            Button(L10n.text("取消固定"), systemImage: "minus.circle.fill") { model.togglePin(asset.id) }
                                .labelStyle(.iconOnly)
                                .buttonStyle(.plain)
                                .foregroundStyle(.secondary)
                        }
                        .reorderable(asset.id, in: $preferences.menuBar, id: \.self)
                    }
                    SettingRow(title: L10n.text("固定其他自选")) {
                        Menu {
                            ForEach(unpinned) { asset in
                                Button("\(asset.label)  \(asset.displayName)") { model.togglePin(asset.id) }
                            }
                        } label: {
                            Image(systemName: "plus")
                                .font(.system(size: 11, weight: .bold))
                                .frame(width: 26, height: 26)
                                .background(.primary.opacity(0.08), in: .circle)
                        }
                        .menuStyle(.button)
                        .buttonStyle(.plain)
                        .menuIndicator(.hidden)
                        .fixedSize()
                        .disabled(unpinned.isEmpty)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func carouselSlider(value: Binding<Double>) -> some View {
        if #available(macOS 26, *) {
            Slider(value: value, in: 3...15, step: 1,
                   label: { Text(L10n.text("轮播间隔")) },
                   minimumValueLabel: { EmptyView() },
                   maximumValueLabel: { EmptyView() },
                   tick: { $0.truncatingRemainder(dividingBy: 3) == 0 ? SliderTick($0) : nil })
        } else {
            Slider(value: value, in: 3...15, step: 1) {
                Text(L10n.text("轮播间隔"))
            }
        }
    }
}

/// The real menu bar view on a wallpaper-style tile, in the menu bar's current appearance.
private struct WallpaperPreview: View {
    let dark: Bool

    var body: some View {
        ZStack(alignment: .top) {
            Wallpaper()
            HStack(spacing: 0) {
                MenuBarView(alignment: .trailing)
                    .frame(height: 24)
                Text(Date.now.formatted(.dateTime.hour().minute()))
                    .font(.system(size: 11, weight: .medium))
                    .padding(.leading, 10)
                    .fixedSize()
            }
            .padding(.horizontal, 10)
            .frame(height: 26)
            .background(dark ? Color.black.opacity(0.28) : Color.white.opacity(0.4))
        }
        .frame(height: 52)
        .frame(maxWidth: .infinity)
        .clipShape(.rect(cornerRadius: 12, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.white.opacity(dark ? 0.1 : 0.4), lineWidth: 0.5) }
        .environment(\.colorScheme, dark ? .dark : .light)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(L10n.text(dark ? "深色状态栏预览" : "浅色状态栏预览"))
    }
}

/// A tiny menu bar across the top of the wallpaper, for the 排列 tiles.
private struct MenuBarThumbnail: View {
    let layout: Preferences.MenuBarLayout
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                Spacer(minLength: 0)
                switch layout {
                case .row:
                    tick(34); tick(28)
                case .carousel:
                    VStack(spacing: 2) {
                        tick(34).opacity(0.35).offset(y: -2)
                        tick(34)
                    }
                    .frame(height: 12)
                    .clipped()
                case .twoLine:
                    twoLine; twoLine
                }
            }
            .padding(.horizontal, 6)
            .frame(height: 16)
            .background(colorScheme == .dark ? Color.black.opacity(0.25) : Color.white.opacity(0.5))
            Spacer(minLength: 0)
        }
    }

    private func tick(_ width: CGFloat) -> some View {
        HStack(spacing: 2) {
            Circle().fill(.primary.opacity(0.85)).frame(width: 5, height: 5)
            Capsule().fill(.primary.opacity(0.85)).frame(width: width * 0.45, height: 3)
            Capsule().fill(Palette.emerald).frame(width: width * 0.3, height: 3)
        }
    }

    private var twoLine: some View {
        HStack(spacing: 2) {
            Circle().fill(.primary.opacity(0.85)).frame(width: 6, height: 6)
            VStack(alignment: .leading, spacing: 1.5) {
                Capsule().fill(.primary.opacity(0.85)).frame(width: 14, height: 2.6)
                Capsule().fill(Palette.emerald).frame(width: 10, height: 2)
            }
        }
    }
}

// MARK: 面板

struct PanelPane: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var preferences = model.preferences
        VStack(alignment: .leading, spacing: 24) {
            SettingsSection(title: L10n.text("布局")) {
                SettingsCard {
                    ToggleRow(title: L10n.text("换算托盘"), subtitle: L10n.text("在自选上方显示货币换算。"), isOn: $preferences.showsTray)
                    SettingRow(title: L10n.text("自选密度")) {
                        CapsulePicker(options: [(.comfortable, L10n.text("舒适"), "rectangle.grid.1x2"), (.compact, L10n.text("紧凑"), "list.bullet")], selection: $preferences.density)
                    }
                    ToggleRow(title: L10n.text("氛围微光"), subtitle: L10n.text("面板顶部随自选的涨跌泛起一层很淡的光。"), isOn: $preferences.ambientGlow)
                }
            }
            SettingsSection(title: L10n.text("走势图")) {
                SettingsCard {
                    VStack(alignment: .leading, spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(L10n.text("显示的走势区间"))
                                .font(.system(size: 13))
                            Text(L10n.text("走势图上方可切换的区间，至少保留一个。"))
                                .font(.system(size: 11.5))
                                .foregroundStyle(.secondary)
                        }
                        ChipToggles(options: ChartRange.allCases.map { ($0, $0.title) }, selection: $preferences.chartRanges)
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    SettingRow(title: L10n.text("默认走势区间")) {
                        PopUpValue(options: preferences.chartRanges.map { ($0, $0.title) }, selection: $preferences.defaultRange)
                    }
                    VStack(alignment: .leading, spacing: 10) {
                        Text(L10n.text("图表样式"))
                            .font(.system(size: 13))
                        TilePicker(options: [(.area, L10n.text("面积线")), (.candles, L10n.text("蜡烛图"))], selection: $preferences.chartStyle) { style in
                            MiniChart(candles: style == .candles)
                        }
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }
}

/// A miniature chart card for the 图表样式 tiles, in the panel's own colours.
private struct MiniChart: View {
    var candles: Bool

    private let values: [Double] = [0.3, 0.5, 0.4, 0.62, 0.52, 0.74, 0.62, 0.86, 0.78]

    var body: some View {
        Canvas { context, size in
            let inset: CGFloat = 7
            let width = size.width - inset * 2, height = size.height - inset * 2
            func point(_ index: Int) -> CGPoint {
                CGPoint(x: inset + width * CGFloat(index) / CGFloat(values.count - 1), y: inset + height * (1 - values[index]))
            }
            if candles {
                for index in 1..<values.count {
                    let up = values[index] >= values[index - 1]
                    let color = up ? Palette.emerald : Palette.coral
                    let a = point(index - 1).y, b = point(index).y, x = point(index).x
                    var wick = Path()
                    wick.move(to: CGPoint(x: x, y: min(a, b) - 3))
                    wick.addLine(to: CGPoint(x: x, y: max(a, b) + 3))
                    context.stroke(wick, with: .color(color), lineWidth: 0.8)
                    context.fill(Path(roundedRect: CGRect(x: x - 2, y: min(a, b), width: 4, height: max(1.5, abs(a - b))), cornerRadius: 0.8), with: .color(color))
                }
            } else {
                var line = Path()
                line.addLines(values.indices.map(point))
                var area = line
                area.addLine(to: CGPoint(x: inset + width, y: size.height))
                area.addLine(to: CGPoint(x: inset, y: size.height))
                area.closeSubpath()
                context.fill(area, with: .linearGradient(Gradient(colors: [Palette.emerald.opacity(0.3), Palette.emerald.opacity(0)]), startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height)))
                context.stroke(line, with: .color(Palette.emerald), style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
            }
        }
        .frame(width: 62, height: 44)
        .background(Palette.shell, in: .rect(cornerRadius: 7, style: .continuous))
        .clipShape(.rect(cornerRadius: 7, style: .continuous))
        .shadow(color: .black.opacity(0.25), radius: 3, y: 1.5)
    }
}

// MARK: 外观

struct AppearancePane: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var preferences = model.preferences
        VStack(alignment: .leading, spacing: 24) {
            VStack(alignment: .leading, spacing: 10) {
                SettingsCard {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(L10n.text("颜色方案"))
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(.secondary)
                        TilePicker(options: [(.auto, L10n.text("自动")), (.light, L10n.text("浅色")), (.dark, L10n.text("深色"))], selection: $preferences.appearance) { appearance in
                            SchemeThumbnail(appearance: appearance)
                        }
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                Footnote(text: L10n.text("颜色方案作用于面板、设置窗口和菜单；状态栏里的行情始终跟随菜单栏。"))
            }

            SettingsSection(title: L10n.text("涨跌颜色")) {
                SettingsCard {
                    TilePicker(options: [(false, L10n.text("绿涨红跌")), (true, L10n.text("红涨绿跌"))], selection: $preferences.redUp) { redUp in
                        TrendThumbnail(redUp: redUp)
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }

            SettingsSection(title: L10n.text("数字")) {
                SettingsCard {
                    SettingRow(title: L10n.text("价格精度"), subtitle: preferences.precision == .smart ? L10n.text("智能：去掉没有意义的尾数，如 3,772.19。") : L10n.text("完整：按交易所报价的精度显示，如 3,772.190。")) {
                        CapsulePicker(options: [(.smart, L10n.text("智能"), "sparkles"), (.full, L10n.text("完整"), "number")], selection: $preferences.precision)
                    }
                }
            }
        }
    }
}

/// A miniature of Koban's own panel in each colour scheme; 自动 is split diagonally.
private struct SchemeThumbnail: View {
    let appearance: Preferences.Appearance

    var body: some View {
        switch appearance {
        case .light: MiniPanel(dark: false)
        case .dark: MiniPanel(dark: true)
        case .auto:
            ZStack {
                MiniPanel(dark: false)
                MiniPanel(dark: true)
                    .mask {
                        GeometryReader { geometry in
                            Path { path in
                                let w = geometry.size.width, h = geometry.size.height
                                path.move(to: CGPoint(x: w * 0.62, y: 0))
                                path.addLine(to: CGPoint(x: w, y: 0))
                                path.addLine(to: CGPoint(x: w, y: h))
                                path.addLine(to: CGPoint(x: w * 0.38, y: h))
                                path.closeSubpath()
                            }
                        }
                    }
            }
        }
    }
}

/// Two small charts on a panel-coloured card: one rising, one falling, in the colours the choice gives them.
private struct TrendThumbnail: View {
    let redUp: Bool

    var body: some View {
        let green = Palette.emerald, red = Palette.coral
        VStack(spacing: 5) {
            Spark(values: [0.2, 0.35, 0.3, 0.55, 0.5, 0.75, 0.85], color: redUp ? red : green)
            Spark(values: [0.85, 0.7, 0.75, 0.5, 0.55, 0.3, 0.2], color: redUp ? green : red)
        }
        .padding(7)
        .frame(width: 62, height: 44)
        .background(Palette.shell, in: .rect(cornerRadius: 7, style: .continuous))
        .shadow(color: .black.opacity(0.25), radius: 3, y: 1.5)
    }

    private struct Spark: View {
        let values: [Double]
        let color: Color

        var body: some View {
            Canvas { context, size in
                var line = Path()
                line.addLines(values.indices.map { CGPoint(x: size.width * CGFloat($0) / CGFloat(values.count - 1), y: size.height * (1 - values[$0])) })
                var area = line
                area.addLine(to: CGPoint(x: size.width, y: size.height))
                area.addLine(to: CGPoint(x: 0, y: size.height))
                area.closeSubpath()
                context.fill(area, with: .color(color.opacity(0.16)))
                context.stroke(line, with: .color(color), style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
            }
        }
    }
}

// MARK: 自选

struct WatchlistPane: View {
    @Environment(AppModel.self) private var model
    @State private var query = ""
    @State private var results: [Asset] = []
    @State private var importing = false
    @State private var importMessage: String?

    var body: some View {
        @Bindable var preferences = model.preferences
        VStack(alignment: .leading, spacing: 24) {
            SettingsSection(title: L10n.text("添加")) {
                SettingsCard {
                    HStack(spacing: 8) {
                        Image(systemName: "magnifyingglass")
                            .foregroundStyle(.secondary)
                        TextField(L10n.text("搜索"), text: $query, prompt: Text(L10n.text("搜索股票、汇率、加密货币…")))
                            .textFieldStyle(.plain)
                    }
                    .font(.system(size: 13))
                    .padding(.horizontal, 14)
                    .frame(height: 40)
                    ForEach(results.prefix(6)) { asset in
                        AssetListRow(asset: asset) {
                            AddButton(added: model.contains(asset.id)) { model.toggleWatch(asset) }
                        }
                    }
                }
            }

            SettingsSection(title: L10n.format("自选（%d）", preferences.watchlist.count), subtitle: L10n.text("拖动可调整顺序，固定的项目会显示在状态栏。")) {
                SettingsCard {
                    if preferences.watchlist.isEmpty {
                        SettingRow(title: L10n.text("自选是空的。")) { EmptyView() }
                    }
                    ForEach(preferences.watchlist) { asset in
                        AssetListRow(asset: asset) {
                            let pinned = model.isPinned(asset.id)
                            Button(L10n.text(pinned ? "从状态栏取消固定" : "固定到状态栏"), systemImage: pinned ? "pin.fill" : "pin") {
                                model.togglePin(asset.id)
                            }
                            .labelStyle(.iconOnly)
                            .buttonStyle(.plain)
                            .foregroundStyle(pinned ? AnyShapeStyle(Palette.gold) : AnyShapeStyle(.secondary))
                            .symbolEffect(.bounce, value: pinned)
                            .help(L10n.text(pinned ? "从状态栏取消固定" : "固定到状态栏"))
                            Button(L10n.text("移除"), systemImage: "minus.circle.fill") { model.remove(asset.id) }
                                .labelStyle(.iconOnly)
                                .buttonStyle(.plain)
                                .foregroundStyle(.secondary)
                                .help(L10n.text("移除"))
                        }
                        .reorderable(asset.id, in: $preferences.watchlist, id: \.id)
                    }
                }
            }

            SettingsSection(title: L10n.text("从 TradingView 导入")) {
                SettingsCard {
                    SettingRow(title: L10n.text("自选表文件"), subtitle: importMessage ?? L10n.text("导入 TradingView 导出的自选表（.txt）。")) {
                        PillButton(title: L10n.text("选择文件…")) { importing = true }
                    }
                }
                TradingViewPane()
            }
        }
        .task(id: query) {
            let text = query.trimmingCharacters(in: .whitespaces)
            guard !text.isEmpty else { results = []; return }
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            let found = try? await model.market.search(text)
            results = found.map { $0.assets.isEmpty ? $0.derivatives : $0.assets } ?? []
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.plainText, .text]) { result in
            guard case .success(let url) = result else { return }
            Task { await importFile(url) }
        }
    }

    private func importFile(_ url: URL) async {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        guard let text = try? String(contentsOf: url, encoding: .utf8) else {
            importMessage = L10n.text("无法读取这个文件。")
            return
        }
        let symbols = WatchlistImport.symbols(in: text)
        let (added, existing) = await model.importSymbols(symbols)
        let skipped = symbols.count - added - existing
        importMessage = L10n.format("已添加 %d 个，%d 个已存在，%d 个无法识别。", added, existing, skipped)
    }
}

// MARK: 换算

struct ConverterPane: View {
    @Environment(AppModel.self) private var model
    @State private var amount = ""

    var body: some View {
        @Bindable var preferences = model.preferences
        VStack(alignment: .leading, spacing: 24) {
            SettingsSection(title: L10n.text("托盘里的货币"), subtitle: L10n.format("最多 %d 种，拖动可调整顺序。", Preferences.converterLimit)) {
                SettingsCard {
                    ForEach(preferences.converter, id: \.self) { code in
                        let currency = Currency.named(code) ?? Currency.fiat[0]
                        HStack(spacing: 10) {
                            Image(systemName: "line.3.horizontal")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(.tertiary)
                            CurrencyLogo(currency: currency, size: 22)
                            Text(verbatim: code)
                                .font(.system(size: 13, weight: .medium))
                            Text(currency.name(locale: L10n.locale()))
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button(L10n.text("移除"), systemImage: "minus.circle.fill") { model.removeCurrency(code) }
                                .labelStyle(.iconOnly)
                                .buttonStyle(.plain)
                                .foregroundStyle(.secondary)
                                .disabled(preferences.converter.count <= 1)
                        }
                        .padding(.horizontal, 14)
                        .frame(height: 42)
                        .reorderable(code, in: $preferences.converter, id: \.self)
                    }
                    SettingRow(title: L10n.text("添加货币")) {
                        Menu {
                            CurrencyChoices(current: nil, used: Set(preferences.converter)) { model.addCurrency($0) }
                        } label: {
                            Image(systemName: "plus")
                                .font(.system(size: 11, weight: .bold))
                                .frame(width: 26, height: 26)
                                .background(.primary.opacity(0.08), in: .circle)
                        }
                        .menuStyle(.button)
                        .buttonStyle(.plain)
                        .menuIndicator(.hidden)
                        .fixedSize()
                        .disabled(preferences.converter.count >= Preferences.converterLimit)
                    }
                }
            }
            SettingsSection(title: L10n.text("默认金额")) {
                SettingsCard {
                    SettingRow(title: L10n.text("启动时的金额"), subtitle: L10n.text("每次启动 Koban 时，换算从这个金额开始。")) {
                        TextField(L10n.text("金额"), text: $amount)
                            .textFieldStyle(.plain)
                            .multilineTextAlignment(.trailing)
                            .font(.price(13))
                            .frame(width: 110)
                            .padding(.horizontal, 10)
                            .frame(height: 28)
                            .background(.primary.opacity(0.07), in: .capsule)
                            .onSubmit(commit)
                    }
                }
            }
        }
        .onAppear { amount = Format.editable(model.preferences.converterAmount, currency: Currency.fiat[0]) }
        .onDisappear(perform: commit)
    }

    private func commit() {
        guard let value = Format.parse(amount), value >= 0 else { return }
        model.preferences.converterAmount = value
        if !model.isEditingAmount { model.amountText = Format.editable(value, currency: Currency.named(model.source) ?? Currency.fiat[0]) }
    }
}

// MARK: 关于

struct AboutPane: View {
    var body: some View {
        let info = Bundle.main.infoDictionary ?? [:]
        let version = info["CFBundleShortVersionString"] as? String
        let build = info["CFBundleVersion"] as? String
        VStack(spacing: 8) {
            MascotView(mood: .happy, flip: 0, blinks: true)
                .frame(width: 120, height: 120)
                .padding(.bottom, 6)
            Text(verbatim: "Koban")
                .font(.system(size: 26, weight: .bold, design: .rounded))
            Text(version.map { L10n.format("版本 %@（%@）", $0, build ?? "–") } ?? L10n.text("开发版本"))
                .font(.system(size: 12))
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
            Text(L10n.text("在菜单栏里看股票、汇率、加密货币的实时价格。"))
                .font(.system(size: 13))
                .padding(.top, 6)
            HStack(spacing: 10) {
                Link(destination: URL(string: "https://github.com/qzz0518/Koban")!) {
                    HStack(spacing: 6) {
                        GitHubGlyph()
                            .fill(.primary)
                            .frame(width: 13.5, height: 13.5)
                        Text(verbatim: "GitHub")
                    }
                    .font(.system(size: 12.5, weight: .medium))
                    .padding(.horizontal, 14)
                    .frame(height: 28)
                    .background(.primary.opacity(0.08), in: .capsule)
                }
                .accessibilityLabel("GitHub")
                Link(destination: URL(string: "https://x.com/zerah_eth")!) {
                    HStack(spacing: 6) {
                        XGlyph()
                            .fill(.primary, style: FillStyle(eoFill: true))
                            .frame(width: 12, height: 12)
                        Text(verbatim: "zerah_eth")
                    }
                    .font(.system(size: 12.5, weight: .medium))
                    .padding(.horizontal, 14)
                    .frame(height: 28)
                    .background(.primary.opacity(0.08), in: .capsule)
                }
                .accessibilityLabel("X @zerah_eth")
            }
            .buttonStyle(.plain)
            .padding(.top, 10)
            Text(L10n.text("以 MIT 许可证开源。"))
                .font(.system(size: 11.5))
                .foregroundStyle(.tertiary)
                .padding(.top, 14)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 36)
    }
}

/// Official GitHub Invertocat mark (24×24 viewBox).
private struct GitHubGlyph: Shape {
    func path(in rect: CGRect) -> Path {
        let sx = rect.width / 24, sy = rect.height / 24
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: rect.minX + x * sx, y: rect.minY + y * sy)
        }
        var path = Path()
        path.move(to: p(12, 0.297))
        path.addCurve(to: p(0.000, 12.297), control1: p(5.370, 0.297), control2: p(0.000, 5.670))
        path.addCurve(to: p(8.205, 23.682), control1: p(0.000, 17.600), control2: p(3.438, 22.097))
        path.addCurve(to: p(9.025, 23.105), control1: p(8.805, 23.795), control2: p(9.025, 23.424))
        path.addCurve(to: p(9.010, 21.065), control1: p(9.025, 22.820), control2: p(9.015, 22.065))
        path.addCurve(to: p(4.968, 19.455), control1: p(5.672, 21.789), control2: p(4.968, 19.455))
        path.addCurve(to: p(3.633, 17.700), control1: p(4.422, 18.070), control2: p(3.633, 17.700))
        path.addCurve(to: p(3.717, 16.971), control1: p(2.546, 16.956), control2: p(3.717, 16.971))
        path.addCurve(to: p(5.555, 18.207), control1: p(4.922, 17.055), control2: p(5.555, 18.207))
        path.addCurve(to: p(9.050, 19.205), control1: p(6.625, 20.042), control2: p(8.364, 19.512))
        path.addCurve(to: p(9.810, 17.600), control1: p(9.158, 18.429), control2: p(9.467, 17.900))
        path.addCurve(to: p(4.344, 11.670), control1: p(7.145, 17.300), control2: p(4.344, 16.268))
        path.addCurve(to: p(5.579, 8.450), control1: p(4.344, 10.360), control2: p(4.809, 9.290))
        path.addCurve(to: p(5.684, 5.274), control1: p(5.444, 8.147), control2: p(5.039, 6.927))
        path.addCurve(to: p(8.984, 6.504), control1: p(5.684, 5.274), control2: p(6.689, 4.952))
        path.addCurve(to: p(11.984, 6.099), control1: p(9.944, 6.237), control2: p(10.964, 6.105))
        path.addCurve(to: p(14.984, 6.504), control1: p(13.004, 6.105), control2: p(14.024, 6.237))
        path.addCurve(to: p(18.269, 5.274), control1: p(17.264, 4.952), control2: p(18.269, 5.274))
        path.addCurve(to: p(18.389, 8.450), control1: p(18.914, 6.927), control2: p(18.509, 8.147))
        path.addCurve(to: p(19.619, 11.670), control1: p(19.154, 9.290), control2: p(19.619, 10.360))
        path.addCurve(to: p(14.144, 17.590), control1: p(19.619, 16.280), control2: p(16.814, 17.295))
        path.addCurve(to: p(14.954, 19.810), control1: p(14.564, 17.950), control2: p(14.954, 18.686))
        path.addCurve(to: p(14.939, 23.096), control1: p(14.954, 21.416), control2: p(14.939, 22.706))
        path.addCurve(to: p(15.764, 23.666), control1: p(14.939, 23.411), control2: p(15.149, 23.786))
        path.addCurve(to: p(24.000, 12.297), control1: p(20.565, 22.092), control2: p(24.000, 17.592))
        path.addCurve(to: p(12.000, 0.297), control1: p(24.000, 5.670), control2: p(18.627, 0.297))
        path.closeSubpath()
        return path
    }
}

/// Official X logo mark (24×24 viewBox, even-odd fill for the inner diagonal bar).
private struct XGlyph: Shape {
    func path(in rect: CGRect) -> Path {
        let sx = rect.width / 24, sy = rect.height / 24
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: rect.minX + x * sx, y: rect.minY + y * sy)
        }
        var path = Path()
        path.move(to: p(18.244, 2.25))
        path.addLine(to: p(21.552, 2.25))
        path.addLine(to: p(14.325, 10.51))
        path.addLine(to: p(22.827, 21.75))
        path.addLine(to: p(16.17, 21.75))
        path.addLine(to: p(10.956, 14.933))
        path.addLine(to: p(4.99, 21.75))
        path.addLine(to: p(1.68, 21.75))
        path.addLine(to: p(9.41, 12.915))
        path.addLine(to: p(1.254, 2.25))
        path.addLine(to: p(8.08, 2.25))
        path.addLine(to: p(12.793, 8.481))
        path.closeSubpath()

        path.move(to: p(17.083, 19.77))
        path.addLine(to: p(18.916, 19.77))
        path.addLine(to: p(7.084, 4.126))
        path.addLine(to: p(5.117, 4.126))
        path.closeSubpath()
        return path
    }
}
