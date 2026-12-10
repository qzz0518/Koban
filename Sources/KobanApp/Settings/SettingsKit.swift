import KobanCore
import SwiftUI

// The building blocks of the settings window, in the manner of Rex: headed sections, cards of
// hairline-separated rows, value pop-ups, icon capsules and thumbnail pickers.

struct SettingsSection<Content: View>: View {
    let title: String
    var subtitle: String?
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13.5, weight: .bold))
                if let subtitle {
                    Text(subtitle)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.leading, 2)
            content
        }
    }
}

/// A rounded card one step lighter than the window, its rows split by inset hairlines.
struct SettingsCard<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        VStack(spacing: 0) {
            Group(subviews: content) { subviews in
                ForEach(Array(subviews.enumerated()), id: \.offset) { index, subview in
                    subview
                    if index < subviews.count - 1 {
                        Rectangle()
                            .fill(.primary.opacity(0.08))
                            .frame(height: 0.5)
                            .padding(.leading, 14)
                    }
                }
            }
        }
        .background(Palette.card, in: .rect(cornerRadius: 12, style: .continuous))
    }
}

struct SettingRow<Control: View>: View {
    let title: String
    var subtitle: String?
    @ViewBuilder var control: Control

    var body: some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13))
                if let subtitle {
                    Text(subtitle)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .layoutPriority(1)
            Spacer(minLength: 8)
            control
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(minHeight: 44)
    }
}

/// A switch row.
struct ToggleRow: View {
    let title: String
    var subtitle: String?
    @Binding var isOn: Bool

    var body: some View {
        SettingRow(title: title, subtitle: subtitle) {
            Toggle(title, isOn: $isOn)
                .labelsHidden()
                .toggleStyle(SteadySwitch())
        }
    }
}

/// A switch that keeps its colour in a window that is not key. The system one greys out there, so every
/// switch in Settings blinked each time an alert (Sparkle's, say) came and went.
struct SteadySwitch: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Track(configuration: configuration)
    }

    private struct Track: View {
        let configuration: Configuration
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            Button {
                configuration.isOn.toggle()
            } label: {
                EmptyView()
            }
            .buttonStyle(SwitchButtonStyle(isOn: configuration.isOn))
            // Like the system switch, it flips on the click that brings its window forward.
            .allowsWindowActivationEvents(true)
            .opacity(isEnabled ? 1 : 0.45)
            // VoiceOver and Full Keyboard Access get the system switch this stands in for.
            .accessibilityRepresentation {
                Toggle(isOn: configuration.$isOn) { configuration.label }
            }
        }
    }

    private struct SwitchButtonStyle: ButtonStyle {
        let isOn: Bool

        func makeBody(configuration: Configuration) -> some View {
            let pressed = configuration.isPressed
            let thumbWidth: CGFloat = pressed ? 27 : 24
            let thumbOffset: CGFloat = isOn ? (34 - thumbWidth) : 0

            ZStack(alignment: .leading) {
                Capsule()
                    .fill(.primary.opacity(0.16))
                Capsule()
                    .fill(Palette.gold)
                    .opacity(isOn ? 1 : 0)
                Capsule()
                    .fill(.white)
                    .frame(width: thumbWidth, height: 16)
                    .shadow(color: .black.opacity(0.18), radius: 1.5, y: 0.5)
                    .offset(x: thumbOffset)
                    .padding(2)
            }
            .frame(width: 38, height: 20)
            .contentShape(.capsule)
            .animation(Motion.spring, value: isOn)
            .animation(Motion.hover, value: pressed)
        }
    }
}

/// The current value and a round chevron button that opens a menu of choices.
struct PopUpValue<Value: Hashable>: View {
    let options: [(Value, String)]
    @Binding var selection: Value

