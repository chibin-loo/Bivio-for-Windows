// Keyboard shortcuts the user can change (Shortcuts.swift): the same commands and rules as on
// macOS, with Ctrl for Command and Alt for Option. Kept in settings.json, changes only.

import { invoke } from "@tauri-apps/api/core";

export type Modifier = "control" | "option" | "shift";
/** A lowercase ASCII key ("\r" for Enter) and its modifiers, in MODIFIERS' order. No key: not assigned. */
export interface Binding { key: string; modifiers: Modifier[] }
export interface Shortcut { id: string; title: string; detail: string; preset: Binding }

const MODIFIERS: Modifier[] = ["control", "option", "shift"];
const NONE: Binding = { key: "", modifiers: [] };
const ctrl = (key: string, ...more: Modifier[]): Binding => ({ key, modifiers: MODIFIERS.filter((m) => m === "control" || more.includes(m)) });

export const SHORTCUTS: Shortcut[] = [
  { id: "compile", title: "Compile", detail: "Save and compile the project", preset: ctrl("\r") },
  { id: "bold", title: "Bold", detail: "\\textbf{selection}", preset: ctrl("b") },
  { id: "italic", title: "Italic", detail: "\\textit{selection}", preset: ctrl("i") },
  { id: "comment", title: "Toggle Comment", detail: "Comment or uncomment selected lines", preset: ctrl("/") },
  { id: "section", title: "Section", detail: "\\section{title}", preset: NONE },
  { id: "equation", title: "Equation", detail: "\\begin{equation} … \\end{equation}", preset: NONE },
  { id: "figure", title: "Figure", detail: "Figure with caption", preset: NONE },
  { id: "list", title: "Itemized List", detail: "\\begin{itemize} … \\end{itemize}", preset: NONE },
  { id: "table", title: "Table", detail: "Two-column tabular environment", preset: NONE },
  { id: "math", title: "Inline Math", detail: "\\(selection\\)", preset: NONE },
  { id: "fraction", title: "Fraction", detail: "\\frac{numerator}{denominator}", preset: NONE },
  { id: "reference", title: "Reference", detail: "\\ref{label}", preset: NONE },
];

/** Shortcuts that stay as they are: the window's own (main.ts) and the editing keys everyone knows. */
const FIXED: [Binding, string][] = [
  [ctrl("s"), "Save"], [ctrl("o"), "Open Project"], [ctrl("o", "shift"), "Open TeX File"], [ctrl("n"), "New Project"], [ctrl("e"), "Export PDF"],
  [ctrl("j"), "Show in PDF"], [ctrl(","), "Settings"], [ctrl("s", "shift"), "Symbols"], [ctrl("p", "shift"), "Packages"],
  [ctrl("="), "Zoom In"], [ctrl("+"), "Zoom In"], [ctrl("-"), "Zoom Out"], [ctrl("0"), "Fit PDF to Window"],
  [ctrl("z"), "Undo"], [ctrl("y"), "Redo"], [ctrl("z", "shift"), "Redo"], [ctrl("x"), "Cut"], [ctrl("c"), "Copy"], [ctrl("v"), "Paste"], [ctrl("v", "shift"), "Paste"],
  [ctrl("a"), "Select All"], [ctrl("f"), "Find"], [ctrl("g"), "Find Next"], [ctrl("g", "shift"), "Find Previous"], [ctrl(" "), "Show Completions"],
];

const same = (a: Binding, b: Binding) => a.key === b.key && a.modifiers.join() === b.modifiers.join();

/** Ctrl+Shift+K; what a button or tooltip shows. */
export function display(b: Binding): string {
  if (!b.key) return "Not assigned";
  const names = { control: "Ctrl", option: "Alt", shift: "Shift" };
  return [...b.modifiers.map((m) => names[m]), b.key === "\r" ? "Enter" : b.key === " " ? "Space" : b.key.toUpperCase()].join("+");
}

