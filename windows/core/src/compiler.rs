//! Port of Sources/Compiler.swift: build a project with the bundled Tectonic (XeLaTeX) or with
//! a TeX Live / MiKTeX engine, keeping each build in its own folder so a failed build never
//! replaces the last good PDF.

use crate::diagnostics::{self, Failure, Issue};
use crate::procctl;
use crate::reasons::{self, Reason};
use serde::{Deserialize, Serialize};
use std::fs::{self, File};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

/// Sources/Tuning.swift: Compile.timeout, processorTimeMargin, checkInterval.
pub const TIMEOUT: Duration = Duration::from_secs(120);
pub const PROCESSOR_TIME_MARGIN: u64 = 60;
const CHECK_INTERVAL: Duration = Duration::from_millis(50);
/// Each project builds in an app container of its own, named by this and the project's path.
pub(crate) const CONTAINER_PREFIX: &str = "Bivio.TeX.";
/// Memory cap for one build's processes (Windows job limit).
const MEMORY_LIMIT: u64 = 4 * 1024 * 1024 * 1024;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum Engine {
    Builtin,
    Pdflatex,
    Lualatex,
    Xelatex,
}

impl Engine {
    pub const ALL: [Engine; 4] = [Engine::Builtin, Engine::Pdflatex, Engine::Lualatex, Engine::Xelatex];
    pub fn id(self) -> &'static str {
        match self {
            Engine::Builtin => "builtin",
            Engine::Pdflatex => "pdflatex",
            Engine::Lualatex => "lualatex",
            Engine::Xelatex => "xelatex",
        }
    }
    pub fn from_id(s: &str) -> Option<Engine> {
        Engine::ALL.into_iter().find(|e| e.id() == s)
    }
    pub fn title(self) -> &'static str {
        match self {
            Engine::Builtin => "XeLaTeX (built-in)",
            Engine::Pdflatex => "pdfLaTeX",
            Engine::Lualatex => "LuaLaTeX",
            Engine::Xelatex => "XeLaTeX (TeX Live)",
        }
    }
    pub fn program(self) -> Option<&'static str> {
        match self {
            Engine::Builtin => None,
            e => Some(e.id()),
        }
    }
    fn latexmk_flag(self) -> &'static str {
        match self {
            Engine::Pdflatex => "-pdf",
            Engine::Lualatex => "-lualatex",
            _ => "-xelatex",
        }
    }
}

/// A program file name on this platform ("pdflatex" → "pdflatex.exe" on Windows).
pub fn exe(name: &str) -> String {
    format!("{name}{}", std::env::consts::EXE_SUFFIX)
}

fn is_executable(p: &Path) -> bool {
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        fs::metadata(p).map(|m| m.is_file() && m.permissions().mode() & 0o111 != 0).unwrap_or(false)
    }
    #[cfg(not(unix))]
    {
        p.is_file()
    }
}

/// What \input{glyphtounicode} gets from the built-in compiler. Many résumé templates use that file
/// and \pdfgentounicode=1 to make the PDF's text searchable, but both are pdfTeX's: the real file
/// stops XeTeX, which makes searchable text without it.
const GLYPHTOUNICODE: &str = r"% Bivio's stand-in: XeTeX already makes searchable text.
\ifdefined\pdfglyphtounicode\else\def\pdfglyphtounicode#1#2{}\fi
\ifdefined\pdfgentounicode\else\newcount\pdfgentounicode\fi
\endinput
";

/// A TeX Live or MiKTeX bin folder.
#[derive(Debug, Clone, Serialize)]
pub struct TexLive {
    pub bin: PathBuf,
}

impl TexLive {
    pub fn tool(&self, name: &str) -> Option<PathBuf> {
        let p = self.bin.join(exe(name));
        is_executable(&p).then_some(p)
    }
    pub fn has(&self, engine: Engine) -> bool {
        engine.program().map(|p| self.tool(p).is_some()).unwrap_or(true)
    }
    pub fn is_miktex(&self) -> bool {
        self.bin.to_string_lossy().to_lowercase().contains("miktex")
    }

    /// The installation's top folder: TeX Live's <root>\bin\windows, MiKTeX's <root>\miktex\bin\x64.
    pub fn root(&self) -> PathBuf {
        let mut p = self.bin.clone();
        if p.parent().and_then(|b| b.file_name()).map(|n| n.eq_ignore_ascii_case("bin")).unwrap_or(false) {
            p = p.parent().unwrap().parent().unwrap_or(&p).to_path_buf();
        } else if p.file_name().map(|n| n.eq_ignore_ascii_case("bin")).unwrap_or(false) {
            p = p.parent().unwrap_or(&p).to_path_buf();
        }
        if p.file_name().map(|n| n.eq_ignore_ascii_case("miktex")).unwrap_or(false) {
            p = p.parent().unwrap_or(&p).to_path_buf();
        }
        p
    }

