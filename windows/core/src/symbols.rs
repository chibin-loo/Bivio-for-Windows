//! Port of Sources/SymbolLibrary.swift: the local LaTeX symbol catalog and the handwriting
//! recognizer (Detexify's preprocessing and greedy dynamic-time-warping matching). Catalog and
//! previews are MIT licensed; the handwriting examples (templates.bin) are ODbL. See
//! Vendor/Symbols/UPSTREAM.md. Nothing is uploaded: recognition runs here.

use serde::{Deserialize, Serialize};
use std::io;

#[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize)]
pub struct InkPoint {
    pub x: f64,
    pub y: f64,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct LibrarySymbol {
    pub id: String,
    pub command: String,
    pub package: String,
    pub fontenc: String,
    pub math: bool,
    pub text: bool,
    pub preview: Option<Vec<i64>>,
    pub samples: u32,
}

impl LibrarySymbol {
    /// The preamble lines the symbol needs.
    pub fn imports(&self) -> Vec<String> {
        let mut lines = Vec::new();
        if self.fontenc != "OT1" {
            lines.push(format!("\\usepackage[{}]{{fontenc}}", self.fontenc));
        }
        if self.package != "latex2e" {
            lines.push(format!("\\usepackage{{{}}}", self.package));
        }
        lines
    }
    pub fn package_label(&self) -> &str {
        if self.package == "latex2e" { "Built-in" } else { &self.package }
    }
    pub fn mode_label(&self) -> &str {
        match (self.math, self.text) {
            (true, true) => "Math or text",
            (true, false) => "Math",
            _ => "Text",
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Serialize)]
pub struct SymbolMatch {
    pub index: usize,
    pub score: f64,
}

struct Template {
    symbol: usize,
    points: Vec<InkPoint>,
}

pub struct SymbolLibrary {
    pub symbols: Vec<LibrarySymbol>,
    templates: Vec<Template>,
}

fn bad(msg: &str) -> io::Error {
    io::Error::new(io::ErrorKind::InvalidData, msg.to_string())
}

impl SymbolLibrary {
    /// The catalog (catalog.json) and handwriting database (templates.bin, "LWSYM001").
    pub fn load(catalog_json: &str, templates_bin: &[u8]) -> io::Result<SymbolLibrary> {
        #[derive(Deserialize)]
        struct Catalog {
            version: u32,
            symbols: Vec<LibrarySymbol>,
        }
        let catalog: Catalog = serde_json::from_str(catalog_json).map_err(|e| bad(&format!("Unreadable symbol catalog: {e}")))?;
        if catalog.version != 1 {
            return Err(bad("Unknown symbol catalog version"));
        }
        let symbols = catalog.symbols;
        let data = templates_bin;
        if data.len() < 12 || &data[..8] != b"LWSYM001" {
            return Err(bad("Invalid handwriting database"));
        }
        let mut offset = 8usize;
        let mut uint = |bytes: usize| -> io::Result<usize> {
            if offset + bytes > data.len() {
                return Err(bad("Truncated handwriting database"));
            }
            let mut v = 0usize;
            for j in 0..bytes {
                v |= (data[offset + j] as usize) << (8 * j);
            }
            offset += bytes;
            Ok(v)
        };
        let count = uint(4)?;
        if count >= 100_000 {
            return Err(bad("Handwriting database exceeds supported size"));
        }
        let mut templates = Vec::with_capacity(count);
        for _ in 0..count {
            let symbol = uint(2)?;
            let length = uint(2)?;
            if symbol >= symbols.len() || length == 0 || length > 1024 {
                return Err(bad("Invalid handwriting sample"));
            }
            let mut points = Vec::with_capacity(length);
            for _ in 0..length {
                let x = uint(2)?;
                let y = uint(2)?;
                points.push(InkPoint { x: x as f64 / 65535.0, y: y as f64 / 65535.0 });
            }
            templates.push(Template { symbol, points });
        }
        if offset != data.len() {
            return Err(bad("Unexpected handwriting database contents"));
        }
        Ok(SymbolLibrary { symbols, templates })
    }

