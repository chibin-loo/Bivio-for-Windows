//! Port of tests/SymbolTests.swift's library checks, on the same data and held-out fixtures.
use bivio_core::symbols::{preprocess, InkPoint, SymbolLibrary};
use serde::Deserialize;

fn library() -> SymbolLibrary {
    let dir = std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join("../../Vendor/Symbols");
    SymbolLibrary::load(&std::fs::read_to_string(dir.join("catalog.json")).unwrap(), &std::fs::read(dir.join("templates.bin")).unwrap()).unwrap()
}

#[test]
fn catalog_and_metadata() {
    let lib = library();
    assert!(lib.symbols.len() >= 1000 && lib.template_count() >= 40000, "symbol library or handwriting examples incomplete");
    assert!(lib.symbols.iter().filter(|s| s.preview.is_some()).count() >= 1000, "symbol previews missing");
    let alpha = lib.symbols.iter().find(|s| s.command == "\\alpha" && s.package == "latex2e").unwrap();
    let check = lib.symbols.iter().find(|s| s.command == "\\checkmark" && s.package == "amssymb").unwrap();
    assert!(alpha.math && !alpha.text && alpha.imports().is_empty());
    assert!(check.imports() == vec!["\\usepackage{amssymb}"] && check.math && check.text);
    for s in &lib.symbols {
        if let Some(r) = &s.preview {
            assert!(r.len() == 4 && r[0] >= 0 && r[1] >= 0 && r[2] > 0 && r[3] > 0 && r[0] + r[2] <= 1212 && r[1] + r[3] <= 1184, "bad preview crop for {}", s.id);
        }
    }
    assert!(lib.search("infty", 200).iter().any(|m| lib.symbols[m.index].command == "\\infty"));
    assert!(lib.search("amssymb checkmark", 200).iter().any(|m| lib.symbols[m.index].id == check.id));
}

#[test]
fn normalization_and_safe_inputs() {
    let p = |x, y| InkPoint { x, y };
    let original = vec![vec![p(10.0, 20.0), p(30.0, 40.0), p(60.0, 25.0)]];
    let moved: Vec<Vec<InkPoint>> = original.iter().map(|s| s.iter().map(|q| p(q.x * 3.0 + 200.0, q.y * 3.0 - 100.0)).collect()).collect();
    let (a, b): (Vec<InkPoint>, Vec<InkPoint>) = (preprocess(&original).concat(), preprocess(&moved).concat());
    assert!(a.len() == b.len() && a.iter().zip(&b).all(|(x, y)| (x.x - y.x).abs() < 1e-10 && (x.y - y.y).abs() < 1e-10), "normalization depends on position or size");
    assert_eq!(preprocess(&[vec![p(5.0, 5.0), p(5.0, 5.0)]]), vec![vec![p(0.5, 0.5)]]);
    let lib = library();
    assert!(lib.recognize(&[], 10).is_empty());
    assert!(lib.recognize(&[vec![p(f64::NAN, 1.0)]], 10).is_empty());
}

#[derive(Deserialize)]
struct HeldOut {
    symbol: usize,
    strokes: Vec<Vec<InkPoint>>,
}

#[test]
fn held_out_handwriting_ranks_the_right_command() {
    let lib = library();
    let path = std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join("../../tests/Fixtures/Symbols/held-out.json");
    let held: Vec<HeldOut> = serde_json::from_str(&std::fs::read_to_string(path).unwrap()).unwrap();
    // The same subset as the macOS test: about 80 samples spread across the catalog.
    let step = (held.len() / 80).max(1);
    let subset: Vec<&HeldOut> = held.iter().step_by(step).collect();
    let (mut top1, mut top5, mut top10) = (0, 0, 0);
    for sample in &subset {
        let points: Vec<InkPoint> = sample.strokes.concat();
        let results = lib.recognize_processed(&points, 10);
        let expected = &lib.symbols[sample.symbol].command;
        if let Some(rank) = results.iter().position(|m| &lib.symbols[m.index].command == expected) {
            if rank == 0 {
                top1 += 1;
            }
            if rank < 5 {
                top5 += 1;
            }
            top10 += 1;
        }
    }
    eprintln!("held-out: {} samples; top-1 {top1}, top-5 {top5}, top-10 {top10}", subset.len());
    assert!(top10 as f64 / subset.len() as f64 >= 0.70, "handwriting ranking misses too many held-out commands");
}
