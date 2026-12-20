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

#[test]
fn saving_keeps_the_files_line_endings() {
    let tmp = tempfile::tempdir().unwrap();
    let p = Project::create(&tmp.path().join("p"), Engine::Builtin).unwrap();
    let file = p.root.join("notes.tex");
    let disk = || fs::read_to_string(&file).unwrap();

    fs::write(&file, "one\r\ntwo\r\n").unwrap();
    assert_eq!(p.read_text("notes.tex").unwrap(), "one\ntwo\n");
    p.write_text("notes.tex", "one\nnew\ntwo\n", Some("one\ntwo\n")).unwrap();
    assert_eq!(disk(), "one\r\nnew\r\ntwo\r\n");

    fs::write(&file, "one\ntwo\n").unwrap();
    p.write_text("notes.tex", "one\r\nnew\r\n", None).unwrap();
    assert_eq!(disk(), "one\nnew\n");

    // A file with no line endings of its own takes the text as it comes.
    fs::write(&file, "").unwrap();
    p.write_text("notes.tex", "a\r\nb\r\n", None).unwrap();
    assert_eq!(disk(), "a\r\nb\r\n");
}

#[test]
fn saving_never_overwrites_another_programs_change() {
    let tmp = tempfile::tempdir().unwrap();
    let p = Project::create(&tmp.path().join("p"), Engine::Builtin).unwrap();
    let file = p.root.join("notes.tex");
    fs::write(&file, "start\r\n").unwrap();

    p.write_text("notes.tex", "mine\n", Some("start\n")).unwrap();
    // The version it replaced is kept.
    assert_eq!(fs::read_to_string(p.root.join(".bivio/backups/notes.tex")).unwrap(), "start\r\n");

    fs::write(&file, "theirs\r\n").unwrap();
    let refused = p.write_text("notes.tex", "mine again\n", Some("mine\n")).unwrap_err();
    assert!(refused.to_string().starts_with("DISK_CONFLICT"), "{refused}");
    assert_eq!(fs::read_to_string(&file).unwrap(), "theirs\r\n");

    // The same change on both sides, and a file that went away, are not conflicts.
    p.write_text("notes.tex", "theirs\n", Some("mine\n")).unwrap();
    fs::remove_file(&file).unwrap();
    p.write_text("notes.tex", "back\n", Some("theirs\n")).unwrap();
    assert_eq!(fs::read_to_string(&file).unwrap(), "back\n");
}

#[test]
fn changes_by_other_programs_are_noticed() {
    use bivio_core::project::changed_files;
    let tmp = tempfile::tempdir().unwrap();
    let p = Project::create(&tmp.path().join("p"), Engine::Builtin).unwrap();
    fs::write(p.root.join("refs.bib"), "one").unwrap();
    fs::write(p.root.join("old.tex"), "x").unwrap();
    let before = p.file_stamps().unwrap();
    assert!(changed_files(&before, &p.file_stamps().unwrap()).is_empty());

    fs::write(p.root.join("refs.bib"), "one two").unwrap();
    fs::create_dir(p.root.join("figures")).unwrap();
    fs::write(p.root.join("figures/plot.pdf"), "x").unwrap();
    fs::remove_file(p.root.join("old.tex")).unwrap();
    // Temporary files beside open documents, and Bivio's own data, aren't changes.
    fs::write(p.root.join("~$notes.docx"), "x").unwrap();
    fs::write(p.root.join(".main.tex.swp"), "x").unwrap();
    fs::write(p.root.join(".bivio/other.json"), "{}").unwrap();
    assert_eq!(changed_files(&before, &p.file_stamps().unwrap()), ["figures/plot.pdf", "old.tex", "refs.bib"]);

    // A folder that can't be read isn't a project whose files were all deleted.
    fs::remove_dir_all(&p.root).unwrap();
    assert!(p.file_stamps().is_err());
}

#[cfg(windows)]
#[test]
fn a_name_with_a_colon_is_refused() {
    let tmp = tempfile::tempdir().unwrap();
    let mut p = Project::create(&tmp.path().join("p"), Engine::Builtin).unwrap();
    assert!(p.create_entry("part:one.tex", false).is_err());
    assert!(p.rename_entry("main.tex", "part:one.tex").is_err());
    assert!(!p.root.join("part").exists() && p.root.join("main.tex").is_file());
}

/// The copy of the project that sandboxed builds read.
#[test]
fn the_builds_copy_follows_the_project() {
    use bivio_core::compiler::sync_mirror;
    let tmp = tempfile::tempdir().unwrap();
    let (from, to) = (tmp.path().join("p"), tmp.path().join("copy"));
    fs::create_dir(&from).unwrap();
    let set_read_only = |on: bool| {
        let mut permissions = fs::metadata(from.join("figure.txt")).unwrap().permissions();
        permissions.set_readonly(on);
        fs::set_permissions(from.join("figure.txt"), permissions).unwrap();
    };
    fs::write(from.join("main.tex"), "main").unwrap();
    fs::write(from.join("figure.txt"), "old").unwrap();
    set_read_only(true);
    sync_mirror(&from, &to).unwrap();

    // A read-only file can still be replaced, and removed, in the copy.
    set_read_only(false);
    fs::write(from.join("figure.txt"), "newer").unwrap();
    set_read_only(true);
    sync_mirror(&from, &to).unwrap();
    assert_eq!(fs::read_to_string(to.join("figure.txt")).unwrap(), "newer");
    set_read_only(false);
    fs::remove_file(from.join("figure.txt")).unwrap();
    sync_mirror(&from, &to).unwrap();
    assert!(!to.join("figure.txt").exists());
    assert!(sync_mirror(&tmp.path().join("nowhere"), &to).is_err());
}

/// A file another program has locked is left out of the copy; it doesn't stop the build.
#[cfg(windows)]
#[test]
fn a_locked_file_does_not_stop_a_build() {
    use bivio_core::compiler::sync_mirror;
    use std::os::windows::fs::OpenOptionsExt;
    let tmp = tempfile::tempdir().unwrap();
    let (from, to) = (tmp.path().join("p"), tmp.path().join("copy"));
    fs::create_dir(&from).unwrap();
    fs::write(from.join("main.tex"), "main").unwrap();
    fs::write(from.join("data.xlsx"), "old").unwrap();
    sync_mirror(&from, &to).unwrap();
    fs::write(from.join("data.xlsx"), "newer").unwrap();
    fs::write(from.join("main.tex"), "main again").unwrap();
    let held = fs::OpenOptions::new().read(true).write(true).share_mode(0).open(from.join("data.xlsx")).unwrap();
    sync_mirror(&from, &to).unwrap();
    assert_eq!(fs::read_to_string(to.join("main.tex")).unwrap(), "main again");
    assert!(!to.join("data.xlsx").exists(), "an old copy must not stand in for it");
    drop(held);
    sync_mirror(&from, &to).unwrap();
    assert_eq!(fs::read_to_string(to.join("data.xlsx")).unwrap(), "newer");
}
