//! Projects: a folder with a main .tex file. Settings live in .bivio/project.json, the same
//! file and keys ("main", "engine") the macOS app uses, so a project opens the same on both.
//! Every path from the interface is relative to the project and is checked to stay inside it.

use crate::compiler::Engine;
use serde::Serialize;
use serde_json::{Map, Value};
use std::collections::HashMap;
use std::fs;
use std::io;
use std::path::{Component, Path, PathBuf};
use std::time::UNIX_EPOCH;

/// The starter document for File → New Project (the macOS app's App.starter).
pub const STARTER: &str = r"\documentclass[11pt]{article}
\usepackage[margin=1in]{geometry}
\usepackage{amsmath,amssymb,graphicx}
\title{Untitled Document}
\author{}
\date{}
\begin{document}
\maketitle
\section{Introduction}
Write your document here.
\end{document}
";

/// Folders a listing leaves out: project data (current and legacy names) and version control.
pub(crate) const HIDDEN_FOLDERS: &[&str] = &[".bivio", ".folio", ".workbench", ".git", ".svn", ".hg", "node_modules"];
/// A listing stops here so a project pointed at a huge folder (a whole drive) stays responsive.
pub const MAX_LISTED_FILES: usize = 5000;
/// Larger files aren't opened as source text.
pub const MAX_TEXT_BYTES: u64 = 8 * 1024 * 1024;

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct FileEntry {
    /// Relative, with "/" separators on every platform.
    pub path: String,
    pub is_dir: bool,
    pub depth: usize,
}

#[derive(Debug, Clone)]
pub struct Project {
    pub root: PathBuf,
    pub main: Option<PathBuf>,
    pub engine: Engine,
}

fn err(kind: io::ErrorKind, msg: impl Into<String>) -> io::Error {
    io::Error::new(kind, msg.into())
}

impl Project {
    /// Opens a project folder, or the folder of a .tex file (which becomes the main document).
    pub fn open(path: &Path, default_engine: Engine) -> io::Result<Project> {
        let meta = fs::metadata(path)?;
        let (root, chosen) = if meta.is_dir() {
            (path.to_path_buf(), None)
        } else if is_tex(path) {
            (path.parent().ok_or_else(|| err(io::ErrorKind::InvalidInput, "The file has no folder."))?.to_path_buf(), Some(path.to_path_buf()))
        } else {
            return Err(err(io::ErrorKind::InvalidInput, "Choose a project folder or a .tex file."));
        };
        let root = dunce_canonical(&root)?;
        let manifest = read_manifest(&root);
        let saved_main = manifest
            .get("main")
            .and_then(Value::as_str)
            .map(|m| root.join(m))
            .filter(|p| is_tex(p) && p.is_file() && inside(&root, p));
        let engine = manifest
            .get("engine")
            .and_then(Value::as_str)
            .and_then(Engine::from_id)
            .unwrap_or(if manifest.is_empty() { default_engine } else { Engine::Builtin });
        let main = chosen.map(|c| dunce_canonical(&c).unwrap_or(c)).or(saved_main).or_else(|| guess_main(&root));
        let project = Project { root, main, engine };
        if manifest.is_empty() && project.main.is_some() {
            let _ = project.save_manifest();
        }
        Ok(project)
    }

    /// Makes a new project folder holding main.tex. Refuses a folder that already has files.
    pub fn create(path: &Path, default_engine: Engine) -> io::Result<Project> {
        if path.exists() && fs::read_dir(path)?.next().is_some() {
            return Err(err(io::ErrorKind::AlreadyExists, "That folder isn't empty. Choose a new or empty folder."));
        }
        fs::create_dir_all(path)?;
        fs::write(path.join("main.tex"), STARTER)?;
        let mut p = Project::open(path, default_engine)?;
        p.main = Some(p.root.join("main.tex"));
        p.save_manifest()?;
        Ok(p)
    }

    pub fn manifest_path(&self) -> PathBuf {
        self.root.join(".bivio").join("project.json")
    }

