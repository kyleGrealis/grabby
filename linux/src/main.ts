import { invoke } from "@tauri-apps/api/core";
import { getCurrentWindow } from "@tauri-apps/api/window";
import {
  Annotation,
  COLOR_PRESETS,
  ColorSwatch,
  DragHandle,
  EditorSnapshot,
  FRAME_GRADIENTS,
  FrameBackdrop,
  FrameStyle,
  Point,
  Rect,
  TOOL_DEFS,
  ToolName,
  annotationBounds,
  annotationHandles,
  hitTestBody,
  hitTestHandle,
  normalizeRect,
  translateAnnotation,
  updateAnnotationHandle,
} from "./models.ts";
import { renderAnnotatedCanvas } from "./renderer.ts";

interface InitialPayload {
  data_url: string;
  path: string | null;
}

interface RecentCapture {
  path: string;
  name: string;
  data_url: string;
}

const canvas = document.getElementById("editor-canvas") as HTMLCanvasElement;
const ctx = canvas.getContext("2d")!;
const toolGroup = document.getElementById("tool-group")!;
const swatchGroup = document.getElementById("swatch-group")!;
const strokeSelect = document.getElementById("stroke-select") as HTMLSelectElement;
const blurSelect = document.getElementById("blur-select") as HTMLSelectElement;
const frameBtn = document.getElementById("btn-frame") as HTMLButtonElement;
const bgSelect = document.getElementById("bg-select") as HTMLSelectElement;
const scaleSelect = document.getElementById("scale-select") as HTMLSelectElement;
const resetCropBtn = document.getElementById("btn-reset-crop") as HTMLButtonElement;
const undoBtn = document.getElementById("btn-undo") as HTMLButtonElement;
const redoBtn = document.getElementById("btn-redo") as HTMLButtonElement;
const trayBtn = document.getElementById("btn-tray") as HTMLButtonElement;
const trayEl = document.getElementById("recent-tray")!;
const statusLeft = document.getElementById("status-left")!;
const textDialog = document.getElementById("text-dialog") as HTMLDialogElement;
const textDialogTitle = document.getElementById("text-dialog-title")!;
const textDialogInput = document.getElementById("text-dialog-input") as HTMLInputElement;

let sourceImage: HTMLImageElement | null = null;
let lastSavedPath: string | null = null;
let selectedTool: ToolName = "arrow";
let selectedColor: ColorSwatch = COLOR_PRESETS[0];
let strokeWidth = 4.5;
let blurStrength = 24;
let annotations: Annotation[] = [];
let selectedId: string | null = null;
let cropRect: Rect | null = null;
let outputScale = 1.0;
let frame: FrameStyle = {
  enabled: false,
  padding: 36,
  cornerRadius: 14,
  shadowRadius: 22,
  background: "slate",
};
let trayVisible = true;
let statusMessage = "Saves to ~/Pictures/Grabby/";

const undoStack: EditorSnapshot[] = [];
const redoStack: EditorSnapshot[] = [];

// Pointer drag state
let fitted: Rect = { x: 0, y: 0, w: 1, h: 1 };
let dragStart: Point | null = null;
let dragCurr: Point | null = null;
let movingOrig: Annotation | null = null;
let activeHandle: DragHandle | null = null;
let activeHandleId: string | null = null;
let pendingTextOrigin: Point | null = null;
let editingTextId: string | null = null;

function snapshot(): EditorSnapshot {
  return {
    annotations: structuredClone(annotations),
    cropRect: cropRect ? { ...cropRect } : null,
    outputScale,
    frame: { ...frame },
  };
}

function pushUndo(): void {
  undoStack.push(snapshot());
  if (undoStack.length > 60) undoStack.shift();
  redoStack.length = 0;
  syncToolbar();
}

function undo(): void {
  const prev = undoStack.pop();
  if (!prev) return;
  redoStack.push(snapshot());
  applySnapshot(prev);
}

function redo(): void {
  const next = redoStack.pop();
  if (!next) return;
  undoStack.push(snapshot());
  applySnapshot(next);
}

function applySnapshot(s: EditorSnapshot): void {
  annotations = s.annotations;
  cropRect = s.cropRect;
  outputScale = s.outputScale;
  frame = s.frame;
  if (selectedId && !annotations.some((a) => a.id === selectedId)) {
    selectedId = null;
  }
  syncToolbar();
  draw();
}

