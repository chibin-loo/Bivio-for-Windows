// Settings, as on macOS (EditorSettings.swift): editor font, size, color scheme and line
// spacing, the default compiler and the page badge. Kept in settings.json by the app.

import { invoke } from "@tauri-apps/api/core";
import { loadShortcuts, resetShortcuts, shortcutList } from "./shortcuts";

export interface Appearance {
  fontName: string;
  fontSize: number;
  scheme: string;
  lineHeight: number;
  packageReadingSize: number;
  showPageNumber: boolean;
  defaultEngine: string | null;
}

export const SCHEMES = ["System", "Light", "Dark", "Solarized Light", "Solarized Dark"];
export const LINE_SPACINGS = [1, 1.25, 1.5, 2];
export const FONT_SIZES = { min: 10, max: 32 };
/** Monospaced fonts Windows has (and a few common ones); "System Monospaced" is Cascadia/Consolas. */
const CANDIDATE_FONTS = ["Cascadia Mono", "Cascadia Code", "Consolas", "Courier New", "Lucida Console", "JetBrains Mono", "Fira Code", "Source Code Pro", "DejaVu Sans Mono", "Ubuntu Mono"];

export const DEFAULTS: Appearance = { fontName: "System Monospaced", fontSize: 13, scheme: "System", lineHeight: 1, packageReadingSize: 14, showPageNumber: true, defaultEngine: null };

/** Fonts installed here: a font is there if text in it measures differently from the fallback. */
export function availableFonts(): string[] {
  const ctx = document.createElement("canvas").getContext("2d")!;
  const sample = "mmmmmmmmmmlli10OO";
  const width = (font: string) => { ctx.font = `20px ${font}`; return ctx.measureText(sample).width; };
  const base = [width("monospace"), width("serif")];
  return ["System Monospaced", ...CANDIDATE_FONTS.filter((f) => width(`"${f}", monospace`) !== base[0] || width(`"${f}", serif`) !== base[1])];
}

export async function loadAppearance(): Promise<Appearance> {
  const all = await invoke<Record<string, unknown>>("app_settings");
  loadShortcuts(all);
  const saved = (all.appearance ?? {}) as Partial<Appearance>;
  return normalize({ ...DEFAULTS, ...saved, defaultEngine: (all.defaultEngine as string) ?? null });
}

export function normalize(a: Appearance): Appearance {
  return {
    ...a,
    fontSize: Number.isFinite(a.fontSize) ? Math.min(FONT_SIZES.max, Math.max(FONT_SIZES.min, Math.round(a.fontSize))) : DEFAULTS.fontSize,
    lineHeight: LINE_SPACINGS.includes(a.lineHeight) ? a.lineHeight : 1,
    scheme: SCHEMES.includes(a.scheme) ? a.scheme : "System",
    packageReadingSize: Number.isFinite(a.packageReadingSize) ? Math.min(FONT_SIZES.max, Math.max(FONT_SIZES.min, Math.round(a.packageReadingSize))) : DEFAULTS.packageReadingSize,
  };
}

export async function saveAppearance(a: Appearance) {
  const { defaultEngine, ...appearance } = a;
  await invoke("save_app_settings", { patch: { appearance, defaultEngine } });
}

const dark = window.matchMedia("(prefers-color-scheme: dark)");
let current: Appearance = DEFAULTS;

/** Applies an appearance to the whole window. */
export function applyAppearance(a: Appearance) {
  current = a;
  const root = document.documentElement;
  const scheme = a.scheme === "System" ? (dark.matches ? "Dark" : "Light") : a.scheme;
  root.dataset.scheme = scheme.toLowerCase().replace(" ", "-");
  root.style.setProperty("--ed-font", a.fontName === "System Monospaced" ? `"Cascadia Mono", Consolas, "DejaVu Sans Mono", monospace` : `"${a.fontName}", monospace`);
  root.style.setProperty("--ed-size", `${a.fontSize}px`);
  root.style.setProperty("--pkg-size", `${a.packageReadingSize}px`);
  root.style.setProperty("--ed-line", String(1.35 * a.lineHeight));
  document.getElementById("page-badge")?.classList.toggle("hidden", !a.showPageNumber);
}
dark.addEventListener("change", () => applyAppearance(current));

/** The Updates section: what Settings shows and does about new versions. */
export interface UpdateSettings { version: string; enabled: boolean; automatic: boolean; setAutomatic(on: boolean): Promise<void>; check(): Promise<string> }

