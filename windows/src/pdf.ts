// The PDF preview: pdf.js renders each page to a canvas. A rebuild renders off-screen and then
// swaps in, keeping the scroll position, so the preview doesn't flash while you type.

import * as pdfjs from "pdfjs-dist";
import type { RenderTask } from "pdfjs-dist";
import workerUrl from "pdfjs-dist/build/pdf.worker.min.mjs?url";

pdfjs.GlobalWorkerOptions.workerSrc = workerUrl;

export interface Box { x: number; y: number; w: number; h: number }
export interface PageImage {
  pages: number; image: string | null; outside?: boolean; pageWidth?: number; pageHeight?: number;
  width?: number; height?: number; scale?: number; region?: Box;
}

/** Waits for `work`, but no longer than until the window is hidden (minimized): pdf.js draws in
 *  animation frames, which stop then, so it would wait until the window is shown again. */
function whileVisible(work: Promise<void>): Promise<void> {
  return new Promise((resolve, reject) => {
    const check = () => { if (document.hidden) finish(resolve); };
    const finish = (then: () => void) => { document.removeEventListener("visibilitychange", check); then(); };
    document.addEventListener("visibilitychange", check);
    work.then(() => finish(resolve), (e) => finish(() => reject(e)));
    check();
  });
}

export class PdfView {
  /** CSS pixels per PDF point, per page (index 0 is page 1). */
  private scales: number[] = [];
  /** Page heights in PDF points (index 0 is page 1). */
  private heights: number[] = [];
  private zoom = 1; // relative to fit-width
  private data: Uint8Array | null = null;
  private renderId = 0;
  private drawing: RenderTask | null = null;
  private resizeTimer = 0;

  constructor(private scroller: HTMLElement, private pages: HTMLElement, private empty: HTMLElement, private badge?: HTMLElement) {
    scroller.addEventListener("scroll", () => this.updateBadge(), { passive: true });
    new ResizeObserver(() => {
      clearTimeout(this.resizeTimer);
      this.resizeTimer = window.setTimeout(() => this.rerender(), 150);
    }).observe(scroller);
  }

  get hasDocument() {
    return this.data !== null;
  }

  /** Shows a PDF. Done when it's drawn, or, in a hidden window, when its pages are measured: it is
   *  drawn once the window shows again. */
  async show(bytes: ArrayBuffer | Uint8Array) {
    this.data = bytes instanceof Uint8Array ? bytes : new Uint8Array(bytes);
    let measured = () => {};
    const ready = new Promise<void>((r) => { measured = r; });
    const drawn = this.rerender(measured);
    await Promise.race([ready, drawn]);
    await whileVisible(drawn);
  }

  clear() {
    this.stopDrawing();
    this.data = null;
    this.heights = [];
    this.scales = [];
    this.pages.replaceChildren();
    if (this.badge) this.badge.textContent = "";
    this.empty.classList.remove("hidden");
  }

  /** The text of the PDF shown, or of one page (from 1). */
  async text(page?: number, limit = 500_000): Promise<{ text: string; pages: number }> {
    if (!this.data) return { text: "", pages: 0 };
    const task = pdfjs.getDocument({ data: this.data.slice() });
    const doc = await task.promise;
    try {
      const pages = page ? [page] : Array.from({ length: doc.numPages }, (_, i) => i + 1);
      let out = "";
      for (const n of pages) {
        if (n < 1 || n > doc.numPages) continue;
        const content = await (await doc.getPage(n)).getTextContent();
        out += content.items.map((i) => ("str" in i ? i.str + (i.hasEOL ? "\n" : "") : "")).join("") + "\n\f";
        if (out.length >= limit) break;
      }
      return { text: out.slice(0, limit), pages: doc.numPages };
    } finally {
      task.destroy();
    }
  }

  /** Pages in a PDF file's bytes. */
  static async pageCount(bytes: ArrayBuffer | Uint8Array): Promise<number> {
    const task = pdfjs.getDocument({ data: bytes instanceof Uint8Array ? bytes : new Uint8Array(bytes) });
    try { return (await task.promise).numPages; } finally { task.destroy(); }
  }

