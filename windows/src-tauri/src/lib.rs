//! The commands the interface calls. Everything about TeX lives in bivio-core; this file holds
//! the app's state (the open project, the last good build) and the platform folders.

mod bridge;
mod claude;
mod updates;

use bivio_core::installer::{self, Inventory, Ledger, MissingPackage};
use bivio_core::pdfimport::{self, Importer};
use bivio_core::synctex::{Hit, ProjectSync, SyncTex};
use bivio_core::{compiler, BuildFolders, BuildRequest, CancelHandle, Compiler, Engine, FileEntry, Project, TexLive};
use serde::Serialize;
use std::collections::{HashMap, HashSet};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, Condvar, Mutex};
use tauri::ipc::Response;
use tauri::{Emitter, Manager, State};

struct AppState {
    project: Mutex<Option<Project>>,
    /// The project's files when changed_files last looked. Locked after `project`.
    seen: Mutex<Seen>,
    compiler: Arc<Compiler>,
    /// Which packages are installed, and which of them came with a click on Install.
    inventory: Inventory,
    ledger: Mutex<Ledger>,
    builds_root: PathBuf,
    /// The current project's last successful build. Locked after `project` when both are held.
    last_good: Mutex<Option<GoodBuild>>,
    /// One build, install or uninstall at a time.
    building: Mutex<()>,
    /// One PDF import at a time, beside any build. Its own Stop.
    importing: Mutex<()>,
    import_cancel: CancelHandle,
    /// SyncTeX for the last good build, read on first use: (build folder, parsed).
    sync: Mutex<Option<(PathBuf, Arc<ProjectSync>)>>,
    generation: AtomicU64,
    /// Counts projects opened: a build that outlives its project is thrown away.
    session: AtomicU64,
    /// False at startup while old sandboxes are cleared away and, on first launch, the bundled
    /// package cache is copied into place.
    cache_ready: Arc<(Mutex<bool>, Condvar)>,
    resources: PathBuf,
    /// App settings that live outside the window (settings.json in the app's config folder).
    settings_path: PathBuf,
    /// A file or folder passed on the command line (Open With, double-click on a .tex).
    startup_path: Option<String>,
}

/// What changed_files compares with.
#[derive(Default)]
struct Seen {
    /// None until the first look at a newly opened project.
    files: Option<HashMap<String, bivio_core::project::FileStamp>>,
    /// Counts Bivio's own writes and projects opened: a look that one of them overlaps is dropped.
    writes: u64,
}

impl Seen {
    /// Bivio itself wrote a file, so that isn't a change to report. A file not seen before still is,
    /// for the sidebar, unless `new` says the window knows about it.
    fn wrote(&mut self, p: &Project, path: &Path, new: bool) {
        self.writes += 1;
        let name = p.relative(path);
        if let (Some(files), Some(stamp)) = (self.files.as_mut(), bivio_core::project::file_stamp(path)) {
            if new || files.contains_key(&name) {
                files.insert(name, stamp);
            }
        }
    }
}

/// A successful build, with what it was a build of: the project's main document or compiler may
/// have changed since.
#[derive(Clone)]
struct GoodBuild {
    dir: PathBuf,
    /// The main document it built (followed through renames), and its name without .tex then.
    main: PathBuf,
    stem: String,
    /// The main document's folder then, relative to the project.
    main_dir: String,
    /// Where the build read the project from.
    source: PathBuf,
}

