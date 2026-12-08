import AppKit

enum CaptureMode {
    case interactive
    case window
    case delayed(seconds: Int)
}

final class CaptureService {
    static let shared = CaptureService()

    var saveDirectory: URL {
        let pictures = FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Pictures")
        let dir = pictures.appendingPathComponent("Grabby", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    func capture(mode: CaptureMode, completion: @escaping (NSImage?, CGImage?) -> Void) {
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("grabby-\(UUID().uuidString).png")

        var args: [String] = ["-x", "-t", "png"]
        switch mode {
        case .interactive:
            args.append("-i")
        case .window:
            args.append(contentsOf: ["-i", "-W"])
        case let .delayed(seconds):
            args.append(contentsOf: ["-i", "-T", "\(seconds)"])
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
                DispatchQueue.main.async { completion(nil, nil) }
                return
            }

            guard proc.terminationStatus == 0,
                  FileManager.default.fileExists(atPath: tempURL.path),
                  let data = try? Data(contentsOf: tempURL),
                  let image = NSImage(data: data),
                  let rep = NSBitmapImageRep(data: data),
                  let cgImage = rep.cgImage else {
                try? FileManager.default.removeItem(at: tempURL)
                DispatchQueue.main.async { completion(nil, nil) }
                return
            }

            try? FileManager.default.removeItem(at: tempURL)
            DispatchQueue.main.async {
                completion(image, cgImage)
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

    func nextCaptureURL() -> URL {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        let base = "Grabby_\(formatter.string(from: Date()))"
        var url = saveDirectory.appendingPathComponent("\(base).png")
        var counter = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = saveDirectory.appendingPathComponent("\(base)_\(counter).png")
            counter += 1
        }
        return url
    }

    func recentCaptures(limit: Int = 8) -> [URL] {
        guard let items = try? FileManager.default.contentsOfDirectory(
            at: saveDirectory,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }
        return items
            .filter { $0.pathExtension.lowercased() == "png" }
            .sorted { lhs, rhs in
                let d1 = (try? lhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                let d2 = (try? rhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                return d1 > d2
            }
            .prefix(limit)
            .map { $0 }
    }
}
