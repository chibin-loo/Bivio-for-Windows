# Bivio — local LaTeX for macOS and Windows

A free LaTeX editor: local source editor, bundled Tectonic compiler, and PDF preview, side by side. *Bivio* is Italian for a fork in the road, where two ways meet: your source and its PDF. No browser, server, account, or subscription is needed.

## Bivio for Windows

Download the newest installer from [Releases](https://github.com/chibin-loo/Bivio-for-Windows/releases): open the release named **Bivio for Windows** and, under **Assets**, choose the file ending in `-setup.exe`. It needs 64-bit Windows 10 or 11, and no administrator rights. It isn't code-signed yet, so Windows may warn about it: choose **More info → Run anyway**. Where Smart App Control is on, Windows may block it entirely.

It can also turn a PDF back into an editable LaTeX project (**Open… → PDF as LaTeX Project…**). The result is a reconstruction to check against the original.

[windows/README.md](windows/README.md) lists what the Windows version does, what it doesn't do yet, and how to build it. The rest of this page describes the macOS app.

## Open the installed app

Open `~/Applications/Bivio.app` in Finder, or search for Bivio with Spotlight.

- **File → Open Sample Report** opens an editable copy of a short example report (equations, a table, code listings and figures). The bundled original is unchanged.
- **File → Open Project or TeX File… (⌘O)** accepts either a project folder or the main `.tex` file.
- **File → New Project… (⌘N)** creates a project containing `main.tex`.
- Select a source file in the left sidebar; use the outline to jump to a section.
- Right click a TeX file and choose **Set as Main Document** for multi-file projects. A star at the right of its Files row marks the main document.
- Use **File → New File** or **New Folder**, type the name in the sidebar, then press Return. Creation uses the selected folder (or the selected file’s folder); Escape cancels. Folders expand and collapse in Files.
- Click the **Outline** heading to collapse or expand it.

## Edit, preview, and export

Edits save after 0.4 seconds without typing. With **Build → Auto Compile** checked, saving triggers compilation and updates the PDF. Files changed by another editor or by an assistant are also detected and rebuilt. **⌘Enter** compiles manually; **⌘S** saves. **⌘F** opens native search. The **Insert** menu provides common LaTeX structures.

Compiling only ever uses packages that are already installed; nothing is downloaded on its own. When a build needs packages that aren't installed, a bar above the PDF lists all of them (the app reads every `\documentclass`, `\usepackage` and `\RequirePackage` in the project, so you see the whole list at once) and flags names the compiler doesn't offer, which are usually misspellings. Click **Install** to download them and recompile. The included welcome project and sample report compile from the packages that ship with the app. There is no Offline switch any more: builds never go online, and installing only happens when you click Install. No source-upload service is used; compilation runs locally.

**Packages** (the box icon on the left) lists every LaTeX package in TeX Live. Install fetches one together with the packages it needs. Packages the built-in compiler's package set has come from there; the others (about a thousand, mostly newer ones) come from CTAN's TeX Live archive into `~/Library/Application Support/Bivio/Packages`. Dependencies are the ones TeX Live lists plus any the package turns out to load, found by loading it in a test document. If a package still won't load, Install takes it out again and says why, for example that it needs a newer LaTeX than the built-in compiler has.

**Bivio → Settings… (⌘,)** contains **Compiler**, which picks the TeX engine for the project: **XeLaTeX (built-in)**, which ships with the app, or **pdfLaTeX**, **LuaLaTeX** and **XeLaTeX (TeX Live)** from a TeX Live installation on this Mac (MacTeX, `/usr/local/texlive`, Homebrew or `PATH`). Without TeX Live those three are shown but off, with a link to get MacTeX; the menu looks again each time it opens. The choice is saved in the project's `.bivio/project.json`. TeX Live engines run through `latexmk` when it is there, with SyncTeX and without shell escape, and also see the packages installed through Bivio (after TeX Live's own).

