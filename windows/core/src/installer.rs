//! Port of Sources/PackageInstaller.swift, Sources/Packages.swift and the install ledger in
//! Sources/PackageCatalog.swift: what is installed, what a document is missing, and installing a
//! package with everything it needs.
//!
//! If Tectonic's bundle has the package, Tectonic fetches it into its cache; otherwise it comes
//! from CTAN's TeX Live archive (one small .tar.xz per package) into a package folder the
//! built-in compiler and TeX Live both search. A package that won't load is taken out again.
//!
//! Safeguards on what comes from CTAN (mirrors are run by third parties):
//! - Each archive must match the SHA-512 checksum and size TeX Live published for it, which the
//!   bundled catalog carries. Anything else is refused before it is unpacked, so whoever serves
//!   the file can serve only TeX Live's own.
//! - Downloads use HTTPS only (redirects included) and stop past the expected size.
//! - Archives are read in memory, never unpacked as they are. One with an absolute path or ".."
//!   is refused whole. Only regular files with plain TeX names are written, never over a file
//!   that is already there or that the bundle provides.
//! - Only names that are packages or classes in the catalog or the bundle are installed.

use crate::compiler::{looks_like_pdf, BuildRequest, BuildResult, Compiler, Engine, TIMEOUT};
use crate::diagnostics;
use crate::packages::{CatalogPackage, PackageCatalog};
use once_cell::sync::Lazy;
use regex::Regex;
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha512};
use std::collections::{BTreeMap, BTreeSet, HashSet};
use std::fs;
use std::io::Read;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicUsize, Ordering};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

/// Sources/Tuning.swift: Packages.
pub const MAX_ARCHIVE_BYTES: u64 = 256 << 20;
pub const MAX_PACKAGES_PER_INSTALL: usize = 60;
const DEPENDENCY_ROUNDS: usize = 6;
const DOWNLOAD_IDLE_TIMEOUT: Duration = Duration::from_secs(30);
const DOWNLOAD_TOTAL_TIMEOUT: Duration = Duration::from_secs(300);
const DOWNLOADS_AT_ONCE: usize = 4;

// ── What is installed ─────────────────────────────────────────────────────────────────────

/// Answers "is this installed?" from Tectonic's cache and Bivio's package folder, offline.
/// Installed files sit flat in bundles/data/<digest>/; <digest>.index lists every file the bundle
/// offers. Packages from CTAN sit flat in the package folder.
pub struct Inventory {
    pub cache: PathBuf,
    pub package_folder: PathBuf,
    offered: Mutex<Option<Arc<HashSet<String>>>>,
}

/// Something a document needs that isn't installed.
#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct MissingPackage {
    /// What the user wrote ("tcolorbox"), or a font's name ("msbm7").
    pub name: String,
    /// What TeX looks for: "tcolorbox.sty", "msbm7.pfb".
    pub file: String,
    /// "package", "font" or "file".
    pub kind: &'static str,
    /// Install can get it, from the compiler's bundle or from CTAN.
    pub installable: bool,
    /// The compiler's bundle has it: a build with downloads allowed fetches it.
    pub bundled: bool,
}

const FONT_EXTENSIONS: [&str; 8] = ["tfm", "pfb", "pfa", "otf", "ttf", "ttc", "vf", "enc"];

fn extension(file: &str) -> String {
    file.rsplit_once('.').map(|(_, e)| e.to_lowercase()).unwrap_or_default()
}
fn stem(file: &str) -> &str {
    file.rsplit_once('.').map(|(s, _)| s).unwrap_or(file)
}
fn is_package(file: &str) -> bool {
    matches!(extension(file).as_str(), "sty" | "cls")
}
/// The last part of a path as TeX reports it.
fn last_component(path: &str) -> &str {
    path.rsplit(['/', '\\']).next().unwrap_or(path)
}

fn file_names(folder: &Path) -> Vec<String> {
    fs::read_dir(folder)
        .into_iter()
        .flatten()
        .flatten()
        .map(|e| e.file_name().to_string_lossy().into_owned())
        .filter(|n| !n.starts_with('.'))
        .collect()
}

/// The folders holding the bundle files Tectonic has downloaded.
pub fn bundle_folders(cache: &Path) -> Vec<PathBuf> {
    let mut v: Vec<PathBuf> = fs::read_dir(cache.join("bundles").join("data")).into_iter().flatten().flatten().map(|e| e.path()).filter(|p| p.is_dir()).collect();
    v.sort();
    v
}

impl Inventory {
    pub fn new(cache: PathBuf, package_folder: PathBuf) -> Inventory {
        Inventory { cache, package_folder, offered: Mutex::new(None) }
    }

    /// Files in the package folder (from CTAN).
    pub fn stored(&self) -> BTreeSet<String> {
        file_names(&self.package_folder).into_iter().collect()
    }

    pub fn installed(&self) -> HashSet<String> {
        let mut names: HashSet<String> = self.stored().into_iter().collect();
        for folder in bundle_folders(&self.cache) {
            names.extend(file_names(&folder));
        }
        names
    }

