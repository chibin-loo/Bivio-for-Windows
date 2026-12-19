//! Running a compiler process so that Stop, the time limit and quitting the app end it together
//! with everything it started (latexmk starts perl, which starts the engine), optionally inside
//! a sandbox.
//!
//! Windows: every run goes in a Job Object. Terminating or closing the job ends every process in
//! it; the job also caps processor time and memory and keeps the processes away from the
//! clipboard, other windows and system settings. With a [`Jail`], the process also runs in an
//! AppContainer: Windows' own sandbox, which denies every file and folder that doesn't grant the
//! container access (the user's documents, home folder, temporary folder, other drives) and,
//! without the internetClient capability, the network. The jail grants itself access only to the
//! folders it lists. See Sources/Sandbox.swift for why the boundary has to be the operating
//! system's.
//!
//! Unix: each run gets its own process group, killed as a group, with RLIMIT_CPU as the
//! processor-time cap. There is no jail on Linux (the macOS app has its own, Sandbox.swift).

use std::fs::File;
use std::io;
use std::path::{Path, PathBuf};
use std::sync::Arc;

/// A sandbox for one run: what it may read, change and run, and whether it may use the network.
#[derive(Debug, Clone, Default)]
pub struct Jail {
    /// Names the AppContainer. Runs with the same name share what was granted to it.
    ///
    /// `readable` and `writable` are granted to this container alone. `executables`, `visible` and
    /// the `shared_` folders are the same for every project, so they're granted once to all of
    /// Bivio's builds (a capability each build carries) instead of once more for each project.
    pub name: String,
    /// Folders (or files) the run may read.
    pub readable: Vec<PathBuf>,
    /// Folders the run may create, change and delete files in (and read).
    pub writable: Vec<PathBuf>,
    /// Folders every build may read: a TeX installation.
    pub shared_readable: Vec<PathBuf>,
    /// Folders every build may change: the package cache.
    pub shared_writable: Vec<PathBuf>,
    /// Programs the run may start, as files.
    pub executables: Vec<PathBuf>,
    /// Folders whose existence the run may see, but not what is in them. Windows' known-folder
    /// lookup (Tectonic's config folder, through the directories crate) checks that %APPDATA%
    /// exists and fails in a sandbox that can't.
    pub visible: Vec<PathBuf>,
    pub network: bool,
}

pub struct Spec<'a> {
    pub program: &'a Path,
    pub args: &'a [String],
    pub cwd: &'a Path,
    /// The whole environment of the run: nothing is inherited.
    pub env: &'a [(String, String)],
    /// Receives standard output and standard error.
    pub log: &'a File,
    pub jail: Option<&'a Jail>,
    pub cpu_seconds: u64,
    pub memory_bytes: u64,
}

/// Variables that change what TeX, Lua or Perl load, or turn shell escape on: never passed on.
/// (Sources/Sandbox.swift: cleanEnvironment.)
const UNSAFE_VARIABLES: &[&str] = &[
    "TEXINPUTS", "TEXMFCNF", "TEXMFHOME", "TEXMFLOCAL", "TEXMFVAR", "TEXMFCONFIG", "TEXMFSYSVAR", "TEXMFSYSCONFIG", "TEXMF", "TEXMFCACHE", "TEXFONTS",
    "BIBINPUTS", "BSTINPUTS", "LUAINPUTS", "LUA_PATH", "LUA_CPATH", "PERL5OPT", "PERL5LIB", "PERLLIB", "BASH_ENV", "ENV",
    "SHELL_ESCAPE", "SHELL_ESCAPE_COMMANDS", "OPENIN_ANY", "OPENOUT_ANY", "TECTONIC_UNTRUSTED_MODE", "TECTONIC_CACHE_DIR",
    "DYLD_INSERT_LIBRARIES", "LD_PRELOAD", "LD_LIBRARY_PATH", "MIKTEX_USERCONFIG", "MIKTEX_USERDATA", "MIKTEX_USERINSTALL",
];

/// This process's environment without [`UNSAFE_VARIABLES`], then `extra` on top.
pub fn clean_environment(extra: &[(String, String)]) -> Vec<(String, String)> {
    let mut env: Vec<(String, String)> = std::env::vars()
        .filter(|(k, _)| !UNSAFE_VARIABLES.iter().any(|u| u.eq_ignore_ascii_case(k)))
        .filter(|(k, _)| !extra.iter().any(|(e, _)| e.eq_ignore_ascii_case(k)))
        .collect();
    env.extend(extra.iter().cloned());
    env
}