    var body: some View {
        Menu {
            ForEach(options, id: \.0) { option in
                Button {
                    selection = option.0
                } label: {
                    if option.0 == selection { Label(option.1, systemImage: "checkmark") } else { Text(option.1) }
                }
            }
        } label: {
            HStack(spacing: 8) {
                Text(options.first { $0.0 == selection }?.1 ?? "")
                    .font(.system(size: 13))
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 9, weight: .bold))
                    .frame(width: 22, height: 22)
                    .background(.primary.opacity(0.08), in: .circle)
            }
            .contentShape(.rect)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
    }
}

/// A row of capsules that each switch one option on or off; the last one left on stays on.
/// `selection` keeps the order of `options`.
struct ChipToggles<Value: Hashable>: View {
    let options: [(Value, String)]
    @Binding var selection: [Value]
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(spacing: 6) {
            ForEach(options, id: \.0) { option in
                let on = selection.contains(option.0)
                Button {
                    var next = Set(selection)
                    if on { next.remove(option.0) } else { next.insert(option.0) }
                    guard !next.isEmpty else { return }
                    withAnimation(Motion.spring) { selection = options.map(\.0).filter(next.contains) }
                } label: {
                    Text(option.1)
                        .font(.system(size: 12, weight: on ? .semibold : .regular))
                        .foregroundStyle(on ? .primary : .secondary)
                        .padding(.horizontal, 11)
                        .frame(height: 26)
                        .background {
                            Capsule().fill(on ? AnyShapeStyle(Palette.gold.opacity(colorScheme == .dark ? 0.32 : 0.24)) : AnyShapeStyle(.primary.opacity(0.07)))
                        }
                        .overlay {
                            Capsule().strokeBorder(Palette.gold.opacity(on ? 0.7 : 0), lineWidth: 1)
                        }
                        .contentShape(.capsule)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .fixedSize()
    }
}

/// A capsule of choices, each with an optional small icon; the chosen one sits on a raised pill.
struct CapsulePicker<Value: Hashable>: View {
    let options: [(Value, String, String?)]
    @Binding var selection: Value
    @Namespace private var namespace
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(spacing: 0) {
            ForEach(options, id: \.0) { option in
                let selected = option.0 == selection
                Button {
                    withAnimation(Motion.spring) { selection = option.0 }
                } label: {
                    HStack(spacing: 5) {
                        if let symbol = option.2 { Image(systemName: symbol).font(.system(size: 11)) }
                        Text(option.1)
                    }
                    .font(.system(size: 12, weight: selected ? .semibold : .regular))
                    .foregroundStyle(selected ? .primary : .secondary)
                    .padding(.horizontal, 11)
                    .frame(height: 26)
                    .background {
                        if selected {
                            Capsule()
                                .fill(.white.opacity(colorScheme == .dark ? 0.14 : 1))
                                .shadow(color: .black.opacity(colorScheme == .dark ? 0.35 : 0.12), radius: 1.5, y: 0.5)
                                .matchedGeometryEffect(id: "choice", in: namespace)
                        }
                    }
                    .contentShape(.capsule)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(2)
        .background(.primary.opacity(0.07), in: .capsule)
        .fixedSize()
    }
}

/// A row of thumbnail tiles; the chosen one is ringed in gold with a gap, its caption bold.
struct TilePicker<Value: Hashable, Thumbnail: View>: View {
    let options: [(Value, String)]
    @Binding var selection: Value
    var size = CGSize(width: 96, height: 72)
    @ViewBuilder var thumbnail: (Value) -> Thumbnail

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            ForEach(options, id: \.0) { option in
                let selected = option.0 == selection
                Button {
                    withAnimation(Motion.spring) { selection = option.0 }
                } label: {
                    VStack(spacing: 7) {
                        WallpaperTile { thumbnail(option.0) }
                            .frame(width: size.width, height: size.height)
                            .padding(4)
                            .overlay {
                                RoundedRectangle(cornerRadius: 16, style: .continuous)
                                    .strokeBorder(Palette.gold, lineWidth: 2)
                                    .opacity(selected ? 1 : 0)
                            }
                        Text(option.1)
                            .font(.system(size: 12, weight: selected ? .semibold : .regular))
                            .foregroundStyle(selected ? .primary : .secondary)
                            .fixedSize()
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(PressScale())
                .accessibilityLabel(option.1)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .fixedSize()
    }
}

/// Every thumbnail sits on the same miniature desktop: a calm wallpaper a step brighter than the window,
/// deep indigo in dark mode and soft periwinkle in light, crossed by two soft diagonal sweeps of light.
struct Wallpaper: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let dark = colorScheme == .dark
        GeometryReader { geometry in
            let w = geometry.size.width, h = geometry.size.height
            ZStack {
                LinearGradient(
                    colors: dark ? [Color(nsColor: NSColor(hex: 0x1B2A4E)), Color(nsColor: NSColor(hex: 0x2A3F74))]
                        : [Color(nsColor: NSColor(hex: 0xDCE4FA)), Color(nsColor: NSColor(hex: 0xB4C5EE))],
                    startPoint: .topLeading, endPoint: .bottomTrailing)
                Path { path in
                    path.move(to: CGPoint(x: w * 0.30, y: 0))
                    path.addLine(to: CGPoint(x: w * 0.62, y: 0))
                    path.addLine(to: CGPoint(x: w * 0.22, y: h))
                    path.addLine(to: CGPoint(x: -w * 0.10, y: h))
                    path.closeSubpath()
                }
                .fill(.white.opacity(dark ? 0.06 : 0.22))
                Path { path in
                    path.move(to: CGPoint(x: w * 0.78, y: 0))
                    path.addLine(to: CGPoint(x: w * 0.92, y: 0))
                    path.addLine(to: CGPoint(x: w * 0.56, y: h))
                    path.addLine(to: CGPoint(x: w * 0.42, y: h))
                    path.closeSubpath()
                }
                .fill(.white.opacity(dark ? 0.04 : 0.16))
            }
        }
    }
}

/// A thumbnail tile: the wallpaper, rounded, with a hairline edge.
struct WallpaperTile<Content: View>: View {
    @ViewBuilder var content: Content
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ZStack {
            Wallpaper()
            content
        }
        .clipShape(.rect(cornerRadius: 12, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.white.opacity(colorScheme == .dark ? 0.1 : 0.4), lineWidth: 0.5) }
    }
}

/// A 20 pt squircle with a gradient and a white symbol, lit from the top.
struct SquircleIcon: View {
    let symbol: String
    let colors: [Color]
    var size: CGFloat = 20

    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
            .fill(LinearGradient(colors: colors, startPoint: .top, endPoint: .bottom))
            .overlay {
                RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
                    .strokeBorder(LinearGradient(colors: [.white.opacity(0.45), .white.opacity(0.05)], startPoint: .top, endPoint: .bottom), lineWidth: 0.5)
            }
            .overlay {
                Image(systemName: symbol)
                    .font(.system(size: size * 0.55, weight: .semibold))
                    .foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.2), radius: 0.5, y: 0.5)
            }
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

/// A capsule action button in the settings window.
struct PillButton: View {
    let title: String
    var prominent = false
    let action: () -> Void
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12.5, weight: .medium))
                .padding(.horizontal, 14)
                .frame(height: 28)
                .foregroundStyle(prominent ? AnyShapeStyle(Color.black.opacity(0.85)) : AnyShapeStyle(.primary))
                .background(prominent ? AnyShapeStyle(Palette.gold) : AnyShapeStyle(.primary.opacity(colorScheme == .dark ? 0.1 : 0.07)), in: .capsule)
                .contentShape(.capsule)
                .opacity(isEnabled ? 1 : 0.45)
        }
        .buttonStyle(PressScale())
    }
}

