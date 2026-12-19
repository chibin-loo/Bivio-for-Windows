//! The Windows build sandbox (an AppContainer), tested with plain Windows programs: what a jailed
//! program may read, write and reach, compared with the same program outside the jail.
#![cfg(windows)]

use bivio_core::procctl::{self, Jail, Spec};
use std::fs::{self, File};
use std::path::{Path, PathBuf};

struct Run {
    ok: bool,
    output: String,
}

fn run(program: &Path, args: &[&str], cwd: &Path, jail: Option<&Jail>, log: &Path) -> Run {
    let file = File::create(log).unwrap();
    let args: Vec<String> = args.iter().map(|s| s.to_string()).collect();
    let env = procctl::clean_environment(&[]);
    let mut child = procctl::spawn(&Spec { program, args: &args, cwd, env: &env, log: &file, jail, cpu_seconds: 60, memory_bytes: 1 << 30 }).expect("spawn");
    let ok = child.wait().unwrap() == 0;
    drop(file);
    Run { ok, output: fs::read_to_string(log).unwrap_or_default() }
}

fn system32(name: &str) -> PathBuf {
    PathBuf::from(std::env::var("SystemRoot").unwrap_or_else(|_| "C:\\Windows".into())).join("System32").join(name)
}

#[test]
fn a_jailed_program_reads_and_writes_only_what_it_was_given() {
    let tmp = tempfile::tempdir().unwrap();
    let inside = tmp.path().join("project");
    let out = tmp.path().join("output");
    let outside = tmp.path().join("outside");
    for d in [&inside, &out, &outside] {
        fs::create_dir_all(d).unwrap();
    }
    fs::write(inside.join("ok.txt"), "WBINSIDE").unwrap();
    fs::write(outside.join("secret.txt"), "WBSECRET").unwrap();
    let logs = tempfile::tempdir().unwrap();
    let log = logs.path().join("log.txt");
    let cmd = system32("cmd.exe");
    let jail = Jail {
        name: format!("Bivio.Test.{}", std::process::id()),
        readable: vec![inside.clone()],
        writable: vec![out.clone()],
        ..Default::default()
    };
    let secret = outside.join("secret.txt").to_string_lossy().into_owned();

    // Outside the jail, the same program reads the secret: the test means something.
    let free = run(&cmd, &["/d", "/c", "type", &secret], &inside, None, &log);
    assert!(free.ok && free.output.contains("WBSECRET"), "unjailed: {}", free.output);

    let r = run(&cmd, &["/d", "/c", "type", &secret], &inside, Some(&jail), &log);
    assert!(!r.output.contains("WBSECRET"), "the jail read a file outside its folders: {}", r.output);
    assert!(!r.ok, "reading outside should fail: {}", r.output);

    let r = run(&cmd, &["/d", "/c", "type", &inside.join("ok.txt").to_string_lossy()], &inside, Some(&jail), &log);
    assert!(r.ok && r.output.contains("WBINSIDE"), "the jail couldn't read its project: {}", r.output);

    // cmd.exe doesn't read quotes the C runtime way: these paths have no spaces, so none are needed.
    assert!(!tmp.path().to_string_lossy().contains(' '));
    let stolen = outside.join("written.txt");
    let r = run(&cmd, &["/d", "/c", &format!("echo x>{}", stolen.display())], &inside, Some(&jail), &log);
    assert!(!stolen.exists(), "the jail wrote outside its output folder: {}", r.output);

    let made = out.join("made.txt");
    let r = run(&cmd, &["/d", "/c", &format!("echo x>{}", made.display())], &inside, Some(&jail), &log);
    assert!(made.exists(), "the jail couldn't write its output folder: {}", r.output);

    let r = run(&cmd, &["/d", "/c", &format!("echo x>{}", inside.join("changed.txt").display())], &inside, Some(&jail), &log);
    assert!(!inside.join("changed.txt").exists(), "the jail wrote into its read-only project: {}", r.output);

    // The user's home folder is outside too.
    let home = PathBuf::from(std::env::var("USERPROFILE").unwrap());
    let probe = home.join(format!("bivio-jail-probe-{}.txt", std::process::id()));
    fs::write(&probe, "WBHOME").unwrap();
    let r = run(&cmd, &["/d", "/c", "type", &probe.to_string_lossy()], &inside, Some(&jail), &log);
    let _ = fs::remove_file(&probe);
    assert!(!r.output.contains("WBHOME"), "the jail read the home folder: {}", r.output);
}