function nextStepNumber(): number {
  const nums = annotations.filter((a) => a.kind === "step").map((a) => a.number ?? 0);
  return (nums.length > 0 ? Math.max(...nums) : 0) + 1;
}

function syncToolbar(): void {
  for (const btn of toolGroup.querySelectorAll<HTMLButtonElement>("button")) {
    btn.classList.toggle("active", btn.dataset.tool === selectedTool);
  }
  for (const btn of swatchGroup.querySelectorAll<HTMLButtonElement>("button")) {
    btn.classList.toggle("active", btn.dataset.color === selectedColor.id);
  }
  frameBtn.classList.toggle("active", frame.enabled);
  bgSelect.classList.toggle("hidden", !frame.enabled);
  bgSelect.value = frame.background;
  const selObj = annotations.find((a) => a.id === selectedId);
  const showBlur = selectedTool === "blur" || selObj?.kind === "blur";
  blurSelect.classList.toggle("hidden", !showBlur);
  strokeSelect.classList.toggle("hidden", showBlur);
  blurSelect.value = String(blurStrength);
  scaleSelect.value = String(outputScale);
  resetCropBtn.classList.toggle("hidden", cropRect === null);
  undoBtn.disabled = undoStack.length === 0;
  redoBtn.disabled = redoStack.length === 0;
  trayBtn.classList.toggle("active", trayVisible);
  updateStatus();
}

function updateStatus(msg?: string, ok = false): void {
  if (msg !== undefined) statusMessage = msg;
  const cw = cropRect ? cropRect.w : sourceImage?.naturalWidth ?? 0;
  const ch = cropRect ? cropRect.h : sourceImage?.naturalHeight ?? 0;
  const w = Math.round(cw * outputScale);
  const h = Math.round(ch * outputScale);
  statusLeft.textContent = `${w} × ${h} px  ·  ${statusMessage}`;
  statusLeft.classList.toggle("status-ok", ok);
}

function buildToolbarControls(): void {
  for (const t of TOOL_DEFS) {
    const b = document.createElement("button");
    b.className = "btn icon-btn";
    b.dataset.tool = t.id;
    b.dataset.tip = `${t.label} (${t.key})`;
    b.innerHTML = t.svg;
    b.setAttribute("aria-label", t.label);
    b.addEventListener("click", () => {
      selectedTool = t.id;
      syncToolbar();
    });
    toolGroup.appendChild(b);
  }

  for (const sw of COLOR_PRESETS) {
    const b = document.createElement("button");
    b.className = "swatch";
    b.dataset.color = sw.id;
    b.dataset.tip = sw.name;
    b.style.background = sw.hex;
    b.setAttribute("aria-label", sw.name);
    b.addEventListener("click", () => {
      selectedColor = sw;
      syncToolbar();
    });
    swatchGroup.appendChild(b);
  }
}

function draftAnnotation(): Annotation | null {
  if (!dragStart || !dragCurr) return null;
  if (selectedTool === "arrow" || selectedTool === "rectangle" || selectedTool === "blur" || selectedTool === "spotlight") {
    return {
      id: "draft",
      kind: selectedTool,
      color: selectedColor,
      strokeWidth,
      x1: dragStart.x,
      y1: dragStart.y,
      x2: dragCurr.x,
      y2: dragCurr.y,
      pixelScale: blurStrength,
    };
  }
  return null;
}

