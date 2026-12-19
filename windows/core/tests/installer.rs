//! Port of tests/PackageInstallerTests.swift and tests/MissingPackagesTests.swift. Installs that
//! load a package in a test document need BIVIO_TECTONIC (CI sets it up); some use CTAN.

use bivio_core::installer::*;
use bivio_core::packages::PackageCatalog;
use bivio_core::*;
use serde_json::json;
use sha2::{Digest, Sha512};
use std::collections::{BTreeSet, HashSet};
use std::fs;
use std::path::{Path, PathBuf};
use std::sync::Mutex;
use std::time::Duration;

const SNAPSHOT: &str = "2026-12-02";

struct Setup {
    tmp: tempfile::TempDir,
    inventory: Inventory,
    compiler: Compiler,
}

fn setup() -> Setup {
    let tmp = tempfile::tempdir().unwrap();
    let cache = std::env::var_os("BIVIO_TECTONIC_CACHE").map(PathBuf::from).unwrap_or_else(|| tmp.path().join("cache"));
    let folder = tmp.path().join("Packages");
    let compiler = Compiler {
        tectonic: std::env::var_os("BIVIO_TECTONIC").map(PathBuf::from),
        cache: cache.clone(),
        package_folder: Some(folder.clone()),
        texlive: None,
        texlive_data: tmp.path().join("texlive-data"),
        cancel: CancelHandle::default(),
        sandbox: true,
        miktex_unsandboxed: false,
    };
    Setup { inventory: Inventory::new(cache, folder), compiler, tmp }
}

impl Setup {
    fn has_engine(&self) -> bool {
        let yes = self.compiler.engine_available(Engine::Builtin);
        if !yes {
            eprintln!("skipping: BIVIO_TECTONIC isn't set");
        }
        yes
    }
    /// Installs a file, and returns the outcome and the status lines shown.
    fn install(&self, catalog: &PackageCatalog, sources: Vec<String>, file: &str) -> (Outcome, Vec<String>) {
        let steps = Mutex::new(Vec::new());
        let progress = |line: &str| steps.lock().unwrap().push(line.to_string());
        let scratch = self.tmp.path().join("installs");
        let outcome = Installer { catalog, inventory: &self.inventory, compiler: &self.compiler, scratch: scratch.clone(), sources, progress: &progress }.install(file);
        assert!(!scratch.exists(), "Install left downloads or test documents behind");
        (outcome, steps.into_inner().unwrap())
    }
}

fn real_catalog() -> PackageCatalog {
    let path = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../Vendor/TeXCatalog/catalog.json");
    PackageCatalog::load(&fs::read_to_string(path).unwrap()).unwrap()
}

/// One entry of a test archive.
enum Entry<'a> {
    File(&'a str, &'a [u8]),
    Link(&'a str, &'a str),
}

/// Packs entries as TeX Live does (.tar.xz), names unchecked, into folder/<name>.tar.xz.
fn archive(folder: &Path, name: &str, entries: &[Entry]) -> Vec<u8> {
    let mut tar = tar::Builder::new(Vec::new());
    for entry in entries {
        let mut header = tar::Header::new_ustar();
        let (path, body): (&str, &[u8]) = match entry {
            Entry::File(p, b) => (p, b),
            Entry::Link(p, _) => (p, b""),
        };
        header.as_mut_bytes()[..path.len()].copy_from_slice(path.as_bytes());
        if let Entry::Link(_, target) = entry {
            header.set_entry_type(tar::EntryType::Symlink);
            header.set_link_name(target).unwrap();
        }
        header.set_size(body.len() as u64);
        header.set_mode(0o755);
        header.set_cksum();
        tar.append(&header, body).unwrap();
    }
    let tar = tar.into_inner().unwrap();
    let mut xz = Vec::new();
    lzma_rs::xz_compress(&mut &tar[..], &mut xz).unwrap();
    fs::create_dir_all(folder).unwrap();
    fs::write(folder.join(format!("{name}.tar.xz")), &xz).unwrap();
    xz
}

