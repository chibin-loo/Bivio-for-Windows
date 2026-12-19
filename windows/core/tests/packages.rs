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
    let tools = c.package("tools").unwrap();
    assert_eq!(tools.main_file(Some("longtable")).as_deref(), Some("longtable.sty"));
    assert_eq!(c.package("booktabs").unwrap().main_file(None).as_deref(), Some("booktabs.sty"));
    assert!(tools.main_file(None).unwrap().ends_with(".sty"));
    // Every package can be checked when it is downloaded.
    assert!(c.packages.iter().all(|p| p.h.as_ref().map(|h| h.len() == 128).unwrap_or(false) && p.z.unwrap_or(0) > 0));
}