#[test]
fn the_network_is_reachable_only_when_allowed() {
    let curl = system32("curl.exe");
    if !curl.exists() {
        eprintln!("skipping: no curl.exe");
        return;
    }
    let tmp = tempfile::tempdir().unwrap();
    let log = tmp.path().join("log.txt");
    let mut jail = Jail { name: format!("Bivio.TestNet.{}", std::process::id()), readable: vec![tmp.path().to_path_buf()], ..Default::default() };
    // Headers to the log (standard output): a jailed curl can't open NUL.
    let args = ["-s", "-S", "-I", "-m", "20", "https://github.com"];
    let free = run(&curl, &args, tmp.path(), None, &log);
    assert!(free.ok, "curl should work outside the jail: {}", free.output);
    let offline = run(&curl, &args, tmp.path(), Some(&jail), &log);
    assert!(!offline.ok && !offline.output.contains("HTTP/"), "a jail without network reached the network: {}", offline.output);
    assert!(offline.output.contains("curl: ("), "the offline run should fail with curl's own error: {}", offline.output);
    jail.network = true;
    let online = run(&curl, &args, tmp.path(), Some(&jail), &log);
    assert!(online.ok && online.output.contains("HTTP/"), "a jail with network couldn't reach it: {}", online.output);
}

#[test]
fn arguments_survive_quoting() {
    assert_eq!(procctl::command_line(Path::new("C:\\Program Files\\t.exe"), &["a b".into(), "x\"y".into(), "c:\\d\\".into(), "".into()]), "\"C:\\Program Files\\t.exe\" \"a b\" \"x\\\"y\" c:\\d\\ \"\"");
}

/// Tectonic's folder lookup (SHGetKnownFolderPath without KF_FLAG_DONT_VERIFY) fails in a plain
/// jail; seeing %APPDATA% exists fixes it, and still doesn't let the jail read inside it.
#[test]
fn known_folders_work_when_appdata_is_visible() {
    let exe = PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../target/debug/examples/knownfolder.exe");
    assert!(exe.exists(), "build the knownfolder example first (cargo build --example knownfolder)");
    let appdata = PathBuf::from(std::env::var("APPDATA").unwrap());
    let tmp = tempfile::tempdir().unwrap();
    let log = tmp.path().join("log.txt");
    let jail = Jail {
        name: format!("Bivio.TestKF.{}", std::process::id()),
        executables: vec![exe.clone()],
        readable: vec![tmp.path().to_path_buf()],
        visible: vec![appdata.clone()],
        ..Default::default()
    };
    let r = run(&exe, &[], tmp.path(), Some(&jail), &log);
    assert!(r.output.contains("KNOWNFOLDER RoamingAppData flag=0 hr=0x00000000"), "{}", r.output);

    let probe = appdata.join(format!("bivio-jail-probe-{}.txt", std::process::id()));
    fs::write(&probe, "WBAPPDATA").unwrap();
    let r = run(&system32("cmd.exe"), &["/d", "/c", "type", &probe.to_string_lossy()], tmp.path(), Some(&jail), &log);
    let listing = run(&system32("cmd.exe"), &["/d", "/c", "dir", "/b", &appdata.to_string_lossy()], tmp.path(), Some(&jail), &log);
    let _ = fs::remove_file(&probe);
    assert!(!r.output.contains("WBAPPDATA"), "the jail read a file in %APPDATA%: {}", r.output);
    assert!(!listing.output.contains("bivio-jail-probe"), "the jail listed %APPDATA%: {}", listing.output);
}

