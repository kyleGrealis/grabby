export type ToolName =
  | "select"
  | "arrow"
  | "rectangle"
  | "step"
  | "text"
  | "blur"
  | "spotlight"
  | "crop";

export type DragHandle = "arrowStart" | "arrowEnd" | "tl" | "tr" | "bl" | "br" | "textWidth";

export interface Rect {
  x: number;
  y: number;
  w: number;
  h: number;
}

export interface Point {
  x: number;
  y: number;
}

export interface ColorSwatch {
  id: string;
  name: string;
  hex: string;
}

export const COLOR_PRESETS: readonly ColorSwatch[] = [
  { id: "red", name: "Red", hex: "#f54236" },
  { id: "orange", name: "Orange", hex: "#ff9400" },
  { id: "yellow", name: "Yellow", hex: "#facc1f" },
  { id: "green", name: "Green", hex: "#2ecc70" },
  { id: "blue", name: "Blue", hex: "#0a84ff" },
  { id: "purple", name: "Purple", hex: "#b052de" },
  { id: "white", name: "White", hex: "#ffffff" },
  { id: "black", name: "Black", hex: "#1a1a1f" },
];

export const TOOL_DEFS: readonly { id: ToolName; label: string; key: string; svg: string }[] = [
  {
    id: "select",
    label: "Select",
    key: "V",
    svg: '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M5 3l14 9-7 2-3 7z"/></svg>',
  },
  {
    id: "arrow",
    label: "Arrow",
    key: "A",
    svg: '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.2" stroke-linecap="round" stroke-linejoin="round"><line x1="5" y1="19" x2="19" y2="5"/><polyline points="10 5 19 5 19 14"/></svg>',
  },
  {
    id: "rectangle",
    label: "Box",
    key: "R",
    svg: '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linejoin="round"><rect x="4" y="5" width="16" height="14" rx="2"/></svg>',
  },
  {
    id: "step",
    label: "Step",
    key: "N",
    svg: '<svg viewBox="0 0 24 24" fill="currentColor"><circle cx="12" cy="12" r="9" fill="none" stroke="currentColor" stroke-width="2"/><text x="12" y="16" text-anchor="middle" font-size="12" font-weight="700">1</text></svg>',
  },
  {
    id: "text",
    label: "Text",
    key: "T",
    svg: '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M4 6h16M12 6v13M8 19h8"/></svg>',
  },
  {
    id: "blur",
    label: "Blur",
    key: "B",
    svg: '<svg viewBox="0 0 24 24" fill="currentColor"><rect x="4" y="4" width="5" height="5" rx="1"/><rect x="10" y="10" width="5" height="5" rx="1"/><rect x="15" y="4" width="5" height="5" rx="1"/><rect x="4" y="15" width="5" height="5" rx="1"/><rect x="15" y="15" width="5" height="5" rx="1"/></svg>',
  },
  {
    id: "spotlight",
    label: "Spotlight",
    key: "S",
    svg: '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round"><circle cx="12" cy="12" r="4"/><path d="M12 2v3M12 19v3M4.9 4.9l2.1 2.1M17 17l2.1 2.1M2 12h3M19 12h3M4.9 19.1L7 17M17 7l2.1-2.1"/></svg>',
  },
  {
    id: "crop",
    label: "Crop",
    key: "C",
    svg: '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M6 2v14a2 2 0 0 0 2 2h14"/><path d="M18 22V8a2 2 0 0 0-2-2H2"/></svg>',
  },
];

export type FramePreset = "slate" | "ocean" | "sunset" | "light";
export type FrameBackdrop = FramePreset | "custom";

export const FRAME_GRADIENTS: Record<FramePreset, [string, string]> = {
  slate: ["#1c212e", "#333d52"],
  ocean: ["#143d6b", "#247a9e"],
  sunset: ["#d95247", "#f59e42"],
  light: ["#edf0f5", "#dbe0eb"],
};