/** The Claude section: the chat panel's model and API key. */
export interface ClaudeSettings {
  models: readonly { id: string; name: string }[]; model: string; setModel(id: string): Promise<void>;
  hasKey(): Promise<boolean>; saveKey(key: string | null): Promise<void>; openKeys(): void;
}

export type SettingsPane = "editor" | "compilation" | "shortcuts" | "claude";
let closeOpen: (() => void) | null = null;

/** The Settings dialog, scrolled to a section. Changes apply as they're made, and are saved. */
export function openSettings(a: Appearance, engines: { id: string; title: string; available: boolean }[], onChange: (a: Appearance) => void, pane: SettingsPane = "editor", updates?: UpdateSettings, claude?: ClaudeSettings) {
  closeOpen?.();
  const overlay = document.createElement("div");
  overlay.id = "settings-dialog";
  const card = document.createElement("div");
  card.className = "settings-card";
  card.setAttribute("role", "dialog");
  card.setAttribute("aria-label", "Settings");
  overlay.append(card);
  const options = (values: (string | number)[], label = (v: string | number) => String(v)) => values.map((v) => `<option value="${v}">${label(v)}</option>`).join("");
  card.innerHTML = `
    <h2>Settings</h2>
    <h3 id="pane-editor">Editor</h3>
    <div class="settings-row"><label for="set-font">Font</label><select id="set-font">${options(availableFonts())}</select></div>
    <div class="settings-row"><label for="set-size">Text size</label><select id="set-size">${options(Array.from({ length: FONT_SIZES.max - FONT_SIZES.min + 1 }, (_, i) => i + FONT_SIZES.min), (v) => `${v} pt`)}</select></div>
    <div class="settings-row"><label for="set-scheme">Color scheme</label><select id="set-scheme">${options(SCHEMES)}</select></div>
    <div class="settings-row"><label for="set-spacing">Line spacing</label><select id="set-spacing">${options(LINE_SPACINGS, (v) => Number(v).toFixed(v === 1.25 ? 2 : 1))}</select></div>
    <div class="settings-row"><label for="set-reading">Package descriptions</label><select id="set-reading">${options(Array.from({ length: FONT_SIZES.max - FONT_SIZES.min + 1 }, (_, i) => i + FONT_SIZES.min), (v) => `${v} pt`)}</select></div>
    <div class="settings-preview"><span class="p-com">% Preview</span>\n<span class="p-cmd">\\section</span>{Your next idea}\nEnergy: <span class="p-math">$E = mc^2$</span></div>
    <h3 id="pane-compilation">Compiling</h3>
    <div class="settings-row"><label for="set-engine">Default compiler</label><select id="set-engine"><option value="">Automatic</option>${engines.filter((e) => e.available).map((e) => `<option value="${e.id}">${e.title}</option>`).join("")}</select></div>
    <h3>Preview</h3>
    <div class="settings-row"><label for="set-page">Page number</label><label class="check"><input type="checkbox" id="set-page" /> Show the page you're on</label></div>
    <h3 id="pane-shortcuts">Keyboard shortcuts</h3>
    <p class="settings-note">Click a shortcut to change it.</p>
    <div id="shortcut-list"></div>
    <div class="shortcut-foot"><span id="shortcut-message" role="status"></span><button id="shortcut-reset">Restore default shortcuts</button></div>
    ${claude ? `<h3 id="pane-claude">Claude</h3>
    <div class="settings-row"><label for="set-claude-model">Model</label><select id="set-claude-model">${claude.models.map((m) => `<option value="${m.id}">${m.name}</option>`).join("")}</select></div>
    <div class="settings-row"><label for="set-claude-key">API key</label><div class="key-row"><input type="password" id="set-claude-key" autocomplete="off" spellcheck="false" placeholder="sk-ant-…" /><button id="claude-key-save">Save</button><button id="claude-key-remove">Remove</button></div></div>
    <p class="settings-note" id="claude-key-message" role="status"></p>
    <p class="settings-note">The Claude panel uses an API key from the Claude Console, billed for what you use; a Claude.ai subscription doesn't include it. Windows Credential Manager keeps the key. <button class="link" id="claude-keys">Get a key</button></p>` : ""}
    ${updates ? `<h3>Updates</h3>
    ${updates.enabled ? `<div class="settings-row"><label for="set-updates">New versions</label><label class="check"><input type="checkbox" id="set-updates" /> Check when Bivio starts</label></div>` : ""}
    <div class="shortcut-foot"><span id="update-message" role="status"></span>${updates.enabled ? `<button id="update-check">Check now</button>` : ""}</div>` : ""}
    <div class="settings-actions"><button class="primary" id="set-done">Done</button></div>`;
  document.body.append(overlay);
  const $ = <T extends HTMLElement>(id: string) => card.querySelector(`#${id}`) as T;
  $<HTMLSelectElement>("set-font").value = a.fontName;
  $<HTMLSelectElement>("set-size").value = String(a.fontSize);
  $<HTMLSelectElement>("set-scheme").value = a.scheme;
  $<HTMLSelectElement>("set-spacing").value = String(a.lineHeight);
  $<HTMLSelectElement>("set-reading").value = String(a.packageReadingSize);
  $<HTMLSelectElement>("set-engine").value = a.defaultEngine ?? "";
  $<HTMLInputElement>("set-page").checked = a.showPageNumber;
  const read = (): Appearance => normalize({
    ...a,
    fontName: $<HTMLSelectElement>("set-font").value,
    fontSize: Number($<HTMLSelectElement>("set-size").value),
    scheme: $<HTMLSelectElement>("set-scheme").value,
    lineHeight: Number($<HTMLSelectElement>("set-spacing").value),
    packageReadingSize: Number($<HTMLSelectElement>("set-reading").value),
    defaultEngine: $<HTMLSelectElement>("set-engine").value || null,
    showPageNumber: $<HTMLInputElement>("set-page").checked,
  });
  if (updates) {
    const said = $("update-message");
    said.textContent = `This is Bivio for Windows ${updates.version}.${updates.enabled ? "" : " This build doesn't update itself."}`;
    if (updates.enabled) {
      const automatic = $<HTMLInputElement>("set-updates"), now = $<HTMLButtonElement>("update-check");
      automatic.checked = updates.automatic;
      automatic.onchange = () => updates.setAutomatic(automatic.checked).catch((e) => { said.textContent = `That couldn't be saved: ${e}`; });
      now.onclick = async () => {
        now.disabled = true;
        said.textContent = "Checking…";
        said.textContent = await updates.check().catch(String);
        now.disabled = false;
      };
    }
  }
  if (claude) {
    const model = $<HTMLSelectElement>("set-claude-model"), field = $<HTMLInputElement>("set-claude-key"), said = $("claude-key-message");
    model.value = claude.model;
    model.onchange = () => claude.setModel(model.value).catch((e) => { said.textContent = `That couldn't be saved: ${e}`; });
    const show = () => claude.hasKey().then((has) => { said.textContent = has ? "A key is saved." : "No key is saved yet."; }, (e) => { said.textContent = String(e); });
    show();
    const save = (key: string | null) => claude.saveKey(key).then(() => { field.value = ""; return show(); }, (e) => { said.textContent = String(e); });
    $<HTMLButtonElement>("claude-key-save").onclick = () => { if (field.value.trim()) save(field.value); };
    field.onkeydown = (e) => { if (e.key === "Enter" && field.value.trim()) save(field.value); };
    $<HTMLButtonElement>("claude-key-remove").onclick = () => save(null);
    $<HTMLButtonElement>("claude-keys").onclick = () => claude.openKeys();
  }
  card.querySelectorAll("select:not(#set-claude-model), input:not(#set-updates):not(#set-claude-key)").forEach((c) => c.addEventListener("change", () => { a = read(); onChange(a); }));
  const message = $("shortcut-message");
  const stopShortcuts = shortcutList($("shortcut-list"), message);
  $<HTMLButtonElement>("shortcut-reset").onclick = () => resetShortcuts().then(() => { message.textContent = ""; }, (e) => { message.textContent = `The shortcuts couldn't be saved: ${e}`; });
  const close = () => { stopShortcuts(); overlay.remove(); closeOpen = null; };
  closeOpen = close;
  $<HTMLButtonElement>("set-done").onclick = close;
  overlay.onclick = (e) => { if (e.target === overlay) close(); };
  overlay.onkeydown = (e) => { if (e.key === "Escape") close(); };
  ($<HTMLElement>({ editor: "set-font", compilation: "set-engine", shortcuts: "shortcut-list button", claude: "set-claude-key" }[pane]) ?? $<HTMLElement>("set-font")).focus({ preventScroll: true });
  if (pane !== "editor") card.querySelector(`#pane-${pane}`)?.scrollIntoView({ block: "start" });
}