    /// Every file the compiler's bundle has, downloaded or not. Read once there is an index.
    pub fn offered(&self) -> Arc<HashSet<String>> {
        let mut known = self.offered.lock().unwrap();
        if let Some(names) = known.as_ref() {
            return names.clone();
        }
        let mut names = HashSet::new();
        for e in fs::read_dir(self.cache.join("bundles").join("data")).into_iter().flatten().flatten() {
            if e.path().extension().map(|x| x == "index").unwrap_or(false) {
                let text = fs::read(e.path()).unwrap_or_default();
                names.extend(String::from_utf8_lossy(&text).lines().filter_map(|l| l.split(' ').next()).filter(|n| !n.is_empty()).map(String::from));
            }
        }
        let names = Arc::new(names);
        if !names.is_empty() {
            *known = Some(names.clone());
        }
        names
    }

    /// What a failed build's document needs that isn't installed: the files the build reported,
    /// and (built-in compiler) everything else the project asks for, so one Install gets all of
    /// them. Empty when the build didn't stop for a missing file. TeX Live has packages of its
    /// own this inventory can't see, so with `from_log_only` only what the build reported counts.
    pub fn missing(&self, root: &Path, files: &[String], log: &str, from_log_only: bool, catalog: &PackageCatalog) -> Vec<MissingPackage> {
        let offered = self.offered();
        let reported: Vec<String> = not_found_files(log)
            .into_iter()
            // Other misses (an image, an \input chapter) are the project's own.
            .filter(|f| is_file_name(f) && (is_package(f) || offered.contains(f) || catalog.owner(f).is_some()))
            .collect();
        let fonts: Vec<String> = if from_log_only {
            vec![]
        } else {
            missing_font_files(log).into_iter().filter_map(|names| names.into_iter().find(|n| offered.contains(n))).collect()
        };
        if reported.is_empty() && fonts.is_empty() {
            return vec![];
        }
        let mut wanted: Vec<(String, String)> = Vec::new();
        if !from_log_only {
            for rel in files.iter().filter(|f| matches!(extension(f).as_str(), "tex" | "sty" | "cls")) {
                let text = fs::read(root.join(rel)).unwrap_or_default();
                wanted.extend(requested_files(&String::from_utf8_lossy(&text)));
            }
        }
        wanted.extend(reported.into_iter().map(|f| (if is_package(&f) { stem(&f).to_string() } else { f.clone() }, f)));
        wanted.extend(fonts.into_iter().map(|f| (if extension(&f) == "enc" { f.clone() } else { stem(&f).to_string() }, f)));

        let local: HashSet<&str> = files.iter().map(|f| last_component(f)).collect();
        // Under TeX Live a file the build reported missing is missing even if Bivio has a copy.
        let installed = if from_log_only { HashSet::new() } else { self.installed() };
        let mut seen = HashSet::new();
        let mut result = Vec::new();
        for (name, file) in wanted {
            if installed.contains(&file) || local.contains(file.as_str()) || !seen.insert(file.clone()) {
                continue;
            }
            let kind = if is_package(&file) { "package" } else if FONT_EXTENSIONS.contains(&extension(&file).as_str()) { "font" } else { "file" };
            let bundled = offered.contains(&file);
            result.push(MissingPackage { installable: bundled || catalog.owner(&file).is_some(), bundled, name, file, kind });
        }
        result
    }

    /// Deletes these files from the compiler cache and the package folder (an uninstall).
    pub fn remove(&self, files: &[String]) -> usize {
        let mut folders = bundle_folders(&self.cache);
        folders.push(self.package_folder.clone());
        let mut removed = 0;
        for folder in folders {
            for file in files.iter().filter(|f| is_file_name(f)) {
                if fs::remove_file(folder.join(file)).is_ok() {
                    removed += 1;
                }
            }
        }
        removed
    }
}

static REQUEST: Lazy<Regex> = Lazy::new(|| Regex::new(r"\\(usepackage|RequirePackage|documentclass|LoadClass)\s*(?:\[[^\]]*\])?\s*\{([^}]*)\}").unwrap());
static NOT_FOUND: Lazy<Regex> = Lazy::new(|| Regex::new(r"File `([^']+)' not found").unwrap());
// XeTeX: "! Font TU/lmr/m/it/9=[lmroman9-italic]:mapping=tex-text; at 9.0pt not loadable: ...",
// "Font OT1/cmr/m/n/9=cmr9 at 9.0pt not loadable", "Font \x="Some Family/I" not loadable".
static UNLOADABLE_FONT: Lazy<Regex> = Lazy::new(|| Regex::new(r"Font [^=\n]*=(.+?)(?: at [0-9.]+pt| scaled [0-9]+)? not loadable").unwrap());
// xdvipdfmx naming the glyph or encoding file it couldn't open.
static FONT_REPORT: Lazy<Regex> =
    Lazy::new(|| Regex::new(r"(?i)(?:could not|couldn't|unable to|cannot|can find this font|mapped to a physical font|was assumed|not found)").unwrap());
static FONT_FILE: Lazy<Regex> =
    Lazy::new(|| Regex::new(r"(?i)[A-Za-z0-9][A-Za-z0-9_+-]*(?:\.[A-Za-z0-9_+-]+)*\.(?:tfm|pfb|pfa|otf|ttf|ttc|vf|enc)\b").unwrap());

