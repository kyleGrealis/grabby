import AppKit
import SwiftUI

enum AnnotationTool: String, CaseIterable, Identifiable {
    case select
    case arrow
    case rectangle
    case step
    case text
    case blur
    case spotlight
    case crop

    var id: String { rawValue }

    var label: String {
        switch self {
        case .select: return "Select"
        case .arrow: return "Arrow"
        case .rectangle: return "Box"
        case .step: return "Step"
        case .text: return "Text"
        case .blur: return "Blur"
        case .spotlight: return "Spotlight"
        case .crop: return "Crop"
        }
    }

    var systemImage: String {
        switch self {
        case .select: return "cursorarrow"
        case .arrow: return "arrow.up.right"
        case .rectangle: return "rectangle"
        case .step: return "1.circle.fill"
        case .text: return "text.bubble"
        case .blur: return "checkerboard.rectangle"
        case .spotlight: return "sun.max.fill"
        case .crop: return "crop"
        }
    }

    var shortcutHint: String {
        switch self {
        case .select: return "V"
        case .arrow: return "A"
        case .rectangle: return "R"
        case .step: return "N"
        case .text: return "T"
        case .blur: return "B"
        case .spotlight: return "S"
        case .crop: return "C"
        }
    }
}

enum AnnotationKind: Equatable {
    case arrow(start: CGPoint, end: CGPoint)
    case rectangle(rect: CGRect)
    case step(center: CGPoint, number: Int)
    case text(origin: CGPoint, text: String, fontSize: CGFloat, maxWidth: CGFloat? = nil)
    case blur(rect: CGRect, pixelScale: CGFloat)
    case spotlight(rect: CGRect)
}

struct AnnotationColor: Equatable, Hashable, Identifiable {
    let id: String
    let name: String
    let r: CGFloat
    let g: CGFloat
    let b: CGFloat

    var nsColor: NSColor {
        NSColor(srgbRed: r, green: g, blue: b, alpha: 1.0)
    }

    var cgColor: CGColor {
        CGColor(srgbRed: r, green: g, blue: b, alpha: 1.0)
    }

    var swiftUIColor: Color {
        Color(red: r, green: g, blue: b)
    }

    static let presets: [AnnotationColor] = [
        AnnotationColor(id: "red", name: "Red", r: 0.96, g: 0.26, b: 0.21),
        AnnotationColor(id: "orange", name: "Orange", r: 1.0, g: 0.58, b: 0.0),
        AnnotationColor(id: "yellow", name: "Yellow", r: 0.98, g: 0.80, b: 0.12),
        AnnotationColor(id: "green", name: "Green", r: 0.18, g: 0.80, b: 0.44),
        AnnotationColor(id: "blue", name: "Blue", r: 0.04, g: 0.52, b: 1.0),
        AnnotationColor(id: "purple", name: "Purple", r: 0.69, g: 0.32, b: 0.87),
        AnnotationColor(id: "white", name: "White", r: 1.0, g: 1.0, b: 1.0),
        AnnotationColor(id: "black", name: "Black", r: 0.10, g: 0.10, b: 0.12)
    ]
}

enum DragHandle: Equatable {
    case arrowStart
    case arrowEnd
    case topLeft
    case topRight
    case bottomLeft
    case bottomRight
    case textWidth
}

struct AnnotationItem: Identifiable, Equatable {
    let id: UUID
    var kind: AnnotationKind
    var color: AnnotationColor
    var strokeWidth: CGFloat

    init(
        id: UUID = UUID(),
        kind: AnnotationKind,
        color: AnnotationColor,
        strokeWidth: CGFloat = 7.5
    ) {
        self.id = id
        self.kind = kind
        self.color = color
        self.strokeWidth = strokeWidth
    }