function draw(): void {
  const dpr = window.devicePixelRatio || 1;
  const cssW = canvas.clientWidth;
  const cssH = canvas.clientHeight;
  if (canvas.width !== Math.round(cssW * dpr) || canvas.height !== Math.round(cssH * dpr)) {
    canvas.width = Math.round(cssW * dpr);
    canvas.height = Math.round(cssH * dpr);
  }
  ctx.setTransform(dpr, 0, 0, dpr, 0, 0);
  ctx.fillStyle = "#121418";
  ctx.fillRect(0, 0, cssW, cssH);

  if (!sourceImage) return;

  const pad = frame.enabled ? 48 : 24;
  const availW = Math.max(1, cssW - pad * 2);
  const availH = Math.max(1, cssH - pad * 2);
  const scale = Math.min(availW / sourceImage.naturalWidth, availH / sourceImage.naturalHeight, 1);
  const fw = sourceImage.naturalWidth * scale;
  const fh = sourceImage.naturalHeight * scale;
  fitted = { x: (cssW - fw) / 2, y: (cssH - fh) / 2, w: fw, h: fh };

  const previewList = [...annotations];
  const draft = draftAnnotation();
  if (draft) previewList.push(draft);

  const rendered = renderAnnotatedCanvas(sourceImage, previewList, null, frame, 1, false);

  if (frame.enabled) {
    const fpad = Math.max(18, Math.round(frame.padding * scale));
    const [c1, c2] = FRAME_GRADIENTS[frame.background];
    const grad = ctx.createLinearGradient(
      fitted.x - fpad,
      fitted.y - fpad,
      fitted.x + fitted.w + fpad,
      fitted.y + fitted.h + fpad
    );
    grad.addColorStop(0, c1);
    grad.addColorStop(1, c2);
    ctx.save();
    ctx.fillStyle = grad;
    ctx.beginPath();
    ctx.roundRect(fitted.x - fpad, fitted.y - fpad, fitted.w + fpad * 2, fitted.h + fpad * 2, 10);
    ctx.fill();
    ctx.restore();

    const rad = Math.max(6, frame.cornerRadius * scale);
    ctx.save();
    ctx.shadowColor = "rgba(0, 0, 0, 0.5)";
    ctx.shadowBlur = 22;
    ctx.shadowOffsetY = 8;
    ctx.fillStyle = "#000";
    ctx.beginPath();
    ctx.roundRect(fitted.x, fitted.y, fitted.w, fitted.h, rad);
    ctx.fill();
    ctx.restore();

    ctx.save();
    ctx.beginPath();
    ctx.roundRect(fitted.x, fitted.y, fitted.w, fitted.h, rad);
    ctx.clip();
    ctx.drawImage(rendered, fitted.x, fitted.y, fitted.w, fitted.h);
    ctx.restore();
  } else {
    ctx.save();
    ctx.shadowColor = "rgba(0, 0, 0, 0.45)";
    ctx.shadowBlur = 16;
    ctx.shadowOffsetY = 4;
    ctx.drawImage(rendered, fitted.x, fitted.y, fitted.w, fitted.h);
    ctx.restore();
  }

  const sx = fitted.w / sourceImage.naturalWidth;
  const sy = fitted.h / sourceImage.naturalHeight;

  // Selection highlight + draggable handles
  const sel = annotations.find((a) => a.id === selectedId);
  if (sel) {
    if (sel.kind !== "arrow") {
      const b = annotationBounds(sel);
      ctx.save();
      ctx.strokeStyle = "#0a84ff";
      ctx.lineWidth = 2;
      ctx.setLineDash([5, 4]);
      ctx.strokeRect(fitted.x + b.x * sx, fitted.y + b.y * sy, b.w * sx, b.h * sy);
      ctx.restore();
    }
    for (const { pt } of annotationHandles(sel)) {
      const ux = fitted.x + pt.x * sx;
      const uy = fitted.y + pt.y * sy;
      ctx.save();
      ctx.beginPath();
      ctx.arc(ux, uy, 6, 0, Math.PI * 2);
      ctx.fillStyle = "#fff";
      ctx.fill();
      ctx.lineWidth = 2.5;
      ctx.strokeStyle = "#0a84ff";
      ctx.stroke();
      ctx.restore();
    }
  }

  // Active crop overlay
  const activeCrop =
    selectedTool === "crop" && dragStart && dragCurr
      ? normalizeRect(dragStart.x, dragStart.y, dragCurr.x, dragCurr.y)
      : cropRect;
  if (activeCrop) {
    const ux = fitted.x + activeCrop.x * sx;
    const uy = fitted.y + activeCrop.y * sy;
    const uw = activeCrop.w * sx;
    const uh = activeCrop.h * sy;
    ctx.save();
    ctx.beginPath();
    ctx.rect(fitted.x, fitted.y, fitted.w, fitted.h);
    ctx.rect(ux, uy, uw, uh);
    ctx.fillStyle = "rgba(0, 0, 0, 0.45)";
    ctx.fill("evenodd");
    ctx.strokeStyle = "#fff";
    ctx.lineWidth = 2;
    ctx.strokeRect(ux, uy, uw, uh);
    ctx.restore();
  }
}

function toImagePoint(ev: PointerEvent): Point {
  const rect = canvas.getBoundingClientRect();
  const x = ev.clientX - rect.left;
  const y = ev.clientY - rect.top;
  if (!sourceImage) return { x: 0, y: 0 };
  const clampedX = Math.min(Math.max(x, fitted.x), fitted.x + fitted.w);
  const clampedY = Math.min(Math.max(y, fitted.y), fitted.y + fitted.h);
  return {
    x: ((clampedX - fitted.x) / Math.max(1, fitted.w)) * sourceImage.naturalWidth,
    y: ((clampedY - fitted.y) / Math.max(1, fitted.h)) * sourceImage.naturalHeight,
  };
}