/// Ends the run and everything it started; also ends them when dropped.
pub struct Guard(imp::Guard);
impl Guard {
    pub fn kill(&self) {
        self.0.kill()
    }
}

pub struct Spawned {
    pub guard: Arc<Guard>,
    process: imp::Process,
}

impl Spawned {
    /// The exit code once it has exited (0 is success), None while running.
    pub fn try_wait(&mut self) -> io::Result<Option<i64>> {
        self.process.try_wait()
    }
    pub fn wait(&mut self) -> io::Result<i64> {
        self.process.wait()
    }
}

/// An exit code in words where Windows has a well-known meaning for it.
pub fn describe_exit(code: i64) -> String {
    let known = match code as u32 {
        0xC000_0135 => " (a program library (DLL) it needs is missing or can't be read)",
        0xC000_0022 => " (access denied)",
        0xC000_0005 => " (it crashed: access violation)",
        0xC000_0142 => " (it couldn't start: DLL initialization failed)",
        0xC000_007B => " (a program library (DLL) is the wrong kind for it)",
        0xC000_0409 => " (it crashed: stack buffer overrun)",
        _ => "",
    };
    if code > 255 || code < -255 { format!("{code:#x}{known}") } else { format!("{code}{known}") }
}

/// True where [`Jail`] works (Windows).
pub const JAIL_SUPPORTED: bool = cfg!(windows);

pub fn spawn(spec: &Spec) -> io::Result<Spawned> {
    let (process, guard) = imp::spawn(spec)?;
    Ok(Spawned { guard: Arc::new(Guard(guard)), process })
}

#[cfg(windows)]
mod imp {
    use super::*;
    use std::ffi::OsStr;
    use std::os::windows::ffi::OsStrExt;
    use std::os::windows::io::AsRawHandle;
    use std::ptr::{null, null_mut};
    use windows_sys::Win32::Foundation::*;
    use windows_sys::Win32::Security::Authorization::*;
    use windows_sys::Win32::Security::Isolation::*;
    use windows_sys::Win32::Security::*;
    use windows_sys::Win32::Storage::FileSystem::{FILE_ALL_ACCESS, FILE_GENERIC_EXECUTE, FILE_GENERIC_READ};
    use windows_sys::Win32::System::JobObjects::*;
    use windows_sys::Win32::System::Threading::*;

    /// No console window flashes up for each build.
    const CREATE_NO_WINDOW: u32 = 0x0800_0000;
    const INFINITE: u32 = 0xFFFF_FFFF;

    fn wide(s: impl AsRef<OsStr>) -> Vec<u16> {
        s.as_ref().encode_wide().chain(std::iter::once(0)).collect()
    }

    fn last() -> io::Error {
        io::Error::last_os_error()
    }

    pub struct Guard {
        job: HANDLE,
    }
    unsafe impl Send for Guard {}
    unsafe impl Sync for Guard {}
    impl Guard {
        pub fn kill(&self) {
            unsafe {
                TerminateJobObject(self.job, 1);
            }
        }
    }
    impl Drop for Guard {
        fn drop(&mut self) {
            // KILL_ON_JOB_CLOSE: anything still running in the job ends here.
            unsafe {
                CloseHandle(self.job);
            }
        }
    }

    pub struct Process {
        handle: HANDLE,
    }
    unsafe impl Send for Process {}
    impl Drop for Process {
        fn drop(&mut self) {
            unsafe {
                CloseHandle(self.handle);
            }
        }
    }
    impl Process {
        fn exit_code(&self) -> io::Result<i64> {
            let mut code = 0u32;
            if unsafe { GetExitCodeProcess(self.handle, &mut code) } == 0 {
                return Err(last());
            }
            Ok(code as i64)
        }
        pub fn try_wait(&mut self) -> io::Result<Option<i64>> {
            match unsafe { WaitForSingleObject(self.handle, 0) } {
                WAIT_OBJECT_0 => self.exit_code().map(Some),
                WAIT_TIMEOUT => Ok(None),
                _ => Err(last()),
            }
        }
        pub fn wait(&mut self) -> io::Result<i64> {
            unsafe { WaitForSingleObject(self.handle, INFINITE) };
            self.exit_code()
        }
    }