    pub fn template_count(&self) -> usize {
        self.templates.len()
    }

    /// Symbols whose command, package, encoding or mode contain every word of the query.
    pub fn search(&self, query: &str, limit: usize) -> Vec<SymbolMatch> {
        let words: Vec<String> = query.to_lowercase().split_whitespace().map(String::from).collect();
        self.symbols
            .iter()
            .enumerate()
            .filter(|(_, s)| {
                let text = format!("{} {} {} {}", s.command, s.package_label(), s.fontenc, s.mode_label()).to_lowercase();
                words.iter().all(|w| text.contains(w.as_str()))
            })
            .take(limit)
            .map(|(index, _)| SymbolMatch { index, score: 0.0 })
            .collect()
    }

    pub fn recognize(&self, strokes: &[Vec<InkPoint>], limit: usize) -> Vec<SymbolMatch> {
        let points: Vec<InkPoint> = preprocess(strokes).into_iter().flatten().collect();
        self.recognize_processed(&points, limit)
    }

    /// Ranks symbols by the mean of their two closest handwriting examples.
    pub fn recognize_processed(&self, points: &[InkPoint], limit: usize) -> Vec<SymbolMatch> {
        if points.is_empty() || points.len() > 1024 {
            return vec![];
        }
        let n = self.symbols.len();
        let mut first = vec![f64::INFINITY; n];
        let mut second = vec![f64::INFINITY; n];
        for t in &self.templates {
            let score = greedy_distance(points, &t.points);
            let i = t.symbol;
            if score < first[i] {
                second[i] = first[i];
                first[i] = score;
            } else if score < second[i] {
                second[i] = score;
            }
        }
        let mut matches: Vec<SymbolMatch> = (0..n)
            .filter(|&i| first[i].is_finite())
            .map(|i| SymbolMatch { index: i, score: if second[i].is_finite() { (first[i] + second[i]) / 2.0 } else { first[i] } })
            .collect();
        matches.sort_by(|a, b| {
            if (a.score - b.score).abs() > 1e-10 {
                return a.score.partial_cmp(&b.score).unwrap();
            }
            let (x, y) = (&self.symbols[a.index], &self.symbols[b.index]);
            let (bx, by) = (x.package == "latex2e", y.package == "latex2e");
            if bx != by {
                return by.cmp(&bx);
            }
            x.command.cmp(&y.command)
        });
        matches.truncate(limit);
        matches
    }
}

/// Detexify's preprocessing: smooth each stroke, fit it into a unit square with its aspect
/// ratio intact, resample ten points and keep only the sharp turns.
pub fn preprocess(strokes: &[Vec<InkPoint>]) -> Vec<Vec<InkPoint>> {
    strokes
        .iter()
        .take(32)
        .filter_map(|input| {
            let mut unique: Vec<InkPoint> = Vec::new();
            for p in input.iter().filter(|p| p.x.is_finite() && p.y.is_finite()) {
                if unique.last().map(|l| (l.x - p.x).hypot(l.y - p.y) > 1e-8).unwrap_or(true) {
                    unique.push(*p);
                }
            }
            if unique.is_empty() {
                return None;
            }
            let mut smooth = unique.clone();
            if unique.len() >= 3 {
                for i in 1..unique.len() - 1 {
                    smooth[i] = InkPoint { x: (unique[i - 1].x + unique[i].x + unique[i + 1].x) / 3.0, y: (unique[i - 1].y + unique[i].y + unique[i + 1].y) / 3.0 };
                }
            }
            let min_x = smooth.iter().map(|p| p.x).fold(f64::INFINITY, f64::min);
            let max_x = smooth.iter().map(|p| p.x).fold(f64::NEG_INFINITY, f64::max);
            let min_y = smooth.iter().map(|p| p.y).fold(f64::INFINITY, f64::min);
            let max_y = smooth.iter().map(|p| p.y).fold(f64::NEG_INFINITY, f64::max);
            let size = (max_x - min_x).max(max_y - min_y);
            if size <= 1e-9 {
                return Some(vec![InkPoint { x: 0.5, y: 0.5 }]);
            }
            let fit: Vec<InkPoint> = smooth
                .iter()
                .map(|p| InkPoint { x: (p.x - min_x) / size + (1.0 - (max_x - min_x) / size) / 2.0, y: (p.y - min_y) / size + (1.0 - (max_y - min_y) / size) / 2.0 })
                .collect();
            let resampled = resample(&fit, 10);
            if resampled.len() < 3 {
                return Some(resampled);
            }
            let mut dominant = vec![resampled[0]];
            let mut i = 0;
            while i + 2 < resampled.len() {
                let a = *dominant.last().unwrap();
                let (b, c) = (resampled[i + 1], resampled[i + 2]);
                let (vx, vy, wx, wy) = (b.x - a.x, b.y - a.y, c.x - b.x, c.y - b.y);
                let norms = vx.hypot(vy) * wx.hypot(wy);
                let angle = if norms > 1e-12 { ((vx * wx + vy * wy) / norms).clamp(-1.0, 1.0).acos() } else { 0.0 };
                if angle >= std::f64::consts::PI / 12.0 {
                    dominant.push(b);
                }
                i += 1;
            }
            dominant.push(*resampled.last().unwrap());
            Some(dominant)
        })
        .collect()
}

pub fn resample(points: &[InkPoint], count: usize) -> Vec<InkPoint> {
    if points.len() <= 1 {
        return points.to_vec();
    }
    let mut lengths = vec![0.0; points.len()];
    for i in 1..points.len() {
        lengths[i] = lengths[i - 1] + (points[i].x - points[i - 1].x).hypot(points[i].y - points[i - 1].y);
    }
    let total = *lengths.last().unwrap();
    if total <= 1e-10 {
        return vec![points[0]];
    }
    let mut result = Vec::with_capacity(count);
    let mut segment = 1;
    for n in 0..count {
        let target = total * n as f64 / (count - 1) as f64;
        while segment < points.len() - 1 && lengths[segment] < target {
            segment += 1;
        }
        let (before, after) = (points[segment - 1], points[segment]);
        let span = lengths[segment] - lengths[segment - 1];
        let t = if span > 1e-12 { (target - lengths[segment - 1]) / span } else { 0.0 };
        result.push(InkPoint { x: before.x + t * (after.x - before.x), y: before.y + t * (after.y - before.y) });
    }
    result
}

/// Greedy dynamic-time-warping distance, as in Detexify's original local backend.
pub fn greedy_distance(a: &[InkPoint], b: &[InkPoint]) -> f64 {
    if a.is_empty() || b.is_empty() {
        return f64::INFINITY;
    }
    let d = |i: usize, j: usize| (a[i].x - b[j].x).abs() + (a[i].y - b[j].y).abs();
    let (mut i, mut j) = (0usize, 0usize);
    let mut total = d(0, 0);
    let mut count = 1usize;
    loop {
        if i == a.len() - 1 {
            for k in j..b.len() {
                total += d(i, k);
                count += 1;
            }
            break;
        }
        if j == b.len() - 1 {
            for k in i..a.len() {
                total += d(k, j);
                count += 1;
            }
            break;
        }
        let (left, middle, right) = (d(i + 1, j), d(i + 1, j + 1), d(i, j + 1));
        if left <= middle && left <= right {
            i += 1;
            total += left;
        } else if middle <= right {
            i += 1;
            j += 1;
            total += middle;
        } else {
            j += 1;
            total += right;
        }
        count += 1;
    }
    total / count as f64
}
