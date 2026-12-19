// The Symbols panel: search the catalog, or draw a symbol and pick from what it looks like.
// Recognition runs in the app (Detexify's method, Vendor/Symbols); nothing is uploaded.

import { invoke } from "@tauri-apps/api/core";
import catalogData from "../../Vendor/Symbols/catalog.json";
import spriteUrl from "../../Vendor/Symbols/previews.png?url";

export interface CatalogSymbol {
  id: string; command: string; package: string; fontenc: string; math: boolean; text: boolean; preview: number[] | null; samples: number;
}
const symbols = (catalogData as { symbols: CatalogSymbol[] }).symbols;
export const catalogSymbol = (i: number) => symbols[i];
export const symbolCount = () => symbols.length;

export function imports(s: CatalogSymbol): string[] {
  const lines: string[] = [];
  if (s.fontenc !== "OT1") lines.push(`\\usepackage[${s.fontenc}]{fontenc}`);
  if (s.package !== "latex2e") lines.push(`\\usepackage{${s.package}}`);
  return lines;
}

const packageLabel = (s: CatalogSymbol) => (s.package === "latex2e" ? "Built-in" : s.package);
const modeLabel = (s: CatalogSymbol) => (s.math && s.text ? "Math or text" : s.math ? "Math" : "Text");

export function search(query: string, limit = 200): number[] {
  const words = query.toLowerCase().split(/\s+/).filter(Boolean);
  const out: number[] = [];
  symbols.forEach((s, i) => {
    if (out.length >= limit) return;
    const text = `${s.command} ${packageLabel(s)} ${s.fontenc} ${modeLabel(s)}`.toLowerCase();
    if (words.every((w) => text.includes(w))) out.push(i);
  });
  return out;
}

export interface SymbolHooks {
  insert: (text: string) => void;
  addImports: (lines: string[]) => Promise<void>;
}

export class SymbolPanel {
  private strokes: { x: number; y: number }[][] = [];
  private drawing = false;
  private selected = -1;
  private results: number[] = [];
  private token = 0;

  constructor(private root: HTMLElement, private hooks: SymbolHooks) {
    root.innerHTML = `
      <div class="sym-head"><strong>Symbols</strong><button class="icon sym-close" title="Close">×</button></div>
      <input class="sym-search" type="search" placeholder="Search, such as infty or arrow" />
      <div class="sym-pad-wrap"><canvas class="sym-pad" width="288" height="150" aria-label="Draw a symbol here"></canvas>
        <div class="sym-pad-hint">…or draw it here</div><button class="sym-clear">Clear</button></div>
      <div class="sym-results" role="listbox"></div>
      <div class="sym-detail"></div>`;
    root.querySelector<HTMLButtonElement>(".sym-close")!.onclick = () => this.toggle(false);
    const input = root.querySelector<HTMLInputElement>(".sym-search")!;
    input.oninput = () => {
      this.clearPad(false);
      this.show(input.value.trim() ? search(input.value) : []);
    };
    root.querySelector<HTMLButtonElement>(".sym-clear")!.onclick = () => this.clearPad(true);
    this.wirePad(root.querySelector<HTMLCanvasElement>(".sym-pad")!);
    this.renderDetail();
  }

  toggle(show?: boolean) {
    const visible = show ?? this.root.classList.contains("hidden");
    this.root.classList.toggle("hidden", !visible);
    if (visible) this.root.querySelector<HTMLInputElement>(".sym-search")!.focus();
  }

  private wirePad(canvas: HTMLCanvasElement) {
    const ctx = canvas.getContext("2d")!;
    const at = (e: PointerEvent) => {
      const r = canvas.getBoundingClientRect();
      return { x: ((e.clientX - r.left) * canvas.width) / r.width, y: ((e.clientY - r.top) * canvas.height) / r.height };
    };
    canvas.onpointerdown = (e) => {
      canvas.setPointerCapture(e.pointerId);
      this.drawing = true;
      this.strokes.push([at(e)]);
      this.root.querySelector(".sym-pad-hint")?.classList.add("hidden");
    };
    canvas.onpointermove = (e) => {
      if (!this.drawing) return;
      const stroke = this.strokes[this.strokes.length - 1];
      const p = at(e);
      const q = stroke[stroke.length - 1];
      stroke.push(p);
      ctx.strokeStyle = getComputedStyle(canvas).color;
      ctx.lineWidth = 3;
      ctx.lineCap = "round";
      ctx.beginPath();
      ctx.moveTo(q.x, q.y);
      ctx.lineTo(p.x, p.y);
      ctx.stroke();
    };
    canvas.onpointerup = () => {
      if (!this.drawing) return;
      this.drawing = false;
      this.recognize();
    };
  }

