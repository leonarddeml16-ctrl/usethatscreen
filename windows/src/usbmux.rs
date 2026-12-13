//! USB transport for iPhone and iPad through `usbmuxd`.
//!
//! On Windows, "Apple Mobile Device Service" (installed with iTunes or the Apple Devices app)
//! listens on `127.0.0.1:27015`. A client lists the attached devices and then asks the service to
//! open a TCP connection to a port inside the device; after the service answers, the socket is a
//! plain byte tunnel to that port. The iPad app listens on the Use That Screen port, so the host
//! reaches it exactly like a Wi-Fi client.
//!
//! [`Relay`] makes that tunnel look like a normal local TCP port, the same way `adb forward` does
//! for Android: the session code connects to `127.0.0.1:<relay port>` and needs no changes.
//! Pairing and encryption stay end to end; the relay only moves bytes.

use std::io::{self, Cursor, Read, Write};
use std::net::{Shutdown, TcpListener, TcpStream};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;
use std::thread;
use std::time::Duration;

use plist::{Dictionary, Value};

/// Address of the service on Windows. Override with `USETHATSCREEN_USBMUXD` (`host:port`).
pub const DEFAULT_ADDR: &str = "127.0.0.1:27015";

const PROG_NAME: &str = "usethatscreen";
/// usbmuxd packet version 1 carries a plist payload.
const VERSION_PLIST: u32 = 1;
const MESSAGE_PLIST: u32 = 8;
const HEADER_LEN: usize = 16;
const MAX_PAYLOAD: usize = 1 << 20;
const IO_TIMEOUT: Duration = Duration::from_secs(5);

/// A USB-attached iPhone or iPad.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct MuxDevice {
    /// The service's handle for this attachment (changes on every replug).
    pub id: u32,
    pub serial: String,
}

/// `host:port` of the usbmuxd service.
pub fn service_addr() -> String {
    std::env::var("USETHATSCREEN_USBMUXD").unwrap_or_else(|_| DEFAULT_ADDR.to_string())
}

fn connect_service(addr: &str) -> io::Result<TcpStream> {
    let stream = TcpStream::connect(addr).map_err(|e| {
        io::Error::new(
            e.kind(),
            format!(
                "cannot reach the Apple Mobile Device Service at {addr} ({e}); \
                 install iTunes or the Apple Devices app and plug in the iPad"
            ),
        )
    })?;
    stream.set_nodelay(true)?;
    stream.set_read_timeout(Some(IO_TIMEOUT))?;
    stream.set_write_timeout(Some(IO_TIMEOUT))?;
    Ok(stream)
}

fn invalid(msg: impl Into<String>) -> io::Error {
    io::Error::new(io::ErrorKind::InvalidData, msg.into())
}

fn write_packet(stream: &mut TcpStream, tag: u32, body: Dictionary) -> io::Result<()> {
    let mut xml = Vec::new();
    plist::to_writer_xml(&mut xml, &Value::Dictionary(body)).map_err(|e| invalid(e.to_string()))?;
    let mut packet = Vec::with_capacity(HEADER_LEN + xml.len());
    packet.extend_from_slice(&((HEADER_LEN + xml.len()) as u32).to_le_bytes());
    packet.extend_from_slice(&VERSION_PLIST.to_le_bytes());
    packet.extend_from_slice(&MESSAGE_PLIST.to_le_bytes());
    packet.extend_from_slice(&tag.to_le_bytes());
    packet.extend_from_slice(&xml);
    stream.write_all(&packet)
}

