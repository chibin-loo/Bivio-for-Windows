// Bivio's window: files and outline on the left, source in the middle, PDF on the right.
// Edits save 0.4 s after you stop typing; with Auto on, each save compiles.

import { invoke } from "@tauri-apps/api/core";
import { getCurrentWindow } from "@tauri-apps/api/window";
import { listen } from "@tauri-apps/api/event";
import { open as openDialog, save as saveDialog, message, ask } from "@tauri-apps/plugin-dialog";
import { SourceEditor } from "./editor";
import { PdfView } from "./pdf";
import { outline, INSERTS } from "./latex";
import { SymbolPanel } from "./symbols";
import { startAgent } from "./agent";
import { ChatPanel, DEFAULT_MODEL, MODELS, type ClaudePrefs } from "./chat";
import { Updates } from "./updates";
import { isPdf, PdfImport } from "./pdfimport";
import { type CatalogEntry, type InstallResult, type MissingPackage, PackagePanel } from "./packages";
import { binding, commandFor, display, onShortcutsChanged, resetShortcuts, setShortcut, SHORTCUTS, type Binding } from "./shortcuts";
import { applyAppearance, loadAppearance, openSettings, saveAppearance, normalize, availableFonts, SCHEMES, LINE_SPACINGS, FONT_SIZES, DEFAULTS, type Appearance, type SettingsPane } from "./settings";

type Engine = "builtin" | "pdflatex" | "lualatex" | "xelatex";
interface FileEntry { path: string; isDir: boolean; depth: number }
interface ProjectInfo { root: string; name: string; main: string | null; engine: Engine; files: FileEntry[] }
interface EngineInfo { id: Engine; title: string; available: boolean; place: string | null }
interface Issue { file: string; line: number; message: string; severity: "error" | "warning" }
interface Reason { title: string; hint: string; file: string; line: number; moreErrors: number }
interface Build {
  success: boolean; log: string; seconds: number; issues: Issue[]; cancelled: boolean;
  reason: Reason | null; summary: string; suggestion: string; generation: number; superseded: boolean; missing: MissingPackage[]; needsDownload: boolean; needsSandboxAccess: boolean; needsMiktexChoice: boolean;
}

const SAVE_DELAY = 400; // Sources/Tuning.swift: Editing.autosaveDelay
const WATCH_INTERVAL = 1500;
const TEXT_FILES = /\.(tex|ltx|sty|cls|bib|bst|dtx|ins|txt|md|cfg|def|clo|bbx|cbx|lbx|tikz|csv|dat|json|yaml|yml|lua|py|r|m)$/i;

const $ = <T extends HTMLElement = HTMLElement>(id: string) => document.getElementById(id) as T;
const prefs = {
  get auto() { return localStorage.getItem("auto") !== "false"; },
  set auto(v: boolean) { localStorage.setItem("auto", String(v)); },
  get last() { return localStorage.getItem("lastProject"); },
  set last(v: string | null) { if (v) localStorage.setItem("lastProject", v); else localStorage.removeItem("lastProject"); },
  get split() { return Number(localStorage.getItem("split")) || 0.5; },
  set split(v: number) { localStorage.setItem("split", String(v)); },
};

let project: ProjectInfo | null = null;
let current: string | null = null; // the file in the editor, relative
let stamp = 0;
/** The open file's text as last read or saved: a save checks the disk still has it. */
let loaded = "";
let dirty = false;
let saveTimer = 0;
let saving: Promise<boolean> | null = null;
/** Why the last save didn't happen; the edits stay in the editor and are tried again. */
let saveProblem: "conflict" | "failed" | null = null;
let building = false;
/** Changes to the project's files seen on disk that the sidebar doesn't show yet. */
let listStale = false;
let checkingFiles = false;
/** Packages are installing: builds wait until that's done. */
let installing = false;
let buildAgain = false;
let lastBuild: Build | null = null;
/** Edits since the last successful build: the PDF doesn't show them yet. */
let pdfStale = true;
let editCount = 0;
/** Changes with each project opened, so assistants notice they're talking about another one. */
let sessionId = newId();

function newId() {
  const b = crypto.getRandomValues(new Uint8Array(16));
  b[6] = (b[6] & 0x0f) | 0x40;
  b[8] = (b[8] & 0x3f) | 0x80;
  const h = [...b].map((x) => x.toString(16).padStart(2, "0")).join("");
  return `${h.slice(0, 8)}-${h.slice(8, 12)}-${h.slice(12, 16)}-${h.slice(16, 20)}-${h.slice(20)}`;
}
let viewing: string | null = null; // a PDF from Files shown instead of the document's
let collapsed = new Set<string>();

const hooks = { onChange: () => edited(), onShowInPdf: (line: number) => showInPdf(line) };
const editor = new SourceEditor($("editor"), hooks);
const pdf = new PdfView($("pdf-scroll"), $("pdf-pages"), $("pdf-empty"), $("page-badge"));
let appearance: Appearance = DEFAULTS;

async function setAppearance(a: Appearance) {
  appearance = a;
  applyAppearance(a);
  await saveAppearance(a);
}
const symbolPanel = new SymbolPanel($("symbols"), { insert: (s, format) => editor.insertSymbol(s, format), addImports: (lines) => addToPreamble(lines) });
const packagePanel = new PackagePanel($("packages"), {
  addImports: (lines) => addToPreamble(lines),
  onOpen: () => symbolPanel.toggle(false),
  install: async (file) => {
    const result = await installPackages([file]);
    // A document waiting on this package, or edits made meanwhile, compile now.
    if (buildAgain || (result.ok && lastBuild?.missing.some((m) => m.file === file))) compile();
    return result;
  },
  uninstall: async (name) => {
    const result = await whileNotBuilding(() => invoke<InstallResult>("uninstall_package", { name }));
    status(result.message, result.ok ? "ok" : "bad");
    if (buildAgain) compile();
    return result;
  },
});

/** Adds package lines before \begin{document} of the main document, skipping ones already there. */
async function addToPreamble(lines: string[]) {
  if (!project?.main) return status("Choose a main document first.", "bad");
  if (!(await flush())) return;
  const isOpen = current === project.main;
  const text = isOpen ? editor.text : (await invoke<{ text: string }>("read_file", { path: project.main })).text;
  const missing = lines.filter((l) => !text.includes(l));
  const at = text.indexOf("\\begin{document}");
  if (!missing.length) return status("The preamble already has that.", "ok");
  if (at < 0) return status("The main document has no \\begin{document}.", "bad");
  const insert = missing.join("\n") + "\n";
  if (isOpen) {
    editor.view.dispatch({ changes: { from: at, insert } });
  } else {
    await invoke("write_file", { path: project.main, text: text.slice(0, at) + insert + text.slice(at), base: text });
    filesChanged();
  }
  status(`Added ${missing.join(", ")}`, "ok");
}

const updates = new Updates($<HTMLButtonElement>("btn-update"), {
  status: (text, kind) => status(text, kind),
  settle: async () => {
    while (building || installing) await new Promise((r) => setTimeout(r, 50));
    return flush();
  },
});

let claudePrefs: ClaudePrefs = { model: DEFAULT_MODEL, consented: false };
async function saveClaudePrefs(p: Partial<ClaudePrefs>) {
  claudePrefs = { ...claudePrefs, ...p };
  await invoke("save_app_settings", { patch: { claude: claudePrefs } });
}
const chat = new ChatPanel($("chat"), {
  prefs: () => claudePrefs,
  savePrefs: saveClaudePrefs,
  openSettings: () => showSettings("claude"),
  onToggle: (open) => document.body.classList.toggle("chat-open", open),
});

const pdfImport = new PdfImport($("import-bar"), {
  work: () => `${sessionId} ${editCount} ${current}`,
  open: (path) => openPath(path),
  status: (text, kind) => status(text, kind),
});

function status(text: string, kind: "" | "busy" | "ok" | "bad" = "") {
  const el = $("status");
  el.textContent = text;
  el.className = kind;
}