    /// Writes main and engine, keeping any other keys the macOS app (or a newer version) stored.
    pub fn save_manifest(&self) -> io::Result<()> {
        let mut manifest = read_manifest(&self.root);
        if let Some(main) = &self.main {
            manifest.insert("main".into(), Value::String(self.relative(main)));
        }
        manifest.insert("engine".into(), Value::String(self.engine.id().into()));
        fs::create_dir_all(self.root.join(".bivio"))?;
        write_atomic(&self.manifest_path(), serde_json::to_string_pretty(&Value::Object(manifest))?.as_bytes())
    }

    /// "/"-separated path relative to the root.
    pub fn relative(&self, path: &Path) -> String {
        path.strip_prefix(&self.root)
            .unwrap_or(path)
            .components()
            .filter_map(|c| match c {
                Component::Normal(s) => Some(s.to_string_lossy().into_owned()),
                _ => None,
            })
            .collect::<Vec<_>>()
            .join("/")
    }

    /// An interface path made absolute, refused if it is absolute, climbs out with "..", names
    /// project data, or reaches outside the project through a link.
    pub fn resolve(&self, rel: &str) -> io::Result<PathBuf> {
        let rel_path = Path::new(rel);
        let mut out = self.root.clone();
        for c in rel_path.components() {
            match c {
                Component::Normal(s) => {
                    // On Windows "part:one.tex" would be a hidden stream of a file called "part":
                    // the text would seem to vanish.
                    if cfg!(windows) && s.to_string_lossy().contains(':') {
                        return Err(err(io::ErrorKind::InvalidInput, "A name can't contain a colon (:)."));
                    }
                    if HIDDEN_FOLDERS[..3].iter().any(|h| s.eq_ignore_ascii_case(h)) {
                        return Err(err(io::ErrorKind::PermissionDenied, "Project data files can't be opened here."));
                    }
                    out.push(s)
                }
                Component::CurDir => {}
                _ => return Err(err(io::ErrorKind::PermissionDenied, format!("\"{rel}\" isn't a path inside the project."))),
            }
        }
        // The deepest part that exists must resolve (through any links) to inside the project.
        let mut probe = out.clone();
        while !probe.exists() {
            if !probe.pop() {
                break;
            }
        }
        if probe.exists() && !inside(&self.root, &dunce_canonical(&probe)?) {
            return Err(err(io::ErrorKind::PermissionDenied, format!("\"{rel}\" leads outside the project.")));
        }
        Ok(out)
    }

    pub fn list(&self) -> Vec<FileEntry> {
        let mut out = Vec::new();
        walk(&self.root, &self.root, 0, &mut out);
        out
    }

    /// Every listed file's size and modification time, to notice changes made by other programs.
    /// Leaves out the temporary files programs make beside a file while they have it open. Fails
    /// when the project folder can't be read: that isn't every file being deleted.
    pub fn file_stamps(&self) -> io::Result<HashMap<String, FileStamp>> {
        fs::read_dir(&self.root)?;
        let temporary = |path: &str| path.rsplit('/').next().map(|n| n.starts_with('.') || n.starts_with("~$")).unwrap_or(false);
        Ok(self.list().into_iter().filter(|f| !f.is_dir && !temporary(&f.path)).filter_map(|f| file_stamp(&self.root.join(&f.path)).map(|s| (f.path, s))).collect())
    }

    /// A file's text with "\n" line endings, whatever the file uses: the editor works in those, and
    /// [`Project::write_text`] puts the file's own back.
    pub fn read_text(&self, rel: &str) -> io::Result<String> {
        let path = self.resolve(rel)?;
        if fs::metadata(&path)?.len() > MAX_TEXT_BYTES {
            return Err(err(io::ErrorKind::InvalidData, "This file is too large to edit as text."));
        }
        let bytes = fs::read(&path)?;
        String::from_utf8(bytes).map(|t| unix_lines(&t)).map_err(|_| err(io::ErrorKind::InvalidData, "This file isn't UTF-8 text."))
    }