fn strip_comment(line: &str) -> &str {
    let mut escaped = false;
    for (i, c) in line.char_indices() {
        if c == '%' && !escaped {
            return &line[..i];
        }
        escaped = c == '\\' && !escaped;
    }
    line
}

/// (name, file) pairs a source file asks for. Comments are ignored, and names built from macros
/// are skipped because their real value is only known while compiling.
pub fn requested_files(source: &str) -> Vec<(String, String)> {
    let text = source.lines().map(strip_comment).collect::<Vec<_>>().join("\n");
    let mut result = Vec::new();
    for m in REQUEST.captures_iter(&text) {
        let ext = if matches!(&m[1], "documentclass" | "LoadClass") { "cls" } else { "sty" };
        for name in m[2].split(',').map(str::trim) {
            if !name.is_empty() && !name.contains(['\\', '#', '/']) {
                result.push((name.to_string(), format!("{name}.{ext}")));
            }
        }
    }
    result
}

/// Files a log says weren't found. TeX also shows the macro that says so ("File `#1.#2' not
/// found"), which names none.
pub fn not_found_files(log: &str) -> Vec<String> {
    let mut seen = HashSet::new();
    NOT_FOUND.captures_iter(log).map(|m| m[1].to_string()).filter(|f| !f.contains('#') && seen.insert(f.clone())).collect()
}

/// Fonts a failed build couldn't load (XeTeX) or write into the PDF (xdvipdfmx). Each entry lists
/// the file names that font could be, best first. Names with a folder, and system fonts named by
/// family, are the project's or the computer's own.
pub fn missing_font_files(log: &str) -> Vec<Vec<String>> {
    let text = unwrap_tex_lines(log);
    let mut result = Vec::new();
    for m in UNLOADABLE_FONT.captures_iter(&text) {
        let raw = &m[1];
        let bracketed = raw.starts_with('[');
        let name: String = if bracketed {
            raw[1..].chars().take_while(|c| *c != ']').collect()
        } else if raw.starts_with('"') {
            continue;
        } else {
            raw.chars().take_while(|c| *c != ':' && *c != ' ').collect()
        };
        if name.is_empty() || name.contains(['/', '\\']) {
            continue;
        }
        result.push(if FONT_EXTENSIONS.contains(&extension(&name).as_str()) {
            vec![name]
        } else {
            let kinds = if bracketed { ["otf", "ttf", "pfb"] } else { ["tfm", "otf", "ttf"] };
            kinds.iter().map(|e| format!("{name}.{e}")).collect()
        });
    }
    for line in text.lines().filter(|l| !l.contains("not loadable") && FONT_REPORT.is_match(l)) {
        result.extend(FONT_FILE.find_iter(line).map(|m| vec![m.as_str().to_string()]));
    }
    result
}

/// TeX breaks its transcript lines at 79 characters, even inside a name. Joins them again.
fn unwrap_tex_lines(log: &str) -> String {
    let mut out = String::with_capacity(log.len());
    for line in log.lines() {
        out.push_str(line);
        if line.chars().count() != 79 {
            out.push('\n');
        }
    }
    out
}

// ── What was installed with Install ───────────────────────────────────────────────────────

/// Remembers which packages came with an Install click, so only those offer Uninstall; what ships
/// with Bivio stays. TeX Live package name → the files it installed.
pub struct Ledger {
    path: PathBuf,
    data: LedgerData,
}

#[derive(Default, Serialize, Deserialize)]
struct LedgerData {
    #[serde(default)]
    packages: BTreeMap<String, BTreeSet<String>>,
    /// Files that load only with a particular compiler, and what to say about it.
    #[serde(default)]
    notes: BTreeMap<String, String>,
}

impl Ledger {
    pub fn open(path: PathBuf) -> Ledger {
        let data = fs::read(&path).ok().and_then(|b| serde_json::from_slice(&b).ok()).unwrap_or_default();
        Ledger { path, data }
    }
    pub fn contains(&self, package: &str) -> bool {
        self.data.packages.contains_key(package)
    }
    pub fn note(&self, file: &str) -> Option<&str> {
        self.data.notes.get(file).map(String::as_str)
    }
    /// Credits files a CTAN install put in the package folder to that package.
    pub fn record(&mut self, package: &str, files: &[String]) -> std::io::Result<()> {
        if files.is_empty() {
            return Ok(());
        }
        self.data.packages.entry(package.into()).or_default().extend(files.iter().cloned());
        self.save()
    }
    /// Credits packages and classes new in the compiler cache to the packages that own them,
    /// including dependencies that came along.
    pub fn record_new<'a>(&mut self, files: impl Iterator<Item = &'a String>, catalog: &PackageCatalog) -> std::io::Result<()> {
        let mut touched = false;
        for file in files {
            if let Some(owner) = catalog.owner(file) {
                self.data.packages.entry(owner.into()).or_default().insert(file.clone());
                touched = true;
            }
        }
        if touched { self.save() } else { Ok(()) }
    }
    pub fn set_note(&mut self, file: &str, note: Option<String>) -> std::io::Result<()> {
        let before = self.data.notes.get(file).cloned();
        if before == note {
            return Ok(());
        }
        match note {
            Some(n) => self.data.notes.insert(file.into(), n),
            None => self.data.notes.remove(file),
        };
        self.save()
    }
    /// The package's files that no other installed package lists: removing them breaks nothing else.
    pub fn files_only_in(&self, package: &str) -> Vec<String> {
        let others: HashSet<&String> = self.data.packages.iter().filter(|(n, _)| *n != package).flat_map(|(_, f)| f).collect();
        self.data.packages.get(package).into_iter().flatten().filter(|f| !others.contains(f)).cloned().collect()
    }
    pub fn remove(&mut self, package: &str) -> std::io::Result<()> {
        for file in self.data.packages.remove(package).unwrap_or_default() {
            self.data.notes.remove(&file);
        }
        self.save()
    }
    fn save(&self) -> std::io::Result<()> {
        if let Some(dir) = self.path.parent() {
            fs::create_dir_all(dir)?;
        }
        crate::project::write_atomic(&self.path, &serde_json::to_vec_pretty(&self.data)?)
    }
}