    fn job(cpu_seconds: u64, memory_bytes: u64) -> io::Result<Guard> {
        unsafe {
            let job = CreateJobObjectW(null(), null());
            if job.is_null() {
                return Err(last());
            }
            let guard = Guard { job };
            let mut limits: JOBOBJECT_EXTENDED_LIMIT_INFORMATION = std::mem::zeroed();
            limits.BasicLimitInformation.LimitFlags =
                JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE | JOB_OBJECT_LIMIT_PROCESS_TIME | JOB_OBJECT_LIMIT_JOB_MEMORY | JOB_OBJECT_LIMIT_DIE_ON_UNHANDLED_EXCEPTION;
            // In 100-nanosecond units.
            limits.BasicLimitInformation.PerProcessUserTimeLimit = (cpu_seconds as i64) * 10_000_000;
            limits.JobMemoryLimit = memory_bytes as usize;
            if SetInformationJobObject(job, JobObjectExtendedLimitInformation, &limits as *const _ as *const _, std::mem::size_of_val(&limits) as u32) == 0 {
                return Err(last());
            }
            let ui = JOBOBJECT_BASIC_UI_RESTRICTIONS {
                UIRestrictionsClass: JOB_OBJECT_UILIMIT_DESKTOP
                    | JOB_OBJECT_UILIMIT_DISPLAYSETTINGS
                    | JOB_OBJECT_UILIMIT_EXITWINDOWS
                    | JOB_OBJECT_UILIMIT_GLOBALATOMS
                    | JOB_OBJECT_UILIMIT_HANDLES
                    | JOB_OBJECT_UILIMIT_READCLIPBOARD
                    | JOB_OBJECT_UILIMIT_SYSTEMPARAMETERS
                    | JOB_OBJECT_UILIMIT_WRITECLIPBOARD,
            };
            // Best effort: UI limits are hardening, not what the build depends on.
            SetInformationJobObject(job, JobObjectBasicUIRestrictions, &ui as *const _ as *const _, std::mem::size_of_val(&ui) as u32);
            Ok(guard)
        }
    }

    /// An AppContainer's SID, made on first use and found again after.
    struct Container {
        sid: PSID,
    }
    impl Drop for Container {
        fn drop(&mut self) {
            unsafe {
                FreeSid(self.sid);
            }
        }
    }
    impl Container {
        fn open(name: &str) -> io::Result<Container> {
            let n = wide(name);
            let description = wide("Sandbox for Bivio's TeX builds");
            let mut sid: PSID = null_mut();
            let hr = unsafe { CreateAppContainerProfile(n.as_ptr(), n.as_ptr(), description.as_ptr(), null(), 0, &mut sid) };
            if hr == (0x8007_0000u32 | ERROR_ALREADY_EXISTS) as i32 {
                let hr = unsafe { DeriveAppContainerSidFromAppContainerName(n.as_ptr(), &mut sid) };
                if hr < 0 {
                    return Err(io::Error::other(format!("The sandbox couldn't be found (HRESULT {hr:#x}).")));
                }
            } else if hr < 0 {
                return Err(io::Error::other(format!("The sandbox couldn't be made (HRESULT {hr:#x}).")));
            }
            Ok(Container { sid })
        }
    }

    /// The capability all of Bivio's builds carry, for what they share. Its SID comes from its name,
    /// so it is the same every time and needs no registering.
    struct SharedCapability {
        sid: PSID,
    }
    impl Drop for SharedCapability {
        fn drop(&mut self) {
            unsafe {
                LocalFree(self.sid as HLOCAL);
            }
        }
    }
    impl SharedCapability {
        fn open() -> io::Result<SharedCapability> {
            let name = wide("bivioTexBuild");
            let (mut groups, mut sids): (*mut PSID, *mut PSID) = (null_mut(), null_mut());
            let (mut group_count, mut count) = (0u32, 0u32);
            unsafe {
                if DeriveCapabilitySidsFromName(name.as_ptr(), &mut groups, &mut group_count, &mut sids, &mut count) == 0 {
                    return Err(last());
                }
                for i in 0..group_count as usize {
                    LocalFree(*groups.add(i) as HLOCAL);
                }
                LocalFree(groups as HLOCAL);
                let sid = if count > 0 { *sids } else { null_mut() };
                for i in 1..count as usize {
                    LocalFree(*sids.add(i) as HLOCAL);
                }
                LocalFree(sids as HLOCAL);
                if sid.is_null() {
                    return Err(io::Error::other("The sandbox's shared permission couldn't be made."));
                }
                Ok(SharedCapability { sid })
            }
        }
    }