function showError(e: unknown) {
  const text = typeof e === "string" ? e : e instanceof Error ? e.message : JSON.stringify(e);
  message(text, { title: "Bivio", kind: "error" });
}

// ── Projects ──────────────────────────────────────────────────────────────────────────────

async function openPath(path: string, command = "open_project") {
  if (isPdf(path) && command === "open_project") return pdfImport.start(path);
  if (!(await flush())) return;
  try {
    show(await invoke<ProjectInfo>(command, { path }));
  } catch (e) {
    showError(e);
  }
}

async function show(info: ProjectInfo) {
  clearTimeout(saveTimer);
  dirty = false;
  setSaveProblem(null);
  project = info;
  sessionId = newId();
  pdfStale = true;
  prefs.last = info.root;
  current = null;
  viewing = null;
  lastBuild = null;
  collapsed = new Set();
  pdf.clear();
  hideStrip();
  $("viewing-bar").classList.add("hidden");
  $("welcome").classList.add("hidden");
  getCurrentWindow().setTitle(`${info.name} — Bivio`);
  renderFiles();
  await fillEngines();
  const first = info.main ?? info.files.find((f) => f.path.endsWith(".tex"))?.path;
  if (first) await openFile(first);
  if (info.main) compile();
  else status("Right-click a .tex file and choose Set as Main Document.");
}

async function refreshFiles() {
  if (!project) return;
  try {
    project = await invoke<ProjectInfo>("project_info");
    renderFiles();
  } catch { /* project closed */ }
}

async function chooseAndOpen() {
  const folder = await openDialog({ directory: true, title: "Open Project Folder" });
  if (typeof folder === "string") await openPath(folder);
}

async function chooseTexFile() {
  const file = await openDialog({ title: "Open TeX File", filters: [{ name: "TeX document", extensions: ["tex"] }] });
  if (typeof file === "string") await openPath(file);
}

async function newProject() {
  const path = await saveDialog({ title: "New Project: name the project folder", defaultPath: "Untitled Project" });
  if (typeof path === "string") await openPath(path, "create_project");
}

// ── Files sidebar ─────────────────────────────────────────────────────────────────────────

function renderFiles() {
  const list = $("files");
  list.replaceChildren();
  if (!project) return;
  for (const f of project.files) {
    if ([...collapsed].some((c) => f.path.startsWith(c + "/"))) continue;
    const li = document.createElement("li");
    li.role = "treeitem";
    li.dataset.path = f.path;
    li.style.paddingLeft = `${10 + f.depth * 14}px`;
    const name = f.path.split("/").pop()!;
    const icon = document.createElement("span");
    icon.className = "ficon";
    icon.textContent = f.isDir ? (collapsed.has(f.path) ? "▸" : "▾") : "";
    const label = document.createElement("span");
    label.className = "fname";
    label.textContent = name;
    li.append(icon, label);
    if (f.path === project.main) {
      const star = document.createElement("span");
      star.className = "star";
      star.textContent = "★";
      star.title = "Main document";
      li.append(star);
    }
    if (f.isDir) li.classList.add("dir");
    if (f.path === current || f.path === viewing) li.classList.add("selected");
    if (!f.isDir && !TEXT_FILES.test(name) && !/\.pdf$/i.test(name)) li.classList.add("dim");
    li.onclick = () => fileClicked(f);
    li.oncontextmenu = (ev) => fileMenu(ev, f);
    // Drag a file or folder onto a folder (or onto Files, for the top) to move it.
    li.draggable = true;
    li.ondragstart = (e) => { e.dataTransfer?.setData("text/x-bivio-path", f.path); };
    if (f.isDir) {
      li.ondragover = (e) => { e.preventDefault(); li.classList.add("drop"); };
      li.ondragleave = () => li.classList.remove("drop");
      li.ondrop = (e) => {
        e.preventDefault();
        li.classList.remove("drop");
        const from = e.dataTransfer?.getData("text/x-bivio-path");
        if (from && from !== f.path && !f.path.startsWith(from + "/")) moveEntry(from, `${f.path}/${from.split("/").pop()}`);
      };
    }
    list.append(li);
  }
}

async function fileClicked(f: FileEntry) {
  if (f.isDir) {
    collapsed.has(f.path) ? collapsed.delete(f.path) : collapsed.add(f.path);
    renderFiles();
  } else if (/\.pdf$/i.test(f.path)) {
    await viewProjectPdf(f.path);
  } else if (TEXT_FILES.test(f.path)) {
    await openFile(f.path);
  } else {
    invoke("reveal", { path: f.path }).catch(showError);
  }
}

function fileMenu(ev: MouseEvent, f: FileEntry) {
  ev.preventDefault();
  const items: [string, () => void][] = [];
  if (/\.tex$/i.test(f.path) && f.path !== project?.main) {
    items.push(["Set as Main Document", async () => {
      try {
        await chooseMain(f.path);
        compile();
      } catch (e) { showError(e); }
    }]);
  }
  items.push(["Rename…", () => renameEntry(f)]);
  if (!f.isDir) items.push(["Duplicate", () => duplicateEntry(f)]);
  items.push(["Delete…", () => deleteEntry(f)]);
  items.push(["Show in Explorer", () => invoke("reveal", { path: f.path }).catch(showError)]);
  contextMenu(ev.clientX, ev.clientY, items);
}

/** Makes a file the main document. The PDF and build so far were the other document's. */
async function chooseMain(path: string) {
  const before = project?.main;
  project = await invoke<ProjectInfo>("set_main", { path });
  if (project.main !== before) {
    lastBuild = null;
    pdfStale = true;
  }
  renderFiles();
}

function contextMenu(x: number, y: number, items: [string, () => void][]) {
  const menu = $("context-menu");
  menu.replaceChildren(...items.map(([title, act]) => {
    const li = document.createElement("li");
    li.textContent = title;
    li.onclick = () => { menu.classList.add("hidden"); act(); };
    return li;
  }));
  menu.style.left = `${x}px`;
  menu.style.top = `${y}px`;
  menu.classList.remove("hidden");
}

/** Where an open path ends up after a rename or move of `from` to `to` (or unchanged). */
function moved(path: string | null, from: string, to: string) {
  if (!path) return path;
  if (path === from) return to;
  if (path.startsWith(from + "/")) return to + path.slice(from.length);
  return path;
}

/** Renames or moves a file, keeping the open file and viewed PDF pointed at it. Throws. */
async function renameTo(from: string, to: string) {
  if (from === to) return;
  if (!(await flush())) throw "Your latest edits couldn't be saved, so nothing was renamed or moved.";
  project = await invoke<ProjectInfo>("rename_entry", { from, to });
  current = moved(current, from, to);
  viewing = moved(viewing, from, to);
  if (current) $("editor-file").textContent = current;
  renderFiles();
}

async function moveEntry(from: string, to: string) {
  try { await renameTo(from, to); } catch (e) { showError(e); }
}

/** Rename: type the new name in place of the old one; Return renames, Escape cancels. */
function renameEntry(f: FileEntry) {
  const li = $("files").querySelector(`li[data-path="${CSS.escape(f.path)}"]`) as HTMLElement | null;
  const label = li?.querySelector(".fname") as HTMLElement | null;
  if (!li || !label) return;
  const name = f.path.split("/").pop()!;
  const input = document.createElement("input");
  input.className = "new-entry";
  input.value = name;
  label.replaceWith(input);
  input.focus();
  const dot = name.lastIndexOf(".");
  input.setSelectionRange(0, f.isDir || dot <= 0 ? name.length : dot);
  let done = false;
  const finish = async (apply: boolean) => {
    if (done) return;
    done = true;
    const next = input.value.trim();
    if (!apply || !next || next === name || /[\\/]/.test(next)) return renderFiles();
    const parent = f.path.split("/").slice(0, -1).join("/");
    await moveEntry(f.path, parent ? `${parent}/${next}` : next);
  };
  input.onkeydown = (e) => {
    e.stopPropagation();
    if (e.key === "Enter") finish(true);
    if (e.key === "Escape") finish(false);
  };
  input.onclick = (e) => e.stopPropagation();
  input.onblur = () => finish(true);
}