// ── Installing ────────────────────────────────────────────────────────────────────────────

/// A package from CTAN and the files it put in the package folder.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Added {
    pub name: String,
    pub files: Vec<String>,
}

#[derive(Debug, Clone)]
pub struct Outcome {
    pub ok: bool,
    /// For the person who clicked Install.
    pub message: String,
    pub added: Vec<Added>,
    /// When it loads only with one of TeX Live's compilers: what to say beside the package.
    pub note: Option<String>,
}

/// Why a package didn't load in a test document.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum LoadProblem {
    NeedsEngine(Engine),
    NeedsNewerLatex,
    MissingFile(String),
    Other(String),
}

#[derive(Debug, Clone)]
struct FetchError {
    message: String,
    /// The download arrived but failed verification: the connection isn't to blame.
    rejected: bool,
    /// It isn't the file the catalog describes, as when the package is newer on CTAN.
    outdated: bool,
}

impl FetchError {
    fn new(message: impl Into<String>) -> FetchError {
        FetchError { message: message.into(), rejected: false, outdated: false }
    }
    fn rejected(message: impl Into<String>) -> FetchError {
        FetchError { message: message.into(), rejected: true, outdated: false }
    }
    fn outdated(message: impl Into<String>) -> FetchError {
        FetchError { message: message.into(), rejected: true, outdated: true }
    }
}

/// Where TeX Live keeps one package's files; {} is its name. mirror.ctan.org redirects to a
/// nearby mirror, a different one from time to time, so it is asked again when a mirror is down or
/// out of date.
pub fn default_sources() -> Vec<String> {
    vec!["https://mirror.ctan.org/systems/texlive/tlnet/archive/{}.tar.xz".into(); 3]
}

pub struct Installer<'a> {
    pub catalog: &'a PackageCatalog,
    pub inventory: &'a Inventory,
    /// Its package folder must be the inventory's.
    pub compiler: &'a Compiler,
    /// A folder of its own for test documents, emptied afterwards.
    pub scratch: PathBuf,
    /// Tried in order for each package: HTTPS addresses, or paths in a local folder (tests).
    pub sources: Vec<String>,
    /// Status lines while it works ("Downloading pkginfograb, needed by codedescribe…").
    pub progress: &'a (dyn Fn(&str) + Sync),
}

