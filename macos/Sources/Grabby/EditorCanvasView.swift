import AppKit
import SwiftUI

final class CanvasInteractionModel: ObservableObject {
    @Published var dragStartImagePoint: CGPoint?
    @Published var dragCurrentImagePoint: CGPoint?
    @Published var movingAnnotationOriginal: AnnotationItem?
    @Published var activeDragHandle: DragHandle?
    @Published var activeHandleAnnotationID: UUID?
    @Published var pendingTextOrigin: CGPoint?
    @Published var editingTextID: UUID?
    @Published var textInputValue: String = ""
    @Published var showTextPrompt: Bool = false
}

struct EditorCanvasView: View {
    @ObservedObject var viewModel: EditorViewModel
    @ObservedObject var interaction = CanvasInteractionModel()

    private var previewAnnotations: [AnnotationItem] {
        var list = viewModel.annotations
        if let draft = draftAnnotation {
            list.append(draft)
        }
        return list
    }

    private var draftAnnotation: AnnotationItem? {
        guard let start = interaction.dragStartImagePoint, let current = interaction.dragCurrentImagePoint else { return nil }
        let rect = CGRect(
            x: min(start.x, current.x),
            y: min(start.y, current.y),
            width: abs(current.x - start.x),
            height: abs(current.y - start.y)
        )
        switch viewModel.selectedTool {
        case .arrow:
            return AnnotationItem(kind: .arrow(start: start, end: current), color: viewModel.selectedColor, strokeWidth: viewModel.strokeWidth)
        case .rectangle:
            return AnnotationItem(kind: .rectangle(rect: rect), color: viewModel.selectedColor, strokeWidth: viewModel.strokeWidth)
        case .blur:
            return AnnotationItem(kind: .blur(rect: rect, pixelScale: viewModel.blurStrength), color: viewModel.selectedColor, strokeWidth: viewModel.strokeWidth)
        case .spotlight:
            return AnnotationItem(kind: .spotlight(rect: rect), color: viewModel.selectedColor, strokeWidth: viewModel.strokeWidth)
        case .select, .step, .text, .crop:
            return nil
        }
    }

    private var activeCropDraft: CGRect? {
        guard viewModel.selectedTool == .crop,
              let start = interaction.dragStartImagePoint,
              let current = interaction.dragCurrentImagePoint else {
            return viewModel.cropRect
        }
        return CGRect(
            x: min(start.x, current.x),
            y: min(start.y, current.y),
            width: abs(current.x - start.x),
            height: abs(current.y - start.y)
        )
    }