  /** A page of a PDF's bytes (from 1) as a PNG, for assistants to look at: all of it, or a region of
   *  it in PDF points from its bottom-left corner, at most `maxEdge` pixels on the longer side.
   *  pdf.js draws for print without animation frames, so this works in a minimized window too. */
  static async pageImage(bytes: ArrayBuffer | Uint8Array, n: number, region?: Box, maxEdge = 1568): Promise<PageImage> {
    const task = pdfjs.getDocument({ data: bytes instanceof Uint8Array ? bytes : new Uint8Array(bytes) });
    try {
      const doc = await task.promise;
      if (!Number.isInteger(n) || n < 1 || n > doc.numPages) return { pages: doc.numPages, image: null };
      const page = await doc.getPage(n);
      const base = page.getViewport({ scale: 1 });
      // The region, from the top-left as pdf.js draws, and within the page.
      const r = region ?? { x: 0, y: 0, w: base.width, h: base.height };
      const left = Math.max(0, r.x), right = Math.min(base.width, r.x + r.w);
      const top = Math.max(0, base.height - (r.y + r.h)), bottom = Math.min(base.height, base.height - r.y);
      const area = { pages: doc.numPages, pageWidth: base.width, pageHeight: base.height };
      if (right - left < 1 || bottom - top < 1) return { ...area, image: null, outside: true };
      // No more than 8 pixels a point: past that a zoom only makes the image bigger.
      const scale = Math.min(maxEdge / Math.max(right - left, bottom - top), 8);
      const viewport = page.getViewport({ scale, offsetX: -left * scale, offsetY: -top * scale });
      const canvas = document.createElement("canvas");
      canvas.width = Math.max(1, Math.round((right - left) * scale));
      canvas.height = Math.max(1, Math.round((bottom - top) * scale));
      await page.render({ canvas, viewport, intent: "print", background: "#ffffff" }).promise;
      return {
        ...area, image: canvas.toDataURL("image/png").replace(/^data:image\/png;base64,/, ""), width: canvas.width, height: canvas.height, scale,
        region: { x: left, y: base.height - bottom, w: right - left, h: bottom - top },
      };
    } finally {
      task.destroy();
    }
  }

  /** "Page 3 of 12": the page under the middle of the preview. */
  private updateBadge() {
    if (!this.badge) return;
    const wraps = Array.from(this.pages.querySelectorAll<HTMLElement>(".pdf-page-wrap"));
    if (!wraps.length) { this.badge.textContent = ""; return; }
    const middle = this.scroller.scrollTop + this.scroller.clientHeight / 2;
    let page = 1;
    for (const w of wraps) if (w.offsetTop <= middle) page = Number(w.dataset.page);
    this.badge.textContent = `Page ${page} of ${wraps.length}`;
  }

  pageHeight(page: number): number | null {
    return this.heights[page - 1] ?? null;
  }

  get zoomState() {
    return { zoom: this.zoom, fit: this.zoom === 1 };
  }

  setZoom(z: number) {
    this.zoom = Math.min(5, Math.max(0.25, z));
    this.rerender();
  }

  zoomBy(factor: number) {
    this.zoom = Math.min(5, Math.max(0.25, this.zoom * factor));
    this.rerender();
  }

  fit() {
    this.zoom = 1;
    this.rerender();
  }

  /** Calls back with the page (from 1) and PDF points from its top-left, on a double click. */
  onDoubleClick(callback: (page: number, x: number, y: number) => void) {
    this.pages.addEventListener("dblclick", (e) => {
      const wrap = (e.target as HTMLElement).closest(".pdf-page-wrap") as HTMLElement | null;
      if (!wrap) return;
      const page = Number(wrap.dataset.page);
      const r = wrap.getBoundingClientRect();
      const scale = this.scales[page - 1];
      if (!scale) return;
      e.preventDefault();
      window.getSelection()?.removeAllRanges();
      callback(page, (e.clientX - r.left) / scale, (e.clientY - r.top) / scale);
    });
  }

