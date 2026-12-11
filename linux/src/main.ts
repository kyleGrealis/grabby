import { invoke } from "@tauri-apps/api/core";
import { listen } from "@tauri-apps/api/event";
import { getCurrentWindow } from "@tauri-apps/api/window";
import {
  Annotation,
  COLOR_PRESETS,
  ColorSwatch,
  DragHandle,
  EditorSnapshot,
  FRAME_GRADIENTS,
  FramePreset,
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
  resolveFrameGradient,
  translateAnnotation,
  updateAnnotationHandle,
} from "./models.ts";
import { renderAnnotatedCanvas } from "./renderer.ts";

interface InitialPayload {
  data_url: string | null;
  path: string | null;
  auto_record: boolean;
  recorded_path: string | null;
}

interface RecentCapture {
  path: string;
  name: string;
  ext: string;
  data_url: string | null;
}

interface AudioSource {
  name: string;
  label: string;
}

interface GrabbyPrefs {
  include_cursor: boolean;
  record_audio: boolean;
  audio_source: string | null;
  theme: "dark" | "light";
  recording_format: "mp4" | "gif";
  dismissed_recents: string[];
}

const canvas = document.getElementById("editor-canvas") as HTMLCanvasElement;
const ctx = canvas.getContext("2d")!;
const toolGroup = document.getElementById("tool-group")!;
const swatchGroup = document.getElementById("swatch-group")!;
const strokeSelect = document.getElementById("stroke-select") as HTMLSelectElement;
const blurSelect = document.getElementById("blur-select") as HTMLSelectElement;
const frameBtn = document.getElementById("btn-frame") as HTMLButtonElement;
const bgSwatches = document.getElementById("bg-swatches")!;
const bgCustomColor = document.getElementById("bg-custom-color") as HTMLInputElement;
const scaleSelect = document.getElementById("scale-select") as HTMLSelectElement;
const resetCropBtn = document.getElementById("btn-reset-crop") as HTMLButtonElement;
const undoBtn = document.getElementById("btn-undo") as HTMLButtonElement;
const redoBtn = document.getElementById("btn-redo") as HTMLButtonElement;
const trayBtn = document.getElementById("btn-tray") as HTMLButtonElement;
const cursorBtn = document.getElementById("btn-cursor") as HTMLButtonElement;
const themeBtn = document.getElementById("btn-theme") as HTMLButtonElement;
const recordBtn = document.getElementById("btn-record") as HTMLButtonElement;
const appMenuBtn = document.getElementById("btn-app-menu") as HTMLButtonElement;
const appMenuEl = document.getElementById("app-menu") as HTMLElement;
const menuMicList = document.getElementById("menu-mic-list") as HTMLElement;
const menuToggleCursor = document.getElementById("menu-toggle-cursor") as HTMLButtonElement;
const menuToggleAudio = document.getElementById("menu-toggle-audio") as HTMLButtonElement;
const menuToggleTheme = document.getElementById("menu-toggle-theme") as HTMLButtonElement;
const recBar = document.getElementById("recording-bar")!;
const recTimerEl = document.getElementById("rec-timer")!;
const recFmtMp4Btn = document.getElementById("rec-fmt-mp4") as HTMLButtonElement;
const recFmtGifBtn = document.getElementById("rec-fmt-gif") as HTMLButtonElement;
const recStateLabel = document.getElementById("rec-state-label")!;
const recStopBtn = document.getElementById("btn-rec-stop") as HTMLButtonElement;
const recDiscardBtn = document.getElementById("btn-rec-discard") as HTMLButtonElement;
const savedRecBar = document.getElementById("saved-recording-bar")!;
const savedRecLabel = document.getElementById("saved-rec-label")!;
const savedOpenBtn = document.getElementById("btn-saved-open") as HTMLButtonElement;
const savedGifBtn = document.getElementById("btn-saved-gif") as HTMLButtonElement;
const savedDismissBtn = document.getElementById("btn-saved-dismiss") as HTMLButtonElement;
const trayEl = document.getElementById("recent-tray")!;
const statusLeft = document.getElementById("status-left")!;
const textDialog = document.getElementById("text-dialog") as HTMLDialogElement;
const textDialogTitle = document.getElementById("text-dialog-title")!;
const textDialogInput = document.getElementById("text-dialog-input") as HTMLInputElement;