impl Installer<'_> {
    /// True when the compiler's bundle has none of the package's files, so it comes from CTAN.
    pub fn needs_ctan(&self, p: &CatalogPackage) -> bool {
        let offered = self.inventory.offered();
        !p.f.iter().any(|f| offered.contains(f))
    }

    /// Installs a package or class file ("codedescribe.sty") with what it needs.
    pub fn install(&self, file: &str) -> Outcome {
        let mut added = Vec::new();
        let result = self.install_inner(file, &mut added);
        let _ = fs::remove_dir_all(&self.scratch);
        match result {
            Ok((message, note)) => Outcome { ok: true, message, added, note },
            Err(message) => {
                self.roll_back(&added);
                Outcome { ok: false, message, added: vec![], note: None }
            }
        }
    }

    fn install_inner(&self, file: &str, added: &mut Vec<Added>) -> Result<(String, Option<String>), String> {
        if !is_requestable(file) {
            return Err(format!("{file} isn't the name of a LaTeX package or class, so it can't be installed."));
        }
        let name = stem(file);
        let from_ctan = !self.inventory.offered().contains(file);
        fs::create_dir_all(&self.inventory.package_folder).map_err(|e| format!("Bivio's package folder can't be used: {e}"))?;
        let mut tried = HashSet::new();

        // 1. From CTAN: the package and the dependencies TeX Live lists for it.
        if from_ctan {
            let owner = self.catalog.owner(file).and_then(|o| self.catalog.package(o)).ok_or_else(|| format!("No TeX Live package provides {file}. Check the spelling."))?;
            let wanted = self.required_from_ctan(owner, &mut tried);
            self.fetch(&wanted, &owner.n, name, added)?;
        }

        // 2. Load it in a test document. Tectonic fetches bundle files it needs; any file still
        //    missing is traced to its package and fetched from CTAN, a few rounds at most.
        (self.progress)(&format!("Testing {name}…"));
        let mut result = self.try_loading(file, Engine::Builtin);
        for _ in 0..DEPENDENCY_ROUNDS {
            if result.success {
                break;
            }
            let mut more = Vec::new();
            for f in not_found_files(&result.log) {
                if let Some(owner) = self.catalog.owner(&f).and_then(|o| self.catalog.package(o)).filter(|p| self.needs_ctan(p)) {
                    more.extend(self.required_from_ctan(owner, &mut tried));
                }
            }
            if more.is_empty() {
                break;
            }
            let needed_by = added.first().map(|a| a.name.clone()).unwrap_or_else(|| name.to_string());
            self.fetch(&more, &needed_by, name, added)?;
            result = self.try_loading(file, Engine::Builtin);
        }
        let installed = self.installed_message(name, added);
        if result.success {
            return Ok((installed, None));
        }

        // 3. It is there but won't load with the built-in compiler.
        let ctan_files: HashSet<String> = added.iter().flat_map(|a| a.files.iter().cloned()).collect();
        let problem = diagnose(&result.log, &ctan_files);
        if let LoadProblem::MissingFile(missing) = &problem {
            return Err(if self.inventory.offered().contains(missing) {
                format!("Could not download {missing}, which {name} needs. Check your internet connection and try again.")
            } else {
                format!("Could not install {name}: it needs {missing}, which no TeX Live package provides.")
            });
        }
        if !from_ctan && !self.inventory.installed().contains(file) {
            return Err(format!("Could not download {name}. Check your internet connection and try again."));
        }
        let engine = match &problem {
            LoadProblem::NeedsEngine(e) => *e,
            LoadProblem::NeedsNewerLatex => Engine::Pdflatex,
            // Some packages stop a bare test document (they want options, a particular class or
            // something in the document) yet work when used properly: keep it, and say so.
            LoadProblem::Other(error) => return Ok((format!("{installed} A test document that loads it stopped with: {error}"), None)),
            LoadProblem::MissingFile(_) => unreachable!(),
        };
        let newer = problem == LoadProblem::NeedsNewerLatex;
        // TeX Live here may load it; keep it if so. (MiKTeX gets its packages on its own.)
        let live = self.compiler.texlive.as_ref().filter(|t| !t.is_miktex());
        if live.map(|t| t.has(engine)).unwrap_or(false) && self.try_loading(file, engine).success {
            let title = engine.title();
            return Ok(if newer {
                (
                    format!("{installed} It needs a newer LaTeX than the built-in compiler has, so choose a TeX Live compiler, such as {title}, in the toolbar to use it."),
                    Some("Needs a TeX Live compiler: the built-in one's LaTeX is too old for it. Choose one in the toolbar.".into()),
                )
            } else {
                (
                    format!("{installed} It works only with {title}: choose it in the toolbar to use it."),
                    Some(format!("Works only with {title}. Choose it in the toolbar.")),
                )
            });
        }
        let reason = if newer {
            format!("{name} needs a newer LaTeX than the built-in compiler has (TeX Live 2022).")
        } else {
            format!("{name} works only with {}.", engine.title())
        };
        Err(if live.is_some() {
            format!("{reason} TeX Live on this computer couldn't load it either.")
        } else {
            format!("{reason} Install TeX Live (tug.org/texlive), then choose {} in the toolbar and install it again.", engine.title())
        })
    }

    /// The package and the dependencies TeX Live lists for it that must come from CTAN and aren't
    /// installed yet. Dependencies the bundle has are left to Tectonic.
    fn required_from_ctan<'c>(&'c self, start: &'c CatalogPackage, tried: &mut HashSet<String>) -> Vec<&'c CatalogPackage> {
        let installed = self.inventory.installed();
        let mut order = Vec::new();
        let mut stack = vec![start];
        while let Some(p) = stack.pop() {
            if !tried.insert(p.n.clone()) || !self.needs_ctan(p) {
                continue;
            }
            if p.n != start.n && p.f.iter().any(|f| installed.contains(f)) {
                continue;
            }
            order.push(p);
            stack.extend(p.dep.iter().rev().filter_map(|d| self.catalog.package(d)));
        }
        order
    }

    /// Downloads and checks these packages, then writes their files to the package folder.
    /// Nothing is written unless all of them pass. `added` grows as files are written, so a
    /// failure half-way can be taken back.
    fn fetch(&self, packages: &[&CatalogPackage], needed_by: &str, name: &str, added: &mut Vec<Added>) -> Result<(), String> {
        // What a test build's log says is missing comes from the package's own code, which could
        // name packages it doesn't need: no install brings more than this many.
        if added.len() + packages.len() > MAX_PACKAGES_PER_INSTALL {
            return Err(format!("Did not install {name}: it would bring more than {MAX_PACKAGES_PER_INSTALL} packages with it. Nothing was installed."));
        }
        let next = AtomicUsize::new(0);
        let results: Vec<Mutex<Option<Result<Vec<TexFile>, FetchError>>>> = packages.iter().map(|_| Mutex::new(None)).collect();
        std::thread::scope(|scope| {
            for _ in 0..packages.len().min(DOWNLOADS_AT_ONCE) {
                scope.spawn(|| loop {
                    let i = next.fetch_add(1, Ordering::SeqCst);
                    let Some(p) = packages.get(i) else { break };
                    (self.progress)(&if p.n == needed_by { format!("Downloading {}…", p.n) } else { format!("Downloading {}, needed by {needed_by}…", p.n) });
                    *results[i].lock().unwrap() = Some(self.download(p).and_then(|bytes| tex_files(&bytes)));
                });
            }
        });
        let mut contents = Vec::new();
        for (p, result) in packages.iter().zip(results) {
            match result.into_inner().unwrap().unwrap_or_else(|| Err(FetchError::new("the download stopped."))) {
                Ok(files) => contents.push((p.n.clone(), files)),
                Err(e) if e.outdated => {
                    return Err(format!(
                        "Did not install {}: {} Nothing was installed. If this keeps happening, {} has probably been updated on CTAN since this version of Bivio was made; a newer Bivio will have it.",
                        p.n, e.message, p.n
                    ))
                }
                Err(e) if e.rejected => return Err(format!("Did not install {}: {} Nothing was installed.", p.n, e.message)),
                Err(e) => return Err(format!("Could not download {} from CTAN: {} Check your internet connection and try again.", p.n, e.message)),
            }
        }
        for (package, files) in contents {
            added.push(Added { name: package.clone(), files: vec![] });
            let written = &mut added.last_mut().unwrap().files;
            self.write_files(files, written).map_err(|e| format!("Could not install {package}: its files couldn't be saved ({e})."))?;
            written.sort();
        }
        Ok(())
    }

    /// Writes files flat into the package folder. Skips files the bundle has (the bundle's copy
    /// stays the one used) and files another package already put there.
    fn write_files(&self, files: Vec<TexFile>, written: &mut Vec<String>) -> std::io::Result<()> {
        let offered = self.inventory.offered();
        for TexFile { name, bytes } in files {
            let target = self.inventory.package_folder.join(&name);
            if offered.contains(&name) || target.exists() {
                continue;
            }
            // Written here, then renamed: whole or not at all, with this folder's permissions.
            let part = self.inventory.package_folder.join(format!(".{name}.part"));
            fs::write(&part, &bytes).and_then(|_| fs::rename(&part, &target)).inspect_err(|_| {
                let _ = fs::remove_file(&part);
            })?;
            written.push(name);
        }
        Ok(())
    }

    /// One package's archive, checked against the catalog's checksum and size: from the first
    /// source that has TeX Live's exact bytes.
    fn download(&self, p: &CatalogPackage) -> Result<Vec<u8>, FetchError> {
        if !is_package_name(&p.n) {
            return Err(FetchError::rejected("its name isn't a valid TeX Live package name."));
        }
        let checksum = p.h.as_deref().map(str::to_lowercase).filter(|h| h.len() == 128 && h.bytes().all(|b| b.is_ascii_hexdigit()));
        let (Some(checksum), Some(size)) = (checksum, p.z.filter(|z| *z > 0 && *z <= MAX_ARCHIVE_BYTES)) else {
            return Err(FetchError::rejected("Bivio's package catalog has no checksum for it, so the download couldn't be verified."));
        };
        let mut error: Option<FetchError> = None;
        for source in &self.sources {
            let place = source.replace("{}", &p.n);
            let got = if place.contains("://") { from_web(&place, size) } else { fs::read(&place).map_err(|_| FetchError::new("it isn't there.")) };
            let checked = got.and_then(|bytes| {
                if bytes.len() as u64 == size && hex(&Sha512::digest(&bytes)) == checksum {
                    Ok(bytes)
                } else {
                    Err(FetchError::outdated("the file CTAN sent didn't match the checksum in Bivio's package catalog, so it was discarded."))
                }
            });
            match checked {
                Ok(bytes) => return Ok(bytes),
                // A file that doesn't match says more than a mirror that didn't answer.
                Err(e) if e.outdated || error.is_none() => error = Some(e),
                Err(_) => {}
            }
        }
        Err(error.unwrap_or_else(|| FetchError::new("there is nowhere to download it from.")))
    }

    fn roll_back(&self, added: &[Added]) {
        for file in added.iter().flat_map(|a| &a.files).filter(|f| is_file_name(f)) {
            let _ = fs::remove_file(self.inventory.package_folder.join(file));
        }
    }

    /// Compiles a two-line document that loads the package (or uses the class), in the build
    /// sandbox. The built-in compiler may download from its bundle: this runs only from an
    /// Install click.
    fn try_loading(&self, file: &str, engine: Engine) -> BuildResult {
        let project = self.scratch.join("test");
        let output = self.scratch.join("builds").join(format!("run-{}", engine.id()));
        for old in [&project, &output] {
            let _ = fs::remove_dir_all(old);
        }
        let name = stem(file);
        let source = if file.ends_with(".cls") {
            format!("\\documentclass{{{name}}}\n\\begin{{document}}\nx\n\\end{{document}}\n")
        } else {
            format!("\\documentclass{{article}}\n\\usepackage{{{name}}}\n\\begin{{document}}\nx\n\\end{{document}}\n")
        };
        let main = project.join("install.tex");
        // A folder that can't be written shows as the compiler not starting.
        let _ = fs::create_dir_all(&project).and_then(|_| fs::write(&main, source));
        let mut result = self.compiler.build(&BuildRequest {
            main: &main,
            project: &project,
            output: &output,
            engine,
            allow_downloads: engine == Engine::Builtin,
            timeout: TIMEOUT,
            previous: None,
        });
        result.success &= result.pdf.as_deref().map(looks_like_pdf).unwrap_or(false);
        result
    }

    fn installed_message(&self, name: &str, added: &[Added]) -> String {
        let own = [self.catalog.owner(&format!("{name}.sty")), self.catalog.owner(&format!("{name}.cls"))];
        let extras: Vec<&str> = added.iter().map(|a| a.name.as_str()).filter(|n| *n != name && !own.contains(&Some(*n))).collect();
        match extras.len() {
            0 => format!("Installed {name}."),
            1 => format!("Installed {name}, plus {}, which it needs.", extras[0]),
            n => format!("Installed {name}, plus {n} packages it needs: {}.", extras.join(", ")),
        }
    }
}