fn catalog_entry(name: &str, dep: &[&str], archive: Option<&[u8]>) -> serde_json::Value {
    let mut e = json!({"n": name, "c": "", "d": "", "t": [], "f": [format!("{name}.sty")], "dep": dep});
    if let Some(bytes) = archive {
        e["h"] = Sha512::digest(bytes).iter().map(|b| format!("{b:02x}")).collect::<String>().into();
        e["z"] = bytes.len().into();
    }
    e
}

fn catalog_of(entries: Vec<serde_json::Value>) -> PackageCatalog {
    PackageCatalog::load(&json!({ "packages": entries }).to_string()).unwrap()
}

fn style(name: &str) -> String {
    format!("\\ProvidesPackage{{{name}}}\n\\newcommand\\{name}{{ok}}\n")
}

fn names(added: &[Added]) -> Vec<&str> {
    added.iter().map(|a| a.name.as_str()).collect()
}

#[test]
fn refused_downloads_install_nothing() {
    let s = setup();
    let ctan = s.tmp.path().join("ctan");
    let file = |n: &str| format!("tex/latex/{n}/{n}.sty");
    let simple = |n: &str, body: &str| archive(&ctan, n, &[Entry::File(&file(n), body.as_bytes())]);

    // wbswapped: the catalog's checksum is for the real archive; the mirror serves another.
    let genuine = simple("wbswapped", &style("wbswapped"));
    simple("wbswapped", &(style("wbswapped") + "\\immediate\\write18{calc}\n"));
    simple("wbunsigned", &style("wbunsigned"));
    let escape = archive(&ctan, "wbescape", &[Entry::File(&file("wbescape"), b"x"), Entry::File("../../wbescaped.sty", b"x")]);
    let drive = archive(&ctan, "wbdrive", &[Entry::File("C:/wbdrive.sty", b"x")]);
    let mut exe = vec![0u8; 0x100];
    exe[..2].copy_from_slice(b"MZ");
    exe[0x3c] = 0x80;
    exe[0x80..0x84].copy_from_slice(b"PE\0\0");
    let program = archive(&ctan, "wbprogram", &[Entry::File(&file("wbprogram"), b"x"), Entry::File("tex/latex/wbprogram/helper.sty", &exe)]);
    let damaged = b"not an archive at all".to_vec();
    fs::write(ctan.join("wbdamaged.tar.xz"), &damaged).unwrap();

    let catalog = catalog_of(vec![
        catalog_entry("wbswapped", &[], Some(&genuine)),
        catalog_entry("wbunsigned", &[], None),
        catalog_entry("wbescape", &[], Some(&escape)),
        catalog_entry("wbdrive", &[], Some(&drive)),
        catalog_entry("wbprogram", &[], Some(&program)),
        catalog_entry("wbdamaged", &[], Some(&damaged)),
        catalog_entry("wbgone", &[], Some(&damaged)),
        // Needs a package that is refused: nothing of its own may stay either.
        catalog_entry("wbneedy", &["wbswapped"], Some(&simple("wbneedy", &style("wbneedy")))),
    ]);
    let local = vec![format!("{}/{{}}.tar.xz", ctan.display())];
    for (name, says) in [
        ("wbswapped", "checksum"),
        ("wbunsigned", "no checksum"),
        ("wbescape", "outside"),
        ("wbdrive", "outside"),
        ("wbprogram", "compiled program"),
        ("wbdamaged", "couldn't be read"),
        ("wbgone", "isn't there"),
        ("wbneedy", "checksum"),
    ] {
        let (outcome, _) = s.install(&catalog, local.clone(), &format!("{name}.sty"));
        assert!(!outcome.ok && outcome.message.contains(says), "{name}: {}", outcome.message);
        assert!(s.inventory.stored().is_empty() && outcome.added.is_empty(), "{name} left {:?}", s.inventory.stored());
    }
    assert!(!s.tmp.path().join("wbescaped.sty").exists());

    let plain = vec!["http://mirror.ctan.org/systems/texlive/tlnet/archive/{}.tar.xz".to_string()];
    let (outcome, _) = s.install(&catalog, plain, "wbswapped.sty");
    assert!(!outcome.ok && outcome.message.contains("HTTPS"), "{}", outcome.message);

    for bad in ["../evil.sty", "a b.sty", "x^^5cinput.sty", ".hidden.sty", "evil", "dir/x.sty", "x.sty\n.cls", "x.sty\n", "aux.sty", "x.sty:y.sty"] {
        let (outcome, _) = s.install(&catalog, local.clone(), bad);
        assert!(!outcome.ok && outcome.message.contains("isn't the name"), "{bad}: {}", outcome.message);
    }
    let (outcome, _) = s.install(&catalog, local, "wbunheard.sty");
    assert!(!outcome.ok && outcome.message.contains("No TeX Live package provides wbunheard.sty"), "{}", outcome.message);
    for (entry, safe) in [("tex/latex/x/x.sty", true), ("tlpkg/tlpobj/x.tlpobj", true), ("../x.sty", false), ("tex/../../x", false), ("/etc/x", false), ("~/x", false), ("tex/x\u{1b}.sty", false), ("tex\\x", false), ("C:x", false)] {
        assert_eq!(is_safe_entry(entry), safe, "{entry}");
    }
}