let sourceImage: HTMLImageElement | null = null;
let lastSavedPath: string | null = null;
let selectedTool: ToolName = "arrow";
let selectedColor: ColorSwatch = COLOR_PRESETS[0];
let strokeWidth = 7.5;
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
let prefs: GrabbyPrefs = {
  include_cursor: true,
  record_audio: true,
  audio_source: null,
  theme: "dark",
  recording_format: "mp4",
  dismissed_recents: [],
};
let isRecording = false;
let recSeconds = 0;
let recTimerHandle: number | null = null;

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
  bgSwatches.classList.toggle("hidden", !frame.enabled);
  for (const el of bgSwatches.querySelectorAll<HTMLElement>(".frame-swatch")) {
    el.classList.toggle("active", el.dataset.bg === frame.background);
  }
  if (frame.customColor) {
    bgCustomColor.value = frame.customColor;
  }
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
  cursorBtn.classList.toggle("active", prefs.include_cursor);
  recordBtn.classList.toggle("recording", isRecording);
  recFmtMp4Btn.classList.toggle("active", prefs.recording_format === "mp4");
  recFmtGifBtn.classList.toggle("active", prefs.recording_format === "gif");
  updateStatus();
}

function applyTheme(theme: "dark" | "light"): void {
  document.documentElement.dataset.theme = theme;
  themeBtn.dataset.tip = theme === "dark" ? "Switch to Light Mode" : "Switch to Dark Mode";
  draw();
}

function formatTimer(secs: number): string {
  const m = Math.floor(secs / 60);
  const s = secs % 60;
  return `${String(m).padStart(2, "0")}:${String(s).padStart(2, "0")}`;
}

async function beginRecording(): Promise<void> {
  if (isRecording) return;
  try {
    const started = await invoke<boolean>("start_recording");
    if (!started) return;
    isRecording = true;
    recSeconds = 0;
    recTimerEl.textContent = "00:00";
    recStateLabel.textContent = "Recording region...";
    recStopBtn.disabled = false;
    recDiscardBtn.disabled = false;
    recBar.classList.remove("hidden");
    syncToolbar();
    recTimerHandle = window.setInterval(() => {
      recSeconds += 1;
      recTimerEl.textContent = formatTimer(recSeconds);
    }, 1000);
  } catch (err) {
    updateStatus(`Record failed: ${String(err)}`);
  }
}

