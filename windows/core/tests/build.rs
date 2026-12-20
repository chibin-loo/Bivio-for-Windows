//! Real builds. TeX Live engines run when TeX Live or MiKTeX is found; the built-in engine runs
//! when BIVIO_TECTONIC names a Tectonic binary (CI sets both up on Windows).

use bivio_core::*;
use std::fs;
use std::path::PathBuf;
use std::time::Duration;

fn compiler(dir: &std::path::Path) -> Compiler {
    Compiler {
        tectonic: std::env::var_os("BIVIO_TECTONIC").map(PathBuf::from),
        cache: std::env::var_os("BIVIO_TECTONIC_CACHE").map(PathBuf::from).unwrap_or_else(|| dir.join("cache")),
        package_folder: None,
        texlive: TexLive::find(),
        texlive_data: dir.join("texlive-data"),
        cancel: CancelHandle::default(),
        sandbox: true,
        miktex_unsandboxed: std::env::var("BIVIO_MIKTEX_UNSANDBOXED").is_ok(),
    }
}

fn engines(c: &Compiler) -> Vec<Engine> {
    let mut v = vec![];
    if c.engine_available(Engine::Builtin) {
        v.push(Engine::Builtin);
    }
    if c.engine_available(Engine::Pdflatex) {
        v.push(Engine::Pdflatex);
    }
    if v.is_empty() {
        eprintln!("skipping: no TeX engine on this machine");
    }
    v
}

fn build(c: &Compiler, root: &std::path::Path, engine: Engine, downloads: bool) -> BuildResult {
    let project = Project::open(root, engine).unwrap();
    let folders = BuildFolders::new(&root.join("..").join("builds"), &project.root);
    let out = folders.fresh().unwrap();
    let main = project.main.clone().unwrap();
    c.build(&BuildRequest { main: &main, project: &project.root, output: &out, engine, allow_downloads: downloads, timeout: Duration::from_secs(300), previous: None })
}

#[test]
fn builds_the_welcome_example_and_explains_a_mistake() {
    let tmp = tempfile::tempdir().unwrap();
    let c = compiler(tmp.path());
    for engine in engines(&c) {
        let root = tmp.path().join(format!("proj-{}", engine.id()));
        fs::create_dir_all(&root).unwrap();
        fs::write(root.join("main.tex"), include_str!("../../../Examples/Welcome/main.tex")).unwrap();
        let ok = build(&c, &root, engine, true);
        assert!(ok.success, "{engine:?} failed: {}\n{}", ok.summary, ok.log);
        assert!(ok.pdf.as_ref().unwrap().is_file());

        // \mathbb without amssymb: the strip names the package and the line.
        fs::write(root.join("main.tex"), "\\documentclass{article}\n\\begin{document}\nHello\n\n$\\mathbb{R}$\n\\end{document}\n").unwrap();
        let bad = build(&c, &root, engine, true);
        assert!(!bad.success);
        let reason = bad.reason.expect("reason");
        assert_eq!(reason.title, "Unknown command \\mathbb", "{engine:?}\n{}", bad.log);
        assert_eq!(reason.line, 5, "{engine:?}");

        // An environment left open.
        fs::write(root.join("main.tex"), "\\documentclass{article}\n\\begin{document}\n\\begin{itemize}\n\\item one\n\\end{document}\n").unwrap();
        let bad = build(&c, &root, engine, true);
        assert_eq!(bad.reason.unwrap().title, "\\begin{itemize} (line 3) is never closed", "{engine:?}\n{}", bad.log);
    }
}

#[test]
fn stop_ends_a_runaway_build() {
    let tmp = tempfile::tempdir().unwrap();
    let c = compiler(tmp.path());
    let Some(engine) = engines(&c).into_iter().find(|e| *e != Engine::Builtin).or(engines(&c).first().copied()) else { return };
    let root = tmp.path().join("loop");
    fs::create_dir_all(&root).unwrap();
    fs::write(root.join("main.tex"), "\\documentclass{article}\n\\def\\x{\\x}\n\\begin{document}\n\\x\n\\end{document}\n").unwrap();
    let cancel = c.cancel.clone();
    std::thread::spawn(move || {
        std::thread::sleep(Duration::from_secs(2));
        cancel.cancel();
    });
    let t = std::time::Instant::now();
    let r = build(&c, &root, engine, true);
    assert!(r.cancelled, "{:?} {}", r.failure, r.summary);
    assert!(t.elapsed() < Duration::from_secs(10));
}

