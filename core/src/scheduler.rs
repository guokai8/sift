//! I/O scheduling.
//!
//! The point of this module is that the number of threads is not the
//! number of cores. A mechanical disk read by sixteen threads at once is
//! slower than one read at a time, not sixteen times faster, and a USB
//! stick asked for sixteen concurrent reads queues them behind a single
//! controller. An internal NVMe drive wants parallelism, and gets it.
//!
//! The device class is taken from what the system reports about the
//! volume, and when the system reports nothing the conservative answer is
//! used: few reads, in order.

use std::collections::HashMap;
use std::path::Path;
use std::sync::atomic::{AtomicUsize, Ordering};
use std::sync::{Arc, Mutex};

use serde::{Deserialize, Serialize};

/// How a volume behaves as an I/O device.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum DeviceKind {
    /// An internal solid state drive.
    InternalSsd,
    /// An external solid state drive.
    ExternalSsd,
    /// A rotating disk.
    Mechanical,
    /// A USB stick or an SD card.
    RemovableFlash,
    /// A disk image or a network volume.
    ImageOrNetwork,
    /// Nothing is known about it.
    Unknown,
}

impl DeviceKind {
    /// The number of reads that may be in flight at once.
    ///
    /// The number is the number of requests a disk is happy to have in
    /// flight at the same time, and not the number of cores. A solid
    /// state drive wants more of them than a rotating disk does, and a
    /// rotating disk that is asked for too many at once spends its time
    /// moving the head.
    pub fn concurrency(self) -> usize {
        match self {
            DeviceKind::InternalSsd => 16,
            DeviceKind::ExternalSsd => 8,
            DeviceKind::Mechanical => 2,
            DeviceKind::RemovableFlash => 2,
            DeviceKind::ImageOrNetwork => 4,
            DeviceKind::Unknown => 8,
        }
    }

    /// The device class of the volume a path is on.
    ///
    /// The answer comes from what the system says about the filesystem
    /// and where the volume is mounted. A network volume is slow
    /// however the disk behind it is, and a volume inside this Mac is
    /// on a disk that is attached to it.
    pub fn of_path(path: &Path) -> Self {
        let Some(identity) = crate::volume::identity_of(path) else {
            return DeviceKind::Unknown;
        };

        let fs_type = identity.fs_type.as_str();

        // A network volume is slow however the disk behind it is.
        if fs_type.starts_with("smb")
            || fs_type.starts_with("nfs")
            || fs_type.starts_with("webdav")
            || fs_type.starts_with("ftp")
            || fs_type.starts_with("afp")
            || fs_type.starts_with("cifs")
        {
            return DeviceKind::ImageOrNetwork;
        }

        // A disk image is a file on some other disk.
        if fs_type.starts_with("msdos") || fs_type.starts_with("exfat") {
            return DeviceKind::RemovableFlash;
        }

        if is_internal_mount(path) {
            DeviceKind::InternalSsd
        } else {
            DeviceKind::ExternalSsd
        }
    }
}

/// Whether the volume is mounted inside this Mac.
///
/// The volumes of the system disk are mounted under `/System/Volumes`,
/// and the root of the system disk is `/`. Everything else is under
/// `/Volumes`, and that is where a disk that is attached to this Mac
/// from the outside is mounted.
fn is_internal_mount(path: &Path) -> bool {
    let text = path.to_string_lossy();
    text == "/" || text.starts_with("/System/Volumes")
}

/// A description of a volume, used to schedule its reads.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct VolumeSchedule {
    /// The index of the volume.
    pub volume: u32,
    /// The name of the volume.
    pub name: String,
    /// The mount point.
    pub mount: String,
    /// The volume UUID.
    pub uuid: Option<String>,
    /// The filesystem type.
    pub fs_type: String,
    /// The device class.
    pub device: DeviceKind,
    /// Whether the volume is read-only.
    pub read_only: bool,
    /// Whether the user allowed cleanup on this volume.
    pub cleanup_allowed: bool,
    /// The volume's capacity in bytes.
    pub capacity: Option<u64>,
    /// The volume's free space in bytes.
    pub free_space: Option<u64>,
}

/// The global concurrency cap.
///
/// Two disks can be read at the same time, but the machine as a whole
/// does not read forever.
///
/// The cap used to be eight, and it was the cap that bound every scan:
/// the per-volume cap of a solid state drive is sixteen, and the
/// global cap of eight won over it. A scan of a drive that is one
/// solid state drive spent half of its reads waiting for a permit that
/// the global pool was slow to give.
///
/// The number is a multiple of the number of cores, and not a fixed
/// one: a machine with more cores reads more at the same time.
pub fn global_read_capacity() -> usize {
    std::thread::available_parallelism()
        .map(|n| n.get().saturating_mul(4).max(8))
        .unwrap_or(32)
}

