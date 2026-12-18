//! Running a compiler process so that Stop, the time limit and quitting the app end it together
//! with everything it started (latexmk starts perl, which starts the engine).
//!
//! Windows: each run goes in a Job Object. Closing or terminating the job ends every process in
//! it; the job also caps processor time and memory and keeps the processes away from the
//! clipboard, other windows and system settings. A Job Object is not a file sandbox: it does not
//! stop TeX reading or writing files the user can. See windows/PORTING.md (Sandbox).
//!
//! Unix: each run gets its own process group, killed as a group, with RLIMIT_CPU as the
//! processor-time cap.

use std::io;
use std::process::{Child, Command};

#[cfg(windows)]
mod imp {
    use super::*;
    use std::os::windows::io::AsRawHandle;
    use std::os::windows::process::CommandExt;
    use windows_sys::Win32::Foundation::{CloseHandle, HANDLE};
    use windows_sys::Win32::System::JobObjects::*;

    /// No console window flashes up for each build.
    const CREATE_NO_WINDOW: u32 = 0x0800_0000;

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

    pub fn prepare(cmd: &mut Command, _cpu_seconds: u64) {
        cmd.creation_flags(CREATE_NO_WINDOW);
    }

    pub fn adopt(child: &Child, cpu_seconds: u64, memory_bytes: u64) -> io::Result<Guard> {
        unsafe {
            let job = CreateJobObjectW(std::ptr::null(), std::ptr::null());
            if job.is_null() {
                return Err(io::Error::last_os_error());
            }
            let guard = Guard { job };
            let mut limits: JOBOBJECT_EXTENDED_LIMIT_INFORMATION = std::mem::zeroed();
            limits.BasicLimitInformation.LimitFlags =
                JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE | JOB_OBJECT_LIMIT_PROCESS_TIME | JOB_OBJECT_LIMIT_JOB_MEMORY | JOB_OBJECT_LIMIT_DIE_ON_UNHANDLED_EXCEPTION;
            // In 100-nanosecond units.
            limits.BasicLimitInformation.PerProcessUserTimeLimit = (cpu_seconds as i64) * 10_000_000;
            limits.JobMemoryLimit = memory_bytes as usize;
            if SetInformationJobObject(
                job,
                JobObjectExtendedLimitInformation,
                &limits as *const _ as *const _,
                std::mem::size_of::<JOBOBJECT_EXTENDED_LIMIT_INFORMATION>() as u32,
            ) == 0
            {
                return Err(io::Error::last_os_error());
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
            SetInformationJobObject(
                job,
                JobObjectBasicUIRestrictions,
                &ui as *const _ as *const _,
                std::mem::size_of::<JOBOBJECT_BASIC_UI_RESTRICTIONS>() as u32,
            );
            if AssignProcessToJobObject(job, child.as_raw_handle() as HANDLE) == 0 {
                return Err(io::Error::last_os_error());
            }
            Ok(guard)
        }
    }
}

#[cfg(unix)]
mod imp {
    use super::*;
    use std::os::unix::process::CommandExt;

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

    pub fn prepare(cmd: &mut Command, cpu_seconds: u64) {
        cmd.process_group(0);
        unsafe {
            cmd.pre_exec(move || {
                let lim = libc::rlimit { rlim_cur: cpu_seconds as libc::rlim_t, rlim_max: (cpu_seconds + 5) as libc::rlim_t };
                libc::setrlimit(libc::RLIMIT_CPU, &lim);
                Ok(())
            });
        }
    }

    pub fn adopt(child: &Child, _cpu_seconds: u64, _memory_bytes: u64) -> io::Result<Guard> {
        Ok(Guard { pgid: child.id() as i32 })
    }
}

pub use imp::Guard;

/// Sets up `cmd` before spawning (no console window; own process group; processor limit).
pub fn prepare(cmd: &mut Command, cpu_seconds: u64) {
    imp::prepare(cmd, cpu_seconds)
}

/// Puts a freshly spawned child under control. Dropping the guard ends the child and everything
/// it started.
pub fn adopt(child: &Child, cpu_seconds: u64, memory_bytes: u64) -> io::Result<Guard> {
    imp::adopt(child, cpu_seconds, memory_bytes)
}
