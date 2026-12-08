import AppKit
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem?
    private var editorWindows: [NSWindow] = []
    private var hotkeyWindow: NSWindow?
    private var isCapturing = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        _ = CaptureService.shared.saveDirectory // ensure ~/Pictures/Grabby exists
        setupStatusItem()
        HotkeyManager.shared.register { [weak self] in
            self?.triggerCapture(.interactive)
        }
    }

    private func bringToFront(_ window: NSWindow) {
        NSApp.setActivationPolicy(.regular)
        // Temporarily float so WindowServer surfaces Grabby over active apps
        window.level = .floating
        window.orderFrontRegardless()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            window.level = .normal
            window.makeKeyAndOrderFront(nil)
            NSApp.activate()
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if let existing = editorWindows.last {
            bringToFront(existing)
            return true
        }
        if let latest = CaptureService.shared.recentCaptures(limit: 1).first,
           let data = try? Data(contentsOf: latest),
           let image = NSImage(data: data),
           let rep = NSBitmapImageRep(data: data),
           let cgImage = rep.cgImage {
            openEditor(image: image, cgImage: cgImage, existingURL: latest)
        } else {
            triggerCapture(.interactive)
        }
        return true
    }

    private func setupStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = item.button {
            let img = NSImage(systemSymbolName: "viewfinder.circle.fill", accessibilityDescription: "Grabby")
            img?.isTemplate = true
            button.image = img
            button.toolTip = "Grabby (\(HotkeyManager.shared.binding.displayString))"
        }
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        statusItem = item
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()

        let captureArea = NSMenuItem(
            title: "Capture Area / Window (\(HotkeyManager.shared.binding.displayString))",
            action: #selector(captureInteractiveAction),
            keyEquivalent: ""
        )
        captureArea.target = self
        menu.addItem(captureArea)

        let captureWin = NSMenuItem(
            title: "Capture Window",
            action: #selector(captureWindowAction),
            keyEquivalent: ""
        )
        captureWin.target = self
        menu.addItem(captureWin)

        let captureDelayed = NSMenuItem(
            title: "Capture in 3 Seconds",
            action: #selector(captureDelayedAction),
            keyEquivalent: ""
        )
        captureDelayed.target = self
        menu.addItem(captureDelayed)

        menu.addItem(.separator())

        let recentMenu = NSMenu()
        let recent = CaptureService.shared.recentCaptures(limit: 8)
        if recent.isEmpty {
            let empty = NSMenuItem(title: "No captures yet", action: nil, keyEquivalent: "")
            empty.isEnabled = false
            recentMenu.addItem(empty)
        } else {
            for url in recent {
                let item = NSMenuItem(title: url.lastPathComponent, action: #selector(openRecentCapture(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = url
                recentMenu.addItem(item)
            }
        }
        let recentRoot = NSMenuItem(title: "Recent Captures", action: nil, keyEquivalent: "")
        recentRoot.submenu = recentMenu
        menu.addItem(recentRoot)

        let openFolder = NSMenuItem(
            title: "Open ~/Pictures/Grabby",
            action: #selector(openCapturesFolder),
            keyEquivalent: ""
        )
        openFolder.target = self
        menu.addItem(openFolder)

        menu.addItem(.separator())

        let setHotkey = NSMenuItem(
            title: "Set Hotkey (\(HotkeyManager.shared.binding.displayString))...",
            action: #selector(openHotkeyRecorder),
            keyEquivalent: ""
        )
        setHotkey.target = self
        menu.addItem(setHotkey)

        menu.addItem(.separator())

        let quit = NSMenuItem(title: "Quit Grabby", action: #selector(quitApp), keyEquivalent: "q")
        quit.target = self
        menu.addItem(quit)
    }

    @objc private func captureInteractiveAction() {
        triggerCapture(.interactive)
    }

    @objc private func captureWindowAction() {
        triggerCapture(.window)
    }

    @objc private func captureDelayedAction() {
        triggerCapture(.delayed(seconds: 3))
    }

    @objc private func openRecentCapture(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL,
              let data = try? Data(contentsOf: url),
              let image = NSImage(data: data),
              let rep = NSBitmapImageRep(data: data),
              let cgImage = rep.cgImage else { return }
        openEditor(image: image, cgImage: cgImage, existingURL: url)
    }

    @objc private func openCapturesFolder() {
        NSWorkspace.shared.open(CaptureService.shared.saveDirectory)
    }

    @objc private func openHotkeyRecorder() {
        if let win = hotkeyWindow {
            win.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let recorderModel = HotkeyRecorderModel()
        let view = HotkeyRecorderWindowView(model: recorderModel) { [weak self] newBinding in
            HotkeyManager.shared.updateBinding(newBinding)
            self?.statusItem?.button?.toolTip = "Grabby (\(newBinding.displayString))"
            self?.hotkeyWindow?.close()
            self?.hotkeyWindow = nil
        } onCancel: { [weak self] in
            self?.hotkeyWindow?.close()
            self?.hotkeyWindow = nil
        }

        let hosting = NSHostingController(rootView: view)
        let window = NSWindow(contentViewController: hosting)
        window.title = "Grabby Hotkey"
        window.styleMask = [.titled, .closable]
        window.setContentSize(NSSize(width: 420, height: 220))
        window.center()
        window.isReleasedWhenClosed = false
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        hotkeyWindow = window
    }

    @objc private func quitApp() {
        NSApp.terminate(nil)
    }

    func triggerCapture(_ mode: CaptureMode) {
        guard !isCapturing else { return }
        isCapturing = true
        CaptureService.shared.capture(mode: mode) { [weak self] image, cgImage in
            guard let self else { return }
            self.isCapturing = false
            guard let image, let cgImage else { return }
            self.openEditor(image: image, cgImage: cgImage, existingURL: nil)
        }
    }

    private func openEditor(image: NSImage, cgImage: CGImage, existingURL: URL?) {
        let vm = EditorViewModel(image: image, cgImage: cgImage)
        vm.lastSavedURL = existingURL

        // Show Grabby in Cmd+Tab and Dock while an editor window is active
        NSApp.setActivationPolicy(.regular)

        // Compute comfortable window size fitted to screen
        let screenFrame = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let imgW = CGFloat(cgImage.width) / (NSScreen.main?.backingScaleFactor ?? 2.0)
        let imgH = CGFloat(cgImage.height) / (NSScreen.main?.backingScaleFactor ?? 2.0)
        let winW = min(max(imgW + 120, 880), screenFrame.width * 0.90)
        let winH = min(max(imgH + 220, 620), screenFrame.height * 0.90)

        let recentTray = RecentTrayModel()
        let hoverTip = HoverTipModel()
        var windowRef: NSWindow?
        let rootView = EditorWindowView(
            viewModel: vm,
            recentTray: recentTray,
            hoverTip: hoverTip,
            onNewCapture: { [weak self] in
                self?.triggerCapture(.interactive)
            },
            onOpenRecent: { [weak self] url in
                guard let data = try? Data(contentsOf: url),
                      let img = NSImage(data: data),
                      let rep = NSBitmapImageRep(data: data),
                      let cg = rep.cgImage else { return }
                windowRef?.close()
                self?.openEditor(image: img, cgImage: cg, existingURL: url)
            },
            onClose: {
                windowRef?.close()
            }
        )
        let hosting = NSHostingController(rootView: rootView)
        let window = NSWindow(contentViewController: hosting)
        windowRef = window
        window.title = existingURL?.lastPathComponent ?? "Grabby Editor"
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        window.setContentSize(NSSize(width: winW, height: winH))
        window.center()
        window.isReleasedWhenClosed = false
        window.collectionBehavior = [.moveToActiveSpace]

        NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification,
            object: window,
            queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            self.editorWindows.removeAll { $0 === window }
            if self.editorWindows.isEmpty {
                NSApp.setActivationPolicy(.accessory)
            }
        }

        editorWindows.append(window)
        bringToFront(window)
    }
}