    /// Takes every access entry for `sids` off a file or folder. Nothing else in its list changes.
    unsafe fn revoke(path: &Path, sids: &[PSID]) -> io::Result<()> {
        let p = wide(path);
        let mut entries: Vec<EXPLICIT_ACCESS_W> = Vec::new();
        for sid in sids.iter().copied().filter(|s| has_grant(&p, *s, 0)) {
            entries.push(EXPLICIT_ACCESS_W {
                grfAccessPermissions: 0,
                grfAccessMode: REVOKE_ACCESS,
                grfInheritance: 0,
                Trustee: TRUSTEE_W {
                    pMultipleTrustee: null_mut(),
                    MultipleTrusteeOperation: NO_MULTIPLE_TRUSTEE,
                    TrusteeForm: TRUSTEE_IS_SID,
                    TrusteeType: TRUSTEE_IS_UNKNOWN,
                    ptstrName: sid as *mut u16,
                },
            });
        }
        if entries.is_empty() {
            return Ok(());
        }
        let mut dacl: *mut ACL = null_mut();
        let mut sd: PSECURITY_DESCRIPTOR = null_mut();
        let err = GetNamedSecurityInfoW(p.as_ptr(), SE_FILE_OBJECT, DACL_SECURITY_INFORMATION, null_mut(), null_mut(), &mut dacl, null_mut(), &mut sd);
        if err != 0 {
            return Err(io::Error::from_raw_os_error(err as i32));
        }
        let mut updated: *mut ACL = null_mut();
        let mut err = SetEntriesInAclW(entries.len() as u32, entries.as_ptr(), dacl, &mut updated);
        if err == 0 {
            err = SetNamedSecurityInfoW(p.as_ptr() as *const u16, SE_FILE_OBJECT, DACL_SECURITY_INFORMATION, null_mut(), null_mut(), updated, null());
            LocalFree(updated as HLOCAL);
        }
        LocalFree(sd as HLOCAL);
        if err != 0 { Err(io::Error::from_raw_os_error(err as i32)) } else { Ok(()) }
    }

    pub fn forget_containers(prefix: &str, shared: &[PathBuf]) {
        let Some(packages) = std::env::var_os("LOCALAPPDATA").map(|l| PathBuf::from(l).join("Packages")) else { return };
        // Windows keeps a folder there for each container, with its name in lower case.
        let names: Vec<String> = std::fs::read_dir(packages)
            .into_iter()
            .flatten()
            .flatten()
            .map(|e| e.file_name().to_string_lossy().into_owned())
            .filter(|n| n.to_lowercase().starts_with(&prefix.to_lowercase()))
            .collect();
        if names.is_empty() {
            return;
        }
        let _one_at_a_time = GRANTS.lock().unwrap_or_else(|e| e.into_inner());
        let containers: Vec<Container> = names
            .iter()
            .filter_map(|n| {
                let mut sid: PSID = null_mut();
                let hr = unsafe { DeriveAppContainerSidFromAppContainerName(wide(n).as_ptr(), &mut sid) };
                (hr >= 0).then_some(Container { sid })
            })
            .collect();
        let sids: Vec<PSID> = containers.iter().map(|c| c.sid).collect();
        for path in shared.iter().filter(|p| p.exists()) {
            let _ = unsafe { revoke(path, &sids) };
        }
        for n in &names {
            unsafe { DeleteAppContainerProfile(wide(n).as_ptr()) };
        }
    }

    /// Does `path`'s access list already give `sid` at least `mask`?
    unsafe fn has_grant(path: &[u16], sid: PSID, mask: u32) -> bool {
        let mut dacl: *mut ACL = null_mut();
        let mut sd: PSECURITY_DESCRIPTOR = null_mut();
        if GetNamedSecurityInfoW(path.as_ptr(), SE_FILE_OBJECT, DACL_SECURITY_INFORMATION, null_mut(), null_mut(), &mut dacl, null_mut(), &mut sd) != 0 || dacl.is_null() {
            return false;
        }
        let mut info: ACL_SIZE_INFORMATION = std::mem::zeroed();
        let mut found = false;
        if GetAclInformation(dacl, &mut info as *mut _ as *mut _, std::mem::size_of_val(&info) as u32, AclSizeInformation) != 0 {
            for i in 0..info.AceCount {
                let mut ace: *mut core::ffi::c_void = null_mut();
                if GetAce(dacl, i, &mut ace) == 0 {
                    continue;
                }
                let allowed = ace as *const ACCESS_ALLOWED_ACE;
                if (*allowed).Header.AceType as u32 == 0 /* ACCESS_ALLOWED_ACE_TYPE */
                    && (*allowed).Mask & mask == mask
                    && EqualSid(&(*allowed).SidStart as *const u32 as PSID, sid) != 0
                {
                    found = true;
                    break;
                }
            }
        }
        LocalFree(sd as HLOCAL);
        found
    }

