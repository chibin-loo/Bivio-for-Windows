// The PDF preview: pdf.js renders each page to a canvas. A rebuild renders off-screen and then
// swaps in, keeping the scroll position, so the preview doesn't flash while you type.

import * as pdfjs from "pdfjs-dist";
import workerUrl from "pdfjs-dist/build/pdf.worker.min.mjs?url";

pdfjs.GlobalWorkerOptions.workerSrc = workerUrl;

export class PdfView {
  private zoom = 1; // relative to fit-width
  private data: Uint8Array | null = null;
  private renderId = 0;
  private resizeTimer = 0;

  constructor(private scroller: HTMLElement, private pages: HTMLElement, private empty: HTMLElement) {
    new ResizeObserver(() => {
      clearTimeout(this.resizeTimer);
      this.resizeTimer = window.setTimeout(() => this.rerender(), 150);
    }).observe(scroller);
  }

  get hasDocument() {
    return this.data !== null;
  }

  async show(bytes: ArrayBuffer | Uint8Array) {
    this.data = bytes instanceof Uint8Array ? bytes : new Uint8Array(bytes);
    await this.rerender();
  }

  clear() {
    this.data = null;
    this.pages.replaceChildren();
    this.empty.classList.remove("hidden");
  }

  zoomBy(factor: number) {
    this.zoom = Math.min(5, Math.max(0.25, this.zoom * factor));
    this.rerender();
  }

  fit() {
    this.zoom = 1;
    this.rerender();
  }

  private async rerender() {
    if (!this.data) return;
    const id = ++this.renderId;
    // pdf.js takes ownership of the buffer it's given, so hand it a copy.
    const task = pdfjs.getDocument({ data: this.data.slice() });
    const doc = await task.promise;
    try {
      const width = Math.max(200, this.scroller.clientWidth - 32);
      const ratio = window.devicePixelRatio || 1;
      const holder = document.createElement("div");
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
        await page.render({ canvas, viewport }).promise;
        if (id !== this.renderId) return;
        holder.appendChild(canvas);
      }
      this.pages.replaceChildren(...Array.from(holder.childNodes));
      this.empty.classList.add("hidden");
      const max = this.scroller.scrollHeight - this.scroller.clientHeight;
      this.scroller.scrollTop = ratioY * max;
      this.scroller.scrollLeft = scrollLeft;
    } finally {
      task.destroy();
    }
  }
}