static LUATEX_ONLY: Lazy<Regex> = Lazy::new(|| {
    Regex::new(r"lua(la)?tex (is )?(required|needed)|requires? lua(la)?tex|(only|must be) (works?|runs?|used|compiled)? ?(with|under) lua(la)?tex|needs lua(la)?tex|directlua.{0,40}undefined").unwrap()
});
static PDFTEX_ONLY: Lazy<Regex> =
    Lazy::new(|| Regex::new(r"pdf(la)?tex (is )?(required|needed)|requires? pdf(la)?tex|(only|must be) (works?|runs?|used|compiled)? ?(with|under) pdf(la)?tex").unwrap());
static OLDER_RELEASE: Lazy<Regex> = Lazy::new(|| Regex::new(r"but only release .{0,40} is available").unwrap());

/// Reads a failed test document's log for the reason the package didn't load.
pub fn diagnose(log: &str, ctan_files: &HashSet<String>) -> LoadProblem {
    let lower = log.to_lowercase();
    if LUATEX_ONLY.is_match(&lower) {
        return LoadProblem::NeedsEngine(Engine::Lualatex);
    }
    if PDFTEX_ONLY.is_match(&lower) {
        return LoadProblem::NeedsEngine(Engine::Pdflatex);
    }
    if let Some(missing) = not_found_files(log).into_iter().next() {
        return LoadProblem::MissingFile(missing);
    }
    if OLDER_RELEASE.is_match(&lower) {
        return LoadProblem::NeedsNewerLatex;
    }
    // An undefined command inside the package's own (newer) files: it relies on LaTeX features
    // the bundle's older LaTeX doesn't have.
    let issues: Vec<_> = diagnostics::parse(log).into_iter().filter(|i| i.severity == diagnostics::Severity::Error).collect();
    if issues.iter().any(|i| ctan_files.contains(last_component(&i.file)) && i.message.to_lowercase().contains("undefined control sequence")) {
        return LoadProblem::NeedsNewerLatex;
    }
    let first = issues.iter().find(|i| i.line > 0).or(issues.first());
    LoadProblem::Other(match first {
        Some(i) if i.line > 0 => format!("{} ({}, line {})", i.message, last_component(&i.file), i.line),
        Some(i) => i.message.clone(),
        None => "an error".into(),
    })
}

