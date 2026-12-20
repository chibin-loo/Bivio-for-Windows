use bivio_core::diagnostics::{self, Failure, Severity};
use bivio_core::reasons;

fn explain(log: &str) -> reasons::Reason {
    let issues = diagnostics::parse(log);
    reasons::for_build(false, false, Some(Failure::Compiler), log, &issues).expect("a reason")
}

#[test]
fn tectonic_unknown_command_names_the_package() {
    let log = "note: Running TeX ...\nerror: main.tex:5: Undefined control sequence\nerror: halted on potentially-recoverable error as specified\n\n──────── TeX transcript (main.log) ────────\n\n! Undefined control sequence.\nl.5 Numbers $\\mathbb\n                    {R}$\n";
    let r = explain(log);
    assert_eq!(r.title, "Unknown command \\mathbb");
    assert!(r.hint.contains("\\usepackage{amssymb}"), "{}", r.hint);
    assert_eq!((r.file.as_str(), r.line), ("main.tex", 5));
}

#[test]
fn pdftex_commands_in_resume_templates_are_explained() {
    let log = "error: glyphtounicode:7: Undefined control sequence\n\n! Undefined control sequence.\nl.7 \\pdfglyphtounicode\n                      {A}{0041}\n";
    let r = explain(log);
    assert_eq!(r.title, "\\pdfglyphtounicode only works with pdfLaTeX");
    assert!(r.hint.contains("\\input{glyphtounicode}"), "{}", r.hint);
}

#[test]
fn texlive_file_line_errors_are_located_on_windows_paths_too() {
    let issues = diagnostics::parse("C:\\Users\\a\\thesis\\main.tex:12: LaTeX Error: Environment foo undefined.\n./ch1.tex:3: Missing $ inserted.\n");
    assert_eq!(issues[0].file, "C:\\Users\\a\\thesis\\main.tex");
    assert_eq!(issues[0].line, 12);
    assert_eq!(issues[1].file, "ch1.tex");
    assert_eq!(issues[1].severity, Severity::Error);
}

#[test]
fn environments_theorems_and_mismatches() {
    assert_eq!(reasons::reason_for("LaTeX Error: Environment align undefined.", "").unwrap().hint.contains("amsmath"), true);
    assert!(reasons::reason_for("LaTeX Error: Environment lemma undefined.", "").unwrap().hint.contains("\\newtheorem{lemma}{Lemma}"));
    let r = reasons::reason_for("LaTeX Error: \\begin{itemize} on input line 3 ended by \\end{document}.", "").unwrap();
    assert_eq!(r.title, "\\begin{itemize} (line 3) is never closed");
    let r = reasons::reason_for("! LaTeX Error: File `tikzcd.sty' not found.", "").unwrap();
    assert_eq!(r.title, "The package tikzcd isn't installed");
    let r = reasons::reason_for("LaTeX Error: File `figs/plot.png' not found.", "").unwrap();
    assert_eq!(r.title, "Can't find the image file figs/plot.png");
}

#[test]
fn underscore_outside_math_uses_the_context_line() {
    let log = "! Missing $ inserted.\n<inserted text> \n                $\nl.7 snake_\n           case\n";
    let r = reasons::reason_for("Missing $ inserted.", log).unwrap();
    assert_eq!(r.title, "Underscore _ outside math mode");
}

#[test]
fn plain_strips_decorations() {
    assert_eq!(reasons::plain("! LaTeX Error: File `a.tex' not found."), "File \"a.tex\" not found");
    assert_eq!(reasons::plain(""), "The document couldn't be compiled");
}

#[test]
fn more_errors_counts_other_places() {
    let log = "main.tex:3: Undefined control sequence.\nmain.tex:9: Undefined control sequence.\nmain.tex:9: Missing $ inserted.\n";
    assert_eq!(explain(log).more_errors, 1);
}

#[test]
fn timeouts_and_missing_texlive() {
    let r = reasons::for_build(false, false, Some(Failure::Timeout), "", &[]).unwrap();
    assert!(r.title.contains("time limit"));
    let r = reasons::for_build(false, false, Some(Failure::Launch), "pdfLaTeX needs TeX Live, which wasn't found", &[]).unwrap();
    assert_eq!(r.title, "TeX Live isn't installed");
    assert!(reasons::for_build(true, false, None, "", &[]).is_none());
}

#[test]
fn miktex_as_administrator() {
    let r = reasons::for_build(false, false, Some(Failure::Compiler), "pdflatex: security risk: running with elevated privileges\n", &[]).unwrap();
    assert_eq!(r.title, "MiKTeX won't run with administrator rights");
}

#[test]
fn texlive_needs_sandbox_access() {
    let r = reasons::for_build(false, false, Some(Failure::Compiler), "(null): fatal: Can't get long name for C:\\texlive.\n", &[]).unwrap();
    assert!(r.title.contains("one-time permission"));
}

#[test]
fn miktex_outside_the_sandbox_needs_a_choice() {
    let r = reasons::for_build(false, false, Some(Failure::Launch), "MiKTeX can't run inside Bivio's build sandbox yet: ...", &[]).unwrap();
    assert_eq!(r.title, "MiKTeX can't run in Bivio's sandbox yet");
}