    /// Adds an access entry for the container to a file or folder (inherited by everything in a
    /// folder). Nothing else in the access list changes.
    fn grant(path: &Path, sid: PSID, mask: u32) -> io::Result<()> {
        grant_with(path, sid, mask, path.is_dir())
    }

    /// Only the folder's own attributes and the right to wait on it; nothing inside it.
    const SEE_ONLY: u32 = 0x0080 /* FILE_READ_ATTRIBUTES */ | 0x0010_0000 /* SYNCHRONIZE */;

    fn grant_with(path: &Path, sid: PSID, mask: u32, inherit: bool) -> io::Result<()> {
        let p = wide(path);
        unsafe {
            if has_grant(&p, sid, mask) {
                return Ok(());
            }
            let mut dacl: *mut ACL = null_mut();
            let mut sd: PSECURITY_DESCRIPTOR = null_mut();
            let err = GetNamedSecurityInfoW(p.as_ptr(), SE_FILE_OBJECT, DACL_SECURITY_INFORMATION, null_mut(), null_mut(), &mut dacl, null_mut(), &mut sd);
            if err != 0 {
                return Err(io::Error::from_raw_os_error(err as i32));
            }
            let entry = EXPLICIT_ACCESS_W {
                grfAccessPermissions: mask,
                grfAccessMode: GRANT_ACCESS,
                grfInheritance: if inherit { SUB_CONTAINERS_AND_OBJECTS_INHERIT } else { 0 },
                Trustee: TRUSTEE_W {
                    pMultipleTrustee: null_mut(),
                    MultipleTrusteeOperation: NO_MULTIPLE_TRUSTEE,
                    TrusteeForm: TRUSTEE_IS_SID,
                    TrusteeType: TRUSTEE_IS_UNKNOWN,
                    ptstrName: sid as *mut u16,
                },
            };
            let mut updated: *mut ACL = null_mut();
            let err = SetEntriesInAclW(1, &entry, dacl, &mut updated);
            if err != 0 {
                LocalFree(sd as HLOCAL);
                return Err(io::Error::from_raw_os_error(err as i32));
            }
            let err = SetNamedSecurityInfoW(p.as_ptr() as *const u16, SE_FILE_OBJECT, DACL_SECURITY_INFORMATION, null_mut(), null_mut(), updated, null());
            LocalFree(updated as HLOCAL);
            LocalFree(sd as HLOCAL);
            if err != 0 {
                return Err(io::Error::from_raw_os_error(err as i32));
            }
        }
        Ok(())
    }

    /// One argument as the Microsoft C runtime reads it back.
    fn quote(arg: &str, out: &mut String) {
        if !arg.is_empty() && !arg.contains([' ', '\t', '\n', '\u{b}', '"']) {
            out.push_str(arg);
            return;
        }
        out.push('"');
        let mut backslashes = 0;
        for c in arg.chars() {
            match c {
                '\\' => backslashes += 1,
                '"' => {
                    out.extend(std::iter::repeat('\\').take(backslashes * 2 + 1));
                    out.push('"');
                    backslashes = 0;
                }
                _ => {
                    out.extend(std::iter::repeat('\\').take(backslashes));
                    out.push(c);
                    backslashes = 0;
                }
            }
        }
        out.extend(std::iter::repeat('\\').take(backslashes * 2));
        out.push('"');
    }

    pub fn command_line(program: &Path, args: &[String]) -> String {
        let mut line = String::new();
        quote(&program.to_string_lossy(), &mut line);
        for a in args {
            line.push(' ');
            quote(a, &mut line);
        }
        line
    }

    fn environment_block(env: &[(String, String)]) -> Vec<u16> {
        let mut vars: Vec<&(String, String)> = env.iter().collect();
        vars.sort_by_key(|(k, _)| k.to_uppercase());
        let mut block: Vec<u16> = Vec::new();
        for (k, v) in vars {
            block.extend(OsStr::new(&format!("{k}={v}")).encode_wide());
            block.push(0);
        }
        if block.is_empty() {
            block.push(0);
        }
        block.push(0);
        block
    }