function imgTolerance(): number {
  if (!sourceImage) return 14;
  return 14 * Math.max(sourceImage.naturalWidth / Math.max(1, fitted.w), sourceImage.naturalHeight / Math.max(1, fitted.h));
}

function hitTestAll(p: Point, tol: number): Annotation | null {
  for (let i = annotations.length - 1; i >= 0; i--) {
    const a = annotations[i];
    if (hitTestHandle(a, p, tol) || hitTestBody(a, p, tol)) return a;
  }
  return null;
}

canvas.addEventListener("pointerdown", (ev) => {
  if (!sourceImage) return;
  canvas.setPointerCapture(ev.pointerId);
  const p = toImagePoint(ev);
  const tol = imgTolerance();

  // Handle-first & selected-body drag works from ANY drawing tool
  const sel = annotations.find((a) => a.id === selectedId);
  if (sel && selectedTool !== "crop") {
    const h = hitTestHandle(sel, p, tol);
    if (h) {
      pushUndo();
      activeHandle = h;
      activeHandleId = sel.id;
      dragStart = p;
      return;
    }
    if (hitTestBody(sel, p, tol)) {
      pushUndo();
      movingOrig = structuredClone(sel);
      dragStart = p;
      return;
    }
  }

  if (selectedTool === "select") {
    const hit = hitTestAll(p, tol);
    if (hit) {
      selectedId = hit.id;
      const h = hitTestHandle(hit, p, tol);
      pushUndo();
      if (h) {
        activeHandle = h;
        activeHandleId = hit.id;
      } else {
        movingOrig = structuredClone(hit);
      }
      dragStart = p;
    } else {
      selectedId = null;
    }
    draw();
    return;
  }

  dragStart = p;
  dragCurr = p;
});

canvas.addEventListener("pointermove", (ev) => {
  if (!sourceImage || !dragStart) return;
  const p = toImagePoint(ev);

  if (activeHandle && activeHandleId) {
    annotations = annotations.map((a) =>
      a.id === activeHandleId ? updateAnnotationHandle(a, activeHandle!, p) : a
    );
    draw();
    return;
  }

  if (movingOrig) {
    const dx = p.x - dragStart.x;
    const dy = p.y - dragStart.y;
    annotations = annotations.map((a) => (a.id === movingOrig!.id ? translateAnnotation(movingOrig!, dx, dy) : a));
    draw();
    return;
  }

  if (selectedTool === "arrow" || selectedTool === "rectangle" || selectedTool === "blur" || selectedTool === "spotlight" || selectedTool === "crop") {
    dragCurr = p;
    draw();
  }
});

canvas.addEventListener("pointerup", (ev) => {
  if (!sourceImage) return;
  if (activeHandle || movingOrig) {
    activeHandle = null;
    activeHandleId = null;
    movingOrig = null;
    dragStart = null;
    dragCurr = null;
    draw();
    return;
  }
  if (!dragStart) return;

  const end = toImagePoint(ev);
  const start = dragStart;
  const tol = imgTolerance();

  if (selectedTool === "step") {
    pushUndo();
    const item: Annotation = {
      id: crypto.randomUUID(),
      kind: "step",
      color: selectedColor,
      strokeWidth,
      x1: end.x,
      y1: end.y,
      x2: end.x,
      y2: end.y,
      number: nextStepNumber(),
    };
    annotations.push(item);
    selectedId = item.id;
  } else if (selectedTool === "text") {
    const hit = hitTestAll(end, tol);
    if (hit && hit.kind === "text") {
      editingTextId = hit.id;
      pendingTextOrigin = null;
      textDialogTitle.textContent = "Edit Text Callout";
      textDialogInput.value = hit.text ?? "";
    } else {
      editingTextId = null;
      pendingTextOrigin = end;
      textDialogTitle.textContent = "Add Text Callout";
      textDialogInput.value = "";
    }
    textDialog.showModal();
    textDialogInput.focus();
  } else if (selectedTool === "crop") {
    const r = normalizeRect(start.x, start.y, end.x, end.y);
    if (r.w >= 20 && r.h >= 20) {
      pushUndo();
      cropRect = r;
    }
  } else if (selectedTool === "arrow" || selectedTool === "rectangle" || selectedTool === "blur" || selectedTool === "spotlight") {
    const draft = draftAnnotation();
    if (Math.hypot(end.x - start.x, end.y - start.y) >= 6 && draft) {
      pushUndo();
      const created: Annotation = { ...draft, id: crypto.randomUUID() };
      annotations.push(created);
      selectedId = created.id;
    } else {
      const hit = hitTestAll(end, tol);
      selectedId = hit ? hit.id : null;
    }
  }

  dragStart = null;
  dragCurr = null;
  syncToolbar();
  draw();
});

