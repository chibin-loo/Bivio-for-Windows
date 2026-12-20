//! The parts of Bivio that don't depend on a windowing toolkit, ported from the macOS app's
//! Swift sources so the Windows (and Linux) app can share them.

pub mod compiler;
pub mod diagnostics;
pub mod installer;
pub mod procctl;
pub mod packages;
pub mod pdfimport;
pub mod project;
pub mod reasons;
pub mod symbols;
pub mod synctex;

pub use compiler::{BuildFolders, BuildRequest, BuildResult, CancelHandle, Compiler, Engine, TexLive};
pub use project::{FileEntry, Project};

/// Copies a folder tree (used to seed Tectonic's cache and to copy the sample project).
pub fn copy_tree(from: &std::path::Path, to: &std::path::Path) -> std::io::Result<()> {
    std::fs::create_dir_all(to)?;
    for entry in std::fs::read_dir(from)? {
        let entry = entry?;
        let ft = entry.file_type()?;
        let dest = to.join(entry.file_name());
        if ft.is_dir() {
            copy_tree(&entry.path(), &dest)?;
        } else if ft.is_file() {
            std::fs::copy(entry.path(), dest)?;
        }
    }
    Ok(())
}