async function duplicateEntry(f: FileEntry) {
  try {
    const copy = await invoke<string>("duplicate_entry", { path: f.path });
    await refreshFiles();
    if (TEXT_FILES.test(copy)) await openFile(copy);
  } catch (e) { showError(e); }
}

async function deleteEntry(f: FileEntry) {
  const name = f.path.split("/").pop();
  const what = f.isDir ? `the folder "${name}" and everything in it` : `"${name}"`;
  if (!(await ask(`Move ${what} to the Recycle Bin? You can restore it from there.`, { title: "Delete", kind: "warning", okLabel: "Move to Recycle Bin", cancelLabel: "Cancel" }))) return;
  await flush();
  try {
    project = await invoke<ProjectInfo>("trash_entry", { path: f.path });
    if (current && moved(current, f.path, "\u0000") !== current) {
      current = null;
      clearTimeout(saveTimer);
      dirty = false;
      setSaveProblem(null);
      editor.load("", hooks);
      $("editor-file").textContent = "";
      const next = project.main ?? project.files.find((x) => x.path.endsWith(".tex"))?.path;
      if (next) await openFile(next);
    }
    if (viewing && moved(viewing, f.path, "\u0000") !== viewing) backToDocument();
    renderFiles();
    if (!project.main) status("The main document was deleted. Right-click a .tex file and choose Set as Main Document.");
  } catch (e) { showError(e); }
}

/** New File / New Folder: type the name in the sidebar, Return creates, Escape cancels. */
function newEntry(folder: boolean) {
  if (!project) return;
  const selected = current ?? "";
  const base = project.files.find((f) => f.path === selected)?.isDir ? selected : selected.split("/").slice(0, -1).join("/");
  const li = document.createElement("li");
  li.style.paddingLeft = "10px";
  const input = document.createElement("input");
  input.className = "new-entry";
  input.placeholder = folder ? "Folder name" : "File name, such as chapter1.tex";
  li.append(input);
  $("files").prepend(li);
  input.focus();
  const done = async (create: boolean) => {
    const name = input.value.trim();
    li.remove();
    if (!create || !name) return;
    const path = base ? `${base}/${name}` : name;
    try {
      project = await invoke<ProjectInfo>("create_entry", { path, folder });
      renderFiles();
      if (!folder && TEXT_FILES.test(name)) await openFile(path);
    } catch (e) { showError(e); }
  };
  input.onkeydown = (e) => {
    if (e.key === "Enter") done(true);
    if (e.key === "Escape") done(false);
  };
  input.onblur = () => done(false);
}

// ── Editing and saving ────────────────────────────────────────────────────────────────────

/** Opens a file in the editor. False if it can't be read, or if the edits in the file now open
 *  can't be saved: it stays open then, so they aren't lost. */
async function openFile(path: string): Promise<boolean> {
  if (path === current) return true;
  const unbuilt = dirty;
  if (!(await flush())) return false;
  // Saved here instead of by the timer, which would have compiled it.
  if (unbuilt && prefs.auto) rebuild();
  try {
    const file = await invoke<{ text: string; stamp: number }>("read_file", { path });
    if (!(await flush())) return false; // typed while it was being read
    current = path;
    stamp = file.stamp;
    loaded = file.text;
    dirty = false;
    editor.load(file.text, hooks);
    $("editor-file").textContent = path;
    $("editor-state").textContent = "";
    renderFiles();
    renderOutline();
    return true;
  } catch (e) {
    showError(e);
    return false;
  }
}

function edited() {
  dirty = true;
  pdfStale = true;
  editCount++;
  $("editor-state").textContent = "Edited";
  clearTimeout(saveTimer);
  saveTimer = window.setTimeout(async () => {
    if ((await flush()) && prefs.auto) compile();
  }, SAVE_DELAY);
  scheduleOutline();
}

/** Ctrl+S: saves now and, with Auto on, compiles, as the save after a pause in typing does. */
async function saveNow() {
  const unbuilt = dirty;
  if ((await flush()) && unbuilt && prefs.auto) compile();
}

/** Saves the editor's text if it changed. False if it couldn't: callers must then leave the
 *  editor as it is, since it holds the only copy of the edits. */
async function flush(): Promise<boolean> {
  clearTimeout(saveTimer);
  while (saving || (dirty && current)) {
    saving ??= save().finally(() => { saving = null; });
    if (!(await saving)) return false;
  }
  return true;
}

async function save(): Promise<boolean> {
  const path = current!;
  const text = editor.text;
  dirty = false;
  try {
    stamp = await invoke<number>("write_file", { path, text, base: loaded });
    loaded = text;
    setSaveProblem(null);
    $("editor-state").textContent = dirty ? "Edited" : "Saved";
    return true;
  } catch (e) {
    dirty = true;
    const problem = String(e).startsWith("DISK_CONFLICT") ? "conflict" : "failed";
    // Said once, not at every try.
    if (problem === "failed" && saveProblem !== "failed") showError(`Your changes to ${path} couldn't be saved. They're still in the editor, and Bivio keeps trying.\n\n${e}`);
    setSaveProblem(problem);
    $("editor-state").textContent = "Not saved";
    return false;
  }
}

function setSaveProblem(problem: typeof saveProblem) {
  saveProblem = problem;
  $("conflict").classList.toggle("hidden", problem !== "conflict");
}

/** Ends a conflict by taking the disk version in (Undo brings the edits back). */
async function useDiskVersion() {
  if (!current) return;
  try {
    const file = await invoke<{ text: string; stamp: number }>("read_file", { path: current });
    clearTimeout(saveTimer);
    if (saving) await saving; // a retry under way would mark the file unsaved again
    if (!saveProblem) return; // it went through: the disk has the edits now
    stamp = file.stamp;
    loaded = file.text;
    editor.reload(file.text);
    dirty = false;
    setSaveProblem(null);
    $("editor-state").textContent = "";
    renderOutline();
    if (prefs.auto) compile();
  } catch (e) { showError(e); }
}

/** Ends a conflict by saving the edits beside the file, as "name-my-edits.tex", first. */
async function keepBoth() {
  if (!current) return;
  const text = editor.text;
  const [, stem, ext] = current.match(/^(.*?)(\.[^./]*)?$/)!;
  try {
    let copy = "";
    for (let n = 1; !copy; n++) {
      const path = `${stem}-my-edits${n > 1 ? ` ${n}` : ""}${ext ?? ""}`;
      if (project?.files.some((f) => f.path.toLowerCase() === path.toLowerCase())) continue;
      await invoke("create_entry", { path, folder: false });
      copy = path;
    }
    await invoke("write_file", { path: copy, text });
    await useDiskVersion();
    await refreshFiles();
    status(`Your edits are in ${copy}`, "ok");
  } catch (e) { showError(e); }
}

/** Notices a change made by another program (another editor, an assistant) and takes it in. */
async function watch() {
  if (!project || !current) return;
  if (dirty) {
    // A save that failed (a file another program held, a folder that went away): try again.
    if (saveProblem && (await flush()) && prefs.auto) compile();
    return;
  }
  const path = current, before = stamp;
  try {
    const now = await invoke<number | null>("file_stamp", { path });
    if (now !== null && now !== before) {
      const file = await invoke<{ text: string; stamp: number }>("read_file", { path });
      // Typed or switched files meanwhile: saving compares with the disk and finds the change.
      // Typed and already saved meanwhile: what was read is older than the editor. Check again later.
      if (dirty || saving || path !== current || stamp !== before) return;
      stamp = file.stamp;
      loaded = file.text;
      if (file.text !== editor.text) {
        editor.reload(file.text);
        renderOutline();
        if (prefs.auto) compile();
      }
    }
  } catch { /* the file went away; the next refresh shows it */ }
}