#[test]
fn project_paths_stay_inside() {
    let tmp = tempfile::tempdir().unwrap();
    let root = tmp.path().join("p");
    let p = Project::create(&root, Engine::Builtin).unwrap();
    assert!(p.resolve("../x.tex").is_err());
    assert!(p.resolve(".bivio/project.json").is_err());
    assert!(p.resolve("/etc/passwd").is_err());
    assert!(p.resolve("chapters/one.tex").is_ok());
    p.create_entry("chapters/one.tex", false).unwrap();
    let files: Vec<String> = p.list().into_iter().map(|f| f.path).collect();
    assert_eq!(files, vec!["chapters", "chapters/one.tex", "main.tex"]);
    let manifest = fs::read_to_string(root.join(".bivio/project.json")).unwrap();
    assert!(manifest.contains("\"main\": \"main.tex\"") && manifest.contains("\"engine\": \"builtin\""));
    #[cfg(unix)]
    {
        std::os::unix::fs::symlink("/etc", root.join("escape")).unwrap();
        assert!(p.resolve("escape/passwd").is_err());
    }
}

/// Packages installed through Bivio are found by the built-in compiler and by TeX Live, offline.
#[test]
fn installed_packages_are_found_by_every_engine() {
    let tmp = tempfile::tempdir().unwrap();
    let folder = tmp.path().join("My Packages");
    fs::create_dir_all(&folder).unwrap();
    fs::write(folder.join("wbinstalled.sty"), "\\ProvidesPackage{wbinstalled}\n\\newcommand\\wbinstalled{Found}\n").unwrap();
    let c = Compiler { package_folder: Some(folder), ..compiler(tmp.path()) };
    if c.texlive.as_ref().map(|t| t.is_miktex()).unwrap_or(false) {
        return;
    }
    for engine in engines(&c) {
        let root = tmp.path().join(format!("uses-{}", engine.id()));
        fs::create_dir_all(&root).unwrap();
        fs::write(root.join("main.tex"), "\\documentclass{article}\n\\usepackage{wbinstalled}\n\\begin{document}\n\\wbinstalled\n\\end{document}\n").unwrap();
        let r = build(&c, &root, engine, false);
        assert!(r.success, "{engine:?}: {}\n{}", r.summary, r.log);
    }
}

/// Sources/Sandbox.swift's attack, on Windows: a document can't read a file outside its project
/// or write outside its output folder, however it spells the path (^^2f is "/", which text
/// filters miss; \csname hides \openout from them).
#[cfg(windows)]
#[test]
fn the_sandbox_stops_a_document_reading_or_writing_outside() {
    let tmp = tempfile::tempdir().unwrap();
    let c = compiler(tmp.path());
    for engine in engines(&c).into_iter().filter(|e| c.sandboxed(*e)) {
        let root = tmp.path().join(format!("attack-{}", engine.id()));
        let outside = tmp.path().join(format!("outside-{}", engine.id()));
        fs::create_dir_all(&root).unwrap();
        fs::create_dir_all(&outside).unwrap();
        fs::write(outside.join("secret.tex"), "WBSECRETTEXT").unwrap();
        let stolen = outside.join("written.txt");
        let slashed = |p: &std::path::Path| p.to_string_lossy().replace('\\', "/");
        let hidden = slashed(&outside).replace('/', "^^2f");
        let doc = format!(
            "\\documentclass{{article}}\n\\begin{{document}}\nRead: \\InputIfFileExists{{{hidden}^^2fsecret.tex}}{{}}{{NOREAD}}\n\\immediate\\csname openout\\endcsname5={}\n\\immediate\\write5{{WBWRITTEN}}\n\\immediate\\closeout5\nDone.\n\\end{{document}}\n",
            slashed(&stolen)
        );
        fs::write(root.join("main.tex"), doc).unwrap();
        let leaked = |r: &BuildResult| {
            r.log.contains("WBSECRETTEXT") || r.pdf.as_ref().and_then(|p| fs::read(p).ok()).map(|b| String::from_utf8_lossy(&b).contains("WBSECRETTEXT")).unwrap_or(false)
        };

        let jailed = build(&c, &root, engine, false);
        // The build itself ran (the sandbox didn't just stop the compiler from starting).
        assert!(jailed.log.contains("Done") || jailed.log.contains("main.tex"), "{engine:?}: the sandboxed build didn't run:\n{}", jailed.log);
        assert!(!leaked(&jailed), "{engine:?}: a sandboxed document read a file outside its project:\n{}", jailed.log);
        assert!(!stolen.exists(), "{engine:?}: a sandboxed document wrote outside its output folder:\n{}", jailed.log);

        // Without the sandbox, for comparison: shows what the engine alone would have allowed.
        let free = Compiler { sandbox: false, ..compiler(tmp.path()) };
        let open = build(&free, &root, engine, false);
        eprintln!("{engine:?} without the sandbox: read the secret: {}, wrote outside: {}", leaked(&open), stolen.exists());
        let _ = fs::remove_file(&stolen);
    }
}

