import {
  Annotation,
  FrameStyle,
  Rect,
  annotationRect,
  resolveFrameGradient,
} from "./models.ts";

function roundedRectPath(ctx: CanvasRenderingContext2D, x: number, y: number, w: number, h: number, r: number): void {
  const rad = Math.min(r, w / 2, h / 2);
  ctx.beginPath();
  ctx.roundRect(x, y, w, h, rad);
}

export function renderAnnotatedCanvas(
  source: HTMLImageElement,
  annotations: readonly Annotation[],
  cropRect: Rect | null,
  frame: FrameStyle,
  outputScale: number,
  includeCropAndFrame: boolean
): HTMLCanvasElement {
  const imgW = source.naturalWidth;
  const imgH = source.naturalHeight;

  const base = document.createElement("canvas");
  base.width = imgW;
  base.height = imgH;
  const ctx = base.getContext("2d")!;
  ctx.drawImage(source, 0, 0);

  // 1. Pixelate / Blur redactions
  for (const item of annotations) {
    if (item.kind !== "blur") continue;
    const r = annotationRect(item);
    const x0 = Math.max(0, Math.floor(r.x));
    const y0 = Math.max(0, Math.floor(r.y));
    const x1 = Math.min(imgW, Math.ceil(r.x + r.w));
    const y1 = Math.min(imgH, Math.ceil(r.y + r.h));
    const rw = x1 - x0;
    const rh = y1 - y0;
    if (rw < 2 || rh < 2) continue;

    const block = Math.max(10, item.pixelScale ?? 16);
    const small = document.createElement("canvas");
    small.width = Math.max(1, Math.floor(rw / block));
    small.height = Math.max(1, Math.floor(rh / block));
    const sctx = small.getContext("2d")!;
    sctx.drawImage(base, x0, y0, rw, rh, 0, 0, small.width, small.height);

    ctx.save();
    ctx.imageSmoothingEnabled = false;
    ctx.drawImage(small, 0, 0, small.width, small.height, x0, y0, rw, rh);
    ctx.restore();
  }

  // 2. Spotlights (dim outside spotlight rects)
  const spotlights = annotations.filter((a) => a.kind === "spotlight").map(annotationRect);
  if (spotlights.length > 0) {
    ctx.save();
    ctx.beginPath();
    ctx.rect(0, 0, imgW, imgH);
    for (const s of spotlights) {
      if (s.w >= 2 && s.h >= 2) {
        ctx.roundRect(s.x, s.y, s.w, s.h, 8);
      }
    }
    ctx.fillStyle = "rgba(0, 0, 0, 0.56)";
    ctx.fill("evenodd");

    ctx.strokeStyle = "rgba(255, 255, 255, 0.85)";
    ctx.lineWidth = 2.5;
    for (const s of spotlights) {
      if (s.w >= 2 && s.h >= 2) {
        roundedRectPath(ctx, s.x, s.y, s.w, s.h, 8);
        ctx.stroke();
      }
    }
    ctx.restore();
  }

  // 3. Vector annotations
  for (const item of annotations) {
    if (item.kind === "rectangle") {
      const r = annotationRect(item);
      if (r.w < 2 || r.h < 2) continue;
      ctx.save();
      ctx.shadowColor = "rgba(0,0,0,0.35)";
      ctx.shadowBlur = 6;
      ctx.shadowOffsetY = 2;
      ctx.strokeStyle = item.color.hex;
      ctx.lineWidth = item.strokeWidth;
      roundedRectPath(ctx, r.x, r.y, r.w, r.h, Math.min(10, Math.min(r.w, r.h) * 0.2));
      ctx.stroke();
      ctx.restore();
    } else if (item.kind === "arrow") {
      drawArrow(ctx, item.x1, item.y1, item.x2, item.y2, item.color.hex, item.strokeWidth);
    } else if (item.kind === "step") {
      drawStepBadge(ctx, item.x1, item.y1, item.number ?? 1, item.color.hex, item.color.id, Math.max(1, imgW / 1400));
    } else if (item.kind === "text") {
      drawTextCallout(
        ctx,
        item.x1,
        item.y1,
        item.text || "Note",
        item.fontSize ?? 24,
        item.maxWidth,
        item.color.hex,
        item.color.id
      );
    }
  }

  if (!includeCropAndFrame) {
    return base;
  }

  // 4. Crop
  let current = base;
  if (cropRect && cropRect.w >= 10 && cropRect.h >= 10) {
    const x0 = Math.max(0, Math.floor(cropRect.x));
    const y0 = Math.max(0, Math.floor(cropRect.y));
    const x1 = Math.min(imgW, Math.ceil(cropRect.x + cropRect.w));
    const y1 = Math.min(imgH, Math.ceil(cropRect.y + cropRect.h));
    if (x1 - x0 >= 10 && y1 - y0 >= 10) {
      const cropped = document.createElement("canvas");
      cropped.width = x1 - x0;
      cropped.height = y1 - y0;
      cropped.getContext("2d")!.drawImage(current, x0, y0, cropped.width, cropped.height, 0, 0, cropped.width, cropped.height);
      current = cropped;
    }
  }

  // 5. Rounded shadow frame
  if (frame.enabled) {
    const pad = frame.padding * 2;
    const framed = document.createElement("canvas");
    framed.width = current.width + pad * 2;
    framed.height = current.height + pad * 2;
    const fctx = framed.getContext("2d")!;

    const [c1, c2] = resolveFrameGradient(frame);
    const grad = fctx.createLinearGradient(0, 0, framed.width, framed.height);
    grad.addColorStop(0, c1);
    grad.addColorStop(1, c2);
    fctx.fillStyle = grad;
    fctx.fillRect(0, 0, framed.width, framed.height);

    const rad = frame.cornerRadius * 2;
    fctx.save();
    fctx.shadowColor = "rgba(0, 0, 0, 0.45)";
    fctx.shadowBlur = frame.shadowRadius * 1.5;
    fctx.shadowOffsetY = 10;
    fctx.fillStyle = "#000";
    roundedRectPath(fctx, pad, pad, current.width, current.height, rad);
    fctx.fill();
    fctx.restore();

    fctx.save();
    roundedRectPath(fctx, pad, pad, current.width, current.height, rad);
    fctx.clip();
    fctx.drawImage(current, pad, pad);
    fctx.restore();
    current = framed;
  }

  // 6. Output resize
  if (Math.abs(outputScale - 1) > 0.01) {
    const resized = document.createElement("canvas");
    resized.width = Math.max(1, Math.round(current.width * outputScale));
    resized.height = Math.max(1, Math.round(current.height * outputScale));
    const rctx = resized.getContext("2d")!;
    rctx.imageSmoothingQuality = "high";
    rctx.drawImage(current, 0, 0, resized.width, resized.height);
    current = resized;
  }

  return current;
}

