# Security model: packages and compilation

Bivio compiles documents and installs LaTeX packages from the internet. TeX is a programming language, so every document, and every package a document loads, is code. This file covers what that code could do, what stops it, and what is still trusted. None of these protections depend on the source code being secret.

## Threats

1. **A tampered download.** CTAN's `mirror.ctan.org` redirects to roughly a hundred mirrors run by third parties. A compromised or out-of-date mirror, or a network attacker, could serve different files.
2. **A malicious package or document.** Even a genuine package from TeX Live could be written to cause harm, and so could a document someone sends you. Tectonic's `--untrusted` and TeX Live's `-no-shell-escape` only stop shell commands. They do not stop `\input`/`\openin` reading any file (for example `~/.ssh`) into the PDF, or `\openout` writing anywhere (for example `~/Library/LaunchAgents`). See CVE-2026-105744 (Tectonic in Docling), CVE-2026-85618, CVE-2025-26525 and CVE-2023-32700 (LuaTeX ran shell commands with shell escape off). TeX Live 2026 also dropped `openin_any`. Filters that scan the text are bypassed by `^^2f` escapes, `\csname` and macro-built names, so the defence is not a text filter.
3. **A package installed in place of the one you meant.** This could be a look-alike name, a file shipped by several packages, or a dependency list that pulls in extra packages.
4. **A malicious archive.** Paths with `..` or absolute paths, symbolic links, programs, or a huge download.

## Safeguards

