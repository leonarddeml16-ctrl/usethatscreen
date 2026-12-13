//! `usethatscreen-auto`: background host without a console window.
//!
//! Started with Windows, it waits for a paired iPad or Android tablet (USB or Wi-Fi) and streams
//! to it whenever one appears. Output goes to `%APPDATA%\UseThatScreen\auto.log`.
//! Pair a device once with `usethatscreen-win connect` or `usethatscreen-win ios` first.

#![cfg_attr(windows, windows_subsystem = "windows")]

use std::sync::atomic::AtomicBool;
use usethatscreen::auto::{self, AutoOptions};
use usethatscreen::pairing::PairingStore;
use usethatscreen::platform::Platform;
use usethatscreen::session::{SessionConfig, SessionHandle};
use usethatscreen::warn;

fn host_name() -> String {
    std::env::var("COMPUTERNAME").unwrap_or_else(|_| "Use That Screen host".into())
}

fn make_platform() -> anyhow::Result<Box<dyn Platform>> {
    #[cfg(windows)]
    return Ok(Box::new(usethatscreen::win::WinPlatform::new(None)?));
    #[cfg(not(windows))]
    return Ok(Box::new(usethatscreen::testsrc::TestSource::default()));
}

fn main() {
    #[cfg(windows)]
    usethatscreen::win::init_process();
    let log = PairingStore::default_path().with_file_name("auto.log");
    if let Err(e) = usethatscreen::log::log_to_file(&log, 1 << 20) {
        warn!("cannot write {}: {e}", log.display());
    }
    let opts = AutoOptions {
        session: SessionConfig {
            host_name: host_name(),
            ..SessionConfig::default()
        },
        ..AutoOptions::default()
    };
    let stop = AtomicBool::new(false);
    let handle = SessionHandle::default();
    if let Err(e) = auto::run(&opts, &mut make_platform, &handle, &stop) {
        warn!("auto host stopped: {e:#}");
        std::process::exit(1);
    }
}