extension View {
    /// A plain text field on a light capsule, as the settings rows use.
    func capsuleField(width: CGFloat) -> some View {
        textFieldStyle(.plain)
            .font(.system(size: 13))
            .frame(width: width)
            .padding(.horizontal, 10)
            .frame(height: 28)
            .background(.primary.opacity(0.07), in: .capsule)
    }
}

/// A small informational footnote under a card.
struct Footnote: View {
    let text: String

    var body: some View {
        Label {
            Text(text)
        } icon: {
            Image(systemName: "info.circle")
        }
        .font(.system(size: 11.5))
        .foregroundStyle(.secondary)
        .padding(.leading, 2)
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// Drag-to-reorder for rows of a card. Grouped forms ignore `onMove` on macOS; drag and drop does not.
struct Reorderable<Item>: ViewModifier {
    let itemID: String
    @Binding var items: [Item]
    let id: KeyPath<Item, String>
    @State private var isTargeted = false

    func body(content: Content) -> some View {
        content
            .contentShape(.rect)
            .draggable(itemID)
            .dropDestination(for: String.self) { dropped, _ in
                guard let moved = dropped.first,
                      let from = items.firstIndex(where: { $0[keyPath: id] == moved }),
                      let to = items.firstIndex(where: { $0[keyPath: id] == itemID }), from != to else { return false }
                withAnimation(Motion.spring) {
                    items.move(fromOffsets: [from], toOffset: to > from ? to + 1 : to)
                }
                return true
            } isTargeted: { isTargeted = $0 }
            // The dragged row takes the target's place, so the whole target lights up rather than an edge.
            .background(Palette.gold.opacity(isTargeted ? 0.14 : 0))
    }
}

extension View {
    func reorderable<Item>(_ itemID: String, in items: Binding<[Item]>, id: KeyPath<Item, String>) -> some View {
        modifier(Reorderable(itemID: itemID, items: items, id: id))
    }
}

/// Logo, label and name, with trailing controls and a grab handle.
struct AssetListRow<Trailing: View>: View {
    let asset: Asset
    @ViewBuilder let trailing: Trailing

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "line.3.horizontal")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.tertiary)
            AssetLogo(asset: asset, size: 22)
            Text(asset.label)
                .font(.system(size: 13, weight: .medium))
            Text(asset.displayName)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer(minLength: 8)
            trailing
        }
        .padding(.horizontal, 14)
        .frame(height: 42)
    }
}