    /// Folders outside the installation that the distribution reads: MiKTeX keeps its settings
    /// and package database per user and per machine.
    pub fn support_folders(&self) -> Vec<PathBuf> {
        if !self.is_miktex() {
            return vec![];
        }
        ["LOCALAPPDATA", "APPDATA", "ProgramData"]
            .iter()
            .filter_map(|v| std::env::var_os(v).map(|p| PathBuf::from(p).join("MiKTeX")))
            .filter(|p| p.is_dir())
            .collect()
    }

    /// For menus: "TeX Live 2026", "MiKTeX", or the folder.
    pub fn place(&self) -> String {
        let s = self.bin.to_string_lossy();
        if s.to_lowercase().contains("miktex") {
            return "MiKTeX".into();
        }
        let parts: Vec<String> = self.bin.components().map(|c| c.as_os_str().to_string_lossy().into_owned()).collect();
        if let Some(i) = parts.iter().position(|p| p.eq_ignore_ascii_case("texlive")) {
            if let Some(year) = parts.get(i + 1).filter(|y| y.parse::<u32>().is_ok()) {
                return format!("TeX Live {year}");
            }
        }
        s.into_owned()
    }

    /// The first folder with pdflatex, lualatex or xelatex. BIVIO_TEXLIVE_BIN overrides.
    pub fn find() -> Option<TexLive> {
        let usable = |t: &TexLive| Engine::ALL.iter().any(|e| *e != Engine::Builtin && t.has(*e));
        if let Ok(forced) = std::env::var("BIVIO_TEXLIVE_BIN") {
            let t = TexLive { bin: forced.into() };
            return usable(&t).then_some(t);
        }
        candidate_bins().into_iter().map(|bin| TexLive { bin }).find(usable)
    }
}

fn years_in(root: &Path) -> Vec<PathBuf> {
    let mut years: Vec<(u32, PathBuf)> = fs::read_dir(root)
        .into_iter()
        .flatten()
        .filter_map(|e| e.ok())
        .filter_map(|e| e.file_name().to_string_lossy().parse::<u32>().ok().map(|y| (y, e.path())))
        .collect();
    years.sort_by(|a, b| b.0.cmp(&a.0));
    years.into_iter().map(|(_, p)| p).collect()
}

fn candidate_bins() -> Vec<PathBuf> {
    let mut out: Vec<PathBuf> = Vec::new();
    #[cfg(windows)]
    {
        let env = |k: &str| std::env::var_os(k).map(PathBuf::from);
        let drive = env("SystemDrive").unwrap_or_else(|| PathBuf::from("C:"));
        for root in [drive.join("\\texlive"), drive.join("\\texlive").join("texlive")] {
            for year in years_in(&root) {
                for platform in ["windows", "win64", "win32"] {
                    out.push(year.join("bin").join(platform));
                }
            }
        }
        if let Some(local) = env("LOCALAPPDATA") {
            out.push(local.join("Programs\\MiKTeX\\miktex\\bin\\x64"));
        }
        for pf in ["ProgramFiles", "ProgramFiles(x86)"] {
            if let Some(p) = env(pf) {
                out.push(p.join("MiKTeX\\miktex\\bin\\x64"));
                out.push(p.join("MiKTeX\\miktex\\bin"));
            }
        }
    }
    #[cfg(not(windows))]
    {
        out.push("/Library/TeX/texbin".into());
        let home = std::env::var_os("HOME").map(PathBuf::from).unwrap_or_default();
        for root in [PathBuf::from("/usr/local/texlive"), PathBuf::from("/opt/texlive"), home.join("texlive")] {
            for year in years_in(&root) {
                if let Ok(entries) = fs::read_dir(year.join("bin")) {
                    out.extend(entries.filter_map(|e| e.ok()).map(|e| e.path()));
                }
            }
        }
        out.push("/opt/homebrew/bin".into());
        out.push("/usr/local/bin".into());
    }
    if let Some(path) = std::env::var_os("PATH") {
        out.extend(std::env::split_paths(&path));
    }
    out
}

/// Stop for the running build, from any thread.
#[derive(Default, Clone)]
pub struct CancelHandle {
    requested: Arc<AtomicBool>,
    running: Arc<Mutex<Option<Arc<procctl::Guard>>>>,
}

