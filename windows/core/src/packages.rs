//! Port of Sources/PackageCatalog.swift: the bundled catalog of TeX Live packages (built from
//! texlive.tlpdb, Vendor/TeXCatalog), searched offline.

use serde::{Deserialize, Serialize};
use std::collections::HashMap;

#[derive(Debug, Clone, Deserialize, Serialize)]
pub struct CatalogPackage {
    /// TeX Live name.
    pub n: String,
    /// One-line summary.
    pub c: String,
    /// Longer description.
    pub d: String,
    /// CTAN topics.
    pub t: Vec<String>,
    /// .sty/.cls files it installs.
    pub f: Vec<String>,
    /// TeX Live packages it depends on.
    pub dep: Vec<String>,
    pub l: Option<String>,
    pub v: Option<String>,
    /// SHA-512 of its archive in TeX Live (<n>.tar.xz), as TeX Live published it.
    pub h: Option<String>,
    /// Size of that archive in bytes.
    pub z: Option<u64>,
}

impl CatalogPackage {
    fn stems(&self, ext: &str) -> Vec<String> {
        self.f.iter().filter_map(|f| f.strip_suffix(ext).map(String::from)).collect()
    }
    pub fn styles(&self) -> Vec<String> {
        self.stems(".sty")
    }
    pub fn classes(&self) -> Vec<String> {
        self.stems(".cls")
    }
    /// The file a search result stands for ("longtable.sty" for longtable in tools), or the
    /// package's main one: its own name if it has that, else the first it holds.
    pub fn main_file(&self, matched: Option<&str>) -> Option<String> {
        let has = |f: &String| self.f.contains(f);
        let name = matched.unwrap_or(&self.n);
        [format!("{name}.sty"), format!("{name}.cls")].into_iter().find(has).or_else(|| self.f.iter().find(|f| f.ends_with(".sty")).or(self.f.first()).cloned())
    }
    pub fn visible_topics(&self) -> Vec<String> {
        self.t.iter().filter(|t| !t.starts_with("tagged-pdf")).cloned().collect()
    }
    /// The lines a document needs to use it.
    pub fn imports(&self) -> Vec<String> {
        self.styles().iter().map(|s| format!("\\usepackage{{{s}}}")).chain(self.classes().iter().map(|c| format!("\\documentclass{{{c}}}"))).collect()
    }
}

#[derive(Debug, Clone)]
pub struct CatalogMatch {
    pub index: usize,
    /// The LaTeX package or class inside it the search matched ("longtable" in "tools").
    pub file: Option<String>,
}

pub struct PackageCatalog {
    pub packages: Vec<CatalogPackage>,
    haystacks: Vec<String>,
    names: Vec<String>,
    stems: Vec<Vec<String>>,
    owners: HashMap<String, String>,
    by_name: HashMap<String, usize>,
}

impl PackageCatalog {
    pub fn load(json: &str) -> Result<PackageCatalog, String> {
        #[derive(Deserialize)]
        struct File {
            packages: Vec<CatalogPackage>,
        }
        let packages = serde_json::from_str::<File>(json).map_err(|e| format!("Unreadable package catalog: {e}"))?.packages;
        let names = packages.iter().map(|p| p.n.to_lowercase()).collect();
        let stems = packages.iter().map(|p| p.f.iter().map(|f| f[..f.len().saturating_sub(4)].to_lowercase()).collect()).collect();
        let haystacks = packages.iter().map(|p| [vec![p.n.clone(), p.c.clone(), p.d.clone()], p.t.clone(), p.f.clone()].concat().join(" ").to_lowercase()).collect();
        // A file shipped by several packages belongs to the one named after it, else the first.
        let mut owners: HashMap<String, String> = HashMap::new();
        for p in &packages {
            for f in &p.f {
                if !owners.contains_key(f) || p.n == f[..f.len().saturating_sub(4)] {
                    owners.insert(f.clone(), p.n.clone());
                }
            }
        }
        let by_name = packages.iter().enumerate().map(|(i, p)| (p.n.clone(), i)).collect();
        Ok(PackageCatalog { packages, haystacks, names, stems, owners, by_name })
    }

    pub fn package(&self, name: &str) -> Option<&CatalogPackage> {
        self.by_name.get(name).map(|&i| &self.packages[i])
    }

    pub fn owner(&self, file: &str) -> Option<&str> {
        self.owners.get(file).map(String::as_str)
    }

    /// Topics people can filter by, most common first.
    pub fn common_topics(&self, limit: usize) -> Vec<String> {
        let mut counts: HashMap<String, usize> = HashMap::new();
        for p in &self.packages {
            for t in p.visible_topics() {
                *counts.entry(t).or_default() += 1;
            }
        }
        let mut v: Vec<(String, usize)> = counts.into_iter().collect();
        v.sort_by(|a, b| b.1.cmp(&a.1).then_with(|| a.0.cmp(&b.0)));
        v.into_iter().take(limit).map(|(t, _)| t).collect()
    }

    /// Every word must appear somewhere. Exact names rank first, then name prefixes, names
    /// containing the query, summaries, and finally descriptions and topics.
    pub fn search(&self, query: &str, topic: Option<&str>) -> Vec<CatalogMatch> {
        let words: Vec<String> = query.to_lowercase().split_whitespace().map(String::from).collect();
        let phrase = words.join(" ");
        let mut ranked: Vec<(u8, usize, CatalogMatch)> = Vec::new();
        for (i, p) in self.packages.iter().enumerate() {
            if let Some(t) = topic {
                if !p.t.iter().any(|x| x == t) {
                    continue;
                }
            }
            if words.is_empty() {
                ranked.push((0, i, CatalogMatch { index: i, file: None }));
                continue;
            }
            if !words.iter().all(|w| self.haystacks[i].contains(w.as_str())) {
                continue;
            }
            let file = self.stems[i].iter().find(|s| **s == phrase).or_else(|| self.stems[i].iter().find(|s| s.starts_with(&phrase)));
            let rank = if self.names[i] == phrase {
                0
            } else if file.map(|f| *f == phrase).unwrap_or(false) {
                1
            } else if self.names[i].starts_with(&phrase) {
                2
            } else if file.is_some() {
                3
            } else if self.names[i].contains(&phrase) {
                4
            } else if p.c.to_lowercase().contains(&phrase) {
                5
            } else {
                6
            };
            let shown = file.and_then(|f| p.f.iter().find(|x| x[..x.len().saturating_sub(4)].to_lowercase() == *f)).map(|x| x[..x.len() - 4].to_string());
            let shown = shown.filter(|s| *s != p.n);
            ranked.push((rank, i, CatalogMatch { index: i, file: shown }));
        }
        ranked.sort_by(|a, b| a.0.cmp(&b.0).then(a.1.cmp(&b.1)));
        ranked.into_iter().map(|r| r.2).collect()
    }
}