    /// Changing an access list is read, modify, write: two at once on the same folder (the
    /// package cache, %APPDATA%) lose one of the changes. One at a time.
    static GRANTS: std::sync::Mutex<()> = std::sync::Mutex::new(());

    pub fn spawn(spec: &Spec) -> io::Result<(Process, Guard)> {
        let guard = job(spec.cpu_seconds, spec.memory_bytes)?;
        // The jail's grants and capability live until the process has been created.
        let container = match spec.jail {
            Some(j) => {
                let _one_at_a_time = GRANTS.lock().unwrap_or_else(|e| e.into_inner());
                let c = Container::open(&j.name)?;
                let shared = SharedCapability::open()?;
                // Read grants are best effort: a folder the user may not change (an installation
                // in Program Files) is often readable by every app container already, and a
                // grant that fails only leaves the jail with less. Write grants are to Bivio's
                // own folders and must work.
                let readable = j.readable.iter().map(|p| (p, c.sid)).chain(j.executables.iter().chain(&j.shared_readable).map(|p| (p, shared.sid)));
                for (p, sid) in readable {
                    let _ = grant(p, sid, FILE_GENERIC_READ | FILE_GENERIC_EXECUTE);
                }
                for p in &j.visible {
                    let _ = grant_with(p, shared.sid, SEE_ONLY, false);
                }
                for (p, sid) in j.writable.iter().map(|p| (p, c.sid)).chain(j.shared_writable.iter().map(|p| (p, shared.sid))) {
                    grant(p, sid, FILE_ALL_ACCESS).map_err(|e| io::Error::new(e.kind(), format!("Bivio's build sandbox couldn't be given its folder {}: {e}", p.display())))?;
                }
                Some((c, shared))
            }
            None => None,
        };
        let mut internet = [0u8; SECURITY_MAX_SID_SIZE as usize];
        let mut capabilities: Vec<SID_AND_ATTRIBUTES> = Vec::new();
        if let Some((_, shared)) = &container {
            capabilities.push(SID_AND_ATTRIBUTES { Sid: shared.sid, Attributes: 4 /* SE_GROUP_ENABLED */ });
        }
        if spec.jail.map(|j| j.network).unwrap_or(false) {
            let mut size = internet.len() as u32;
            if unsafe { CreateWellKnownSid(WinCapabilityInternetClientSid, null_mut(), internet.as_mut_ptr() as PSID, &mut size) } == 0 {
                return Err(last());
            }
            capabilities.push(SID_AND_ATTRIBUTES { Sid: internet.as_mut_ptr() as PSID, Attributes: 4 /* SE_GROUP_ENABLED */ });
        }
        let security = container.as_ref().map(|(c, _)| SECURITY_CAPABILITIES {
            AppContainerSid: c.sid,
            Capabilities: if capabilities.is_empty() { null_mut() } else { capabilities.as_mut_ptr() },
            CapabilityCount: capabilities.len() as u32,
            Reserved: 0,
        });

        let log = spec.log.as_raw_handle() as HANDLE;
        let handles = [log];
        unsafe {
            // Only the log is inherited, and only by this child.
            if SetHandleInformation(log, HANDLE_FLAG_INHERIT, HANDLE_FLAG_INHERIT) == 0 {
                return Err(last());
            }
            let count = if security.is_some() { 2 } else { 1 };
            let mut size = 0usize;
            InitializeProcThreadAttributeList(null_mut(), count, 0, &mut size);
            let mut buffer = vec![0u8; size];
            let list = buffer.as_mut_ptr() as LPPROC_THREAD_ATTRIBUTE_LIST;
            if InitializeProcThreadAttributeList(list, count, 0, &mut size) == 0 {
                return Err(last());
            }
            struct ListGuard(LPPROC_THREAD_ATTRIBUTE_LIST);
            impl Drop for ListGuard {
                fn drop(&mut self) {
                    unsafe { DeleteProcThreadAttributeList(self.0) }
                }
            }
            let _list = ListGuard(list);
            if UpdateProcThreadAttribute(list, 0, PROC_THREAD_ATTRIBUTE_HANDLE_LIST as usize, handles.as_ptr() as *const _, std::mem::size_of_val(&handles), null_mut(), null()) == 0 {
                return Err(last());
            }
            if let Some(sc) = security.as_ref() {
                if UpdateProcThreadAttribute(list, 0, PROC_THREAD_ATTRIBUTE_SECURITY_CAPABILITIES as usize, sc as *const _ as *const _, std::mem::size_of::<SECURITY_CAPABILITIES>(), null_mut(), null()) == 0 {
                    return Err(last());
                }
            }
            let mut si: STARTUPINFOEXW = std::mem::zeroed();
            si.StartupInfo.cb = std::mem::size_of::<STARTUPINFOEXW>() as u32;
            si.StartupInfo.dwFlags = STARTF_USESTDHANDLES;
            si.StartupInfo.hStdInput = null_mut();
            si.StartupInfo.hStdOutput = log;
            si.StartupInfo.hStdError = log;
            si.lpAttributeList = list;
            let app = wide(spec.program);
            let mut line = wide(command_line(spec.program, spec.args));
            let env = environment_block(spec.env);
            let cwd = wide(spec.cwd);
            let mut pi: PROCESS_INFORMATION = std::mem::zeroed();
            let created = CreateProcessW(
                app.as_ptr(),
                line.as_mut_ptr(),
                null(),
                null(),
                1,
                EXTENDED_STARTUPINFO_PRESENT | CREATE_SUSPENDED | CREATE_UNICODE_ENVIRONMENT | CREATE_NO_WINDOW,
                env.as_ptr() as *const _,
                cwd.as_ptr(),
                &si.StartupInfo,
                &mut pi,
            );
            let error = last();
            SetHandleInformation(log, HANDLE_FLAG_INHERIT, 0);
            if created == 0 {
                return Err(error);
            }
            let process = Process { handle: pi.hProcess };
            // In the job before it runs a single instruction, so nothing it starts escapes.
            if AssignProcessToJobObject(guard.job, pi.hProcess) == 0 {
                let e = last();
                TerminateProcess(pi.hProcess, 1);
                CloseHandle(pi.hThread);
                return Err(e);
            }
            ResumeThread(pi.hThread);
            CloseHandle(pi.hThread);
            drop(container);
            Ok((process, guard))
        }
    }
}

