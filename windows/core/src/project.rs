//! Projects: a folder with a main .tex file. Settings live in .bivio/project.json, the same
//! file and keys ("main", "engine") the macOS app uses, so a project opens the same on both.
//! Every path from the interface is relative to the project and is checked to stay inside it.

use crate::compiler::Engine;
use serde::Serialize;
use serde_json::{Map, Value};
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

    pub fn read_text(&self, rel: &str) -> io::Result<String> {
        let path = self.resolve(rel)?;
        if fs::metadata(&path)?.len() > MAX_TEXT_BYTES {
            return Err(err(io::ErrorKind::InvalidData, "This file is too large to edit as text."));
        }
        let bytes = fs::read(&path)?;
        String::from_utf8(bytes).map_err(|_| err(io::ErrorKind::InvalidData, "This file isn't UTF-8 text."))
    }

    pub fn write_text(&self, rel: &str, text: &str) -> io::Result<u64> {
        let path = self.resolve(rel)?;
        write_atomic(&path, text.as_bytes())?;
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

    pub fn set_main(&mut self, rel: &str) -> io::Result<()> {
        let path = self.resolve(rel)?;
        if !is_tex(&path) || !path.is_file() {
            return Err(err(io::ErrorKind::InvalidInput, "The main document must be a .tex file."));
        }
        self.main = Some(path);
        self.save_manifest()
    }
}

/// Modification time in milliseconds, used to notice edits made by another program.
pub fn stamp(path: &Path) -> Option<u64> {
    fs::metadata(path).ok()?.modified().ok()?.duration_since(UNIX_EPOCH).ok().map(|d| d.as_millis() as u64)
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
