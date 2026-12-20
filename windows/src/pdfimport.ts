// File > Import PDF as LaTeX Project of the macOS app: Bivio rebuilds a PDF as a new project with
// editable source (windows/core/src/pdfimport.rs runs the importer, in Bivio's sandbox). The bar
// under the toolbar shows it working and has its Cancel.

import { invoke } from "@tauri-apps/api/core";
import { ask, message, open as openDialog, save as saveDialog } from "@tauri-apps/plugin-dialog";

export interface Imported { project: string; report: Record<string, unknown>; warnings: string[] }

/** An import that failed, with the macOS app's error codes. */
export class ImportError extends Error {
  constructor(public code: string, message: string) { super(message); }
}

interface Hooks {
  /** Changes whenever the user's work does: another project or file, or an edit. */
  work(): string;
  open(path: string): Promise<void>;
  status(text: string, kind: "" | "busy" | "ok" | "bad"): void;
}

export const isPdf = (path: string) => /\.pdf$/i.test(path);
const fileName = (path: string) => path.split(/[\\/]/).pop()!;

export class PdfImport {
  private running = false;

  constructor(private bar: HTMLElement, private hooks: Hooks) {
    bar.querySelector("button")!.onclick = (e) => {
      (e.currentTarget as HTMLButtonElement).disabled = true;
      invoke("cancel_import");
    };
  }

  get busy() { return this.running; }

  /** Makes the project, and opens it when the work open now is as it was when the import began. */
  async run(pdf: string, destination: string): Promise<Imported & { opened: boolean }> {
    if (this.running) throw new ImportError("BUSY", "Another PDF is being imported. Wait for it, or stop it first.");
    this.running = true;
    const before = this.hooks.work();
    this.bar.querySelector("span")!.textContent = `Rebuilding ${fileName(pdf)} as LaTeX…`;
    this.bar.querySelector("button")!.disabled = false;
    this.bar.classList.remove("hidden");
    let made: Imported;
    try {
      made = await invoke<Imported>("import_pdf", { pdf, destination });
    } catch (e) {
      const [, code, text] = /^([A-Z_]+): ([^]*)$/.exec(String(e)) ?? ["", "IMPORT_FAILED", String(e)];
      throw new ImportError(code, text);
    } finally {
      this.running = false;
      this.bar.classList.add("hidden");
    }
    const opened = this.hooks.work() === before;
    if (opened) await this.hooks.open(made.project);
    return { ...made, opened };
  }

  /** From the menu, or with a PDF opened in Bivio: asks for what isn't known, and says how it went. */
  async start(pdf?: string) {
    if (this.running) return void message("Another PDF is being imported. Wait for it, or cancel it first.", { title: "Bivio" });
    if (!pdf) {
      const chosen = await openDialog({ title: "Import PDF as LaTeX Project", filters: [{ name: "PDF document", extensions: ["pdf"] }] });
      if (typeof chosen !== "string") return;
      pdf = chosen;
    }
    const folder = `${pdf.replace(/\.pdf$/i, "")} LaTeX`;
    const destination = await saveDialog({ title: "Import PDF: name the new project folder", defaultPath: folder });
    if (typeof destination !== "string") return;
    try {
      const { project, warnings, opened } = await this.run(pdf, destination);
      this.hooks.status(`Imported ${fileName(pdf)}`, "ok");
      const notes = [
        `Bivio rebuilt ${fileName(pdf)} as LaTeX in “${fileName(project)}”. A PDF doesn't hold its source, so this is a reconstruction: compare it with the original, above all the math, the tables and the page layout. The project keeps the PDF as original.pdf.`,
        ...warnings.map((w) => `• ${w}`),
      ];
      if (warnings.some((w) => w.startsWith("No extractable text"))) notes.push("Bivio for Windows doesn't recognize the text in scanned pages. Run the PDF through a text recognition (OCR) program first, then import the result.");
      if (opened) await message(notes.join("\n\n"), { title: "PDF imported" });
      else if (await ask(`${notes.join("\n\n")}\n\nYou kept working while it was imported. Open the new project now?`, { title: "PDF imported", okLabel: "Open", cancelLabel: "Not now" })) await this.hooks.open(project);
    } catch (e) {
      if (e instanceof ImportError && e.code === "IMPORT_CANCELLED") return this.hooks.status("Import cancelled", "");
      this.hooks.status("The PDF wasn't imported", "bad");
      message(e instanceof Error ? e.message : String(e), { title: "The PDF wasn't imported", kind: "error" });
    }
  }
}
