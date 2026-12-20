//! Port of Sources/BuildReasons.swift: why a build failed, said the way a person would say it:
//! what is wrong, where, and what to try. The failure strip above the PDF shows it; the build log
//! keeps the compiler's own words.

use crate::diagnostics::{Failure, Issue, Severity};
use once_cell::sync::Lazy;
use regex::Regex;
use serde::Serialize;
use std::collections::{HashMap, HashSet};

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Reason {
    /// Short and specific, such as "Unknown command \mathbb".
    pub title: String,
    /// One sentence on what to do about it.
    pub hint: String,
    /// Where the compiler stopped, relative to the main document's folder, or "".
    pub file: String,
    pub line: u32,
    /// Further errors after this one, at other places.
    pub more_errors: u32,
}

fn r(title: impl Into<String>, hint: impl Into<String>) -> Reason {
    Reason { title: title.into(), hint: hint.into(), file: String::new(), line: 0, more_errors: 0 }
}

#[cfg(windows)]
const INSTALL_TEXLIVE: &str = "Install TeX Live (tug.org/texlive) or MiKTeX, or choose XeLaTeX (built-in) as the compiler.";
#[cfg(target_os = "macos")]
const INSTALL_TEXLIVE: &str = "Install MacTeX, or choose XeLaTeX (built-in) as the compiler.";
#[cfg(not(any(windows, target_os = "macos")))]
const INSTALL_TEXLIVE: &str = "Install TeX Live from your package manager, or choose XeLaTeX (built-in) as the compiler.";

#[cfg(windows)]
const INSTALL_FONT: &str = "Install it (right-click the font file → Install), or choose a font that is.";
#[cfg(not(windows))]
const INSTALL_FONT: &str = "Install it, or choose a font that is.";

/// The reason for a whole build. None when it succeeded or was stopped.
pub fn for_build(success: bool, cancelled: bool, failure: Option<Failure>, log: &str, issues: &[Issue]) -> Option<Reason> {
    if success || cancelled {
        return None;
    }
    match failure {
        Some(Failure::Timeout) => {
            return Some(r("The build ran past its time limit and was stopped", "A command that calls itself, or a loop, is the usual cause. Check your latest edits."))
        }
        Some(Failure::Launch) => {
            if log.contains("MiKTeX can't run inside Bivio's build sandbox") {
                return Some(r("MiKTeX can't run in Bivio's sandbox yet", "Choose XeLaTeX (built-in) or TeX Live, or let MiKTeX run without the sandbox (less safe)."));
            }
            if log.contains("The main document can't be read") {
                return Some(r("The main document can't be read", "Another program may have it open, or moved it. Close it there, or right-click a .tex file and choose Set as Main Document."));
            }
            if log.contains("needs TeX Live") {
                return Some(r("TeX Live isn't installed", INSTALL_TEXLIVE));
            }
            return Some(r("The compiler couldn't be started", "Check the compiler chosen in the toolbar. Details has the system's message."));
        }
        Some(Failure::MissingPdf) => {
            return Some(r("The compiler made no PDF", "Check that the document has content between \\begin{document} and \\end{document}."))
        }
        Some(Failure::InvalidPdf) => {
            return Some(r("The compiler made a PDF that can't be opened", "Compile again. If it happens again, check the compiler chosen in the toolbar."))
        }
        _ => {}
    }
    if log.contains("Can't get long name for") {
        return Some(r("TeX Live needs a one-time permission to run in Bivio's sandbox", "Click Allow. Windows asks for administrator approval once, then TeX Live builds work."));
    }
    if log.contains("running with elevated privileges") {
        return Some(r("MiKTeX won't run with administrator rights", "Start Bivio normally, not as administrator, or choose XeLaTeX (built-in) as the compiler."));
    }
    let errors: Vec<&Issue> = issues.iter().filter(|i| i.severity == Severity::Error).collect();
    let located: Vec<&&Issue> = errors.iter().filter(|i| i.line > 0 && !i.file.is_empty()).collect();
    let first: Option<&Issue> = located.first().map(|i| **i).or_else(|| errors.iter().copied().find(|i| !is_wrapper_noise(&i.message)));
    let mut places: Vec<String> = Vec::new();
    for issue in &located {
        let p = format!("{}:{}", issue.file, issue.line);
        if !places.contains(&p) {
            places.push(p);
        }
    }
    let mut reason = reason_for(first.map(|i| i.message.as_str()).unwrap_or(""), log).unwrap_or_else(|| match first {
        Some(i) => r(plain(&i.message), "Start at the line shown; the cause can be a line or two before it. Details has the full log."),
        None => r("The document couldn't be compiled", "The compiler didn't say why. Open Details to read the full log."),
    });
    if let Some(i) = first {
        if i.line > 0 {
            reason.file = i.file.clone();
            reason.line = i.line;
        }
    }
    reason.more_errors = places.len().saturating_sub(1) as u32;
    Some(reason)
}

