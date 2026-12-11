import AppKit
import ScreenCaptureKit

enum CaptureMode {
    case interactive
    case window
    case record
    case delayed(seconds: Int)
}

enum CaptureOutcome {
    case image(NSImage, CGImage)
    case recordRegion(display: FrozenDisplay, viewRect: CGRect)
    case cancelled
}

struct FrozenDisplay {
    let displayID: CGDirectDisplayID
    let screen: NSScreen
    let cgImage: CGImage
}

struct CaptureWindowTarget {
    let windowID: CGWindowID
    /// Frame in AppKit global screen coordinates (bottom-left origin).
    let appKitFrame: CGRect
    let appName: String
    let title: String
}

final class CaptureService {
    static let shared = CaptureService()
    private var activeOverlay: CaptureOverlayController?

    var saveDirectory: URL {
        if let custom = AppPreferences.shared.customSaveDirectory, !custom.isEmpty {
            let expanded = (custom as NSString).expandingTildeInPath
            let dir = URL(fileURLWithPath: expanded, isDirectory: true)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            return dir
        }
        let pictures = FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Pictures")
        let dir = pictures.appendingPathComponent("Grabby", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    func capture(mode: CaptureMode, completion: @escaping (CaptureOutcome) -> Void) {
        switch mode {
        case .interactive:
            startOverlayCapture(initialMode: .region, completion: completion)
        case .window:
            startOverlayCapture(initialMode: .window, completion: completion)
        case .record:
            startOverlayCapture(initialMode: .record, completion: completion)
        case let .delayed(seconds):
            DispatchQueue.main.asyncAfter(deadline: .now() + .seconds(seconds)) { [weak self] in
                self?.startOverlayCapture(initialMode: .region, completion: completion)
            }
        }
    }

    private func startOverlayCapture(initialMode: CaptureOverlayMode, completion: @escaping (CaptureOutcome) -> Void) {
        let includeCursor = AppPreferences.shared.includeCursor
        let windows = collectOnScreenWindows()

        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let frozenDisplays = try await self.snapshotAllDisplays(includeCursor: includeCursor)
                guard !frozenDisplays.isEmpty else {
                    if initialMode == .record {
                        completion(.cancelled)
                    } else {
                        self.fallbackScreencapture(windowMode: initialMode == .window, completion: completion)
                    }
                    return
                }

                let controller = CaptureOverlayController(
                    displays: frozenDisplays,
                    windows: windows,
                    initialMode: initialMode
                ) { [weak self] result in
                    self?.activeOverlay = nil
                    switch result {
                    case .cancelled:
                        completion(.cancelled)
                    case let .image(croppedCG):
                        let nsImage = NSImage(
                            cgImage: croppedCG,
                            size: NSSize(width: croppedCG.width, height: croppedCG.height)
                        )
                        completion(.image(nsImage, croppedCG))
                    case let .recordRegion(display, viewRect):
                        completion(.recordRegion(display: display, viewRect: viewRect))
                    }
                }
                self.activeOverlay = controller
                controller.present()
            } catch {
                // Fall back to Apple's screencapture if ScreenCaptureKit permission is unavailable
                if initialMode == .record {
                    completion(.cancelled)
                } else {
                    self.fallbackScreencapture(windowMode: initialMode == .window, completion: completion)
                }
            }
        }
    }

    @MainActor
    private func snapshotAllDisplays(includeCursor: Bool) async throws -> [FrozenDisplay] {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let screens = NSScreen.screens
        var results: [FrozenDisplay] = []

        for screen in screens {
            guard let screenNum = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {
                continue
            }
            let displayID = CGDirectDisplayID(screenNum.uint32Value)
            guard let scDisplay = content.displays.first(where: { $0.displayID == displayID }) else {
                continue
            }

            let filter = SCContentFilter(display: scDisplay, excludingApplications: [], exceptingWindows: [])
            let config = SCStreamConfiguration()
            let scale = screen.backingScaleFactor
            config.width = max(1, Int((screen.frame.width * scale).rounded()))
            config.height = max(1, Int((screen.frame.height * scale).rounded()))
            config.showsCursor = includeCursor
            config.scalesToFit = true

            let cgImage = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
            results.append(FrozenDisplay(displayID: displayID, screen: screen, cgImage: cgImage))
        }

        return results
    }