/** A binding from its parts, or why it can't be one. Command and Control are both Ctrl here. */
export function makeBinding(key: string, modifiers: string[]): Binding | string {
  const wanted = new Set(modifiers.map((m) => (m === "command" ? "control" : m)));
  if ([...wanted].some((m) => !MODIFIERS.includes(m as Modifier))) return "Invalid modifier names.";
  if (!key) return wanted.size ? "A shortcut needs a key." : NONE;
  if (!wanted.has("control")) return "Use Ctrl with a letter, number or punctuation key.";
  if (!/^[\r -@[-~]$/.test(key)) return "Use a lowercase ASCII key, or a carriage return for Enter.";
  return { key, modifiers: MODIFIERS.filter((m) => wanted.has(m)) };
}

// Keys whose character changes with Shift, by place on a US keyboard.
const PLACES: Record<string, string> = {
  Slash: "/", Backslash: "\\", Period: ".", Comma: ",", Semicolon: ";", Quote: "'", BracketLeft: "[", BracketRight: "]", Minus: "-", Equal: "=", Backquote: "`", Space: " ",
};

/** The key pressed as a binding names it: without what Shift does to it. */
function baseKey(e: KeyboardEvent): string | null {
  if (e.key === "Enter") return "\r";
  if (/^[a-z]$/i.test(e.key)) return e.key.toLowerCase();
  const digit = e.code.match(/^Digit(\d)$/);
  if (digit) return digit[1];
  if (/^[!-~]$/.test(e.key) && !e.shiftKey) return e.key;
  // A shifted punctuation key, or a letter on a keyboard that doesn't type Latin ones.
  const letter = e.code.match(/^Key([A-Z])$/);
  return PLACES[e.code] ?? (letter ? letter[1].toLowerCase() : /^[!-~]$/.test(e.key) ? e.key : null);
}

/** The binding a key press makes; null for a modifier alone, or a press without Ctrl. */
export function pressed(e: KeyboardEvent): Binding | null {
  // AltGr types characters such as \ and { on many keyboards, and Windows reports it as Ctrl+Alt.
  if (!(e.ctrlKey || e.metaKey) || e.getModifierState("AltGraph")) return null;
  const key = baseKey(e);
  if (key === null) return null;
  return ctrl(key, ...(e.altKey ? ["option" as const] : []), ...(e.shiftKey ? ["shift" as const] : []));
}

let changed: Record<string, Binding> = {};
const listeners = new Set<() => void>();
/** Calls back when any shortcut changes; returns how to stop. */
export function onShortcutsChanged(f: () => void) {
  listeners.add(f);
  return () => { listeners.delete(f); };
}

export const binding = (id: string): Binding => changed[id] ?? SHORTCUTS.find((s) => s.id === id)?.preset ?? NONE;

/** The command a key press runs, if any. */
export function commandFor(e: KeyboardEvent): string | null {
  const b = pressed(e);
  if (!b) return null;
  const find = (want: Binding) => SHORTCUTS.find((s) => same(binding(s.id), want))?.id ?? null;
  // Where typing the character itself takes Shift (Ctrl+/ on a German keyboard is Ctrl+Shift+7).
  return find(b) ?? (e.shiftKey && /^[!-@[-`{-~]$/.test(e.key) ? find({ key: e.key, modifiers: b.modifiers.filter((m) => m !== "shift") }) : null);
}

/** Why a command can't have a binding, or null. */
export function conflict(id: string, b: Binding): string | null {
  if (!b.key) return null;
  const other = SHORTCUTS.find((s) => s.id !== id && same(binding(s.id), b));
  if (other) return `${display(b)} is already used by ${other.title}.`;
  const fixed = FIXED.find(([f]) => same(f, b));
  return fixed ? `${display(b)} is reserved for ${fixed[1]}.` : null;
}

async function store(next: Record<string, Binding>) {
  await invoke("save_app_settings", { patch: { shortcuts: next } });
  changed = next;
  listeners.forEach((f) => f());
}

/** Gives a command a binding (NONE clears it) and saves it. Returns the conflict, if there is one. */
export async function setShortcut(id: string, b: Binding): Promise<string | null> {
  const problem = conflict(id, b);
  if (problem) return problem;
  const next = { ...changed, [id]: b };
  if (same(b, SHORTCUTS.find((s) => s.id === id)!.preset)) delete next[id];
  await store(next);
  return null;
}

export const resetShortcuts = () => store({});

/** Reads the saved changes, passing over anything that isn't a shortcut. */
export function loadShortcuts(settings: Record<string, unknown>) {
  changed = {};
  for (const [id, value] of Object.entries((settings.shortcuts ?? {}) as Record<string, Partial<Binding> | null>)) {
    const b = makeBinding(String(value?.key ?? ""), Array.isArray(value?.modifiers) ? value.modifiers : []);
    if (typeof b !== "string" && SHORTCUTS.some((s) => s.id === id)) changed[id] = b;
  }
  listeners.forEach((f) => f());
}

/** The Settings section: each command with a button that records its shortcut. Returns clean-up. */
export function shortcutList(list: HTMLElement, message: HTMLElement): () => void {
  const buttons = new Map<string, HTMLButtonElement>();
  let recording: string | null = null;
  const refresh = () => buttons.forEach((button, id) => {
    button.textContent = recording === id ? "Press keys…" : display(binding(id));
    button.classList.toggle("recording", recording === id);
  });
  const stop = (text = "") => { recording = null; message.textContent = text; refresh(); };
  for (const s of SHORTCUTS) {
    const row = document.createElement("div");
    row.className = "shortcut-row";
    const caption = document.createElement("div");
    const detail = document.createElement("div");
    detail.className = "shortcut-detail";
    detail.textContent = s.detail;
    caption.append(s.title, detail);
    const button = document.createElement("button");
    button.dataset.shortcut = s.id;
    button.setAttribute("aria-label", `${s.title} shortcut`);
    button.onclick = () => {
      recording = s.id;
      button.focus();
      message.textContent = "Press a shortcut. Escape cancels; Delete clears it.";
      refresh();
    };
    button.onblur = () => { if (recording === s.id) stop(); };
    button.onkeydown = async (e) => {
      if (recording !== s.id || e.key === "Tab") return;
      // Nothing else acts on a key being recorded, even a reserved one.
      e.preventDefault();
      e.stopPropagation();
      if (["Control", "Shift", "Alt", "AltGraph", "Meta"].includes(e.key) || e.repeat) return;
      if (e.key === "Escape") return stop();
      const clear = (e.key === "Delete" || e.key === "Backspace") && !e.ctrlKey && !e.altKey && !e.shiftKey && !e.metaKey;
      const b = clear ? NONE : pressed(e);
      if (!b) { message.textContent = "Use Ctrl with a letter, number or punctuation key."; return; }
      try {
        const problem = await setShortcut(s.id, b);
        if (problem) message.textContent = problem;
        else stop();
      } catch (err) { stop(`The shortcut couldn't be saved: ${err}`); }
    };
    buttons.set(s.id, button);
    row.append(caption, button);
    list.append(row);
  }
  refresh();
  return onShortcutsChanged(refresh);
}