impl CancelHandle {
    pub fn reset(&self) {
        self.requested.store(false, Ordering::SeqCst);
    }
    pub fn cancel(&self) {
        self.requested.store(true, Ordering::SeqCst);
        if let Some(g) = self.running.lock().unwrap().as_ref() {
            g.kill();
        }
    }
    pub(crate) fn is_requested(&self) -> bool {
        self.requested.load(Ordering::SeqCst)
    }
    /// What cancel() ends from now on.
    pub(crate) fn watch(&self, guard: Option<Arc<procctl::Guard>>) {
        *self.running.lock().unwrap() = guard;
    }
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct BuildResult {
    pub success: bool,
    pub pdf: Option<PathBuf>,
    pub log: String,
    pub seconds: f64,
    pub issues: Vec<Issue>,
    pub cancelled: bool,
    pub failure: Option<Failure>,
    pub reason: Option<Reason>,
    pub summary: String,
    pub suggestion: String,
}

impl BuildResult {
    fn finish(success: bool, pdf: Option<PathBuf>, log: String, start: Instant, cancelled: bool, failure: Option<Failure>) -> BuildResult {
        let issues = if cancelled { vec![] } else { diagnostics::parse(&log) };
        let reason = reasons::for_build(success, cancelled, failure, &log, &issues);
        let (summary, suggestion) = reasons::explanation(success, cancelled, &issues, reason.as_ref());
        BuildResult { success, pdf, log, seconds: start.elapsed().as_secs_f64(), issues, cancelled, failure, reason, summary, suggestion }
    }
}

pub struct BuildRequest<'a> {
    pub main: &'a Path,
    pub project: &'a Path,
    pub output: &'a Path,
    pub engine: Engine,
    /// Lets Tectonic download what the document needs. Only after the user clicks Download.
    pub allow_downloads: bool,
    pub timeout: Duration,
    /// The output folder of this document's last successful build: Tectonic reads its .aux and
    /// similar files, and often then needs one TeX pass instead of two.
    pub previous: Option<&'a Path>,
}

#[derive(Clone)]
pub struct Compiler {
    /// The bundled Tectonic, when there is one.
    pub tectonic: Option<PathBuf>,
    /// Tectonic's package cache (TECTONIC_CACHE_DIR).
    pub cache: PathBuf,
    /// Packages installed from CTAN, which the built-in compiler and TeX Live both search.
    pub package_folder: Option<PathBuf>,
    pub texlive: Option<TexLive>,
    /// Where TeX Live builds keep their writable cache, one folder per project, instead of
    /// TeX Live's own per-user folders.
    pub texlive_data: PathBuf,
    pub cancel: CancelHandle,
    /// Run the built-in compiler in the build sandbox (Windows AppContainer). Where there is no
    /// sandbox (Linux, for development) it runs without one.
    pub sandbox: bool,
    /// The user chose to run MiKTeX without the sandbox, which it can't run in yet (it stops
    /// finding a usable temporary folder and its registry settings in an app container).
    pub miktex_unsandboxed: bool,
}

/// A short stable name for a path (FNV-1a), for per-project folders.
pub fn path_key(p: &Path) -> String {
    let mut h: u64 = 0xcbf29ce484222325;
    for b in p.to_string_lossy().to_lowercase().bytes() {
        h ^= b as u64;
        h = h.wrapping_mul(0x100000001b3);
    }
    format!("{h:016x}")
}

impl Compiler {
    pub fn engine_available(&self, e: Engine) -> bool {
        match e {
            Engine::Builtin => self.tectonic.as_deref().map(is_executable).unwrap_or(false),
            _ => self.texlive.as_ref().map(|t| t.has(e)).unwrap_or(false),
        }
    }

    /// Whether a build with this engine runs in the sandbox.
    pub fn sandboxed(&self, engine: Engine) -> bool {
        let miktex = engine != Engine::Builtin && self.texlive.as_ref().map(|t| t.is_miktex()).unwrap_or(false);
        self.sandbox && procctl::JAIL_SUPPORTED && !(miktex && self.miktex_unsandboxed)
    }

    /// Clears away the sandboxes of earlier runs, and the permissions older versions of Bivio gave
    /// each of them on folders that all projects share. Before any build starts.
    pub fn forget_old_sandboxes(&self) {
        let mut shared: Vec<PathBuf> = vec![self.cache.clone()];
        shared.extend(self.package_folder.clone());
        shared.extend(self.tectonic.clone());
        shared.extend(std::env::var_os("APPDATA").map(PathBuf::from));
        shared.extend(tectonic_config_folder());
        if let Some(t) = &self.texlive {
            shared.push(t.root());
            shared.extend(t.support_folders());
            shared.extend(["latexmk", "pdflatex", "lualatex", "xelatex"].iter().filter_map(|n| t.tool(n)));
        }
        procctl::forget_containers(CONTAINER_PREFIX, &shared);
    }