#[test]
fn installs_bring_what_they_need_and_only_plain_files() {
    let s = setup();
    if !s.has_engine() {
        return;
    }
    // wbtop lists wbdeclared, and also loads wbhidden, which it doesn't list.
    let ctan = s.tmp.path().join("ctan");
    let pack = |n: &str, body: &str| archive(&ctan, n, &[Entry::File(&format!("tex/latex/{n}/{n}.sty"), body.as_bytes())]);
    let top = pack("wbtop", "\\ProvidesPackage{wbtop}\n\\RequirePackage{wbdeclared}\n\\RequirePackage{wbhidden}\n");
    let declared = pack("wbdeclared", &style("wbdeclared"));
    let hidden = pack("wbhidden", &style("wbhidden"));
    let links = archive(
        &ctan,
        "wblinks",
        &[
            Entry::File("texmf-dist/tex/latex/wblinks/wblinks.sty", style("wblinks").as_bytes()),
            Entry::File("texmf-dist/tex/latex/wblinks/wbtool.lua", b"-- helper\n"),
            Entry::File("texmf-dist/tex/latex/wblinks/.hidden.sty", b"hidden"),
            Entry::File("texmf-dist/tex/latex/wblinks/article.cls", b"not the real one"),
            Entry::File("texmf-dist/doc/latex/wblinks/readme.txt", b"doc"),
            Entry::Link("texmf-dist/tex/latex/wblinks/wbsecret.sty", "/secret.txt"),
        ],
    );
    let missing = pack("wbmissing", "\\ProvidesPackage{wbmissing}\n\\RequirePackage{wbnowhere}\n");
    let catalog = catalog_of(vec![
        catalog_entry("wbtop", &["wbdeclared"], Some(&top)),
        catalog_entry("wbdeclared", &[], Some(&declared)),
        catalog_entry("wbhidden", &[], Some(&hidden)),
        catalog_entry("wblinks", &[], Some(&links)),
        catalog_entry("wbmissing", &["wbdeclared"], Some(&missing)),
    ]);
    // The first place has nothing, as when a mirror is down: the second is used.
    let sources = vec![format!("{}/nowhere/{{}}.tar.xz", ctan.display()), format!("{}/{{}}.tar.xz", ctan.display())];

    let (outcome, _) = s.install(&catalog, sources.clone(), "wbmissing.sty");
    assert!(!outcome.ok && outcome.message.contains("wbnowhere.sty, which no TeX Live package provides"), "{}", outcome.message);
    assert!(s.inventory.stored().is_empty(), "a failed install also takes out what it downloaded: {:?}", s.inventory.stored());

    let (outcome, steps) = s.install(&catalog, sources.clone(), "wbtop.sty");
    assert_eq!(outcome.message, "Installed wbtop, plus 2 packages it needs: wbdeclared, wbhidden.");
    assert!(outcome.ok && names(&outcome.added) == ["wbtop", "wbdeclared", "wbhidden"], "{:?}", outcome.added);
    assert!(steps.contains(&"Downloading wbhidden, needed by wbtop…".to_string()), "{steps:?}");

    // Uninstall: files another installed package lists stay, and the ledger is kept on disk.
    let path = s.tmp.path().join("Installed Packages.json");
    let mut ledger = Ledger::open(path.clone());
    for a in &outcome.added {
        ledger.record(&a.name, &a.files).unwrap();
    }
    ledger.record("sharer", &["wbhidden.sty".to_string()]).unwrap();
    assert!(ledger.files_only_in("wbhidden").is_empty());
    assert_eq!(ledger.files_only_in("wbtop"), ["wbtop.sty"]);
    assert_eq!(s.inventory.remove(&ledger.files_only_in("wbtop")), 1);
    ledger.remove("wbtop").unwrap();
    assert_eq!(s.inventory.stored(), BTreeSet::from(["wbdeclared.sty".to_string(), "wbhidden.sty".to_string()]));
    let again = Ledger::open(path);
    assert!(again.contains("wbdeclared") && !again.contains("wbtop"));

    let (outcome, _) = s.install(&catalog, sources, "wblinks.sty");
    assert!(outcome.ok && outcome.added[0].files == ["wblinks.sty", "wbtool.lua"], "{} {:?}", outcome.message, outcome.added);
}