/// Tectonic's and TeX's own words around an error, not the error itself.
pub fn is_wrapper_noise(message: &str) -> bool {
    let lower = message.to_lowercase();
    [
        "something bad happened inside",
        "unrecoverable error",
        "halted on potentially-recoverable error",
        "fatal error occurred",
        "no output pdf file produced",
        "see the latex manual",
        "type  h <return>",
        "emergency stop",
    ]
    .iter()
    .any(|n| lower.contains(n))
}

static BACKTICK: Lazy<Regex> = Lazy::new(|| Regex::new(r"`([^`']*)'").unwrap());

/// The compiler's message without TeX's decorations: "! LaTeX Error: File `a.tex' not found." → "File "a.tex" not found".
pub fn plain(message: &str) -> String {
    let mut text = message.trim().to_string();
    while let Some(rest) = text.strip_prefix('!') {
        text = rest.trim().to_string();
    }
    for prefix in ["LaTeX Error:", "LaTeX error:"] {
        if let Some(rest) = text.strip_prefix(prefix) {
            text = rest.trim().to_string();
        }
    }
    text = BACKTICK.replace_all(&text, "\"$1\"").into_owned();
    while text.ends_with('.') {
        text.pop();
    }
    text = text.trim().to_string();
    if text.chars().count() > 140 {
        text = text.chars().take(139).collect::<String>() + "…";
    }
    if text.is_empty() {
        return "The document couldn't be compiled".into();
    }
    let mut chars = text.chars();
    let first = chars.next().unwrap();
    first.to_uppercase().collect::<String>() + chars.as_str()
}

/// Case-insensitive first match; the capture groups, "" for one that didn't take part.
pub fn capture(pattern: &str, text: &str) -> Option<Vec<String>> {
    let re = Regex::new(&format!("(?i){pattern}")).ok()?;
    let m = re.captures(text)?;
    Some((1..m.len()).map(|i| m.get(i).map(|g| g.as_str().to_string()).unwrap_or_default()).collect())
}

fn first_capture(pattern: &str, text: &str) -> Option<String> {
    capture(pattern, text).and_then(|v| v.into_iter().next())
}

fn titlecase(s: &str) -> String {
    let mut c = s.chars();
    match c.next() {
        Some(f) => f.to_uppercase().collect::<String>() + c.as_str(),
        None => String::new(),
    }
}

fn split_ext(name: &str) -> (String, String) {
    let file = name.rsplit(['/', '\\']).next().unwrap_or(name);
    match file.rfind('.') {
        Some(i) if i > 0 => {
            let dir_len = name.len() - file.len();
            (name[..dir_len + i].to_string(), file[i + 1..].to_lowercase())
        }
        _ => (name.to_string(), String::new()),
    }
}

