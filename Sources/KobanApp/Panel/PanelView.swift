import KobanCore
import SwiftUI

/// The whole panel: a shell hanging from the top edge of a transparent window, with room for its shadow.
/// The shell's own open and close are Core Animation on the hosting layer (see `PanelController`).
struct PanelRoot: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        PanelShell()
            .frame(width: PanelMetrics.width)
            .padding(.top, PanelMetrics.topMargin)
            .padding(.horizontal, PanelMetrics.margin)
            .padding(.bottom, PanelMetrics.margin)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .environment(\.trend, model.trend)
            .environment(\.smartPrices, model.smartPrices)
            .environment(\.openProgress, model.riseProgress)
            .tint(Palette.gold)
    }
}

extension EnvironmentValues {
    /// 0 … 1 while the panel opens; rows read it to rise in with a stagger.
    @Entry var openProgress: Double = 1
}

/// Tinted glass, a soft mood glow, and the content.
private struct PanelShell: View {
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var colorScheme
    @State private var contentHeight: CGFloat = 0

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 26, style: .continuous)
        let dark = colorScheme == .dark
        VStack(spacing: 0) {
            PanelHeader()
                .padding(.horizontal, 12)
                .padding(.top, 10)
                .padding(.bottom, 8)
                .zIndex(1)
            ScrollViewReader { proxy in
            ScrollView {
                ZStack(alignment: .top) {
                    if model.searchActive {
                        SearchBody()
                            .transition(.opacity.combined(with: .offset(y: 4)))
                    } else {
                        MainBody()
                            .transition(.opacity.combined(with: .offset(y: 4)))
                    }
                }
                .padding(.bottom, 12)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
            }
            .scrollIndicators(.never)
            .scrollBounceBehavior(.basedOnSize)
            .softTopScrollEdge()
            .frame(height: min(max(contentHeight, 60), PanelMetrics.maxHeight - 62))
            // The spotlight card (or the keyboard row) always comes fully into view.
            .task(id: model.spotlightID ?? model.keyboardRow) {
                guard let id = model.spotlightID ?? model.keyboardRow else { return }
                try? await Task.sleep(for: .milliseconds(model.spotlightID == nil ? 0 : 120))
                withAnimation(Motion.spring) { proxy.scrollTo(id, anchor: model.spotlightID == nil ? nil : .bottom) }
            }
            }
        }
        .animation(Motion.spring, value: model.searchActive)
        .background {
            ZStack {
                // Glass under a tint heavy enough that text stays readable over any wallpaper or window.
                if #available(macOS 26, *) {
                    Color.clear.glassEffect(.regular, in: shape)
                } else {
                    BehindWindowMaterial()
                        .clipShape(shape)
                }
                shape.fill(Palette.shell.opacity(dark ? 0.78 : 0.84))
                MoodGlow()
            }
        }
        .clipShape(shape)
        .overlay {
            // The 0.5 pt specular edge, bright at the top and gone by the middle.
            shape.strokeBorder(LinearGradient(colors: [.white.opacity(dark ? 0.2 : 0.9), .white.opacity(dark ? 0.04 : 0.3), .black.opacity(dark ? 0.3 : 0.08)], startPoint: .top, endPoint: .bottom), lineWidth: 0.5)
        }
        .shadow(color: .black.opacity(dark ? 0.5 : 0.16), radius: 22, y: 12)
        .overlay(alignment: .bottom) { Toast() }
    }
}

/// A very soft wash at the top: emerald when most of the watchlist is up, coral when down, pale gold when flat or closed.
private struct MoodGlow: View {
    @Environment(AppModel.self) private var model
    @Environment(\.trend) private var trend
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let summary = model.summary
        let quiet = summary.mood == .sleepy || summary.up == summary.down
        let color = quiet ? Palette.champagne : trend.color(Double(summary.up - summary.down))
        RadialGradient(colors: [color.opacity(colorScheme == .dark ? 0.22 : 0.16), .clear], center: UnitPoint(x: 0.3, y: 0), startRadius: 0, endRadius: 300)
            .opacity(model.preferences.ambientGlow ? 1 : 0)
            .animation(.easeOut(duration: 0.28), value: model.preferences.ambientGlow)
            .allowsHitTesting(false)
    }
}