async function finishRecording(discard: boolean): Promise<void> {
  if (!isRecording) return;
  if (recTimerHandle !== null) {
    window.clearInterval(recTimerHandle);
    recTimerHandle = null;
  }
  recStopBtn.disabled = true;
  recDiscardBtn.disabled = true;
  if (!discard && prefs.recording_format === "gif") {
    recStateLabel.textContent = "Exporting GIF...";
  }
  try {
    const saved = await invoke<string | null>("stop_recording", {
      format: prefs.recording_format,
      discard,
    });
    isRecording = false;
    recBar.classList.add("hidden");
    syncToolbar();
    if (saved) {
      const name = saved.split("/").pop() ?? saved;
      updateStatus(`Saved ${name} (copied)`, true);
      await reloadRecentTray();
    } else if (discard) {
      updateStatus("Recording discarded");
    }
  } catch (err) {
    isRecording = false;
    recBar.classList.add("hidden");
    syncToolbar();
    updateStatus(`Stop recording failed: ${String(err)}`);
  }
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
  ctx.fillStyle = prefs.theme === "light" ? "#e7e9ef" : "#121418";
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
    const [c1, c2] = resolveFrameGradient(frame);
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

  const controls = document.createElement("div");
  controls.className = "tray-controls";

  const title = document.createElement("span");
  title.className = "tray-title";
  title.textContent = "Recents";
  controls.appendChild(title);

  if (recents.length > 0) {
    const clearBtn = document.createElement("button");
    clearBtn.type = "button";
    clearBtn.className = "tray-mini-btn";
    clearBtn.textContent = "Clear";
    clearBtn.title = "Hide all items from recents tray (files stay in ~/Pictures/Grabby)";
    clearBtn.addEventListener("click", async () => {
      const paths = recents.map((r) => r.path);
      await invoke("dismiss_recents", { paths });
      prefs = await invoke<GrabbyPrefs>("get_prefs");
      await reloadRecentTray();
    });
    controls.appendChild(clearBtn);
  }

  if (prefs.dismissed_recents.length > 0) {
    const restoreBtn = document.createElement("button");
    restoreBtn.type = "button";
    restoreBtn.className = "tray-mini-btn";
    restoreBtn.textContent = "Restore";
    restoreBtn.title = "Restore hidden recents";
    restoreBtn.addEventListener("click", async () => {
      await invoke("restore_recents");
      prefs = await invoke<GrabbyPrefs>("get_prefs");
      await reloadRecentTray();
    });
    controls.appendChild(restoreBtn);
  }

  const scroll = document.createElement("div");
  scroll.className = "tray-scroll";

  for (const item of recents) {
    const wrap = document.createElement("div");
    wrap.className = "thumb-wrap";

    const btn = document.createElement("button");
    btn.type = "button";
    btn.className = "thumb-btn";
    if (lastSavedPath === item.path) btn.classList.add("active");
    btn.title = item.name;

    const media = document.createElement("div");
    media.className = "thumb-media";

    if (item.data_url) {
      const img = document.createElement("img");
      img.src = item.data_url;
      img.alt = item.name;
      media.appendChild(img);
    } else {
      const icon = document.createElement("span");
      icon.className = "thumb-video-icon";
      icon.textContent = "▶";
      media.appendChild(icon);
    }

    if (item.ext !== "png") {
      const badge = document.createElement("span");
      badge.className = "thumb-badge";
      badge.textContent = item.ext.toUpperCase();
      media.appendChild(badge);
    }

    const lbl = document.createElement("span");
    lbl.textContent = item.name.replace(/^Grabby_/, "").replace(/\.(png|mp4|gif)$/i, "");

    btn.append(media, lbl);
    btn.addEventListener("click", async () => {
      if (item.ext !== "png") {
        await invoke("open_path_external", { path: item.path });
        return;
      }
      if (lastSavedPath === item.path) return;
      const url = await invoke<string>("load_image_file", { path: item.path });
      await loadFromDataUrl(url, item.path);
    });

    const dismissBtn = document.createElement("button");
    dismissBtn.type = "button";
    dismissBtn.className = "thumb-dismiss";
    dismissBtn.textContent = "×";
    dismissBtn.title = "Hide from recents (keeps file on disk)";
    dismissBtn.addEventListener("click", async (ev) => {
      ev.stopPropagation();
      await invoke("dismiss_recents", { paths: [item.path] });
      prefs = await invoke<GrabbyPrefs>("get_prefs");
      await reloadRecentTray();
    });

    wrap.append(btn, dismissBtn);
    scroll.appendChild(wrap);
  }

  trayEl.append(controls, scroll);
  const hasContent = recents.length > 0 || prefs.dismissed_recents.length > 0;
  trayEl.classList.toggle("hidden", !trayVisible || !hasContent);
}

