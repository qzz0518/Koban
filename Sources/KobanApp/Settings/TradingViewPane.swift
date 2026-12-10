import KobanCore
import SwiftUI

/// The optional TradingView account link. TradingView meters every call, so nothing here
/// talks to it except the buttons the user presses (and one list refresh right after sign-in).
struct TradingViewPane: View {
    static let followedKey = "tradingViewFollowedList"

    @Environment(AppModel.self) private var model
    @AppStorage(TradingViewPane.followedKey) private var followedID = ""
    @State private var error: String?
    @State private var busy: Set<String> = []
    @State private var notes: [String: String] = [:]
    @State private var signInTask: Task<Void, Never>?
    @State private var confirmingDisconnect = false

    var body: some View {
        let account = model.account
        VStack(alignment: .leading, spacing: 24) {
            if account.state == .signedIn {
                SettingsCard {
                    HStack(spacing: 12) {
                        SquircleIcon(symbol: "checkmark", colors: SettingsPane.market.colors, size: 30)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(L10n.text("已连接"))
                                .font(.system(size: 13.5, weight: .semibold))
                            Text(account.lastSynced.map { L10n.format("上次同步 %@", $0.formatted(.relative(presentation: .named))) } ?? L10n.text("还没有同步过"))
                                .font(.system(size: 11.5))
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        if busy.contains("sync") { ProgressView().controlSize(.small) }
                        PillButton(title: L10n.text("同步"), action: sync)
                            .disabled(!busy.isEmpty)
                        PillButton(title: L10n.text("断开连接…")) { confirmingDisconnect = true }
                    }
                    .padding(14)
                    if let error {
                        ErrorLine(text: error, retry: sync)
                            .padding(14)
                    }
                }

                SettingsSection(title: L10n.text("TradingView 自选表")) {
                    SettingsCard {
                        if account.watchlists.isEmpty {
                            SettingRow(title: L10n.text("没有自选表。点“同步”读取。")) { EmptyView() }
                        }
                        ForEach(account.watchlists) { list in
                            ListRow(list: list, busy: busy.contains(list.id), note: notes[list.id], followed: followedBinding(list.id),
                                    onLoad: { load(list.id) }, onImport: { importAll(list) })
                                .disabled(!busy.isEmpty && !busy.contains(list.id))
                                .padding(.horizontal, 14)
                                .padding(.vertical, 10)
                        }
                    }
                    Footnote(text: L10n.text("TradingView 会限制每天的调用次数，所以 Koban 只在你点击同步时读取。"))
                }
            } else {
                SettingsCard {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack(spacing: 12) {
                            SquircleIcon(symbol: "link", colors: SettingsPane.sources.colors, size: 34)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(L10n.text("连接 TradingView 账号"))
                                    .font(.system(size: 13.5, weight: .semibold))
                                Text(L10n.text("可选功能。连接后可以从你的 TradingView 自选表里快速添加资产。"))
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        Text(L10n.text("需要 TradingView 付费套餐；Koban 只读取自选表，不会修改你的账号。"))
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        if account.state == .signingIn {
                            HStack(spacing: 8) {
                                ProgressView().controlSize(.small)
                                Text(L10n.text("在浏览器中完成登录…"))
                                    .foregroundStyle(.secondary)
                                Spacer()
                                PillButton(title: L10n.text("取消")) {
                                    signInTask?.cancel()
                                    model.account.cancelSignIn()
                                }
                            }
                        } else {
                            PillButton(title: L10n.text("连接 TradingView…"), prominent: true, action: signIn)
                        }
                        Text(L10n.text("请先在浏览器里登录 TradingView，再点连接；未登录时授权页会显示 403。"))
                            .font(.system(size: 11))
                            .foregroundStyle(.tertiary)
                            .fixedSize(horizontal: false, vertical: true)
                        if let error {
                            ErrorLine(text: error, retry: signIn)
                        }
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .alert(L10n.text("断开 TradingView？"), isPresented: $confirmingDisconnect) {
            Button(L10n.text("断开连接"), role: .destructive, action: disconnect)
            Button(L10n.text("取消"), role: .cancel) {}
        } message: {
            Text(L10n.text("已加入 Koban 的资产会保留。"))
        }
    }

    private func followedBinding(_ id: String) -> Binding<Bool> {
        Binding(get: { followedID == id }, set: { followedID = $0 ? id : "" })
    }

    private func signIn() {
        error = nil
        signInTask = Task {
            do {
                try await model.account.signIn()
                try await model.account.refreshLists()
            } catch is CancellationError {
            } catch AccountError.cancelled {
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    private func disconnect() {
        model.account.signOut()
        followedID = ""
        notes = [:]
        error = nil
    }

    /// One call for the list names, plus one for the followed list, whose new symbols are added.
    private func sync() {
        run("sync") {
            try await model.account.refreshLists()
            guard !followedID.isEmpty, model.account.watchlists.contains(where: { $0.id == followedID }) else { return }
            try await model.account.load(followedID)
            if let symbols = model.account.watchlists.first(where: { $0.id == followedID })?.symbols {
                let result = await model.importSymbols(symbols)
                notes[followedID] = L10n.format("已添加 %d 个，%d 个已存在", result.added, result.existing)
            }
        }
    }

    private func load(_ id: String) {
        run(id) { try await model.account.load(id) }
    }

    private func importAll(_ list: TradingViewAccount.Watchlist) {
        guard let symbols = list.symbols else { return }
        run(list.id) {
            let result = await model.importSymbols(symbols)
            notes[list.id] = L10n.format("已添加 %d 个，%d 个已存在", result.added, result.existing)
        }
    }

    private func run(_ key: String, _ work: @escaping () async throws -> Void) {
        error = nil
        busy.insert(key)
        Task {
            defer { busy.remove(key) }
            do { try await work() } catch is CancellationError {} catch { self.error = error.localizedDescription }
        }
    }
}

private struct ListRow: View {
    let list: TradingViewAccount.Watchlist
    let busy: Bool
    let note: String?
    @Binding var followed: Bool
    let onLoad: () -> Void
    let onImport: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(list.name)
                Text(note ?? list.symbols.map { L10n.format("%d 个代码", $0.count) } ?? L10n.text("未载入"))
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if busy { ProgressView().controlSize(.small) }
            if list.symbols == nil {
                PillButton(title: L10n.text("载入"), action: onLoad)
            } else {
                Toggle(L10n.text("跟随"), isOn: $followed)
                    .toggleStyle(SteadySwitch())
                    .labelsHidden()
                    .help(L10n.text("每次同步时，自动加入这个列表里的新代码。"))
                Text(L10n.text("跟随"))
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                PillButton(title: L10n.text("导入全部"), action: onImport)
            }
        }
    }
}

struct ErrorLine: View {
    let text: String
    let retry: () -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.yellow)
            Text(text)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer()
            PillButton(title: L10n.text("重试"), action: retry)
        }
        .font(.callout)
    }
}
