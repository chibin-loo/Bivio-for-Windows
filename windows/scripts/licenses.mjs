// Collects the license texts the installer carries, into src-tauri/licenses (not committed):
// Bivio's own, the notices and texts for the parts in Vendor/, and those of every interface
// package and Rust crate built into the app. Runs before each build (package.json).
import { execFileSync } from "node:child_process";
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";

const windows = path.dirname(path.dirname(fileURLToPath(import.meta.url)));
const repo = path.dirname(windows);
const out = path.join(windows, "src-tauri", "licenses");
fs.rmSync(out, { recursive: true, force: true });
fs.mkdirSync(out, { recursive: true });

for (const [from, to] of [
  ["LICENSE", "Bivio.txt"],
  ["THIRD-PARTY-NOTICES.md", "THIRD-PARTY-NOTICES.md"],
  ["Vendor/Tectonic/LICENSE", "Tectonic.txt"],
  ["Vendor/Symbols/MIT-LICENSE-catalog.txt", "MIT-LICENSE-catalog.txt"],
  ["Vendor/Symbols/MIT-LICENSE-recognizer.txt", "MIT-LICENSE-recognizer.txt"],
  ["Vendor/Symbols/ODbL-1.0.txt", "ODbL-1.0.txt"],
  ["Vendor/Symbols/UPSTREAM.md", "UPSTREAM.md"],
  ["Vendor/miniz/LICENSE", "miniz.txt"],
  ["Vendor/SwiftRuntime/LICENSE.txt", "Swift runtime.txt"],
  ["Vendor/SwiftRuntime/NOTICE-swift-foundation.txt", "Swift runtime notices.txt"],
]) fs.copyFileSync(path.join(repo, from), path.join(out, to));

// PDFium and the libraries compiled into it, in one file.
const pdfium = path.join(repo, "Vendor", "PDFium");
fs.writeFileSync(path.join(out, "PDFium.txt"), [["The pdfium-binaries build", path.join(pdfium, "LICENSE")],
  ...fs.readdirSync(path.join(pdfium, "licenses")).sort().map((f) => [f.replace(/\.txt$/, ""), path.join(pdfium, "licenses", f)])]
  .map(([title, file]) => `${"=".repeat(78)}\n${title}\n${"=".repeat(78)}\n\n${fs.readFileSync(file, "utf8").replace(/\r\n/g, "\n").trim()}\n`).join("\n"));

const isLicense = (name) => /^(licen[cs]e|copying|notice|copyright|unlicense)/i.test(name);

/** One file for many packages: each different text once, under the packages that use it. */
function write(file, title, packages) {
  if (!packages.length) throw new Error(`${file}: no packages found`);
  const texts = new Map();
  for (const p of packages.sort((a, b) => a.name.localeCompare(b.name))) {
    const found = fs.readdirSync(p.folder, { withFileTypes: true }).filter((f) => f.isFile() && isLicense(f.name)).map((f) => f.name).sort();
    const text = found.map((f) => fs.readFileSync(path.join(p.folder, f), "utf8").replace(/\r\n/g, "\n").trim()).join("\n\n")
      || "This package comes without a license file. Its terms are the license named above.";
    texts.set(text, [...(texts.get(text) ?? []), p]);
  }
  const rule = "=".repeat(78);
  const parts = [...texts].map(([text, users]) =>
    `${rule}\n${users.map((p) => `${p.name} ${p.version} (${p.license ?? "see below"})${p.url ? ` ${p.url}` : ""}`).join("\n")}\n${rule}\n\n${text}\n`);
  fs.writeFileSync(path.join(out, file), `${title}\n\n${parts.join("\n")}`);
  console.log(`${file}: ${packages.length} packages, ${texts.size} different texts`);
}

// The interface: what package.json's dependencies bring (build tools aren't in the app).
const npm = new Map();
(function walk(names, from) {
  for (const name of names) {
    let dir = from;
    while (!fs.existsSync(path.join(dir, "node_modules", name, "package.json"))) {
      const up = path.dirname(dir);
      if (up === dir) { dir = null; break; }
      dir = up;
    }
    if (!dir) throw new Error(`${name} isn't installed: run npm ci in windows/`);
    const folder = path.join(dir, "node_modules", name);
    if (npm.has(folder)) continue;
    const info = JSON.parse(fs.readFileSync(path.join(folder, "package.json"), "utf8"));
    const url = typeof info.repository === "string" ? info.repository : info.repository?.url;
    npm.set(folder, { name, version: info.version, license: info.license, url, folder });
    walk(Object.keys(info.dependencies ?? {}), folder);
  }
})(Object.keys(JSON.parse(fs.readFileSync(path.join(windows, "package.json"), "utf8")).dependencies), windows);
write("Interface packages.txt", "The JavaScript packages in Bivio's interface, and their licenses.", [...npm.values()]);

// The Rust crates linked into the Windows app, without those only used to build or test it.
const metadata = JSON.parse(execFileSync("cargo", ["metadata", "--format-version", "1", "--filter-platform", "x86_64-pc-windows-msvc"],
  { cwd: windows, encoding: "utf8", maxBuffer: 256 * 1024 * 1024, stdio: ["ignore", "pipe", "inherit"] }));
const crates = new Map(metadata.packages.map((p) => [p.id, p]));
const nodes = new Map(metadata.resolve.nodes.map((n) => [n.id, n]));
const linked = new Set();
(function walk(id) {
  if (linked.has(id)) return;
  linked.add(id);
  for (const d of nodes.get(id).deps) if (d.dep_kinds.some((k) => k.kind === null)) walk(d.pkg);
})(metadata.packages.find((p) => p.name === "bivio" && p.source === null).id);
write("Rust crates.txt", "The Rust crates in Bivio for Windows, and their licenses.", [...linked].map((id) => crates.get(id)).filter((p) => p.source !== null)
  .map((p) => ({ name: p.name, version: p.version, license: p.license, url: p.repository, folder: path.dirname(p.manifest_path) })));