/// A miniature Koban panel, for thumbnails.
struct MiniPanel: View {
    var dark: Bool

    var body: some View {
        let ink = dark ? Color.white : Color.black
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 3) {
                Circle().fill(Color(nsColor: NSColor(hex: 0xFFF8EF))).frame(width: 7, height: 7)
                    .overlay { Circle().fill(Palette.gold).frame(width: 3, height: 2.4).offset(y: -2) }
                Capsule().fill(ink.opacity(0.35)).frame(width: 16, height: 2.5)
                Spacer(minLength: 0)
                Circle().fill(ink.opacity(0.15)).frame(width: 5, height: 5)
            }
            HStack(spacing: 2) {
                ForEach(0..<3, id: \.self) { index in
                    RoundedRectangle(cornerRadius: 2).fill(ink.opacity(0.1)).frame(height: 9)
                        .overlay { if index == 0 { RoundedRectangle(cornerRadius: 2).strokeBorder(Palette.gold, lineWidth: 0.6) } }
                }
            }
            ForEach(0..<3, id: \.self) { index in
                HStack(spacing: 3) {
                    Circle().fill(ink.opacity(0.25)).frame(width: 5, height: 5)
                    Capsule().fill(ink.opacity(0.3)).frame(width: 12, height: 2)
                    Spacer(minLength: 0)
                    Capsule().fill((index == 1 ? Palette.coral : Palette.emerald).opacity(0.8)).frame(width: 8, height: 3)
                }
            }
        }
        .padding(6)
        .frame(width: 58, height: 52)
        .background {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color(nsColor: NSColor(hex: dark ? 0x1B1917 : 0xF7F3EC)))
                .shadow(color: .black.opacity(0.25), radius: 3, y: 1.5)
        }
        .environment(\.colorScheme, dark ? .dark : .light)
    }
}
