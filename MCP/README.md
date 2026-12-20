# Bivio MCP

This local integration controls the running macOS app rather than compiling an unrelated copy of the project. The installed app owns editor state and performs the same save, build, export, file and SyncTeX operations as its UI. Source files are not uploaded to a service.

## Installed entrypoints

- App: `~/Applications/Bivio.app`
- Local plugin: `bivio@bivio-local`
- Codex skill: `skills/bivio/SKILL.md` inside the installed plugin (`bivio:bivio`)
- Standalone MCP server: `node ~/Applications/Bivio.app/Contents/Resources/MCP/server.mjs`
- Deterministic MCP client: `skills/bivio/scripts/bivio.sh` inside the installed plugin

The server/client bundles are self-contained JavaScript built with the official MCP SDK; they require Node.js, which is already installed on this Mac. The launcher checks PATH, `/opt/homebrew/bin/node`, and `/usr/local/bin/node`. An MCP host can launch the app's `Contents/Resources/MCP/run.sh` as a stdio server. The server advertises its tools even if the app is not running, and starts the installed app when a tool needs it. Explicit `--socket PATH` selects an existing test app and disables auto-launch.

Plugin installation uses `codex plugin marketplace add <this folder>/marketplace` followed by `codex plugin add bivio@bivio-local`. The existing marketplace and plugin identities are retained on updates. The plugin bundles both the skill and fallback client; a separate copy in `~/.codex/skills/bivio/` is unnecessary and creates duplicate discovery entries. Resolve the fallback path relative to the loaded plugin skill rather than hardcoding a versioned cache directory. Current chats may not refresh their native tool catalog; the skill's MCP client works without a chat restart.

## Live editor workflow

Call `get_state`, then use its `session_id` for project tools. `read_file` returns the unsaved editor buffer when that file is open; otherwise it reads disk. `apply_edit` requires the returned `expected_sha256` and non-overlapping `{start_utf16, length_utf16, text}` edits against the original text. These are UTF-16 offsets, matching JavaScript strings. Invalid ranges and boundaries inside surrogate pairs are rejected. The edit enters the real NSTextView and has ordinary undo support. Normal autosave remains active, including when Auto compilation is off.

The agent cannot silently overwrite a stale read, a changed project session, or an external disk edit conflicting with the current unsaved buffer. Conflicts are structured tool errors, not modal prompts. Refresh state/text and reconcile before retrying.

`compile` saves the current buffer and waits for a build, returning success, timing, generation, and file/line diagnostics. Failure is returned as `success: false`; `summary` and `suggestion` give the same explanation shown in the failure strip above the PDF and at the top of the build log, and `failure` identifies a known runtime failure category when available. Each issue includes `severity` (`error` or `warning`); an unlocated diagnostic has an empty file and line zero. `get_build_log` preserves the full compiler output. The displayed PDF remains the last successful build. Check `get_state.pdf_current` before using it as evidence of current source. `export_pdf` builds if necessary, rejects failed/stale builds, writes beside the main `.tex` with the same stem, and returns its absolute destination.

`jump_to_pdf` maps a one-based source line/column to a PDF page/box. Returned PDF coordinates are points from the media box's bottom-left; use them with `jump_to_source` to open/select the mapped source. Math and generated text can resolve to containing lines/boxes rather than exact words. Navigation uses the app's existing callbacks and ignores superseded queries.

## Tools

The 34 tools cover:

- State and source: `get_state`, `list_files`, `read_file`, `open_file`, `apply_edit`, `save_file`, `create_file`.
- Projects: `open_project`, `create_project`, `set_main_document`, `set_options`.
- Builds/output: `compile`, `cancel_build`, `get_build_log`, `export_pdf`, `get_pdf_text`.
- File actions: `rename_file`, `duplicate_file`, `get_file_info`, `reveal_file`, `open_external`.
- Navigation: `jump_to_pdf`, `jump_to_source`, `activate_view`.
- Settings/shortcuts: `get_settings`, `set_settings`, `list_shortcuts`, `set_shortcut`, `execute_latex_command`.
- Package catalog: `search_packages`, `get_package`.
- Symbols: `search_symbols`, `recognize_symbol`, `insert_symbol`.

`bivio://state` is also exposed as a read-only MCP resource. Discover exact argument schemas through `tools/list` or the client `--list` command. `set_options` reflects the app's available compilers; inspect `get_state.engine` and `engines`. Current app builds do not download packages: missing packages are reported and the user installs them through the app. The legacy offline argument is accepted for compatibility but does not enable downloads.

A filename rename preserves extensions, rejects collisions and updates open/main/export references. It does not rewrite `\input`, `\include` or `\includegraphics` references. Renaming an exported PDF does not change its source filename. File Info includes size/dates/type and available PDF properties.

## Local connection and limits

The app listens on an owner-only Unix socket under `~/Library/Application Support/Bivio/Agent/`. The normal endpoint is `bivio.sock`. Its directory is mode 0700, its socket mode 0600, and the app verifies the connecting peer UID. There is no TCP/HTTP listener or remote account. The default stdio MCP provider talks to this endpoint. Separate review apps/tests use their own socket.

