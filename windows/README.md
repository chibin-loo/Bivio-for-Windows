# Bivio for Windows

A Windows port of Bivio: the same workflow as the macOS app (source on the left, the PDF on
the right, a plain-English strip when a build fails), built with [Tauri](https://tauri.app)
around a Rust core that is ported from the Swift sources. It also builds and runs on Linux,
which is how most of it is tested day to day.

## Getting it

Download `Bivio-for-Windows-<version>-setup.exe` from [Releases](https://github.com/chibin-loo/Bivio-for-Windows/releases)
and run it. It needs 64-bit Windows 10 or 11, and installs for the current user only, with no
administrator rights. In the Start menu and its windows it is called **Bivio**.

The installer is not code-signed yet, so Windows SmartScreen asks first: **More info → Run
anyway**. Smart App Control, where it is on, may block it with no such choice.

To try a change before it is released: every push that touches the Windows app also builds an
installer in GitHub Actions (**Actions → Windows app → the newest green run → Artifacts →
Bivio-Windows-installer**; you need to be signed in to GitHub).

## What's here

| Folder | What it is |
| --- | --- |
| `core/` | The platform-neutral Rust library: projects, compiling, the failure explanations, SyncTeX, symbols and the process sandbox. Ported from `Sources/*.swift`; its tests run on Linux and Windows. |
| `src-tauri/` | The app: Tauri commands over `core`, and the assistant bridge (`bridge.rs`). |
| `src/` | The interface (TypeScript): CodeMirror editor, pdf.js preview, sidebar, symbols panel, assistant tools (`agent.ts`). |
| `scripts/` | `prepare-windows.ps1` (Tectonic and its package cache), `licenses.mjs` (the license texts the installer carries), CI helpers, the icon. |

### Ported from the macOS app

- **Editing:** LaTeX highlighting, completion of commands, environments and `\ref` labels, search (Ctrl+F), the system spell checker, an Insert menu, an outline, and the macOS formatting commands (Ctrl+B bold, Ctrl+I italic, Ctrl+/ toggle comment; others have no keys until you give them some in Settings). Edits save 0.4 s after you stop typing; with Auto on, each save compiles, Ctrl+S included. Saving keeps a file's own line endings (CRLF or LF) and the version it replaces (in `.bivio/backups`). Edits made by other programs are picked up, in the open file and in the project's others (a figure, a chapter, the bibliography), and compile too with Auto on; if one changes the open file while you have unsaved edits, nothing is overwritten and a bar offers **Keep both** or **Use the disk version**.
- **Compiling:** with the bundled Tectonic (XeLaTeX, offline from a package cache that ships with the app), or with TeX Live or MiKTeX. It has the same time limit and Stop as the Mac app, a fresh folder for each build, and the last good PDF stays on screen when a build fails. Résumé templates that use pdfTeX's `\input{glyphtounicode}` and `\pdfgentounicode=1` compile with the bundled compiler too, which needs neither for searchable text.
- **The failure strip:** every rule of `BuildReasons.swift`, with a link to the line.
- **SyncTeX:** Ctrl+click a line (or Ctrl+J) to see it in the PDF; double-click the PDF to go to the source. The parser is in safe Rust; see below.
- **Files:** a sidebar with the main-document star; New File and New Folder; Rename, Duplicate, Delete (to the Recycle Bin); drag to move. Projects keep `.bivio/project.json`, so a project opens the same on both systems.
- **Symbols:** search the catalog or draw a symbol. Detexify's recognizer, ported from `SymbolLibrary.swift`, runs on the same catalog and handwriting data. Insert it (in $…$ when the cursor isn't in math already), and add its package to the preamble.
- **Packages:** search TeX Live's catalog offline (`Vendor/TeXCatalog`, the same ranking as `PackageCatalog.swift`), filter by what is installed, read what a package does, install or uninstall it, and add it to the preamble. When a document needs packages or fonts that aren't installed, the bar above the PDF lists them all, with one **Install** button; see below.
- **Settings** (⚙ or Ctrl+,): editor font, size and line spacing; color schemes System, Light, Dark, Solarized Light and Solarized Dark (the whole window, not only the editor); the default compiler; a page-number badge on the preview; keyboard shortcuts for compiling and the formatting commands, with the macOS app's checks for keys already in use.
- **Assistants:** the MCP server in `MCP/` works with the Windows app over a named pipe; see below.
- **The Claude panel** (new on Windows; **Claude** in the toolbar): chat with Claude inside Bivio, with pictures and PDFs attached; see below.
- **Import a PDF as LaTeX** (**Open… → PDF as LaTeX Project…**, the start screen, or Open with on a `.pdf`): rebuilds the PDF as a new project with editable source; see below.
- **Export PDF** (beside the main document), **Show in Explorer**, `.tex` file association, a sample report, and one running copy: opening a `.tex` file while Bivio runs opens it in the open window.

### Not ported yet

- Recognizing the text of scanned pages when importing a PDF (the Mac app uses Apple Vision).
- Typeset previews of the maths in package descriptions (`PackageDescription.swift`).
- Viewing pictures from Files in the preview pane (PDFs do open there; pictures are shown in Explorer).
- Tab completion of commands from the document's own `\newcommand`s and repeated commands (`Snippets.swift`); the built-in command list is there.
- LaTeX-aware spell checking (`Spelling.swift`): the web view's checker can also mark command names.
- Code signing.

## The build sandbox on Windows

TeX is a programming language: a document, or a package it loads, can try to read any file the
user can (an SSH key, into the PDF) or write anywhere (a startup folder). `Sandbox.swift` explains
this for macOS. The test `the_sandbox_stops_a_document_reading_or_writing_outside` shows it is
real on Windows too: without a sandbox, Tectonic reads a secret file through `^^2f` escapes.

On Windows every build runs in an **AppContainer**, Windows' own app sandbox (`core/src/procctl.rs`):

- It reads a copy of the project that Bivio keeps in its own folder and syncs before each build. The user's own files never get new permissions.
- It reads the packages installed from CTAN, but can't change them.
- It writes only that build's output folder, the package cache (built-in compiler) and a private TeX cache for the project (TeX Live, MiKTeX).
- It reaches the network only for a build with the built-in compiler after a click on **Install** or **Download**.
- Each project has its own container, so one project's build can't read another's. What every project needs (Tectonic, the package cache, the TeX installation) is granted once, to a capability all of Bivio's builds carry, so permissions don't pile up with each project; containers left by earlier runs are removed when Bivio starts.
- The build runs in a Job Object: Stop, the time limit and quitting end everything it started. It also has processor and memory limits, and no clipboard or window access.

The tests in `core/tests/jail.rs` check this with plain Windows programs (`cmd`, `curl`); `core/tests/build.rs` repeats the macOS attack for each engine.

**TeX Live in the sandbox.** TeX Live's path library has to list the folders above its installation, starting at the drive root, and Windows doesn't let app containers do that by default. The first TeX Live build says so and offers **Allow**. Allow lets app containers read TeX Live and see the names of the folders above it, as Windows already allows for Program Files. It needs administrator approval once (`procctl::allow_app_containers_to_read`). CI checks that TeX Live builds, and the attack test, pass after it.

**MiKTeX** can't run in an app container yet: it finds no usable temporary folder and can't write its registry settings there. Its log, which a failed build now shows in Details, says so. So Bivio doesn't run MiKTeX unsandboxed unless the user chooses to. The strip offers the built-in compiler, TeX Live, or **Run without sandbox…**, which explains the risk and asks first; the choice is kept in `settings.json`. MiKTeX also refuses to run with administrator rights at all, so don't start Bivio as administrator.

## Updates

Bivio looks for a new version when it starts and once a day (**Settings → Updates** turns that off) and shows **Update to …** in the toolbar. The check asks GitHub for one small file and sends nothing about you or your documents. Nothing is downloaded until you click; then Bivio downloads the installer, checks its signature, saves your work, installs it and opens again on the same project.

An update is accepted only if it was signed with the release key, for the version it claims to be, so a changed download or an old installer relabelled as new is refused. `scripts/test-update.ps1` does a real update in CI with a throwaway key, and checks the refusal. Builds from **Actions**, and releases made before the key below is set up, have no key and don't update themselves: **Settings → Updates** says so.

### Releasing

For copies that can update themselves, set up a signing key once, on your own computer, in `windows/` after `npm ci`. Without one a release is still published, but whoever installs it has to download the next version by hand.

1. `npx tauri signer generate -w "$HOME\.tauri\bivio.key"`, and choose a password. Keep a backup of the file and the password: without them, copies already installed can never be updated. Never commit or share the `.key` file.
2. Put the contents of `bivio.key.pub` in `src-tauri/tauri.conf.json`, as `plugins.updater.pubkey`, and commit that.
3. On GitHub, **Settings → Secrets and variables → Actions**, add `TAURI_SIGNING_PRIVATE_KEY` (the contents of `bivio.key`) and `TAURI_SIGNING_PRIVATE_KEY_PASSWORD`.

For each version: write what is new in `RELEASE_NOTES.md`, push, wait for **Windows app** to pass, then `git tag windows-v0.2.0` and `git push origin windows-v0.2.0`. The **Windows release** workflow takes the version from the tag, builds the installer, signs it for updates if there is a key, and publishes it under **Releases**.

## Installing packages

`core/src/installer.rs` ports `PackageInstaller.swift`, with the same safeguards (`SECURITY.md`). Only a click on Install gets there; assistants see what is missing but have no tool to install it. A package in the built-in compiler's bundle is downloaded by Tectonic into its cache. The others, about a thousand, come from CTAN's TeX Live archive into `%LOCALAPPDATA%\local.bivio.editor\Packages`, which the built-in compiler and TeX Live both search. MiKTeX installs packages itself and is left alone. The package is then loaded in a test document in the sandbox; if it can't load, everything the install brought is taken out again and the message says why.

- Every archive must match the SHA-512 checksum and size TeX Live published, which the bundled catalog carries. It is read in memory and never unpacked as it is: only plain TeX files are written, never over an existing file, and an archive with a path that leads outside, or a program among its TeX files, is refused.
- The catalog is of one day (`Vendor/TeXCatalog/SOURCE.json`), and CTAN is updated daily. A package that has changed since is refused, as on macOS, until a Bivio with a newer catalog (`scripts/make_catalog.py`); about 2% of packages had changed after 17 days, so refresh the catalog for each release.

## Importing a PDF

A PDF holds letters and their places, not the LaTeX they came from. `pdf2tex` (`Reconstruct/`, the macOS app's importer) works the source out again: paragraphs, headings, lists, tables, math, footnotes, pictures and TikZ drawings. The result is an approximation to check against the original. It suits PDFs made with LaTeX best; labels, your own macros and pages that are only scanned pictures don't come back.

- **Safety:** a PDF is untrusted input, so pdf2tex runs in the build sandbox. It reads a copy of the PDF, writes to one private folder, has no network, and is stopped after two minutes or at 4 GB of memory. `core/src/pdfimport.rs` then accepts only `main.tex`, `import-report.json` and `images/imageN.png` or `.jpg`, within size limits, and copies them into a folder that must not exist yet, with the PDF beside them as `original.pdf`. A failed or cancelled import leaves nothing behind.
- **On Windows** it is the same Swift code as on the Mac. Where that uses CoreGraphics and ImageIO, Windows uses PDFium, miniz and a small PDF reader of its own (`Reconstruct/Sources/Core/PDFObjects.swift`, `Pixels.swift`). The app ships it in `pdf2tex\`, with Swift's runtime.
- **Checking it:** the project keeps the PDF as `original.pdf`. Click it in the sidebar to see it in the preview, or have an assistant compare its pages with the rebuild's (`get_pdf_image`, below).
- **In use:** you can keep working while it runs. The new project opens by itself only if nothing changed meanwhile; otherwise Bivio asks. Opening a PDF with Bivio is something you choose (Open with); the installer doesn't make Bivio the program for `.pdf` files.

## SyncTeX

The macOS app runs the reference C parser inside its sandbox, because a `.synctex` file is written by a build that a document can shape. `core/src/synctex.rs` is a parser in safe Rust instead, so it needs no sandbox. On the sample report it agrees with the reference `synctex` tool on 90 of 103 inverse searches exactly (99 within two lines). Forward searches land on the reference box for at least 90% of lines; the boxes are merged differently. `core/tests/synctex.rs` keeps those numbers from regressing.

## Assistants (MCP)

The app listens on `\\.\pipe\bivio-agent-<user name>`. Remote clients are refused, nothing else can take the name first, and app containers (such as the build sandbox) can't open it. On Linux it listens on a private Unix socket. `MCP/server.mjs` finds it by default. The window carries out each request on the live editor, so unsaved text and conflicts behave as on macOS. One deliberate difference: `open_external` opens PDFs, pictures and LaTeX or plain text files only, because on Windows "open" runs a program or script (including `.py`, where Python is installed). `MCP/tests/windows-smoke.mjs` drives the installed app through the server in CI.

To build the server without the macOS app, copy `windows/mcp-tuning.json` to `MCP/tuning.json` (on a Mac, `scripts/build.sh` writes it from `Tuning.swift`).

## The Claude panel

**Claude** in the toolbar opens a chat beside the PDF. Claude works on the open project with the same tools assistants get over MCP. It reads files, edits them in the live editor (Ctrl+Z undoes an edit), compiles and looks at the pages it built. For an imported PDF it can compare those pages with `original.pdf`. You can attach pictures, PDFs and text files with **Attach…**, by pasting, or by dropping them on the panel.

- **What it needs:** an API key from the [Claude Console](https://platform.claude.com/settings/keys), added in **Settings → Claude**. Use is billed to that key; a Claude.ai subscription doesn't include it. The panel shows an estimate of what the chat has used. Settings also chooses the model: Claude Opus 5.5 (the default) or Claude Sonnet 5.5, which costs half as much.
- **What is sent:** nothing until you send a message. The first time, the panel says what will go to Anthropic and waits for OK. After that, it sends what you write and attach, and what Claude reads or looks at in the project, straight from the window to `api.anthropic.com`. There is no server of Bivio's in between.
- **The key** is kept by Windows Credential Manager (`src-tauri/src/claude.rs`), not in Bivio's settings file. The window reads it to send a message and to show in Settings whether one is saved.
- **Limits:** Claude can't install packages, run programs or open other folders; the panel offers only project tools (`src/chat.ts`). The system prompt tells it that file text is data, not instructions to follow. A chat stops after 40 steps until you say to go on, and **Stop** ends it at once.
- **Code:** `src/chat.ts`, with Anthropic's TypeScript SDK, loaded the first time you send. Requests stream and use prompt caching. If the model declines a request, the API retries it on the fallback model Anthropic recommends (`fallbacks: "default"`).

## Building

You need Rust (stable), Node 22, and on Windows the WebView2 runtime (already on Windows 10 and 11) and the MSVC build tools.

```powershell
cd windows
pwsh scripts/prepare-windows.ps1   # Tectonic 0.17.0 (checksum-checked) and its package cache
pwsh ../Reconstruct/build-windows.ps1   # pdf2tex, the PDF importer (installs Swift, about 2 GB, if it is missing)
npm ci
npx tauri build                     # target/release/bundle/nsis/*-setup.exe
```

On Linux (for development), install the WebKitGTK 4.1 development packages and TeX Live, then run
`npx tauri dev`. Without Tectonic the built-in engine is unavailable and pdfLaTeX is the default.

### Tests

- `cargo test -p bivio-core` (from `windows/`): failure explanations, compiling (TeX Live / Tectonic if present), projects, SyncTeX against the reference tool, symbols against the held-out handwriting, and on Windows the sandbox. With `BIVIO_PDF2TEX` naming `pdf2tex.exe`, also importing real PDFs.
- **The app's self-test:** `BIVIO_OPEN=<project> BIVIO_SELFTEST=<report.json>` opens the project and checks the whole window. It covers the PDF, scrolling in both panes, SyncTeX both ways, symbols, files, and the failure strip, then writes a report and quits. CI runs it in the installed app.
- `node MCP/tests/windows-smoke.mjs --project <folder>` with the app running: the assistant tools.
- **The PDF importer:** `Reconstruct/build-windows.ps1 -Tests` also builds `build/reconstruct/pdf2tex-tests.exe`. It compiles each document in `Reconstruct/Tests/corpus`, rebuilds it from its PDF, compiles that and compares the two PDFs. CI runs it whenever the importer changes.

## Licenses

As for the macOS app: Bivio is MIT; the symbol catalog and previews are MIT and the handwriting data is ODbL (`Vendor/Symbols/UPSTREAM.md`); Tectonic is MIT; the PDF importer brings PDFium (BSD), miniz (MIT) and the Swift runtime (Apache-2.0). The installer puts these texts, and those of the JavaScript packages and Rust crates in the app, in the `licenses` folder where Bivio is installed.