// ── Checks on names, downloads and archives ───────────────────────────────────────────────

static PACKAGE_NAME: Lazy<Regex> = Lazy::new(|| Regex::new(r"\A[A-Za-z0-9][A-Za-z0-9_+-]{0,99}\z").unwrap());
static FILE_NAME: Lazy<Regex> = Lazy::new(|| Regex::new(r"\A[A-Za-z0-9][A-Za-z0-9._+-]{0,199}\z").unwrap());
/// Names Windows keeps for devices, whatever follows the first dot.
static DEVICE_NAME: Lazy<Regex> = Lazy::new(|| Regex::new(r"(?i)\A(con|prn|aux|nul|com[0-9]|lpt[0-9])(\.|\z)").unwrap());

/// A TeX Live package name: letters, digits, "-", "_", "+" (no dots, slashes or spaces).
pub fn is_package_name(name: &str) -> bool {
    PACKAGE_NAME.is_match(name)
}
/// A file TeX reads, as TeX Live names them: no path, no leading dot, no spaces or quotes, and
/// nothing Windows reads as something else.
pub fn is_file_name(name: &str) -> bool {
    FILE_NAME.is_match(name) && !name.ends_with('.') && !DEVICE_NAME.is_match(name)
}
/// A package or class someone can ask to install (\usepackage / \documentclass).
pub fn is_requestable(file: &str) -> bool {
    is_file_name(file) && (file.ends_with(".sty") || file.ends_with(".cls"))
}
/// A relative path inside an archive: not absolute, no "..", no drive, no control characters.
pub fn is_safe_entry(path: &str) -> bool {
    !path.is_empty() && !path.starts_with(['/', '~']) && !path.contains(['\\', ':']) && !path.split('/').any(|part| part == "..") && !path.chars().any(char::is_control)
}