// Toolbar event listeners
document.getElementById("btn-new")!.addEventListener("click", async () => {
  const captured = await invoke<string | null>("capture_region", { fullscreen: false });
  if (captured) await loadFromDataUrl(captured, null);
});
recordBtn.addEventListener("click", () => {
  if (isRecording) {
    void finishRecording(false);
  } else {
    void beginRecording();
  }
});
recFmtMp4Btn.addEventListener("click", async () => {
  prefs.recording_format = "mp4";
  await invoke("set_recording_format", { format: "mp4" });
  syncToolbar();
});
recFmtGifBtn.addEventListener("click", async () => {
  prefs.recording_format = "gif";
  await invoke("set_recording_format", { format: "gif" });
  syncToolbar();
});
recStopBtn.addEventListener("click", () => void finishRecording(false));
recDiscardBtn.addEventListener("click", () => void finishRecording(true));
cursorBtn.addEventListener("click", async () => {
  prefs.include_cursor = !prefs.include_cursor;
  await invoke("set_include_cursor", { enabled: prefs.include_cursor });
  syncToolbar();
  updateStatus(prefs.include_cursor ? "Cursor included in captures" : "Cursor hidden in captures");
});
themeBtn.addEventListener("click", async () => {
  prefs.theme = prefs.theme === "dark" ? "light" : "dark";
  await invoke("set_theme", { theme: prefs.theme });
  applyTheme(prefs.theme);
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
for (const btn of bgSwatches.querySelectorAll<HTMLButtonElement>("button.frame-swatch")) {
  const preset = btn.dataset.bg as FramePreset;
  const [c1, c2] = FRAME_GRADIENTS[preset];
  btn.style.background = `linear-gradient(135deg, ${c1}, ${c2})`;
  btn.addEventListener("click", () => {
    pushUndo();
    frame = { ...frame, background: preset };
    syncToolbar();
    draw();
  });
}
bgCustomColor.addEventListener("input", () => {
  frame = { ...frame, background: "custom", customColor: bgCustomColor.value };
  syncToolbar();
  draw();
});
bgCustomColor.addEventListener("change", () => {
  pushUndo();
  frame = { ...frame, background: "custom", customColor: bgCustomColor.value };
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

let lastRecordedPath: string | null = null;

function showSavedRecordingBar(mp4Path: string): void {
  lastRecordedPath = mp4Path;
  const name = mp4Path.split("/").pop() ?? mp4Path;
  savedRecLabel.textContent = `Saved ${name} (copied to clipboard)`;
  savedGifBtn.disabled = false;
  savedGifBtn.textContent = "Export GIF";
  savedRecBar.classList.remove("hidden");
  updateStatus(`Saved ${name} (copied)`, true);
}

savedOpenBtn.addEventListener("click", async () => {
  if (!lastRecordedPath) return;
  try {
    await invoke("open_path_external", { path: lastRecordedPath });
  } catch (err) {
    updateStatus(`Open failed: ${String(err)}`);
  }
});

savedGifBtn.addEventListener("click", async () => {
  if (!lastRecordedPath) return;
  savedGifBtn.disabled = true;
  savedGifBtn.textContent = "Exporting GIF...";
  try {
    const gifPath = await invoke<string>("export_gif_from_mp4", { mp4Path: lastRecordedPath });
    const name = gifPath.split("/").pop() ?? gifPath;
    savedRecLabel.textContent = `Exported ${name} (copied to clipboard)`;
    savedGifBtn.textContent = "GIF Exported";
    updateStatus(`Exported ${name} (copied)`, true);
    await reloadRecentTray();
  } catch (err) {
    savedGifBtn.disabled = false;
    savedGifBtn.textContent = "Export GIF";
    updateStatus(`GIF export failed: ${String(err)}`);
  }
});

savedDismissBtn.addEventListener("click", () => {
  savedRecBar.classList.add("hidden");
});

void listen<InitialPayload>("load-external-payload", async (event) => {
  const payload = event.payload;
  if (payload.data_url) {
    await loadFromDataUrl(payload.data_url, payload.path);
  } else {
    await reloadRecentTray();
  }
  if (payload.recorded_path) {
    showSavedRecordingBar(payload.recorded_path);
  } else {
    savedRecBar.classList.add("hidden");
  }
});

function syncMenuState(): void {
  menuToggleCursor.setAttribute("aria-checked", String(prefs.include_cursor));
  menuToggleAudio.setAttribute("aria-checked", String(prefs.record_audio));
  menuToggleTheme.textContent = `Appearance: ${prefs.theme === "dark" ? "Dark" : "Light"}`;
}

async function populateMicMenu(): Promise<void> {
  const sources = await invoke<AudioSource[]>("list_audio_sources").catch(() => []);
  menuMicList.innerHTML = "";
  const activeSource =
    prefs.audio_source && sources.some((s) => s.name === prefs.audio_source)
      ? prefs.audio_source
      : null;

  const entries: Array<{ value: string | null; label: string }> = [
    { value: null, label: "System Default" },
    ...sources.map((s) => ({ value: s.name, label: s.label })),
  ];

  for (const entry of entries) {
    const btn = document.createElement("button");
    btn.type = "button";
    btn.className = "menu-item menu-check";
    btn.setAttribute("role", "menuitemradio");
    const isChecked = activeSource === entry.value;
    btn.setAttribute("aria-checked", String(isChecked));
    btn.innerHTML = `<span class="menu-tick">✓</span>`;
    btn.append(document.createTextNode(entry.label));
    btn.addEventListener("click", async () => {
      prefs.record_audio = true;
      prefs.audio_source = entry.value;
      await invoke("set_record_audio", { enabled: true });
      await invoke("set_audio_source", { source: entry.value });
      syncMenuState();
      await populateMicMenu();
    });
    menuMicList.appendChild(btn);
  }
}

function positionAppMenu(): void {
  const rect = appMenuBtn.getBoundingClientRect();
  const menuW = Math.max(240, appMenuEl.offsetWidth || 240);
  const left = Math.max(8, Math.min(rect.right - menuW, window.innerWidth - menuW - 8));
  appMenuEl.style.left = `${left}px`;
  appMenuEl.style.top = `${rect.bottom + 6}px`;
}

function closeAppMenu(): void {
  if (appMenuEl.matches(":popover-open")) {
    appMenuEl.hidePopover();
  }
}

appMenuBtn.addEventListener("click", async () => {
  if (appMenuEl.matches(":popover-open")) {
    appMenuEl.hidePopover();
    return;
  }
  syncMenuState();
  await populateMicMenu();
  appMenuEl.showPopover();
  positionAppMenu();
});

appMenuEl.addEventListener("toggle", () => {
  const open = appMenuEl.matches(":popover-open");
  appMenuBtn.setAttribute("aria-expanded", String(open));
  appMenuBtn.classList.toggle("active", open);
});

document.getElementById("menu-capture-area")!.addEventListener("click", async () => {
  closeAppMenu();
  const dataUrl = await invoke<string | null>("capture_region", { fullscreen: false });
  if (dataUrl) await loadFromDataUrl(dataUrl, null);
});

document.getElementById("menu-capture-full")!.addEventListener("click", async () => {
  closeAppMenu();
  const dataUrl = await invoke<string | null>("capture_region", { fullscreen: true });
  if (dataUrl) await loadFromDataUrl(dataUrl, null);
});

document.getElementById("menu-capture-delay")!.addEventListener("click", async () => {
  closeAppMenu();
  const dataUrl = await invoke<string | null>("capture_delayed", { seconds: 3 });
  if (dataUrl) await loadFromDataUrl(dataUrl, null);
});

document.getElementById("menu-record-area")!.addEventListener("click", () => {
  closeAppMenu();
  void beginRecording();
});

document.getElementById("menu-open-folder")!.addEventListener("click", async () => {
  closeAppMenu();
  await invoke("open_captures_folder");
});

document.getElementById("menu-choose-folder")!.addEventListener("click", async () => {
  closeAppMenu();
  const chosen = await invoke<string | null>("choose_save_folder").catch(() => null);
  if (chosen) {
    updateStatus(`Save folder: ${chosen}`, true);
    await reloadRecentTray();
  }
});

menuToggleCursor.addEventListener("click", async () => {
  prefs.include_cursor = !prefs.include_cursor;
  await invoke("set_include_cursor", { enabled: prefs.include_cursor });
  syncToolbar();
  syncMenuState();
});

menuToggleAudio.addEventListener("click", async () => {
  prefs.record_audio = !prefs.record_audio;
  await invoke("set_record_audio", { enabled: prefs.record_audio });
  syncMenuState();
});

menuToggleTheme.addEventListener("click", async () => {
  prefs.theme = prefs.theme === "dark" ? "light" : "dark";
  await invoke("set_theme", { theme: prefs.theme });
  applyTheme(prefs.theme);
  syncMenuState();
});

// Boot
buildToolbarControls();
prefs = await invoke<GrabbyPrefs>("get_prefs");
syncMenuState();
applyTheme(prefs.theme);
syncToolbar();
const initial = await invoke<InitialPayload | null>("get_initial_image");
if (initial?.data_url) {
  await loadFromDataUrl(initial.data_url, initial.path);
} else {
  await reloadRecentTray();
}
if (initial?.recorded_path) {
  showSavedRecordingBar(initial.recorded_path);
}
if (initial?.auto_record) {
  void beginRecording();
}