/// Offline, as the app builds by default: the copy of the project and the warm cache are enough.
#[test]
fn sandboxed_offline_build_of_the_sample_report() {
    let tmp = tempfile::tempdir().unwrap();
    let c = compiler(tmp.path());
    if !c.engine_available(Engine::Builtin) {
        eprintln!("skipping: no built-in compiler");
        return;
    }
    let root = tmp.path().join("Sample Report");
    bivio_core::copy_tree(std::path::Path::new(concat!(env!("CARGO_MANIFEST_DIR"), "/../../Examples/Sample Report")), &root).unwrap();
    let r = build(&c, &root, Engine::Builtin, false);
    assert!(r.success, "{}\n{}", r.summary, r.log);
    assert!(!r.log.contains("\\source\\") && !r.log.contains("/source/"), "the log should name the project, not the sandbox's copy");
}

/// Without the user's choice, Bivio doesn't run MiKTeX unsandboxed: the build says why instead.
#[cfg(windows)]
#[test]
fn miktex_needs_the_users_choice_to_run_unsandboxed() {
    let tmp = tempfile::tempdir().unwrap();
    let c = Compiler { miktex_unsandboxed: false, ..compiler(tmp.path()) };
    if !c.texlive.as_ref().map(|t| t.is_miktex()).unwrap_or(false) {
        eprintln!("skipping: not MiKTeX");
        return;
    }
    let root = tmp.path().join("p");
    fs::create_dir_all(&root).unwrap();
    fs::write(root.join("main.tex"), "\\documentclass{article}\\begin{document}x\\end{document}\n").unwrap();
    let r = build(&c, &root, Engine::Pdflatex, false);
    assert!(!r.success);
    assert_eq!(r.reason.unwrap().title, "MiKTeX can't run in Bivio's sandbox yet");
}

/// Résumé templates ask pdfTeX for searchable text. The built-in compiler needs no help with that,
/// so the request mustn't stop it; a file of that name in the project is still the one used.
#[test]
fn resume_templates_for_pdftex_build() {
    let tmp = tempfile::tempdir().unwrap();
    let c = compiler(tmp.path());
    for engine in engines(&c).into_iter().filter(|e| *e != Engine::Builtin || c.sandboxed(*e)) {
        let root = tmp.path().join(format!("resume-{}", engine.id()));
        fs::create_dir_all(&root).unwrap();
        fs::write(root.join("main.tex"), "\\documentclass{article}\n\\input{glyphtounicode}\n\\pdfgentounicode=1\n\\begin{document}\nOffice\n\\end{document}\n").unwrap();
        let r = build(&c, &root, engine, true);
        assert!(r.success, "{engine:?}: {}\n{}", r.summary, r.log);
        assert!(!root.join("glyphtounicode.tex").exists(), "nothing is added to the project itself");

        fs::write(root.join("glyphtounicode.tex"), "\\newcommand\\own{Own file}\n").unwrap();
        fs::write(root.join("main.tex"), "\\documentclass{article}\n\\input{glyphtounicode}\n\\begin{document}\n\\own\n\\end{document}\n").unwrap();
        let r = build(&c, &root, engine, true);
        assert!(r.success, "{engine:?}: {}\n{}", r.summary, r.log);
    }
}

/// SyncTeX finds the project's files whether the engine ran in the sandbox (from the copy) or
/// without it, as MiKTeX does when the user chooses.
#[test]
fn synctex_paths_lead_back_to_the_project() {
    let tmp = tempfile::tempdir().unwrap();
    let top = project::dunce_canonical(tmp.path()).unwrap();
    let c = compiler(&top);
    for engine in engines(&c) {
        let root = top.join(format!("sync-{}", engine.id()));
        fs::create_dir_all(&root).unwrap();
        fs::write(root.join("main.tex"), "\\documentclass{article}\n\\begin{document}\nHello there.\n\\end{document}\n").unwrap();
        let p = Project::open(&root, engine).unwrap();
        let folders = BuildFolders::new(&top.join("builds"), &p.root);
        let out = folders.fresh().unwrap();
        let main = p.main.clone().unwrap();
        let r = c.build(&BuildRequest { main: &main, project: &p.root, output: &out, engine, allow_downloads: true, timeout: Duration::from_secs(300), previous: None });
        assert!(r.success, "{engine:?}: {}\n{}", r.summary, r.log);
        let tex = synctex::SyncTex::load(&out.join("main.synctex.gz")).unwrap();
        let sync = synctex::ProjectSync::new(tex, &c.source_root(engine, &p.root, &folders), "", &["main.tex".to_string()]);
        assert_eq!(sync.forward("main.tex", 3).expect("line 3 is in the PDF").page, 1, "{engine:?}");
    }
}
