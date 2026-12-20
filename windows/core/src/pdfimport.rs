//! Importing a PDF as a LaTeX project: Sources/PDFImport.swift of the macOS app, for Windows.
//!
//! pdf2tex (Reconstruct/) reads the PDF in Bivio's sandbox. It gets a copy of the PDF, one private
//! folder it can write to, and no network. What it leaves there is checked like any other untrusted
//! input (names, kinds and sizes), and only then copied into the new project folder, so a failed,
//! stopped or misbehaving import leaves nothing behind and never touches an existing file.

use crate::compiler::{path_key, CancelHandle, CONTAINER_PREFIX};
use crate::procctl;
use once_cell::sync::Lazy;
use regex::Regex;
use serde::Serialize;
use serde_json::{json, Map, Value};
use std::fs::{self, File};
use std::io::{self, Read, Seek, SeekFrom};
use std::path::{Path, PathBuf};
use std::time::{Duration, Instant};

// Sources/Tuning.swift: PDFImport.
pub const TIMEOUT: Duration = Duration::from_secs(120);
pub const MAX_INPUT_BYTES: u64 = 128 << 20;
/// The imported PDF, kept in the project.
pub const ORIGINAL: &str = "original.pdf";
const MAX_SOURCE_BYTES: u64 = 32 << 20;
const MAX_REPORT_BYTES: u64 = 1 << 20;
const MAX_IMAGE_BYTES: u64 = 512 << 20;
const MAX_IMAGES: usize = 2000;
const LOG_TAIL_BYTES: u64 = 8192;
const MEMORY_LIMIT: u64 = 4 * 1024 * 1024 * 1024;
const CHECK_INTERVAL: Duration = Duration::from_millis(50);
/// Windows' "An Application Control policy has blocked this file" (Smart App Control).
const BLOCKED_BY_POLICY: i32 = 4551;

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct ImportError {
    /// The macOS app's error codes, for assistants.
    pub code: &'static str,
    pub message: String,
}

impl std::fmt::Display for ImportError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str(&self.message)
    }
}

fn fail<T>(code: &'static str, message: impl Into<String>) -> Result<T, ImportError> {
    Err(ImportError { code, message: message.into() })
}

fn io_failed(what: &str, e: io::Error) -> ImportError {
    ImportError { code: "IMPORT_FAILED", message: format!("{what}: {e}") }
}

#[derive(Debug, Serialize)]
pub struct Imported {
    pub project: PathBuf,
    /// pdf2tex's import-report.json.
    pub report: Value,
    pub warnings: Vec<String>,
}

pub struct Importer {
    /// pdf2tex.exe, in a folder of its own with the libraries it loads.
    pub tool: PathBuf,
    /// Where imports are worked on: a folder of Bivio's own.
    pub scratch: PathBuf,
    pub cancel: CancelHandle,
    pub sandbox: bool,
    pub timeout: Duration,
}

/// Removes the working folder however the import ends.
struct Staging(PathBuf);
impl Drop for Staging {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.0);
    }
}

