//! Unattended connection: finds a paired tablet or iPad and streams to it, over and over.
//!
//! This is what makes the screen come back by itself after Windows starts: the host scans USB
//! (iPhone and iPad through [`crate::usbmux`]) and Wi-Fi (`_usethatscreen._tcp`), connects to the
//! first device it has already paired with, and starts scanning again when the session ends.
//! It never pairs a new device. First pairing needs a person to compare the six digits, which
//! `usethatscreen-win connect` or `usethatscreen-win ios` does once.

use std::collections::{HashMap, HashSet};
use std::net::SocketAddr;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;
use std::time::{Duration, Instant};

use crate::discovery::{NetworkDevice, WifiMonitor};
use crate::pairing::PairingStore;
use crate::platform::Platform;
use crate::proto::messages::DEFAULT_PORT;
use crate::session::{self, SasPrompt, SessionConfig, SessionHandle, SessionSummary};
use crate::usbmux::{self, MuxDevice, Relay};
use crate::{debug, info, warn};

#[derive(Clone)]
pub struct AutoOptions {
    pub session: SessionConfig,
    /// Look for iPhones and iPads on USB.
    pub usb: bool,
    /// Look for paired devices on Wi-Fi.
    pub wifi: bool,
    /// Time between scans.
    pub scan_interval: Duration,
    /// A device that failed to connect is left alone for this long.
    pub failure_cooldown: Duration,
    /// After a session that ended normally (the user pressed Disconnect on the tablet) the host
    /// waits this long before it connects again.
    pub pause_after_clean_end: Duration,
}