/// The reason for one compiler message. The log (when given) supplies what the message leaves
/// out, such as which command TeX didn't know. None: no rule fits; the caller shows the message.
pub fn reason_for(raw_message: &str, log: &str) -> Option<Reason> {
    let message = if raw_message.trim().is_empty() { String::new() } else { plain(raw_message) };
    let lower = message.to_lowercase();
    let has = |t: &str| lower.contains(&t.to_lowercase());

    if log.contains("no legal \\end found") && (lower.is_empty() || has("emergency stop") || has("job aborted")) {
        return Some(r("The document never reaches \\end{document}", "Add \\end{document} at the end of the main file."));
    }
    if has("undefined control sequence") {
        let command = context("Undefined control sequence", log).first().and_then(|l| trailing_command(l));
        let Some(command) = command else {
            return Some(r("Unknown command on this line", "Check the command's spelling, or load the package that defines it."));
        };
        if ["\\pdfglyphtounicode", "\\pdfgentounicode"].contains(&command.as_str()) {
            return Some(r(
                format!("{command} only works with pdfLaTeX"),
                "Remove \\pdfgentounicode=1 and \\input{glyphtounicode}: this compiler makes searchable text without them. Or choose pdfLaTeX as the compiler.",
            ));
        }
        if let Some(package) = COMMAND_PACKAGES.get(&command[1..]) {
            return Some(r(
                format!("Unknown command {command}"),
                format!("{command} comes from the {package} package: add \\usepackage{{{package}}} before \\begin{{document}}."),
            ));
        }
        return Some(r(format!("Unknown command {command}"), "Check its spelling, or load the package that defines it."));
    }
    if let Some(name) = first_capture(r"Environment (\S+) undefined", &message) {
        if let Some(package) = ENVIRONMENT_PACKAGES.get(name.as_str()) {
            return Some(r(
                format!("Unknown environment {name}"),
                format!("{name} comes from the {package} package: add \\usepackage{{{package}}} before \\begin{{document}}."),
            ));
        }
        if THEOREM_NAMES.contains(name.as_str()) {
            return Some(r(
                format!("Unknown environment {name}"),
                format!("Define it in the preamble first, for example \\newtheorem{{{name}}}{{{}}}.", titlecase(&name)),
            ));
        }
        return Some(r(format!("Unknown environment {name}"), "Check its spelling, or load the package that defines it."));
    }
    if let Some(name) = first_capture(r"Unable to load picture or PDF file '([^']+)'", &message)
        .or_else(|| first_capture(r#"File "([^"]+\.(?:png|jpe?g|pdf|eps|gif|tiff?|bmp|svg))" not found"#, &message))
    {
        return Some(r(format!("Can't find the image file {name}"), "Check the name, extension and folder. Paths start from the main document's folder."));
    }
    if let Some(name) = first_capture(r#"File "([^"]+)" not found"#, &message)
        .or_else(|| first_capture(r#"can't find file "?([^"\s]+)"?"#, &message))
    {
        let (base, ext) = split_ext(&name);
        if ext == "sty" {
            return Some(r(
                format!("The package {base} isn't installed"),
                format!("Check the spelling in \\usepackage{{{base}}}. If it's right, install the package from the Packages panel."),
            ));
        }
        if ext == "cls" {
            return Some(r(
                format!("The document class {base} isn't installed"),
                format!("Check the spelling in \\documentclass{{{base}}}. If it's right, install the class from the Packages panel."),
            ));
        }
        return Some(r(format!("Can't find the file {name}"), "Check the name and folder. Paths start from the main document's folder."));
    }
    if has("missing $ inserted") {
        let at = context("Missing $ inserted", log)
            .into_iter()
            .rev()
            .find(|l| l.starts_with("l."))
            .map(|l| l.trim().to_string())
            .unwrap_or_default();
        if at.ends_with('_') {
            return Some(r("Underscore _ outside math mode", "Write \\_ for an underscore in text, or put the formula between $ and $."));
        }
        if at.ends_with('^') {
            return Some(r("Caret ^ outside math mode", "Write \\^{} for a caret in text, or put the formula between $ and $."));
        }
        return Some(r("Math used outside math mode", "Put formulas between $ and $, and write \\_ or \\^{} for those characters in text. The cause can be on an earlier line."));
    }
    if let Some(command) = first_capture(r"File ended while scanning use of (\\[A-Za-z@]+)", &message) {
        let at = command.contains('@');
        return Some(r(
            if at { "A { is never closed".to_string() } else { format!("{command}{{…}} is never closed") },
            format!("A {{ has no matching }}: the file ended first. Look from {} to the end of the file.", if at { "your latest edit" } else { &command }),
        ));
    }
    if let Some(command) = first_capture(r"Paragraph ended before (\\[A-Za-z@]+) was complete", &message) {
        return Some(r(
            if command.contains('@') { "A { is never closed".to_string() } else { format!("{command}{{…}} is never closed") },
            "A blank line came before its }. Add the }, or remove the blank line.",
        ));
    }
    if has("runaway argument") {
        return Some(r("A { is never closed", "A { has no matching }. Look between your latest edit and the line shown."));
    }
    if let Some(p) = capture(r"\\begin\{([^}]+)\} on input line (\d+) ended by \\end\{([^}]+)\}", &message) {
        if p[2] == "document" {
            return Some(r(format!("\\begin{{{}}} (line {}) is never closed", p[0], p[1]), format!("Add \\end{{{}}} where it should end.", p[0])));
        }
        return Some(r(
            format!("\\begin{{{}}} (line {}) is closed by \\end{{{}}}", p[0], p[1], p[2]),
            format!("Make the two match, or add the missing \\end{{{}}} before \\end{{{}}}.", p[0], p[2]),
        ));
    }
    if let Some(p) = capture(r"\\begin\{([^}]+)\} ended by \\end\{([^}]+)\}", &message) {
        return Some(r(format!("\\end{{{}}} has no \\begin{{{}}}", p[1], p[1]), format!("Remove it, or add \\begin{{{}}} where it should start.", p[1])));
    }
    if has("too many }'s") {
        return Some(r("There's an extra }", "Remove it, or add the { it should close."));
    }
    if has("extra }, or forgotten $") {
        return Some(r("An extra } or a missing $", "Check the braces and $ signs of the formula on this line."));
    }
    if let Some(command) = first_capture(r"Argument of (\\[A-Za-z@]+) has an extra \}", &message) {
        return Some(r(format!("{command}'s argument has an extra }}"), format!("Check the braces in {command}{{…}}.")));
    }
    if has("missing } inserted") {
        return Some(r("A } is missing", "Close the group or formula that starts before this point."));
    }
    if has("missing { inserted") {
        return Some(r("A { is missing", "^, _ and commands such as \\frac need their argument in braces: x^{10}, \\frac{a}{b}."));
    }
    if has("missing \\begin{document}") {
        return Some(r("Text before \\begin{document}", "Move it after \\begin{document}, or check the preamble for a typo."));
    }
    if has("perhaps a missing \\item") {
        return Some(r("A list entry is missing \\item", "Start every entry of itemize, enumerate or description with \\item."));
    }
    if has("lonely \\item") {
        return Some(r("\\item outside a list", "Put it inside \\begin{itemize} … \\end{itemize}, or enumerate."));
    }
    if has("extra alignment tab") {
        return Some(r("A table row has too many columns", "Remove an &, or add a column to the table's column list, such as {lll}."));
    }
    if has("misplaced alignment tab character") {
        return Some(r("An & outside a table", "Write \\& for an ampersand in text."));
    }
    if has("there's no line here to end") {
        return Some(r("A \\\\ with no line to end", "Remove the \\\\. Leave an empty line to start a new paragraph."));
    }
    if has("double superscript") {
        return Some(r("Two ^ in a row", "Group them: write x^{ab} or {x^a}^b."));
    }
    if has("double subscript") {
        return Some(r("Two _ in a row", "Group them: write x_{ab} or {x_a}_b."));
    }
    if has("can be used only in preamble") {
        let command = context("Can be used only in preamble", log)
            .into_iter()
            .rev()
            .find(|l| l.starts_with("l."))
            .and_then(|l| trailing_command(&l));
        return Some(r(
            format!("{} only works before \\begin{{document}}", command.unwrap_or_else(|| "This command".into())),
            "Move it into the preamble, above \\begin{document}.",
        ));
    }
    if let Some(command) = first_capture(r"Command (\\[A-Za-z@]+) already defined", &message) {
        return Some(r(format!("{command} is already defined"), "Pick another name, or use \\renewcommand to replace it."));
    }
    if has("illegal unit of measure") {
        return Some(r("A length is missing its unit", "Add a unit such as pt, mm, cm, in or em, for example \\vspace{2cm}."));
    }
    if has("missing number, treated as zero") {
        return Some(r("A number is missing", "A command expected a number or a length here, such as 3 or 2cm."));
    }
    if let Some(package) = first_capture(r"Option clash for package (\S+)", &message) {
        return Some(r(format!("{package} is loaded twice with different options"), "Load it once, with all its options together."));
    }
    if let Some(p) = capture(r#"Unknown option "([^"]+)" for package "([^"]+)""#, &message) {
        return Some(r(format!("{} has no option {}", p[1], p[0]), "Check the option's spelling in the package's documentation."));
    }
    if has("missing \\right. inserted") {
        return Some(r("\\left without \\right", "Every \\left( needs a matching \\right) in the same formula."));
    }
    if has("extra \\right") {
        return Some(r("\\right without \\left", "Every \\right) needs a matching \\left( in the same formula."));
    }
    if has("display math should end with $$") {
        return Some(r("A displayed formula isn't closed", "Close \\[ with \\] (or $$ with $$) before the paragraph ends."));
    }
    if has("bad math environment delimiter") {
        return Some(r("A formula starts inside another", "Remove the extra $, \\( or \\[ inside the formula."));
    }
    let unicode = first_capture(r"Unicode character (.+?) \(U\+", &message)
        .or_else(|| if has("not set up for use with latex") { Some(String::new()) } else { None });
    if let Some(character) = unicode {
        return Some(r(
            if character.is_empty() { "The compiler can't typeset a character".to_string() } else { format!("The compiler can't typeset the character {character}") },
            "Choose XeLaTeX (built-in) or LuaLaTeX as the compiler, or write the character as a LaTeX command.",
        ));
    }
    if has("tex capacity exceeded") {
        return Some(r("TeX ran out of memory", "Usually a command that calls itself. Check your latest \\newcommand definitions."));
    }
    if has("dimension too large") {
        return Some(r("A size is too large", "Check lengths and image sizes; TeX allows at most about 5.7 metres."));
    }
    if has("not in outer par mode") {
        return Some(r("A figure or table is inside something that can't hold it", "Move the figure, table or margin note out of boxes, tables and other floats."));
    }
    if has("too many unprocessed floats") {
        return Some(r("Too many figures and tables waiting for a place", "Add \\clearpage after a few of them, or allow more placements with [htbp]."));
    }
    if has("macro parameter character #") {
        return Some(r("A # in text", "Write \\# for a hash sign."));
    }
    if has("illegal parameter number in definition") {
        return Some(r("A # in a definition has no argument", "Use #1, #2 … only up to the number of arguments the command takes."));
    }
    if has("illegal character in array arg") {
        return Some(r("The table's column list has a letter it doesn't know", "Use l, c, r or p{width}, or load the package that defines the other column types."));
    }
    if let Some(name) = first_capture(r#"Undefined color "([^"]+)""#, &message) {
        return Some(r(format!("Unknown color {name}"), "Check its spelling, or define it with \\definecolor."));
    }
    if let Some(name) = first_capture(r#"No counter "([^"]+)" defined"#, &message) {
        return Some(r(format!("Unknown counter {name}"), format!("Check its spelling, or create it with \\newcounter{{{name}}}.")));
    }
    if let Some(font) = first_capture(r#"The font "([^"]+)" cannot be found"#, &message) {
        return Some(r(format!("The font {font} isn't installed"), INSTALL_FONT));
    }
    if let Some(command) = first_capture(r"Use of (\\[A-Za-z@]+) doesn't match its definition", &message) {
        return Some(r(format!("{command} is written the wrong way"), "Check how its arguments are written against its definition or documentation."));
    }
    if has("\\verb illegal in argument") || has("\\verb invalid in argument") {
        return Some(r("\\verb inside another command", "\\verb can't be inside another command's argument. Use \\texttt instead."));
    }
    if let Some(p) = capture(r"^Package (\S+) Error: (.+)$", &message) {
        return Some(r(format!("{}: {}", p[0], plain(&p[1])), format!("The {} package reported this. Its documentation explains the message.", p[0])));
    }
    None
}

static FILE_LINE: Lazy<Regex> = Lazy::new(|| Regex::new(r"^[^\s:]+:\d+: ").unwrap());
static L_LINE: Lazy<Regex> = Lazy::new(|| Regex::new(r"^l\.\d+").unwrap());
static TRAILING: Lazy<Regex> = Lazy::new(|| Regex::new(r"(\\[A-Za-z@]+)\s*$").unwrap());

/// The lines TeX printed after an error, up to the line of source it stopped on ("l.12 …").
/// Only TeX's own report counts (a "!" line or a TeX Live "file:line:" line), not Tectonic's summary.
pub fn context(phrase: &str, log: &str) -> Vec<String> {
    let lines: Vec<&str> = log.lines().collect();
    let phrase_lower = phrase.to_lowercase();
    let Some(start) = lines.iter().position(|line| {
        let t = line.trim();
        if !t.to_lowercase().contains(&phrase_lower) || t.starts_with("error:") || t.starts_with("warning:") {
            return false;
        }
        t.starts_with('!') || FILE_LINE.is_match(t)
    }) else {
        return vec![];
    };
    let mut out = Vec::new();
    for line in lines.iter().skip(start + 1).take(14) {
        let t = line.trim();
        if t.is_empty() || t.starts_with("See the LaTeX manual") || t.starts_with("Type  H <return>") || t == "..." {
            continue;
        }
        out.push(line.to_string());
        if L_LINE.is_match(t) {
            break;
        }
    }
    out
}

/// The command a line of TeX context ends with: "l.3 Hello \foo" → "\foo".
pub fn trailing_command(line: &str) -> Option<String> {
    TRAILING.captures(line).map(|c| c[1].to_string())
}

static COMMAND_PACKAGES: Lazy<HashMap<&'static str, &'static str>> = Lazy::new(|| {
    let pairs: &[(&str, &str)] = &[
        ("mathbb", "amssymb"), ("mathfrak", "amssymb"), ("checkmark", "amssymb"), ("blacksquare", "amssymb"), ("therefore", "amssymb"), ("because", "amssymb"), ("varnothing", "amssymb"), ("lesssim", "amssymb"), ("gtrsim", "amssymb"),
        ("text", "amsmath"), ("eqref", "amsmath"), ("dfrac", "amsmath"), ("tfrac", "amsmath"), ("binom", "amsmath"), ("operatorname", "amsmath"), ("DeclareMathOperator", "amsmath"), ("boldsymbol", "amsmath"), ("overset", "amsmath"), ("underset", "amsmath"), ("xrightarrow", "amsmath"), ("intertext", "amsmath"),
        ("mathscr", "mathrsfs"), ("bm", "bm"), ("coloneqq", "mathtools"), ("mathclap", "mathtools"), ("mathds", "dsfont"), ("llbracket", "stmaryrd"), ("rrbracket", "stmaryrd"),
        ("includegraphics", "graphicx"), ("rotatebox", "graphicx"), ("scalebox", "graphicx"), ("resizebox", "graphicx"),
        ("url", "url"), ("href", "hyperref"), ("hypersetup", "hyperref"), ("autoref", "hyperref"), ("nameref", "hyperref"), ("phantomsection", "hyperref"), ("texorpdfstring", "hyperref"),
        ("textcolor", "xcolor"), ("color", "xcolor"), ("definecolor", "xcolor"), ("colorbox", "xcolor"), ("rowcolor", "colortbl"), ("cellcolor", "colortbl"),
        ("toprule", "booktabs"), ("midrule", "booktabs"), ("bottomrule", "booktabs"), ("cmidrule", "booktabs"),
        ("SI", "siunitx"), ("si", "siunitx"), ("num", "siunitx"), ("qty", "siunitx"), ("unit", "siunitx"), ("ang", "siunitx"),
        ("citep", "natbib"), ("citet", "natbib"), ("citeauthor", "natbib"),
        ("addbibresource", "biblatex"), ("printbibliography", "biblatex"), ("textcite", "biblatex"), ("parencite", "biblatex"), ("autocite", "biblatex"),
        ("lipsum", "lipsum"), ("blindtext", "blindtext"), ("multirow", "multirow"), ("makecell", "makecell"), ("newcolumntype", "array"),
        ("hl", "soul"), ("sout", "ulem"), ("uline", "ulem"), ("enquote", "csquotes"), ("cref", "cleveref"), ("Cref", "cleveref"),
        ("theoremstyle", "amsthm"), ("qedhere", "amsthm"),
        ("lstinline", "listings"), ("lstset", "listings"), ("lstinputlisting", "listings"),
        ("tikz", "tikz"), ("usetikzlibrary", "tikz"), ("pgfplotsset", "pgfplots"),
        ("captionof", "caption"), ("captionsetup", "caption"), ("subfloat", "subfig"), ("FloatBarrier", "placeins"),
        ("setmainfont", "fontspec"), ("setsansfont", "fontspec"), ("setmonofont", "fontspec"), ("fontspec", "fontspec"),
        ("geometry", "geometry"), ("newgeometry", "geometry"), ("doublespacing", "setspace"), ("onehalfspacing", "setspace"), ("singlespacing", "setspace"), ("setstretch", "setspace"),
        ("xspace", "xspace"), ("ce", "mhchem"), ("nicefrac", "nicefrac"), ("sfrac", "xfrac"), ("cancel", "cancel"),
        ("fancyhf", "fancyhdr"), ("fancyhead", "fancyhdr"), ("fancyfoot", "fancyhdr"), ("titleformat", "titlesec"), ("titlespacing", "titlesec"), ("setlist", "enumitem"), ("newlist", "enumitem"),
        ("todo", "todonotes"), ("missingfigure", "todonotes"), ("listoftodos", "todonotes"), ("degree", "gensymb"), ("celsius", "gensymb"), ("euro", "eurosym"), ("ding", "pifont"),
        ("tcbset", "tcolorbox"), ("newtcolorbox", "tcolorbox"), ("includepdf", "pdfpages"), ("verbatiminput", "verbatim"), ("AtBeginEnvironment", "etoolbox"),
        ("gls", "glossaries"), ("newglossaryentry", "glossaries"), ("makeglossaries", "glossaries"), ("printglossaries", "glossaries"), ("printindex", "makeidx"),
    ];
    pairs.iter().copied().collect()
});

static ENVIRONMENT_PACKAGES: Lazy<HashMap<&'static str, &'static str>> = Lazy::new(|| {
    let pairs: &[(&str, &str)] = &[
        ("align", "amsmath"), ("align*", "amsmath"), ("aligned", "amsmath"), ("alignat", "amsmath"), ("alignat*", "amsmath"), ("gather", "amsmath"), ("gather*", "amsmath"), ("multline", "amsmath"), ("multline*", "amsmath"), ("split", "amsmath"), ("equation*", "amsmath"),
        ("matrix", "amsmath"), ("pmatrix", "amsmath"), ("bmatrix", "amsmath"), ("Bmatrix", "amsmath"), ("vmatrix", "amsmath"), ("Vmatrix", "amsmath"), ("smallmatrix", "amsmath"), ("cases", "amsmath"), ("subequations", "amsmath"), ("dcases", "mathtools"),
        ("proof", "amsthm"), ("tikzpicture", "tikz"), ("axis", "pgfplots"), ("circuitikz", "circuitikz"), ("lstlisting", "listings"), ("Verbatim", "fancyvrb"),
        ("longtable", "longtable"), ("tabularx", "tabularx"), ("tabulary", "tabulary"), ("tblr", "tabularray"), ("threeparttable", "threeparttable"),
        ("subfigure", "subcaption"), ("multicols", "multicol"), ("wrapfigure", "wrapfig"), ("algorithm", "algorithm"), ("algorithmic", "algpseudocode"),
        ("tcolorbox", "tcolorbox"), ("mdframed", "mdframed"), ("framed", "framed"), ("spacing", "setspace"), ("comment", "comment"), ("landscape", "pdflscape"), ("adjustbox", "adjustbox"), ("appendices", "appendix"), ("forest", "forest"),
    ];
    pairs.iter().copied().collect()
});

static THEOREM_NAMES: Lazy<HashSet<&'static str>> = Lazy::new(|| {
    [
        "theorem", "lemma", "definition", "corollary", "proposition", "remark", "example", "conjecture", "claim", "exercise", "problem", "notation", "assumption", "observation",
    ]
    .into_iter()
    .collect()
});

/// The outcome in two lines, as the strip and the log header show it.
pub fn explanation(success: bool, cancelled: bool, issues: &[Issue], reason: Option<&Reason>) -> (String, String) {
    if cancelled {
        return ("Compilation was stopped.".into(), "Compile again when you are ready. Your source has not been changed.".into());
    }
    if success {
        let warnings = issues.iter().filter(|i| i.severity == Severity::Warning).count();
        if warnings == 0 {
            return ("PDF built successfully.".into(), String::new());
        }
        return (
            format!("PDF built with {warnings} warning{}.", if warnings == 1 { "" } else { "s" }),
            "Warnings did not stop the build. Review the messages below and check the PDF.".into(),
        );
    }
    match reason {
        Some(r) => (r.title.clone(), r.hint.clone()),
        None => ("The document couldn't be compiled".into(), "Open Details to read the full log.".into()),
    }
}
