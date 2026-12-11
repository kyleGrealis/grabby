import AppKit
import CoreImage

enum ImageRenderer {
    private static let ciContext = CIContext(options: [.useSoftwareRenderer: false])

    /// Renders source with annotations, crop, rounded frame, and scale.
    /// Annotation coordinates use top-left-origin image pixel space.
    static func render(
        source: CGImage,
        annotations: [AnnotationItem],
        cropRect: CGRect?,
        frameStyle: FrameStyle,
        outputScale: CGFloat,
        includeCropAndFrame: Bool = true
    ) -> CGImage? {
        let imgW = CGFloat(source.width)
        let imgH = CGFloat(source.height)
        guard imgW > 0, imgH > 0 else { return nil }

        // 1. Apply pixelate/blur annotations via CoreImage on source first
        var baseCG = source
        let blurRects: [(CGRect, CGFloat)] = annotations.compactMap { item in
            if case let .blur(rect, scale) = item.kind {
                return (rect.standardized, scale)
            }
            return nil
        }

        if !blurRects.isEmpty {
            let baseCI = CIImage(cgImage: source)
            var composite = baseCI
            for (rect, pixelScale) in blurRects {
                guard rect.width >= 2, rect.height >= 2 else { continue }
                // Convert top-left image coords to CoreImage bottom-left coords
                let ciRect = CGRect(
                    x: max(0, rect.minX),
                    y: max(0, imgH - rect.maxY),
                    width: min(imgW - max(0, rect.minX), rect.width),
                    height: min(imgH - max(0, imgH - rect.maxY), rect.height)
                )
                guard ciRect.width >= 1, ciRect.height >= 1 else { continue }

                let clamped = baseCI.clampedToExtent()
                let pixellated = clamped
                    .applyingFilter("CIPixellate", parameters: [
                        kCIInputScaleKey: max(10.0, pixelScale),
                        kCIInputCenterKey: CIVector(x: ciRect.midX, y: ciRect.midY)
                    ])
                    .cropped(to: ciRect)

                composite = pixellated.composited(over: composite)
            }
            if let rendered = ciContext.createCGImage(composite, from: CGRect(x: 0, y: 0, width: imgW, height: imgH)) {
                baseCG = rendered
            }
        }

        // 2. Draw base, spotlight, and vectors into full-size CGContext
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(
                data: nil,
                width: Int(imgW),
                height: Int(imgH),
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else {
            return nil
        }

        ctx.interpolationQuality = .high
        ctx.setAllowsAntialiasing(true)
        ctx.setShouldAntialias(true)

        // Draw base image in standard bottom-left coords
        ctx.draw(baseCG, in: CGRect(x: 0, y: 0, width: imgW, height: imgH))

        // Flip to top-left origin for annotations
        ctx.saveGState()
        ctx.translateBy(x: 0, y: imgH)
        ctx.scaleBy(x: 1, y: -1)

        // 2a. Spotlights (dim everything outside spotlight rects)
        let spotlights: [CGRect] = annotations.compactMap { item in
            if case let .spotlight(rect) = item.kind {
                return rect.standardized
            }
            return nil
        }
        if !spotlights.isEmpty {
            ctx.saveGState()
            let maskPath = CGMutablePath()
            maskPath.addRect(CGRect(x: 0, y: 0, width: imgW, height: imgH))
            for sRect in spotlights {
                maskPath.addRoundedRect(in: sRect, cornerWidth: 8, cornerHeight: 8)
            }
            ctx.addPath(maskPath)
            ctx.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.56))
            ctx.fillPath(using: .evenOdd)

            // Subtle bright rim around spotlighted regions
            ctx.setStrokeColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.85))
            ctx.setLineWidth(2.5)
            for sRect in spotlights {
                let border = CGPath(roundedRect: sRect, cornerWidth: 8, cornerHeight: 8, transform: nil)
                ctx.addPath(border)
                ctx.strokePath()
            }
            ctx.restoreGState()
        }

        // 2b. Vector annotations (boxes, arrows, steps, text)
        for item in annotations {
            switch item.kind {
            case let .rectangle(rect):
                drawRectangle(ctx: ctx, rect: rect.standardized, color: item.color, strokeWidth: item.strokeWidth)
            case let .arrow(start, end):
                drawArrow(ctx: ctx, start: start, end: end, color: item.color, strokeWidth: item.strokeWidth)
            case let .step(center, number):
                drawStepBadge(ctx: ctx, center: center, number: number, color: item.color, scale: max(1.0, imgW / 1400.0))
            case let .text(origin, text, fontSize, maxWidth):
                drawTextCallout(
                    ctx: ctx,
                    origin: origin,
                    text: text,
                    fontSize: fontSize,
                    maxWidth: maxWidth,
                    color: item.color
                )
            case .blur, .spotlight:
                break
            }
        }

        ctx.restoreGState()

        guard var annotatedCG = ctx.makeImage() else { return nil }
        guard includeCropAndFrame else { return annotatedCG }

        // 3. Apply crop
        if let crop = cropRect?.standardized {
            let clamped = crop.intersection(CGRect(x: 0, y: 0, width: imgW, height: imgH))
            if clamped.width >= 10, clamped.height >= 10,
               let cropped = annotatedCG.cropping(to: clamped) {
                annotatedCG = cropped
            }
        }

        // 4. Apply optional rounded shadow frame
        if frameStyle.enabled {
            if let framed = applyFrame(to: annotatedCG, style: frameStyle) {
                annotatedCG = framed
            }
        }

        // 5. Apply output resize scale
        if abs(outputScale - 1.0) > 0.01 {
            let targetW = max(1, Int(CGFloat(annotatedCG.width) * outputScale))
            let targetH = max(1, Int(CGFloat(annotatedCG.height) * outputScale))
            if let resizedCtx = CGContext(
                data: nil,
                width: targetW,
                height: targetH,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) {
                resizedCtx.interpolationQuality = .high
                resizedCtx.draw(annotatedCG, in: CGRect(x: 0, y: 0, width: targetW, height: targetH))
                if let resized = resizedCtx.makeImage() {
                    annotatedCG = resized
                }
            }
        }

        return annotatedCG
    }

    private static func drawRectangle(ctx: CGContext, rect: CGRect, color: AnnotationColor, strokeWidth: CGFloat) {
        guard rect.width >= 2, rect.height >= 2 else { return }
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: 2), blur: 6, color: CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.35))
        ctx.setStrokeColor(color.cgColor)
        ctx.setLineWidth(strokeWidth)
        let corner = min(10, min(rect.width, rect.height) * 0.2)
        let path = CGPath(roundedRect: rect, cornerWidth: corner, cornerHeight: corner, transform: nil)
        ctx.addPath(path)
        ctx.strokePath()
        ctx.restoreGState()
    }

    private static func drawArrow(ctx: CGContext, start: CGPoint, end: CGPoint, color: AnnotationColor, strokeWidth: CGFloat) {
        let dx = end.x - start.x
        let dy = end.y - start.y
        let length = hypot(dx, dy)
        guard length >= 4 else { return }

        let angle = atan2(dy, dx)
        let headLength = max(16, strokeWidth * 4.2)
        let headWidth = max(13, strokeWidth * 3.4)
        let shaftEnd = CGPoint(
            x: end.x - cos(angle) * (headLength * 0.72),
            y: end.y - sin(angle) * (headLength * 0.72)
        )

        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: 2), blur: 6, color: CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.40))
        ctx.setStrokeColor(color.cgColor)
        ctx.setFillColor(color.cgColor)
        ctx.setLineWidth(strokeWidth)
        ctx.setLineCap(.round)

        ctx.beginPath()
        ctx.move(to: start)
        ctx.addLine(to: shaftEnd)
        ctx.strokePath()

        let leftWing = CGPoint(
            x: end.x - headLength * cos(angle) + (headWidth / 2) * sin(angle),
            y: end.y - headLength * sin(angle) - (headWidth / 2) * cos(angle)
        )
        let rightWing = CGPoint(
            x: end.x - headLength * cos(angle) - (headWidth / 2) * sin(angle),
            y: end.y - headLength * sin(angle) + (headWidth / 2) * cos(angle)
        )

        ctx.beginPath()
        ctx.move(to: end)
        ctx.addLine(to: leftWing)
        ctx.addLine(to: rightWing)
        ctx.closePath()
        ctx.fillPath()
        ctx.restoreGState()
    }

    private static func drawStepBadge(ctx: CGContext, center: CGPoint, number: Int, color: AnnotationColor, scale: CGFloat) {
        let radius: CGFloat = 20 * min(1.5, scale)
        let circleRect = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)

        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: 3), blur: 8, color: CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.45))
        ctx.setFillColor(color.cgColor)
        ctx.fillEllipse(in: circleRect)

        ctx.setShadow(offset: .zero, blur: 0, color: nil)
        ctx.setStrokeColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.95))
        ctx.setLineWidth(3)
        ctx.strokeEllipse(in: circleRect)

        let textColor: NSColor = (color.id == "white" || color.id == "yellow") ? .black : .white
        let font = NSFont.systemFont(ofSize: radius * 1.15, weight: .bold)
        let str = NSAttributedString(
            string: "\(number)",
            attributes: [.font: font, .foregroundColor: textColor]
        )
        let textSize = str.size()
        let drawPoint = CGPoint(
            x: center.x - textSize.width / 2,
            y: center.y - textSize.height / 2
        )

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
        str.draw(at: drawPoint)
        NSGraphicsContext.restoreGraphicsState()
        ctx.restoreGState()
    }

    private static func drawTextCallout(
        ctx: CGContext,
        origin: CGPoint,
        text: String,
        fontSize: CGFloat,
        maxWidth: CGFloat?,
        color: AnnotationColor
    ) {
        let display = text.isEmpty ? "Note" : text
        let textColor: NSColor = (color.id == "white" || color.id == "yellow") ? .black : .white
        let font = NSFont.systemFont(ofSize: fontSize, weight: .semibold)
        let para = NSMutableParagraphStyle()
        para.lineBreakMode = .byWordWrapping
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: textColor,
            .paragraphStyle: para
        ]
        let wrapW = maxWidth ?? max(260, fontSize * 18)
        let measured = (display as NSString).boundingRect(
            with: CGSize(width: wrapW, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: attrs
        )
        let padX: CGFloat = 14
        let padY: CGFloat = 8
        let textW = ceil(measured.width)
        let textH = ceil(measured.height)
        let bgRect = CGRect(
            x: origin.x,
            y: origin.y,
            width: max(80, textW + padX * 2),
            height: max(fontSize + 16, textH + padY * 2)
        )

        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: 3), blur: 8, color: CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.35))
        let pill = CGPath(roundedRect: bgRect, cornerWidth: 8, cornerHeight: 8, transform: nil)
        ctx.setFillColor(color.cgColor)
        ctx.addPath(pill)
        ctx.fillPath()

        ctx.setShadow(offset: .zero, blur: 0, color: nil)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
        let textRect = CGRect(x: origin.x + padX, y: origin.y + padY, width: textW + 2, height: textH + 2)
        (display as NSString).draw(
            with: textRect,
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: attrs
        )
        NSGraphicsContext.restoreGraphicsState()
        ctx.restoreGState()
    }

    private static func applyFrame(to image: CGImage, style: FrameStyle) -> CGImage? {
        let imgW = CGFloat(image.width)
        let imgH = CGFloat(image.height)
        let pad = style.padding * 2
        let outW = Int(imgW + pad * 2)
        let outH = Int(imgH + pad * 2)

        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(
                data: nil,
                width: outW,
                height: outH,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else {
            return nil
        }

        // Gradient background
        let (c1, c2) = style.backgroundColors
        if let gradient = CGGradient(
            colorsSpace: colorSpace,
            colors: [c1.cgColor, c2.cgColor] as CFArray,
            locations: [0.0, 1.0]
        ) {
            ctx.drawLinearGradient(
                gradient,
                start: CGPoint(x: 0, y: CGFloat(outH)),
                end: CGPoint(x: CGFloat(outW), y: 0),
                options: []
            )
        }

        let targetRect = CGRect(x: pad, y: pad, width: imgW, height: imgH)
        let radius = style.cornerRadius * 2
        let roundedPath = CGPath(roundedRect: targetRect, cornerWidth: radius, cornerHeight: radius, transform: nil)

        // Elevation shadow behind rounded image
        ctx.saveGState()
        ctx.setShadow(
            offset: CGSize(width: 0, height: -10),
            blur: style.shadowRadius * 1.5,
            color: CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.45)
        )
        ctx.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1))
        ctx.addPath(roundedPath)
        ctx.fillPath()
        ctx.restoreGState()

        // Clip and draw image
        ctx.saveGState()
        ctx.addPath(roundedPath)
        ctx.clip()
        ctx.draw(image, in: targetRect)
        ctx.restoreGState()

        return ctx.makeImage()
    }
}
