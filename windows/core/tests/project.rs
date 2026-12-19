use bivio_core::{Engine, Project};
use std::fs;

#[test]
fn rename_move_and_duplicate_keep_the_main_document() {
    let tmp = tempfile::tempdir().unwrap();
    let root = tmp.path().join("p");
    let mut p = Project::create(&root, Engine::Builtin).unwrap();
    p.create_entry("chapters", true).unwrap();
    p.create_entry("chapters/one.tex", false).unwrap();

    // Renaming the main document: it stays the main document.
    p.rename_entry("main.tex", "thesis.tex").unwrap();
    assert_eq!(p.relative(p.main.as_ref().unwrap()), "thesis.tex");
    assert!(fs::read_to_string(root.join(".bivio/project.json")).unwrap().contains("\"main\": \"thesis.tex\""));

    // Moving it into a folder, then renaming the folder: it follows.
    p.rename_entry("thesis.tex", "chapters/thesis.tex").unwrap();
    p.rename_entry("chapters", "parts").unwrap();
    assert_eq!(p.relative(p.main.as_ref().unwrap()), "parts/thesis.tex");
    assert!(root.join("parts/one.tex").is_file());

    // Refusals: a name that's taken, a folder into itself, outside the project, project data.
    assert!(p.rename_entry("parts/one.tex", "parts/thesis.tex").is_err());
    assert!(p.rename_entry("parts", "parts/inner").is_err());
    assert!(p.rename_entry("parts/one.tex", "../one.tex").is_err());
    assert!(p.rename_entry("parts/one.tex", ".bivio/one.tex").is_err());
    // A change of case only is allowed.
    p.rename_entry("parts/one.tex", "parts/One.tex").unwrap();
    assert!(root.join("parts/One.tex").is_file());

    let copy = p.duplicate("parts/One.tex").unwrap();
    assert_eq!(copy, "parts/One copy.tex");
    assert_eq!(p.duplicate("parts/One.tex").unwrap(), "parts/One copy 2.tex");
    assert!(p.duplicate("parts").is_err());

    let parts = p.root.join("parts");
    p.forget(&parts);
    assert!(p.main.is_none());
}
