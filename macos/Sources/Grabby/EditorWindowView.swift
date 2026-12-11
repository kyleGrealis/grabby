import AppKit
import AVFoundation
import SwiftUI

final class KeyMonitorHolder {
    var monitor: Any?
}

final class RecentTrayModel: ObservableObject {
    @Published var isVisible: Bool = true
    @Published var items: [(url: URL, thumb: NSImage)] = []

    func reload() {
        let urls = CaptureService.shared.recentCaptures(limit: 24, includeRecordings: true)
        DispatchQueue.global(qos: .userInitiated).async {
            var loaded: [(URL, NSImage)] = []
            for url in urls {
                if let img = Self.thumbnail(for: url) {
                    loaded.append((url, img))
                }
            }
            DispatchQueue.main.async {
                self.items = loaded
            }
        }
    }

    private static func thumbnail(for url: URL) -> NSImage? {
        let ext = url.pathExtension.lowercased()
        if ext == "mp4" {
            let asset = AVURLAsset(url: url)
            let gen = AVAssetImageGenerator(asset: asset)
            gen.appliesPreferredTrackTransform = true
            gen.maximumSize = CGSize(width: 240, height: 160)
            if let cg = try? gen.copyCGImage(at: CMTime(seconds: 0.1, preferredTimescale: 600), actualTime: nil) {
                return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
            }
            return NSImage(systemSymbolName: "video.fill", accessibilityDescription: "Video")
        }
        return NSImage(contentsOf: url)
    }

    func dismiss(_ url: URL) {
        AppPreferences.shared.dismissRecent(url)
        items.removeAll { $0.url == url }
    }

    func clearAll() {
        AppPreferences.shared.dismissRecents(items.map(\.url))
        items.removeAll()
    }
}

final class HoverTipModel: ObservableObject {
    @Published var activeID: String?
}

private struct FloatingTipModifier: ViewModifier {
    let id: String
    let tip: String
    let edge: Alignment
    @ObservedObject var model: HoverTipModel

    func body(content: Content) -> some View {
        content
            .onHover { inside in
                if inside {
                    model.activeID = id
                } else if model.activeID == id {
                    model.activeID = nil
                }
            }
            .overlay(alignment: edge == .trailing ? .leading : .bottom) {
                if model.activeID == id {
                    Text(tip)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Color.white)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(
                            RoundedRectangle(cornerRadius: 5)
                                .fill(Color(nsColor: NSColor(srgbRed: 0.08, green: 0.09, blue: 0.12, alpha: 0.96)))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 5)
                                        .stroke(Color.white.opacity(0.16), lineWidth: 1)
                                )
                                .shadow(color: .black.opacity(0.45), radius: 6, y: 3)
                        )
                        .fixedSize()
                        .offset(
                            x: edge == .trailing ? 36 : 0,
                            y: edge == .trailing ? -6 : 28
                        )
                        .allowsHitTesting(false)
                        .zIndex(200)
                }
            }
    }
}

private extension View {
    func floatingTip(_ id: String, _ tip: String, edge: Alignment = .bottom, model: HoverTipModel) -> some View {
        modifier(FloatingTipModifier(id: id, tip: tip, edge: edge, model: model))
    }
}

struct EditorWindowView: View {
    @ObservedObject var viewModel: EditorViewModel
    @ObservedObject var recentTray = RecentTrayModel()
    @ObservedObject var hoverTip = HoverTipModel()
    @ObservedObject var preferences = AppPreferences.shared
    let onNewCapture: () -> Void
    let onOpenRecent: (URL) -> Void
    let onClose: () -> Void

    private let interaction = CanvasInteractionModel()
    private let keyMonitorHolder = KeyMonitorHolder()