    /// Saves text, keeping the line endings the file already uses. With `base` (the text as it was
    /// last read or saved), refuses with a message starting DISK_CONFLICT when another program has
    /// changed the file since. The version it replaces is kept in .bivio/backups, as on macOS.
    pub fn write_text(&self, rel: &str, text: &str, base: Option<&str>) -> io::Result<u64> {
        let path = self.resolve(rel)?;
        let disk = match fs::read(&path) {
            Ok(bytes) => Some(bytes),
            Err(e) if e.kind() == io::ErrorKind::NotFound => None,
            Err(e) => return Err(e),
        };
        let Some(disk) = disk else {
            write_atomic(&path, text.as_bytes())?;
            return Ok(stamp(&path).unwrap_or(0));
        };
        let old = String::from_utf8(disk.clone()).ok();
        let old_lines = old.as_deref().map(unix_lines);
        let new_lines = unix_lines(text);
        if let Some(base) = base {
            let theirs = old_lines.as_deref();
            if theirs != Some(unix_lines(base).as_str()) && theirs != Some(new_lines.as_str()) {
                return Err(err(io::ErrorKind::Other, "DISK_CONFLICT: Another program changed this file since it was opened; saving would overwrite that change."));
            }
        }
        let bytes = match old.as_deref().and_then(line_ending) {
            Some("\r\n") => new_lines.replace('\n', "\r\n"),
            Some(_) => new_lines,
            None => text.to_string(),
        };
        if bytes.as_bytes() != disk.as_slice() {
            // Best effort: a backup that can't be written must not stop the save itself.
            let backup = self.root.join(".bivio").join("backups").join(path.strip_prefix(&self.root).unwrap_or(&path));
            if let Some(dir) = backup.parent() {
                let _ = fs::create_dir_all(dir).and_then(|_| fs::write(&backup, &disk));
            }
            write_atomic(&path, bytes.as_bytes())?;
        }
        Ok(stamp(&path).unwrap_or(0))
    }

    pub fn create_entry(&self, rel: &str, folder: bool) -> io::Result<()> {
        let path = self.resolve(rel)?;
        if path.exists() {
            return Err(err(io::ErrorKind::AlreadyExists, "Something with that name is already there."));
        }
        if folder {
            fs::create_dir_all(path)
        } else {
            if let Some(parent) = path.parent() {
                fs::create_dir_all(parent)?;
            }
            fs::write(path, "")
        }
    }

    /// Renames or moves a file or folder inside the project. The main document follows it.
    pub fn rename_entry(&mut self, from: &str, to: &str) -> io::Result<()> {
        let a = self.resolve(from)?;
        let b = self.resolve(to)?;
        if !a.exists() {
            return Err(err(io::ErrorKind::NotFound, "That file is no longer there."));
        }
        if a == self.root || b == self.root {
            return Err(err(io::ErrorKind::InvalidInput, "The project folder itself can't be renamed here."));
        }
        // A change of letter case only is a rename of the same file on Windows and macOS.
        let same = a.to_string_lossy().to_lowercase() == b.to_string_lossy().to_lowercase();
        if b.exists() && !same {
            return Err(err(io::ErrorKind::AlreadyExists, "Something with that name is already there."));
        }
        if b.starts_with(&a) && !same {
            return Err(err(io::ErrorKind::InvalidInput, "A folder can't go inside itself."));
        }
        if let Some(parent) = b.parent() {
            fs::create_dir_all(parent)?;
        }
        fs::rename(&a, &b)?;
        if let Some(main) = self.main.clone() {
            if let Ok(rest) = main.strip_prefix(&a) {
                self.main = Some(if rest.as_os_str().is_empty() { b.clone() } else { b.join(rest) });
                self.save_manifest()?;
            }
        }
        Ok(())
    }

    /// Copies a file beside itself as "name copy.ext" ("name copy 2.ext", …). Returns the copy.
    pub fn duplicate(&self, rel: &str) -> io::Result<String> {
        let a = self.resolve(rel)?;
        if !a.is_file() {
            return Err(err(io::ErrorKind::InvalidInput, "Only files can be duplicated."));
        }
        let stem = a.file_stem().map(|s| s.to_string_lossy().into_owned()).unwrap_or_default();
        let ext = a.extension().map(|e| format!(".{}", e.to_string_lossy())).unwrap_or_default();
        let parent = a.parent().unwrap_or(&self.root);
        let mut n = 1;
        let copy = loop {
            let name = if n == 1 { format!("{stem} copy{ext}") } else { format!("{stem} copy {n}{ext}") };
            let c = parent.join(name);
            if !c.exists() {
                break c;
            }
            n += 1;
        };
        fs::copy(&a, &copy)?;
        Ok(self.relative(&copy))
    }