fn read_packet(stream: &mut TcpStream) -> io::Result<Dictionary> {
    let mut header = [0u8; HEADER_LEN];
    stream.read_exact(&mut header)?;
    let length = u32::from_le_bytes(header[0..4].try_into().unwrap()) as usize;
    if !(HEADER_LEN..=HEADER_LEN + MAX_PAYLOAD).contains(&length) {
        return Err(invalid(format!("usbmuxd packet of {length} bytes")));
    }
    let mut payload = vec![0u8; length - HEADER_LEN];
    stream.read_exact(&mut payload)?;
    match Value::from_reader(Cursor::new(payload)).map_err(|e| invalid(e.to_string()))? {
        Value::Dictionary(d) => Ok(d),
        _ => Err(invalid("usbmuxd reply is not a dictionary")),
    }
}

fn request(message_type: &str) -> Dictionary {
    let mut d = Dictionary::new();
    d.insert("MessageType".into(), Value::from(message_type));
    d.insert("ClientVersionString".into(), Value::from(PROG_NAME));
    d.insert("ProgName".into(), Value::from(PROG_NAME));
    d.insert("kLibUSBMuxVersion".into(), Value::from(3u64));
    d
}

/// Lists the iPhones and iPads attached over USB (network-attached devices are skipped).
pub fn devices() -> io::Result<Vec<MuxDevice>> {
    devices_at(&service_addr())
}

pub fn devices_at(addr: &str) -> io::Result<Vec<MuxDevice>> {
    let mut stream = connect_service(addr)?;
    write_packet(&mut stream, 1, request("ListDevices"))?;
    let reply = read_packet(&mut stream)?;
    parse_device_list(&reply)
}

fn parse_device_list(reply: &Dictionary) -> io::Result<Vec<MuxDevice>> {
    let list = reply
        .get("DeviceList")
        .and_then(Value::as_array)
        .ok_or_else(|| invalid("usbmuxd reply has no DeviceList"))?;
    let mut found = Vec::new();
    for entry in list {
        let Some(entry) = entry.as_dictionary() else {
            continue;
        };
        let Some(id) = entry
            .get("DeviceID")
            .and_then(Value::as_unsigned_integer)
            .and_then(|n| u32::try_from(n).ok())
        else {
            continue;
        };
        let props = entry.get("Properties").and_then(Value::as_dictionary);
        let usb = props
            .and_then(|p| p.get("ConnectionType"))
            .and_then(Value::as_string)
            .is_some_and(|t| t == "USB");
        if !usb {
            continue;
        }
        let serial = props
            .and_then(|p| p.get("SerialNumber"))
            .and_then(Value::as_string)
            .unwrap_or_default()
            .to_string();
        found.push(MuxDevice { id, serial });
    }
    Ok(found)
}

/// The service expects the port in network byte order.
fn network_port(port: u16) -> u64 {
    u64::from(port.swap_bytes())
}

/// Opens a tunnel to `port` inside the device. The returned socket is the raw byte stream.
pub fn connect_device(addr: &str, device_id: u32, port: u16) -> io::Result<TcpStream> {
    let mut stream = connect_service(addr)?;
    let mut message = request("Connect");
    message.insert("DeviceID".into(), Value::from(u64::from(device_id)));
    message.insert("PortNumber".into(), Value::from(network_port(port)));
    write_packet(&mut stream, 2, message)?;
    let reply = read_packet(&mut stream)?;
    let code = reply
        .get("Number")
        .and_then(Value::as_unsigned_integer)
        .ok_or_else(|| invalid("usbmuxd reply has no result number"))?;
    match code {
        0 => {
            // The connection is now the tunnel; reads can legitimately block for a long time.
            stream.set_read_timeout(None)?;
            Ok(stream)
        }
        3 => Err(io::Error::new(
            io::ErrorKind::ConnectionRefused,
            "the iPad refused the connection: open the Use That Screen app on the iPad",
        )),
        2 => Err(io::Error::new(
            io::ErrorKind::NotFound,
            "the iPad is no longer attached",
        )),
        n => Err(invalid(format!("usbmuxd connect failed with code {n}"))),
    }
}

/// A local TCP port that forwards each connection into the device.
pub struct Relay {
    port: u16,
    stop: Arc<AtomicBool>,
}

