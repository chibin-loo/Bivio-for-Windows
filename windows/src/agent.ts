// Assistant tools (MCP/server.mjs), carried out in the window so they see the live editor,
// unsaved changes included, as on macOS. Each request arrives as an "agent-request" event and
// its answer goes back with agent_reply. Results and error codes follow the macOS app's.

import { invoke } from "@tauri-apps/api/core";
import { listen } from "@tauri-apps/api/event";
import { search as searchSymbols, imports, catalogSymbol, symbolCount } from "./symbols";
import { COMMAND_IDS, type SymbolFormat } from "./latex";
import { makeBinding, type Binding } from "./shortcuts";
import type { SettingsPane } from "./settings";
import { ImportError, isPdf, type Imported } from "./pdfimport";
import type { PageImage } from "./pdf";

export interface AgentProject { root: string; name: string; main: string | null; engine: string; files: { path: string; isDir: boolean }[] }
export interface AgentBuild {
  success: boolean; cancelled: boolean; summary: string; suggestion: string; seconds: number;
  issues: { file: string; line: number; message: string; severity: string }[]; log: string; reason: unknown; needsDownload: boolean; missing: { name: string; file: string; installable: boolean }[];
}

/** What the window gives the assistant tools. */
export interface AgentContext {
  project(): AgentProject | null;
  sessionId(): string;
  current(): string | null;
  dirty(): boolean;
  pdfStale(): boolean;
  building(): boolean;
  lastBuild(): AgentBuild | null;
  auto(): boolean;
  setAuto(on: boolean): void;
  editorText(): string;
  selection(): { start: number; length: number };
  replaceInEditor(changes: { from: number; to: number; insert: string }[]): void;
  /** Puts a symbol in place of [from, to); returns the text it became there. */
  insertSymbol(s: { command: string; math: boolean; text: boolean }, format: SymbolFormat, from: number, to: number): string;
  /** A file that isn't open in the editor was changed on disk: the PDF is out of date. */
  filesChanged(): void;
  flush(): Promise<boolean>;
  /** Why the last flush returned false. */
  saveProblem(): "conflict" | "failed" | null;
  open(path: string, create: boolean): Promise<void>;
  /** Is a PDF being imported? */
  importing(): boolean;
  importPdf(pdf: string, destination: string): Promise<Imported & { opened: boolean }>;
  openFile(path: string): Promise<boolean>;
  viewPdf(path: string): Promise<void>;
  refresh(): Promise<void>;
  compile(): Promise<AgentBuild | null>;
  move(from: string, to: string): Promise<void>;
  setEngine(engine: string): Promise<void>;
  setMain(path: string): Promise<void>;
  zoom(z: number | "fit"): void;
  zoomState(): { zoom: number; fit: boolean };
  showLog(show: boolean): void;
  logVisible(): boolean;
  pageHeight(page: number): number | null;
  flash(page: number, boxes: Box[]): void;
  goToLine(line: number): void;
  showSymbols(show: boolean): void;
  showPackages(show: boolean): void;
  settings(): Promise<{ settings_sha256: string } & Record<string, unknown>>;
  setSettings(patch: Record<string, unknown>): Promise<unknown>;
  showSettings(pane?: SettingsPane): Promise<void>;
  shortcuts(): ({ command: string } & Record<string, unknown>)[];
  /** Returns why it can't, if another command or the window uses the keys. */
  setShortcut(id: string, b: Binding | "default"): Promise<string | null>;
  resetShortcuts(): Promise<void>;
  pdfText(page?: number): Promise<{ text: string; pages: number }>;
  pdfPages(bytes: ArrayBuffer): Promise<number>;
  pdfImage(bytes: ArrayBuffer, page: number, region?: Box): Promise<PageImage>;
  runCommand(id: string, from: number, to: number): void;
}
interface Box { x: number; y: number; w: number; h: number }

class AgentError extends Error {
  constructor(public code: string, message: string) { super(message); }
}
const fail = (code: string, message: string): never => { throw new AgentError(code, message); };

