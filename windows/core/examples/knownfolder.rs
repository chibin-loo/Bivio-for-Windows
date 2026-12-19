//! Diagnostic: what SHGetKnownFolderPath (used by Tectonic, through the directories crate)
//! returns in the current process. Run inside the build sandbox by tests/jail.rs.
fn main() {
    #[cfg(windows)]
    unsafe {
        use windows_sys::Win32::UI::Shell::*;
        let folders = [("RoamingAppData", FOLDERID_RoamingAppData), ("LocalAppData", FOLDERID_LocalAppData), ("Profile", FOLDERID_Profile)];
        for (name, id) in folders {
            for flag in [KF_FLAG_DONT_VERIFY as u32, 0u32] {
                let mut path: *mut u16 = std::ptr::null_mut();
                let hr = SHGetKnownFolderPath(&id, flag as _, std::ptr::null_mut(), &mut path);
                let text = if hr >= 0 {
                    let mut n = 0;
                    while *path.add(n) != 0 {
                        n += 1;
                    }
                    String::from_utf16_lossy(std::slice::from_raw_parts(path, n))
                } else {
                    String::new()
                };
                println!("KNOWNFOLDER {name} flag={flag} hr={hr:#010x} path={text}");
                windows_sys::Win32::System::Com::CoTaskMemFree(path as _);
            }
        }
    }
}