    /// The folder a build with this engine reads the project from, which SyncTeX's paths name: the
    /// sandbox's copy, or the project itself when the engine runs without the sandbox.
    pub fn source_root(&self, engine: Engine, project: &Path, folders: &BuildFolders) -> PathBuf {
        if self.sandboxed(engine) { folders.source() } else { project.to_path_buf() }
    }

    /// True when the built-in compiler's cache holds nothing yet, so a build can't work offline.
    pub fn cache_is_empty(&self) -> bool {
        fs::read_dir(&self.cache).map(|mut d| d.next().is_none()).unwrap_or(true)
    }

    /// The package folder, when it holds any packages.
    fn installed_packages(&self) -> Option<PathBuf> {
        let folder = self.package_folder.clone()?;
        let any = fs::read_dir(&folder).ok()?.flatten().any(|e| !e.file_name().to_string_lossy().starts_with('.'));
        any.then_some(folder)
    }

    pub fn build(&self, req: &BuildRequest) -> BuildResult {
        let start = Instant::now();
        match self.build_inner(req, start) {
            Ok(r) => r,
            Err(e) => BuildResult::finish(false, None, format!("The compiler couldn't be started: {e}\n"), start, false, Some(Failure::Launch)),
        }
    }

    fn build_inner(&self, req: &BuildRequest, start: Instant) -> std::io::Result<BuildResult> {
        fs::create_dir_all(req.output)?;
        let log_path = req.output.join("compiler-output.txt");
        let log_file = File::create(&log_path)?;
        let temporary = req.output.join(".tmp");
        fs::create_dir_all(&temporary)?;
        // In the sandbox the compiler reads a copy of the project, never the project itself, so no
        // permission on the user's own files is ever changed.
        let jailed = self.sandboxed(req.engine);
        if jailed && req.engine != Engine::Builtin && self.texlive.as_ref().map(|t| t.is_miktex()).unwrap_or(false) {
            let log = "MiKTeX can't run inside Bivio's build sandbox yet: it stops when it can't find its temporary folder and registry settings there.\n".to_string();
            return Ok(BuildResult::finish(false, None, log, start, false, Some(Failure::Launch)));
        }
        // What the sandbox may read and write besides the project copy and the output folder.
        let mut extra_readable: Vec<PathBuf> = Vec::new();
        let packages = self.installed_packages();
        extra_readable.extend(packages.clone());
        let mut extra_writable: Vec<PathBuf> = Vec::new();
        let mut shared_writable: Vec<PathBuf> = Vec::new();
        // Without latexmk the engine runs again while LaTeX asks for it (up to three runs).
        let mut rerun_engine = false;
        let mirror = req.output.parent().unwrap_or(req.output).join("source");
        let main_path: PathBuf = if jailed {
            sync_mirror(req.project, &mirror)?;
            let copy = mirror.join(req.main.strip_prefix(req.project).unwrap_or(req.main));
            if !copy.is_file() {
                let log = format!("The main document can't be read: {}\n", req.main.display());
                return Ok(BuildResult::finish(false, None, log, start, false, Some(Failure::Launch)));
            }
            copy
        } else {
            req.main.to_path_buf()
        };
        let main_dir = main_path.parent().unwrap_or(req.project).to_path_buf();
        // Only in the sandbox's copy, where the next sync removes it, and never over the project's own.
        let stand_in = main_dir.join("glyphtounicode.tex");
        if jailed && req.engine == Engine::Builtin && !stand_in.exists() {
            fs::write(stand_in, GLYPHTOUNICODE)?;
        }
        let main_dir = main_dir.as_path();
        let main_name = req.main.file_name().unwrap().to_string_lossy().into_owned();
        let stem = req.main.file_stem().unwrap().to_string_lossy().into_owned();

        let mut runs: Vec<(PathBuf, Vec<String>)> = Vec::new();
        let mut env: Vec<(String, String)> = vec![
            ("TMPDIR".into(), temporary.to_string_lossy().into()),
            ("TMP".into(), temporary.to_string_lossy().into()),
            ("TEMP".into(), temporary.to_string_lossy().into()),
            // TeX Live's own write/read limits: only below the current folder (where supported).
            ("openout_any".into(), "p".into()),
            ("openin_any".into(), "p".into()),
            // TeX Live wraps its output at 79 characters, which cuts error messages in two
            // ("ended by \end{docume" / "nt}"). Long lines keep each message whole.
            ("max_print_line".into(), "10000".into()),
            ("error_line".into(), "254".into()),
            ("half_error_line".into(), "238".into()),
        ];
        let out_s = req.output.to_string_lossy().into_owned();

        if req.engine == Engine::Builtin {
            let Some(tectonic) = self.tectonic.clone().filter(|t| is_executable(t)) else {
                let log = "The built-in compiler (Tectonic) is missing from this installation. Reinstall Bivio, or choose a TeX Live or MiKTeX engine.\n".to_string();
                return Ok(BuildResult::finish(false, None, log, start, false, Some(Failure::Launch)));
            };
            fs::create_dir_all(&self.cache)?;
            let mut args: Vec<String> = vec!["--synctex".into(), "--keep-logs".into(), "--keep-intermediates".into(), "--outdir".into(), out_s.clone()];
            let mut search: Vec<String> = packages.iter().map(|p| p.to_string_lossy().into_owned()).collect();
            if let Some(prev) = req.previous {
                let aux = prev.join(format!("{stem}.aux"));
                if prev != req.output && aux.is_file() {
                    search.push(prev.to_string_lossy().into());
                }
            }
            // --untrusted turns off shell escape and extra search folders; the package folder and a
            // previous build's folder need search folders, so it is left out then. Shell escape stays off either
            // way: it is only on when asked for with -Z shell-escape.
            if search.is_empty() {
                args.insert(0, "--untrusted".into());
            }
            for s in search {
                args.push("-Z".into());
                args.push(format!("search-path={s}"));
            }
            if !req.allow_downloads {
                args.push("--only-cached".into());
            }
            args.push(main_path.to_string_lossy().into());
            runs.push((tectonic, args));
            env.push(("TECTONIC_CACHE_DIR".into(), self.cache.to_string_lossy().into()));
            // Tectonic reads its optional settings (%APPDATA%\TectonicProject\Tectonic) on every
            // run, and writes formats and downloaded packages to its cache (as on macOS).
            extra_readable.extend(tectonic_config_folder().filter(|p| p.is_dir()));
            shared_writable.push(self.cache.clone());
        } else {
            let tool = self.texlive.as_ref().and_then(|t| req.engine.program().and_then(|p| t.tool(p)));
            let (Some(texlive), Some(engine_tool)) = (self.texlive.as_ref(), tool) else {
                let log = format!(
                    "{} needs TeX Live, which wasn't found on this computer. Install TeX Live or MiKTeX, or choose XeLaTeX (built-in) as the compiler.\n",
                    req.engine.title()
                );
                return Ok(BuildResult::finish(false, None, log, start, false, Some(Failure::Launch)));
            };
            let texmf_var = self.texlive_data.join(path_key(req.project)).join("texmf-var");
            fs::create_dir_all(&texmf_var)?;
            env.push(("TEXMFVAR".into(), texmf_var.to_string_lossy().into()));
            env.push(("TEXMFCACHE".into(), texmf_var.to_string_lossy().into()));
            if !texlive.is_miktex() {
                // Packages installed through Bivio come after TeX Live's own folders (which the
                // empty entry stands for), so TeX Live's copies win: the package folder, then the
                // bundle's files. MiKTeX installs its own packages and is left alone.
                let mut folders: Vec<PathBuf> = packages.iter().cloned().collect();
                let bundle = crate::installer::bundle_folders(&self.cache);
                extra_readable.extend(bundle.iter().cloned());
                folders.extend(bundle);
                if !folders.is_empty() {
                    let separator = if cfg!(windows) { ";" } else { ":" };
                    let listed: Vec<String> = folders.iter().map(|f| f.to_string_lossy().replace('\\', "/")).collect();
                    env.push(("TEXINPUTS".into(), format!(".{separator}{separator}{}", listed.join(separator))));
                }
                if let Some(p) = &packages {
                    env.push(("OSFONTDIR".into(), p.to_string_lossy().replace('\\', "/")));
                }
            }
            extra_readable.push(texlive.root());
            extra_readable.extend(texlive.support_folders());
            extra_writable.push(texmf_var.clone());
            if texlive.is_miktex() && jailed {
                // MiKTeX writes its per-user settings, data and logs as it runs; in the sandbox
                // they go to a private folder for the project instead of the user's own.
                let miktex = self.texlive_data.join(path_key(req.project)).join("miktex");
                for (var, sub) in [("MIKTEX_USERCONFIG", "config"), ("MIKTEX_USERDATA", "data"), ("MIKTEX_USERINSTALL", "install")] {
                    let dir = miktex.join(sub);
                    fs::create_dir_all(&dir)?;
                    env.push((var.into(), dir.to_string_lossy().into()));
                }
                extra_writable.push(miktex);
            }
            let mut path = vec![texlive.bin.clone()];
            if let Some(p) = std::env::var_os("PATH") {
                path.extend(std::env::split_paths(&p));
            }
            if let Ok(joined) = std::env::join_paths(path) {
                env.push(("PATH".into(), joined.to_string_lossy().into()));
            }
            let mut options = vec!["-synctex=1", "-interaction=nonstopmode", "-file-line-error", "-no-shell-escape"];
            if texlive.is_miktex() {
                // MiKTeX ignores max_print_line in the environment; its engines take options.
                options.extend(["--max-print-line=10000", "--error-line=254", "--half-error-line=238"]);
            }
            // MiKTeX's latexmk needs a separate Perl installation, which the sandbox can't reach.
            if let Some(latexmk) = texlive.tool("latexmk").filter(|_| !texlive.is_miktex()) {
                let mut args = vec![req.engine.latexmk_flag().to_string(), format!("-outdir={out_s}")];
                args.extend(options.iter().map(|o| format!("-latexoption={o}")));
                args.push(main_name.clone());
                runs.push((latexmk, args));
            } else {
                // No latexmk: two runs settle references and the table of contents, a third when
                // LaTeX still asks for one.
                let mut args: Vec<String> = options.iter().map(|s| s.to_string()).collect();
                args.push(format!("-output-directory={out_s}"));
                args.push(main_name.clone());
                for _ in 0..3 {
                    runs.push((engine_tool.clone(), args.clone()));
                }
                rerun_engine = true;
            }
        }

        let jail = jailed.then(|| procctl::Jail {
            name: format!("{CONTAINER_PREFIX}{}", path_key(req.project)),
            readable: vec![mirror.clone()],
            shared_readable: extra_readable.clone(),
            shared_writable: shared_writable.clone(),
            // Windows' known-folder lookup checks %APPDATA% exists (see Jail::visible).
            visible: std::env::var_os("APPDATA").map(PathBuf::from).into_iter().collect(),
            writable: std::iter::once(req.output.to_path_buf()).chain(extra_writable.iter().cloned()).collect(),
            executables: runs.iter().map(|(p, _)| p.clone()).collect(),
            // Only Tectonic downloads; the other engines never need the network.
            network: req.allow_downloads && req.engine == Engine::Builtin,
        });
        let cpu_limit = req.timeout.as_secs() + PROCESSOR_TIME_MARGIN;
        let mut status_ok = false;
        let mut timed_out = false;
        for (index, (program, args)) in runs.into_iter().enumerate() {
            if rerun_engine && index >= 2 && !asks_for_rerun(&req.output.join(format!("{stem}.log"))) {
                break;
            }
            if self.cancel.is_requested() {
                let _ = fs::remove_dir_all(&temporary);
                return Ok(BuildResult::finish(false, None, "Compilation cancelled before the compiler started.".into(), start, true, None));
            }
            let full_env = procctl::clean_environment(&env);
            let mut child = procctl::spawn(&procctl::Spec {
                program: &program,
                args: &args,
                cwd: main_dir,
                env: &full_env,
                log: &log_file,
                jail: jail.as_ref(),
                cpu_seconds: cpu_limit,
                memory_bytes: MEMORY_LIMIT,
            })?;
            let guard = child.guard.clone();
            *self.cancel.running.lock().unwrap() = Some(guard.clone());
            let status = loop {
                if let Some(code) = child.try_wait()? {
                    break Some(code);
                }
                if start.elapsed() > req.timeout {
                    timed_out = true;
                    guard.kill();
                    let _ = child.wait();
                    break None;
                }
                if self.cancel.is_requested() {
                    guard.kill();
                    let _ = child.wait();
                    break None;
                }
                std::thread::sleep(CHECK_INTERVAL);
            };
            *self.cancel.running.lock().unwrap() = None;
            drop(guard);
            status_ok = status == Some(0);
            if let Some(code) = status.filter(|c| *c != 0) {
                // Said in the log, so Details shows why a compiler that printed nothing stopped.
                use std::io::Write;
                let _ = writeln!(&log_file, "\n{} exited with code {}.", program.file_name().map(|n| n.to_string_lossy().into_owned()).unwrap_or_default(), procctl::describe_exit(code));
            }
            if !status_ok {
                break;
            }
        }
        drop(log_file);
        let _ = fs::remove_dir_all(&temporary);

        let mut log = fs::read(&log_path).map(|b| String::from_utf8_lossy(&b).into_owned()).unwrap_or_else(|_| "No compiler output.".into());
        // Tectonic can leave LaTeX warnings out of its own output; the transcript has them.
        let transcript = req.output.join(format!("{stem}.log"));
        if let Ok(details) = fs::read(&transcript) {
            if !details.is_empty() {
                log += &format!("\n──────── TeX transcript ({stem}.log) ────────\n\n");
                log += &String::from_utf8_lossy(&details);
            }
        }
        if jailed {
            // Messages name the copy; show the project's own paths.
            for (from, to) in [(mirror.to_string_lossy().into_owned(), req.project.to_string_lossy().into_owned())] {
                log = log.replace(&from, &to).replace(&from.replace('\\', "/"), &to.replace('\\', "/"));
            }
        }
        if timed_out {
            log += &format!("\nCompilation stopped after {} seconds. Check for an infinite TeX loop.\n", req.timeout.as_secs());
        }
        let pdf = req.output.join(format!("{stem}.pdf"));
        let exists = pdf.is_file();
        let readable = exists && looks_like_pdf(&pdf);
        let ok = !timed_out && status_ok && readable;
        let cancelled = self.cancel.is_requested() && !timed_out && !ok;
        if cancelled {
            log += "\nCompilation stopped by request.\n";
        }
        let failure = if ok || cancelled {
            None
        } else if timed_out {
            Some(Failure::Timeout)
        } else if !status_ok {
            Some(Failure::Compiler)
        } else if !exists {
            Some(Failure::MissingPdf)
        } else {
            Some(Failure::InvalidPdf)
        };
        // MiKTeX says what went wrong in its own log; in the sandbox that is in the project's
        // private MiKTeX folder. Its end goes in the build log, for Details.
        if !ok && req.engine != Engine::Builtin && self.texlive.as_ref().map(|t| t.is_miktex()).unwrap_or(false) {
            // The project's private MiKTeX folder (sandboxed), or the user's own (not).
            let logs = if jailed {
                self.texlive_data.join(path_key(req.project)).join("miktex").join("data").join("miktex").join("log")
            } else {
                std::env::var_os("LOCALAPPDATA").map(PathBuf::from).unwrap_or_default().join("MiKTeX").join("miktex").join("log")
            };
            let program = req.engine.program().unwrap_or("");
            let newest = fs::read_dir(&logs)
                .into_iter()
                .flatten()
                .flatten()
                .filter(|e| e.file_name().to_string_lossy().starts_with(program))
                .max_by_key(|e| e.metadata().and_then(|m| m.modified()).ok());
            if let Some(newest) = newest {
                if let Ok(text) = fs::read(newest.path()) {
                    let text = String::from_utf8_lossy(&text);
                    let tail: Vec<&str> = text.lines().rev().take(40).collect();
                    log += &format!("\n──────── MiKTeX log ({}) ────────\n", newest.file_name().to_string_lossy());
                    log += &tail.into_iter().rev().collect::<Vec<_>>().join("\n");
                    log += "\n";
                }
            }
        }
        if failure == Some(Failure::MissingPdf) {
            log += "\nThe compiler finished without producing a PDF.\n";
        }
        if failure == Some(Failure::InvalidPdf) {
            log += "\nThe compiler output is not a readable PDF.\n";
        }
        Ok(BuildResult::finish(ok, ok.then_some(pdf), log, start, cancelled, failure))
    }
}