const TEXT = /\.(tex|ltx|sty|cls|bib|bst|dtx|ins|txt|md|cfg|def|clo|bbx|cbx|lbx|tikz|csv|dat|json|yaml|yml|lua|py|r|m)$/i;
const MAX_SOURCE_BYTES = 2_000_000;
const MAX_LOG = 200_000;
const sha = (text: string) => invoke<string>("sha256_hex", { text });

export type ToolAnswer = { result: unknown; error?: undefined } | { result?: undefined; error: { code: string; message: string } };

// Requests run one at a time, in order, as the macOS app does on its main thread: those from
// assistants over the bridge and those from the Claude panel share one queue.
let queue: Promise<unknown> = Promise.resolve();
let context: AgentContext | null = null;

function enqueue(ctx: AgentContext, method: string, params: Record<string, unknown>): Promise<ToolAnswer> {
  const answer = queue.then(async (): Promise<ToolAnswer> => {
    try {
      return { result: await run(ctx, method, params) };
    } catch (e) {
      return { error: e instanceof AgentError ? { code: e.code, message: e.message } : { code: "APP_ERROR", message: String(e instanceof Error ? e.message : e) } };
    }
  });
  queue = answer.catch(() => {});
  return answer;
}

export function startAgent(ctx: AgentContext) {
  context = ctx;
  listen<{ token: number; method: string; params: Record<string, unknown> }>("agent-request", (event) => {
    const { token, method, params } = event.payload;
    enqueue(ctx, method, params ?? {})
      .then((answer) => invoke("agent_reply", { token, answer }))
      .catch(() => {}); // one answer that can't be sent must not stop the requests after it
  });
}

/** A tool run for the Claude panel, on the open project's session. */
export function panelTool(method: string, params: Record<string, unknown>): Promise<ToolAnswer> {
  if (!context) return Promise.resolve({ error: { code: "APP_ERROR", message: "The tools aren't ready yet." } });
  return enqueue(context, method, { ...params, session_id: context.sessionId() });
}

/** A path from an agent, relative to the project ("/"-separated), or OUTSIDE_PROJECT. */
function relative(ctx: AgentContext, path: unknown): string {
  const p = ctx.project()!;
  let s = String(path ?? "").replace(/\\/g, "/");
  const root = p.root.replace(/\\/g, "/").replace(/\/$/, "");
  const lower = (x: string) => (/^[a-z]:/i.test(root) ? x.toLowerCase() : x);
  if (/^([a-z]:)?\//i.test(s)) {
    if (!lower(s).startsWith(lower(root) + "/")) fail("OUTSIDE_PROJECT", "That path is outside the open project.");
    s = s.slice(root.length + 1);
  }
  const parts = s.split("/").filter((x) => x && x !== ".");
  if (parts.some((x) => x === "..") || /^\.(bivio|folio|workbench)$/i.test(parts[0] ?? "")) fail("OUTSIDE_PROJECT", "That path is outside the open project.");
  if (!parts.length) fail("INVALID_ARGUMENT", "A file path is needed.");
  return parts.join("/");
}