    /// After a file or folder was removed: forget the main document if it was in it.
    pub fn forget(&mut self, removed: &Path) {
        if self.main.as_ref().map(|m| m.starts_with(removed)).unwrap_or(false) {
            self.main = None;
        }
    }

    pub fn set_main(&mut self, rel: &str) -> io::Result<()> {
        let path = self.resolve(rel)?;
        if !is_tex(&path) || !path.is_file() {
            return Err(err(io::ErrorKind::InvalidInput, "The main document must be a .tex file."));
        }
        self.main = Some(path);
        self.save_manifest()
    }
}

/// Text with every line ending as "\n" (as the editor reads it).
fn unix_lines(text: &str) -> String {
    if text.contains('\r') { text.replace("\r\n", "\n").replace('\r', "\n") } else { text.to_string() }
}

/// The line ending most of a text's lines use, None for a text of one line.
fn line_ending(text: &str) -> Option<&'static str> {
    let all = text.matches('\n').count();
    let windows = text.matches("\r\n").count();
    match all {
        0 => None,
        _ if windows * 2 > all => Some("\r\n"),
        _ => Some("\n"),
    }
}

/// Modification time in milliseconds, used to notice edits made by another program.
pub fn stamp(path: &Path) -> Option<u64> {
    fs::metadata(path).ok()?.modified().ok()?.duration_since(UNIX_EPOCH).ok().map(|d| d.as_millis() as u64)
}

/// A file's size and modification time in milliseconds.
pub type FileStamp = (u64, u64);

pub fn file_stamp(path: &Path) -> Option<FileStamp> {
    Some((fs::metadata(path).ok()?.len(), stamp(path)?))
}

/// Files added, changed or removed between two looks at a project, sorted.
pub fn changed_files(before: &HashMap<String, FileStamp>, now: &HashMap<String, FileStamp>) -> Vec<String> {
    let mut changed: Vec<String> = now.iter().filter(|(path, s)| before.get(*path) != Some(*s)).map(|(path, _)| path.clone()).collect();
    changed.extend(before.keys().filter(|path| !now.contains_key(*path)).cloned());
    changed.sort();
    changed
}

pub fn is_tex(p: &Path) -> bool {
    p.extension().map(|e| e.eq_ignore_ascii_case("tex")).unwrap_or(false)
}

fn inside(root: &Path, p: &Path) -> bool {
    p.starts_with(root)
}

/// Canonical path without Windows' \\?\ prefix, which TeX programs and users don't understand.
pub fn dunce_canonical(p: &Path) -> io::Result<PathBuf> {
    let c = fs::canonicalize(p)?;
    #[cfg(windows)]
    {
        let s = c.to_string_lossy();
        if let Some(rest) = s.strip_prefix(r"\\?\") {
            if !rest.starts_with("UNC\\") {
                return Ok(PathBuf::from(rest));
            }
        }
    }
    Ok(c)
}

fn read_manifest(root: &Path) -> Map<String, Value> {
    fs::read_to_string(root.join(".bivio").join("project.json"))
        .ok()
        .and_then(|t| serde_json::from_str::<Value>(&t).ok())
        .and_then(|v| v.as_object().cloned())
        .unwrap_or_default()
}

/// main.tex, else the only .tex with \documentclass at the top level, else any such file.
fn guess_main(root: &Path) -> Option<PathBuf> {
    let main = root.join("main.tex");
    if main.is_file() {
        return Some(main);
    }
    let mut candidates: Vec<PathBuf> = fs::read_dir(root)
        .ok()?
        .filter_map(|e| e.ok().map(|e| e.path()))
        .filter(|p| is_tex(p) && p.is_file())
        .collect();
    candidates.sort();
    candidates
        .iter()
        .find(|p| fs::read_to_string(p).map(|t| t.contains("\\documentclass")).unwrap_or(false))
        .or(candidates.first())
        .cloned()
}