    var body: some View {
        VStack(spacing: 0) {
            toolbar
                .zIndex(30)
            Divider()
            HStack(spacing: 0) {
                toolRail
                    .zIndex(20)
                Divider()
                EditorCanvasView(viewModel: viewModel, interaction: interaction)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            if recentTray.isVisible && !recentTray.items.isEmpty {
                Divider()
                recentCapturesTray
            }
            Divider()
            statusBar
        }
        .onAppear {
            recentTray.reload()
            keyMonitorHolder.monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
                handleKeyEvent(event)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .grabbyRecentsDidChange)) { _ in
            recentTray.reload()
        }
        .onDisappear {
            if let monitor = keyMonitorHolder.monitor {
                NSEvent.removeMonitor(monitor)
                keyMonitorHolder.monitor = nil
            }
        }
    }

    private var recentCapturesTray: some View {
        HStack(spacing: 0) {
            VStack(spacing: 4) {
                Text("Recents")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
                Button {
                    recentTray.clearAll()
                } label: {
                    Text("Clear")
                        .font(.system(size: 10.5, weight: .medium))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(
                            RoundedRectangle(cornerRadius: 5)
                                .fill(Color.secondary.opacity(0.16))
                        )
                }
                .buttonStyle(.plain)
                .help("Hide all items from recents tray (files stay in ~/Pictures/Grabby)")
            }
            .padding(.horizontal, 10)

            Divider().frame(height: 64)

            ScrollView(.horizontal, showsIndicators: true) {
                HStack(spacing: 10) {
                    ForEach(recentTray.items, id: \.url) { entry in
                        let isCurrent = viewModel.lastSavedURL == entry.url
                        ZStack(alignment: .topTrailing) {
                            Button {
                                if !isCurrent {
                                    onOpenRecent(entry.url)
                                }
                            } label: {
                                VStack(spacing: 3) {
                                    let ext = entry.url.pathExtension.uppercased()
                                    ZStack(alignment: .bottomLeading) {
                                        Image(nsImage: entry.thumb)
                                            .resizable()
                                            .aspectRatio(contentMode: .fill)
                                            .frame(width: 96, height: 58)
                                            .clipped()
                                            .clipShape(RoundedRectangle(cornerRadius: 6))
                                            .overlay(
                                                RoundedRectangle(cornerRadius: 6)
                                                    .stroke(
                                                        isCurrent ? Color.accentColor : Color.primary.opacity(0.18),
                                                        lineWidth: isCurrent ? 2.5 : 1
                                                    )
                                            )
                                        if ext != "PNG" {
                                            Text(ext)
                                                .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                                                .foregroundStyle(.white)
                                                .padding(.horizontal, 5)
                                                .padding(.vertical, 2)
                                                .background(
                                                    RoundedRectangle(cornerRadius: 4)
                                                        .fill(Color.black.opacity(0.72))
                                                )
                                                .padding(4)
                                        }
                                    }
                                    Text(shortLabel(for: entry.url))
                                        .font(.system(size: 10, design: .monospaced))
                                        .foregroundStyle(isCurrent ? Color.accentColor : Color.secondary)
                                        .lineLimit(1)
                                }
                            }
                            .buttonStyle(.plain)
                            .help(entry.url.lastPathComponent)

                            Button {
                                recentTray.dismiss(entry.url)
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.system(size: 8.5, weight: .bold))
                                    .foregroundStyle(.white)
                                    .frame(width: 16, height: 16)
                                    .background(
                                        Circle()
                                            .fill(Color.black.opacity(0.68))
                                            .overlay(
                                                Circle().stroke(Color.white.opacity(0.25), lineWidth: 0.75)
                                            )
                                    )
                            }
                            .buttonStyle(.plain)
                            .padding(3)
                            .help("Hide from recents (keeps file on disk)")
                        }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
            }
        }
        .frame(height: 92)
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.6))
    }

    private func shortLabel(for url: URL) -> String {
        let name = url.deletingPathExtension().lastPathComponent
        return name.replacingOccurrences(of: "Grabby_", with: "")
    }

    private var strokeWidthLabel: String {
        if viewModel.strokeWidth <= 5.5 { return "Thin" }
        if viewModel.strokeWidth >= 9.5 { return "Bold" }
        return "Med"
    }

    private var blurStrengthLabel: String {
        if viewModel.blurStrength <= 18.0 { return "Blur: Low" }
        if viewModel.blurStrength >= 36.0 { return "Blur: High" }
        return "Blur: Med"
    }

    private var showBlurStrength: Bool {
        if viewModel.selectedTool == .blur { return true }
        if let id = viewModel.selectedAnnotationID,
           let item = viewModel.annotations.first(where: { $0.id == id }),
           case .blur = item.kind {
            return true
        }
        return false
    }

    private var toolRail: some View {
        VStack(spacing: 5) {
            ForEach(AnnotationTool.allCases) { tool in
                Button {
                    viewModel.selectedTool = tool
                } label: {
                    Image(systemName: tool.systemImage)
                        .font(.system(size: 14, weight: .medium))
                        .frame(width: 32, height: 30)
                        .background(
                            RoundedRectangle(cornerRadius: 6)
                                .fill(viewModel.selectedTool == tool ? Color.accentColor : Color.clear)
                        )
                        .foregroundStyle(viewModel.selectedTool == tool ? Color.white : Color.primary)
                }
                .buttonStyle(.plain)
                .floatingTip("tool-\(tool.id)", "\(tool.label) (\(tool.shortcutHint))", edge: .trailing, model: hoverTip)
            }
            Spacer()
        }
        .padding(.vertical, 10)
        .padding(.horizontal, 6)
        .frame(width: 44)
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.45))
    }

    private var toolbar: some View {
        HStack(spacing: 10) {
            Button {
                onNewCapture()
            } label: {
                Image(systemName: "plus.viewfinder")
                    .font(.system(size: 13, weight: .semibold))
            }
            .floatingTip("new", "New Capture (\(HotkeyManager.shared.binding.displayString))", model: hoverTip)

            Divider().frame(height: 20)

            // Color swatches
            HStack(spacing: 5) {
                ForEach(AnnotationColor.presets) { swatch in
                    Circle()
                        .fill(swatch.swiftUIColor)
                        .frame(width: 16, height: 16)
                        .overlay(
                            Circle()
                                .stroke(
                                    viewModel.selectedColor == swatch ? Color.accentColor : Color.primary.opacity(0.25),
                                    lineWidth: viewModel.selectedColor == swatch ? 2.5 : 1
                                )
                        )
                        .onTapGesture {
                            viewModel.selectedColor = swatch
                        }
                        .floatingTip("swatch-\(swatch.id)", swatch.name, model: hoverTip)
                }
            }

            Divider().frame(height: 20)

            // Stroke thickness OR Blur aggression dropdown (matches Linux)
            if showBlurStrength {
                Menu {
                    Button("Blur: Low") { viewModel.updateSelectedBlurStrength(14.0) }
                    Button("Blur: Med") { viewModel.updateSelectedBlurStrength(26.0) }
                    Button("Blur: High") { viewModel.updateSelectedBlurStrength(44.0) }
                } label: {
                    Text(blurStrengthLabel)
                        .font(.system(size: 12, weight: .medium))
                        .lineLimit(1)
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .floatingTip("blur-strength", "Blur strength", model: hoverTip)
            } else {
                Menu {
                    Button("Thin") { viewModel.strokeWidth = 4.5 }
                    Button("Med") { viewModel.strokeWidth = 7.5 }
                    Button("Bold") { viewModel.strokeWidth = 11.0 }
                } label: {
                    Text(strokeWidthLabel)
                        .font(.system(size: 12, weight: .medium))
                        .lineLimit(1)
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .floatingTip("stroke", "Line thickness", model: hoverTip)
            }

            // Frame / Shadow toggle + backdrop dropdown
            HStack(spacing: 6) {
                Button {
                    viewModel.toggleFrame()
                } label: {
                    Label("Frame", systemImage: "macwindow")
                        .font(.system(size: 12, weight: .medium))
                        .lineLimit(1)
                        .fixedSize()
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(
                            RoundedRectangle(cornerRadius: 6)
                                .fill(viewModel.frameStyle.enabled ? Color.accentColor : Color.secondary.opacity(0.14))
                        )
                        .foregroundStyle(viewModel.frameStyle.enabled ? Color.white : Color.primary)
                }
                .buttonStyle(.plain)
                .fixedSize()
                .floatingTip("frame", "Rounded shadow frame", model: hoverTip)

                if viewModel.frameStyle.enabled {
                    Menu {
                        Button("Slate") { viewModel.setFrameBackground("slate") }
                        Button("Ocean") { viewModel.setFrameBackground("ocean") }
                        Button("Sunset") { viewModel.setFrameBackground("sunset") }
                        Button("Light") { viewModel.setFrameBackground("light") }
                    } label: {
                        Text(viewModel.frameStyle.backgroundHex.capitalized)
                            .font(.system(size: 12, weight: .medium))
                            .lineLimit(1)
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .floatingTip("frame-bg", "Frame backdrop gradient", model: hoverTip)
                }
            }

            // Export size scale menu
            Menu {
                Button("Size: 100% (Original)") { viewModel.setOutputScale(1.0) }
                Button("Size: 75%") { viewModel.setOutputScale(0.75) }
                Button("Size: 50%") { viewModel.setOutputScale(0.50) }
                Button("Size: 25%") { viewModel.setOutputScale(0.25) }
            } label: {
                Text("Size: \(Int(viewModel.outputScale * 100))%")
                    .font(.system(size: 12, weight: .medium, design: .monospaced))
                    .lineLimit(1)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .floatingTip("size", "Export image size", model: hoverTip)

            if viewModel.cropRect != nil {
                Button("Reset Crop") {
                    viewModel.setCrop(nil)
                }
                .font(.caption)
            }

            Spacer()

            // Undo / Redo
            HStack(spacing: 4) {
                Button { viewModel.undo() } label: {
                    Image(systemName: "arrow.uturn.backward")
                }
                .disabled(!viewModel.canUndo)
                .floatingTip("undo", "Undo (⌘Z)", model: hoverTip)

                Button { viewModel.redo() } label: {
                    Image(systemName: "arrow.uturn.forward")
                }
                .disabled(!viewModel.canRedo)
                .floatingTip("redo", "Redo (⇧⌘Z)", model: hoverTip)
            }

            // Recent tray toggle
            Button {
                recentTray.isVisible.toggle()
            } label: {
                Image(systemName: "film")
                    .foregroundStyle(recentTray.isVisible ? Color.accentColor : Color.secondary)
            }
            .buttonStyle(.plain)
            .floatingTip("tray", "Recent captures tray", model: hoverTip)

            // Light / Dark appearance toggle
            Button {
                preferences.toggleLightDark()
            } label: {
                Image(systemName: preferences.isEffectivelyDark ? "sun.max.fill" : "moon.fill")
                    .font(.system(size: 13))
                    .foregroundStyle(Color.secondary)
            }
            .buttonStyle(.plain)
            .floatingTip(
                "appearance",
                preferences.isEffectivelyDark ? "Switch to Light Mode" : "Switch to Dark Mode",
                model: hoverTip
            )

            Divider().frame(height: 20)

            // Copy / Save / Save & Copy
            Button("Copy") {
                copyOnly()
            }
            .floatingTip("copy", "Copy PNG (⌘C)", model: hoverTip)

            Button("Save") {
                saveOnly()
            }
            .floatingTip("save", "Save & keep open (⌘S)", model: hoverTip)

            Button("Save & Copy") {
                saveAndCopy(closeAfter: true)
            }
            .buttonStyle(.borderedProminent)
            .floatingTip("save-copy", "Save, copy & close (⏎)", model: hoverTip)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private var statusBar: some View {
        HStack {
            let w = Int((viewModel.cropRect?.width ?? viewModel.imageSize.width) * viewModel.outputScale)
            let h = Int((viewModel.cropRect?.height ?? viewModel.imageSize.height) * viewModel.outputScale)
            Text("\(w) × \(h) px")
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)

            if let msg = viewModel.statusMessage {
                Text("• \(msg)")
                    .font(.caption)
                    .foregroundStyle(.green)
            } else {
                Text("• Saves to ~/Pictures/Grabby/")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Text("V Select  A Arrow  R Box  N Step  T Text  B Blur  S Spotlight  C Crop  •  ⏎ Save & Copy")
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }

    private func renderFinal() -> CGImage? {
        ImageRenderer.render(
            source: viewModel.sourceCGImage,
            annotations: viewModel.annotations,
            cropRect: viewModel.cropRect,
            frameStyle: viewModel.frameStyle,
            outputScale: viewModel.outputScale,
            includeCropAndFrame: true
        )
    }

    private func copyOnly() {
        guard let cg = renderFinal() else { return }
        CaptureService.shared.copyToClipboard(cg)
        viewModel.statusMessage = "Copied to clipboard"
    }

    private func saveOnly() {
        guard let cg = renderFinal() else { return }
        do {
            let url = try CaptureService.shared.savePNG(cg, to: viewModel.lastSavedURL)
            viewModel.lastSavedURL = url
            viewModel.statusMessage = "Saved \(url.lastPathComponent)"
            recentTray.reload()
        } catch {
            viewModel.statusMessage = "Save failed: \(error.localizedDescription)"
        }
    }

    private func saveAndCopy(closeAfter: Bool) {
        guard let cg = renderFinal() else { return }
        CaptureService.shared.copyToClipboard(cg)
        do {
            let url = try CaptureService.shared.savePNG(cg, to: viewModel.lastSavedURL)
            viewModel.lastSavedURL = url
            viewModel.statusMessage = "Saved \(url.lastPathComponent) & copied"
            recentTray.reload()
            if closeAfter {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                    onClose()
                }
            }
        } catch {
            viewModel.statusMessage = "Save failed: \(error.localizedDescription)"
        }
    }

    private func handleKeyEvent(_ event: NSEvent) -> NSEvent? {
        // Don't hijack typing when a text field is focused
        if let firstResponder = NSApp.keyWindow?.firstResponder,
           firstResponder is NSTextView {
            return event
        }

        let mods = event.modifierFlags.intersection([.command, .shift, .option, .control])
        let chars = event.charactersIgnoringModifiers?.lowercased() ?? ""

        if mods == .command {
            switch chars {
            case "z":
                viewModel.undo()
                return nil
            case "c":
                copyOnly()
                return nil
            case "s":
                saveOnly()
                return nil
            case "w":
                onClose()
                return nil
            default:
                break
            }
        } else if mods == [.command, .shift], chars == "z" {
            viewModel.redo()
            return nil
        } else if mods.isEmpty {
            switch event.keyCode {
            case 36, 76: // Return / Enter
                saveAndCopy(closeAfter: true)
                return nil
            case 51, 117: // Delete / Forward Delete
                if viewModel.selectedAnnotationID != nil {
                    viewModel.deleteSelected()
                    return nil
                }
            case 53: // Esc
                if viewModel.selectedAnnotationID != nil {
                    viewModel.selectedAnnotationID = nil
                    return nil
                } else if viewModel.selectedTool != .select {
                    viewModel.selectedTool = .select
                    return nil
                }
            default:
                break
            }

            switch chars {
            case "v": viewModel.selectedTool = .select; return nil
            case "a": viewModel.selectedTool = .arrow; return nil
            case "r": viewModel.selectedTool = .rectangle; return nil
            case "n": viewModel.selectedTool = .step; return nil
            case "t": viewModel.selectedTool = .text; return nil
            case "b": viewModel.selectedTool = .blur; return nil
            case "s": viewModel.selectedTool = .spotlight; return nil
            case "c": viewModel.selectedTool = .crop; return nil
            default: break
            }
        }

        return event
    }
}
