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
        texlive: TexLive::find(),
        texlive_data: dir.join("texlive-data"),
        cancel: CancelHandle::default(),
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