    private func collectOnScreenWindows() -> [CaptureWindowTarget] {
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let rawList = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else {
            return []
        }

        let mainHeight = CGDisplayBounds(CGMainDisplayID()).height
        let ownPID = ProcessInfo.processInfo.processIdentifier
        var targets: [CaptureWindowTarget] = []

        for info in rawList {
            guard let layer = info[kCGWindowLayer as String] as? Int, layer == 0,
                  let windowID = info[kCGWindowNumber as String] as? CGWindowID,
                  let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
                  let quartzRect = CGRect(dictionaryRepresentation: boundsDict),
                  quartzRect.width >= 24, quartzRect.height >= 24 else {
                continue
            }

            if let pid = info[kCGWindowOwnerPID as String] as? pid_t, pid == ownPID {
                // Skip Grabby's own overlay/status windows if any
                let alpha = info[kCGWindowAlpha as String] as? CGFloat ?? 1.0
                if alpha <= 0.01 { continue }
            }

            let alpha = info[kCGWindowAlpha as String] as? CGFloat ?? 1.0
            if alpha <= 0.05 { continue }

            let appKitRect = CGRect(
                x: quartzRect.origin.x,
                y: mainHeight - quartzRect.origin.y - quartzRect.height,
                width: quartzRect.width,
                height: quartzRect.height
            )
            let appName = (info[kCGWindowOwnerName as String] as? String) ?? ""
            let title = (info[kCGWindowName as String] as? String) ?? ""
            targets.append(CaptureWindowTarget(
                windowID: windowID,
                appKitFrame: appKitRect,
                appName: appName,
                title: title
            ))
        }

        return targets
    }

    private func fallbackScreencapture(windowMode: Bool, completion: @escaping (CaptureOutcome) -> Void) {
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("grabby-\(UUID().uuidString).png")

        var args: [String] = ["-x", "-t", "png", "-i"]
        if windowMode {
            args.append("-W")
        }
        if AppPreferences.shared.includeCursor {
            args.append("-C")
        }
        args.append(tempURL.path)

        DispatchQueue.global(qos: .userInitiated).async {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            proc.arguments = args
            do {
                try proc.run()
                proc.waitUntilExit()
            } catch {
                DispatchQueue.main.async { completion(.cancelled) }
                return
            }

            guard proc.terminationStatus == 0,
                  FileManager.default.fileExists(atPath: tempURL.path),
                  let data = try? Data(contentsOf: tempURL),
                  let image = NSImage(data: data),
                  let rep = NSBitmapImageRep(data: data),
                  let cgImage = rep.cgImage else {
                try? FileManager.default.removeItem(at: tempURL)
                DispatchQueue.main.async { completion(.cancelled) }
                return
            }

            try? FileManager.default.removeItem(at: tempURL)
            DispatchQueue.main.async {
                completion(.image(image, cgImage))
            }
        }
    }

    func savePNG(_ cgImage: CGImage, to existingURL: URL? = nil) throws -> URL {
        let targetURL = existingURL ?? nextCaptureURL()
        let rep = NSBitmapImageRep(cgImage: cgImage)
        guard let pngData = rep.representation(using: .png, properties: [:]) else {
            throw NSError(domain: "Grabby", code: 1, userInfo: [NSLocalizedDescriptionKey: "Failed to encode PNG"])
        }
        try pngData.write(to: targetURL, options: .atomic)
        return targetURL
    }

    func copyToClipboard(_ cgImage: CGImage) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        let rep = NSBitmapImageRep(cgImage: cgImage)
        if let pngData = rep.representation(using: .png, properties: [:]) {
            pasteboard.setData(pngData, forType: .png)
        }
        let image = NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
        pasteboard.writeObjects([image])
    }

    func copyFileToClipboard(_ url: URL) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.writeObjects([url as NSURL])
    }

    func nextCaptureURL(ext: String = "png") -> URL {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        let base = "Grabby_\(formatter.string(from: Date()))"
        var url = saveDirectory.appendingPathComponent("\(base).\(ext)")
        var counter = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = saveDirectory.appendingPathComponent("\(base)_\(counter).\(ext)")
            counter += 1
        }
        return url
    }

    func recentCaptures(limit: Int = 8, includeRecordings: Bool = true) -> [URL] {
        guard let items = try? FileManager.default.contentsOfDirectory(
            at: saveDirectory,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }
        let allowedExts: Set<String> = includeRecordings ? ["png", "mp4", "gif"] : ["png"]
        let dismissed = AppPreferences.shared.dismissedRecentPaths
        return items
            .filter { allowedExts.contains($0.pathExtension.lowercased()) && !dismissed.contains($0.path) }
            .sorted { lhs, rhs in
                let d1 = (try? lhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                let d2 = (try? rhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                return d1 > d2
            }
            .prefix(limit)
            .map { $0 }
    }
}