#[cfg(unix)]
mod imp {
    use super::*;
    use std::os::unix::process::CommandExt;
    use std::process::{Child, Command, Stdio};

    pub struct Guard {
        pgid: i32,
    }
    impl Guard {
        pub fn kill(&self) {
            unsafe {
                libc::kill(-self.pgid, libc::SIGKILL);
            }
        }
    }
    impl Drop for Guard {
        fn drop(&mut self) {
            self.kill();
        }
    }

    pub struct Process(Child);
    impl Process {
        pub fn try_wait(&mut self) -> io::Result<Option<i64>> {
            Ok(self.0.try_wait()?.map(code))
        }
        pub fn wait(&mut self) -> io::Result<i64> {
            Ok(code(self.0.wait()?))
        }
    }
    /// The exit code, or minus the signal that ended the process.
    fn code(s: std::process::ExitStatus) -> i64 {
        use std::os::unix::process::ExitStatusExt;
        s.code().map(|c| c as i64).unwrap_or_else(|| -(s.signal().unwrap_or(0) as i64))
    }

    pub fn spawn(spec: &Spec) -> io::Result<(Process, Guard)> {
        if spec.jail.is_some() {
            return Err(io::Error::new(io::ErrorKind::Unsupported, "There is no build sandbox on this system."));
        }
        let mut cmd = Command::new(spec.program);
        cmd.args(spec.args)
            .current_dir(spec.cwd)
            .env_clear()
            .envs(spec.env.iter().map(|(k, v)| (k, v)))
            .stdin(Stdio::null())
            .stdout(Stdio::from(spec.log.try_clone()?))
            .stderr(Stdio::from(spec.log.try_clone()?))
            .process_group(0);
        let cpu = spec.cpu_seconds;
        unsafe {
            cmd.pre_exec(move || {
                let lim = libc::rlimit { rlim_cur: cpu as libc::rlim_t, rlim_max: (cpu + 5) as libc::rlim_t };
                libc::setrlimit(libc::RLIMIT_CPU, &lim);
                Ok(())
            });
        }
        let child = cmd.spawn()?;
        let pgid = child.id() as i32;
        Ok((Process(child), Guard { pgid }))
    }
}

#[cfg(windows)]
pub use imp::command_line;