export interface FrameStyle {
  enabled: boolean;
  padding: number;
  cornerRadius: number;
  shadowRadius: number;
  background: FrameBackdrop;
  customColor?: string;
}

/** Shift a 6-digit hex color by delta (-255..255) for custom gradients. */
function shiftHex(hex: string, delta: number): string {
  const clean = hex.replace("#", "");
  if (clean.length !== 6) return hex;
  const clamp = (n: number) => Math.max(0, Math.min(255, n));
  const r = clamp(parseInt(clean.slice(0, 2), 16) + delta);
  const g = clamp(parseInt(clean.slice(2, 4), 16) + delta);
  const b = clamp(parseInt(clean.slice(4, 6), 16) + delta);
  return `#${r.toString(16).padStart(2, "0")}${g.toString(16).padStart(2, "0")}${b.toString(16).padStart(2, "0")}`;
}

export function resolveFrameGradient(frame: FrameStyle): [string, string] {
  if (frame.background === "custom") {
    const base = frame.customColor || "#6366f1";
    return [base, shiftHex(base, -28)];
  }
  return FRAME_GRADIENTS[frame.background];
}

export interface Annotation {
  id: string;
  kind: "arrow" | "rectangle" | "step" | "text" | "blur" | "spotlight";
  color: ColorSwatch;
  strokeWidth: number;
  x1: number;
  y1: number;
  x2: number;
  y2: number;
  number?: number;
  text?: string;
  fontSize?: number;
  maxWidth?: number;
  pixelScale?: number;
}

export interface EditorSnapshot {
  annotations: Annotation[];
  cropRect: Rect | null;
  outputScale: number;
  frame: FrameStyle;
}

export function normalizeRect(x1: number, y1: number, x2: number, y2: number): Rect {
  return {
    x: Math.min(x1, x2),
    y: Math.min(y1, y2),
    w: Math.abs(x2 - x1),
    h: Math.abs(y2 - y1),
  };
}

export function annotationRect(a: Annotation): Rect {
  return normalizeRect(a.x1, a.y1, a.x2, a.y2);
}

/** Estimate wrapped lines for text callouts without requiring a DOM canvas. */
export function wrapCalloutLines(text: string, fontSize: number, maxWidth?: number): { lines: string[]; boxW: number; boxH: number } {
  const wrapW = maxWidth ?? Math.max(260, fontSize * 18);
  const charW = fontSize * 0.56;
  const maxChars = Math.max(8, Math.floor(wrapW / charW));
  const lines: string[] = [];
  for (const para of (text || "Note").split("\n")) {
    const words = para.split(/\s+/).filter(Boolean);
    if (words.length === 0) {
      lines.push("");
      continue;
    }
    let cur = words[0];
    for (let i = 1; i < words.length; i++) {
      if (cur.length + 1 + words[i].length <= maxChars) {
        cur += " " + words[i];
      } else {
        lines.push(cur);
        cur = words[i];
      }
    }
    lines.push(cur);
  }
  const longest = Math.max(...lines.map((l) => l.length), 1);
  const textW = Math.min(wrapW, Math.max(56, longest * charW));
  const lineH = Math.round(fontSize * 1.28);
  return {
    lines,
    boxW: Math.max(84, Math.ceil(textW) + 28),
    boxH: Math.max(fontSize + 16, lines.length * lineH + 16),
  };
}

export function annotationBounds(a: Annotation): Rect {
  if (a.kind === "arrow") {
    const r = annotationRect(a);
    return { x: r.x - 14, y: r.y - 14, w: r.w + 28, h: r.h + 28 };
  }
  if (a.kind === "rectangle" || a.kind === "blur" || a.kind === "spotlight") {
    return annotationRect(a);
  }
  if (a.kind === "step") {
    const r = 22;
    return { x: a.x1 - r, y: a.y1 - r, w: r * 2, h: r * 2 };
  }
  const fs = a.fontSize ?? 24;
  const { boxW, boxH } = wrapCalloutLines(a.text || "Note", fs, a.maxWidth);
  return { x: a.x1, y: a.y1, w: boxW, h: boxH };
}