  private clearPad(clearResults: boolean) {
    this.strokes = [];
    const canvas = this.root.querySelector<HTMLCanvasElement>(".sym-pad")!;
    canvas.getContext("2d")!.clearRect(0, 0, canvas.width, canvas.height);
    this.root.querySelector(".sym-pad-hint")?.classList.remove("hidden");
    if (clearResults) this.show([]);
  }

  private async recognize() {
    const token = ++this.token;
    this.root.querySelector<HTMLInputElement>(".sym-search")!.value = "";
    const found = await invoke<number[]>("recognize_symbol", { strokes: this.strokes });
    if (token === this.token) this.show(found);
  }

  /** For the self-test: draws strokes as if by hand and returns the commands recognized. */
  async drawForTest(strokes: { x: number; y: number }[][]): Promise<string[]> {
    this.strokes = strokes;
    await this.recognize();
    return this.results.map((i) => symbols[i].command);
  }

  private show(indexes: number[]) {
    this.results = indexes;
    this.selected = indexes.length ? indexes[0] : -1;
    const list = this.root.querySelector(".sym-results")!;
    list.replaceChildren(...indexes.slice(0, 120).map((i) => {
      const s = symbols[i];
      const tile = document.createElement("button");
      tile.className = "sym-tile";
      tile.title = `${s.command} (${packageLabel(s)}, ${modeLabel(s)})`;
      tile.setAttribute("role", "option");
      const glyph = document.createElement("span");
      glyph.className = "sym-glyph";
      if (s.preview) {
        const [x, y, w, h] = s.preview;
        glyph.style.width = `${w}px`;
        glyph.style.height = `${h}px`;
        glyph.style.maskImage = glyph.style.webkitMaskImage = `url(${spriteUrl})`;
        glyph.style.maskPosition = glyph.style.webkitMaskPosition = `-${x}px -${y}px`;
      } else {
        glyph.textContent = "?";
      }
      const label = document.createElement("span");
      label.className = "sym-cmd";
      label.textContent = s.command;
      tile.append(glyph, label);
      tile.onclick = () => { this.selected = i; this.renderDetail(); this.mark(); };
      tile.ondblclick = () => this.insertSelected("auto");
      tile.dataset.index = String(i);
      return tile;
    }));
    this.mark();
    this.renderDetail();
  }

  private mark() {
    this.root.querySelectorAll<HTMLElement>(".sym-tile").forEach((t) => t.classList.toggle("selected", Number(t.dataset.index) === this.selected));
  }

  private insertSelected(mode: "auto" | "command" | "math") {
    const s = symbols[this.selected];
    if (!s) return;
    const wrap = mode === "math" || (mode === "auto" && s.math && !s.text);
    this.hooks.insert(wrap ? `$${s.command}$` : s.command);
  }

  private renderDetail() {
    const d = this.root.querySelector(".sym-detail") as HTMLElement;
    const s = symbols[this.selected];
    if (!s) {
      d.innerHTML = `<p class="sym-muted">${this.results.length === 0 && this.strokes.length ? "No match. Try drawing it again, larger." : "Search for a symbol, or draw it. Double-click a match to insert it."}</p>`;
      return;
    }
    const lines = imports(s);
    d.innerHTML = "";
    const cmd = document.createElement("code");
    cmd.className = "sym-command";
    cmd.textContent = s.command;
    const info = document.createElement("p");
    info.className = "sym-muted";
    info.textContent = `${modeLabel(s)} · ${lines.length ? lines.join("  ") : "Available in standard LaTeX."}`;
    const actions = document.createElement("div");
    actions.className = "sym-actions";
    const button = (label: string, act: () => void) => {
      const b = document.createElement("button");
      b.textContent = label;
      b.onclick = act;
      actions.append(b);
      return b;
    };
    button("Insert", () => this.insertSelected("auto")).classList.add("primary");
    if (s.math) button("Insert as $…$", () => this.insertSelected("math"));
    button("Copy", () => navigator.clipboard?.writeText(s.command));
    if (lines.length) button("Add to preamble", () => this.hooks.addImports(lines));
    d.append(cmd, info, actions);
  }
}