    var boundingRect: CGRect {
        switch kind {
        case let .arrow(start, end):
            return CGRect(
                x: min(start.x, end.x) - 14,
                y: min(start.y, end.y) - 14,
                width: abs(end.x - start.x) + 28,
                height: abs(end.y - start.y) + 28
            )
        case let .rectangle(rect), let .blur(rect, _), let .spotlight(rect):
            return rect.standardized
        case let .step(center, _):
            let r: CGFloat = 22
            return CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2)
        case let .text(origin, text, fontSize, maxWidth):
            let display = text.isEmpty ? "Note" : text
            let font = NSFont.systemFont(ofSize: fontSize, weight: .semibold)
            let wrapW = maxWidth ?? max(260, fontSize * 18)
            let rect = (display as NSString).boundingRect(
                with: CGSize(width: wrapW, height: .greatestFiniteMagnitude),
                options: [.usesLineFragmentOrigin, .usesFontLeading],
                attributes: [.font: font]
            )
            let width = max(80, ceil(rect.width) + 28)
            let height = max(fontSize + 16, ceil(rect.height) + 16)
            return CGRect(x: origin.x, y: origin.y, width: width, height: height)
        }
    }

    var handles: [(DragHandle, CGPoint)] {
        switch kind {
        case let .arrow(start, end):
            return [(.arrowStart, start), (.arrowEnd, end)]
        case let .rectangle(rect), let .blur(rect, _), let .spotlight(rect):
            let r = rect.standardized
            return [
                (.topLeft, CGPoint(x: r.minX, y: r.minY)),
                (.topRight, CGPoint(x: r.maxX, y: r.minY)),
                (.bottomLeft, CGPoint(x: r.minX, y: r.maxY)),
                (.bottomRight, CGPoint(x: r.maxX, y: r.maxY))
            ]
        case .step:
            return []
        case .text:
            let r = boundingRect
            return [(.textWidth, CGPoint(x: r.maxX, y: r.midY))]
        }
    }

    func hitTestHandle(at point: CGPoint, tolerance: CGFloat) -> DragHandle? {
        for (handle, pt) in handles {
            if hypot(point.x - pt.x, point.y - pt.y) <= tolerance {
                return handle
            }
        }
        return nil
    }

    func hitTestBody(at point: CGPoint, tolerance: CGFloat = 14) -> Bool {
        switch kind {
        case let .arrow(start, end):
            return Self.distanceFromPoint(point, toSegmentStart: start, end: end) <= max(tolerance, strokeWidth * 2.5)
        case let .rectangle(rect):
            let r = rect.standardized
            return r.insetBy(dx: -tolerance, dy: -tolerance).contains(point)
        case let .blur(rect, _), let .spotlight(rect):
            return rect.standardized.insetBy(dx: -6, dy: -6).contains(point)
        case let .step(center, _):
            return hypot(point.x - center.x, point.y - center.y) <= 26
        case .text:
            return boundingRect.insetBy(dx: -6, dy: -6).contains(point)
        }
    }

    func updatingHandle(_ handle: DragHandle, to point: CGPoint) -> AnnotationItem {
        var copy = self
        switch (kind, handle) {
        case (let .arrow(_, end), .arrowStart):
            copy.kind = .arrow(start: point, end: end)
        case (let .arrow(start, _), .arrowEnd):
            copy.kind = .arrow(start: start, end: point)
        case (let .rectangle(rect), _):
            copy.kind = .rectangle(rect: Self.resizing(rect: rect.standardized, handle: handle, to: point))
        case (let .blur(rect, scale), _):
            copy.kind = .blur(rect: Self.resizing(rect: rect.standardized, handle: handle, to: point), pixelScale: scale)
        case (let .spotlight(rect), _):
            copy.kind = .spotlight(rect: Self.resizing(rect: rect.standardized, handle: handle, to: point))
        case (let .text(origin, text, fontSize, _), .textWidth):
            let newW = max(100, point.x - origin.x - 28)
            copy.kind = .text(origin: origin, text: text, fontSize: fontSize, maxWidth: newW)
        default:
            break
        }
        return copy
    }

    private static func resizing(rect r: CGRect, handle: DragHandle, to pt: CGPoint) -> CGRect {
        switch handle {
        case .topLeft:
            return CGRect(x: min(pt.x, r.maxX), y: min(pt.y, r.maxY), width: abs(r.maxX - pt.x), height: abs(r.maxY - pt.y))
        case .topRight:
            return CGRect(x: min(r.minX, pt.x), y: min(pt.y, r.maxY), width: abs(pt.x - r.minX), height: abs(r.maxY - pt.y))
        case .bottomLeft:
            return CGRect(x: min(pt.x, r.maxX), y: min(r.minY, pt.y), width: abs(r.maxX - pt.x), height: abs(pt.y - r.minY))
        case .bottomRight:
            return CGRect(x: min(r.minX, pt.x), y: min(r.minY, pt.y), width: abs(pt.x - r.minX), height: abs(pt.y - r.minY))
        default:
            return r
        }
    }

    private static func distanceFromPoint(_ p: CGPoint, toSegmentStart a: CGPoint, end b: CGPoint) -> CGFloat {
        let dx = b.x - a.x
        let dy = b.y - a.y
        let lenSq = dx * dx + dy * dy
        guard lenSq > 0.001 else { return hypot(p.x - a.x, p.y - a.y) }
        let t = max(0, min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / lenSq))
        let proj = CGPoint(x: a.x + t * dx, y: a.y + t * dy)
        return hypot(p.x - proj.x, p.y - proj.y)
    }

    func translated(by delta: CGSize) -> AnnotationItem {
        var copy = self
        switch kind {
        case let .arrow(start, end):
            copy.kind = .arrow(
                start: CGPoint(x: start.x + delta.width, y: start.y + delta.height),
                end: CGPoint(x: end.x + delta.width, y: end.y + delta.height)
            )
        case let .rectangle(rect):
            copy.kind = .rectangle(rect: rect.offsetBy(dx: delta.width, dy: delta.height))
        case let .step(center, number):
            copy.kind = .step(
                center: CGPoint(x: center.x + delta.width, y: center.y + delta.height),
                number: number
            )
        case let .text(origin, text, fontSize, maxWidth):
            copy.kind = .text(
                origin: CGPoint(x: origin.x + delta.width, y: origin.y + delta.height),
                text: text,
                fontSize: fontSize,
                maxWidth: maxWidth
            )
        case let .blur(rect, scale):
            copy.kind = .blur(rect: rect.offsetBy(dx: delta.width, dy: delta.height), pixelScale: scale)
        case let .spotlight(rect):
            copy.kind = .spotlight(rect: rect.offsetBy(dx: delta.width, dy: delta.height))
        }
        return copy
    }
}