function drawArrow(
  ctx: CanvasRenderingContext2D,
  x1: number,
  y1: number,
  x2: number,
  y2: number,
  color: string,
  strokeWidth: number
): void {
  const dx = x2 - x1;
  const dy = y2 - y1;
  if (Math.hypot(dx, dy) < 4) return;

  const angle = Math.atan2(dy, dx);
  const headLen = Math.max(16, strokeWidth * 4.2);
  const headW = Math.max(13, strokeWidth * 3.4);
  const shaftX = x2 - Math.cos(angle) * (headLen * 0.72);
  const shaftY = y2 - Math.sin(angle) * (headLen * 0.72);

  ctx.save();
  ctx.shadowColor = "rgba(0, 0, 0, 0.4)";
  ctx.shadowBlur = 6;
  ctx.shadowOffsetY = 2;
  ctx.strokeStyle = color;
  ctx.fillStyle = color;
  ctx.lineWidth = strokeWidth;
  ctx.lineCap = "round";

  ctx.beginPath();
  ctx.moveTo(x1, y1);
  ctx.lineTo(shaftX, shaftY);
  ctx.stroke();

  const lx = x2 - headLen * Math.cos(angle) + (headW / 2) * Math.sin(angle);
  const ly = y2 - headLen * Math.sin(angle) - (headW / 2) * Math.cos(angle);
  const rx = x2 - headLen * Math.cos(angle) - (headW / 2) * Math.sin(angle);
  const ry = y2 - headLen * Math.sin(angle) + (headW / 2) * Math.cos(angle);

  ctx.beginPath();
  ctx.moveTo(x2, y2);
  ctx.lineTo(lx, ly);
  ctx.lineTo(rx, ry);
  ctx.closePath();
  ctx.fill();
  ctx.restore();
}