A failed build keeps the previous successful PDF, and a strip above the PDF says why in plain words: what is wrong ("Unknown command \mathbb", "\begin{itemize} (line 3) is never closed", "Can't find the image file figure.png"), a link to the line, and what to try ("\mathbb comes from the amssymb package: add \usepackage{amssymb} before \begin{document}"). It stays until a build succeeds, so a document that stopped compiling can't go unnoticed while you type. 48 kinds of common mistake get their own wording, and 171 commands and environments that need a package say which one; for anything else the strip shows the compiler's message without TeX's decorations. The strip is black by default; pick another color in **Settings → Compilation** (its text turns black or white to stay readable). When packages are missing, the Install bar explains instead. **Details** on the strip, or **View → Build Log**, opens the compiler's complete output with clickable error locations; it no longer opens by itself. The actual cause can be before the reported line. A timeout, unavailable compiler, or missing/unreadable PDF is reported as a failed build. **Build → Stop Compilation** cancels the active build. Runaway builds time out after 120 seconds. Use **View → Zoom In**, **Zoom Out**, or **Fit PDF to Window** for PDF zoom. **View → Show Page Number** enables a floating page badge inside the preview; it is off by default and is never added to the PDF. **⌘E** or **File → Export PDF…** saves `main.pdf` beside `main.tex` (using the actual main-document filename). It compiles pending edits first, even when Auto is off. The exported PDF appears immediately in the Files sidebar and remains listed when you reopen the project. Click a PDF in Files to show it in the preview pane, in the same window, while your source stays in the editor; **Back to Document PDF** returns to the compiled PDF. File → Reveal Exported PDF in Finder locates it.

**Source ↔ PDF navigation:** double or triple click a source word to jump to its PDF location. Triple click PDF text to open the corresponding source file and select the word. **⌘J** jumps from the source cursor; **⇧⌘J** jumps from a PDF text selection. These commands are also in the Navigate menu. A source jump saves and rebuilds pending edits, including with Auto off. Reverse jumps from an outdated PDF first rebuild; click again when compilation finishes. The mappings come from SyncTeX, with word refinement inside mapped lines and boxes. Macros, equations, generated content and unusual text transformations can resolve to a containing line or typeset box rather than an exact word. Navigation highlights do not become PDF annotations or alter exports.

The app does not currently contain a ChatGPT panel or microphone. You can keep this Codex chat beside the editor. Voice conversation is a separate feature of the ChatGPT/Codex desktop app, subject to its availability and usage limits.

## File actions