struct FrameStyle: Equatable {
    var enabled: Bool = false
    var padding: CGFloat = 36
    var cornerRadius: CGFloat = 14
    var shadowRadius: CGFloat = 24
    var backgroundHex: String = "slate"

    var backgroundColors: (NSColor, NSColor) {
        switch backgroundHex {
        case "ocean":
            return (
                NSColor(srgbRed: 0.08, green: 0.24, blue: 0.42, alpha: 1.0),
                NSColor(srgbRed: 0.14, green: 0.48, blue: 0.62, alpha: 1.0)
            )
        case "sunset":
            return (
                NSColor(srgbRed: 0.85, green: 0.32, blue: 0.28, alpha: 1.0),
                NSColor(srgbRed: 0.96, green: 0.62, b: 0.26, alpha: 1.0)
            )
        case "light":
            return (
                NSColor(srgbRed: 0.93, green: 0.94, blue: 0.96, alpha: 1.0),
                NSColor(srgbRed: 0.86, green: 0.88, blue: 0.92, alpha: 1.0)
            )
        default:
            return (
                NSColor(srgbRed: 0.11, green: 0.13, blue: 0.18, alpha: 1.0),
                NSColor(srgbRed: 0.20, green: 0.24, blue: 0.32, alpha: 1.0)
            )
        }
    }
}

private extension NSColor {
    convenience init(srgbRed r: CGFloat, green g: CGFloat, b: CGFloat, alpha: CGFloat) {
        self.init(srgbRed: r, green: g, blue: b, alpha: alpha)
    }
}

struct EditorSnapshot: Equatable {
    var annotations: [AnnotationItem]
    var cropRect: CGRect?
    var outputScale: CGFloat
    var frameStyle: FrameStyle
}

final class EditorViewModel: ObservableObject {
    @Published private(set) var sourceImage: NSImage
    @Published private(set) var sourceCGImage: CGImage
    @Published private(set) var imageSize: CGSize

