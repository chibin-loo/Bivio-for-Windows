// Updating Bivio: a check when it starts (a setting), a button in the toolbar when there is a new
// version, and one click to download it, save everything, install it and come back.

import { invoke } from "@tauri-apps/api/core";
import { listen } from "@tauri-apps/api/event";
import { ask } from "@tauri-apps/plugin-dialog";

interface Check { version: string; enabled: boolean; available: { version: string; notes: string } | null }
interface Hooks {
  status: (text: string, kind: "" | "busy" | "ok" | "bad") => void;
  /** Waits for builds and installs to finish and saves the open file; false if it can't be saved. */
  settle: () => Promise<boolean>;
}

const DAY = 24 * 60 * 60 * 1000;

export class Updates {
  version = "";
  enabled = false;
  automatic = true;
  private found: Check["available"] = null;
  private working = false;

  constructor(private button: HTMLButtonElement, private hooks: Hooks) {
    button.onclick = () => this.offer();
  }

  async start(settings: Record<string, unknown>) {
    this.automatic = settings.checkForUpdates !== false;
    ({ version: this.version, enabled: this.enabled } = await invoke<Check>("app_version"));
    if (!this.enabled) return;
    listen<number>("update-progress", (e) => { if (this.working) this.hooks.status(`Downloading the update… ${e.payload}%`, "busy"); });
    // Quietly: being offline isn't worth a message nobody asked for.
    const quietly = () => { if (this.automatic) this.check().catch(() => {}); };
    setTimeout(quietly, 3000);
    setInterval(quietly, DAY);
  }

  async setAutomatic(on: boolean) {
    this.automatic = on;
    await invoke("save_app_settings", { patch: { checkForUpdates: on } });
  }

  /** Looks for a new version, and shows the toolbar button if there is one. Returns what to say. */
  async check(): Promise<string> {
    if (this.working) return "The update is downloading.";
    const result = await invoke<Check>("check_for_update");
    this.found = result.available;
    this.button.classList.toggle("hidden", !this.found);
    if (!this.found) return `Bivio ${result.version} is the newest version.`;
    this.button.textContent = `Update to ${this.found.version}`;
    return `Bivio ${this.found.version} is available.`;
  }

  async offer() {
    if (!this.found || this.working) return;
    const notes = this.found.notes.trim();
    const yes = await ask(
      `Bivio ${this.found.version} is available; you have ${this.version}.${notes ? `\n\n${notes.slice(0, 800)}` : ""}\n\nBivio downloads it, saves your work, closes, and opens again on this project.`,
      { title: "Update Bivio", kind: "info", okLabel: "Update and restart", cancelLabel: "Later" },
    );
    if (yes) await this.install();
  }

  /** Editing goes on during the download; only the last step closes the app. */
  async install() {
    if (this.working) return;
    this.working = true;
    this.button.disabled = true;
    try {
      this.hooks.status("Downloading the update…", "busy");
      await invoke("download_update");
      if (!(await this.hooks.settle())) throw new Error("Not updated: your latest edits aren't saved");
      this.hooks.status("Installing the update…", "busy");
      await invoke("install_update");
    } catch (e) {
      this.hooks.status(e instanceof Error ? e.message : String(e), "bad");
    } finally {
      this.working = false;
      this.button.disabled = false;
    }
  }
}
