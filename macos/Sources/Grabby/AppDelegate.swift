import AppKit
import AVFoundation
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem?
    private var editorWindows: [NSWindow] = []
    private var hotkeyWindow: NSWindow?
    private var isCapturing = false
    private var activeRecording: RecordingSessionController?
    private var toastController: RecordingToastController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        AppPreferences.shared.applyAppearance()
        _ = CaptureService.shared.saveDirectory // ensure ~/Pictures/Grabby exists
        setupStatusItem()
        HotkeyManager.shared.register { [weak self] in
            guard let self else { return }
            if let rec = self.activeRecording {
                Task { @MainActor in rec.stop(discard: false) }
            } else {
                self.triggerCapture(.interactive)
            }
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
        if let latest = CaptureService.shared.recentCaptures(limit: 1, includeRecordings: false).first,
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

    private func updateStatusIcon(recording: Bool) {
        guard let button = statusItem?.button else { return }
        let symbol = recording ? "record.circle.fill" : "viewfinder.circle.fill"
        let img = NSImage(systemSymbolName: symbol, accessibilityDescription: "Grabby")
        img?.isTemplate = !recording
        button.image = img
        button.contentTintColor = recording ? NSColor(srgbRed: 0.953, green: 0.545, blue: 0.659, alpha: 1.0) : nil
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()

        if activeRecording != nil {
            let stopItem = NSMenuItem(
                title: "Stop Recording (\(HotkeyManager.shared.binding.displayString))",
                action: #selector(stopRecordingAction),
                keyEquivalent: ""
            )
            stopItem.target = self
            menu.addItem(stopItem)
            menu.addItem(.separator())
        }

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

        let recordArea = NSMenuItem(
            title: "Record Area (MP4 / GIF)",
            action: #selector(recordAreaAction),
            keyEquivalent: ""
        )
        recordArea.target = self
        recordArea.isEnabled = (activeRecording == nil)
        menu.addItem(recordArea)

        let captureDelayed = NSMenuItem(
            title: "Capture in 3 Seconds",
            action: #selector(captureDelayedAction),
            keyEquivalent: ""
        )
        captureDelayed.target = self
        menu.addItem(captureDelayed)

        menu.addItem(.separator())

        let recentMenu = NSMenu()
        populateRecentMenu(recentMenu)
        let recentRoot = NSMenuItem(title: "Recent Captures", action: nil, keyEquivalent: "")
        recentRoot.submenu = recentMenu
        menu.addItem(recentRoot)

        let saveName = CaptureService.shared.saveDirectory.lastPathComponent
        let openFolder = NSMenuItem(
            title: "Open Save Folder (\(saveName))",
            action: #selector(openCapturesFolder),
            keyEquivalent: ""
        )
        openFolder.target = self
        menu.addItem(openFolder)

        let chooseFolder = NSMenuItem(
            title: "Choose Save Folder...",
            action: #selector(chooseSaveFolder),
            keyEquivalent: ""
        )
        chooseFolder.target = self
        menu.addItem(chooseFolder)

        menu.addItem(.separator())

        let includeCursorItem = NSMenuItem(
            title: "Include Cursor in Captures",
            action: #selector(toggleIncludeCursor),
            keyEquivalent: ""
        )
        includeCursorItem.target = self
        includeCursorItem.state = AppPreferences.shared.includeCursor ? .on : .off
        menu.addItem(includeCursorItem)

        let recordAudioItem = NSMenuItem(
            title: "Record Microphone Audio",
            action: #selector(toggleRecordAudio),
            keyEquivalent: ""
        )
        recordAudioItem.target = self
        recordAudioItem.state = AppPreferences.shared.recordAudio ? .on : .off
        menu.addItem(recordAudioItem)

        let micMenu = NSMenu()
        let audioDevices = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.microphone, .external],
            mediaType: .audio,
            position: .unspecified
        ).devices
        let defaultMic = AVCaptureDevice.default(for: .audio)
        let selectedMicID = AppPreferences.shared.microphoneID
        let hasSelectedDevice = selectedMicID.map { id in audioDevices.contains(where: { $0.uniqueID == id }) } ?? false

        let defaultTitle = defaultMic.map { "System Default (\($0.localizedName))" } ?? "System Default"
        let defaultItem = NSMenuItem(title: defaultTitle, action: #selector(selectMicrophone(_:)), keyEquivalent: "")
        defaultItem.target = self
        defaultItem.representedObject = ""
        defaultItem.state = (!hasSelectedDevice) ? .on : .off
        micMenu.addItem(defaultItem)

        if !audioDevices.isEmpty {
            micMenu.addItem(.separator())
            for device in audioDevices {
                let item = NSMenuItem(title: device.localizedName, action: #selector(selectMicrophone(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = device.uniqueID
                item.state = (selectedMicID == device.uniqueID) ? .on : .off
                micMenu.addItem(item)
            }
        }
        let micRoot = NSMenuItem(title: "Microphone", action: nil, keyEquivalent: "")
        micRoot.submenu = micMenu
        menu.addItem(micRoot)

        let appearanceMenu = NSMenu()
        for mode in AppAppearance.allCases {
            let item = NSMenuItem(title: mode.title, action: #selector(selectAppearance(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = mode.rawValue
            item.state = (AppPreferences.shared.appearance == mode) ? .on : .off
            appearanceMenu.addItem(item)
        }
        let appearanceRoot = NSMenuItem(title: "Appearance", action: nil, keyEquivalent: "")
        appearanceRoot.submenu = appearanceMenu
        menu.addItem(appearanceRoot)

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

    @objc private func recordAreaAction() {
        triggerCapture(.record)
    }

    @objc private func stopRecordingAction() {
        guard let rec = activeRecording else { return }
        Task { @MainActor in rec.stop(discard: false) }
    }

    @objc private func captureDelayedAction() {
        triggerCapture(.delayed(seconds: 3))
    }

    private func populateRecentMenu(_ recentMenu: NSMenu) {
        recentMenu.removeAllItems()
        let recent = CaptureService.shared.recentCaptures(limit: 12, includeRecordings: true)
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
        if !AppPreferences.shared.dismissedRecentPaths.isEmpty {
            recentMenu.addItem(.separator())
            let restoreItem = NSMenuItem()
            restoreItem.view = InlineMenuActionView(title: "Restore Hidden Recents") { [weak self, weak recentMenu] in
                AppPreferences.shared.restoreDismissedRecents()
                NotificationCenter.default.post(name: .grabbyRecentsDidChange, object: nil)
                if let recentMenu {
                    self?.populateRecentMenu(recentMenu)
                }
            }
            recentMenu.addItem(restoreItem)
        }
    }

    @objc private func openRecentCapture(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL else { return }
        if url.pathExtension.lowercased() != "png" {
            NSWorkspace.shared.open(url)
            return
        }
        guard let data = try? Data(contentsOf: url),
              let image = NSImage(data: data),
              let rep = NSBitmapImageRep(data: data),
              let cgImage = rep.cgImage else { return }
        openEditor(image: image, cgImage: cgImage, existingURL: url)
    }

    @objc private func openCapturesFolder() {
        NSWorkspace.shared.open(CaptureService.shared.saveDirectory)
    }

    @objc private func chooseSaveFolder() {
        let panel = NSOpenPanel()
        panel.title = "Choose Grabby Save Folder"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = CaptureService.shared.saveDirectory
        NSApp.activate(ignoringOtherApps: true)
        if panel.runModal() == .OK, let url = panel.url {
            AppPreferences.shared.customSaveDirectory = url.path
            NotificationCenter.default.post(name: .grabbyRecentsDidChange, object: nil)
        }
    }

    @objc private func toggleIncludeCursor() {
        AppPreferences.shared.includeCursor.toggle()
    }

    @objc private func toggleRecordAudio() {
        AppPreferences.shared.recordAudio.toggle()
    }

    @objc private func selectMicrophone(_ sender: NSMenuItem) {
        let uid = sender.representedObject as? String
        AppPreferences.shared.microphoneID = (uid?.isEmpty == false) ? uid : nil
    }

    @objc private func selectAppearance(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let mode = AppAppearance(rawValue: raw) else { return }
        AppPreferences.shared.appearance = mode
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
        guard !isCapturing, activeRecording == nil else { return }
        isCapturing = true
        CaptureService.shared.capture(mode: mode) { [weak self] outcome in
            guard let self else { return }
            self.isCapturing = false
            switch outcome {
            case .cancelled:
                return
            case let .image(image, cgImage):
                self.openEditor(image: image, cgImage: cgImage, existingURL: nil)
            case let .recordRegion(display, viewRect):
                self.startRecording(display: display, viewRect: viewRect)
            }
        }
    }

    private func startRecording(display: FrozenDisplay, viewRect: CGRect) {
        updateStatusIcon(recording: true)
        let session = RecordingSessionController { [weak self] savedURL in
            guard let self else { return }
            self.activeRecording = nil
            self.updateStatusIcon(recording: false)
            if let savedURL {
                CaptureService.shared.copyFileToClipboard(savedURL)
                let toast = RecordingToastController()
                self.toastController = toast
                Task { @MainActor in
                    toast.show(savedURL: savedURL)
                }
            }
        }
        activeRecording = session
        Task { @MainActor in
            session.start(display: display, viewRect: viewRect)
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
            preferences: AppPreferences.shared,
            onNewCapture: { [weak self] in
                self?.triggerCapture(.interactive)
            },
            onOpenRecent: { url in
                if url.pathExtension.lowercased() != "png" {
                    NSWorkspace.shared.open(url)
                    return
                }
                guard let data = try? Data(contentsOf: url),
                      let img = NSImage(data: data),
                      let rep = NSBitmapImageRep(data: data),
                      let cg = rep.cgImage else { return }
                vm.replaceImage(image: img, cgImage: cg, url: url)
                windowRef?.title = url.lastPathComponent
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

extension Notification.Name {
    static let grabbyRecentsDidChange = Notification.Name("com.kylegrealis.grabby.recentsDidChange")
}

/// Custom menu item view whose click runs an inline action without dismissing the open NSMenu.
private final class InlineMenuActionView: NSView {
    private let title: String
    private let onClick: () -> Void
    private var isHovered = false
    private var trackingArea: NSTrackingArea?

    init(title: String, onClick: @escaping () -> Void) {
        self.title = title
        self.onClick = onClick
        super.init(frame: NSRect(x: 0, y: 0, width: 220, height: 24))
        autoresizingMask = [.width]
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingArea {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        if bounds.contains(pt) {
            onClick()
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        let highlightRect = bounds.insetBy(dx: 5, dy: 1)
        if isHovered {
            NSColor.selectedContentBackgroundColor.setFill()
            NSBezierPath(roundedRect: highlightRect, xRadius: 4, yRadius: 4).fill()
        }

        let textColor: NSColor = isHovered ? .selectedMenuItemTextColor : .labelColor
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.menuFont(ofSize: 0),
            .foregroundColor: textColor
        ]
        let nsTitle = NSString(string: title)
        let size = nsTitle.size(withAttributes: attrs)
        let y = ((bounds.height - size.height) / 2.0).rounded()
        nsTitle.draw(at: NSPoint(x: 14, y: y), withAttributes: attrs)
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