Right click anywhere in Files for the same items as the File menu, plus New File and New Folder in the folder you clicked (or the file's folder, or the top of the project on the empty area). On a file, the menu also has Open, Open With Default App, Rename, Duplicate, Copy Path, Copy Relative Path, Reveal in Finder, File Info, and Delete. Delete acts at once, without a confirmation, and moves the file to the Trash, so it can be put back from there. Deleting the open file discards its unsaved edits; deleting the main document makes another .tex file the main document. TeX files also offer Set as Main Document. File Info shows size, creation/modification dates, type and full path, plus available PDF metadata and page count.

Renaming preserves the extension (adds it if omitted), rejects existing destinations, and updates the open source/main-document/export references. Pending source edits are saved first. Renaming a main TeX document recompiles it; future exports use its new stem. References inside TeX, such as `\input{chapter}`, must be updated manually when an included file is renamed. Renaming an exported PDF does not rename its TeX source; future exports still use the main TeX filename. Duplicate copies the file beside the original with a unique name.

**Drag to move.** Drag a file or folder in Files onto a folder to move it there, onto a file to move it beside that file, or below the last row to move it to the top of the project. The open file, the main document and the exported PDF follow, as with a rename; references inside TeX such as `\input{chapter}` are not rewritten. A folder can't go into itself, nothing replaces a file or folder of the same name (Bivio says which one is in the way), and moves wait while a build runs. To move several at once, Shift-click (a range) or Command-click (one by one) to select them, then drag any of them; this only selects, it doesn't open files or folders, and an item inside a selected folder moves with the folder. Dragging an item out to Finder copies it; it never leaves the project.

## Files and recovery

- Source files stay in the project folder you opened.
- Each saved file's preceding version is stored in `.bivio/backups/`, mirroring its relative path. This is a single previous version, not full history.
- Temporary builds and logs live in `.bivio/builds/`. Older builds are pruned, while the currently displayed successful build is retained. **Build → Delete Old Builds…** deletes all the others when you choose, after saying how many there are and how much space they take; the build in the preview is kept, so the PDF and source ↔ PDF navigation keep working.
- `.bivio/project.json` remembers the main document. Older `.folio` project data migrates automatically on opening; settings and recovery files are preserved, and conflicting files are never overwritten.
- Bivio's package cache and writable example copies live in `~/Library/Application Support/Bivio/`.
- If the current file changed externally while you have unsaved edits, Bivio asks whether to reload or save your edits separately instead of silently overwriting it.

The UI test project is disposable test material, but any edits you have made there are preserved. You may use File → Reveal Project in Finder to locate it.

## When Bivio stops responding

A watchdog inside Bivio notices when the app stops answering for a few seconds, or when its threads start piling up, and saves a diagnostic report to `~/Library/Logs/Bivio/`. **Help → Show Diagnostic Reports** opens that folder; **Help → Save Diagnostic Report Now** saves one on demand. A report lists Bivio's threads and, where macOS allows it, the call stack of each, with the queue it was working for: Bivio's own work runs on queues named `Bivio.build`, `Bivio.syncTeX`, `Bivio.agentBridge` and so on, and the rest belong to macOS. The newest 10 reports are kept. They stay on your Mac; Bivio never sends them anywhere. Compiles, PDF updates, SyncTeX lookups and agent requests also appear as intervals in Instruments' Points of Interest track.

**Projects in iCloud Drive.** When the service behind a folder stalls (iCloud Drive most often, or a network or external disk), anything that reads the folder waits, sometimes for minutes. Bivio asks the project folder to answer before touching it and gives up after half a second instead of freezing: your edits stay in the editor and are saved once it answers, compiling and opening files wait with a message, a project waits to open at launch, and quitting with unsaved edits asks instead of hanging. The check for outside changes runs in the background. If iCloud Drive stays stuck, `killall bird fileproviderd` in Terminal restarts it (macOS starts it again by itself); keeping projects in a folder that isn't synced avoids it altogether.

## Build from source

This prototype targets Apple Silicon Macs with macOS 14 or newer. It uses Swift, AppKit, and PDFKit. The existing Command Line Tools on this Mac can build it; the full Xcode app is not required by this build script.

See [BUILDING.md](BUILDING.md) for dependencies, building, safe installation, MCP/skill updates and the test workflow. Run `./scripts/build.sh` in this folder. The bootstrap script copies Tectonic from this Mac's existing runtime. It reuses an existing package seed; `TECTONIC_CACHE_SEED` can select another cache. Example projects are self-contained under `Examples/`. To bootstrap on another Mac, replace those two source paths with a Tectonic binary and its package cache. The installed app itself does not depend on Codex's runtime or those bootstrap paths.

`build/Bivio.app` is the build output. Signing is staged in a temporary directory to avoid cloud-folder metadata races; the installed copy in `~/Applications` is separately signed and verified: ad hoc, or with a local identity from `scripts/make-signing-identity.sh`, which lets updates keep macOS privacy permissions (see BUILDING.md). This personal build is not Apple-notarized for distribution.

**One Bivio at a time.** Each build leaves a copy of Bivio that macOS knows by the same app ID as the installed one, and two copies running together fight over the settings, the agent socket and macOS's privacy permissions (each Allow for Documents went to one copy and was taken from the other, which asked again at once). So opening Bivio or a file while Bivio is running brings the running one to the front and opens the file there, and opening a build when an installed Bivio of the same or a newer build exists opens the installed one. To run a build itself, quit Bivio and use `open build/Bivio.app --args --this-copy`.

## Test evidence and limits

Tests live in `tests/`, one suite per area, each covering specific source files. `scripts/test-changed.sh` runs only the suites that cover what changed since the last git commit (`--all` runs everything); see `TESTING.md`. The app is an early personal test build. It does not yet provide collaborative editing, full language-server completion, arbitrary external TeX tools such as Biber, or App Store distribution.

## Design and third-party components

The interface follows familiar LaTeX-editor conventions: project files, source/PDF split, manual/automatic compile, and diagnostic output. No Overleaf or Texifier proprietary code or assets were copied. Overleaf's public compilation guide informed the interaction model: https://docs.overleaf.com/getting-started/recompiling-your-project

Tectonic is a separate bundled open-source compiler: https://tectonic-typesetting.github.io/ (MIT licensed). The starter cache contains TeX Live resources under their respective licenses. Check their licenses before redistributing the app. SyncTeX by Jérôme Laurens is bundled as a standalone helper linked to system zlib. Its official source and pinned revision are recorded in `Vendor/SyncTeX/UPSTREAM.md`; its MIT license is included in the app. macOS supplies AppKit and PDFKit.

## Browsing packages

A narrow bar down the left edge of the window has three icons: **Editor** (a page: files, source and PDF; selected when the app opens) **Packages** (a box: the package browser), and **Symbols** (a function symbol: handwriting lookup). Hover over an icon to see its name. One click switches between them, all in the same window; File → Editor (⌘1) and File → Packages (⌘2) do the same. Search by name or by what a package does (for example `coloured boxes` or `longtable`, which is found inside the `tools` bundle), filter by topic, or show only installed packages. Each package shows its summary, whether it is installed, version, license, topics, the packages it needs, and its description.

- **Install** downloads that one package and the files it needs. It is the only way the browser downloads anything.
- **Uninstall** appears for packages you installed (with Install here or in the Install bar). It removes that package's files; packages it pulled in are listed separately and can be uninstalled on their own. Packages that ship with Bivio can't be uninstalled, so basic documents always compile. A green check beside a package's name means it is installed.
- **Import command** shows the line a document needs, such as `\usepackage{booktabs}` (or `\documentclass{…}` for a class).
- In descriptions, LaTeX that produces something (maths, and commands that draw something such as `\fbox{…}`) is shown like a displayed equation: the code centred on its own line with its typeset result centred just beneath, before the text continues. Commands with nothing to show, such as `\footnote` or `\usepackage{…}`, stay in the sentence as small code chips. Previews are compiled from installed packages only; anything that can't be compiled shows as code alone.
- **Add to Document** inserts `\usepackage{…}` after the open document's last `\usepackage` line (⌘Z undoes it) and refuses duplicates.
- **View on CTAN** opens the package's ctan.org page in your web browser.

The list comes from TeX Live's package database (3,950 LaTeX packages and classes, 2.2 MB); see `Vendor/TeXCatalog/UPSTREAM.md`. 2,905 of them are in Bivio's compiler; the others are newer and use the CTAN installation path when compatible with the selected compiler.

## Packages and images

Use `\usepackage{packagename}` in your source. If it isn't installed, the build stops and the Install bar names it; clicking **Install** downloads it, plus the files it depends on, into the app cache. After that it works offline. AI assistants connected to the app see missing packages in the build result but cannot install them. This has been verified with a previously uncached `enumitem` package. There is no separate TeX Live package-manager UI; external build tools and arbitrary system binaries are not installed by this process.

Place images in your document folder, for example `images/plot.png`, and use:

```tex
\usepackage{graphicx} % in the preamble
% inside the document:
\includegraphics[width=0.8\linewidth]{images/plot.png}
```

PNG and PDF figures have been compiled and their embedded image/form objects verified. PNG, JPG and JPEG images appear in Files with image icons, including files in subfolders. Newly added images are detected automatically. Click an image to show it in the preview pane without replacing the source editor; right-click for Rename, File Info, Duplicate and other file actions.


## Agent access and Codex skill

Bivio has a local MCP interface with 34 tools for the live editor, source files, builds, exports, file actions and SyncTeX navigation. The Codex skill is installed as `$bivio`, and the local plugin is `bivio@bivio-local`. Start with `get_state`; edits use the live buffer's hash and project session ID. See [MCP/README.md](MCP/README.md) for setup, tool behavior, connection details and limits. The skill includes a deterministic MCP client fallback when a chat has not loaded the native plugin tools. Screenshots are still used for visual UI review.

## Draw a symbol

Choose **Symbols** in the left activity bar or press **⌘3**. Draw one symbol with the mouse or trackpad; the app ranks nearby shapes and shows their LaTeX commands and required packages. You can also search by command or package name. Undo Stroke and Clear let you adjust the drawing. Recognition runs entirely offline using the Detexify catalog and handwriting examples.

Choose a result, then **Insert** to replace the selection you had when you opened Symbols. Automatic mode adds inline math delimiters when a math command is inserted into ordinary text, and uses the command directly inside existing math. Command only and Inline math provide explicit alternatives. Insertion supports Undo. If the document changes while Symbols is open, return to the editor and choose the insertion position again. **Copy Command** and **Copy Package Lines** are available; package lines are not added or installed automatically.

The catalog contains 1,098 symbols, with handwriting examples for 1,072. Matches are approximate alternatives, not probability estimates. The MIT code/catalog licenses, ODbL handwriting-data license, pinned upstream sources and regeneration details are recorded in `Vendor/Symbols/UPSTREAM.md` and included in the app's licenses.

## Editor appearance

The source editor automatically underlines spelling mistakes using the macOS spelling dictionaries. Right-click an underlined word for suggestions or the native Ignore/Learn Spelling actions. Automatic correction stays off, so checking does not rewrite your source. The native Spelling and Grammar context submenu lets you toggle checking while typing.

Checking is LaTeX-aware: headings and formatted prose are checked, while command names, math, comments, citation/reference keys, file paths, URLs, common macro definitions and code/verbatim environments are skipped. This is a lexical filter, not a full TeX interpreter: custom macros, custom environments and unusual category-code changes may need manual review. Dictionary language follows macOS spelling settings.

Open **Bivio → Settings… (⌘,)** to choose an installed monospace font, text size (10–32 pt), System/Light/Dark/Solarized color scheme, and line spacing. A sample previews each change, and the source editor updates immediately. These preferences are saved across projects and app restarts. Reset Editor Appearance restores the defaults. Editor appearance does not alter your LaTeX source or the PDF typography.

Settings also includes **Default compiler** (initially the bundled XeLaTeX) for new projects, and **Project compiler** for the current project. Existing projects retain their own compiler. If the default requires a TeX Live installation that is absent on this Mac, new projects use the bundled compiler.

## Keyboard shortcuts

Settings now groups Compilation, Editor and Shortcuts into separate panes. Shortcuts starts with Overleaf’s documented Mac defaults: **⌘B** bold (`\textbf`), **⌘I** italic (`\textit`), **⌘/** toggle comments on selected lines, and **⌘Enter** compile. **⌘S** remains the native Save command. The Insert menu shows current assignments and also offers section, equation, figure, list, table, inline math, fraction and reference snippets. These extra snippets start unassigned because they have no common default in the referenced shortcut list.

To customize, click a shortcut and press a Command or Control combination. Escape cancels; Delete clears an assignment. Reserved and duplicate combinations are rejected. Restore Default Shortcuts resets assignments. Formatting preserves selected text and supports Undo. Source insertion shortcuts are enabled while the source editor has focus.

Reference: https://docs.overleaf.com/navigating-in-the-editor/keyboard-shortcuts

### Tab completion

Type a command and press **Tab** to add its arguments: `\frac` then Tab gives `\frac{}{}` with the cursor in the first pair of braces. Tab moves to the next argument and, after the last one, past the closing brace; **⇧Tab** goes back. Commands typed inside an argument nest, so `\frac` Tab `\sqrt` Tab `2` Tab Tab `3` Tab gives `\frac{\sqrt{2}}{3}`. Insert menu snippets use the same stops: Insert → Fraction selects `numerator`, and Tab then selects `denominator`.

Bivio knows the arguments of common LaTeX and amsmath commands, of commands defined in the open document with `\newcommand` or `\DeclarePairedDelimiter`, and of commands already used at least twice in the document with the same number of braced arguments. After a partial name such as `\fr`, **Escape** (the standard macOS completion key) lists LaTeX commands, this document's most used first; choosing one with Return also adds its braces. All of this is read from the open document when you press the key. Nothing is stored or sent anywhere. Anywhere else, Tab still indents with four spaces.

**Settings → Editor → Package reading size** separately controls package descriptions and their code/math examples (10–32 pt). It updates the current description immediately and stays saved across launches, independently of the source editor font size.

## License

Bivio is released under the MIT License; see `LICENSE`. It bundles Tectonic, TeX Live files, SyncTeX and Detexify's symbol data, each under its own license; see `THIRD-PARTY-NOTICES.md`.