private struct Toast: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let text = model.toast {
            toastSurface(
                Label(text, systemImage: "checkmark")
                    .font(.system(size: 12, weight: .semibold))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
            )
            .padding(.bottom, 14)
            .transition(.opacity.combined(with: .offset(y: 8)))
        }
    }

    @ViewBuilder
    private func toastSurface<V: View>(_ content: V) -> some View {
        if #available(macOS 26, *) {
            content.glassEffect(.regular, in: .capsule)
        } else {
            content
                .background(.regularMaterial, in: .capsule)
                .overlay { Capsule().strokeBorder(.primary.opacity(0.12), lineWidth: 0.5) }
                .shadow(color: .black.opacity(0.18), radius: 8, y: 4)
        }
    }
}

// MARK: Header

private struct PanelHeader: View {
    @Environment(AppModel.self) private var model
    @Namespace private var glass
    @FocusState private var searchFocused: Bool

    var body: some View {
        @Bindable var model = model
        headerRow
            .overlay {
                // Outside the morph: a field inside it takes focus while its frame is still moving, and its caret
                // and prompt then stay where they began, a few points off.
                if model.searchActive {
                    SearchField(text: $model.searchText, focused: $searchFocused)
                        .transition(.opacity)
                }
            }
            .frame(height: 44)
            .onChange(of: model.searchActive, initial: true) { _, active in
                if active, !model.debug.isCapture { DispatchQueue.main.async { searchFocused = true } }
            }
    }

    @ViewBuilder private var headerRow: some View {
        if #available(macOS 26, *) {
            GlassEffectContainer(spacing: 8) {
                headerItems
            }
        } else {
            headerItems
        }
    }

    private var headerItems: some View {
        HStack(spacing: 8) {
            if model.searchActive {
                // Only the glass morphs out of the search button; the field lies over it, below.
                searchBarBackdrop
            } else {
                Identity()
                    .transition(.opacity)
                Spacer(minLength: 0)
                RoundGlassButton(title: L10n.text("搜索"), symbol: "magnifyingglass") {
                    withAnimation(Motion.spring) { model.searchActive = true }
                }
                .headerMorphID("search", in: glass)
                RoundGlassButton(title: L10n.text("设置"), symbol: "gearshape") {
                    model.closePanel()
                    model.showSettings(nil)
                }
                .headerMorphID("gear", in: glass)
            }
        }
    }

    @ViewBuilder private var searchBarBackdrop: some View {
        let base = Color.clear
            .frame(maxWidth: .infinity)
            .frame(height: 34)
        if #available(macOS 26, *) {
            base
                .glassEffect(.regular.interactive(), in: .capsule)
                .glassEffectID("search", in: glass)
        } else {
            base
                .capsuleLayer(radius: 17)
                .matchedGeometryEffect(id: "search", in: glass)
        }
    }
}

struct RoundGlassButton: View {
    let title: String
    let symbol: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        let button = Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .medium))
                .frame(width: 32, height: 32)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .help(title)
        .accessibilityLabel(title)

        if #available(macOS 26, *) {
            button
                .glassEffect(.regular.interactive(), in: .circle)
        } else {
            button
                .capsuleLayer(radius: 16, highlighted: hovering)
                .onHover { hovering in withAnimation(Motion.hover) { self.hovering = hovering } }
        }
    }
}

/// Behind-window frosted backdrop for the borderless panel on macOS 15 (before Liquid Glass).
private struct BehindWindowMaterial: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .popover
        view.blendingMode = .behindWindow
        view.state = .active
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}