impl Relay {
    /// Listens on a free `127.0.0.1` port and tunnels every connection to `device_port` on the
    /// device with handle `device_id`.
    pub fn start(device_id: u32, device_port: u16) -> io::Result<Relay> {
        Relay::start_at(service_addr(), device_id, device_port)
    }

    pub fn start_at(addr: String, device_id: u32, device_port: u16) -> io::Result<Relay> {
        let listener = TcpListener::bind(("127.0.0.1", 0))?;
        listener.set_nonblocking(true)?;
        let port = listener.local_addr()?.port();
        let stop = Arc::new(AtomicBool::new(false));
        let flag = stop.clone();
        thread::Builder::new()
            .name("usethatscreen-usbmux".into())
            .spawn(move || {
                while !flag.load(Ordering::Relaxed) {
                    match listener.accept() {
                        Ok((client, _)) => {
                            let addr = addr.clone();
                            let _ = thread::Builder::new()
                                .name("usethatscreen-usbmux-pipe".into())
                                .spawn(move || {
                                    // A failed tunnel closes the client socket, which the session
                                    // reports as a failed connection.
                                    if let Ok(device) = connect_device(&addr, device_id, device_port)
                                    {
                                        pipe(client, device);
                                    }
                                });
                        }
                        Err(e) if e.kind() == io::ErrorKind::WouldBlock => {
                            thread::sleep(Duration::from_millis(25));
                        }
                        Err(_) => break,
                    }
                }
            })?;
        Ok(Relay { port, stop })
    }

    pub fn port(&self) -> u16 {
        self.port
    }
}

impl Drop for Relay {
    fn drop(&mut self) {
        self.stop.store(true, Ordering::Relaxed);
    }
}

fn pipe(client: TcpStream, device: TcpStream) {
    // Sockets accepted from a non-blocking listener can inherit that mode on Windows.
    if client.set_nonblocking(false).is_err() || device.set_nonblocking(false).is_err() {
        return;
    }
    let _ = client.set_nodelay(true);
    let _ = device.set_nodelay(true);
    let (Ok(mut client_in), Ok(mut device_out)) = (client.try_clone(), device.try_clone()) else {
        return;
    };
    let upstream = thread::spawn(move || {
        copy_until_closed(&mut client_in, &mut device_out);
    });
    let (mut device_in, mut client_out) = (device, client);
    copy_until_closed(&mut device_in, &mut client_out);
    let _ = upstream.join();
}

/// Copies until either side closes, then closes both so the opposite direction ends as well.
fn copy_until_closed(from: &mut TcpStream, to: &mut TcpStream) {
    let mut buf = vec![0u8; 64 * 1024];
    loop {
        match from.read(&mut buf) {
            Ok(0) | Err(_) => break,
            Ok(n) => {
                if to.write_all(&buf[..n]).is_err() {
                    break;
                }
            }
        }
    }
    let _ = from.shutdown(Shutdown::Both);
    let _ = to.shutdown(Shutdown::Both);
}

#[cfg(test)]
mod tests {
    use super::*;