impl Importer {
    /// Rebuilds `pdf` as a LaTeX project in `destination`, a folder that doesn't exist yet.
    pub fn import(&self, pdf: &Path, destination: &Path) -> Result<Imported, ImportError> {
        let start = Instant::now();
        // Not exists(), which is false for a link that leads nowhere.
        if fs::symlink_metadata(destination).is_ok() {
            return fail("ALREADY_EXISTS", "Choose a new project folder: there is already something with that name.");
        }
        if !destination.parent().map(|p| p.is_dir()).unwrap_or(false) {
            return fail("NOT_FOUND", "The folder to put the project in doesn't exist.");
        }
        if !self.tool.is_file() {
            return fail("IMPORT_UNAVAILABLE", "The PDF importer is missing from this installation. Reinstall Bivio.");
        }
        let staging = Staging(self.scratch.join(format!("import-{}-{}", std::process::id(), path_key(destination))));
        let _ = fs::remove_dir_all(&staging.0);
        let (input_dir, work) = (staging.0.join("input"), staging.0.join("work"));
        let temporary = work.join("tmp");
        for d in [&input_dir, &temporary] {
            fs::create_dir_all(d).map_err(|e| io_failed("Bivio couldn't make its working folder", e))?;
        }
        // A copy, so no permission on the user's own file is ever changed.
        let input = input_dir.join("input.pdf");
        copy_pdf(pdf, &input)?;
        self.run(&input, &work, &temporary, start)?;

        let output = work.join("project");
        let checked = check_output(&output)?;
        if self.cancel.is_requested() {
            return fail("IMPORT_CANCELLED", "The import was stopped; no project was made.");
        }
        fs::create_dir(destination).map_err(|e| match e.kind() {
            io::ErrorKind::AlreadyExists => ImportError { code: "ALREADY_EXISTS", message: "Choose a new project folder: there is already something with that name.".into() },
            _ => io_failed("Bivio couldn't make the project folder", e),
        })?;
        if let Err(e) = publish(&output, &checked, &input, destination) {
            // Made by this import a moment ago, and holding only what it put there.
            let _ = fs::remove_dir_all(destination);
            return Err(io_failed("Bivio couldn't write the project", e));
        }
        let warnings = checked.report.get("warnings").and_then(Value::as_array).map(|w| w.iter().filter_map(|v| v.as_str().map(String::from)).collect()).unwrap_or_default();
        Ok(Imported { project: destination.to_path_buf(), report: checked.report, warnings })
    }

    fn run(&self, input: &Path, work: &Path, temporary: &Path, start: Instant) -> Result<(), ImportError> {
        let log_path = work.with_file_name("pdf2tex.log");
        let log = File::create(&log_path).map_err(|e| io_failed("Bivio couldn't make its working folder", e))?;
        let text = |p: &Path| p.to_string_lossy().into_owned();
        let args: Vec<String> = vec!["reconstruct".into(), text(input), "-o".into(), text(&work.join("project")), "--engine".into(), "xelatex".into()];
        let mut env = procctl::clean_environment(&[("TMPDIR", temporary), ("TMP", temporary), ("TEMP", temporary)].map(|(k, v)| (k.to_string(), text(v))));
        env.retain(|(k, _)| !k.eq_ignore_ascii_case("BIVIO_PDF_OCR_FILE"));
        let jail = (self.sandbox && procctl::JAIL_SUPPORTED).then(|| procctl::Jail {
            name: format!("{CONTAINER_PREFIX}pdf-import"),
            readable: vec![input.to_path_buf()],
            writable: vec![work.to_path_buf()],
            shared_readable: self.tool.parent().map(Path::to_path_buf).into_iter().collect(),
            ..Default::default()
        });
        let spawned = procctl::spawn(&procctl::Spec {
            program: &self.tool,
            args: &args,
            cwd: work,
            env: &env,
            log: &log,
            jail: jail.as_ref(),
            cpu_seconds: self.timeout.as_secs().max(1) * 2,
            memory_bytes: MEMORY_LIMIT,
        });
        let mut child = match spawned {
            Ok(c) => c,
            Err(e) if cfg!(windows) && e.raw_os_error() == Some(BLOCKED_BY_POLICY) => {
                return fail("IMPORT_BLOCKED", "Windows' Smart App Control blocked Bivio's PDF importer, because this build of Bivio isn't signed. Everything else in Bivio works without it.");
            }
            Err(e) => return Err(io_failed("The PDF importer couldn't be started", e)),
        };
        let guard = child.guard.clone();
        self.cancel.watch(Some(guard.clone()));
        let code = loop {
            match child.try_wait() {
                Ok(Some(code)) => break Some(code),
                Ok(None) if self.cancel.is_requested() || start.elapsed() > self.timeout => {
                    guard.kill();
                    let _ = child.wait();
                    break None;
                }
                Ok(None) => std::thread::sleep(CHECK_INTERVAL),
                Err(e) => {
                    guard.kill();
                    self.cancel.watch(None);
                    return Err(io_failed("The PDF importer was lost", e));
                }
            }
        };
        self.cancel.watch(None);
        drop(log);
        if self.cancel.is_requested() {
            return fail("IMPORT_CANCELLED", "The import was stopped; no project was made.");
        }
        match code {
            Some(0) => Ok(()),
            None => fail("IMPORT_TIMEOUT", format!("Rebuilding this PDF took more than {} seconds, so it was stopped; no project was made. Try a PDF with fewer pages.", self.timeout.as_secs())),
            Some(code) => Err(explain(&tail(&log_path), code)),
        }
    }
}