fn walk(root: &Path, dir: &Path, depth: usize, out: &mut Vec<FileEntry>) {
    let Ok(entries) = fs::read_dir(dir) else { return };
    let mut items: Vec<(bool, String, PathBuf)> = entries
        .filter_map(|e| e.ok())
        .filter_map(|e| {
            let name = e.file_name().to_string_lossy().into_owned();
            let ft = e.file_type().ok()?;
            if ft.is_symlink() {
                return None; // a link could lead anywhere; the macOS app doesn't follow them either
            }
            if HIDDEN_FOLDERS.iter().any(|h| name.eq_ignore_ascii_case(h)) || name == ".DS_Store" || name == "Thumbs.db" {
                return None;
            }
            Some((ft.is_dir(), name, e.path()))
        })
        .collect();
    items.sort_by(|a, b| b.0.cmp(&a.0).then_with(|| a.1.to_lowercase().cmp(&b.1.to_lowercase())));
    for (is_dir, _, path) in items {
        if out.len() >= MAX_LISTED_FILES {
            return;
        }
        let rel = path
            .strip_prefix(root)
            .unwrap_or(&path)
            .components()
            .map(|c| c.as_os_str().to_string_lossy().into_owned())
            .collect::<Vec<_>>()
            .join("/");
        out.push(FileEntry { path: rel, is_dir, depth });
        if is_dir {
            walk(root, &path, depth + 1, out);
        }
    }
}

/// Write to a temporary file beside the target, then rename over it, so a crash never leaves
/// half a file.
pub fn write_atomic(path: &Path, bytes: &[u8]) -> io::Result<()> {
    let parent = path.parent().unwrap_or(Path::new("."));
    let name = path.file_name().map(|n| n.to_string_lossy().into_owned()).unwrap_or_default();
    let tmp = parent.join(format!(".{name}.bivio-saving"));
    fs::write(&tmp, bytes)?;
    match fs::rename(&tmp, path) {
        Ok(()) => Ok(()),
        Err(e) => {
            // Another program (an antivirus scanner, a sync client) can hold the file open on
            // Windows, which blocks the rename. Fall back to writing it in place.
            let _ = fs::remove_file(&tmp);
            fs::write(path, bytes).map_err(|_| e)
        }
    }
}

/// Moves a file or folder to the Recycle Bin, where the user can restore it.
#[cfg(windows)]
pub fn move_to_trash(path: &Path) -> io::Result<()> {
    use std::os::windows::ffi::OsStrExt;
    use windows_sys::Win32::UI::Shell::{SHFileOperationW, FOF_ALLOWUNDO, FOF_NOCONFIRMATION, FOF_NOERRORUI, FOF_SILENT, FO_DELETE, SHFILEOPSTRUCTW};
    // A list of paths, each ended by a zero, the list by another.
    let mut from: Vec<u16> = path.as_os_str().encode_wide().collect();
    from.extend([0, 0]);
    let mut op: SHFILEOPSTRUCTW = unsafe { std::mem::zeroed() };
    op.wFunc = FO_DELETE;
    op.pFrom = from.as_ptr();
    op.fFlags = (FOF_ALLOWUNDO | FOF_NOCONFIRMATION | FOF_NOERRORUI | FOF_SILENT) as u16;
    let result = unsafe { SHFileOperationW(&mut op) };
    if result != 0 || op.fAnyOperationsAborted != 0 {
        return Err(err(io::ErrorKind::Other, format!("It couldn't be moved to the Recycle Bin (error {result:#x}).")));
    }
    Ok(())
}

/// Moves a file or folder to the user's Trash (the freedesktop.org one; macOS has its own app).
#[cfg(not(windows))]
pub fn move_to_trash(path: &Path) -> io::Result<()> {
    let home = std::env::var_os("HOME").map(std::path::PathBuf::from).ok_or_else(|| err(io::ErrorKind::NotFound, "No home folder."))?;
    let trash = std::env::var_os("XDG_DATA_HOME").map(std::path::PathBuf::from).unwrap_or(home.join(".local/share")).join("Trash");
    fs::create_dir_all(trash.join("files"))?;
    fs::create_dir_all(trash.join("info"))?;
    let name = path.file_name().map(|n| n.to_string_lossy().into_owned()).unwrap_or_default();
    let mut dest = name.clone();
    let mut n = 2;
    while trash.join("files").join(&dest).exists() || trash.join("info").join(format!("{dest}.trashinfo")).exists() {
        dest = format!("{name}.{n}");
        n += 1;
    }
    fs::write(trash.join("info").join(format!("{dest}.trashinfo")), format!("[Trash Info]\nPath={}\n", path.display()))?;
    fs::rename(path, trash.join("files").join(&dest))
}