    @Published var selectedTool: AnnotationTool = .arrow
    @Published var selectedColor: AnnotationColor = AnnotationColor.presets[0]
    @Published var strokeWidth: CGFloat = 7.5
    @Published var blurStrength: CGFloat = 26.0
    @Published var annotations: [AnnotationItem] = []
    @Published var selectedAnnotationID: UUID?
    @Published var cropRect: CGRect?
    @Published var outputScale: CGFloat = 1.0
    @Published var frameStyle: FrameStyle = FrameStyle()
    @Published var statusMessage: String?
    @Published var lastSavedURL: URL?

    private var undoStack: [EditorSnapshot] = []
    private var redoStack: [EditorSnapshot] = []

    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }

    var nextStepNumber: Int {
        let maxNum = annotations.compactMap { item -> Int? in
            if case let .step(_, num) = item.kind { return num }
            return nil
        }.max() ?? 0
        return maxNum + 1
    }

    init(image: NSImage, cgImage: CGImage) {
        self.sourceImage = image
        self.sourceCGImage = cgImage
        self.imageSize = CGSize(width: cgImage.width, height: cgImage.height)
    }

    func replaceImage(image: NSImage, cgImage: CGImage, url: URL?) {
        sourceImage = image
        sourceCGImage = cgImage
        imageSize = CGSize(width: cgImage.width, height: cgImage.height)
        annotations = []
        selectedAnnotationID = nil
        cropRect = nil
        outputScale = 1.0
        undoStack = []
        redoStack = []
        statusMessage = nil
        lastSavedURL = url
    }

    private func currentSnapshot() -> EditorSnapshot {
        EditorSnapshot(
            annotations: annotations,
            cropRect: cropRect,
            outputScale: outputScale,
            frameStyle: frameStyle
        )
    }

    func pushUndoState() {
        undoStack.append(currentSnapshot())
        if undoStack.count > 60 {
            undoStack.removeFirst()
        }
        redoStack.removeAll()
    }

    func undo() {
        guard let previous = undoStack.popLast() else { return }
        redoStack.append(currentSnapshot())
        applySnapshot(previous)
    }

    func redo() {
        guard let next = redoStack.popLast() else { return }
        undoStack.append(currentSnapshot())
        applySnapshot(next)
    }

    private func applySnapshot(_ snap: EditorSnapshot) {
        annotations = snap.annotations
        cropRect = snap.cropRect
        outputScale = snap.outputScale
        frameStyle = snap.frameStyle
        if let id = selectedAnnotationID, !annotations.contains(where: { $0.id == id }) {
            selectedAnnotationID = nil
        }
    }

    func addAnnotation(_ item: AnnotationItem) {
        pushUndoState()
        annotations.append(item)
        selectedAnnotationID = item.id
    }

    func deleteSelected() {
        guard let id = selectedAnnotationID else { return }
        pushUndoState()
        annotations.removeAll { $0.id == id }
        selectedAnnotationID = nil
    }

    func updateAnnotationText(id: UUID, newText: String) {
        guard let idx = annotations.firstIndex(where: { $0.id == id }) else { return }
        if case let .text(origin, _, fontSize, maxWidth) = annotations[idx].kind {
            pushUndoState()
            annotations[idx].kind = .text(
                origin: origin,
                text: newText,
                fontSize: fontSize,
                maxWidth: maxWidth
            )
        }
    }

    func updateSelectedBlurStrength(_ strength: CGFloat) {
        blurStrength = strength
        guard let id = selectedAnnotationID,
              let idx = annotations.firstIndex(where: { $0.id == id }),
              case let .blur(rect, _) = annotations[idx].kind else { return }
        pushUndoState()
        annotations[idx].kind = .blur(rect: rect, pixelScale: strength)
    }

    func setCrop(_ rect: CGRect?) {
        pushUndoState()
        cropRect = rect
    }

    func toggleFrame() {
        pushUndoState()
        frameStyle.enabled.toggle()
    }

    func setFrameBackground(_ bg: String) {
        pushUndoState()
        frameStyle.backgroundHex = bg
    }

    func setOutputScale(_ scale: CGFloat) {
        pushUndoState()
        outputScale = scale
    }
}