function drawStepBadge(
  ctx: CanvasRenderingContext2D,
  cx: number,
  cy: number,
  num: number,
  color: string,
  colorId: string,
  scale: number
): void {
  const r = 20 * Math.min(1.5, scale);
  ctx.save();
  ctx.shadowColor = "rgba(0, 0, 0, 0.45)";
  ctx.shadowBlur = 8;
  ctx.shadowOffsetY = 3;
  ctx.beginPath();
  ctx.arc(cx, cy, r, 0, Math.PI * 2);
  ctx.fillStyle = color;
  ctx.fill();

  ctx.shadowColor = "transparent";
  ctx.lineWidth = 3;
  ctx.strokeStyle = "rgba(255, 255, 255, 0.95)";
  ctx.stroke();

  ctx.fillStyle = colorId === "white" || colorId === "yellow" ? "#111" : "#fff";
  ctx.font = `700 ${Math.round(r * 1.15)}px system-ui, sans-serif`;
  ctx.textAlign = "center";
  ctx.textBaseline = "middle";
  ctx.fillText(String(num), cx, cy + 1);
  ctx.restore();
}

function drawTextCallout(
  ctx: CanvasRenderingContext2D,
  ox: number,
  oy: number,
  text: string,
  fontSize: number,
  maxWidth: number | undefined,
  color: string,
  colorId: string
): void {
  ctx.save();
  ctx.font = `600 ${Math.round(fontSize)}px system-ui, sans-serif`;
  const wrapW = maxWidth ?? Math.max(260, fontSize * 18);
  const lines: string[] = [];
  for (const para of text.split("\n")) {
    const words = para.split(/\s+/).filter(Boolean);
    if (words.length === 0) {
      lines.push("");
      continue;
    }
    let cur = words[0];
    for (let i = 1; i < words.length; i++) {
      const candidate = `${cur} ${words[i]}`;
      if (ctx.measureText(candidate).width <= wrapW) {
        cur = candidate;
      } else {
        lines.push(cur);
        cur = words[i];
      }
    }
    lines.push(cur);
  }
  const padX = 14;
  const padY = 8;
  const lineH = Math.round(fontSize * 1.28);
  const maxLineW = Math.max(...lines.map((l) => ctx.measureText(l).width), 56);
  const w = Math.max(84, Math.ceil(maxLineW) + padX * 2);
  const h = Math.max(fontSize + padY * 2, lines.length * lineH + padY * 2);

  ctx.shadowColor = "rgba(0, 0, 0, 0.35)";
  ctx.shadowBlur = 8;
  ctx.shadowOffsetY = 3;
  ctx.fillStyle = color;
  roundedRectPath(ctx, ox, oy, w, h, 8);
  ctx.fill();

  ctx.shadowColor = "transparent";
  ctx.fillStyle = colorId === "white" || colorId === "yellow" ? "#111" : "#fff";
  ctx.textBaseline = "top";
  lines.forEach((line, idx) => {
    ctx.fillText(line, ox + padX, oy + padY + idx * lineH);
  });
  ctx.restore();
}
