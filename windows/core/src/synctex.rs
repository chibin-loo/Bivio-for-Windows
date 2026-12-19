//! SyncTeX: from a line of source to its place in the PDF, and back.
//!
//! The macOS app runs the reference C parser in its sandbox, because a .synctex file is written
//! by a build that a document can shape. This is a parser in safe Rust instead: it only reads
//! numbers out of text, with limits on size, so a crafted file can at worst give wrong positions.
//!
//! Positions are PDF points (1/72 in) measured from the page's top-left corner, the way SyncTeX
//! measures; boxes are (x, y, width, height) with y at the top edge.

use flate2::read::GzDecoder;
use serde::Serialize;
use std::collections::HashMap;
use std::io::{self, Read};
use std::path::Path;

/// A .synctex file larger than this (uncompressed) isn't read.
pub const MAX_BYTES: u64 = 256 * 1024 * 1024;
/// TeX's scaled points per PDF point (65536 × 72.27 / 72).
const SP_PER_BP: f64 = 65781.76;

#[derive(Debug, Clone, Copy, PartialEq, Serialize)]
pub struct Rect {
    pub x: f64,
    pub y: f64,
    pub w: f64,
    pub h: f64,
}

impl Rect {
    fn union(self, o: Rect) -> Rect {
        let x = self.x.min(o.x);
        let y = self.y.min(o.y);
        Rect { x, y, w: (self.x + self.w).max(o.x + o.w) - x, h: (self.y + self.h).max(o.y + o.h) - y }
    }
    fn contains(&self, x: f64, y: f64, slack: f64) -> bool {
        x >= self.x - slack && x <= self.x + self.w + slack && y >= self.y - slack && y <= self.y + self.h + slack
    }
    fn area(&self) -> f64 {
        self.w.max(0.0) * self.h.max(0.0)
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Kind {
    VBox,
    HBox,
    VoidVBox,
    VoidHBox,
    Rule,
    /// Positions without size: glue, kern, math, current point.
    Point,
}

#[derive(Debug, Clone)]
struct Record {
    page: u32,
    kind: Kind,
    tag: u32,
    line: u32,
    rect: Rect,
    /// Baseline, for points.
    v: f64,
    /// The innermost horizontal box around this record, as an index into `records`.
    parent: Option<usize>,
}

#[derive(Debug, Default)]
pub struct SyncTex {
    /// Input tag → path as the engine wrote it.
    pub inputs: HashMap<u32, String>,
    records: Vec<Record>,
}

#[derive(Debug, Clone, Serialize)]
pub struct Hit {
    /// One-based.
    pub page: u32,
    pub boxes: Vec<Rect>,
}

fn int(s: &str) -> Option<f64> {
    s.trim().parse::<i64>().ok().map(|n| n as f64)
}

impl SyncTex {
    /// Reads <name>.synctex.gz or <name>.synctex.
    pub fn load(path: &Path) -> io::Result<SyncTex> {
        let file = std::fs::File::open(path)?;
        let mut text = String::new();
        let inner: Box<dyn Read> = if path.extension().map(|e| e == "gz").unwrap_or(false) { Box::new(GzDecoder::new(file)) } else { Box::new(file) };
        let mut reader = inner.take(MAX_BYTES + 1);
        let mut bytes = Vec::new();
        reader.read_to_end(&mut bytes)?;
        if bytes.len() as u64 > MAX_BYTES {
            return Err(io::Error::new(io::ErrorKind::InvalidData, "The SyncTeX file is too large."));
        }
        text.push_str(&String::from_utf8_lossy(&bytes));
        Ok(SyncTex::parse(&text))
    }

    pub fn parse(text: &str) -> SyncTex {
        let mut out = SyncTex::default();
        let (mut unit, mut magnification, mut x_offset, mut y_offset) = (1.0, 1000.0, 0.0, 0.0);
        let mut in_content = false;
        let mut page = 0u32;
        let mut stack: Vec<usize> = Vec::new();
        for raw in text.lines() {
            let line = raw.trim_end_matches('\r');
            if let Some(rest) = line.strip_prefix("Input:") {
                if let Some((tag, path)) = rest.split_once(':') {
                    if let Ok(t) = tag.parse::<u32>() {
                        out.inputs.insert(t, path.to_string());
                    }
                }
                continue;
            }
            if !in_content {
                if let Some(v) = line.strip_prefix("Unit:").and_then(|v| v.trim().parse::<f64>().ok()) {
                    unit = v;
                } else if let Some(v) = line.strip_prefix("Magnification:").and_then(|v| v.trim().parse::<f64>().ok()) {
                    magnification = v;
                } else if let Some(v) = line.strip_prefix("X Offset:").and_then(int) {
                    x_offset = v;
                } else if let Some(v) = line.strip_prefix("Y Offset:").and_then(int) {
                    y_offset = v;
                } else if line.starts_with("Content:") {
                    in_content = true;
                }
                continue;
            }
            if line.starts_with("Postamble:") {
                break;
            }
            let Some(first) = line.chars().next() else { continue };
            let body = &line[first.len_utf8()..];
            match first {
                '{' => {
                    page = body.trim().parse().unwrap_or(page + 1);
                    stack.clear();
                    continue;
                }
                '}' => {
                    stack.clear();
                    continue;
                }
                ')' | ']' => {
                    stack.pop();
                    continue;
                }
                _ => {}
            }
            let kind = match first {
                '[' => Kind::VBox,
                '(' => Kind::HBox,
                'v' => Kind::VoidVBox,
                'h' => Kind::VoidHBox,
                'r' => Kind::Rule,
                'x' | 'k' | 'g' | '$' => Kind::Point,
                _ => continue,
            };
            // tag,line[,column]:h,v[:W,H,D]
            let mut parts = body.split(':');
            let (Some(link), Some(pos)) = (parts.next(), parts.next()) else { continue };
            let mut l = link.split(',');
            let (Some(tag), Some(lineno)) = (l.next().and_then(|t| t.parse::<u32>().ok()), l.next().and_then(|t| t.parse::<u32>().ok())) else { continue };
            let mut p = pos.split(',');
            let (Some(h), Some(v)) = (p.next().and_then(int), p.next().and_then(int)) else { continue };
            let size: Vec<f64> = parts.next().map(|s| s.split(',').filter_map(int).collect()).unwrap_or_default();
            let scale = unit * magnification / 1000.0 / SP_PER_BP;
            let hb = h * scale + x_offset / SP_PER_BP;
            let vb = v * scale + y_offset / SP_PER_BP;
            let (w, ht, dp) = match kind {
                // A kern's one number is its width.
                Kind::Point => (if first == 'k' { size.first().copied().unwrap_or(0.0) * scale } else { 0.0 }, 0.0, 0.0),
                _ => (
                    size.first().copied().unwrap_or(0.0) * scale,
                    size.get(1).copied().unwrap_or(0.0) * scale,
                    size.get(2).copied().unwrap_or(0.0) * scale,
                ),
            };
            let parent = stack.iter().rev().copied().find(|&i| out.records[i].kind == Kind::HBox);
            let rect = Rect { x: hb.min(hb + w), y: vb - ht, w: w.abs(), h: ht + dp };
            out.records.push(Record { page, kind, tag, line: lineno, rect, v: vb, parent });
            if matches!(kind, Kind::VBox | Kind::HBox) {
                stack.push(out.records.len() - 1);
            }
            if out.records.len() > 20_000_000 {
                break;
            }
        }
        out
    }

    /// Where `line` of the files with these tags appears: the first page it does, and the boxes
    /// of its text there. Lines that make no text (a blank line, a comment) give the nearest
    /// following line that does, then the nearest one before.
    pub fn forward(&self, tags: &[u32], line: u32) -> Option<Hit> {
        let offsets = (0..=40i64).chain((1..=40).map(|d| -d));
        for d in offsets {
            let target = line as i64 + d;
            if target < 1 {
                continue;
            }
            if let Some(hit) = self.forward_exact(tags, target as u32) {
                return Some(hit);
            }
        }
        None
    }

    fn forward_exact(&self, tags: &[u32], line: u32) -> Option<Hit> {
        let matching = || self.records.iter().filter(move |r| r.line == line && tags.contains(&r.tag) && r.page > 0);
        // TeX stamps a typeset line's box with the line where its paragraph ended; the glue,
        // kerns and math inside carry the line each word came from. So: the boxes around this
        // line's own records first, then boxes stamped with it.
        let leaf = |r: &&Record| matches!(r.kind, Kind::Point | Kind::VoidHBox | Kind::Rule);
        let mut boxes: Vec<Rect> = Vec::new();
        let page = if let Some(first) = matching().find(leaf) {
            let mut seen = std::collections::HashSet::new();
            for r in matching().filter(leaf).filter(|r| r.page == first.page) {
                match r.parent {
                    Some(p) if self.records[p].rect.w > 0.0 && self.records[p].rect.h > 0.0 => {
                        if seen.insert(p) {
                            boxes.push(self.records[p].rect);
                        }
                    }
                    _ => boxes.push(Rect { x: r.rect.x, y: r.v - 9.0, w: r.rect.w.max(4.0), h: 11.0 }),
                }
            }
            first.page
        } else {
            let first = matching().find(|r| r.kind == Kind::HBox && r.rect.w > 0.0)?;
            boxes = matching().filter(|r| r.page == first.page && r.kind == Kind::HBox && r.rect.w > 0.0 && r.rect.h > 0.0).map(|r| r.rect).collect();
            first.page
        };
        if boxes.is_empty() {
            return None;
        }
        // One box per text line: boxes on the same baseline merge.
        let mut merged: Vec<Rect> = Vec::new();
        for b in boxes {
            if let Some(m) = merged.iter_mut().find(|m| (m.y + m.h - (b.y + b.h)).abs() < 1.0 && m.x <= b.x + b.w + 30.0 && b.x <= m.x + m.w + 30.0) {
                *m = m.union(b);
            } else {
                merged.push(b);
            }
        }
        Some(Hit { page, boxes: merged })
    }

    /// The source line at a point on a page, as (tag, line). `wanted` says which tags are worth
    /// returning (the project's own files, not packages); others are passed over.
    pub fn inverse(&self, page: u32, x: f64, y: f64, wanted: impl Fn(u32) -> bool) -> Option<(u32, u32)> {
        let wanted = &wanted;
        let on_page: Vec<(usize, &Record)> = self.records.iter().enumerate().filter(|(_, r)| r.page == page).collect();
        // The innermost text box under the point.
        let container = on_page
            .iter()
            .filter(|(_, r)| r.kind == Kind::HBox && r.rect.w > 0.0 && r.rect.contains(x, y, 1.0))
            .min_by(|a, b| a.1.rect.area().partial_cmp(&b.1.rect.area()).unwrap())
            .map(|(i, _)| *i);
        let is_leaf = |r: &Record| matches!(r.kind, Kind::Point | Kind::VoidHBox | Kind::Rule);
        // Inside a line of text: the last word that starts at or before the point (the record
        // just left of it), else the first one after it.
        if let Some(c) = container {
            let inside: Vec<&Record> = on_page.iter().map(|(_, r)| *r).filter(|r| r.parent == Some(c) && is_leaf(r) && wanted(r.tag)).collect();
            let nearest = inside.iter().min_by(|a, b| (a.rect.x - x).abs().partial_cmp(&(b.rect.x - x).abs()).unwrap());
            if let Some(r) = nearest {
                return Some((r.tag, r.line));
            }
            let own = self.records[c].clone();
            if wanted(own.tag) {
                return Some((own.tag, own.line));
            }
        }
        // Not on text: the nearest record, a different line of text counting as further than
        // anything on this one.
        let distance = |r: &Record| {
            let cx = if x < r.rect.x { r.rect.x - x } else if x > r.rect.x + r.rect.w { x - (r.rect.x + r.rect.w) } else { 0.0 };
            let cy = if r.rect.h > 0.0 && y >= r.rect.y && y <= r.rect.y + r.rect.h { 0.0 } else { (y - r.v).abs() };
            cx + cy * 4.0
        };
        on_page
            .iter()
            .map(|(_, r)| *r)
            .filter(|r| r.kind != Kind::VBox && wanted(r.tag))
            .min_by(|a, b| distance(a).partial_cmp(&distance(b)).unwrap())
            .map(|r| (r.tag, r.line))
    }
}

/// SyncTeX for a project: input paths matched to the project's own files ("/"-separated,
/// relative to the project), whichever folder the build ran in.
pub struct ProjectSync {
    tex: SyncTex,
    files: HashMap<u32, String>,
}

/// "/"-separated, without "./" parts, lower-case on Windows (file names there ignore case).
fn normal(p: &str) -> String {
    let mut s = p.replace('\\', "/");
    while s.contains("/./") {
        s = s.replace("/./", "/");
    }
    let s = s.strip_prefix("./").unwrap_or(&s).to_string();
    if cfg!(windows) {
        s.to_lowercase()
    } else {
        s
    }
}

impl ProjectSync {
    /// `build_root`: the folder the build read the project from (the sandbox's copy, or the
    /// project). `main_dir_rel`: the main document's folder, relative to the project ("" for the
    /// top), for inputs the engine names relative to it.
    pub fn new(tex: SyncTex, build_root: &Path, main_dir_rel: &str, project_files: &[String]) -> ProjectSync {
        let root = normal(&build_root.to_string_lossy());
        let root = root.trim_end_matches('/').to_string() + "/";
        let by_normal: HashMap<String, &String> = project_files.iter().map(|f| (normal(f), f)).collect();
        let mut files = HashMap::new();
        for (tag, path) in &tex.inputs {
            let n = normal(path);
            let rel = if let Some(r) = n.strip_prefix(&root) {
                r.to_string()
            } else if !(n.starts_with('/') || n.chars().nth(1) == Some(':')) {
                normal(&if main_dir_rel.is_empty() { n.clone() } else { format!("{main_dir_rel}/{n}") })
            } else {
                continue;
            };
            if let Some(original) = by_normal.get(&rel) {
                files.insert(*tag, (*original).clone());
            }
        }
        ProjectSync { tex, files }
    }

    pub fn forward(&self, file: &str, line: u32) -> Option<Hit> {
        let want = normal(file);
        let tags: Vec<u32> = self.files.iter().filter(|(_, f)| normal(f) == want).map(|(t, _)| *t).collect();
        if tags.is_empty() {
            return None;
        }
        self.tex.forward(&tags, line)
    }

    pub fn inverse(&self, page: u32, x: f64, y: f64) -> Option<(String, u32)> {
        let (tag, line) = self.tex.inverse(page, x, y, |t| self.files.contains_key(&t))?;
        Some((self.files.get(&tag)?.clone(), line))
    }
}