    var body: some View {
        GeometryReader { geo in
            let fitted = fittedRect(container: geo.size, imageSize: viewModel.imageSize)
            let scaleX = viewModel.imageSize.width / max(1, fitted.width)
            let scaleY = viewModel.imageSize.height / max(1, fitted.height)

            ZStack(alignment: .topLeading) {
                // Dark checkerboard/canvas backdrop
                Color(nsColor: .windowBackgroundColor)
                    .overlay(Color.black.opacity(0.25))

                if let rendered = ImageRenderer.render(
                    source: viewModel.sourceCGImage,
                    annotations: previewAnnotations,
                    cropRect: nil,
                    frameStyle: viewModel.frameStyle,
                    outputScale: 1.0,
                    includeCropAndFrame: false
                ) {
                    if viewModel.frameStyle.enabled {
                        let (c1, c2) = viewModel.frameStyle.backgroundColors
                        let framePad: CGFloat = 24
                        RoundedRectangle(cornerRadius: 10)
                            .fill(
                                LinearGradient(
                                    colors: [Color(nsColor: c1), Color(nsColor: c2)],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                )
                            )
                            .frame(width: fitted.width + framePad * 2, height: fitted.height + framePad * 2)
                            .position(x: fitted.midX, y: fitted.midY)
                            .allowsHitTesting(false)
                    }

                    Image(nsImage: NSImage(cgImage: rendered, size: NSSize(width: rendered.width, height: rendered.height)))
                        .resizable()
                        .interpolation(.high)
                        .frame(width: fitted.width, height: fitted.height)
                        .clipShape(RoundedRectangle(cornerRadius: viewModel.frameStyle.enabled ? 10 : 0))
                        .shadow(color: .black.opacity(viewModel.frameStyle.enabled ? 0.55 : 0.25), radius: viewModel.frameStyle.enabled ? 18 : 6, y: 4)
                        .position(x: fitted.midX, y: fitted.midY)
                }

                // Selected annotation highlight + draggable handles
                if let selectedID = viewModel.selectedAnnotationID,
                   let selected = viewModel.annotations.first(where: { $0.id == selectedID }) {
                    // Dashed box for non-arrow shapes (arrows use endpoint dots)
                    if case .arrow = selected.kind {
                        EmptyView()
                    } else {
                        let b = selected.boundingRect
                        let uiRect = CGRect(
                            x: fitted.minX + b.minX / scaleX,
                            y: fitted.minY + b.minY / scaleY,
                            width: b.width / scaleX,
                            height: b.height / scaleY
                        )
                        RoundedRectangle(cornerRadius: 4)
                            .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 2, dash: [5, 4]))
                            .frame(width: uiRect.width, height: uiRect.height)
                            .position(x: uiRect.midX, y: uiRect.midY)
                            .allowsHitTesting(false)
                    }

                    // Draggable endpoint / corner handles
                    ForEach(Array(selected.handles.enumerated()), id: \.offset) { _, pair in
                        let pt = pair.1
                        let uiX = fitted.minX + pt.x / scaleX
                        let uiY = fitted.minY + pt.y / scaleY
                        Circle()
                            .fill(Color.white)
                            .frame(width: 12, height: 12)
                            .overlay(
                                Circle()
                                    .stroke(Color.accentColor, lineWidth: 2.5)
                            )
                            .shadow(color: .black.opacity(0.35), radius: 3, y: 1)
                            .position(x: uiX, y: uiY)
                            .allowsHitTesting(false)
                    }
                }

                // Crop overlay visualization
                if let crop = activeCropDraft {
                    let uiCrop = CGRect(
                        x: fitted.minX + crop.minX / scaleX,
                        y: fitted.minY + crop.minY / scaleY,
                        width: crop.width / scaleX,
                        height: crop.height / scaleY
                    )
                    // Dim outside crop area
                    Path { p in
                        p.addRect(fitted)
                        p.addRect(uiCrop)
                    }
                    .fill(Color.black.opacity(0.45), style: FillStyle(eoFill: true))
                    .allowsHitTesting(false)

                    Rectangle()
                        .stroke(Color.white, lineWidth: 2)
                        .frame(width: uiCrop.width, height: uiCrop.height)
                        .position(x: uiCrop.midX, y: uiCrop.midY)
                        .allowsHitTesting(false)
                }
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        let startPt = toImagePoint(value.startLocation, fitted: fitted, scaleX: scaleX, scaleY: scaleY)
                        let currPt = toImagePoint(value.location, fitted: fitted, scaleX: scaleX, scaleY: scaleY)
                        let handleTolerance = 14.0 * max(scaleX, scaleY)

                        // 1. Continue handle drag (re-aim arrow / resize box)
                        if let activeHandle = interaction.activeDragHandle,
                           let targetID = interaction.activeHandleAnnotationID,
                           let idx = viewModel.annotations.firstIndex(where: { $0.id == targetID }) {
                            viewModel.annotations[idx] = viewModel.annotations[idx].updatingHandle(activeHandle, to: currPt)
                            return
                        }

                        // 2. Continue an active whole-annotation move
                        if let orig = interaction.movingAnnotationOriginal,
                           let idx = viewModel.annotations.firstIndex(where: { $0.id == orig.id }) {
                            let delta = CGSize(width: currPt.x - startPt.x, height: currPt.y - startPt.y)
                            viewModel.annotations[idx] = orig.translated(by: delta)
                            return
                        }

                        // 3. Check handle or body hit on selected annotation
                        if interaction.dragStartImagePoint == nil,
                           viewModel.selectedTool != .crop,
                           let selectedID = viewModel.selectedAnnotationID,
                           let selected = viewModel.annotations.first(where: { $0.id == selectedID }) {
                            if let handle = selected.hitTestHandle(at: startPt, tolerance: handleTolerance) {
                                viewModel.pushUndoState()
                                interaction.activeDragHandle = handle
                                interaction.activeHandleAnnotationID = selected.id
                                if let idx = viewModel.annotations.firstIndex(where: { $0.id == selected.id }) {
                                    viewModel.annotations[idx] = viewModel.annotations[idx].updatingHandle(handle, to: currPt)
                                }
                                return
                            }
                            if selected.hitTestBody(at: startPt, tolerance: 14.0 * max(scaleX, scaleY)) {
                                viewModel.pushUndoState()
                                interaction.movingAnnotationOriginal = selected
                                if let idx = viewModel.annotations.firstIndex(where: { $0.id == selected.id }) {
                                    let delta = CGSize(width: currPt.x - startPt.x, height: currPt.y - startPt.y)
                                    viewModel.annotations[idx] = selected.translated(by: delta)
                                }
                                return
                            }
                        }

                        if viewModel.selectedTool == .select {
                            if let hit = hitTestAnnotation(at: startPt, tolerance: 14.0 * max(scaleX, scaleY)) {
                                viewModel.selectedAnnotationID = hit.id
                                if let handle = hit.hitTestHandle(at: startPt, tolerance: handleTolerance) {
                                    viewModel.pushUndoState()
                                    interaction.activeDragHandle = handle
                                    interaction.activeHandleAnnotationID = hit.id
                                } else {
                                    viewModel.pushUndoState()
                                    interaction.movingAnnotationOriginal = hit
                                }
                            } else {
                                viewModel.selectedAnnotationID = nil
                            }
                        } else if viewModel.selectedTool == .step || viewModel.selectedTool == .text {
                            // Handled on tap/end
                            interaction.dragStartImagePoint = startPt
                        } else {
                            interaction.dragStartImagePoint = startPt
                            interaction.dragCurrentImagePoint = currPt
                        }
                    }
                    .onEnded { value in
                        // Finish active handle drag or shape move cleanly
                        if interaction.activeDragHandle != nil || interaction.movingAnnotationOriginal != nil {
                            interaction.activeDragHandle = nil
                            interaction.activeHandleAnnotationID = nil
                            interaction.movingAnnotationOriginal = nil
                            interaction.dragStartImagePoint = nil
                            interaction.dragCurrentImagePoint = nil
                            return
                        }

                        let startPt = toImagePoint(value.startLocation, fitted: fitted, scaleX: scaleX, scaleY: scaleY)
                        let endPt = toImagePoint(value.location, fitted: fitted, scaleX: scaleX, scaleY: scaleY)

                        switch viewModel.selectedTool {
                        case .select:
                            break
                        case .step:
                            let item = AnnotationItem(
                                kind: .step(center: endPt, number: viewModel.nextStepNumber),
                                color: viewModel.selectedColor,
                                strokeWidth: viewModel.strokeWidth
                            )
                            viewModel.addAnnotation(item)
                        case .text:
                            if let hit = hitTestAnnotation(at: endPt, tolerance: 14.0 * max(scaleX, scaleY)),
                               case let .text(_, existing, _, _) = hit.kind {
                                interaction.editingTextID = hit.id
                                interaction.textInputValue = existing
                                interaction.pendingTextOrigin = nil
                            } else {
                                interaction.editingTextID = nil
                                interaction.textInputValue = ""
                                interaction.pendingTextOrigin = endPt
                            }
                            interaction.showTextPrompt = true
                        case .crop:
                            let rect = CGRect(
                                x: min(startPt.x, endPt.x),
                                y: min(startPt.y, endPt.y),
                                width: abs(endPt.x - startPt.x),
                                height: abs(endPt.y - startPt.y)
                            )
                            if rect.width >= 20, rect.height >= 20 {
                                viewModel.setCrop(rect)
                            }
                        case .arrow, .rectangle, .blur, .spotlight:
                            let dist = hypot(endPt.x - startPt.x, endPt.y - startPt.y)
                            if dist >= 6, let finalDraft = draftAnnotation {
                                viewModel.addAnnotation(finalDraft)
                            } else if let hit = hitTestAnnotation(at: endPt, tolerance: 14.0 * max(scaleX, scaleY)) {
                                // Single click selects another annotation
                                viewModel.selectedAnnotationID = hit.id
                            } else {
                                // Empty click deselects handles cleanly
                                viewModel.selectedAnnotationID = nil
                            }
                        }

                        interaction.dragStartImagePoint = nil
                        interaction.dragCurrentImagePoint = nil
                    }
            )
            .sheet(isPresented: $interaction.showTextPrompt) {
                VStack(spacing: 14) {
                    Text(interaction.editingTextID == nil ? "Add Text Callout" : "Edit Text Callout")
                        .font(.headline)
                    TextField("Enter label...", text: $interaction.textInputValue)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 300)
                        .onSubmit {
                            commitTextPrompt()
                        }
                    HStack {
                        Button("Cancel") {
                            interaction.showTextPrompt = false
                        }
                        Spacer()
                        Button("Save") {
                            commitTextPrompt()
                        }
                        .keyboardShortcut(.defaultAction)
                    }
                }
                .padding(20)
            }
        }
    }

    private func commitTextPrompt() {
        let trimmed = interaction.textInputValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if let editID = interaction.editingTextID {
            if !trimmed.isEmpty {
                viewModel.updateAnnotationText(id: editID, newText: trimmed)
            }
        } else if let origin = interaction.pendingTextOrigin, !trimmed.isEmpty {
            let fontSize = max(20, viewModel.imageSize.width / 55.0)
            let item = AnnotationItem(
                kind: .text(origin: origin, text: trimmed, fontSize: fontSize),
                color: viewModel.selectedColor,
                strokeWidth: viewModel.strokeWidth
            )
            viewModel.addAnnotation(item)
        }
        interaction.showTextPrompt = false
        interaction.pendingTextOrigin = nil
        interaction.editingTextID = nil
    }

    private func hitTestAnnotation(at point: CGPoint, tolerance: CGFloat = 14) -> AnnotationItem? {
        for item in viewModel.annotations.reversed() {
            if item.hitTestHandle(at: point, tolerance: tolerance) != nil || item.hitTestBody(at: point, tolerance: tolerance) {
                return item
            }
        }
        return nil
    }

    private func fittedRect(container: CGSize, imageSize: CGSize) -> CGRect {
        let pad: CGFloat = viewModel.frameStyle.enabled ? 48 : 24
        let availW = max(1, container.width - pad * 2)
        let availH = max(1, container.height - pad * 2)
        let scale = min(availW / max(1, imageSize.width), availH / max(1, imageSize.height), 1.0)
        let w = imageSize.width * scale
        let h = imageSize.height * scale
        return CGRect(
            x: (container.width - w) / 2,
            y: (container.height - h) / 2,
            width: w,
            height: h
        )
    }

    private func toImagePoint(_ location: CGPoint, fitted: CGRect, scaleX: CGFloat, scaleY: CGFloat) -> CGPoint {
        let clampedX = min(max(location.x, fitted.minX), fitted.maxX)
        let clampedY = min(max(location.y, fitted.minY), fitted.maxY)
        return CGPoint(
            x: (clampedX - fitted.minX) * scaleX,
            y: (clampedY - fitted.minY) * scaleY
        )
    }
}