Project file tools are scoped to the open project, reject `..`, resolve symlink boundaries (including new subfolders), and deny internal `.bivio` paths. Explicit open/create-project tools can choose another local project. Requests have IDs, deadlines and size limits. Edits require content hashes; project requests require session IDs. No arbitrary shell execution tool is exposed. Opening a file in its default application follows normal macOS handlers.

A timed-out/disconnected client does not imply an already-started action was rolled back. Inspect state before retrying a mutation. The integration controls the same user's local app; it is not a security boundary against other processes already running as that user. Images/PDFs are inspected through metadata or their app views rather than returned as source text. Screenshots remain necessary for visual layout review.

## Build and tests

`npm ci && npm run build` in this directory regenerates the bundled server, deterministic client and local plugin skill. The app build script includes the bundles in Resources/MCP. The package lock pins the official MCP SDK and schema dependency. Validation used the official SDK client over stdio and the real running app over the private socket, not mocked app responses.

The current test registry is in `../tests/TestRegistry.swift`; `../scripts/test-changed.sh --only agent-bridge,compiler` runs the relevant suites. The standalone integration script accepts `BIVIO_TEST_ROOT` and `BIVIO_TEST_SOCKET`; use only disposable fixtures. Do not run it on a real user's project. The tests include live unsaved reads, stale/overlapping/invalid edits, disk conflicts, traversal/symlink rejection, compile failure/recovery, stale-export refusal, file/main-document actions, SyncTeX round trips, session changes and prompt compiler cancellation. Skill validation checks frontmatter and UI metadata; its fallback client is tested against the installed app.

## Recent feature workflows

`get_settings` returns `values`, valid `choices`, setting scopes and a `settings_sha256`. `set_settings` requires that hash and a nonempty patch. The source font name/size, color scheme, spacing and package reading size are app-wide; `default_engine` applies to new projects; `project_engine` changes only the current project and can rebuild it. Invalid patches are validated before any preferences change. Stale reads return `SETTINGS_CONFLICT`. External engines must already be available, and no packages or fonts are installed implicitly.

`list_shortcuts` returns IDs, default/current keys and modifiers. Assign or clear one through `set_shortcut` with the current settings hash, or use `reset_to_default` for one ID or `all`. Reserved and duplicate bindings return `SHORTCUT_CONFLICT`. `execute_latex_command` takes a listed editing command, source `expected_sha256`, and explicit UTF-16 selection in the currently open `.tex` file. Its native operation supports Undo and normal autosave; `compile` remains a separate tool.

Package lookup runs against the bundled catalog, returning full descriptions, imports, dependencies, licenses and installed-file names. `get_package` takes an exact catalog name from search results. Package downloads/uninstalls remain user actions in the app; these tools only read catalog state.

Symbol search returns catalog IDs, LaTeX commands, required imports and text/math modes. Recognition accepts 1–32 stroke arrays (up to 2,048 points each) in a top-left coordinate system with downward y; translation and scale are normalized. Coordinates must be finite and within ±1,000,000. Recognition runs locally on a background worker and does not change the drawing or buffer. Distances rank shapes and are not confidence probabilities. `insert_symbol` uses a returned ID plus the live source hash and explicit selection. Automatic, command-only and inline-math insertion share the native app path. Import lines are not added automatically.

`activate_view` can open Editor, Packages, Symbols, or Settings (Compilation/Editor/Shortcuts pane). `get_state` reports `active_view`, `settings_visible`, `settings_pane` and `settings_sha256`. Activity view and Settings visibility are separate because Settings is a separate window. `open_file` shows image/PDF files in the native preview pane; `open_external` explicitly opens another app. These tools do not return screenshot/image bytes; use native visual inspection for layout.

See [../BUILDING.md](../BUILDING.md) for updating the app, generated MCP bundles and installed plugin together. The official-SDK integration suite discovers all 34 advertised tools and exercises these feature workflows alongside source, compile/export, file and SyncTeX regressions.

## Importing a PDF (Windows)

`import_pdf` takes absolute `pdf_path` and new `project_path` paths, and needs no `session_id`. It rebuilds the PDF as a project with editable source, offline and in a sandbox, and returns `project_path`, `opened`, `report`, `warnings` and the new `state`. The project opens only if the current work has not changed. `get_state.importing_pdf` reports activity. The project keeps the PDF as `original.pdf`.

`get_pdf_image` returns one page as a PNG image (MCP image content, with its size and region as JSON beside it): the built PDF by default, or a PDF in the project with `path`, such as `original.pdf`. Comparing the two pages shows what an import got wrong, which text alone doesn't: spacing, math, tables and drawings. Images are at most 1568 pixels on the longer side; `region` (PDF points from the page's bottom-left, as `jump_to_pdf` returns) zooms in. Both tools are listed on Windows only, so the count there is 36.

## Preview controls

The app uses File → Export PDF and a View menu for Zoom In, Zoom Out, Fit PDF to Window, Build Log and Show Page Number. The old preview footer controls are removed. The optional page badge defaults to off and never changes PDF contents.

`get_state` reports `pdf_zoom` (scale), `pdf_fit`, `build_log_visible` and the saved `show_page_number` preference. `set_options` accepts `pdf_zoom: "fit"` or a numeric scale in 0.25–4 and `build_log: true/false`. `set_settings` accepts `show_page_number` under the usual settings hash guard. The tool count remains 34.