fn copy_pdf(from: &Path, to: &Path) -> Result<(), ImportError> {
    const WHY: &str = "Choose a PDF of at most 128 MB and 2000 pages, without a password.";
    let source = File::open(from).map_err(|e| ImportError { code: "INVALID_PDF", message: format!("The PDF can't be read: {e}") })?;
    if !source.metadata().map(|m| m.is_file()).unwrap_or(false) {
        return fail("INVALID_PDF", WHY);
    }
    let mut start = [0u8; 1024];
    let mut source = source;
    let mut got = 0;
    while got < start.len() {
        match source.read(&mut start[got..]) {
            Ok(0) => break,
            Ok(n) => got += n,
            Err(e) => return fail("INVALID_PDF", format!("The PDF can't be read: {e}")),
        }
    }
    if !start[..got].windows(5).any(|w| w == b"%PDF-") {
        return fail("INVALID_PDF", format!("That file isn't a PDF. {WHY}"));
    }
    source.seek(SeekFrom::Start(0)).map_err(|e| io_failed("The PDF can't be read", e))?;
    let mut out = File::create(to).map_err(|e| io_failed("Bivio couldn't copy the PDF", e))?;
    let copied = io::copy(&mut source.take(MAX_INPUT_BYTES + 1), &mut out).map_err(|e| io_failed("Bivio couldn't copy the PDF", e))?;
    if copied > MAX_INPUT_BYTES {
        return fail("INVALID_PDF", format!("That PDF is too large. {WHY}"));
    }
    Ok(())
}

fn tail(log: &Path) -> String {
    let read = || -> io::Result<Vec<u8>> {
        let mut f = File::open(log)?;
        let length = f.metadata()?.len();
        f.seek(SeekFrom::Start(length.saturating_sub(LOG_TAIL_BYTES)))?;
        let mut bytes = Vec::new();
        f.take(LOG_TAIL_BYTES).read_to_end(&mut bytes)?;
        Ok(bytes)
    };
    String::from_utf8_lossy(&read().unwrap_or_default()).trim().to_string()
}

/// pdf2tex's own message in words for the user.
fn explain(log: &str, code: i64) -> ImportError {
    let invalid = |m: &str| ImportError { code: "INVALID_PDF", message: m.into() };
    if log.contains("password protected") || log.contains("unsupported security handler") {
        return invalid("This PDF is protected with a password. Save a copy without one, then import the copy.");
    }
    if log.contains("not a PDF or damaged") {
        return invalid("This PDF is damaged, or isn't a PDF.");
    }
    if log.contains("page error") {
        return invalid("This PDF has no pages, or more than 2000.");
    }
    let last: String = log.lines().rev().take(6).collect::<Vec<_>>().into_iter().rev().collect::<Vec<_>>().join("\n");
    let said = if last.is_empty() { String::new() } else { format!("\n{last}") };
    ImportError { code: "IMPORT_FAILED", message: format!("The PDF couldn't be rebuilt as LaTeX (the importer ended with code {}); no project was made.{said}", procctl::describe_exit(code)) }
}

#[derive(Debug)]
struct Checked {
    report: Value,
    images: Vec<String>,
}