/** Notices changes to the project's other files (a figure, a chapter, the bibliography) by any
 *  program: the sidebar shows them and, with Auto on, the document compiles again. */
async function watchProject() {
  if (!project || checkingFiles) return;
  checkingFiles = true;
  const session = sessionId;
  try {
    const changed = await invoke<string[]>("changed_files");
    if (session !== sessionId) return;
    if (changed.length) listStale = true;
    if (changed.some((path) => path !== current)) filesChanged(); // watch() looks after the open file
    // Not while a name is being typed in the sidebar: drawing it again would take the box away.
    if (listStale && !$("files").querySelector("input")) {
      listStale = false;
      await refreshFiles();
    }
  } catch { /* the project closed, or its folder isn't answering: the next check tries again */ } finally {
    checkingFiles = false;
  }
}

/** A file of the project other than the open one changed on disk: the PDF doesn't show it yet. */
function filesChanged() {
  pdfStale = true;
  editCount++;
  if (prefs.auto && !dirty) rebuild(); // unsaved edits compile when they're saved
}

// ── Outline ───────────────────────────────────────────────────────────────────────────────

let outlineTimer = 0;
function scheduleOutline() {
  clearTimeout(outlineTimer);
  outlineTimer = window.setTimeout(renderOutline, 300);
}

function renderOutline() {
  const list = $("outline");
  list.replaceChildren(...outline(editor.text).map((item) => {
    const li = document.createElement("li");
    li.textContent = item.title;
    li.style.paddingLeft = `${10 + item.level * 12}px`;
    li.className = `lvl${item.level}`;
    li.onclick = () => editor.goToLine(item.line);
    return li;
  }));
}

// ── Compiling ─────────────────────────────────────────────────────────────────────────────

async function fillEngines() {
  const select = $<HTMLSelectElement>("sel-engine");
  const engines = await invoke<EngineInfo[]>("engines");
  select.replaceChildren(...engines.map((e) => {
    const o = document.createElement("option");
    o.value = e.id;
    o.textContent = e.available || e.id === "builtin" ? e.title : `${e.title} (not installed)`;
    o.disabled = !e.available;
    if (e.place && e.available) o.title = e.place;
    return o;
  }));
  if (project) select.value = project.engine;
}

async function compile(allowDownloads = false): Promise<Build | null> {
  if (!project?.main) return null;
  if (!(await flush())) {
    status("Not compiled: your latest edits aren't saved", "bad");
    return null;
  }
  if (installing) {
    buildAgain = true;
    return null;
  }
  if (building) {
    // A newer build supersedes the running one.
    buildAgain = true;
    invoke("cancel_build");
    return null;
  }
  building = true;
  buildAgain = false;
  $("btn-stop").classList.remove("hidden");
  $("btn-compile").classList.add("hidden");
  status(allowDownloads ? "Downloading and compiling…" : "Compiling…", "busy");
  try {
    const editsBefore = editCount;
    const session = sessionId;
    const result = await invoke<Build>("compile", { allowDownloads });
    // Another project was opened, or another main document chosen: this result isn't theirs.
    if (session !== sessionId) return null;
    if (result.superseded) {
      buildAgain = true;
      return null;
    }
    lastBuild = result;
    if (result.success && editCount === editsBefore) pdfStale = false;
    if (result.cancelled) {
      status(buildAgain ? "Compiling…" : "Stopped", buildAgain ? "busy" : "");
    } else if (result.success) {
      status(`${result.summary.replace(/\.$/, "")} · ${result.seconds.toFixed(1)} s`, result.issues.some((i) => i.severity === "warning") ? "" : "ok");
      hideStrip();
      if (!viewing) {
        const bytes = await invoke<ArrayBuffer>("pdf_bytes");
        if (session === sessionId && !viewing) await pdf.show(bytes);
      }
    } else {
      status("Build failed", "bad");
      showStrip(result);
    }
    if (!$("log-drawer").classList.contains("hidden")) renderLog();
    if (allowDownloads) packagePanel.refresh();
    if (allowDownloads && result.success) refreshFiles();
    return result;
  } catch (e) {
    status("Build failed", "bad");
    showError(e);
    return null;
  } finally {
    building = false;
    $("btn-stop").classList.add("hidden");
    $("btn-compile").classList.remove("hidden");
    if (buildAgain) compile();
  }
}

/** Compiles, after the build under way if there is one (compile() stops that one instead). */
function rebuild() {
  if (building) buildAgain = true;
  else compile();
}

/** Compiles until the PDF shows everything saved so far. False if the document doesn't compile. */
async function bringPdfUpToDate(): Promise<boolean> {
  for (let tries = 0; tries < 5; tries++) {
    while (building || installing) await new Promise((r) => setTimeout(r, 50));
    if (lastBuild?.success && !pdfStale) return true;
    const result = await compile();
    if (result && !result.success) return false;
  }
  return Boolean(lastBuild?.success) && !pdfStale;
}

/** Holds back new builds, waits for a running one to finish, then does something to the packages. */
async function whileNotBuilding(act: () => Promise<InstallResult>): Promise<InstallResult> {
  if (installing) return { ok: false, message: "Another package is installing. Try again in a moment." };
  installing = true;
  packagePanel.setWorking(true);
  $<HTMLButtonElement>("strip-install").disabled = true;
  try {
    while (building) await new Promise((r) => setTimeout(r, 50));
    return await act();
  } catch (e) {
    return { ok: false, message: String(e) };
  } finally {
    installing = false;
    packagePanel.setWorking(false);
    $<HTMLButtonElement>("strip-install").disabled = false;
  }
}

/** Installs packages one after another. Only a click on an Install button gets here. */
async function installPackages(files: string[]): Promise<InstallResult> {
  const result = await whileNotBuilding(async () => {
    const results: InstallResult[] = [];
    for (const file of files) {
      status(`Installing ${file.replace(/\.[^.]*$/, "")}…`, "busy");
      results.push(await invoke<InstallResult>("install_package", { file }));
    }
    const failed = results.filter((r) => !r.ok);
    return { ok: !failed.length, message: (failed.length ? failed : results.slice(-1)).map((r) => r.message).join(" ") };
  });
  status(result.message, result.ok ? "ok" : "bad");
  return result;
}

/** The Install button above the PDF: gets everything the document needs, then compiles it.
 *  Packages and fonts in the built-in compiler's bundle come with a build that may download;
 *  the others are installed from CTAN first. */
async function installMissing() {
  const b = lastBuild, session = sessionId, builtin = project?.engine === "builtin";
  if (!b) return;
  const files = b.missing.filter((m) => m.installable && !(m.bundled && builtin)).map((m) => m.file);
  const result = files.length ? await installPackages(files) : null;
  if (session !== sessionId) return;
  packagePanel.refresh();
  if (result && !result.ok) {
    // The bar stays, with its Install button to try again, and says what went wrong.
    if (lastBuild?.missing.length) $("strip").querySelector(".strip-hint")!.textContent = result.message;
    if (buildAgain) compile();
    return;
  }
  await compile(builtin);
}

/** The bar's words for what a document is missing (AppPackages.swift, updateInstallBar). */
function missingText(b: Build): { title: string; hint: string; button: string } | null {
  if (!b.missing.length) return null;
  const listed = (names: string[]) => (names.length > 6 ? `${names.slice(0, 6).join(", ")} and ${names.length - 6} more` : names.join(", "));
  const available = b.missing.filter((m) => m.installable), unknown = b.missing.filter((m) => !m.installable).map((m) => m.name);
  const spelling = unknown.length ? `No package called ${listed(unknown)} exists. Check the spelling.` : "";
  if (!available.length) return { title: b.summary, hint: spelling, button: "" };
  const kinds = (["package", "font", "file"] as const).filter((k) => available.some((m) => m.kind === k));
  const what = available.length === 1 ? `a ${kinds[0]} that isn't` : `${kinds.map((k) => `${k}s`).join(" and ")} that aren't`;
  const noun = kinds.length === 1 ? { package: "Packages", font: "Fonts", file: "Files" }[kinds[0]] : "Files";
  return {
    title: `This document needs ${what} installed: ${listed(available.map((m) => m.name))}`,
    hint: `${spelling ? `${spelling} ` : ""}Nothing is downloaded until you click Install.`,
    button: available.length > 1 ? `Install ${available.length} ${noun}` : "Install",
  };
}