/// Removes the containers whose names start with `prefix`, with any permissions they were given on
/// the `shared` files and folders. Windows keeps a container for each project ever built until it
/// is told not to; the next build makes its own again. Not while a build runs.
pub fn forget_containers(prefix: &str, shared: &[PathBuf]) {
    #[cfg(windows)]
    imp::forget_containers(prefix, shared);
    #[cfg(not(windows))]
    let _ = (prefix, shared);
}

/// Lets every app container read `tree` (inherited by everything in it) and see the names in each
/// folder above it, as Windows does for Program Files. TeX Live's path library has to list the
/// folders down to its installation, starting at the drive root, which app containers can't by
/// default. Runs icacls with administrator rights, so Windows asks the user to approve it.
#[cfg(windows)]
pub fn allow_app_containers_to_read(tree: &Path) -> io::Result<()> {
    use std::os::windows::ffi::OsStrExt;
    use windows_sys::Win32::Foundation::{CloseHandle, GetLastError, ERROR_CANCELLED};
    use windows_sys::Win32::System::Threading::{GetExitCodeProcess, WaitForSingleObject};
    use windows_sys::Win32::UI::Shell::{ShellExecuteExW, SEE_MASK_NOASYNC, SEE_MASK_NOCLOSEPROCESS, SHELLEXECUTEINFOW};
    // PowerShell, given as -EncodedCommand, so no path can change the command.
    let quote = |p: &Path| format!("'{}'", p.to_string_lossy().replace('\'', "''"));
    let mut script = String::from("$ErrorActionPreference = 'Stop'\n");
    script += &format!("icacls {} /grant '*S-1-15-2-1:(OI)(CI)(RX)' /C /Q | Out-Null\nif ($LASTEXITCODE -ne 0) {{ exit $LASTEXITCODE }}\n", quote(tree));
    for folder in tree.ancestors().skip(1) {
        script += &format!("icacls {} /grant '*S-1-15-2-1:(RX)' /Q | Out-Null\nif ($LASTEXITCODE -ne 0) {{ exit $LASTEXITCODE }}\n", quote(folder));
    }
    let utf16: Vec<u8> = script.encode_utf16().flat_map(|u| u.to_le_bytes()).collect();
    let parameters = format!("-NoProfile -NonInteractive -ExecutionPolicy Bypass -WindowStyle Hidden -EncodedCommand {}", base64(&utf16));
    let wide = |s: &str| std::ffi::OsStr::new(s).encode_wide().chain(std::iter::once(0)).collect::<Vec<u16>>();
    let (verb, file, params) = (wide("runas"), wide("powershell.exe"), wide(&parameters));
    let mut info: SHELLEXECUTEINFOW = unsafe { std::mem::zeroed() };
    info.cbSize = std::mem::size_of::<SHELLEXECUTEINFOW>() as u32;
    info.fMask = SEE_MASK_NOCLOSEPROCESS | SEE_MASK_NOASYNC;
    info.lpVerb = verb.as_ptr();
    info.lpFile = file.as_ptr();
    info.lpParameters = params.as_ptr();
    info.nShow = 0;
    unsafe {
        if ShellExecuteExW(&mut info) == 0 {
            if GetLastError() == ERROR_CANCELLED {
                return Err(io::Error::new(io::ErrorKind::PermissionDenied, "Windows didn't get approval, so nothing was changed."));
            }
            return Err(io::Error::last_os_error());
        }
        if info.hProcess.is_null() {
            return Err(io::Error::other("The permission step didn't start."));
        }
        WaitForSingleObject(info.hProcess, 0xFFFF_FFFF);
        let mut code = 1u32;
        GetExitCodeProcess(info.hProcess, &mut code);
        CloseHandle(info.hProcess);
        if code != 0 {
            return Err(io::Error::other(format!("Changing the permissions failed (icacls exit code {code}).")));
        }
    }
    Ok(())
}

#[cfg(windows)]
fn base64(bytes: &[u8]) -> String {
    const T: &[u8; 64] = b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    let mut out = String::with_capacity(bytes.len().div_ceil(3) * 4);
    for c in bytes.chunks(3) {
        let n = (c[0] as u32) << 16 | (*c.get(1).unwrap_or(&0) as u32) << 8 | *c.get(2).unwrap_or(&0) as u32;
        for i in 0..4 {
            out.push(if i <= c.len() { T[(n >> (18 - 6 * i) & 63) as usize] as char } else { '=' });
        }
    }
    out
}