    /// A stand-in for the Apple Mobile Device Service with one USB iPad (id 7) and one
    /// network-attached device (id 9). It tunnels `Connect` to `device_addr`.
    fn fake_service(device_addr: std::net::SocketAddr) -> String {
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let addr = listener.local_addr().unwrap().to_string();
        thread::spawn(move || {
            for stream in listener.incoming() {
                let Ok(mut stream) = stream else { break };
                thread::spawn(move || {
                    let request = read_packet(&mut stream).unwrap();
                    match request.get("MessageType").and_then(Value::as_string) {
                        Some("ListDevices") => {
                            let mut reply = Dictionary::new();
                            let mut usb = Dictionary::new();
                            usb.insert("DeviceID".into(), Value::from(7u64));
                            let mut p = Dictionary::new();
                            p.insert("ConnectionType".into(), Value::from("USB"));
                            p.insert("SerialNumber".into(), Value::from("SERIAL7"));
                            usb.insert("Properties".into(), Value::Dictionary(p));
                            let mut net = Dictionary::new();
                            net.insert("DeviceID".into(), Value::from(9u64));
                            let mut p = Dictionary::new();
                            p.insert("ConnectionType".into(), Value::from("Network"));
                            net.insert("Properties".into(), Value::Dictionary(p));
                            reply.insert(
                                "DeviceList".into(),
                                Value::Array(vec![Value::Dictionary(usb), Value::Dictionary(net)]),
                            );
                            write_packet(&mut stream, 1, reply).unwrap();
                        }
                        Some("Connect") => {
                            let id = request.get("DeviceID").and_then(Value::as_unsigned_integer);
                            let port = request.get("PortNumber").and_then(Value::as_unsigned_integer);
                            let mut reply = Dictionary::new();
                            reply.insert("MessageType".into(), Value::from("Result"));
                            let ok = id == Some(7) && port == Some(network_port(device_addr.port()));
                            reply.insert("Number".into(), Value::from(if ok { 0u64 } else { 3u64 }));
                            write_packet(&mut stream, 2, reply).unwrap();
                            if ok {
                                let device = TcpStream::connect(device_addr).unwrap();
                                pipe(stream, device);
                            }
                        }
                        _ => {}
                    }
                });
            }
        });
        addr
    }

    fn echo_device() -> std::net::SocketAddr {
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let addr = listener.local_addr().unwrap();
        thread::spawn(move || {
            for stream in listener.incoming() {
                let Ok(mut stream) = stream else { break };
                thread::spawn(move || {
                    let mut buf = [0u8; 1024];
                    while let Ok(n) = stream.read(&mut buf) {
                        if n == 0 || stream.write_all(&buf[..n]).is_err() {
                            break;
                        }
                    }
                });
            }
        });
        addr
    }

    #[test]
    fn port_is_sent_in_network_byte_order() {
        assert_eq!(network_port(47820), 0xCCBA); // 47820 = 0xBACC
        assert_eq!(network_port(0x1234), 0x3412);
    }

    #[test]
    fn lists_only_usb_devices() {
        let service = fake_service(echo_device());
        let found = devices_at(&service).unwrap();
        assert_eq!(
            found,
            vec![MuxDevice {
                id: 7,
                serial: "SERIAL7".into()
            }]
        );
    }

    #[test]
    fn unreachable_service_gives_a_helpful_error() {
        let free = TcpListener::bind("127.0.0.1:0").unwrap();
        let addr = free.local_addr().unwrap().to_string();
        drop(free);
        let err = devices_at(&addr).unwrap_err();
        assert!(err.to_string().contains("Apple Mobile Device Service"));
    }

    #[test]
    fn refused_port_is_reported_as_closed_app() {
        let service = fake_service(echo_device());
        let err = connect_device(&service, 7, 1).unwrap_err();
        assert_eq!(err.kind(), io::ErrorKind::ConnectionRefused);
    }

    #[test]
    fn relay_tunnels_bytes_both_ways() {
        let device = echo_device();
        let service = fake_service(device);
        let relay = Relay::start_at(service, 7, device.port()).unwrap();
        let mut client = TcpStream::connect(("127.0.0.1", relay.port())).unwrap();
        client.set_read_timeout(Some(Duration::from_secs(5))).unwrap();
        let payload: Vec<u8> = (0..200_000u32).map(|i| (i % 251) as u8).collect();
        let mut writer = client.try_clone().unwrap();
        let sent = payload.clone();
        let t = thread::spawn(move || writer.write_all(&sent).unwrap());
        let mut got = vec![0u8; payload.len()];
        client.read_exact(&mut got).unwrap();
        t.join().unwrap();
        assert_eq!(got, payload);
    }
}