function showStrip(b: Build) {
  const strip = $("strip");
  const missing = missingText(b);
  strip.querySelector(".strip-title")!.textContent = missing ? missing.title : b.needsDownload && !b.reason?.title.includes("isn't installed")
    ? "The built-in compiler needs LaTeX files it doesn't have yet"
    : b.summary;
  strip.querySelector(".strip-hint")!.textContent = missing ? missing.hint : b.needsDownload
    ? "Click Download to fetch the files this document needs, then it compiles. Nothing is downloaded without your click."
    : b.suggestion;
  const line = $("strip-line");
  if (b.reason && b.reason.line > 0) {
    const more = b.reason.moreErrors > 0 ? ` (+${b.reason.moreErrors} more)` : "";
    line.textContent = `${b.reason.file}:${b.reason.line}${more}`;
    line.onclick = () => jumpTo(b.reason!.file, b.reason!.line);
    line.classList.remove("hidden");
  } else {
    line.classList.add("hidden");
  }
  $("strip-download").classList.toggle("hidden", !b.needsDownload);
  $("strip-install").textContent = missing?.button ?? "";
  $("strip-install").classList.toggle("hidden", !missing?.button);
  $("strip-allow").classList.toggle("hidden", !b.needsSandboxAccess);
  $("strip-miktex").classList.toggle("hidden", !b.needsMiktexChoice);
  strip.classList.remove("hidden");
}

function hideStrip() {
  $("strip").classList.add("hidden");
}

/** Opens a compiler location (relative to the main document's folder, or absolute). */
async function jumpTo(file: string, line: number) {
  if (!project) return;
  let rel = file.replace(/\\/g, "/");
  const root = project.root.replace(/\\/g, "/");
  if (rel.toLowerCase().startsWith(root.toLowerCase() + "/")) rel = rel.slice(root.length + 1);
  const mainDir = project.main?.split("/").slice(0, -1).join("/");
  if (mainDir && !project.files.some((f) => f.path === rel)) rel = `${mainDir}/${rel}`;
  if (!project.files.some((f) => f.path === rel)) rel = project.files.find((f) => f.path.endsWith("/" + file) || f.path === file)?.path ?? rel;
  if (await openFile(rel)) editor.goToLine(line);
}

// ── SyncTeX ───────────────────────────────────────────────────────────────────────────────

/** Source line → its place in the PDF, highlighted. */
async function showInPdf(line: number) {
  if (!current || viewing) return;
  try {
    const hit = await invoke<{ page: number; boxes: { x: number; y: number; w: number; h: number }[] } | null>("sync_forward", { path: current, line });
    if (!hit || !pdf.flash(hit.page, hit.boxes)) status("That line isn't in the PDF.", "");
  } catch (e) {
    status(String(e), "");
  }
}

/** A point in the PDF → its source line. */
async function showInSource(page: number, x: number, y: number) {
  if (viewing) return;
  try {
    const spot = await invoke<{ path: string; line: number } | null>("sync_inverse", { page, x, y });
    if (!spot) return status("No source line for that spot.", "");
    if (await openFile(spot.path)) editor.goToLine(spot.line);
  } catch (e) {
    status(String(e), "");
  }
}

// ── PDFs ──────────────────────────────────────────────────────────────────────────────────

async function viewProjectPdf(path: string) {
  const before = viewing;
  try {
    const bytes = await invoke<ArrayBuffer>("project_file_bytes", { path });
    // Read first: a file that isn't a PDF must not take the place of the one on show.
    if (!(await PdfView.pageCount(bytes.slice(0)).catch(() => 0))) throw `${path} can't be shown: it isn't a readable PDF.`;
    viewing = path;
    await pdf.show(bytes);
    $("viewing-name").textContent = path;
    $("viewing-bar").classList.remove("hidden");
    renderFiles();
  } catch (e) {
    if (viewing === path) viewing = before;
    showError(e);
  }
}

async function backToDocument() {
  viewing = null;
  $("viewing-bar").classList.add("hidden");
  renderFiles();
  try { await pdf.show(await invoke<ArrayBuffer>("pdf_bytes")); } catch { pdf.clear(); }
}

async function exportPdf() {
  if (!project) return;
  if (!(await flush())) return status("Not exported: your latest edits aren't saved", "bad");
  const session = sessionId;
  const ready = await bringPdfUpToDate();
  if (session !== sessionId) return;
  if (!ready) return status("Export needs a successful build", "bad");
  try {
    const dest = await invoke<string>("export_pdf");
    status(`Exported ${dest.split(/[\\/]/).pop()}`, "ok");
    refreshFiles();
  } catch (e) { showError(e); }
}

// ── Build log ─────────────────────────────────────────────────────────────────────────────

function renderLog() {
  const b = lastBuild;
  $("log-summary").textContent = b ? `${b.summary} ${b.suggestion}`.trim() : "No build yet.";
  $("log-issues").replaceChildren(...(b?.issues ?? []).filter((i) => i.severity === "error" || i.line > 0).slice(0, 200).map((i) => {
    const li = document.createElement("li");
    li.className = i.severity;
    li.textContent = i.line > 0 ? `${i.file}:${i.line}  ${i.message}` : i.message;
    if (i.line > 0) li.onclick = () => jumpTo(i.file, i.line);
    return li;
  }));
  $("log-text").textContent = b?.log ?? "";
}

function toggleLog(show?: boolean) {
  const drawer = $("log-drawer");
  const visible = show ?? drawer.classList.contains("hidden");
  drawer.classList.toggle("hidden", !visible);
  if (visible) renderLog();
}

// ── Wiring ────────────────────────────────────────────────────────────────────────────────