/// Accepts only what pdf2tex is meant to write: main.tex, import-report.json and images/imageN, as
/// ordinary files in ordinary folders, within the size limits.
fn check_output(output: &Path) -> Result<Checked, ImportError> {
    static IMAGE: Lazy<Regex> = Lazy::new(|| Regex::new(r"^image[0-9]{1,6}\.(png|jpg)$").unwrap());
    let reject = || ImportError { code: "UNSAFE_IMPORT_OUTPUT", message: "The importer produced incomplete, oversized or unexpected files, so no project was made.".into() };
    // symlink_metadata doesn't follow links, and counts Windows' junctions as links.
    let kind = |p: &Path, folder: bool, max: u64| -> Result<u64, ImportError> {
        let m = fs::symlink_metadata(p).map_err(|_| reject())?;
        let right = if folder { m.file_type().is_dir() } else { m.file_type().is_file() && m.len() <= max };
        if right { Ok(m.len()) } else { Err(reject()) }
    };
    let names = |p: &Path| -> Result<Vec<String>, ImportError> {
        fs::read_dir(p).map_err(|_| reject())?.map(|e| e.map_err(|_| reject())?.file_name().into_string().map_err(|_| reject())).collect()
    };
    kind(output, true, 0)?;
    let entries = names(output)?;
    if entries.iter().any(|e| !["main.tex", "import-report.json", "images"].contains(&e.as_str())) {
        return Err(reject());
    }
    kind(&output.join("main.tex"), false, MAX_SOURCE_BYTES)?;
    kind(&output.join("import-report.json"), false, MAX_REPORT_BYTES)?;
    let source = fs::read_to_string(output.join("main.tex")).map_err(|_| reject())?;
    if ["\\documentclass", "\\begin{document}", "\\end{document}"].iter().any(|s| !source.contains(s)) {
        return Err(reject());
    }
    let mut images = Vec::new();
    if entries.iter().any(|e| e == "images") {
        let folder = output.join("images");
        kind(&folder, true, 0)?;
        images = names(&folder)?;
        if images.len() > MAX_IMAGES {
            return Err(reject());
        }
        let mut total = 0;
        for image in &images {
            if !IMAGE.is_match(image) {
                return Err(reject());
            }
            total += kind(&folder.join(image), false, MAX_IMAGE_BYTES)?;
            if total > MAX_IMAGE_BYTES {
                return Err(reject());
            }
        }
    }
    let report: Value = fs::read(output.join("import-report.json")).ok().and_then(|b| serde_json::from_slice(&b).ok()).filter(Value::is_object).ok_or_else(reject)?;
    Ok(Checked { report, images })
}

/// Copies the checked files, which leaves the sandbox's permissions on them behind, keeps the PDF
/// beside them as original.pdf, to compare the rebuilt document with, and sets the project up for
/// the built-in compiler.
fn publish(output: &Path, checked: &Checked, pdf: &Path, destination: &Path) -> io::Result<()> {
    let copy = |name: &str| fs::write(destination.join(name), fs::read(output.join(name))?);
    copy("main.tex")?;
    copy("import-report.json")?;
    io::copy(&mut File::open(pdf)?, &mut File::create(destination.join(ORIGINAL))?)?;
    if !checked.images.is_empty() {
        fs::create_dir(destination.join("images"))?;
        for image in &checked.images {
            copy(&format!("images/{image}"))?;
        }
    }
    let settings = destination.join(".bivio");
    fs::create_dir(&settings)?;
    let manifest: Map<String, Value> = [("main".to_string(), json!("main.tex")), ("engine".to_string(), json!("builtin"))].into_iter().collect();
    fs::write(settings.join("project.json"), serde_json::to_string_pretty(&Value::Object(manifest))?)
}

#[cfg(test)]
mod tests {
    use super::*;

    const SOURCE: &str = "\\documentclass{article}\n\\begin{document}\nx\n\\end{document}\n";

