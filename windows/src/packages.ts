// The Packages panel: search TeX Live's catalog offline, read what a package does, and add it
// to the preamble. (Installing: the built-in compiler fetches what a document needs when you
// click Download; TeX Live and MiKTeX have their own package managers.)

import { invoke } from "@tauri-apps/api/core";

export interface CatalogEntry {
  name: string; summary: string; description: string; topics: string[]; files: string[]; dependencies: string[];
  license: string; version: string; imports: string[]; matched_file: string | null; ctan_url: string;
}

export class PackagePanel {
  private token = 0;
  private selected: CatalogEntry | null = null;

  constructor(private root: HTMLElement, private hooks: { addImports: (lines: string[]) => Promise<void>; onOpen: () => void }) {
    root.innerHTML = `
      <div class="sym-head"><strong>Packages</strong><button class="icon pkg-close" title="Close">×</button></div>
      <div class="pkg-query"><input class="sym-search pkg-search" type="search" placeholder="Search, such as tables or units" />
        <select class="pkg-topic" title="Topic"><option value="">All topics</option></select></div>
      <div class="pkg-count sym-muted"></div>
      <ul class="pkg-results" role="listbox"></ul>
      <div class="pkg-detail"></div>`;
    root.querySelector<HTMLButtonElement>(".pkg-close")!.onclick = () => this.toggle(false);
    const input = root.querySelector<HTMLInputElement>(".pkg-search")!;
    const topic = root.querySelector<HTMLSelectElement>(".pkg-topic")!;
    let timer = 0;
    input.oninput = () => { clearTimeout(timer); timer = window.setTimeout(() => this.search(), 120); };
    topic.onchange = () => this.search();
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
      if (!this.root.querySelector(".pkg-results")!.childElementCount) this.search();
    }
  }

  get visible() {
    return !this.root.classList.contains("hidden");
  }

  async search(query?: string) {
    const input = this.root.querySelector<HTMLInputElement>(".pkg-search")!;
    if (query !== undefined) input.value = query;
    const token = ++this.token;
    const topic = this.root.querySelector<HTMLSelectElement>(".pkg-topic")!.value;
    const found = await invoke<{ total: number; packages: CatalogEntry[] }>("search_packages", { query: input.value, topic: topic || null, limit: 100 });
    if (token !== this.token) return found;
    this.root.querySelector(".pkg-count")!.textContent = `${found.total.toLocaleString()} package${found.total === 1 ? "" : "s"}${found.total > 100 ? ", first 100 shown" : ""}`;
    const list = this.root.querySelector(".pkg-results")!;
    list.replaceChildren(...found.packages.map((p) => {
      const li = document.createElement("li");
      li.setAttribute("role", "option");
      const name = document.createElement("strong");
      name.textContent = p.matched_file ? `${p.matched_file} (in ${p.name})` : p.name;
      const summary = document.createElement("span");
      summary.textContent = p.summary;
      li.append(name, summary);
      li.onclick = () => this.show(p);
      return li;
    }));
    this.show(found.packages[0] ?? null);
    return found;
  }

  private show(p: CatalogEntry | null) {
    this.selected = p;
    this.root.querySelectorAll(".pkg-results li").forEach((li, i) => li.classList.toggle("selected", p !== null && (li.textContent ?? "").startsWith(p.matched_file ?? p.name) && i >= 0));
    const d = this.root.querySelector(".pkg-detail") as HTMLElement;
    d.replaceChildren();
    if (!p) return;
    const title = document.createElement("div");
    title.className = "pkg-title";
    title.textContent = p.name + (p.version ? `  ${p.version}` : "");
    const desc = document.createElement("p");
    desc.className = "pkg-desc";
    desc.textContent = p.description || p.summary;
    const meta = document.createElement("p");
    meta.className = "sym-muted";
    const lines = p.matched_file ? [`\\usepackage{${p.matched_file}}`] : p.imports.filter((l) => l.startsWith("\\usepackage")).slice(0, 3);
    meta.textContent = [lines.join("  "), p.license && `License: ${p.license}`, p.dependencies.length ? `Needs: ${p.dependencies.slice(0, 8).join(", ")}` : ""].filter(Boolean).join(" · ");
    const actions = document.createElement("div");
    actions.className = "sym-actions";
    const button = (label: string, act: () => void) => {
      const b = document.createElement("button");
      b.textContent = label;
      b.onclick = act;
      actions.append(b);
      return b;
    };
    if (lines.length) {
      button("Add to preamble", () => this.hooks.addImports(lines)).classList.add("primary");
      button("Copy", () => navigator.clipboard?.writeText(lines.join("\n")));
    }
    button("CTAN page", () => invoke("open_ctan", { name: p.name }));
    d.append(title, desc, meta, actions);
  }

  get current() {
    return this.selected;
  }
}