function wire() {
  $("btn-open").onclick = (e) => contextMenu(e.clientX, e.clientY + 12, [["TeX File…", chooseTexFile], ["Project Folder…", chooseAndOpen], ["PDF as LaTeX Project…", () => pdfImport.start()]]);
  $("btn-new").onclick = newProject;
  $("btn-compile").onclick = () => compile();
  $("btn-stop").onclick = () => { buildAgain = false; invoke("cancel_build"); };
  const auto = $<HTMLInputElement>("chk-auto");
  auto.checked = prefs.auto;
  auto.onchange = () => {
    prefs.auto = auto.checked;
    if (prefs.auto && pdfStale) rebuild();
  };
  const engine = $<HTMLSelectElement>("sel-engine");
  engine.onfocus = () => fillEngines();
  engine.onchange = async () => {
    try {
      project = await invoke<ProjectInfo>("set_engine", { engine: engine.value });
      compile();
    } catch (e) { showError(e); }
  };
  $("btn-export").onclick = exportPdf;
  $("btn-symbols").onclick = () => { packagePanel.toggle(false); symbolPanel.toggle(); };
  $("btn-packages").onclick = () => packagePanel.toggle();
  $("btn-claude").onclick = () => chat.toggle();
  $("btn-settings").onclick = () => showSettings();
  pdf.onDoubleClick(showInSource);
  $("conflict-reload").onclick = useDiskVersion;
  $("conflict-copy").onclick = keepBoth;
  $("btn-log").onclick = () => toggleLog();
  $("btn-log-close").onclick = () => toggleLog(false);
  $("strip-details").onclick = () => toggleLog(true);
  $("strip-download").onclick = () => compile(true);
  $("strip-install").onclick = () => installMissing();
  $("strip-miktex").onclick = async () => {
    const yes = await ask(
      "Bivio normally compiles in a sandbox, so a document or package can't read your other files or change them. " +
        "MiKTeX can't run in that sandbox yet. Without it, a document you compile could read any file you can and write anywhere you can.\n\n" +
        "Only do this for documents you trust. You can switch back by choosing another compiler.",
      { title: "Run MiKTeX without the sandbox?", kind: "warning", okLabel: "Run without sandbox", cancelLabel: "Cancel" },
    );
    if (!yes) return;
    await invoke("set_miktex_without_sandbox", { allowed: true });
    compile();
  };
  $("strip-allow").onclick = async () => {
    status("Waiting for Windows to approve…", "busy");
    try {
      await invoke("allow_sandbox_access");
      compile();
    } catch (e) {
      status("Not allowed", "bad");
      showError(e);
    }
  };
  $("btn-new-file").onclick = () => newEntry(false);
  const filesHead = $("files").previousElementSibling as HTMLElement;
  filesHead.ondragover = (e) => { e.preventDefault(); filesHead.classList.add("drop"); };
  filesHead.ondragleave = () => filesHead.classList.remove("drop");
  filesHead.ondrop = (e) => {
    e.preventDefault();
    filesHead.classList.remove("drop");
    const from = e.dataTransfer?.getData("text/x-bivio-path");
    if (from && from.includes("/")) moveEntry(from, from.split("/").pop()!);
  };
  $("btn-new-folder").onclick = () => newEntry(true);
  $("btn-back-pdf").onclick = backToDocument;
  $("btn-zoom-in").onclick = () => pdf.zoomBy(1.2);
  $("btn-zoom-out").onclick = () => pdf.zoomBy(1 / 1.2);
  $("btn-zoom-fit").onclick = () => pdf.fit();
  $("outline-head").onclick = () => $("outline-section").classList.toggle("collapsed");
  $("w-open").onclick = chooseAndOpen;
  $("w-open-file").onclick = chooseTexFile;
  $("w-new").onclick = newProject;
  $("w-import").onclick = () => pdfImport.start();
  $("w-sample").onclick = () => invoke<ProjectInfo>("open_sample").then(show).catch(showError);

  const insertMenu = $("insert-menu");
  insertMenu.replaceChildren(...INSERTS.map((s) => {
    const b = document.createElement("button");
    b.textContent = s.title;
    b.onclick = () => { insertMenu.classList.add("hidden"); editor.insert(s.text); };
    return b;
  }));
  $("btn-insert").onclick = (e) => { e.stopPropagation(); insertMenu.classList.toggle("hidden"); };
  document.addEventListener("click", (e) => {
    if (!(e.target as HTMLElement).closest(".menu")) insertMenu.classList.add("hidden");
    if (!(e.target as HTMLElement).closest("#context-menu") && !(e.target as HTMLElement).closest("#btn-open")) $("context-menu").classList.add("hidden");
  });

  // The shortcuts in Settings, before the editor or the fixed ones below see the key. Formatting
  // commands act only while the editor has the focus, and none while Settings is open.
  document.addEventListener("keydown", (e) => {
    if (e.isComposing || document.getElementById("settings-dialog")) return;
    const id = commandFor(e);
    if (!id || (id !== "compile" && !(current && editor.view.hasFocus))) return;
    e.preventDefault();
    e.stopPropagation();
    if (id !== "compile") editor.runCommand(id);
    else if (!e.repeat) compile();
  }, true);
  const compileTip = () => { $("btn-compile").title = binding("compile").key ? `Compile (${display(binding("compile"))})` : "Compile"; };
  onShortcutsChanged(compileTip);
  compileTip();

  // Ctrl on Windows and Linux, ⌘ on macOS.
  document.addEventListener("keydown", (e) => {
    if (!(e.ctrlKey || e.metaKey) || e.altKey) return;
    const k = e.key.toLowerCase();
    const actions: Record<string, () => void> = {
      s: () => saveNow(), j: () => showInPdf(editor.cursorLine), ",": () => showSettings(), o: () => chooseAndOpen(), n: () => newProject(), e: () => exportPdf(),
      "=": () => pdf.zoomBy(1.2), "+": () => pdf.zoomBy(1.2), "-": () => pdf.zoomBy(1 / 1.2), "0": () => pdf.fit(),
    };
    if (e.shiftKey && k === "o") { e.preventDefault(); chooseTexFile(); return; }
    if (e.shiftKey && k === "s") { e.preventDefault(); packagePanel.toggle(false); symbolPanel.toggle(); return; }
    if (e.shiftKey && k === "p") { e.preventDefault(); packagePanel.toggle(); return; }
    if (actions[k] && !e.shiftKey) { e.preventDefault(); actions[k](); }
  });

  // The web view's own keys and menu would reload the window (losing edits that aren't saved),
  // print it or search it. Keys given to a command in Settings never get here.
  document.addEventListener("keydown", (e) => {
    const k = e.key.toLowerCase(), ctrl = (e.ctrlKey || e.metaKey) && !e.altKey;
    if (ctrl && k === "f" && !e.shiftKey && !e.defaultPrevented && current) editor.openSearch();
    if (["f3", "f5", "f7"].includes(k) || (ctrl && ["r", "p", "f", "g", "u"].includes(k))) e.preventDefault();
  });
  document.addEventListener("contextmenu", (e) => {
    const target = e.target as HTMLElement;
    if (!target.closest(".cm-editor, input, textarea") && !window.getSelection()?.toString()) e.preventDefault();
  });

  // The divider between source and PDF.
  const divider = $("divider");
  const apply = (f: number) => $("workspace").style.setProperty("--editor-w", `calc((100% - 235px) * ${f.toFixed(3)})`);
  apply(prefs.split);
  divider.onpointerdown = (down) => {
    divider.setPointerCapture(down.pointerId);
    const area = $("workspace").getBoundingClientRect();
    const side = $("sidebar").getBoundingClientRect().width;
    divider.onpointermove = (m) => {
      const f = Math.min(0.8, Math.max(0.2, (m.clientX - area.left - side) / (area.width - side)));
      prefs.split = f;
      apply(f);
    };
    divider.onpointerup = () => { divider.onpointermove = null; };
  };

  // Save before the window closes; if that fails, ask rather than lose the edits.
  getCurrentWindow().onCloseRequested(async (e) => {
    if (await flush()) return;
    const quit = await ask(`Your latest edits to ${current} aren't saved. Quit without them?`, { title: "Bivio", kind: "warning", okLabel: "Quit without saving", cancelLabel: "Keep Bivio open" });
    if (!quit) e.preventDefault();
  });
  window.addEventListener("focus", () => { refreshFiles(); watch(); watchProject(); });
  setInterval(() => { watch(); watchProject(); }, WATCH_INTERVAL);
}

/** BIVIO_SELFTEST: checks the window end to end (used by CI on Windows), writes a report, quits. */
/** The update test (CI): finds the next version, types an edit, and updates without the question. */
async function updateTest(out: string) {
  const finish = (report: object) => invoke("selftest_finish", { path: out, report: JSON.stringify(report, null, 2) });
  for (let i = 0; i < 240 && !(current && lastBuild?.success && !building); i++) await new Promise((r) => setTimeout(r, 250));
  try {
    const said = await updates.check();
    if (!said.includes("available")) return await finish({ ok: false, said });
    editor.insert("% typed just before updating\n");
    await updates.install();
    // Only a failure gets here: the app quits when the installer starts.
    await finish({ ok: false, said, status: $("status").textContent });
  } catch (e) {
    await finish({ ok: false, error: String(e) });
  }
}