#[test]
fn installs_from_ctan_and_the_bundle_then_builds_offline() {
    let s = setup();
    if !s.has_engine() {
        return;
    }
    let catalog = real_catalog();
    let build = |text: &str| {
        let root = s.tmp.path().join("uses");
        fs::create_dir_all(&root).unwrap();
        fs::write(root.join("main.tex"), text).unwrap();
        let out = s.tmp.path().join("builds").join("run-1");
        s.compiler.build(&BuildRequest { main: &root.join("main.tex"), project: &root, output: &out, engine: Engine::Builtin, allow_downloads: false, timeout: Duration::from_secs(120), previous: None })
    };
    let document = "\\documentclass{article}\n\\usepackage{fixdif}\n\\usepackage{units}\n\\begin{document}\n$\\d x$ \\unit[1]{m}\n\\end{document}\n";
    let failed = build(document);
    assert!(!failed.success);
    // The whole list at once, each with where it comes from.
    let files = ["main.tex".to_string()];
    let missing = s.inventory.missing(&s.tmp.path().join("uses"), &files, &failed.log, false, &catalog);
    let found: Vec<(&str, bool, bool)> = missing.iter().map(|m| (m.file.as_str(), m.installable, m.bundled)).collect();
    assert_eq!(found, [("fixdif.sty", true, false), ("units.sty", true, true)], "{}", failed.log);

    let (outcome, _) = s.install(&catalog, default_sources(SNAPSHOT), "fixdif.sty");
    assert_eq!(outcome.message, "Installed fixdif.");
    assert!(outcome.ok && s.inventory.stored().contains("fixdif.sty"));
    // units is in the compiler's bundle: Tectonic fetches it, into its cache.
    let (outcome, _) = s.install(&catalog, default_sources(SNAPSHOT), "units.sty");
    assert!(outcome.ok && outcome.added.is_empty() && s.inventory.installed().contains("units.sty"), "{}", outcome.message);
    let ok = build(document);
    assert!(ok.success, "{}", ok.log);

    // The dated copy of the archive, for packages updated since the catalog was made.
    s.inventory.remove(&["fixdif.sty".to_string()]);
    let (outcome, _) = s.install(&catalog, default_sources(SNAPSHOT)[1..].to_vec(), "fixdif.sty");
    assert!(outcome.ok, "{}", outcome.message);
}

/// A real package written for a newer LaTeX than the bundle's: taken out again, with the reason.
#[test]
fn a_package_that_cant_load_is_taken_out_again() {
    let s = setup();
    if !s.has_engine() {
        return;
    }
    let (outcome, _) = s.install(&real_catalog(), default_sources(SNAPSHOT), "tikzfill.sty");
    assert!(!outcome.ok && outcome.message.contains("newer LaTeX") && outcome.message.contains("TeX Live"), "{}", outcome.message);
    assert!(s.inventory.stored().is_empty(), "{:?}", s.inventory.stored());
}