/// A Windows, Mac or Linux program, by how its file begins.
fn is_program(bytes: &[u8]) -> bool {
    const MAGIC: [[u8; 4]; 7] = [
        [0xfe, 0xed, 0xfa, 0xce],
        [0xfe, 0xed, 0xfa, 0xcf],
        [0xce, 0xfa, 0xed, 0xfe],
        [0xcf, 0xfa, 0xed, 0xfe],
        [0xca, 0xfe, 0xba, 0xbe],
        [0xbe, 0xba, 0xfe, 0xca],
        [0x7f, 0x45, 0x4c, 0x46],
    ];
    if MAGIC.iter().any(|m| bytes.starts_with(m)) {
        return true;
    }
    // "MZ" alone could begin a text; a Windows program also says where its "PE" header is.
    bytes.starts_with(b"MZ")
        && bytes.get(0x3c..0x40).map(|b| u32::from_le_bytes(b.try_into().unwrap()) as usize).and_then(|at| bytes.get(at..at.checked_add(4)?)) == Some(b"PE\0\0".as_slice())
}

struct TexFile {
    name: String,
    bytes: Vec<u8>,
}

/// The files TeX reads in a package archive (its tex/ and fonts/ folders). Links, hidden files
/// and names that aren't plain TeX file names are left out.
fn tex_files(archive: &[u8]) -> Result<Vec<TexFile>, FetchError> {
    let damaged = |_| FetchError::rejected("the archive couldn't be read, so it was discarded.");
    let mut tar = Vec::new();
    lzma_rs::xz_decompress(&mut &archive[..], &mut tar).map_err(|_| FetchError::rejected("the archive couldn't be read, so it was discarded."))?;
    let mut files: Vec<TexFile> = Vec::new();
    for entry in tar::Archive::new(&tar[..]).entries().map_err(damaged)? {
        let mut entry = entry.map_err(damaged)?;
        let path = String::from_utf8(entry.path_bytes().into_owned()).unwrap_or_default();
        if !is_safe_entry(&path) {
            return Err(FetchError::rejected(format!("the archive holds a path outside its own folder ({}), so it was discarded.", path.escape_debug())));
        }
        // A few packages keep their files under texmf-dist/.
        let inside = path.strip_prefix("texmf-dist/").unwrap_or(&path);
        if !(inside.starts_with("tex/") || inside.starts_with("fonts/")) || !entry.header().entry_type().is_file() {
            continue;
        }
        let name = last_component(inside).to_string();
        let mut bytes = Vec::new();
        entry.read_to_end(&mut bytes).map_err(damaged)?;
        // TeX Live puts programs in bin/ and scripts/, never among the files TeX reads.
        if is_program(&bytes) {
            return Err(FetchError::rejected("its TeX files include a compiled program, which a TeX package never needs."));
        }
        if is_file_name(&name) && !files.iter().any(|f| f.name.eq_ignore_ascii_case(&name)) {
            files.push(TexFile { name, bytes });
        }
    }
    Ok(files)
}

fn hex(bytes: &[u8]) -> String {
    bytes.iter().map(|b| format!("{b:02x}")).collect()
}

#[cfg(windows)]
fn web_agent() -> Result<ureq::Agent, FetchError> {
    // Windows' own TLS, with the certificates Windows trusts.
    let tls = native_tls::TlsConnector::builder().min_protocol_version(Some(native_tls::Protocol::Tlsv12)).build().map_err(|e| FetchError::new(format!("{e}.")))?;
    Ok(agent_builder().tls_connector(Arc::new(tls)).build())
}
#[cfg(not(windows))]
fn web_agent() -> Result<ureq::Agent, FetchError> {
    Ok(agent_builder().build())
}
fn agent_builder() -> ureq::AgentBuilder {
    // https_only holds for every redirect too.
    ureq::AgentBuilder::new().https_only(true).try_proxy_from_env(true).timeout_connect(Duration::from_secs(15)).timeout_read(DOWNLOAD_IDLE_TIMEOUT)
}

/// Downloads a file over HTTPS. Stops once more bytes arrive than expected.
fn from_web(url: &str, size: u64) -> Result<Vec<u8>, FetchError> {
    let insecure = || FetchError::rejected("its address isn't secure (HTTPS).");
    if !url.starts_with("https://") {
        return Err(insecure());
    }
    let too_much = || FetchError::outdated("the file CTAN sent is larger than Bivio's package catalog says, so it was discarded.");
    let response = web_agent()?.get(url).call().map_err(|e| match e {
        ureq::Error::Status(code, _) => FetchError::new(format!("the server answered {code}.")),
        ureq::Error::Transport(t) if t.kind() == ureq::ErrorKind::InsecureRequestHttpsOnly => insecure(),
        ureq::Error::Transport(t) => FetchError::new(format!("{}.", t.kind())),
    })?;
    if response.header("Content-Length").and_then(|l| l.parse::<u64>().ok()).map(|l| l > size).unwrap_or(false) {
        return Err(too_much());
    }
    let start = Instant::now();
    let mut reader = response.into_reader();
    let mut bytes = Vec::new();
    let mut chunk = vec![0u8; 1 << 16];
    loop {
        let n = reader.read(&mut chunk).map_err(|e| FetchError::new(format!("the connection stopped ({e}).")))?;
        if n == 0 {
            return Ok(bytes);
        }
        bytes.extend_from_slice(&chunk[..n]);
        if bytes.len() as u64 > size {
            return Err(too_much());
        }
        if start.elapsed() > DOWNLOAD_TOTAL_TIMEOUT {
            return Err(FetchError::new("it took too long."));
        }
    }
}