document.getElementById("text-dialog-cancel")!.addEventListener("click", () => {
  textDialog.close();
});

textDialog.addEventListener("close", () => {
  if (textDialog.returnValue !== "confirm") return;
  const txt = textDialogInput.value.trim();
  if (!txt || !sourceImage) return;
  pushUndo();
  if (editingTextId) {
    annotations = annotations.map((a) => (a.id === editingTextId ? { ...a, text: txt } : a));
  } else if (pendingTextOrigin) {
    const item: Annotation = {
      id: crypto.randomUUID(),
      kind: "text",
      color: selectedColor,
      strokeWidth,
      x1: pendingTextOrigin.x,
      y1: pendingTextOrigin.y,
      x2: pendingTextOrigin.x,
      y2: pendingTextOrigin.y,
      text: txt,
      fontSize: Math.max(20, sourceImage.naturalWidth / 55),
    };
    annotations.push(item);
    selectedId = item.id;
  }
  editingTextId = null;
  pendingTextOrigin = null;
  syncToolbar();
  draw();
});

function exportFinalDataUrl(): string | null {
  if (!sourceImage) return null;
  const out = renderAnnotatedCanvas(sourceImage, annotations, cropRect, frame, outputScale, true);
  return out.toDataURL("image/png");
}

async function copyOnly(): Promise<void> {
  const dataUrl = exportFinalDataUrl();
  if (!dataUrl) return;
  await invoke("copy_png", { pngBase64: dataUrl });
  updateStatus("Copied to clipboard", true);
}

async function saveOnly(): Promise<void> {
  const dataUrl = exportFinalDataUrl();
  if (!dataUrl) return;
  const savedPath = await invoke<string>("save_png", { pngBase64: dataUrl, existingPath: lastSavedPath });
  lastSavedPath = savedPath;
  const name = savedPath.split("/").pop() ?? savedPath;
  await getCurrentWindow().setTitle(name);
  updateStatus(`Saved ${name}`, true);
  await reloadRecentTray();
}

async function saveAndCopy(closeAfter: boolean): Promise<void> {
  const dataUrl = exportFinalDataUrl();
  if (!dataUrl) return;
  await invoke("copy_png", { pngBase64: dataUrl });
  const savedPath = await invoke<string>("save_png", { pngBase64: dataUrl, existingPath: lastSavedPath });
  lastSavedPath = savedPath;
  const name = savedPath.split("/").pop() ?? savedPath;
  updateStatus(`Saved ${name} & copied`, true);
  await reloadRecentTray();
  if (closeAfter) {
    await getCurrentWindow().close();
  }
}

async function loadFromDataUrl(dataUrl: string, path: string | null): Promise<void> {
  const img = new Image();
  await new Promise<void>((resolve, reject) => {
    img.onload = () => resolve();
    img.onerror = () => reject(new Error("Failed to decode image"));
    img.src = dataUrl;
  });
  sourceImage = img;
  lastSavedPath = path;
  annotations = [];
  selectedId = null;
  cropRect = null;
  outputScale = 1.0;
  frame = { enabled: false, padding: 36, cornerRadius: 14, shadowRadius: 22, background: "slate" };
  undoStack.length = 0;
  redoStack.length = 0;
  const title = path ? path.split("/").pop() ?? "Grabby Editor" : "Grabby Editor";
  await getCurrentWindow().setTitle(title);
  syncToolbar();
  updateStatus("Saves to ~/Pictures/Grabby/");
  draw();
  await reloadRecentTray();
}

