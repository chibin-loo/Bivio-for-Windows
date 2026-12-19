// The Packages panel (PackageBrowser.swift): search TeX Live's catalog offline, read what a
// package does, install or uninstall it, and add it to the preamble. Nothing is downloaded
// except by a click on Install.

import { invoke } from "@tauri-apps/api/core";

export interface CatalogEntry {
  name: string; summary: string; description: string; topics: string[]; files: string[]; dependencies: string[];
  license: string; version: string; imports: string[]; matched_file: string | null; ctan_url: string;
  /** Its files that are installed; whether a click on Install brought it; what to say about a file that needs a particular compiler. */
  installed_files: string[]; uninstallable: boolean; notes: Record<string, string>;
}

/** Something a document needs that isn't installed. */
export interface MissingPackage { name: string; file: string; kind: "package" | "font" | "file"; installable: boolean; bundled: boolean }
export interface InstallResult { ok: boolean; message: string }

interface Hooks {
  addImports: (lines: string[]) => Promise<void>;
  onOpen: () => void;
  install: (file: string) => Promise<InstallResult>;
  uninstall: (name: string) => Promise<InstallResult>;
}

const stem = (file: string) => file.replace(/\.[^.]*$/, "");

/** The file a result stands for: the one the search matched, else its main one. */
function mainFile(p: CatalogEntry): string | null {
  const name = p.matched_file ?? p.name;
  return [`${name}.sty`, `${name}.cls`].find((f) => p.files.includes(f)) ?? p.files.find((f) => f.endsWith(".sty")) ?? p.files[0] ?? null;
}

const listed = (names: string[], most: number) => (names.length > most ? `${names.slice(0, most).join(", ")} and ${names.length - most} more` : names.join(", "));

export class PackagePanel {
  private token = 0;
  private selected: CatalogEntry | null = null;
  /** The package or class chosen inside the selected entry. */
  private file: string | null = null;
  private entries: CatalogEntry[] = [];
  private working = false;

  constructor(private root: HTMLElement, private hooks: Hooks) {
    root.innerHTML = `
      <div class="sym-head"><strong>Packages</strong><button class="icon pkg-close" title="Close">×</button></div>
      <input class="sym-search pkg-search" type="search" placeholder="Search, such as tables or units" aria-label="Search packages" />
      <div class="pkg-query">
        <select class="pkg-topic" title="Topic" aria-label="Topic"><option value="">All topics</option></select>
        <select class="pkg-show" title="Show" aria-label="Show"><option value="">All packages</option><option value="yes">Installed</option><option value="no">Not installed</option></select></div>
      <div class="pkg-count sym-muted"></div>
      <ul class="pkg-results" role="listbox"></ul>
      <div class="pkg-detail"></div>
      <div class="pkg-message" role="status"></div>`;
    root.querySelector<HTMLButtonElement>(".pkg-close")!.onclick = () => this.toggle(false);
    const input = root.querySelector<HTMLInputElement>(".pkg-search")!;
    const topic = root.querySelector<HTMLSelectElement>(".pkg-topic")!;
    let timer = 0;
    input.oninput = () => { clearTimeout(timer); timer = window.setTimeout(() => this.search(), 120); };
    topic.onchange = () => this.search();
    root.querySelector<HTMLSelectElement>(".pkg-show")!.onchange = () => this.search();
    invoke<string[]>("package_topics").then((topics) => {
      for (const t of topics) {
        const o = document.createElement("option");
        o.value = o.textContent = t;
        topic.append(o);
      }
    });
  }

  toggle(show?: boolean) {
    const visible = show ?? this.root.classList.contains("hidden");
    this.root.classList.toggle("hidden", !visible);
    if (visible) {
      this.hooks.onOpen();
      this.root.querySelector<HTMLInputElement>(".pkg-search")!.focus();
      this.refresh();
    }
  }

  get visible() {
    return !this.root.classList.contains("hidden");
  }

  async search(query?: string) {
    const input = this.root.querySelector<HTMLInputElement>(".pkg-search")!;
    if (query !== undefined) input.value = query;
    this.say("");
    return this.load(false);
  }

  /** Reads again what is installed, keeping the search, the selection and the message. */
  async refresh() {
    if (this.visible) await this.load(true);
  }