final class HotkeyRecorderModel: ObservableObject {
    @Published var isListening = true
    @Published var captured: HotkeyBinding = HotkeyManager.shared.binding
    var monitor: Any?
}

struct HotkeyRecorderWindowView: View {
    @ObservedObject var model = HotkeyRecorderModel()

    let onSave: (HotkeyBinding) -> Void
    let onCancel: () -> Void

    var body: some View {
        VStack(spacing: 16) {
            Text("Press your NuPhy PrtSc key or any shortcut")
                .font(.headline)

            Text(model.isListening ? "Listening... press a key now" : model.captured.displayString)
                .font(.system(size: 20, weight: .semibold, design: .rounded))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 14)
                .background(
                    RoundedRectangle(cornerRadius: 10)
                        .fill(model.isListening ? Color.accentColor.opacity(0.15) : Color.secondary.opacity(0.12))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 10)
                        .stroke(model.isListening ? Color.accentColor : Color.secondary.opacity(0.3), lineWidth: 1.5)
                )
                .onTapGesture {
                    model.isListening = true
                }

            Text("Tip: In NuPhy Win/QMK mode, PrtSc sends F13 (matches your thinkMitters Niri Print bind). In Mac mode, PrtSc sends ⌘⇧4.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)

            HStack {
                Button("Reset to PrtSc (F13)") {
                    model.captured = .defaultPrtSc
                    model.isListening = false
                }
                Spacer()
                Button("Cancel", action: onCancel)
                Button("Save") {
                    onSave(model.captured)
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .onAppear {
            model.monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
                guard model.isListening else { return event }
                if event.keyCode == 53 && event.modifierFlags.intersection([.command, .shift, .option, .control]).isEmpty {
                    model.isListening = false
                    return nil
                }
                let mods = HotkeyBinding.carbonModifiers(from: event.modifierFlags)
                model.captured = HotkeyBinding(keyCode: UInt32(event.keyCode), carbonModifiers: mods)
                model.isListening = false
                return nil
            }
        }
        .onDisappear {
            if let monitor = model.monitor {
                NSEvent.removeMonitor(monitor)
                model.monitor = nil
            }
        }
    }
}