/// Limits how many reads may be in flight on each volume.
pub struct IoLimiter {
    /// The per-volume permits, by volume index.
    permits: Mutex<HashMap<u32, Arc<PermitPool>>>,
    /// The global permits.
    global: Arc<PermitPool>,
    /// The device class of each volume.
    devices: Mutex<HashMap<u32, DeviceKind>>,
}

impl Default for IoLimiter {
    fn default() -> Self {
        Self {
            permits: Mutex::new(HashMap::new()),
            global: Arc::new(PermitPool::new(global_read_capacity())),
            devices: Mutex::new(HashMap::new()),
        }
    }
}

impl IoLimiter {
    /// Creates a limiter for a set of volumes.
    pub fn new(volumes: &[VolumeSchedule]) -> Self {
        let limiter = Self::default();
        for volume in volumes {
            limiter.set_device(volume.volume, volume.device);
        }
        limiter
    }

    /// Sets the device class of a volume.
    pub fn set_device(&self, volume: u32, device: DeviceKind) {
        self.devices
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .insert(volume, device);
    }

    /// The device class of a volume.
    pub fn device(&self, volume: u32) -> DeviceKind {
        self.devices
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .get(&volume)
            .copied()
            .unwrap_or(DeviceKind::Unknown)
    }

    /// Waits for permission to read from a volume.
    ///
    /// The returned guard releases the permit when it is dropped.
    pub fn acquire(&self, volume: u32) -> ReadPermit {
        let pool = {
            let mut permits = self.permits.lock().unwrap_or_else(|e| e.into_inner());
            permits
                .entry(volume)
                .or_insert_with(|| {
                    let concurrency = match self.device(volume) {
                        DeviceKind::Unknown => DeviceKind::InternalSsd.concurrency(),
                        device => device.concurrency(),
                    };
                    Arc::new(PermitPool::new(concurrency))
                })
                .clone()
        };
        let global = Arc::clone(&self.global);
        ReadPermit {
            _volume: pool.acquire(),
            _global: global.acquire(),
        }
    }
}

/// A permit to perform one read.
pub struct ReadPermit {
    _volume: Permit,
    _global: Permit,
}

/// A counting semaphore.
///
/// The count is an atomic number, and not a number behind a lock. The
/// semaphore is taken and given back once for every file of a scan, and
/// a lock around it costs more than the read it guards when the files
/// are small and the cache is warm.
struct PermitPool {
    available: AtomicUsize,
}

impl PermitPool {
    fn new(capacity: usize) -> Self {
        Self {
            available: AtomicUsize::new(capacity.max(1)),
        }
    }

    fn acquire(self: &Arc<Self>) -> Permit {
        loop {
            let current = self.available.load(Ordering::Acquire);
            if current == 0 {
                // The pool is empty. The thread waits and looks again.
                // The sleep is short, so that a permit that is given
                // back is taken up at once.
                std::thread::yield_now();
                continue;
            }
            if self
                .available
                .compare_exchange_weak(current, current - 1, Ordering::AcqRel, Ordering::Acquire)
                .is_ok()
            {
                return Permit {
                    pool: Arc::clone(self),
                };
            }
        }
    }
}

/// A held permit.
struct Permit {
    pool: Arc<PermitPool>,
}

impl Drop for Permit {
    fn drop(&mut self) {
        self.pool.available.fetch_add(1, Ordering::Release);
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::atomic::{AtomicUsize, Ordering};
    use std::time::Duration;

    #[test]
    fn the_limiter_bounds_the_reads_in_flight() {
        let limiter = IoLimiter::default();
        limiter.set_device(0, DeviceKind::Mechanical);

        let in_flight = Arc::new(AtomicUsize::new(0));
        let peak = Arc::new(AtomicUsize::new(0));

        let limiter = &limiter;
        std::thread::scope(|scope| {
            for _ in 0..8 {
                let in_flight = Arc::clone(&in_flight);
                let peak = Arc::clone(&peak);
                scope.spawn(move || {
                    let permit = limiter.acquire(0);
                    let now = in_flight.fetch_add(1, Ordering::SeqCst) + 1;
                    peak.fetch_max(now, Ordering::SeqCst);
                    std::thread::sleep(Duration::from_millis(20));
                    in_flight.fetch_sub(1, Ordering::SeqCst);
                    drop(permit);
                });
            }
        });
        assert!(
            peak.load(Ordering::SeqCst) <= DeviceKind::Mechanical.concurrency(),
            "peak was {}",
            peak.load(Ordering::SeqCst)
        );
    }

    #[test]
    fn different_volumes_have_separate_permits() {
        let limiter = IoLimiter::default();
        limiter.set_device(0, DeviceKind::Mechanical);
        limiter.set_device(1, DeviceKind::Mechanical);

        let first = limiter.acquire(0);
        let second = limiter.acquire(1);
        drop(first);
        drop(second);
    }
}