async function selfTest(out: string) {
  const sleep = (ms: number) => new Promise((r) => setTimeout(r, ms));
  const until = async (cond: () => boolean, ms: number) => {
    const t = Date.now();
    while (!cond()) {
      if (Date.now() - t > ms) return false;
      await sleep(250);
    }
    return true;
  };
  const pages = () => document.querySelectorAll("#pdf-pages canvas").length;
  const report: Record<string, unknown> = {};
  // Auto is a saved preference; the error check below relies on it.
  prefs.auto = true;
  $<HTMLInputElement>("chk-auto").checked = true;
  report.pdfRendered = await until(() => pages() > 0, 120000);
  report.pages = pages();
  report.firstStatus = $("status").textContent;
  report.outlineItems = $("outline").children.length;
  // Both panes stay inside the window and scroll: the sample is longer than either.
  const scrolls = (selector: string) => {
    const pane = document.querySelector(selector)!;
    const before = pane.scrollTop;
    pane.scrollTop = before + 50;
    const moved = pane.scrollTop !== before;
    pane.scrollTop = before;
    return moved && pane.getBoundingClientRect().bottom <= window.innerHeight + 1;
  };
  report.editorScrolls = scrolls(".cm-scroller");
  report.pdfScrolls = scrolls("#pdf-scroll");
  // SyncTeX both ways: a heading's line to the PDF, then a double click there back to the line.
  const headingLine = editor.text.split("\n").findIndex((l) => l.includes("\\section{")) + 1;
  report.syncLine = headingLine;
  await showInPdf(headingLine);
  report.syncForward = await until(() => document.querySelector(".sync-mark") !== null, 10000);
  const mark = document.querySelector(".sync-mark") as HTMLElement | null;
  if (mark) {
    const r = mark.getBoundingClientRect();
    mark.parentElement!.dispatchEvent(new MouseEvent("dblclick", { bubbles: true, clientX: r.left + 12, clientY: r.top + r.height / 2 }));
    await until(() => Math.abs(editor.cursorLine - headingLine) <= 1, 10000);
    report.syncInverseLine = editor.cursorLine;
  }
  report.syncOk = report.syncForward === true && Math.abs(Number(report.syncInverseLine) - headingLine) <= 1;
  // Ctrl+Enter compiles and leaves the text alone.
  const textBefore = editor.text, buildBefore = lastBuild;
  document.querySelector(".cm-content")!.dispatchEvent(new KeyboardEvent("keydown", { key: "Enter", code: "Enter", keyCode: 13, ctrlKey: true, bubbles: true, cancelable: true }));
  report.ctrlEnterCompiles = await until(() => building || lastBuild !== buildBefore, 5000);
  report.ctrlEnterOk = report.ctrlEnterCompiles === true && editor.text === textBefore;
  await until(() => !building, 60000);
  // Symbols: a hand-drawn arrow (a stroke and its head) should bring up a right arrow.
  const arrow = [[{ x: 10, y: 50 }, { x: 60, y: 50 }, { x: 110, y: 50 }], [{ x: 90, y: 35 }, { x: 110, y: 50 }, { x: 90, y: 65 }]];
  symbolPanel.toggle(true);
  const found = await symbolPanel.drawForTest(arrow);
  report.symbolTop5 = found.slice(0, 5);
  report.symbolsOk = found.slice(0, 10).some((c) => c.includes("rightarrow") || c === "\\to");
  // Settings: a color scheme changes the editor's colors; the page badge shows where the PDF is.
  const editorBg = () => getComputedStyle(document.querySelector(".cm-editor")!).backgroundColor;
  const saved = appearance;
  const light = editorBg();
  await setAppearance({ ...appearance, scheme: "Dark", showPageNumber: true });
  report.darkEditor = editorBg();
  report.pageBadge = $("page-badge").textContent;
  report.settingsOk = report.darkEditor !== light && /^Page \d+ of \d+$/.test(String(report.pageBadge));
  await setAppearance(saved);
  // Packages: the catalog finds longtable inside tools, as on macOS.
  symbolPanel.toggle(false);
  packagePanel.toggle(true);
  const longtable = await packagePanel.search("longtable");
  report.packagesOk = longtable.packages[0]?.name === "tools" && longtable.packages[0]?.matched_file === "longtable" && longtable.total > 0;
  // Files: rename, duplicate, and delete to the Recycle Bin.
  try {
    await moveEntry("README.txt", "NOTES.txt");
    const copy = await invoke<string>("duplicate_entry", { path: "NOTES.txt" });
    project = await invoke<ProjectInfo>("trash_entry", { path: copy });
    const names = project.files.map((f) => f.path);
    report.filesOk = names.includes("NOTES.txt") && !names.includes("README.txt") && !names.includes(copy);
  } catch (e) {
    report.filesOk = false;
    report.filesError = String(e);
  }
  // A package from CTAN: the bar offers it, Install gets it and compiles, Uninstall removes it.
  const shown = () => !$("strip").classList.contains("hidden");
  const need = "\\usepackage{fixdif}\n";
  const begin = editor.text.indexOf("\\begin{document}");
  editor.view.dispatch({ changes: { from: begin, insert: need } });
  report.installOffered = await until(() => shown() && !$("strip-install").classList.contains("hidden"), 60000);
  report.installTitle = $("strip").querySelector(".strip-title")?.textContent;
  $("strip-install").click();
  report.installBuilt = await until(() => !shown() && !building && !installing && Boolean(lastBuild?.success), 90000);
  report.installStatus = $("status").textContent;
  if (!report.installBuilt) report.installHint = $("strip").querySelector(".strip-hint")?.textContent;
  editor.view.dispatch({ changes: { from: begin, to: begin + need.length } });
  await until(() => !building && !pdfStale, 60000);
  const gone = await invoke<InstallResult>("uninstall_package", { name: "fixdif" });
  report.uninstall = gone.message;
  const again = await invoke<CatalogEntry>("get_package", { name: "fixdif" });
  report.installOk = Boolean(report.installOffered && report.installBuilt && gone.ok && !again.installed_files.length && !again.uninstallable);
  // A mistake after \begin{document}: the strip must explain it and keep the last good PDF.
  const at = editor.text.indexOf("\\begin{document}");
  editor.view.dispatch({ changes: { from: at + "\\begin{document}".length, insert: "\n$\\mathbbx{R}$\n" } });
  report.stripShown = await until(() => !$("strip").classList.contains("hidden"), 60000);
  report.stripTitle = $("strip").querySelector(".strip-title")?.textContent;
  report.stripLine = $("strip-line").textContent;
  report.pdfKept = pages() > 0;
  report.ok = Boolean(report.pdfRendered && report.editorScrolls && report.pdfScrolls && report.syncOk && report.ctrlEnterOk && report.symbolsOk && report.packagesOk && report.installOk && report.settingsOk && report.filesOk && report.stripShown && report.pdfKept && String(report.stripTitle).includes("\\mathbbx"));
  await invoke("selftest_finish", { path: out, report: JSON.stringify(report, null, 2) });
}

async function showSettings(pane?: SettingsPane) {
  openSettings(appearance, await invoke<EngineInfo[]>("engines"), (a) => setAppearance(a), pane, updates, {
    models: MODELS, model: claudePrefs.model,
    setModel: async (id) => { await saveClaudePrefs({ model: id }); chat.refreshModel(); },
    hasKey: async () => Boolean(await invoke<string | null>("claude_key")),
    saveKey: (key) => invoke("set_claude_key", { key }),
    openKeys: () => { invoke("open_claude_keys").catch(showError); },
  });
}

/** Settings for assistants: the macOS fields, guarded by a hash of their current values. */
async function agentSettings() {
  const values = {
    font_name: appearance.fontName, font_size: appearance.fontSize, color_scheme: appearance.scheme, line_spacing: appearance.lineHeight,
    package_reading_size: appearance.packageReadingSize, default_engine: appearance.defaultEngine ?? "builtin", project_engine: project?.engine ?? null,
    auto: prefs.auto, show_page_number: appearance.showPageNumber,
    shortcuts: SHORTCUTS.map((s) => ({ command: s.id, ...binding(s.id) })),
  };
  const engines = (await invoke<EngineInfo[]>("engines")).filter((e) => e.available).map((e) => e.id);
  return {
    values,
    choices: { fonts: availableFonts(), font_sizes: { min: FONT_SIZES.min, max: FONT_SIZES.max }, color_schemes: SCHEMES, line_spacings: LINE_SPACINGS, engines },
    settings_sha256: await invoke<string>("sha256_hex", { text: JSON.stringify(values) }),
  };
}