  private async load(keep: boolean) {
    const token = ++this.token;
    const value = (c: string) => this.root.querySelector<HTMLInputElement | HTMLSelectElement>(c)!.value;
    const show = value(".pkg-show");
    const found = await invoke<{ total: number; packages: CatalogEntry[] }>("search_packages", {
      query: value(".pkg-search"), topic: value(".pkg-topic") || null, limit: 100, installedOnly: show ? show === "yes" : null,
    });
    if (token !== this.token) return found;
    this.entries = found.packages;
    this.root.querySelector(".pkg-count")!.textContent = `${found.total.toLocaleString()} package${found.total === 1 ? "" : "s"}${found.total > 100 ? ", first 100 shown" : ""}`;
    const list = this.root.querySelector(".pkg-results")!;
    const scroll = list.scrollTop;
    list.replaceChildren(...found.packages.map((p) => {
      const li = document.createElement("li");
      li.setAttribute("role", "option");
      const name = document.createElement("strong");
      name.textContent = p.matched_file ? `${p.matched_file} (in ${p.name})` : p.name;
      const file = mainFile(p);
      if (file && p.installed_files.includes(file)) name.append(this.check());
      const summary = document.createElement("span");
      summary.textContent = p.summary;
      li.append(name, summary);
      li.onclick = () => { this.say(""); this.show(p); };
      return li;
    }));
    const was = keep ? this.selected : null;
    const same = was && found.packages.find((p) => p.name === was.name && p.matched_file === was.matched_file);
    if (keep) list.scrollTop = scroll;
    this.show(same || found.packages[0] || null, same ? this.file : null);
    return found;
  }

  private check() {
    const mark = document.createElement("span");
    mark.className = "pkg-check";
    mark.textContent = "✓";
    mark.title = "Installed";
    mark.setAttribute("role", "img");
    mark.setAttribute("aria-label", "installed");
    return mark;
  }

  private show(p: CatalogEntry | null, file: string | null = null) {
    this.selected = p;
    this.file = p && (file ?? mainFile(p));
    const at = p ? this.entries.indexOf(p) : -1;
    this.root.querySelectorAll(".pkg-results li").forEach((li, i) => {
      li.classList.toggle("selected", i === at);
      li.setAttribute("aria-selected", String(i === at));
    });
    this.detail();
  }

  private detail() {
    const d = this.root.querySelector(".pkg-detail") as HTMLElement;
    d.replaceChildren();
    const p = this.selected, file = this.file;
    if (!p) return;
    const line = (className: string, text: string) => {
      const el = document.createElement("p");
      el.className = className;
      el.textContent = text;
      d.append(el);
      return el;
    };
    const installed = file !== null && p.installed_files.includes(file);
    const title = document.createElement("div");
    title.className = "pkg-title";
    title.textContent = p.name + (p.version ? `  ${p.version}` : "");
    if (installed) title.append(this.check());
    d.append(title);
    line("pkg-desc", p.description || p.summary);
    line("sym-muted", [p.license && `License: ${p.license}`, p.dependencies.length ? `Needs: ${listed(p.dependencies, 8)}` : ""].filter(Boolean).join(" · "));
    if (file === null) return;
    const isClass = file.endsWith(".cls");
    const use = isClass ? `\\documentclass{${stem(file)}}` : `\\usepackage{${stem(file)}}`;
    if (p.files.length > 1) {
      const pick = document.createElement("select");
      pick.className = "pkg-file";
      pick.setAttribute("aria-label", "Package to load");
      pick.append(...p.files.map((f) => {
        const o = document.createElement("option");
        o.value = f;
        o.textContent = f.endsWith(".cls") ? `${stem(f)} (document class)` : stem(f);
        return o;
      }));
      pick.value = file;
      pick.onchange = () => { this.file = pick.value; this.say(""); this.detail(); };
      d.append(pick);
    }
    line("pkg-use", use);
    if (installed && p.notes[file]) line("sym-muted pkg-note", p.notes[file]);
    const actions = document.createElement("div");
    actions.className = "sym-actions";
    const button = (label: string, act: () => void, works = false) => {
      const b = document.createElement("button");
      b.textContent = label;
      b.onclick = act;
      b.disabled = works && this.working;
      actions.append(b);
      return b;
    };
    if (!installed) {
      const b = button(`Install ${stem(file)}`, () => this.work(() => this.hooks.install(file)), true);
      b.className = "primary pkg-install";
      b.title = "Downloads it, with the packages it needs";
    }
    if (!isClass) button("Add to preamble", () => this.hooks.addImports([use])).classList.toggle("primary", installed);
    button("Copy", () => navigator.clipboard?.writeText(use));
    if (installed && p.uninstallable) {
      const b = button(p.name === stem(file) ? "Uninstall" : `Uninstall ${p.name}`, () => this.work(() => this.hooks.uninstall(p.name)), true);
      b.classList.add("pkg-uninstall");
      if (p.name !== stem(file)) b.title = `${stem(file)} is part of ${p.name}; this removes everything of it that you installed`;
    }
    button("CTAN page", () => invoke("open_ctan", { name: p.name }));
    d.append(actions);
  }

  private async work(act: () => Promise<InstallResult>) {
    this.setWorking(true);
    this.say("");
    let message: string;
    try {
      message = (await act()).message;
    } catch (e) {
      message = String(e);
    }
    this.setWorking(false);
    await this.refresh();
    this.say(message);
  }

  /** Install and Uninstall are off while something installs, also from the bar above the PDF. */
  setWorking(on: boolean) {
    this.working = on;
    this.root.querySelectorAll<HTMLButtonElement>(".pkg-install, .pkg-uninstall").forEach((b) => { b.disabled = on; });
  }

  say(text: string) {
    this.root.querySelector(".pkg-message")!.textContent = text;
  }

  get current() {
    return this.selected;
  }
}