/** Errors from the app's own commands, in the agent's codes. */
async function call<T>(cmd: string, args: Record<string, unknown>): Promise<T> {
  try {
    return await invoke<T>(cmd, args);
  } catch (e) {
    const m = String(e);
    if (/outside the project|isn't a path inside|Project data/i.test(m)) fail("OUTSIDE_PROJECT", m);
    if (/isn't UTF-8|too large to edit/i.test(m)) fail("NOT_TEXT", m);
    if (/No such file|cannot find|not found|no longer there/i.test(m)) fail("NOT_FOUND", m);
    if (m.startsWith("DISK_CONFLICT")) fail("DISK_CONFLICT", m.replace(/^DISK_CONFLICT: /, ""));
    if (/already there/i.test(m)) fail("ALREADY_EXISTS", m);
    fail("APP_ERROR", m);
    throw e;
  }
}

async function liveText(ctx: AgentContext, path: string) {
  if (path === ctx.current()) return { text: ctx.editorText(), source: "editor" as const };
  if (!TEXT.test(path)) fail("NOT_TEXT", "That file isn't a text source file.");
  const file = await call<{ text: string }>("read_file", { path });
  return { text: file.text, source: "disk" as const };
}

function buildResult(b: AgentBuild | null, pdf: string | null) {
  if (!b) return { success: false, summary: "No build yet." };
  return {
    success: b.success, cancelled: b.cancelled, summary: b.summary, suggestion: b.suggestion, reason: b.reason, seconds: b.seconds,
    issues: b.issues.slice(0, 500), pdf_path: b.success ? pdf : null, missing_packages: b.needsDownload
      ? [{ name: "files the built-in compiler hasn't downloaded yet (the user can click Download in the app)", file: "", installable: true }]
      : b.missing.map(({ name, file, installable }) => ({ name, file, installable })),
  };
}

async function state(ctx: AgentContext) {
  const p = ctx.project();
  const engines = await invoke<{ id: string; available: boolean }[]>("engines");
  const b = ctx.lastBuild();
  const sel = ctx.selection();
  return {
    session_id: ctx.sessionId(), project_path: p?.root ?? null, project_name: p?.name ?? null, main_document: p?.main ?? null,
    open_file: ctx.current(), dirty: ctx.dirty(), sha256: ctx.current() ? await sha(ctx.editorText()) : null,
    selection: { start_utf16: sel.start, length_utf16: sel.length }, engine: p?.engine ?? null, engines: engines.filter((e) => e.available).map((e) => e.id),
    auto: ctx.auto(), building: ctx.building(), importing_pdf: ctx.importing(), last_build: b ? { success: b.success, summary: b.summary, seconds: b.seconds } : null,
    pdf_path: await invoke<string | null>("build_pdf_path"), pdf_current: Boolean(b?.success) && !ctx.pdfStale() && !ctx.dirty(),
    pdf_zoom: ctx.zoomState().zoom, pdf_fit: ctx.zoomState().fit, build_log_visible: ctx.logVisible(), platform: "windows",
  };
}

/** Saves the open file, or fails: what comes next would lose the user's edits or miss them. */
async function saved(ctx: AgentContext) {
  if (await ctx.flush()) return;
  if (ctx.saveProblem() === "conflict") fail("DISK_CONFLICT", "The open file was changed on disk by another program since it was opened; saving would overwrite that change. The user can choose in Bivio which version to keep.");
  fail("SAVE_FAILED", "The open file's latest edits couldn't be saved, so nothing else was done.");
}

async function openInEditor(ctx: AgentContext, path: string) {
  await saved(ctx);
  if (!(await ctx.openFile(path))) fail("APP_ERROR", "The file couldn't be opened.");
}

async function compileNow(ctx: AgentContext) {
  await saved(ctx);
  while (ctx.building()) await new Promise((r) => setTimeout(r, 50));
  return ctx.compile();
}

async function checkSettings(ctx: AgentContext, params: Record<string, unknown>) {
  if (params.expected_settings_sha256 !== (await ctx.settings()).settings_sha256) fail("SETTINGS_CONFLICT", "Settings changed since they were read. Call get_settings again.");
}

function symbolInfo(i: number) {
  const s = catalogSymbol(i);
  return { id: s.id, command: s.command, package: s.package, imports: imports(s), font_encoding: s.fontenc, math: s.math, text: s.text, has_handwriting_examples: s.samples > 0 };
}

async function run(ctx: AgentContext, method: string, params: Record<string, unknown>): Promise<unknown> {
  const unsessioned = ["get_state", "open_project", "create_project", "import_pdf"];
  if (!unsessioned.includes(method)) {
    if (!ctx.project()) fail("NO_PROJECT", "No project is open. Use open_project first.");
    if (params.session_id !== ctx.sessionId()) fail("STALE_SESSION", "session_id doesn't match the open project. Call get_state again.");
  }
  switch (method) {
    case "get_state":
      return state(ctx);
    case "open_project":
    case "create_project":
      if (ctx.project()) await saved(ctx);
      await ctx.open(String(params.path ?? ""), method === "create_project");
      return state(ctx);
    case "import_pdf": {
      const pdf = String(params.pdf_path ?? ""), destination = String(params.project_path ?? "");
      if (![pdf, destination].every((p) => /^([a-z]:[\\/]|\\\\[^\\])/i.test(p))) fail("INVALID_ARGUMENT", "pdf_path and project_path must be absolute paths.");
      if (!isPdf(pdf)) fail("INVALID_PDF", "pdf_path must name a .pdf file.");
      if (ctx.project()) await saved(ctx);
      try {
        const made = await ctx.importPdf(pdf, destination);
        return { project_path: made.project, opened: made.opened, report: made.report, warnings: made.warnings, state: await state(ctx) };
      } catch (e) {
        if (e instanceof ImportError) fail(e.code, e.message);
        throw e;
      }
    }
    case "list_files": {
      const p = ctx.project()!;
      return { files: p.files.map((f) => ({ path: f.path, type: f.isDir ? "folder" : "file", editable: !f.isDir && TEXT.test(f.path), main: f.path === p.main, open: f.path === ctx.current() })) };
    }
    case "read_file": {
      const path = params.path === undefined ? ctx.current() ?? fail("NO_FILE", "No file is open.") : relative(ctx, params.path);
      const { text, source } = await liveText(ctx, path);
      return { path, text, sha256: await sha(text), source, dirty: source === "editor" && ctx.dirty() };
    }
    case "open_file": {
      const path = relative(ctx, params.path);
      if (/\.pdf$/i.test(path)) await ctx.viewPdf(path);
      else if (TEXT.test(path)) await openInEditor(ctx, path);
      else fail("NOT_TEXT", "Only source files and PDFs open in the app.");
      return { path };
    }
    case "apply_edit": {
      const path = params.path === undefined ? ctx.current() ?? fail("NO_FILE", "No file is open.") : relative(ctx, params.path);
      const { text, source } = await liveText(ctx, path);
      if ((await sha(text)) !== params.expected_sha256) fail("CONTENT_CONFLICT", "The file changed since it was read. Read it again.");
      const edits = ((params.edits as { start_utf16: number; length_utf16: number; text: string }[]) ?? []).map((e) => ({ from: e.start_utf16, to: e.start_utf16 + e.length_utf16, insert: String(e.text ?? "") }));
      for (const e of edits) if (!(Number.isInteger(e.from) && e.from >= 0 && e.to >= e.from && e.to <= text.length)) fail("INVALID_RANGE", "An edit is outside the text.");
      const sorted = [...edits].sort((a, b) => a.from - b.from);
      for (let i = 1; i < sorted.length; i++) if (sorted[i].from < sorted[i - 1].to) fail("OVERLAPPING_EDITS", "Edits overlap.");
      let next = text;
      for (const e of [...sorted].reverse()) next = next.slice(0, e.from) + e.insert + next.slice(e.to);
      if (new TextEncoder().encode(next).length > MAX_SOURCE_BYTES) fail("TOO_LARGE", "The result would be larger than 2 MB.");
      if (source === "editor") ctx.replaceInEditor(sorted);
      else {
        await call("write_file", { path, text: next, base: text });
        ctx.filesChanged();
      }
      return { path, sha256: await sha(next), source, dirty: source === "editor" ? ctx.dirty() : false };
    }
    case "save_file": {
      const path = ctx.current() ?? fail("NO_FILE", "No file is open.");
      await saved(ctx);
      return { path, saved: true };
    }
    case "create_file": {
      const path = relative(ctx, params.path);
      const text = String(params.text ?? "");
      if (new TextEncoder().encode(text).length > MAX_SOURCE_BYTES) fail("TOO_LARGE", "The text is larger than 2 MB.");
      await call("create_entry", { path, folder: false });
      if (text) await call("write_file", { path, text });
      ctx.filesChanged();
      await ctx.refresh();
      return { path };
    }
    case "compile":
      return buildResult(await compileNow(ctx), await invoke<string | null>("build_pdf_path"));
    case "cancel_build":
      await invoke("cancel_build");
      return { cancelled: ctx.building() };
    case "get_build_log": {
      const b = ctx.lastBuild();
      return { ...buildResult(b, null), log: (b?.log ?? "").slice(-MAX_LOG) };
    }
    case "export_pdf": {
      let b = ctx.lastBuild();
      if (!b?.success || ctx.dirty() || ctx.pdfStale()) b = await compileNow(ctx);
      if (!b?.success) fail("BUILD_FAILED", b?.summary ?? "The document couldn't be compiled.");
      return { path: await call<string>("export_pdf", {}) };
    }
    case "rename_file": {
      await saved(ctx);
      const path = relative(ctx, params.path);
      const name = String(params.new_name ?? "");
      if (!name || /[\\/]/.test(name)) fail("INVALID_ARGUMENT", "new_name is a file name, without folders.");
      const parent = path.split("/").slice(0, -1).join("/");
      const to = parent ? `${parent}/${name}` : name;
      try { await ctx.move(path, to); } catch (e) { fail("APP_ERROR", String(e)); }
      return { path: to };
    }
    case "duplicate_file": {
      const path = await call<string>("duplicate_entry", { path: relative(ctx, params.path) });
      await ctx.refresh();
      return { path };
    }
    case "set_main_document": {
      const path = relative(ctx, params.path);
      if (!/\.tex$/i.test(path)) fail("INVALID_ARGUMENT", "The main document must be a .tex file.");
      await ctx.setMain(path);
      return { main_document: path, build: buildResult(await compileNow(ctx), await invoke<string | null>("build_pdf_path")) };
    }
    case "set_options": {
      if (typeof params.auto === "boolean") ctx.setAuto(params.auto);
      if (typeof params.engine === "string") {
        const engines = await invoke<{ id: string; available: boolean }[]>("engines");
        if (!engines.some((e) => e.id === params.engine && e.available)) fail("ENGINE_UNAVAILABLE", `${params.engine} isn't installed on this computer.`);
        await ctx.setEngine(params.engine);
      }
      if (params.pdf_zoom !== undefined) ctx.zoom(params.pdf_zoom === "fit" ? "fit" : Number(params.pdf_zoom));
      if (typeof params.build_log === "boolean") ctx.showLog(params.build_log);
      const z = ctx.zoomState();
      return { auto: ctx.auto(), engine: ctx.project()!.engine, pdf_zoom: z.zoom, pdf_fit: z.fit, build_log_visible: ctx.logVisible() };
    }
    case "jump_to_pdf": {
      const path = params.path === undefined ? ctx.current() ?? fail("NO_FILE", "No file is open.") : relative(ctx, params.path);
      if (ctx.dirty() || ctx.pdfStale() || !ctx.lastBuild()?.success) {
        const b = await compileNow(ctx);
        if (!b?.success) fail("BUILD_FAILED", b?.summary ?? "The document couldn't be compiled.");
      }
      const hit = await invoke<{ page: number; boxes: Box[] } | null>("sync_forward", { path, line: Number(params.line) });
      if (!hit) fail("NOT_FOUND", "That line isn't in the PDF.");
      ctx.flash(hit!.page, hit!.boxes);
      const b = hit!.boxes[0];
      const height = ctx.pageHeight(hit!.page);
      // PDF points from the page's bottom-left corner, as on macOS.
      return { page: hit!.page, x: b.x, y: height !== null ? height - (b.y + b.h) : null, width: b.w, height: b.h };
    }
    case "jump_to_source": {
      const page = Number(params.page);
      const height = ctx.pageHeight(page) ?? fail("NOT_FOUND", "That page isn't in the PDF.");
      const spot = await invoke<{ path: string; line: number } | null>("sync_inverse", { page, x: Number(params.x), y: height - Number(params.y) });
      if (!spot) fail("NOT_FOUND", "No source line for that point.");
      if (spot!.path !== ctx.current()) await openInEditor(ctx, spot!.path);
      ctx.goToLine(spot!.line);
      return { path: spot!.path, line: spot!.line };
    }
    case "search_symbols": {
      const limit = Math.min(Number(params.limit ?? 20), 100);
      return { symbols: searchSymbols(String(params.query ?? ""), limit).map(symbolInfo), total: symbolCount() };
    }
    case "recognize_symbol": {
      const limit = Math.min(Number(params.limit ?? 10), 50);
      const found = await invoke<number[]>("recognize_symbol", { strokes: params.strokes });
      return { matches: found.slice(0, limit).map((i, rank) => ({ rank: rank + 1, ...symbolInfo(i) })) };
    }
    case "insert_symbol": {
      const path = ctx.current() ?? fail("NO_FILE", "No file is open.");
      const text = ctx.editorText();
      if ((await sha(text)) !== params.expected_sha256) fail("CONTENT_CONFLICT", "The file changed since it was read. Read it again.");
      const from = Number(params.start_utf16), to = from + Number(params.length_utf16);
      if (!(from >= 0 && to >= from && to <= text.length)) fail("INVALID_RANGE", "The selection is outside the text.");
      const i = [...Array(symbolCount()).keys()].find((k) => catalogSymbol(k).id === params.symbol_id);
      if (i === undefined) fail("NOT_FOUND", "No symbol has that id.");
      const s = catalogSymbol(i!);
      const inserted = ctx.insertSymbol(s, (params.format ?? "automatic") as SymbolFormat, from, to);
      return { path, inserted, imports: imports(s), sha256: await sha(ctx.editorText()) };
    }
    case "search_packages": {
      const limit = Math.min(Math.max(Number(params.limit ?? 20), 1), 100);
      return invoke("search_packages", { query: String(params.query ?? ""), topic: params.topic ?? null, limit });
    }
    case "get_package":
      try { return await invoke("get_package", { name: String(params.name ?? "") }); } catch (e) { return fail("NOT_FOUND", String(e).replace(/^NOT_FOUND: /, "")); }
    case "get_settings":
      return ctx.settings();
    case "list_shortcuts":
      return { shortcuts: ctx.shortcuts(), settings_sha256: (await ctx.settings()).settings_sha256 };
    case "set_shortcut": {
      await checkSettings(ctx, params);
      const id = String(params.command ?? "");
      if (id !== "all" && !ctx.shortcuts().some((s) => s.command === id)) fail("INVALID_ARGUMENT", "Unknown shortcut command.");
      let problem: string | null = null;
      if (params.reset_to_default === true) {
        if (params.key !== undefined || params.modifiers !== undefined) fail("INVALID_ARGUMENT", "Reset does not take a binding.");
        if (id === "all") await ctx.resetShortcuts();
        else problem = await ctx.setShortcut(id, "default");
      } else {
        if (id === "all") fail("INVALID_ARGUMENT", "command all only supports reset_to_default.");
        if (typeof params.key !== "string" || !Array.isArray(params.modifiers)) fail("INVALID_ARGUMENT", "Provide key and modifiers, or reset_to_default.");
        const b = makeBinding(params.key as string, params.modifiers as string[]);
        if (typeof b === "string") return fail("INVALID_ARGUMENT", b);
        problem = await ctx.setShortcut(id, b);
      }
      if (problem) fail("SHORTCUT_CONFLICT", problem);
      return ctx.settings();
    }
    case "set_settings": {
      await checkSettings(ctx, params);
      const patch = (params.settings ?? {}) as Record<string, unknown>;
      if (!Object.keys(patch).length) fail("INVALID_ARGUMENT", "Provide a nonempty settings patch.");
      try {
        return await ctx.setSettings(patch);
      } catch (e) {
        return fail((e as { code?: string }).code ?? "APP_ERROR", String((e as Error).message ?? e));
      }
    }
    case "get_pdf_text": {
      const page = params.page === undefined ? undefined : Number(params.page);
      const { text, pages } = await ctx.pdfText(page);
      if (page !== undefined && (page < 1 || page > pages)) fail("INVALID_RANGE", `The PDF has ${pages} pages.`);
      return { text, pages, page: page ?? null, pdf_current: Boolean(ctx.lastBuild()?.success) && !ctx.pdfStale() && !ctx.dirty() };
    }
    case "get_pdf_image": {
      const page = params.page === undefined ? 1 : Number(params.page);
      const path = params.path === undefined ? null : relative(ctx, params.path);
      if (path !== null && !/\.pdf$/i.test(path)) fail("INVALID_ARGUMENT", "Only a PDF can be shown as an image.");
      let bytes: ArrayBuffer;
      try {
        bytes = await invoke<ArrayBuffer>(path === null ? "pdf_bytes" : "project_file_bytes", path === null ? {} : { path });
      } catch {
        return fail("NOT_FOUND", path === null ? "There is no PDF yet: compile the document first." : `${path} can't be read.`);
      }
      const r = params.region as { x: number; y: number; width: number; height: number } | undefined;
      if (r && ![r.x, r.y, r.width, r.height].every(Number.isFinite)) fail("INVALID_ARGUMENT", "A region needs x, y, width and height in PDF points.");
      let shot: PageImage;
      try {
        shot = await ctx.pdfImage(bytes, page, r ? { x: r.x, y: r.y, w: r.width, h: r.height } : undefined);
      } catch {
        return fail("INVALID_PDF", `${path ?? "The PDF"} isn't a readable PDF.`);
      }
      if (!shot.image) fail("INVALID_RANGE", shot.outside ? "That region is outside the page." : `The PDF has ${shot.pages} pages.`);
      const g = shot.region!;
      return {
        image_base64: shot.image, mime_type: "image/png", pdf: path ?? "build", page, pages: shot.pages,
        page_width: shot.pageWidth, page_height: shot.pageHeight, region: { x: g.x, y: g.y, width: g.w, height: g.h },
        width_px: shot.width, height_px: shot.height, pixels_per_point: shot.scale,
        pdf_current: path === null ? Boolean(ctx.lastBuild()?.success) && !ctx.pdfStale() && !ctx.dirty() : null,
      };
    }
    case "get_file_info": {
      const path = relative(ctx, params.path);
      const info = await call<Record<string, unknown>>("file_info", { path });
      if (/\.pdf$/i.test(path)) {
        try { info.pages = await ctx.pdfPages(await invoke<ArrayBuffer>("project_file_bytes", { path })); } catch { /* not a readable PDF */ }
      }
      return info;
    }
    case "open_external":
      try { await invoke("open_external", { path: relative(ctx, params.path) }); } catch (e) {
        const m = String(e);
        return fail(m.startsWith("NOT_OPENABLE") ? "NOT_OPENABLE" : "APP_ERROR", m.replace(/^NOT_OPENABLE: /, ""));
      }
      return { opened: true };
    case "execute_latex_command": {
      const id = String(params.command ?? "");
      if (!COMMAND_IDS.includes(id)) fail("INVALID_ARGUMENT", "Unknown command.");
      const path = ctx.current() ?? fail("NO_FILE", "No file is open.");
      if (!/\.tex$/i.test(path)) fail("NOT_TEXT", "Formatting commands work in .tex files.");
      const text = ctx.editorText();
      if ((await sha(text)) !== params.expected_sha256) fail("CONTENT_CONFLICT", "The file changed since it was read. Read it again.");
      const from = Number(params.start_utf16), to = from + Number(params.length_utf16);
      if (!(from >= 0 && to >= from && to <= text.length)) fail("INVALID_RANGE", "The selection is outside the text.");
      ctx.runCommand(id, from, to);
      return { path, command: id, sha256: await sha(ctx.editorText()), selection: ctx.selection() };
    }
    case "reveal_file":
      await call("reveal", { path: relative(ctx, params.path) });
      return { revealed: true };
    case "activate_view": {
      if (params.view === "symbols") ctx.showSymbols(true);
      else if (params.view === "packages") { ctx.showSymbols(false); ctx.showPackages(true); }
      else if (params.view === "editor") { ctx.showSymbols(false); ctx.showPackages(false); }
      else if (params.view === "settings") {
        const pane = (params.pane ?? "editor") as SettingsPane;
        if (!["editor", "compilation", "shortcuts"].includes(pane)) fail("INVALID_ARGUMENT", "Unknown settings pane.");
        await ctx.showSettings(pane);
        return { view: params.view, settings_pane: pane };
      }
      else fail("UNSUPPORTED", `The ${params.view} view isn't in Bivio for Windows yet.`);
      return { view: params.view };
    }
    default:
      return fail("UNSUPPORTED", `${method} isn't available in Bivio for Windows yet.`);
  }
}
