//! Port of tests/PackageCatalogTests.swift's catalog checks.
use bivio_core::packages::PackageCatalog;

fn catalog() -> PackageCatalog {
    let path = std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join("../../Vendor/TeXCatalog/catalog.json");
    PackageCatalog::load(&std::fs::read_to_string(path).unwrap()).unwrap()
}

#[test]
fn search_ranks_like_the_macos_app() {
    let c = catalog();
    assert!(c.packages.len() > 3000, "catalog too small: {}", c.packages.len());
    let longtable = c.search("longtable", None).into_iter().next().unwrap();
    assert_eq!(c.packages[longtable.index].n, "tools");
    assert_eq!(longtable.file.as_deref(), Some("longtable"));
    assert_eq!(c.packages[c.search("tcolorbox", None)[0].index].n, "tcolorbox");
    assert!(c.search("coloured boxes", None).iter().any(|m| c.packages[m.index].n == "tcolorbox"));
    assert!(c.search("", Some("maths")).iter().all(|m| c.packages[m.index].t.iter().any(|t| t == "maths")));
    assert!(c.search("zzqx no such package", None).is_empty());
    assert_eq!(c.owner("ocherokee.sty"), Some("ocherokee"));
    assert_eq!(c.owner("afoot.sty"), Some("arabtex"));
    assert!(c.package("booktabs").unwrap().imports().contains(&"\\usepackage{booktabs}".to_string()));
    assert!(!c.common_topics(40).is_empty());
}
