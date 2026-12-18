//! Port of Sources/BuildDiagnostics.swift: turn compiler output into located issues.
//! Unknown diagnostics are kept verbatim; a source location is never invented.

use once_cell::sync::Lazy;
use regex::Regex;
use serde::Serialize;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
#[serde(rename_all = "lowercase")]
pub enum Severity {
    Error,
    Warning,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct Issue {
    /// Relative to the main document's folder, as the compiler reported it, or "".
    pub file: String,
    /// One-based; 0 when the compiler gave no line.
    pub line: u32,
    pub message: String,
    pub severity: Severity,
}

/// Why a build failed in a way that isn't a TeX error.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub enum Failure {
    Compiler,
    Timeout,
    Launch,
    MissingPdf,
    InvalidPdf,
}

static LOCATED: Lazy<Regex> =
    Lazy::new(|| Regex::new(r"(?i)^(?:(error|warning):\s*)?(.+?):(\d+):\s*(.+)$").unwrap());
static GLOBAL: Lazy<Regex> = Lazy::new(|| {
    Regex::new(r"(?i)^(error:|warning:|!\s*|LaTeX(?: Font)? Warning:|Package .+? Warning:)\s*(.+)$").unwrap()
});

/// Tectonic reports "error: main.tex:3: message"; TeX Live engines run with -file-line-error
/// report "./main.tex:3: message" (on Windows sometimes "C:\path\main.tex:3: message").
pub fn parse(log: &str) -> Vec<Issue> {
    let mut issues: Vec<Issue> = Vec::new();
    for raw in log.lines() {
        let line = raw.trim();
        let issue = if let Some(m) = LOCATED
            .captures(line)
            .filter(|m| m[3].parse::<u32>().map(|n| n > 0).unwrap_or(false))
        {
            let prefix = m.get(1).map(|p| p.as_str().to_lowercase()).unwrap_or_default();
            let message = m[4].to_string();
            let warning = prefix == "warning" || message.to_lowercase().contains(" warning:");
            let path = &m[2];
            let path = path.strip_prefix("./").or_else(|| path.strip_prefix(".\\")).unwrap_or(path);
            Issue {
                file: path.to_string(),
                line: m[3].parse().unwrap(),
                message,
                severity: if warning { Severity::Warning } else { Severity::Error },
            }
        } else if let Some(m) = GLOBAL.captures(line) {
            let prefix = m[1].to_lowercase();
            Issue {
                file: String::new(),
                line: 0,
                message: m[2].to_string(),
                severity: if prefix.contains("warning") { Severity::Warning } else { Severity::Error },
            }
        } else if line.starts_with("Overfull ") || line.starts_with("Underfull ") {
            Issue { file: String::new(), line: 0, message: line.to_string(), severity: Severity::Warning }
        } else {
            continue;
        };
        if !issues.contains(&issue) {
            issues.push(issue);
        }
    }
    issues
}