#[test]
fn reads_why_a_package_didnt_load() {
    let none = HashSet::new();
    assert_eq!(diagnose("! Package luacode Error: LuaTeX is required for this package.", &none), LoadProblem::NeedsEngine(Engine::Lualatex));
    assert_eq!(diagnose("! LaTeX Error: This package requires pdfTeX.", &none), LoadProblem::NeedsEngine(Engine::Pdflatex));
    assert_eq!(diagnose("! LaTeX Error: File `nothere.sty' not found.", &none), LoadProblem::MissingFile("nothere.sty".into()));
    let newer = HashSet::from(["new.code.tex".to_string()]);
    assert_eq!(diagnose("error: new.code.tex:12: Undefined control sequence", &newer), LoadProblem::NeedsNewerLatex);
    assert_eq!(diagnose("error: doc.tex:3: Something else went wrong", &none), LoadProblem::Other("Something else went wrong (doc.tex, line 3)".into()));
}

#[test]
fn lists_what_a_document_is_missing() {
    let tmp = tempfile::tempdir().unwrap();
    let (cache, root) = (tmp.path().join("cache"), tmp.path().join("project"));
    let data = cache.join("bundles").join("data");
    fs::create_dir_all(data.join("abc")).unwrap();
    fs::create_dir_all(&root).unwrap();
    fs::write(data.join("abc.index"), "article.cls 0 10\ntcolorbox.sty 10 10\nmsbm7.pfb 20 10\n").unwrap();
    fs::write(data.join("abc").join("article.cls"), "x").unwrap();
    let inventory = Inventory::new(cache, tmp.path().join("Packages"));
    let catalog = catalog_of(vec![catalog_entry("fixdif", &[], None), catalog_entry("tcolorbox", &[], None)]);
    fs::write(root.join("main.tex"), "\\documentclass[a4paper]{article}\n% \\usepackage{commented}\n\\usepackage{fixdif, mine}\n\\usepackage{tcolorbox}\n\\usepackage{tcolourbox}\n\\usepackage{\\name}\n").unwrap();
    let files = ["main.tex".to_string(), "styles/mine.sty".to_string()];

    let log = "! LaTeX Error: File `fixdif.sty' not found.\n<inserted text> File `#1.#2' not found.\n! LaTeX Error: File `figure.png' not found.\n";
    let missing = inventory.missing(&root, &files, log, false, &catalog);
    let found: Vec<(&str, bool, bool)> = missing.iter().map(|m| (m.name.as_str(), m.installable, m.bundled)).collect();
    assert_eq!(found, [("fixdif", true, false), ("tcolorbox", true, true), ("tcolourbox", false, false)]);
    // TeX Live has packages of its own: only what its build reported counts.
    let missing = inventory.missing(&root, &files, log, true, &catalog);
    assert_eq!(missing.iter().map(|m| m.file.as_str()).collect::<Vec<_>>(), ["fixdif.sty"]);
    // A build that failed for another reason isn't blamed on packages.
    assert!(inventory.missing(&root, &files, "! Undefined control sequence.\n", false, &catalog).is_empty());

    let font = inventory.missing(&root, &[], "warning: Could not locate a virtual/physical font for TFM \"msbm7\".\nerror: This font is mapped to a physical font \"msbm7.pfb\".\n", false, &catalog);
    assert_eq!(font.iter().map(|m| (m.name.as_str(), m.kind)).collect::<Vec<_>>(), [("msbm7", "font")]);
    assert_eq!(
        missing_font_files("! Font TU/lmr/m/it/9=[lmroman9-italic]:mapping=tex-text; at 9.0pt not loadable: Metric (TFM) file not found.\n! Font \\x=\"Some Family/I\" not loadable: x.\nFont OT1/cmr/m/n/9=cmr9 at 9.0pt not loadable\n"),
        [vec!["lmroman9-italic.otf", "lmroman9-italic.ttf", "lmroman9-italic.pfb"], vec!["cmr9.tfm", "cmr9.otf", "cmr9.ttf"]]
    );
}