| Threat | Safeguard | Where |
|---|---|---|
| 1 | Every CTAN archive must match the **SHA-512 checksum and byte size TeX Live published** for it (`containerchecksum`/`containersize` in `texlive.tlpdb`), which the bundled catalog carries. A package without them, or a download that differs, is refused before it is unpacked. Which mirror answered doesn't matter: only TeX Live's exact bytes are accepted. | `PackageInstaller.download`, `InstallPolicy.matches`, `scripts/make_catalog.py` |
| 1 | HTTPS only, including every redirect. Ephemeral session (no cookies or cache), TLS 1.2+. The download stops once it passes the expected size. | `ArchiveDownload` |
| 2 | **Every compile runs in a macOS sandbox that denies everything by default.** It can read system folders, the compiler, the project, its output, the package folder, fonts and the TeX installation, and nothing else in your home folder. It can write only the output folder, a private temporary folder made for that build, and the compiler's own cache (for TeX Live, a cache folder Bivio keeps for the project; see *Private build folders* below). It can run only the compiler (for TeX Live, its programs plus `sh`, `perl` and plain Unix tools). It has no network access except for a built-in build after a click on Install. It has no Launch Services, Apple Events or mounting, which are the routes of published escapes from allow-by-default profiles. Paths are passed as parameters, never pasted into the profile. Without `sandbox-exec` the compiler does not run. | `Sandbox.swift`, `Compiler.build` |
| 2 | The SyncTeX helper, which parses files a build wrote, runs in the same kind of sandbox, read-only and without network. | `SyncTeX.query` |
| 2 | Environment variables that redirect code or settings are removed before any tool runs (`DYLD_*`, `TEXMF*`, `TEXINPUTS`, `TECTONIC_*`, `LUA_*`, `PERL5*`, `BASH_ENV`, …). | `Sandbox.cleanEnvironment` |
| 2 | Shell escape stays off for every engine. | `Compiler.build` |
| 3 | Only a click on Install (never the agent bridge or MCP tools) installs anything. Names must be plain `.sty`/`.cls` file names in the catalog or the compiler's bundle. A file shipped by several packages comes from the package named after it. One install brings at most 60 packages. The status line names every package downloaded. | `AppPackages.swift`, `PackageInstaller.install`, `PackageCatalog` |
| 3 | A font or core file a failed built-in build reported missing (XeTeX's "Font … not loadable", xdvipdfmx's missing `.pfb`/`.otf`/`.enc`) is offered on the Install bar only when it is a plain file name the compiler's bundle lists. Install then allows one sandboxed download build, the same as for a package the bundle has; a name in a log never downloads anything by itself. Fonts reported by TeX Live engines are not offered. | `PackageInventory.missing`, `missingFontFiles`, `AppPackages.installMissingPackages` |
| 4 | The seed cache in the app holds the core LaTeX files and fonts (`tests/cache-warmup/core-files.txt`, from Tectonic's bundle with the pinned Tectonic when the app is built). At launch, files the seed has and the user's cache lacks are copied in: plain files only, into the folder of the same bundle, never over an existing file. | `scripts/build.sh`, `scripts/texcache_audit.py`, `TeXCacheSeed.apply` |
| 4 | Archive entries are listed first, and any absolute path or `..` refuses the whole archive. tar keeps no owners, permissions, ACLs, flags or extended attributes. Only regular files with plain TeX names are copied, never symbolic links or hidden files. Files are set to mode 644, never executable, and never written over an existing file or one the bundle provides. An archive with a Mach-O or ELF program among its TeX files is refused. | `PackageInstaller.unsafeEntry`, `unpack`, `copyFiles`, `InstallPolicy` |
| 2 | On Windows, PDF import: a PDF from someone else is parsed by `pdf2tex.exe` in the AppContainer sandbox: a copy of the PDF to read, one private folder to write, no network, and limits on time and memory. Only `main.tex`, `import-report.json` and `images/imageN.png`/`.jpg` are accepted from it, as ordinary files within size limits, and they are copied into a new folder, so neither links nor the sandbox's permissions reach it. | `windows/core/src/pdfimport.rs` |

Failures are closed: any refused check rolls back what the install added.

## Private build folders

Added after an audit on 2026-12-03. These build on the sandbox above.

- **TeX Live's per-user folders are read-only to builds.** TeX Live searches `~/Library/texlive/<year>/texmf-config` and `texmf-var` (and `~/.texlive<year>/…`) before its own files, in every run, in Bivio or not. A document's Lua (LuaLaTeX) or a project's `latexmkrc` (Perl, run by latexmk) that could write there could plant a class or package that later runs *outside* the sandbox, in TeX Live used from Terminal or another editor. Builds can read those folders but not write them. LuaTeX's font cache and other writable TeX Live data go in a folder Bivio owns, `~/Library/Application Support/Bivio/TeXLive/<project>/texmf-var` (`TEXMFVAR` and `TEXMFCACHE`), one per project, so a file one project plants there is never seen by another. The first LuaLaTeX build of a project takes a few seconds longer while that cache fills. (`Compiler.texLiveData`, `Compiler.build`)
- **No shared temporary folder.** The user's temporary folder (`/var/folders/…/T`) holds other apps' working files. Each build gets its own temporary folder inside its output (`TMPDIR`, `TMP`, `TEMP` point at it), which is removed when the build ends; the SyncTeX helper gets none. (`Sandbox.temporary`, `Compiler.build`)
- **Runaway compiles stop on their own.** Each compiler process, and the SyncTeX helper, runs with a processor-time limit (`RLIMIT_CPU`: the build's timeout plus 60 seconds, 30 for SyncTeX), set just before the sandbox starts. The kernel enforces it, so a document stuck in an infinite loop stops even if Bivio quits, crashes or is killed while it compiles, and it also reaches programs latexmk starts. (`Sandbox.cpuSeconds`, `Compiler.build`)
- **Rules name real paths.** Folders under `/var`, `/tmp` and `/etc` reach the sandbox profile, and the agent folder checks, as `/private/var/…`, `/private/tmp/…` and `/private/etc/…`: the only spelling the sandbox matches, and the one the forbidden-folder list uses. (`Sandbox.real`)

## Projects and agents

A downloaded project, or an AI agent misled by text in one, could misuse the app's own features. Bivio applies these limits:

- **Agents open only documents.** The agent tool `open_external` opens only PDFs, images and the text-source types. It never opens `.terminal`, `.command`, `.app`, `.workflow`, `.fileloc` or other types macOS runs or launches when opened. Agents can't create such files: new files must be text sources, and renaming keeps the extension.
- **Agents ask before opening a new folder.** `open_project` opens a folder the user hasn't opened in Bivio only after the user agrees in a sheet, whose default button declines. Agents can never open the disk root, the home folder or a folder above it, system folders, hidden home folders (`~/.ssh`) or `~/Library`. Cloud-synced folders inside `~/Library` are the exception.
- **A project stays inside itself.** The main document named in `.bivio/project.json` must be a `.tex` file inside the project. A symbolic link to a file outside the project is neither listed nor opened. Builds go only into a real `.bivio/builds` folder that belongs to the user, never through a link.
- **The agent bridge can't be used to exhaust the app.** Connections are handled on one queue, driven by socket events, so a connection waiting to send its request holds no thread. At most 16 are open at once; when full, the oldest one still sending is closed, so idle connections can't lock out a real request. Replies an agent doesn't take within 30 seconds are dropped. (`BivioAgentBridge`, `Tuning.Agents`)
- **The Claude panel (Windows) gets project tools only.** It runs the same tool code as the agent bridge, in the window, so the same limits apply, and it has no tool for packages, `open_external` or opening folders. Text in project files, PDFs and logs can still steer Claude, so its edits land in the editor, where they can be seen and undone. Messages go from the window to `api.anthropic.com` only (the window's content security policy allows no other API host) and only after the user agrees, once, to what is sent. The API key is kept in Windows Credential Manager, and only a key of the API's form (`sk-ant-…`) is saved. (`windows/src/chat.ts`, `windows/src-tauri/src/claude.rs`)
- **The agent bridge is private.** It is a Unix socket in a `0700` folder with mode `0600`, accepts only the same user, caps requests at 4 MB and times them out. Any program running as you can still drive it; that is the usual trust boundary for a local app.

## Distribution (download link)

Bivio is distributed as a direct download, not through the Mac App Store. For Gatekeeper to open it without warnings, and for the protections above to mean anything to users, each release needs:

1. **Developer ID signing with the hardened runtime**, including the bundled `tectonic` and `synctex`.
2. **Notarization** by Apple, with the ticket stapled to the app or disk image.
3. **A build from a clean CI runner**, not a developer Mac. That means no tool caches or `/tmp` fallbacks: `scripts/build.sh` currently takes Tectonic from a local cache and may take its package cache from `/private/tmp`. Tectonic should be pinned to an official release and its SHA-256 checked.
4. **An HTTPS download page** that publishes the SHA-256 of each release.
5. **Signed updates**, for example Sparkle with an EdDSA key, if the app updates itself.

The Mac App Store's own sandbox is not required for direct downloads. It would also conflict with how Bivio runs its compilers.

## Open items for review

- **Pinned Tectonic download: resolved 2026-12-02.** `scripts/build.sh` fetched the official 0.17.0 release, which matched its pinned SHA-256 and held only `tectonic`, and the app now bundles it. All 20 suites (306 checks) pass with it. The Tectonic used before then, from a tool cache on the developer's Mac, reported the same version but was a different file. It is no longer used.
- **Private vulnerability reporting: resolved 2026-12-02.** It is turned on for the repository, so the reporting route below works.
- **Signing identity and notarization credentials.** `scripts/release.sh` needs a Developer ID Application certificate and a `notarytool` profile. Hardened-runtime signing was checked ad hoc: the compiler, package-installer and SyncTeX suites pass with it.
- **CI and CodeQL: resolved 2026-12-02.** `.github/workflows/ci.yml` passes every suite on GitHub's `macos-15` runner, including the window suites; the real TeX Live checks skip there because MacTeX isn't installed. CodeQL's first scans (Swift, JavaScript and Actions, `security-extended` queries) found nothing. The CI check is required on `main`, and Dependabot alerts are on.
- **Test code ships in the app.** `build.sh` compiles `tests/*.swift` into the app binary. Test entry points run only with `--test` and other test flags, but a release build should leave them out.

## Reporting a vulnerability

Report security issues privately through GitHub's private vulnerability reporting for this repository, not in public issues. Include the steps to reproduce and the version affected.

## What is still trusted

- **TeX Live's maintainers and the catalog in this repository.** The checksum proves a file is the one TeX Live published, not that it is harmless. Harm from a genuine package is limited by the sandbox. The catalog is only as good as the `texlive.tlpdb` it was made from. `scripts/refresh_catalog.sh` refreshes it only from a database TeX Live signed (the key is pinned by fingerprint), recently, and no older than the last one (see `Vendor/TeXCatalog/UPSTREAM.md`). Review catalog diffs like code.
- **Tectonic's package bundle** (`relay.fullyjustified.net`), used only by a build after a click on Install, and by `scripts/build.sh` to fill the seed cache the app ships. It comes over HTTPS, but Tectonic does not check each file's hash (the build checks each seed file's size against the bundle's index). Anything it delivers still runs only inside the sandbox.
- **The TeX Live installation on the Mac** (for pdfLaTeX, LuaLaTeX and TeX Live XeLaTeX). Its builds are sandboxed and can't write TeX Live's per-user folders (`~/Library/texlive`, `~/.texlive*`); they use a cache folder Bivio keeps for each project instead.
- **macOS's `sandbox-exec`, `tar` and PDFKit.** `sandbox-exec` is deprecated but still ships and works in macOS 27. If Apple removes it, builds stop rather than run unconfined. A crafted PDF from a build is displayed by PDFKit in the app process.
- **File names and sizes.** The sandbox allows `stat` anywhere, which path lookups need. A document can therefore test whether a file exists outside the project (and put the answer in its PDF), but it cannot read the file.
- **The vendored SyncTeX parser** (`Vendor/SyncTeX`, 1.31). CVE-2026-63729 is a use-after-free in older parsers triggered by a malformed `.synctex` file. The helper is sandboxed, and should still be updated to the TeX Live 2026 parser.

## Checks

`./scripts/test-changed.sh --only package-installer,compiler,package-catalog,agent-bridge` runs the security tests:

- swapped archives, missing checksums, `../` entries, symbolic links, hidden files, hidden programs, plain HTTP and malformed names are all refused
- `^^`-escaped reads and `\csname openout` writes outside the project fail
- a folder named like a sandbox rule adds no rule
- the network is reachable only for download builds
- every catalog entry carries a checksum
- agents can't open runnable files or folders the user hasn't opened, and are refused system, home and hidden folders
- a main document outside the project, links to outside files and a linked build folder are all ignored or refused
- a document can't read or write the shared temporary folder, and a build's own temporary folder is removed afterwards
- a folder granted under `/var` is really readable in the sandbox, and agents are refused `/etc`, `/private/etc` and `/var/db`
- a runaway compile stops at its processor-time limit with nothing else stopping it
- with TeX Live installed, LuaLaTeX's Lua and a project's `latexmkrc` can't write TeX Live's per-user folders, and a package one project plants in its TeX Live cache is invisible to another