/// A PDF starts with "%PDF-" and ends with "%%EOF" (allowing trailing whitespace).
pub fn looks_like_pdf(p: &Path) -> bool {
    let Ok(bytes) = fs::read(p) else { return false };
    if bytes.len() < 64 || !bytes.starts_with(b"%PDF-") {
        return false;
    }
    let tail = &bytes[bytes.len().saturating_sub(1024)..];
    tail.windows(5).any(|w| w == b"%%EOF")
}

/// One project's build folders: each build gets a fresh one; after a success the older ones go,
/// after a failure the failed one goes and the last good one stays.
pub struct BuildFolders {
    pub root: PathBuf,
}

impl BuildFolders {
    pub fn new(builds_root: &Path, project: &Path) -> BuildFolders {
        BuildFolders { root: builds_root.join(path_key(project)) }
    }
    /// Where sandboxed builds read their copy of the project.
    pub fn source(&self) -> PathBuf {
        self.root.join("source")
    }
    pub fn fresh(&self) -> std::io::Result<PathBuf> {
        fs::create_dir_all(&self.root)?;
        let stamp = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).unwrap().as_nanos();
        let p = self.root.join(format!("run-{stamp}"));
        fs::create_dir_all(&p)?;
        Ok(p)
    }
    pub fn keep_only(&self, keep: Option<&Path>) {
        if let Ok(entries) = fs::read_dir(&self.root) {
            for e in entries.flatten() {
                let p = e.path();
                if Some(p.as_path()) != keep && e.file_name().to_string_lossy().starts_with("run-") {
                    let _ = fs::remove_dir_all(&p);
                }
            }
        }
    }
}

