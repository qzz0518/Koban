import AppKit
import KobanCore

@main
enum Main {
    static func main() {
        setvbuf(stdout, nil, _IOLBF, 0)
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        // The release bundle sets LSUIElement; a bare binary has to ask.
        app.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) { app.run() }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var model: AppModel!
    private var statusItem: StatusItemController!
    private lazy var settings = SettingsWindowController(model: model)
    private var gallery: NSWindow?

    func applicationDidFinishLaunching(_ notification: Notification) {
        model = AppModel()
        statusItem = StatusItemController(model: model)
        model.showSettings = { [weak self] pane in self?.showSettings(pane) }
        model.closePanel = { [weak self] in self?.statusItem.closePanel() }
        NSApp.mainMenu = mainMenu()

        switch model.debug.show {
        // The menu bar places the item a moment after launch; the panel hangs from it.
        case "panel", "popover":
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self.statusItem.openPanel(capture: true) }
            // `-KobanReopen <ms>`: closes the panel 2 s in and opens it again after <ms>; `-KobanReopen none` leaves it closed.
            if let value = UserDefaults.standard.string(forKey: "KobanReopen") {
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                    self.statusItem.closePanel()
                    guard let reopen = Double(value) else { return }
                    DispatchQueue.main.asyncAfter(deadline: .now() + reopen / 1000) { self.statusItem.openPanel(capture: true) }
                }
            }
        case "settings":
            showSettings(model.debug.settingsPane)
            if UserDefaults.standard.object(forKey: "KobanReopen") != nil {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { self.settings.close() }
                DispatchQueue.main.asyncAfter(deadline: .now() + 2.2) { self.showSettings(nil) }
            }
        case "gallery": gallery = DebugGallery.show(model: model)
        case "share":
            // Renders the share card for -KobanExpand to -KobanShare <path>, then quits.
            Task {
                let asset = model.preferences.watchlist.first { $0.id == model.debug.expand } ?? model.preferences.watchlist[0]
                let range = model.debug.range ?? .day
                await model.loadChart(asset.id, range)
                if let id = asset.logos.first {
                    await LogoStore.shared.load(id)
                    // The status item may have started the same download first.
                    for _ in 0..<40 where LogoStore.shared.entries[id].map({ if case .loading = $0 { true } else { false } }) ?? false {
                        try? await Task.sleep(for: .milliseconds(100))
                    }
                }
                ShareCard.copy(asset: asset, range: range, model: model)
            }
        default: break
        }
    }

    private func showSettings(_ pane: SettingsPane?) {
        statusItem.closePanel()
        settings.show(pane)
    }

    /// Opening Koban again (Finder, Spotlight, `open`) is the way back in, also when the menu bar has hidden the item.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showSettings(nil)
        return false
    }

    @objc func openSettings(_ sender: Any?) { showSettings(nil) }
    @objc func openAbout(_ sender: Any?) { showSettings(.about) }
    @objc func checkForUpdates(_ sender: Any?) { model.updater.checkForUpdates() }

    /// Invisible for an accessory app, but it is what makes ⌘C, ⌘V, ⌘A, ⌘Z, ⌘, and ⌘Q work.
    private func mainMenu() -> NSMenu {
        let main = NSMenu()
        let app = NSMenu()
        app.addItem(withTitle: L10n.text("关于 Koban"), action: #selector(openAbout(_:)), keyEquivalent: "").target = self
        app.addItem(withTitle: L10n.text("设置…"), action: #selector(openSettings(_:)), keyEquivalent: ",").target = self
        app.addItem(withTitle: L10n.text("检查更新…"), action: #selector(checkForUpdates(_:)), keyEquivalent: "").target = self
        app.addItem(.separator())
        app.addItem(withTitle: L10n.text("关闭窗口"), action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        app.addItem(withTitle: L10n.text("退出 Koban"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        main.addItem(withTitle: "Koban", action: nil, keyEquivalent: "").submenu = app

        let edit = NSMenu(title: L10n.text("编辑"))
        edit.addItem(withTitle: L10n.text("撤销"), action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: L10n.text("重做"), action: Selector(("redo:")), keyEquivalent: "Z")
        edit.addItem(.separator())
        edit.addItem(withTitle: L10n.text("剪切"), action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: L10n.text("拷贝"), action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: L10n.text("粘贴"), action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: L10n.text("全选"), action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        main.addItem(withTitle: edit.title, action: nil, keyEquivalent: "").submenu = edit
        return main
    }
}
