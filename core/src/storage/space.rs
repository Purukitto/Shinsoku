//! Free and total space on the drive that holds a folder.

use std::io;
use std::path::Path;

/// Bytes on one drive. `free` is what this user may still write, which can be
/// less than the drive's unused space (a quota, or blocks kept for the system).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct DriveSpace {
    pub free: u64,
    pub total: u64,
}

/// Space on the drive holding `path`. A folder not made yet counts as the
/// nearest one above it that exists. `None` when the system can't say.
pub fn disk_space(path: &Path) -> Option<DriveSpace> {
    let existing = path.ancestors().find(|p| p.exists())?;
    query(existing).ok()
}

#[cfg(windows)]
fn query(path: &Path) -> io::Result<DriveSpace> {
    use std::os::windows::ffi::OsStrExt;
    use windows_sys::Win32::Storage::FileSystem::GetDiskFreeSpaceExW;

    let wide: Vec<u16> = path.as_os_str().encode_wide().chain([0]).collect();
    let (mut free, mut total, mut unused) = (0u64, 0u64, 0u64);
    // SAFETY: `wide` is NUL-terminated and outlives the call; the three
    // out-pointers point at live u64s.
    let ok = unsafe { GetDiskFreeSpaceExW(wide.as_ptr(), &mut free, &mut total, &mut unused) };
    if ok == 0 {
        return Err(io::Error::last_os_error());
    }
    Ok(DriveSpace { free, total })
}

#[cfg(unix)]
// the field types differ between targets; on some they are already u64
#[allow(clippy::unnecessary_cast)]
fn query(path: &Path) -> io::Result<DriveSpace> {
    use std::ffi::CString;
    use std::os::unix::ffi::OsStrExt;

    let c = CString::new(path.as_os_str().as_bytes())?;
    // SAFETY: an all-zero statvfs is a valid value for the call to fill in.
    let mut st: libc::statvfs = unsafe { std::mem::zeroed() };
    // SAFETY: `c` is a NUL-terminated path and `st` a live out-parameter.
    if unsafe { libc::statvfs(c.as_ptr(), &mut st) } != 0 {
        return Err(io::Error::last_os_error());
    }
    let block = st.f_frsize as u64;
    Ok(DriveSpace {
        free: (st.f_bavail as u64).saturating_mul(block),
        total: (st.f_blocks as u64).saturating_mul(block),
    })
}

#[cfg(not(any(windows, unix)))]
fn query(_path: &Path) -> io::Result<DriveSpace> {
    Err(io::Error::new(
        io::ErrorKind::Unsupported,
        "free space is not known on this system",
    ))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn reports_the_drive_holding_a_folder() {
        let space = disk_space(&std::env::temp_dir()).expect("temp folder's drive");
        assert!(space.total > 0);
        assert!(space.free <= space.total);
    }

    #[test]
    fn a_folder_not_made_yet_reports_its_parent_drive() {
        let tmp = std::env::temp_dir();
        let missing = tmp.join("shinsoku-no-such-folder").join("deeper");
        assert!(!missing.exists());
        let space = disk_space(&missing).expect("parent's drive");
        assert_eq!(space.total, disk_space(&tmp).unwrap().total);
    }
}