export function annotationHandles(a: Annotation): Array<{ handle: DragHandle; pt: Point }> {
  if (a.kind === "arrow") {
    return [
      { handle: "arrowStart", pt: { x: a.x1, y: a.y1 } },
      { handle: "arrowEnd", pt: { x: a.x2, y: a.y2 } },
    ];
  }
  if (a.kind === "rectangle" || a.kind === "blur" || a.kind === "spotlight") {
    const r = annotationRect(a);
    return [
      { handle: "tl", pt: { x: r.x, y: r.y } },
      { handle: "tr", pt: { x: r.x + r.w, y: r.y } },
      { handle: "bl", pt: { x: r.x, y: r.y + r.h } },
      { handle: "br", pt: { x: r.x + r.w, y: r.y + r.h } },
    ];
  }
  if (a.kind === "text") {
    const b = annotationBounds(a);
    return [{ handle: "textWidth", pt: { x: b.x + b.w, y: b.y + b.h / 2 } }];
  }
  return [];
}

export function hitTestHandle(a: Annotation, p: Point, tol: number): DragHandle | null {
  for (const { handle, pt } of annotationHandles(a)) {
    if (Math.hypot(p.x - pt.x, p.y - pt.y) <= tol) {
      return handle;
    }
  }
  return null;
}

function distToSegment(p: Point, a: Point, b: Point): number {
  const dx = b.x - a.x;
  const dy = b.y - a.y;
  const lenSq = dx * dx + dy * dy;
  if (lenSq < 0.001) return Math.hypot(p.x - a.x, p.y - a.y);
  const t = Math.max(0, Math.min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / lenSq));
  return Math.hypot(p.x - (a.x + t * dx), p.y - (a.y + t * dy));
}

export function hitTestBody(a: Annotation, p: Point, tol: number): boolean {
  if (a.kind === "arrow") {
    return distToSegment(p, { x: a.x1, y: a.y1 }, { x: a.x2, y: a.y2 }) <= Math.max(tol, a.strokeWidth * 2.5);
  }
  if (a.kind === "step") {
    return Math.hypot(p.x - a.x1, p.y - a.y1) <= 26;
  }
  const b = annotationBounds(a);
  const pad = a.kind === "rectangle" ? tol : 6;
  return p.x >= b.x - pad && p.x <= b.x + b.w + pad && p.y >= b.y - pad && p.y <= b.y + b.h + pad;
}

export function translateAnnotation(a: Annotation, dx: number, dy: number): Annotation {
  return {
    ...a,
    x1: a.x1 + dx,
    y1: a.y1 + dy,
    x2: a.x2 + dx,
    y2: a.y2 + dy,
  };
}

export function updateAnnotationHandle(a: Annotation, handle: DragHandle, p: Point): Annotation {
  if (a.kind === "arrow") {
    return handle === "arrowStart" ? { ...a, x1: p.x, y1: p.y } : { ...a, x2: p.x, y2: p.y };
  }
  if (a.kind === "text" && handle === "textWidth") {
    return { ...a, maxWidth: Math.max(100, p.x - a.x1 - 28) };
  }
  const r = annotationRect(a);
  const x2 = r.x + r.w;
  const y2 = r.y + r.h;
  if (handle === "tl") return { ...a, x1: p.x, y1: p.y, x2, y2 };
  if (handle === "tr") return { ...a, x1: r.x, y1: p.y, x2: p.x, y2 };
  if (handle === "bl") return { ...a, x1: p.x, y1: r.y, x2, y2: p.y };
  if (handle === "br") return { ...a, x1: r.x, y1: r.y, x2: p.x, y2: p.y };
  return a;
}