  /** Scrolls to the boxes on a page and highlights them for a moment. */
  flash(page: number, boxes: Box[]) {
    const wrap = this.pages.querySelector(`.pdf-page-wrap[data-page="${page}"]`) as HTMLElement | null;
    const scale = this.scales[page - 1];
    if (!wrap || !scale || boxes.length === 0) return false;
    this.pages.querySelectorAll(".sync-mark").forEach((m) => m.remove());
    for (const b of boxes) {
      const mark = document.createElement("div");
      mark.className = "sync-mark";
      mark.style.left = `${b.x * scale - 2}px`;
      mark.style.top = `${b.y * scale - 2}px`;
      mark.style.width = `${Math.max(6, b.w * scale) + 4}px`;
      mark.style.height = `${Math.max(10, b.h * scale) + 4}px`;
      wrap.appendChild(mark);
      setTimeout(() => mark.remove(), 2600);
    }
    const top = Math.min(...boxes.map((b) => b.y)) * scale;
    const target = wrap.offsetTop + top - this.scroller.clientHeight / 3;
    this.scroller.scrollTo({ top: Math.max(0, target), behavior: "smooth" });
    return true;
  }

  /** Gives up on the drawing under way, if any: it must not appear over what comes next. */
  private stopDrawing() {
    this.renderId++;
    this.drawing?.cancel();
    this.drawing = null;
  }

  private async rerender(measured: () => void = () => {}) {
    if (!this.data) return;
    this.stopDrawing();
    const id = this.renderId;
    // pdf.js takes ownership of the buffer it's given, so hand it a copy.
    const task = pdfjs.getDocument({ data: this.data.slice() });
    const doc = await task.promise;
    try {
      const width = Math.max(200, this.scroller.clientWidth - 32);
      const ratio = window.devicePixelRatio || 1;
      const holder = document.createElement("div");
      const scales: number[] = [];
      const heights: number[] = [];
      for (let n = 1; n <= doc.numPages; n++) heights.push((await doc.getPage(n)).getViewport({ scale: 1 }).height);
      if (id !== this.renderId) return;
      this.heights = heights;
      measured();
      const ratioY = this.scroller.scrollHeight > this.scroller.clientHeight ? this.scroller.scrollTop / (this.scroller.scrollHeight - this.scroller.clientHeight) : 0;
      const scrollLeft = this.scroller.scrollLeft;
      for (let n = 1; n <= doc.numPages; n++) {
        const page = await doc.getPage(n);
        if (id !== this.renderId) return;
        const base = page.getViewport({ scale: 1 });
        const scale = (width / base.width) * this.zoom;
        const viewport = page.getViewport({ scale: scale * ratio });
        const canvas = document.createElement("canvas");
        canvas.width = Math.floor(viewport.width);
        canvas.height = Math.floor(viewport.height);
        canvas.style.width = `${Math.floor(viewport.width / ratio)}px`;
        canvas.style.height = `${Math.floor(viewport.height / ratio)}px`;
        canvas.className = "pdf-page";
        canvas.setAttribute("aria-label", `Page ${n} of ${doc.numPages}`);
        this.drawing = page.render({ canvas, viewport });
        try {
          await this.drawing.promise;
        } catch (e) {
          if (id !== this.renderId) return; // cancelled for a newer one
          throw e;
        }
        if (id !== this.renderId) return;
        // Each page sits in a box that highlights are positioned in.
        const wrap = document.createElement("div");
        wrap.className = "pdf-page-wrap";
        wrap.dataset.page = String(n);
        wrap.appendChild(canvas);
        holder.appendChild(wrap);
        scales.push(scale);
      }
      this.pages.replaceChildren(...Array.from(holder.childNodes));
      this.scales = scales;
      this.updateBadge();
      this.empty.classList.add("hidden");
      const max = this.scroller.scrollHeight - this.scroller.clientHeight;
      this.scroller.scrollTop = ratioY * max;
      this.scroller.scrollLeft = scrollLeft;
    } finally {
      task.destroy();
    }
  }
}