impl Default for AutoOptions {
    fn default() -> Self {
        AutoOptions {
            session: SessionConfig::default(),
            usb: true,
            wifi: true,
            scan_interval: Duration::from_secs(3),
            failure_cooldown: Duration::from_secs(20),
            pause_after_clean_end: Duration::from_secs(30),
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Target {
    Usb(MuxDevice),
    Wifi { name: String, addr: SocketAddr },
}

impl Target {
    fn key(&self) -> String {
        match self {
            Target::Usb(d) => format!("usb:{}", d.serial),
            Target::Wifi { name, .. } => format!("wifi:{name}"),
        }
    }

    fn label(&self) -> String {
        match self {
            Target::Usb(d) => format!("USB device {}", d.serial),
            Target::Wifi { name, addr } => format!("{name} ({addr}) over Wi-Fi"),
        }
    }
}

/// Orders what could be connected to right now: USB first (lowest latency), then paired Wi-Fi
/// devices. `paired` holds the lowercase hex device ids from the pairing store.
///
/// A USB device does not tell the host its id before the handshake, so USB devices are only
/// tried when something is paired at all. A USB device that is not paired fails at the pairing
/// step and is left alone for a while afterwards.
pub fn candidates(
    paired: &HashSet<String>,
    usb: &[MuxDevice],
    wifi: &[NetworkDevice],
) -> Vec<Target> {
    if paired.is_empty() {
        return Vec::new();
    }
    let mut list: Vec<Target> = usb.iter().cloned().map(Target::Usb).collect();
    for d in wifi {
        let known = d
            .device_id
            .as_deref()
            .is_some_and(|id| paired.contains(&id.to_ascii_lowercase()));
        if let (true, Some(addr)) = (known, d.addrs.first()) {
            list.push(Target::Wifi {
                name: d.name.clone(),
                addr: *addr,
            });
        }
    }
    list
}

pub type PlatformFactory<'a> = &'a mut dyn FnMut() -> anyhow::Result<Box<dyn Platform>>;

/// Runs until `stop` is set. To end a running session as well, call `handle.stop(..)` after
/// setting `stop`.
pub fn run(
    opts: &AutoOptions,
    make_platform: PlatformFactory<'_>,
    handle: &SessionHandle,
    stop: &AtomicBool,
) -> anyhow::Result<()> {
    let wifi = if opts.wifi {
        match WifiMonitor::start() {
            Ok(m) => Some(m),
            Err(e) => {
                warn!("auto: Wi-Fi discovery unavailable: {e:#}");
                None
            }
        }
    } else {
        None
    };
    let mut cooldown: HashMap<String, Instant> = HashMap::new();
    info!("auto: waiting for a paired device (USB: {}, Wi-Fi: {})", opts.usb, wifi.is_some());

    while !stop.load(Ordering::Relaxed) {
        let wait = scan_once(opts, make_platform, handle, stop, wifi.as_ref(), &mut cooldown);
        sleep_unless_stopped(wait, stop);
    }
    Ok(())
}

/// One pass: tries the available devices in order and returns how long to wait before the next.
fn scan_once(
    opts: &AutoOptions,
    make_platform: PlatformFactory<'_>,
    handle: &SessionHandle,
    stop: &AtomicBool,
    wifi: Option<&WifiMonitor>,
    cooldown: &mut HashMap<String, Instant>,
) -> Duration {
    let mut store = match PairingStore::open(PairingStore::default_path()) {
        Ok(s) => s,
        Err(e) => {
            warn!("auto: cannot open the pairing store: {e}");
            return opts.failure_cooldown;
        }
    };
    let paired: HashSet<String> = store.devices().keys().map(|k| k.to_ascii_lowercase()).collect();
    let usb = if opts.usb {
        usbmux::devices().unwrap_or_else(|e| {
            debug!("auto: USB scan: {e}");
            Vec::new()
        })
    } else {
        Vec::new()
    };
    let nearby = wifi.map(WifiMonitor::devices).unwrap_or_default();

    let now = Instant::now();
    cooldown.retain(|_, until| *until > now);
    for target in candidates(&paired, &usb, &nearby) {
        if stop.load(Ordering::Relaxed) {
            break;
        }
        if cooldown.contains_key(&target.key()) {
            continue;
        }
        info!("auto: connecting to {}", target.label());
        let mut platform = match make_platform() {
            Ok(p) => p,
            Err(e) => {
                warn!("auto: cannot start the capture pipeline: {e:#}");
                return opts.failure_cooldown;
            }
        };
        match connect(&target, opts, &mut store, platform.as_mut(), handle) {
            Ok(summary) if summary.streams > 0 => {
                return match summary.error {
                    None => {
                        info!("auto: session ended; pausing before reconnecting");
                        opts.pause_after_clean_end
                    }
                    Some(e) => {
                        warn!("auto: session ended with an error: {e}");
                        opts.scan_interval
                    }
                };
            }
            Ok(summary) => {
                info!(
                    "auto: {} did not start a stream{}",
                    target.label(),
                    summary.error.map(|e| format!(" ({e})")).unwrap_or_default()
                );
                cooldown.insert(target.key(), Instant::now() + opts.failure_cooldown);
            }
            Err(e) => {
                info!("auto: {} is not available: {e:#}", target.label());
                cooldown.insert(target.key(), Instant::now() + opts.failure_cooldown);
            }
        }
    }
    opts.scan_interval
}

fn connect(
    target: &Target,
    opts: &AutoOptions,
    store: &mut PairingStore,
    platform: &mut dyn Platform,
    handle: &SessionHandle,
) -> anyhow::Result<SessionSummary> {
    // Nobody is there to compare a code, so an unpaired device is refused.
    let never_pair: SasPrompt = Arc::new(|_| false);
    match target {
        Target::Wifi { addr, .. } => {
            session::run(*addr, store, platform, &opts.session, never_pair, handle)
        }
        Target::Usb(device) => {
            let relay = Relay::start(device.id, DEFAULT_PORT)?;
            let addr = SocketAddr::from(([127, 0, 0, 1], relay.port()));
            session::run(addr, store, platform, &opts.session, never_pair, handle)
        }
    }
}

fn sleep_unless_stopped(total: Duration, stop: &AtomicBool) {
    let end = Instant::now() + total;
    while !stop.load(Ordering::Relaxed) {
        let Some(left) = end.checked_duration_since(Instant::now()) else {
            break;
        };
        std::thread::sleep(left.min(Duration::from_millis(200)));
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn wifi(name: &str, id: Option<&str>, addr: &str) -> NetworkDevice {
        NetworkDevice {
            name: name.into(),
            device_id: id.map(str::to_string),
            version: Some("1".into()),
            addrs: addr.parse().into_iter().collect(),
        }
    }

    fn usb(id: u32) -> MuxDevice {
        MuxDevice {
            id,
            serial: format!("S{id}"),
        }
    }

    fn paired(ids: &[&str]) -> HashSet<String> {
        ids.iter().map(|s| s.to_string()).collect()
    }

    #[test]
    fn nothing_is_tried_while_nothing_is_paired() {
        let found = candidates(&paired(&[]), &[usb(1)], &[wifi("iPad 1", Some("aa"), "10.0.0.5:47820")]);
        assert!(found.is_empty());
    }

    #[test]
    fn usb_comes_before_wifi_and_only_paired_wifi_devices_count() {
        let id = "0123456789abcdef0123456789abcdef";
        let found = candidates(
            &paired(&[id]),
            &[usb(4)],
            &[
                wifi("Stranger", Some("ffffffffffffffffffffffffffffffff"), "10.0.0.9:47820"),
                wifi("My iPad", Some(&id.to_ascii_uppercase()), "10.0.0.5:47820"),
                wifi("No id", None, "10.0.0.6:47820"),
                wifi("No address", Some(id), ""),
            ],
        );
        assert_eq!(
            found,
            vec![
                Target::Usb(usb(4)),
                Target::Wifi {
                    name: "My iPad".into(),
                    addr: "10.0.0.5:47820".parse().unwrap()
                }
            ]
        );
    }

    #[test]
    fn target_keys_differ_per_device_and_transport() {
        let a = Target::Usb(usb(1));
        let b = Target::Usb(usb(2));
        let c = Target::Wifi {
            name: "S1".into(),
            addr: "10.0.0.5:47820".parse().unwrap(),
        };
        assert_ne!(a.key(), b.key());
        assert_ne!(a.key(), c.key());
    }
}