private extension View {
    @ViewBuilder func softTopScrollEdge() -> some View {
        if #available(macOS 26, *) {
            scrollEdgeEffectStyle(.soft, for: .top)
        } else {
            self
        }
    }

    @ViewBuilder func headerMorphID(_ id: String, in namespace: Namespace.ID) -> some View {
        if #available(macOS 26, *) {
            glassEffectID(id, in: namespace)
        } else {
            matchedGeometryEffect(id: id, in: namespace)
        }
    }
}

/// The mascot with the feed status and the day's mood; hovering the cat swaps in a one-line summary.
private struct Identity: View {
    @Environment(AppModel.self) private var model
    @Environment(\.trend) private var trend
    @State private var hoveringCat = false

    var body: some View {
        let summary = model.summary
        HStack(spacing: 9) {
            if model.preferences.showsMascot {
                MascotView(
                    mood: summary.mood,
                    look: model.debug.look ?? 0,
                    pointer: model.debug.look == nil ? model.pointer : nil,
                    flip: model.coinFlips,
                    blinks: !model.debug.isCapture
                )
                    .frame(width: 32, height: 32)
                    .onHover { hovering in withAnimation(Motion.hover) { hoveringCat = hovering } }
            } else {
                LiveDot(live: summary.feedLive)
                    .padding(.leading, 6)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: "Koban")
                    .font(.system(size: 13, weight: .semibold))
                Group {
                    if hoveringCat || model.debug.hoverRow == "cat" {
                        Text(summaryLine(summary))
                    } else {
                        HStack(spacing: 5) {
                            if model.preferences.showsMascot { LiveDot(live: summary.feedLive) }
                            Text(summary.feedText)
                            if summary.up + summary.down > 0 {
                                Text(verbatim: "·").foregroundStyle(.tertiary)
                                Text(L10n.format("%d 涨", summary.up)).foregroundStyle(trend.color(1))
                                Text(L10n.format("%d 跌", summary.down)).foregroundStyle(trend.color(-1))
                            }
                        }
                    }
                }
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .lineLimit(1)
                .transition(.opacity)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func summaryLine(_ summary: WatchlistSummary) -> String {
        guard let leader = summary.leaderLabel else { return L10n.format("今日 %d 涨 %d 跌", summary.up, summary.down) }
        return L10n.format("今日 %d 涨 %d 跌 · %@ 领涨", summary.up, summary.down, leader)
    }
}

/// A still dot with a soft halo. It does not breathe: a never-ending animation keeps the glass panel redrawing every frame.
struct LiveDot: View {
    let live: Bool

    var body: some View {
        Circle()
            .fill(live ? Palette.emerald : Palette.flat)
            .frame(width: 6, height: 6)
            .background { Circle().fill(Palette.emerald.opacity(live ? 0.25 : 0)).frame(width: 12, height: 12).blur(radius: 2) }
            .accessibilityHidden(true)
    }
}

private struct SearchField: View {
    @Binding var text: String
    var focused: FocusState<Bool>.Binding
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.secondary)
            TextField(L10n.text("搜索"), text: $text, prompt: Text(L10n.text("搜索股票、汇率、加密货币…")))
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .focused(focused)
                .onSubmit(addFirstResult)
            Button(L10n.text("取消搜索"), systemImage: "xmark") {
                withAnimation(Motion.spring) {
                    model.searchActive = false
                    model.searchText = ""
                }
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.plain)
            .font(.system(size: 10, weight: .bold))
            .foregroundStyle(.secondary)
            .frame(width: 20, height: 20)
            .background(.primary.opacity(0.08), in: .circle)
        }
        .padding(.leading, 12)
        .padding(.trailing, 6)
        .frame(height: 34)
    }

    private func addFirstResult() {
        guard case .results(let results) = model.search else { return }
        if let first = results.assets.first(where: { model.searchKind == nil || $0.kind == model.searchKind }) ?? results.derivatives.first { model.add(first) }
    }
}