async function reloadRecentTray(): Promise<void> {
  const recents = await invoke<RecentCapture[]>("list_recent_captures", { limit: 24 });
  trayEl.replaceChildren();
  for (const item of recents) {
    const btn = document.createElement("button");
    btn.className = "thumb-btn";
    if (lastSavedPath === item.path) btn.classList.add("active");
    btn.title = item.name;

    const img = document.createElement("img");
    img.src = item.data_url;
    img.alt = item.name;
    const lbl = document.createElement("span");
    lbl.textContent = item.name.replace(/^Grabby_/, "").replace(/\.png$/i, "");

    btn.append(img, lbl);
    btn.addEventListener("click", async () => {
      if (lastSavedPath === item.path) return;
      const url = await invoke<string>("load_image_file", { path: item.path });
      await loadFromDataUrl(url, item.path);
    });
    trayEl.appendChild(btn);
  }
  trayEl.classList.toggle("hidden", !trayVisible || recents.length === 0);
}

// Toolbar event listeners
document.getElementById("btn-new")!.addEventListener("click", async () => {
  const captured = await invoke<string | null>("capture_region", { fullscreen: false });
  if (captured) await loadFromDataUrl(captured, null);
});
strokeSelect.addEventListener("change", () => {
  strokeWidth = Number(strokeSelect.value);
});
blurSelect.addEventListener("change", () => {
  blurStrength = Number(blurSelect.value);
  const selObj = annotations.find((a) => a.id === selectedId);
  if (selObj && selObj.kind === "blur") {
    pushUndo();
    annotations = annotations.map((a) => (a.id === selectedId ? { ...a, pixelScale: blurStrength } : a));
    draw();
  }
});
frameBtn.addEventListener("click", () => {
  pushUndo();
  frame = { ...frame, enabled: !frame.enabled };
  syncToolbar();
  draw();
});
bgSelect.addEventListener("change", () => {
  pushUndo();
  frame = { ...frame, background: bgSelect.value as FrameBackdrop };
  syncToolbar();
  draw();
});
scaleSelect.addEventListener("change", () => {
  pushUndo();
  outputScale = Number(scaleSelect.value);
  syncToolbar();
});
resetCropBtn.addEventListener("click", () => {
  pushUndo();
  cropRect = null;
  syncToolbar();
  draw();
});
undoBtn.addEventListener("click", undo);
redoBtn.addEventListener("click", redo);
trayBtn.addEventListener("click", () => {
  trayVisible = !trayVisible;
  syncToolbar();
  trayEl.classList.toggle("hidden", !trayVisible || trayEl.childElementCount === 0);
});
document.getElementById("btn-copy")!.addEventListener("click", () => void copyOnly());
document.getElementById("btn-save")!.addEventListener("click", () => void saveOnly());
document.getElementById("btn-save-copy")!.addEventListener("click", () => void saveAndCopy(true));

window.addEventListener("resize", draw);

window.addEventListener("keydown", (ev) => {
  if (textDialog.open) return;
  const k = ev.key.toLowerCase();
  if ((ev.ctrlKey || ev.metaKey) && !ev.shiftKey) {
    if (k === "z") { ev.preventDefault(); undo(); return; }
    if (k === "c") { ev.preventDefault(); void copyOnly(); return; }
    if (k === "s") { ev.preventDefault(); void saveOnly(); return; }
    if (k === "w") { ev.preventDefault(); void getCurrentWindow().close(); return; }
  } else if ((ev.ctrlKey || ev.metaKey) && ev.shiftKey && k === "z") {
    ev.preventDefault();
    redo();
    return;
  } else if (!ev.ctrlKey && !ev.metaKey && !ev.altKey) {
    if (ev.key === "Enter") { ev.preventDefault(); void saveAndCopy(true); return; }
    if ((ev.key === "Delete" || ev.key === "Backspace") && selectedId) {
      ev.preventDefault();
      pushUndo();
      annotations = annotations.filter((a) => a.id !== selectedId);
      selectedId = null;
      syncToolbar();
      draw();
      return;
    }
    if (ev.key === "Escape") {
      if (selectedId) {
        selectedId = null;
        draw();
      } else if (selectedTool !== "select") {
        selectedTool = "select";
        syncToolbar();
      }
      return;
    }
    const map: Record<string, ToolName> = {
      v: "select",
      a: "arrow",
      r: "rectangle",
      n: "step",
      t: "text",
      b: "blur",
      s: "spotlight",
      c: "crop",
    };
    if (k in map) {
      selectedTool = map[k];
      syncToolbar();
    }
  }
});

// Boot
buildToolbarControls();
syncToolbar();
const initial = await invoke<InitialPayload | null>("get_initial_image");
if (initial) {
  await loadFromDataUrl(initial.data_url, initial.path);
}