impl GoodBuild {
    fn pdf(&self) -> PathBuf {
        self.dir.join(format!("{}.pdf", self.stem))
    }
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct ProjectInfo {
    root: String,
    name: String,
    main: Option<String>,
    engine: Engine,
    files: Vec<FileEntry>,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct EngineInfo {
    id: Engine,
    title: &'static str,
    available: bool,
    place: Option<String>,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct TextFile {
    text: String,
    stamp: u64,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct BuildOutcome {
    #[serde(flatten)]
    result: compiler::BuildResult,
    generation: u64,
    /// Packages and fonts the document needs that aren't installed: offer Install.
    missing: Vec<MissingPackage>,
    /// The built-in compiler needs other files it doesn't have: offer Download.
    needs_download: bool,
    /// TeX Live can't start in the sandbox until app containers may read it: offer Allow.
    needs_sandbox_access: bool,
    /// MiKTeX can't run in the sandbox: offer to run it without, if the user chooses.
    needs_miktex_choice: bool,
    /// The project or its main document changed while this ran, so the result was thrown away.
    superseded: bool,
}

type Res<T> = Result<T, String>;

fn e<E: std::fmt::Display>(err: E) -> String {
    err.to_string()
}

fn info(p: &Project) -> ProjectInfo {
    ProjectInfo {
        root: p.root.to_string_lossy().into_owned(),
        name: p.root.file_name().map(|n| n.to_string_lossy().into_owned()).unwrap_or_default(),
        main: p.main.as_ref().map(|m| p.relative(m)),
        engine: p.engine,
        files: p.list(),
    }
}

/// The compiler for projects that haven't chosen one: the one picked in Settings if it's
/// installed, else the built-in one, else the first TeX Live engine.
fn default_engine_with(c: &Compiler, chosen: Option<Engine>) -> Engine {
    if let Some(e) = chosen.filter(|e| c.engine_available(*e) || (*e != Engine::Builtin && TexLive::find().map(|t| t.has(*e)).unwrap_or(false))) {
        return e;
    }
    if c.engine_available(Engine::Builtin) {
        return Engine::Builtin;
    }
    [Engine::Pdflatex, Engine::Xelatex, Engine::Lualatex].into_iter().find(|e| c.engine_available(*e)).unwrap_or(Engine::Builtin)
}

fn install(state: &AppState, p: Project) -> ProjectInfo {
    // A build still running is for the project being left.
    state.compiler.cancel.cancel();
    BuildFolders::new(&state.builds_root, &p.root).keep_only(None);
    state.generation.fetch_add(1, Ordering::SeqCst);
    let i = info(&p);
    let mut project = state.project.lock().unwrap();
    state.session.fetch_add(1, Ordering::SeqCst);
    *state.last_good.lock().unwrap() = None;
    let mut seen = state.seen.lock().unwrap();
    seen.files = None;
    seen.writes += 1;
    *project = Some(p);
    i
}

fn with_project<T>(state: &AppState, f: impl FnOnce(&mut Project) -> std::io::Result<T>) -> Res<T> {
    let mut guard = state.project.lock().unwrap();
    let p = guard.as_mut().ok_or("No project is open.")?;
    f(p).map_err(e)
}

#[tauri::command]
fn startup_path(state: State<AppState>) -> Option<String> {
    state.startup_path.clone()
}

fn chosen_default(state: &AppState) -> Option<Engine> {
    settings_value(&state.settings_path, "defaultEngine").and_then(|v| v.as_str().and_then(Engine::from_id))
}

#[tauri::command]
fn open_project(state: State<AppState>, path: String) -> Res<ProjectInfo> {
    let p = Project::open(Path::new(&path), default_engine_with(&state.compiler, chosen_default(&state))).map_err(e)?;
    Ok(install(&state, p))
}

#[tauri::command]
fn create_project(state: State<AppState>, path: String) -> Res<ProjectInfo> {
    let p = Project::create(Path::new(&path), default_engine_with(&state.compiler, chosen_default(&state))).map_err(e)?;
    Ok(install(&state, p))
}

/// pdf2tex, in a folder of its own in the resources; BIVIO_PDF2TEX names another for development.
fn find_pdf2tex(resources: &Path) -> PathBuf {
    std::env::var_os("BIVIO_PDF2TEX").map(PathBuf::from).unwrap_or_else(|| resources.join("pdf2tex").join(compiler::exe("pdf2tex")))
}

/// Rebuilds a PDF as a LaTeX project in a new folder. The window decides whether to open it. An
/// error is "CODE: message", with the macOS app's codes.
#[tauri::command]
async fn import_pdf(app: tauri::AppHandle, pdf: String, destination: String) -> Res<pdfimport::Imported> {
    tauri::async_runtime::spawn_blocking(move || {
        let state = app.state::<AppState>();
        let Ok(_one_at_a_time) = state.importing.try_lock() else {
            return Err("BUSY: Another PDF is being imported. Wait for it, or stop it first.".into());
        };
        state.import_cancel.reset();
        wait_until_ready(&state);
        Importer {
            tool: find_pdf2tex(&state.resources),
            scratch: state.builds_root.with_file_name("imports"),
            cancel: state.import_cancel.clone(),
            sandbox: true,
            timeout: pdfimport::TIMEOUT,
        }
        .import(Path::new(&pdf), Path::new(&destination))
        .map_err(|p| format!("{}: {}", p.code, p.message))
    })
    .await
    .map_err(e)?
}

#[tauri::command]
fn cancel_import(state: State<AppState>) {
    state.import_cancel.cancel();
}

/// An editable copy of the bundled sample report in Documents\Bivio Samples; the original is unchanged.
#[tauri::command]
fn open_sample(app: tauri::AppHandle, state: State<AppState>) -> Res<ProjectInfo> {
    let source = state.resources.join("examples").join("Sample Report");
    if !source.is_dir() {
        return Err("The sample report isn't part of this installation.".into());
    }
    let docs = app.path().document_dir().map_err(e)?.join("Bivio Samples");
    let mut dest = docs.join("Sample Report");
    let mut n = 2;
    while dest.exists() {
        dest = docs.join(format!("Sample Report {n}"));
        n += 1;
    }
    bivio_core::copy_tree(&source, &dest).map_err(e)?;
    let p = Project::open(&dest, default_engine_with(&state.compiler, chosen_default(&state))).map_err(e)?;
    Ok(install(&state, p))
}

#[tauri::command]
fn project_info(state: State<AppState>) -> Res<ProjectInfo> {
    with_project(&state, |p| Ok(info(p)))
}

#[tauri::command]
fn read_file(state: State<AppState>, path: String) -> Res<TextFile> {
    with_project(&state, |p| {
        let text = p.read_text(&path)?;
        let stamp = bivio_core::project::stamp(&p.resolve(&path)?).unwrap_or(0);
        Ok(TextFile { text, stamp })
    })
}

#[tauri::command]
fn write_file(state: State<AppState>, path: String, text: String, base: Option<String>) -> Res<u64> {
    with_project(&state, |p| {
        let stamp = p.write_text(&path, &text, base.as_deref())?;
        state.seen.lock().unwrap().wrote(p, &p.resolve(&path)?, false);
        Ok(stamp)
    })
}

/// The project's files that were added, changed or removed since the last call, other than by
/// Bivio saving or exporting. Off the main thread: the folder may be slow to answer.
#[tauri::command]
async fn changed_files(app: tauri::AppHandle) -> Res<Vec<String>> {
    tauri::async_runtime::spawn_blocking(move || {
        let state = app.state::<AppState>();
        let (project, writes) = {
            let project = state.project.lock().unwrap();
            let writes = state.seen.lock().unwrap().writes;
            (project.clone().ok_or("No project is open.")?, writes)
        };
        // A folder that isn't answering hasn't lost its files.
        let Ok(now) = project.file_stamps() else { return Ok(vec![]) };
        let _no_writes = state.project.lock().unwrap();
        let mut seen = state.seen.lock().unwrap();
        if seen.writes != writes {
            return Ok(vec![]);
        }
        let changed = seen.files.as_ref().map(|before| bivio_core::project::changed_files(before, &now)).unwrap_or_default();
        seen.files = Some(now);
        Ok(changed)
    })
    .await
    .map_err(e)?
}

#[tauri::command]
fn file_stamp(state: State<AppState>, path: String) -> Res<Option<u64>> {
    with_project(&state, |p| Ok(bivio_core::project::stamp(&p.resolve(&path)?)))
}

#[tauri::command]
fn create_entry(state: State<AppState>, path: String, folder: bool) -> Res<ProjectInfo> {
    with_project(&state, |p| {
        p.create_entry(&path, folder)?;
        Ok(info(p))
    })
}

#[tauri::command]
fn rename_entry(state: State<AppState>, from: String, to: String) -> Res<ProjectInfo> {
    with_project(&state, |p| {
        let before = p.main.clone();
        p.rename_entry(&from, &to)?;
        if let (Some(good), Some(main)) = (state.last_good.lock().unwrap().as_mut(), p.main.clone()) {
            if Some(&good.main) == before.as_ref() {
                good.main = main;
            }
        }
        Ok(info(p))
    })
}

#[tauri::command]
fn duplicate_entry(state: State<AppState>, path: String) -> Res<String> {
    with_project(&state, |p| p.duplicate(&path))
}

/// Moves a file or folder to the Recycle Bin (the Trash elsewhere), so it can be put back.
#[tauri::command]
fn trash_entry(state: State<AppState>, path: String) -> Res<ProjectInfo> {
    with_project(&state, |p| {
        let target = p.resolve(&path)?;
        if target == p.root {
            return Err(std::io::Error::other("The project folder itself can't be deleted here."));
        }
        bivio_core::project::move_to_trash(&target)?;
        p.forget(&target);
        Ok(info(p))
    })
}

#[tauri::command]
fn set_main(state: State<AppState>, path: String) -> Res<ProjectInfo> {
    with_project(&state, |p| {
        p.set_main(&path)?;
        Ok(info(p))
    })
}

#[tauri::command]
fn set_engine(state: State<AppState>, engine: Engine) -> Res<ProjectInfo> {
    with_project(&state, |p| {
        p.engine = engine;
        p.save_manifest()?;
        Ok(info(p))
    })
}

#[tauri::command]
fn engines(state: State<AppState>) -> Vec<EngineInfo> {
    // TeX Live may have been installed since launch: look again each time the menu opens.
    let texlive = TexLive::find();
    Engine::ALL
        .into_iter()
        .map(|id| EngineInfo {
            id,
            title: id.title(),
            available: match id {
                Engine::Builtin => state.compiler.engine_available(id),
                _ => texlive.as_ref().map(|t| t.has(id)).unwrap_or(false),
            },
            place: if id == Engine::Builtin { None } else { texlive.as_ref().map(|t| t.place()) },
        })
        .collect()
}

#[tauri::command]
async fn compile(app: tauri::AppHandle, allow_downloads: bool) -> Res<BuildOutcome> {
    tauri::async_runtime::spawn_blocking(move || {
        let state = app.state::<AppState>();
        run_build(&state, allow_downloads)
    })
    .await
    .map_err(e)?
}

/// Waits for the startup work: clearing old sandboxes, the first launch's copy of the cache.
fn wait_until_ready(state: &AppState) {
    let (lock, cv) = &*state.cache_ready;
    let mut ready = lock.lock().unwrap();
    while !*ready {
        ready = cv.wait(ready).unwrap();
    }
}

/// The compiler with the current TeX Live installation, found again in case it changed.
fn current_compiler(state: &AppState) -> Compiler {
    Compiler {
        texlive: TexLive::find(),
        miktex_unsandboxed: settings_value(&state.settings_path, "miktexWithoutSandbox").and_then(|v| v.as_bool()).unwrap_or(false),
        ..(*state.compiler).clone()
    }
}

fn run_build(state: &AppState, allow_downloads: bool) -> Res<BuildOutcome> {
    let _one_at_a_time = state.building.lock().unwrap();
    // Before anything that waits, so a Stop from here on counts.
    state.compiler.cancel.reset();
    let (root, main, main_dir, engine, files, session) = {
        let guard = state.project.lock().unwrap();
        let p = guard.as_ref().ok_or("No project is open.")?;
        let main = p.main.clone().ok_or("Choose a main document first: right-click a .tex file and choose Set as Main Document.")?;
        let main_dir = p.relative(main.parent().unwrap_or(&p.root));
        let files: Vec<String> = p.list().into_iter().filter(|f| !f.is_dir).map(|f| f.path).collect();
        (p.root.clone(), main, main_dir, p.engine, files, state.session.load(Ordering::SeqCst))
    };
    wait_until_ready(state);
    let generation = state.generation.fetch_add(1, Ordering::SeqCst) + 1;

    let compiler = current_compiler(state);
    let before = allow_downloads.then(|| state.inventory.installed());
    let folders = BuildFolders::new(&state.builds_root, &root);
    let previous = state.last_good.lock().unwrap().as_ref().map(|g| g.dir.clone());
    let output = folders.fresh().map_err(e)?;
    let mut result = compiler.build(&BuildRequest {
        main: &main,
        project: &root,
        output: &output,
        engine,
        allow_downloads,
        timeout: compiler::TIMEOUT,
        previous: previous.as_deref(),
    });
    if let Some(before) = before {
        // Packages this build fetched can be uninstalled, like any other installed with a click.
        let added = state.inventory.installed();
        let _ = state.ledger.lock().unwrap().record_new(added.difference(&before), package_catalog()?);
    }
    // Opening another project, or choosing another main document, while this ran: its PDF must not
    // become theirs. Checked and recorded under the project's lock, so neither can change between.
    let superseded = {
        let project = state.project.lock().unwrap();
        let same = state.session.load(Ordering::SeqCst) == session && project.as_ref().and_then(|p| p.main.as_ref()) == Some(&main);
        if same && result.success {
            let stem = main.file_stem().unwrap_or_default().to_string_lossy().into_owned();
            let source = compiler.source_root(engine, &root, &folders);
            *state.last_good.lock().unwrap() = Some(GoodBuild { dir: output.clone(), main: main.clone(), stem, main_dir, source });
        }
        !same
    };
    if superseded {
        let _ = std::fs::remove_dir_all(&output);
        result.success = false;
        result.cancelled = true;
        result.pdf = None;
    } else if result.success {
        folders.keep_only(Some(&output));
    } else {
        folders.keep_only(previous.as_deref());
    }
    // MiKTeX gets packages with its own installer, and an empty cache has no list to check.
    let miktex = engine != Engine::Builtin && compiler.texlive.as_ref().map(|t| t.is_miktex()).unwrap_or(false);
    let missing = if result.success || result.cancelled || miktex || compiler.cache_is_empty() {
        vec![]
    } else {
        state.inventory.missing(&root, &files, &result.log, engine != Engine::Builtin, package_catalog()?)
    };
    let needs_download = engine == Engine::Builtin && !allow_downloads && !result.success && !result.cancelled && missing.is_empty() && missing_files(&result, &compiler);
    let needs_sandbox_access = cfg!(windows) && engine != Engine::Builtin && result.log.contains("Can't get long name for");
    let needs_miktex_choice = result.log.contains("MiKTeX can't run inside Bivio's build sandbox");
    Ok(BuildOutcome { result, generation, missing, needs_download, needs_sandbox_access, needs_miktex_choice, superseded })
}

/// Did the built-in compiler stop because a file isn't in its cache?
fn missing_files(r: &compiler::BuildResult, c: &Compiler) -> bool {
    if c.cache_is_empty() {
        return true;
    }
    let title = r.reason.as_ref().map(|r| r.title.as_str()).unwrap_or("");
    let log = r.log.to_lowercase();
    title.contains("isn't installed")
        || ["only-cached", "only_cached", "not in the cache", "not available in the cache", "not cached", "unable to fetch", "cache miss"]
            .iter()
            .any(|s| log.contains(s))
}

/// SyncTeX for the last good build, parsed once per build.
fn project_sync(state: &AppState) -> Res<Arc<ProjectSync>> {
    let good = state.last_good.lock().unwrap().clone().ok_or("No PDF yet.")?;
    let dir = good.dir;
    if let Some((d, s)) = state.sync.lock().unwrap().as_ref() {
        if *d == dir {
            return Ok(s.clone());
        }
    }
    let files: Vec<String> = {
        let g = state.project.lock().unwrap();
        g.as_ref().ok_or("No project is open.")?.list().into_iter().filter(|f| !f.is_dir).map(|f| f.path).collect()
    };
    let stem = good.stem;
    let file = [format!("{stem}.synctex.gz"), format!("{stem}.synctex")].into_iter().map(|n| dir.join(n)).find(|p| p.is_file()).ok_or("This build has no SyncTeX data.")?;
    let tex = SyncTex::load(&file).map_err(e)?;
    let sync = Arc::new(ProjectSync::new(tex, &good.source, &good.main_dir, &files));
    *state.sync.lock().unwrap() = Some((dir, sync.clone()));
    Ok(sync)
}

/// Where a line of source is in the PDF.
#[tauri::command]
async fn sync_forward(app: tauri::AppHandle, path: String, line: u32) -> Res<Option<Hit>> {
    tauri::async_runtime::spawn_blocking(move || {
        let state = app.state::<AppState>();
        Ok(project_sync(&state)?.forward(&path, line))
    })
    .await
    .map_err(e)?
}

#[derive(Serialize)]
struct SourceSpot {
    path: String,
    line: u32,
}

/// The source line at a point of the PDF (page from 1, PDF points from the top-left).
#[tauri::command]
async fn sync_inverse(app: tauri::AppHandle, page: u32, x: f64, y: f64) -> Res<Option<SourceSpot>> {
    tauri::async_runtime::spawn_blocking(move || {
        let state = app.state::<AppState>();
        Ok(project_sync(&state)?.inverse(page, x, y).map(|(path, line)| SourceSpot { path, line }))
    })
    .await
    .map_err(e)?
}

/// The symbol catalog and handwriting examples, built into the app (Vendor/Symbols).
fn symbol_library() -> Res<&'static bivio_core::symbols::SymbolLibrary> {
    static LIBRARY: std::sync::OnceLock<Result<bivio_core::symbols::SymbolLibrary, String>> = std::sync::OnceLock::new();
    LIBRARY
        .get_or_init(|| {
            bivio_core::symbols::SymbolLibrary::load(include_str!("../../../Vendor/Symbols/catalog.json"), include_bytes!("../../../Vendor/Symbols/templates.bin")).map_err(e)
        })
        .as_ref()
        .map_err(|m| m.clone())
}

/// The TeX Live package catalog, built into the app (Vendor/TeXCatalog).
fn package_catalog() -> Res<&'static bivio_core::packages::PackageCatalog> {
    static CATALOG: std::sync::OnceLock<Result<bivio_core::packages::PackageCatalog, String>> = std::sync::OnceLock::new();
    CATALOG.get_or_init(|| bivio_core::packages::PackageCatalog::load(include_str!("../../../Vendor/TeXCatalog/catalog.json"))).as_ref().map_err(|m| m.clone())
}

/// A package as the panel and assistants see it (the macOS app's agentPackage fields).
fn package_json(state: &AppState, p: &bivio_core::packages::CatalogPackage, file: Option<&str>, installed: &HashSet<String>) -> serde_json::Value {
    let ledger = state.ledger.lock().unwrap();
    let notes: serde_json::Map<String, serde_json::Value> = p.f.iter().filter_map(|f| ledger.note(f).map(|n| (f.clone(), n.into()))).collect();
    serde_json::json!({
        "name": p.n, "summary": p.c, "description": p.d, "topics": p.visible_topics(), "files": p.f, "dependencies": p.dep,
        "license": p.l.clone().unwrap_or_default(), "version": p.v.clone().unwrap_or_default(), "imports": p.imports(),
        "matched_file": file, "installed_files": p.f.iter().filter(|f| installed.contains(*f)).collect::<Vec<_>>(),
        "uninstallable": ledger.contains(&p.n), "notes": notes, "ctan_url": format!("https://ctan.org/pkg/{}", p.n),
    })
}

#[tauri::command]
async fn search_packages(app: tauri::AppHandle, query: String, topic: Option<String>, limit: Option<usize>, installed_only: Option<bool>) -> Res<serde_json::Value> {
    tauri::async_runtime::spawn_blocking(move || {
        let state = app.state::<AppState>();
        let catalog = package_catalog()?;
        let installed = state.inventory.installed();
        let mut found = catalog.search(&query, topic.as_deref().filter(|t| !t.is_empty()));
        if let Some(wanted) = installed_only {
            found.retain(|m| catalog.packages[m.index].main_file(m.file.as_deref()).map(|f| installed.contains(&f)).unwrap_or(false) == wanted);
        }
        let limit = limit.unwrap_or(100).clamp(1, 500);
        Ok(serde_json::json!({
            "total": found.len(),
            "packages": found.iter().take(limit).map(|m| package_json(&state, &catalog.packages[m.index], m.file.as_deref(), &installed)).collect::<Vec<_>>(),
        }))
    })
    .await
    .map_err(e)?
}

#[tauri::command]
fn get_package(state: State<AppState>, name: String) -> Res<serde_json::Value> {
    let catalog = package_catalog()?;
    catalog.package(&name).map(|p| package_json(&state, p, None, &state.inventory.installed())).ok_or_else(|| "NOT_FOUND: No package has that name.".into())
}

#[tauri::command]
fn package_topics() -> Res<Vec<String>> {
    Ok(package_catalog()?.common_topics(40))
}

#[derive(Serialize)]
struct Installed {
    ok: bool,
    message: String,
}

/// Installs one package or class with what it needs. Only the app's Install buttons call this;
/// assistants have no tool for it. Progress goes to the window as "install-progress".
#[tauri::command]
async fn install_package(app: tauri::AppHandle, file: String) -> Res<Installed> {
    tauri::async_runtime::spawn_blocking(move || {
        let state = app.state::<AppState>();
        wait_until_ready(&state);
        let Ok(_one_at_a_time) = state.building.try_lock() else {
            return Ok(Installed { ok: false, message: "A build is running. Try again when it finishes.".into() });
        };
        let catalog = package_catalog()?;
        // Its own Stop: Stop and opening another project are about the project's build.
        let compiler = Compiler { cancel: CancelHandle::default(), ..current_compiler(&state) };
        let before = state.inventory.installed();
        let outcome = installer::Installer {
            catalog,
            inventory: &state.inventory,
            compiler: &compiler,
            scratch: state.builds_root.with_file_name("installs"),
            sources: installer::default_sources(),
            progress: &|line: &str| {
                let _ = app.emit("install-progress", line);
            },
        }
        .install(&file);
        let after = state.inventory.installed();
        let mut ledger = state.ledger.lock().unwrap();
        let mut saved = Ok(());
        for package in &outcome.added {
            saved = saved.and(ledger.record(&package.name, &package.files));
        }
        let stored: HashSet<&String> = outcome.added.iter().flat_map(|a| &a.files).collect();
        saved = saved.and(ledger.record_new(after.difference(&before).filter(|f| !stored.contains(f)), catalog));
        if outcome.ok {
            saved = saved.and(ledger.set_note(&file, outcome.note));
        }
        let mut message = outcome.message;
        if let Err(problem) = saved {
            message += &format!(" Bivio couldn't note this down, so it won't offer Uninstall later ({problem}).");
        }
        Ok(Installed { ok: outcome.ok, message })
    })
    .await
    .map_err(e)?
}

/// Removes a package that came with a click on Install (and only those). Files another installed
/// package also has stay, and so do the packages it needed, which can be uninstalled on their own.
#[tauri::command]
async fn uninstall_package(app: tauri::AppHandle, name: String) -> Res<Installed> {
    tauri::async_runtime::spawn_blocking(move || {
        let state = app.state::<AppState>();
        let Ok(_one_at_a_time) = state.building.try_lock() else {
            return Ok(Installed { ok: false, message: "A build is running. Try again when it finishes.".into() });
        };
        let mut ledger = state.ledger.lock().unwrap();
        if !ledger.contains(&name) {
            return Ok(Installed { ok: false, message: format!("{name} came with Bivio, so it can't be uninstalled.") });
        }
        let files = ledger.files_only_in(&name);
        state.inventory.remove(&files);
        let installed = state.inventory.installed();
        if let Some(left) = files.iter().find(|f| installed.contains(*f)) {
            return Ok(Installed { ok: false, message: format!("{left} couldn't be deleted; another program may have it open. Try again.") });
        }
        ledger.remove(&name).map_err(e)?;
        Ok(Installed { ok: true, message: format!("Uninstalled {name}. Documents that load it will offer to install it again.") })
    })
    .await
    .map_err(e)?
}

/// Opens a package's page on CTAN in the browser. Only catalog package names.
#[tauri::command]
fn open_ctan(name: String) -> Res<()> {
    package_catalog()?.package(&name).ok_or("No package has that name.")?;
    tauri_plugin_opener::open_url(format!("https://ctan.org/pkg/{name}"), None::<&str>).map_err(e)
}

/// Symbols ranked by how much a drawing looks like them: catalog indexes, best first.
#[tauri::command]
async fn recognize_symbol(strokes: Vec<Vec<bivio_core::symbols::InkPoint>>) -> Res<Vec<usize>> {
    tauri::async_runtime::spawn_blocking(move || Ok(symbol_library()?.recognize(&strokes, 60).into_iter().map(|m| m.index).collect()))
        .await
        .map_err(e)?
}

fn settings_value(path: &Path, key: &str) -> Option<serde_json::Value> {
    let text = std::fs::read_to_string(path).ok()?;
    serde_json::from_str::<serde_json::Value>(&text).ok()?.get(key).cloned()
}

/// The app's settings (settings.json): appearance, default compiler, page badge, MiKTeX choice.
#[tauri::command]
fn app_settings(state: State<AppState>) -> serde_json::Value {
    std::fs::read_to_string(&state.settings_path).ok().and_then(|t| serde_json::from_str(&t).ok()).unwrap_or_else(|| serde_json::json!({}))
}

/// Merges a patch into settings.json.
#[tauri::command]
fn save_app_settings(state: State<AppState>, patch: serde_json::Map<String, serde_json::Value>) -> Res<serde_json::Value> {
    let mut all: serde_json::Map<String, serde_json::Value> = std::fs::read_to_string(&state.settings_path).ok().and_then(|t| serde_json::from_str(&t).ok()).unwrap_or_default();
    for (k, v) in patch {
        all.insert(k, v);
    }
    if let Some(dir) = state.settings_path.parent() {
        std::fs::create_dir_all(dir).map_err(e)?;
    }
    bivio_core::project::write_atomic(&state.settings_path, serde_json::to_string_pretty(&all).map_err(e)?.as_bytes()).map_err(e)?;
    Ok(serde_json::Value::Object(all))
}

/// Remembers the user's choice to run MiKTeX without the sandbox (or to stop).
#[tauri::command]
fn set_miktex_without_sandbox(state: State<AppState>, allowed: bool) -> Res<()> {
    let mut all: serde_json::Map<String, serde_json::Value> = std::fs::read_to_string(&state.settings_path).ok().and_then(|t| serde_json::from_str(&t).ok()).unwrap_or_default();
    all.insert("miktexWithoutSandbox".into(), serde_json::Value::Bool(allowed));
    if let Some(dir) = state.settings_path.parent() {
        std::fs::create_dir_all(dir).map_err(e)?;
    }
    bivio_core::project::write_atomic(&state.settings_path, serde_json::to_string_pretty(&all).map_err(e)?.as_bytes()).map_err(e)
}

/// The one-time step that lets Bivio's sandbox run TeX Live (Windows asks for approval).
#[tauri::command]
async fn allow_sandbox_access() -> Res<()> {
    let texlive = TexLive::find().ok_or("TeX Live wasn't found.")?;
    tauri::async_runtime::spawn_blocking(move || {
        #[cfg(windows)]
        {
            bivio_core::procctl::allow_app_containers_to_read(&texlive.root()).map_err(e)
        }
        #[cfg(not(windows))]
        {
            let _ = texlive;
            Err::<(), String>("Only needed on Windows.".into())
        }
    })
    .await
    .map_err(e)?
}

/// SHA-256 of text, hex: agents check edits against it (as on macOS).
#[tauri::command]
fn sha256_hex(text: String) -> String {
    use sha2::{Digest, Sha256};
    Sha256::digest(text.as_bytes()).iter().map(|b| format!("{b:02x}")).collect()
}

/// The last good build, if it is of the main document as it is now.
fn current_build(state: &AppState) -> Option<GoodBuild> {
    let project = state.project.lock().unwrap();
    let main = project.as_ref()?.main.as_ref()?;
    state.last_good.lock().unwrap().clone().filter(|g| g.main == *main)
}

/// The last good build's PDF, for agents.
#[tauri::command]
fn build_pdf_path(state: State<AppState>) -> Option<String> {
    current_build(&state).map(|g| g.pdf().to_string_lossy().into_owned())
}

#[tauri::command]
fn cancel_build(state: State<AppState>) {
    state.compiler.cancel.cancel();
}

#[tauri::command]
fn pdf_bytes(state: State<AppState>) -> Res<Response> {
    std::fs::read(current_build(&state).ok_or("No PDF yet.")?.pdf()).map(Response::new).map_err(e)
}

/// A PDF from the project's files, for viewing in the preview pane.
#[tauri::command]
fn project_file_bytes(state: State<AppState>, path: String) -> Res<Response> {
    with_project(&state, |p| std::fs::read(p.resolve(&path)?)).map(Response::new)
}

/// Copies the last good PDF beside the main document, with its name.
#[tauri::command]
fn export_pdf(state: State<AppState>) -> Res<String> {
    let good = current_build(&state).ok_or("There is no successful build to export yet.")?;
    let dest = good.main.with_extension("pdf");
    with_project(&state, |p| {
        std::fs::copy(good.pdf(), &dest)?;
        state.seen.lock().unwrap().wrote(p, &dest, true);
        Ok(())
    })?;
    Ok(dest.to_string_lossy().into_owned())
}

/// Size and dates of a project file, for assistants.
#[tauri::command]
fn file_info(state: State<AppState>, path: String) -> Res<serde_json::Value> {
    with_project(&state, |p| {
        let target = p.resolve(&path)?;
        let meta = std::fs::metadata(&target)?;
        let ms = |t: std::io::Result<std::time::SystemTime>| t.ok().and_then(|t| t.duration_since(std::time::UNIX_EPOCH).ok()).map(|d| d.as_millis() as u64);
        Ok(serde_json::json!({
            "path": path, "bytes": meta.len(), "is_folder": meta.is_dir(),
            "modified_ms": ms(meta.modified()), "created_ms": ms(meta.created()),
            "extension": target.extension().map(|e| e.to_string_lossy().to_lowercase()),
        }))
    })
}

/// Kinds of file an assistant may hand to their default app: the macOS app's list
/// (agentOpenableExtensions) and more kinds of picture. Never anything Windows or another program
/// runs when it's opened, and an assistant can write the file first: that rules out .py, .lua, .r
/// and .jl (run where their languages are installed), .html and .svg (scripts) and .ps and .eps.
const OPENABLE: &[&str] = &["pdf", "png", "jpg", "jpeg", "gif", "bmp", "tif", "tiff", "webp", "tex", "bib", "sty", "cls", "txt", "md", "m", "csv"];

/// Opens a project file with its default app (for assistants, as on macOS), if it's a document.
#[tauri::command]
fn open_external(state: State<AppState>, path: String) -> Res<()> {
    let target = with_project(&state, |p| p.resolve(&path))?;
    let ext = target.extension().map(|e| e.to_string_lossy().to_lowercase()).unwrap_or_default();
    if !target.is_file() || !OPENABLE.contains(&ext.as_str()) {
        return Err("NOT_OPENABLE: Only documents, pictures and text files are opened this way, never programs or scripts.".into());
    }
    tauri_plugin_opener::open_path(target, None::<&str>).map_err(e)
}

#[tauri::command]
fn reveal(state: State<AppState>, path: String) -> Res<()> {
    let target = with_project(&state, |p| if path.is_empty() { Ok(p.root.clone()) } else { p.resolve(&path) })?;
    tauri_plugin_opener::reveal_item_in_dir(target).map_err(e)
}

#[tauri::command]
fn build_log_path(state: State<AppState>) -> Option<String> {
    state.last_good.lock().unwrap().as_ref().map(|g| g.dir.join("compiler-output.txt").to_string_lossy().into_owned())
}

#[tauri::command]
fn selftest_path() -> Option<String> {
    std::env::var("BIVIO_SELFTEST").ok()
}

/// Writes the self-test report, then quits after a pause that leaves time for a screenshot.
#[tauri::command]
fn selftest_finish(app: tauri::AppHandle, path: String, report: String) -> Res<()> {
    if std::env::var("BIVIO_SELFTEST").ok().as_deref() != Some(path.as_str()) {
        return Err("Not in self-test mode.".into());
    }
    std::fs::write(&path, report).map_err(e)?;
    std::thread::spawn(move || {
        std::thread::sleep(std::time::Duration::from_secs(8));
        app.exit(0);
    });
    Ok(())
}

/// The bundled Tectonic: beside the app (Tauri puts sidecars there), in the resources, named by
/// BIVIO_TECTONIC, or on PATH (for development).
fn find_tectonic(resources: &Path) -> Option<PathBuf> {
    let name = compiler::exe("tectonic");
    let mut candidates: Vec<PathBuf> = Vec::new();
    if let Some(p) = std::env::var_os("BIVIO_TECTONIC") {
        candidates.push(PathBuf::from(p));
    }
    if let Some(dir) = std::env::current_exe().ok().and_then(|p| p.parent().map(Path::to_path_buf)) {
        candidates.push(dir.join(&name));
    }
    candidates.push(resources.join(&name));
    if let Some(path) = std::env::var_os("PATH") {
        candidates.extend(std::env::split_paths(&path).map(|d| d.join(&name)));
    }
    candidates.into_iter().find(|p| p.is_file())
}

pub fn run() {
    tauri::Builder::default()
        // One Bivio at a time: opening a .tex file while it runs opens it in the running window.
        .plugin(tauri_plugin_single_instance::init(|app, args, cwd| {
            if let Some(w) = app.get_webview_window("main") {
                let _ = w.unminimize();
                let _ = w.set_focus();
            }
            if let Some(path) = args.iter().skip(1).find(|a| !a.starts_with('-')) {
                let full = Path::new(&cwd).join(path);
                let _ = app.emit("open-path", full.to_string_lossy().into_owned());
            }
        }))
        .plugin(tauri_plugin_dialog::init())
        .plugin(tauri_plugin_opener::init())
        .plugin(tauri_plugin_updater::Builder::new().build())
        .setup(|app| {
            let resources = app.path().resource_dir().unwrap_or_default();
            let data = app.path().app_local_data_dir()?;
            let cache = data.join("TeXCache");
            let packages = data.join("Packages");
            let compiler = Arc::new(Compiler {
                tectonic: find_tectonic(&resources),
                cache: cache.clone(),
                package_folder: Some(packages.clone()),
                texlive: TexLive::find(),
                texlive_data: data.join("TeXLive"),
                cancel: CancelHandle::default(),
                sandbox: true,
                miktex_unsandboxed: false,
            });
            // Builds wait for this: clearing away old sandboxes, and the first launch's copy.
            let ready = Arc::new((Mutex::new(false), Condvar::new()));
            // First launch: copy the package cache that ships with the app, so ordinary documents
            // compile offline from the start. Copied to a side folder, then renamed into place.
            let seed = resources.join("TeXCache");
            let inventory = Inventory::new(cache.clone(), packages);
            let empty = std::fs::read_dir(&cache).map(|mut d| d.next().is_none()).unwrap_or(true);
            {
                let (ready, compiler) = (ready.clone(), compiler.clone());
                std::thread::spawn(move || {
                    compiler.forget_old_sandboxes();
                    if seed.is_dir() && empty {
                        let staging = cache.with_extension("seeding");
                        let _ = std::fs::remove_dir_all(&staging);
                        if bivio_core::copy_tree(&seed, &staging).is_ok() {
                            let _ = std::fs::remove_dir_all(&cache);
                            let _ = std::fs::rename(&staging, &cache);
                        }
                    }
                    *ready.0.lock().unwrap() = true;
                    ready.1.notify_all();
                });
            }
            let startup_path = std::env::args().skip(1).find(|a| !a.starts_with('-')).or_else(|| std::env::var("BIVIO_OPEN").ok());
            app.manage(bridge::Pending::default());
            app.manage(updates::Found::default());
            bridge::start(app.handle().clone());
            app.manage(AppState {
                project: Mutex::new(None),
                seen: Mutex::default(),
                compiler,
                inventory,
                ledger: Mutex::new(Ledger::open(data.join("Installed Packages.json"))),
                builds_root: app.path().app_cache_dir()?.join("builds"),
                last_good: Mutex::new(None),
                building: Mutex::new(()),
                importing: Mutex::new(()),
                import_cancel: CancelHandle::default(),
                sync: Mutex::new(None),
                generation: AtomicU64::new(0),
                session: AtomicU64::new(0),
                cache_ready: ready,
                resources,
                settings_path: app.path().app_config_dir()?.join("settings.json"),
                startup_path,
            });
            Ok(())
        })
        .invoke_handler(tauri::generate_handler![
            startup_path,
            open_project,
            create_project,
            open_sample,
            import_pdf,
            cancel_import,
            project_info,
            read_file,
            write_file,
            changed_files,
            file_stamp,
            create_entry,
            set_main,
            rename_entry,
            duplicate_entry,
            trash_entry,
            set_engine,
            engines,
            compile,
            cancel_build,
            pdf_bytes,
            project_file_bytes,
            export_pdf,
            reveal,
            file_info,
            open_external,
            build_log_path,
            selftest_path,
            selftest_finish,
            sync_forward,
            sync_inverse,
            recognize_symbol,
            search_packages,
            get_package,
            package_topics,
            install_package,
            uninstall_package,
            open_ctan,
            sha256_hex,
            allow_sandbox_access,
            set_miktex_without_sandbox,
            app_settings,
            save_app_settings,
            build_pdf_path,
            updates::app_version,
            updates::check_for_update,
            updates::download_update,
            updates::install_update,
            bridge::agent_reply,
            bridge::agent_address,
            claude::claude_key,
            claude::set_claude_key,
            claude::open_claude_keys,
        ])
        .run(tauri::generate_context!())
        .expect("error while running Bivio");
}