async function agentSetSettings(patch: Record<string, unknown>) {
  const allowed = ["font_name", "font_size", "color_scheme", "line_spacing", "package_reading_size", "default_engine", "project_engine", "auto", "show_page_number"];
  const bad = Object.keys(patch).find((k) => !allowed.includes(k));
  if (bad) throw Object.assign(new Error(`Unknown setting ${bad}`), { code: "INVALID_ARGUMENT" });
  // Checked whole before anything changes.
  const engines = (await invoke<EngineInfo[]>("engines")).filter((e) => e.available).map((e) => e.id);
  const check = (ok: boolean, what: string) => { if (!ok) throw Object.assign(new Error(`Invalid ${what}`), { code: "INVALID_ARGUMENT" }); };
  if ("font_name" in patch) check(availableFonts().includes(String(patch.font_name)), "font_name: not an installed monospaced font");
  if ("font_size" in patch) check(Number.isInteger(patch.font_size) && Number(patch.font_size) >= FONT_SIZES.min && Number(patch.font_size) <= FONT_SIZES.max, "font_size");
  if ("package_reading_size" in patch) check(Number.isInteger(patch.package_reading_size) && Number(patch.package_reading_size) >= FONT_SIZES.min && Number(patch.package_reading_size) <= FONT_SIZES.max, "package_reading_size");
  if ("color_scheme" in patch) check(SCHEMES.includes(String(patch.color_scheme)), "color_scheme");
  if ("line_spacing" in patch) check(LINE_SPACINGS.includes(Number(patch.line_spacing)), "line_spacing");
  for (const k of ["default_engine", "project_engine"]) if (k in patch) check(engines.includes(String(patch[k]) as Engine), `${k}: not installed`);
  for (const k of ["auto", "show_page_number"]) if (k in patch) check(typeof patch[k] === "boolean", k);
  if ("project_engine" in patch && !project) throw Object.assign(new Error("No project is open"), { code: "NO_PROJECT" });
  const next = normalize({
    ...appearance,
    ...("font_name" in patch ? { fontName: String(patch.font_name) } : {}),
    ...("font_size" in patch ? { fontSize: Number(patch.font_size) } : {}),
    ...("color_scheme" in patch ? { scheme: String(patch.color_scheme) } : {}),
    ...("line_spacing" in patch ? { lineHeight: Number(patch.line_spacing) } : {}),
    ...("package_reading_size" in patch ? { packageReadingSize: Number(patch.package_reading_size) } : {}),
    ...("default_engine" in patch ? { defaultEngine: String(patch.default_engine) } : {}),
    ...("show_page_number" in patch ? { showPageNumber: Boolean(patch.show_page_number) } : {}),
  });
  await setAppearance(next);
  if ("auto" in patch) { prefs.auto = Boolean(patch.auto); $<HTMLInputElement>("chk-auto").checked = prefs.auto; }
  if ("project_engine" in patch && patch.project_engine !== project?.engine) {
    project = await invoke<ProjectInfo>("set_engine", { engine: patch.project_engine });
    $<HTMLSelectElement>("sel-engine").value = String(patch.project_engine);
    compile();
  }
  return agentSettings();
}

function wireAgent() {
  startAgent({
    project: () => project,
    sessionId: () => sessionId,
    current: () => current,
    dirty: () => dirty,
    pdfStale: () => pdfStale,
    building: () => building || installing,
    lastBuild: () => lastBuild,
    auto: () => prefs.auto,
    setAuto: (on) => { prefs.auto = on; $<HTMLInputElement>("chk-auto").checked = on; },
    editorText: () => editor.text,
    selection: () => { const m = editor.view.state.selection.main; return { start: m.from, length: m.to - m.from }; },
    replaceInEditor: (changes) => editor.view.dispatch({ changes }),
    insertSymbol: (s, format, from, to) => editor.insertSymbol(s, format, { from, to }),
    filesChanged,
    flush,
    saveProblem: () => saveProblem,
    importing: () => pdfImport.busy,
    importPdf: (pdf, destination) => pdfImport.run(pdf, destination),
    open: async (path, create) => {
      const info = await invoke<ProjectInfo>(create ? "create_project" : "open_project", { path });
      await show(info);
    },
    openFile: (path) => openFile(path),
    viewPdf: (path) => viewProjectPdf(path),
    refresh: () => refreshFiles(),
    compile: () => compile(),
    move: (from, to) => renameTo(from, to),
    setEngine: async (engine) => { project = await invoke<ProjectInfo>("set_engine", { engine }); $<HTMLSelectElement>("sel-engine").value = engine; },
    setMain: (path) => chooseMain(path),
    zoom: (z) => (z === "fit" ? pdf.fit() : pdf.setZoom(z)),
    zoomState: () => pdf.zoomState,
    showLog: (show) => toggleLog(show),
    logVisible: () => !$("log-drawer").classList.contains("hidden"),
    pageHeight: (page) => pdf.pageHeight(page),
    flash: (page, boxes) => { pdf.flash(page, boxes); },
    goToLine: (line) => editor.goToLine(line),
    showSymbols: (show) => { if (show) packagePanel.toggle(false); symbolPanel.toggle(show); },
    showPackages: (show) => packagePanel.toggle(show),
    settings: () => agentSettings(),
    setSettings: (patch) => agentSetSettings(patch),
    showSettings: (pane) => showSettings(pane),
    shortcuts: () => SHORTCUTS.map((s) => ({
      command: s.id, title: s.title, description: s.detail, ...binding(s.id), display: display(binding(s.id)), default_key: s.preset.key, default_modifiers: s.preset.modifiers,
    })),
    setShortcut: (id: string, b: Binding | "default") => (b === "default" ? setShortcut(id, SHORTCUTS.find((s) => s.id === id)!.preset) : setShortcut(id, b)),
    resetShortcuts,
    pdfText: (page) => pdf.text(page),
    pdfPages: (bytes) => PdfView.pageCount(bytes),
    pdfImage: (bytes, page, region) => PdfView.pageImage(bytes, page, region),
    runCommand: (id, from, to) => { editor.runCommand(id, { from, to }); },
  });
}

async function start() {
  // A .tex file or a PDF opened while Bivio runs (double-click, Open with) comes here.
  listen<string>("open-path", (e) => openPath(e.payload));
  listen<string>("install-progress", (e) => { if (!installing) return; status(e.payload, "busy"); packagePanel.say(e.payload); });
  appearance = await loadAppearance();
  applyAppearance(appearance);
  wire();
  wireAgent();
  const selftest = await invoke<string | null>("selftest_path");
  if (selftest) setTimeout(() => (selftest.endsWith("update-test.json") ? updateTest(selftest) : selfTest(selftest)), 0);
  const settings = await invoke<Record<string, unknown>>("app_settings");
  const savedClaude = (settings.claude ?? {}) as Partial<ClaudePrefs>;
  claudePrefs = { model: MODELS.some((m) => m.id === savedClaude.model) ? savedClaude.model! : DEFAULT_MODEL, consented: savedClaude.consented === true };
  updates.start(settings).catch(() => {});
  const startup = await invoke<string | null>("startup_path");
  // A PDF opened with Bivio becomes a project; until then the last one is open.
  const pdfToImport = startup && isPdf(startup) ? startup : null;
  if (pdfToImport) setTimeout(() => pdfImport.start(pdfToImport), 0);
  const target = (pdfToImport ? null : startup) ?? prefs.last;
  if (target) {
    try {
      return show(await invoke<ProjectInfo>("open_project", { path: target }));
    } catch {
      if (target === prefs.last) prefs.last = null;
    }
  }
  $("welcome").classList.remove("hidden");
}

start();
