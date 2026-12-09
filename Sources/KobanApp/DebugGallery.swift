import AppKit
import KobanCore
import SwiftUI

/// `-KobanShow gallery`: the mascot beside the icon artwork, its moods, and every menu bar layout and colour mode,
/// in one window that never takes focus. For screenshots and design review only.
@MainActor
enum DebugGallery {
    static func show(model: AppModel) -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 760), styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = NSHostingView(rootView: GalleryView().environment(model).environment(HoverState()))
        window.level = .floating
        DebugOptions.placeForCapture(window)
        window.orderFrontRegardless()
        print("KOBAN_WINDOW gallery \(window.windowNumber)")
        return window
    }
}

private struct GalleryView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            // Icon artwork beside the live mascot on the same green, at 120 and 30 pt.
            HStack(alignment: .center, spacing: 24) {
                artwork
                    .frame(width: 120, height: 120)
                    .clipShape(.rect(cornerRadius: 27, style: .continuous))
                ZStack {
                    LinearGradient(colors: [Palette.brandTop, Palette.brandBottom], startPoint: .top, endPoint: .bottom)
                    MascotView(mood: .neutral, blinks: false)
                        .frame(width: 104, height: 104)
                        .offset(y: 10)
                }
                .frame(width: 120, height: 120)
                .clipShape(.rect(cornerRadius: 27, style: .continuous))
                artwork
                    .frame(width: 30, height: 30)
                    .clipShape(.rect(cornerRadius: 7, style: .continuous))
                MascotView(mood: .neutral, blinks: false).frame(width: 30, height: 30)
                MascotView(mood: .neutral, blinks: false).frame(width: 20, height: 20)
                MascotGlyph().frame(width: 17, height: 17)
                Spacer()
            }
            HStack(spacing: 18) {
                ForEach(MascotMood.allCases, id: \.self) { mood in
                    VStack(spacing: 6) {
                        MascotView(mood: mood, blinks: false).frame(width: 84, height: 84)
                        Text(mood.rawValue).font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
                    }
                }
                VStack(spacing: 6) {
                    MascotView(mood: .neutral, look: -1, blinks: false).frame(width: 84, height: 84)
                    Text(verbatim: "look ←").font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
                }
                VStack(spacing: 6) {
                    MascotView(mood: .neutral, look: 1, blinks: false).frame(width: 84, height: 84)
                    Text(verbatim: "look →").font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
                }
            }
            VStack(alignment: .leading, spacing: 8) {
                ForEach(Preferences.MenuBarLayout.allCases, id: \.self) { layout in
                    ForEach(Preferences.MenuBarColoring.allCases, id: \.self) { coloring in
                        HStack(spacing: 8) {
                            Text(verbatim: "\(layout.rawValue) · \(coloring.rawValue)")
                                .font(.system(size: 11, weight: .medium).monospaced())
                                .foregroundStyle(.secondary)
                                .frame(width: 120, alignment: .leading)
                            strip(layout, coloring, dark: false)
                            strip(layout, coloring, dark: true)
                        }
                    }
                }
            }
        }
        .padding(24)
        .frame(width: 900, height: 760, alignment: .topLeading)
        .background(Palette.window)
    }

    private func strip(_ layout: Preferences.MenuBarLayout, _ coloring: Preferences.MenuBarColoring, dark: Bool) -> some View {
        MenuBarView(alignment: .trailing, layout: layout, coloring: coloring)
            .frame(height: 24)
            .padding(.horizontal, 10)
            .frame(width: 330)
            .background(dark ? Color(nsColor: NSColor(hex: 0x1F2433)) : Color(nsColor: NSColor(hex: 0xE9EEF5)), in: .rect(cornerRadius: 6))
            .environment(\.colorScheme, dark ? .dark : .light)
    }

    @ViewBuilder private var artwork: some View {
        #if DEBUG
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../Resources/AppIcon-artwork.png").standardizedFileURL
        if let image = NSImage(contentsOf: url) { Image(nsImage: image).resizable() } else { Color.gray }
        #else
        Color.gray
        #endif
    }
}
