//! Importing real PDFs with pdf2tex in the sandbox. Runs when BIVIO_PDF2TEX names pdf2tex.exe
//! (Reconstruct/build-windows.ps1) and BIVIO_TECTONIC a Tectonic binary, as on CI.

use bivio_core::pdfimport::{Importer, TIMEOUT};
use bivio_core::*;
use std::fs;
use std::path::{Path, PathBuf};
use std::time::{Duration, Instant};

const SOURCE: &str = r"\documentclass{article}
\usepackage{graphicx}
\begin{document}
\section{Measuring the rebuild}
The quick brown fox jumps over the lazy dog, and the importer has to bring back this sentence.

\begin{equation}
E = m c^2 + \frac{a}{b}
\end{equation}

\includegraphics[width=3cm]{picture.png}

\section{A second heading}
\begin{itemize}
\item Apples and pears.
\item Plums and cherries.
\end{itemize}
\end{document}
";

struct Setup {
    tmp: tempfile::TempDir,
    compiler: Compiler,
    importer: Importer,
}

fn setup() -> Option<Setup> {
    let (Some(tool), Some(tectonic)) = (std::env::var_os("BIVIO_PDF2TEX"), std::env::var_os("BIVIO_TECTONIC")) else {
        eprintln!("skipping: BIVIO_PDF2TEX and BIVIO_TECTONIC aren't both set");
        return None;
    };
    let tmp = tempfile::tempdir().unwrap();
    let compiler = Compiler {
        tectonic: Some(tectonic.into()),
        cache: std::env::var_os("BIVIO_TECTONIC_CACHE").map(PathBuf::from).unwrap_or_else(|| tmp.path().join("cache")),
        package_folder: None,
        texlive: None,
        texlive_data: tmp.path().join("texlive-data"),
        cancel: CancelHandle::default(),
        sandbox: true,
        miktex_unsandboxed: false,
    };
    let importer = Importer { tool: tool.into(), scratch: tmp.path().join("imports"), cancel: CancelHandle::default(), sandbox: true, timeout: TIMEOUT };
    Some(Setup { tmp, compiler, importer })
}

fn compile(s: &Setup, root: &Path) -> PathBuf {
    let project = Project::open(root, Engine::Builtin).unwrap();
    assert_eq!(project.engine, Engine::Builtin);
    let folders = BuildFolders::new(&s.tmp.path().join("builds"), &project.root);
    let out = folders.fresh().unwrap();
    let main = project.main.clone().expect("a main document");
    let built = s.compiler.build(&BuildRequest { main: &main, project: &project.root, output: &out, engine: Engine::Builtin, allow_downloads: true, timeout: Duration::from_secs(300), previous: None });
    assert!(built.success, "{}\n{}", built.summary, built.log);
    built.pdf.unwrap()
}

/// The folder imports are worked on is left empty.
fn assert_tidy(s: &Setup) {
    let left: Vec<_> = fs::read_dir(&s.importer.scratch).map(|d| d.flatten().map(|e| e.path()).collect()).unwrap_or_default();
    assert!(left.is_empty(), "{left:?}");
}

fn original(s: &Setup) -> PathBuf {
    let root = s.tmp.path().join("Original");
    fs::create_dir(&root).unwrap();
    fs::write(root.join("main.tex"), SOURCE).unwrap();
    fs::copy(Path::new(env!("CARGO_MANIFEST_DIR")).join("../../Reconstruct/Tests/assets/logo.png"), root.join("picture.png")).unwrap();
    let pdf = s.tmp.path().join("My résumé & paper.pdf");
    fs::copy(compile(s, &root), &pdf).unwrap();
    pdf
}

#[test]
fn a_pdf_becomes_a_project_that_compiles() {
    let Some(s) = setup() else { return };
    let pdf = original(&s);
    let before = fs::read(&pdf).unwrap();
    let destination = s.tmp.path().join("Rebuilt – paper");
    let start = Instant::now();
    let made = s.importer.import(&pdf, &destination).unwrap_or_else(|e| panic!("{}: {}", e.code, e.message));
    println!("imported in {:.1} s: {}", start.elapsed().as_secs_f64(), made.report);
    let tex = fs::read_to_string(destination.join("main.tex")).unwrap();
    println!("{tex}");
    for expected in ["\\section{Measuring the rebuild}", "\\section{A second heading}", "quick brown fox", "bring back this sentence", "\\begin{equation}", "\\frac", "\\begin{itemize}", "Plums and cherries", "\\includegraphics"] {
        assert!(tex.contains(expected), "no {expected}");
    }
    assert!(fs::read_dir(destination.join("images")).unwrap().count() >= 1);
    assert_eq!(made.report["pages"], 1);
    assert_eq!(fs::read(&pdf).unwrap(), before, "the original is only read");
    assert_eq!(fs::read(destination.join(bivio_core::pdfimport::ORIGINAL)).unwrap(), before, "the project keeps the PDF");
    assert_tidy(&s);
    #[cfg(windows)]
    for path in [destination.clone(), destination.join("main.tex"), pdf.clone()] {
        let listed = std::process::Command::new("icacls").arg(&path).output().unwrap();
        let listed = String::from_utf8_lossy(&listed.stdout).into_owned();
        assert!(!listed.contains("S-1-15-"), "the sandbox was given {}: {listed}", path.display());
    }
    compile(&s, &destination);
    // Never into a folder that exists.
    assert_eq!(s.importer.import(&pdf, &destination).unwrap_err().code, "ALREADY_EXISTS");
}

#[test]
fn what_cannot_be_imported_is_explained_and_leaves_nothing() {
    let Some(mut s) = setup() else { return };
    let new = s.tmp.path().join("New");
    let damaged = s.tmp.path().join("damaged.pdf");
    fs::write(&damaged, "%PDF-1.7\nthis is no document\n%%EOF\n").unwrap();
    let e = s.importer.import(&damaged, &new).unwrap_err();
    assert_eq!((e.code, e.message.contains("damaged")), ("INVALID_PDF", true), "{}", e.message);
    assert!(!new.exists());
    assert_tidy(&s);

    let pdf = original(&s);
    s.importer.timeout = Duration::ZERO;
    assert_eq!(s.importer.import(&pdf, &new).unwrap_err().code, "IMPORT_TIMEOUT");
    s.importer.timeout = TIMEOUT;
    s.importer.cancel.cancel();
    assert_eq!(s.importer.import(&pdf, &new).unwrap_err().code, "IMPORT_CANCELLED");
    assert!(!new.exists());
    assert_tidy(&s);
    s.importer.cancel.reset();
    s.importer.import(&pdf, &new).unwrap_or_else(|e| panic!("after a stop, the next works: {}", e.message));
}
