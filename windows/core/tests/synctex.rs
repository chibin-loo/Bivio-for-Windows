//! SyncTeX against the reference tool: the sample report built with pdfLaTeX, and what the
//! reference synctex command answered for it (tests/fixtures, made with `synctex view` and
//! `synctex edit`). The two parsers merge boxes differently, so agreement isn't exact; these
//! numbers are what this parser reached and guard against it getting worse.

use bivio_core::synctex::{ProjectSync, SyncTex};
use serde_json::Value;
use std::path::Path;

fn load() -> (ProjectSync, Value) {
    let dir = Path::new(env!("CARGO_MANIFEST_DIR")).join("tests/fixtures");
    let tex = SyncTex::load(&dir.join("report.synctex.gz")).unwrap();
    // The build ran in /tmp/sx/r; the project has report.tex at its top.
    let sync = ProjectSync::new(tex, Path::new("/tmp/sx/r"), "", &["report.tex".into()]);
    let expected: Value = serde_json::from_str(&std::fs::read_to_string(dir.join("report.synctex.expected.json")).unwrap()).unwrap();
    (sync, expected)
}

#[test]
fn forward_search_lands_in_the_reference_box() {
    let (sync, expected) = load();
    let forward = expected["forward"].as_object().unwrap();
    let mut agree = 0;
    for (line, refs) in forward {
        let Some(hit) = sync.forward("report.tex", line.parse().unwrap()) else { continue };
        let near = hit.boxes.iter().any(|b| {
            refs.as_array().unwrap().iter().any(|r| {
                let r: Vec<f64> = r.as_array().unwrap().iter().map(|v| v.as_f64().unwrap()).collect();
                // Same page, and the boxes overlap (the reference box may have no width).
                r[0] as u32 == hit.page && b.x <= r[1] + r[3] + 3.0 && r[1] - 3.0 <= b.x + b.w && b.y <= r[2] + 3.0 && r[2] - r[4] - 3.0 <= b.y + b.h
            })
        });
        if near {
            agree += 1;
        }
    }
    assert!(agree * 100 >= forward.len() * 90, "forward search agreed with the reference on {agree} of {} lines", forward.len());
}

#[test]
fn inverse_search_finds_the_reference_line() {
    let (sync, expected) = load();
    let points = expected["inverse"].as_array().unwrap();
    let (mut exact, mut close) = (0, 0);
    for p in points {
        let p: Vec<f64> = p.as_array().unwrap().iter().map(|v| v.as_f64().unwrap()).collect();
        let (file, line) = sync.inverse(p[0] as u32, p[1], p[2]).expect("a line for a point on text");
        assert_eq!(file, "report.tex");
        let want = p[3] as i64;
        if line as i64 == want {
            exact += 1;
        }
        if (line as i64 - want).abs() <= 2 {
            close += 1;
        }
    }
    assert!(exact * 100 >= points.len() * 85, "inverse search matched the reference exactly on {exact} of {}", points.len());
    assert!(close * 100 >= points.len() * 95, "inverse search was within two lines on {close} of {}", points.len());
}

#[test]
fn paths_map_to_project_files_and_garbage_is_harmless() {
    let (sync, _) = load();
    assert!(sync.forward("other.tex", 10).is_none());
    // A crafted file gives nothing, not a crash.
    let junk = SyncTex::parse("SyncTeX Version:1\nInput:1:main.tex\nContent:\n{1\n(1,x:y\n)))]]]\n(99999999999999999999,1:1,1:1,1,1\n}1\n");
    let s = ProjectSync::new(junk, Path::new("/p"), "", &["main.tex".into()]);
    assert!(s.forward("main.tex", 1).is_none());
    assert!(s.inverse(1, 10.0, 10.0).is_none());
}