/// Diagnostic for TeX Live / MiKTeX in the jail (CI sets BIVIO_TEXLIVE_BIN): runs the engine's
/// --version jailed with the grants a build gets, and prints what happened.
#[test]
fn texlive_engine_starts_in_the_jail() {
    let Some(tl) = bivio_core::TexLive::find() else {
        eprintln!("skipping: no TeX Live or MiKTeX");
        return;
    };
    let tmp = tempfile::tempdir().unwrap();
    let log = tmp.path().join("log.txt");
    let pdflatex = tl.tool("pdflatex").unwrap();
    let jail = Jail {
        name: format!("Bivio.TestTL.{}", std::process::id()),
        shared_readable: std::iter::once(tl.root()).chain(tl.support_folders()).collect(),
        writable: vec![tmp.path().to_path_buf()],
        executables: vec![pdflatex.clone()],
        visible: vec![PathBuf::from(std::env::var("APPDATA").unwrap())],
        ..Default::default()
    };
    eprintln!("root {} support {:?}", tl.root().display(), tl.support_folders());
    // What sandboxed apps may do with the folders above an installation, by default.
    let mut folders: Vec<PathBuf> = vec!["C:\\".into(), "C:\\Users".into(), "C:\\Program Files".into(), PathBuf::from(std::env::var("USERPROFILE").unwrap())];
    let mut a = tl.root();
    while let Some(parent) = a.parent() {
        folders.push(parent.to_path_buf());
        a = parent.to_path_buf();
    }
    for f in folders {
        let out = std::process::Command::new("icacls").arg(&f).output().map(|o| String::from_utf8_lossy(&o.stdout).into_owned()).unwrap_or_default();
        eprintln!("ACL {}:\n{}", f.display(), out.lines().filter(|l| l.contains("APPLICATION PACKAGE") || l.contains("Users") || l.contains("Everyone")).collect::<Vec<_>>().join("\n"));
    }
    let free = run(&pdflatex, &["--version"], tmp.path(), None, &log);
    eprintln!("free: ok {} {}", free.ok, free.output.lines().next().unwrap_or(""));
    let file = File::create(&log).unwrap();
    let args = vec!["--version".to_string()];
    let env = procctl::clean_environment(&[]);
    let mut child = procctl::spawn(&Spec { program: &pdflatex, args: &args, cwd: tmp.path(), env: &env, log: &file, jail: Some(&jail), cpu_seconds: 60, memory_bytes: 1 << 30 }).expect("spawn");
    let mut code = child.wait().unwrap();
    drop(file);
    let mut output = fs::read_to_string(&log).unwrap_or_default();
    eprintln!("jailed: exit {} output: {}", procctl::describe_exit(code), output);
    if output.contains("Can't get long name for") {
        // The app's one-time step (CI runs with administrator rights, so Windows doesn't ask).
        procctl::allow_app_containers_to_read(&tl.root()).expect("the permission step");
        let file = File::create(&log).unwrap();
        let mut child = procctl::spawn(&Spec { program: &pdflatex, args: &args, cwd: tmp.path(), env: &env, log: &file, jail: Some(&jail), cpu_seconds: 60, memory_bytes: 1 << 30 }).expect("spawn");
        code = child.wait().unwrap();
        drop(file);
        output = fs::read_to_string(&log).unwrap_or_default();
        eprintln!("after allowing: exit {} output: {}", procctl::describe_exit(code), output);
    }
    assert_eq!(code, 0, "pdflatex --version failed in the jail");
}

/// What all projects share is granted once, however many projects there are, and a container and
/// its own permissions go away when it's forgotten.
#[test]
fn projects_share_one_permission_and_leave_nothing_behind() {
    let tmp = tempfile::tempdir().unwrap();
    let logs = tempfile::tempdir().unwrap();
    let log = logs.path().join("log.txt");
    let cmd = system32("cmd.exe");
    let (shared, own) = (tmp.path().join("shared"), tmp.path().join("own"));
    for d in [&shared, &own] {
        fs::create_dir_all(d).unwrap();
        fs::write(d.join("a.txt"), "WBREAD").unwrap();
    }
    let entries = |p: &Path| String::from_utf8_lossy(&std::process::Command::new("icacls").arg(p).output().unwrap().stdout).lines().filter(|l| l.contains(":(")).count();
    let prefix = format!("Bivio.TestForget.{}.", std::process::id());
    let jail = |n: &str| Jail { name: format!("{prefix}{n}"), readable: vec![own.clone()], shared_readable: vec![shared.clone()], ..Default::default() };
    let profiles = || {
        let packages = PathBuf::from(std::env::var("LOCALAPPDATA").unwrap()).join("Packages");
        fs::read_dir(packages).unwrap().flatten().filter(|e| e.file_name().to_string_lossy().to_lowercase().starts_with(&prefix.to_lowercase())).count()
    };
    let (shared_before, own_before) = (entries(&shared), entries(&own));
    for n in ["one", "two", "three"] {
        for d in [&shared, &own] {
            let r = run(&cmd, &["/d", "/c", "type", &d.join("a.txt").to_string_lossy()], &own, Some(&jail(n)), &log);
            assert!(r.ok && r.output.contains("WBREAD"), "{n} couldn't read {}: {}", d.display(), r.output);
        }
    }
    assert_eq!(entries(&shared), shared_before + 1, "the shared folder should have one permission for every project");
    assert_eq!(entries(&own), own_before + 3);
    assert_eq!(profiles(), 3);

    procctl::forget_containers(&prefix, &[own.clone()]);
    assert_eq!(profiles(), 0, "the containers should be gone");
    assert_eq!(entries(&own), own_before, "their permissions should be gone");
    // The next build makes its container again.
    let r = run(&cmd, &["/d", "/c", "type", &own.join("a.txt").to_string_lossy()], &own, Some(&jail("one")), &log);
    assert!(r.ok && r.output.contains("WBREAD"), "{}", r.output);
    procctl::forget_containers(&prefix, &[own.clone()]);
}