/// LaTeX's request for another run, in its transcript.
fn asks_for_rerun(transcript: &Path) -> bool {
    let text = fs::read(transcript).map(|b| String::from_utf8_lossy(&b).into_owned()).unwrap_or_default();
    text.contains("Rerun to get") || text.contains("Label(s) may have changed") || text.contains("Please rerun LaTeX") || text.contains("rerunfilecheck Warning")
}

/// Tectonic's per-user settings folder on Windows.
fn tectonic_config_folder() -> Option<PathBuf> {
    std::env::var_os("APPDATA").map(|a| PathBuf::from(a).join("TectonicProject").join("Tectonic"))
}

/// Brings `to` up to date with the project at `from`: copies new and changed files (by size and
/// time), removes what the project no longer has. Skips links (they could lead anywhere), project
/// data and version-control folders, files over 512 MB, and files that can't be read just now
/// (another program has them locked, or removed them meanwhile): if the document needs one, TeX
/// says which, and one it doesn't need must not stop the build.
pub fn sync_mirror(from: &Path, to: &Path) -> std::io::Result<()> {
    use std::collections::HashSet;
    const MAX_FILE: u64 = 512 * 1024 * 1024;
    const MAX_FILES: usize = 20_000;
    fn walk(root: &Path, dir: &Path, to: &Path, keep: &mut HashSet<PathBuf>) -> std::io::Result<()> {
        let entries = match fs::read_dir(dir) {
            Ok(entries) => entries,
            Err(e) if dir == root => return Err(e),
            Err(_) => return Ok(()),
        };
        for entry in entries.flatten() {
            if keep.len() >= MAX_FILES {
                return Ok(());
            }
            let name = entry.file_name().to_string_lossy().into_owned();
            let Ok(ft) = entry.file_type() else { continue };
            if ft.is_symlink() || crate::project::HIDDEN_FOLDERS.iter().any(|h| name.eq_ignore_ascii_case(h)) {
                continue;
            }
            let rel = entry.path().strip_prefix(root).unwrap().to_path_buf();
            let dest = to.join(&rel);
            if ft.is_dir() {
                fs::create_dir_all(&dest)?;
                keep.insert(rel);
                walk(root, &entry.path(), to, keep)?;
            } else if ft.is_file() {
                let Ok(meta) = entry.metadata() else { continue };
                if meta.len() > MAX_FILE {
                    continue;
                }
                let same = fs::metadata(&dest).map(|d| d.len() == meta.len() && d.modified().ok() == meta.modified().ok()).unwrap_or(false);
                if !same {
                    // A copy of a read-only file is read-only too, and couldn't be replaced.
                    make_writable(&dest);
                    if let Err(e) = fs::copy(entry.path(), &dest) {
                        if readable(&entry.path()) {
                            return Err(e);
                        }
                        continue; // not kept: an old copy must not stand in for it
                    }
                    make_writable(&dest);
                    if let Ok(t) = meta.modified() {
                        let _ = File::options().write(true).open(&dest).and_then(|f| f.set_modified(t));
                    }
                }
                keep.insert(rel);
            }
        }
        Ok(())
    }
    fn readable(path: &Path) -> bool {
        use std::io::Read;
        File::open(path).and_then(|mut f| f.read(&mut [0; 1])).is_ok()
    }
    fn make_writable(path: &Path) {
        let Ok(mut permissions) = fs::metadata(path).map(|m| m.permissions()) else { return };
        if permissions.readonly() {
            #[cfg(unix)]
            {
                use std::os::unix::fs::PermissionsExt;
                permissions.set_mode(permissions.mode() | 0o200);
            }
            #[cfg(not(unix))]
            permissions.set_readonly(false);
            let _ = fs::set_permissions(path, permissions);
        }
    }
    fn prune(root: &Path, dir: &Path, keep: &HashSet<PathBuf>) {
        for entry in fs::read_dir(dir).into_iter().flatten().flatten() {
            let rel = entry.path().strip_prefix(root).unwrap().to_path_buf();
            let is_dir = entry.file_type().map(|t| t.is_dir()).unwrap_or(false);
            if !keep.contains(&rel) {
                make_writable(&entry.path());
                let _ = if is_dir { fs::remove_dir_all(entry.path()) } else { fs::remove_file(entry.path()) };
            } else if is_dir {
                prune(root, &entry.path(), keep);
            }
        }
    }
    fs::create_dir_all(to)?;
    let mut keep = HashSet::new();
    walk(from, from, to, &mut keep)?;
    prune(to, to, &keep);
    Ok(())
}