    fn output(dir: &Path) -> PathBuf {
        let out = dir.join("project");
        fs::create_dir_all(out.join("images")).unwrap();
        fs::write(out.join("main.tex"), SOURCE).unwrap();
        fs::write(out.join("import-report.json"), r#"{"pages":1,"warnings":["look"]}"#).unwrap();
        fs::write(out.join("images").join("image1.png"), "png").unwrap();
        out
    }

    #[test]
    fn only_the_files_pdf2tex_is_meant_to_write_are_accepted() {
        let tmp = tempfile::tempdir().unwrap();
        let out = output(tmp.path());
        assert_eq!(check_output(&out).unwrap().images, ["image1.png"]);
        for extra in ["latexmkrc", "project.json", "images/run.exe", "images/image1.PNG.exe", "images/image.png"] {
            fs::write(out.join(extra), "x").unwrap();
            assert_eq!(check_output(&out).unwrap_err().code, "UNSAFE_IMPORT_OUTPUT", "{extra}");
            fs::remove_file(out.join(extra)).unwrap();
        }
        fs::create_dir(out.join(".bivio")).unwrap();
        assert!(check_output(&out).is_err());
        fs::remove_dir(out.join(".bivio")).unwrap();
        fs::create_dir(out.join("images").join("image2.png")).unwrap();
        assert!(check_output(&out).is_err(), "a folder named like an image");
        fs::remove_dir(out.join("images").join("image2.png")).unwrap();
        fs::write(out.join("main.tex"), "\\documentclass{article}").unwrap();
        assert!(check_output(&out).is_err(), "half a document");
        fs::remove_file(out.join("main.tex")).unwrap();
        assert!(check_output(&out).is_err(), "no document");
        assert!(check_output(&tmp.path().join("none")).is_err());
    }

    #[cfg(windows)]
    #[test]
    fn a_junction_in_the_output_is_refused() {
        let tmp = tempfile::tempdir().unwrap();
        let out = output(tmp.path());
        let elsewhere = tmp.path().join("elsewhere");
        fs::create_dir(&elsewhere).unwrap();
        fs::write(elsewhere.join("image1.png"), "secret").unwrap();
        fs::remove_dir_all(out.join("images")).unwrap();
        let made = std::process::Command::new("cmd").args(["/d", "/c", "mklink", "/J"]).arg(out.join("images")).arg(&elsewhere).output().unwrap();
        assert!(made.status.success(), "{made:?}");
        assert!(check_output(&out).is_err());
    }

    #[test]
    fn the_project_gets_the_files_and_settings() {
        let tmp = tempfile::tempdir().unwrap();
        let out = output(tmp.path());
        let project = tmp.path().join("New Project");
        fs::create_dir(&project).unwrap();
        let pdf = tmp.path().join("input.pdf");
        fs::write(&pdf, b"%PDF-1.4 the original").unwrap();
        publish(&out, &check_output(&out).unwrap(), &pdf, &project).unwrap();
        assert_eq!(fs::read_to_string(project.join("main.tex")).unwrap(), SOURCE);
        assert!(project.join("images/image1.png").is_file() && project.join("import-report.json").is_file());
        assert_eq!(fs::read(project.join(ORIGINAL)).unwrap(), b"%PDF-1.4 the original");
        let opened = crate::Project::open(&project, crate::Engine::Pdflatex).unwrap();
        assert_eq!(opened.main.as_ref().map(|m| opened.relative(m)).as_deref(), Some("main.tex"));
        assert_eq!(opened.engine, crate::Engine::Builtin);
    }

    #[test]
    fn a_failed_import_leaves_nothing_behind() {
        let tmp = tempfile::tempdir().unwrap();
        let scratch = tmp.path().join("scratch");
        let importer = Importer { tool: std::env::current_exe().unwrap(), scratch: scratch.clone(), cancel: CancelHandle::default(), sandbox: false, timeout: TIMEOUT };
        let (text, pdf, new) = (tmp.path().join("a.pdf"), tmp.path().join("b.pdf"), tmp.path().join("new"));
        fs::write(&text, "not a pdf").unwrap();
        assert_eq!(importer.import(&text, &new).unwrap_err().code, "INVALID_PDF");
        assert_eq!(importer.import(&tmp.path().join("none.pdf"), &new).unwrap_err().code, "INVALID_PDF");
        fs::write(&pdf, "%PDF-1.5\n").unwrap();
        // The program here is this test, which doesn't know the arguments and fails.
        assert_eq!(importer.import(&pdf, &new).unwrap_err().code, "IMPORT_FAILED");
        assert!(!new.exists());
        assert_eq!(fs::read_dir(&scratch).unwrap().count(), 0, "the working folder is removed");
        fs::create_dir(&new).unwrap();
        assert_eq!(importer.import(&pdf, &new).unwrap_err().code, "ALREADY_EXISTS");
        assert_eq!(importer.import(&pdf, &tmp.path().join("no/where")).unwrap_err().code, "NOT_FOUND");
        assert!(explain("Can't open x: password protected", 3).message.contains("password"));
    }
}
