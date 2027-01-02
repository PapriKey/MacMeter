// The MacFanControl helper is never installed setuid. macOS authorizes
// each session. MacMeter holds a file lock until Stop, sleep or process death.
use macfan::{
    control::{self, Cmd, Controller, Note},
    fan::{self, Fan},
    smc::Smc,
};
use std::{
    env,
    fs::{File, OpenOptions, TryLockError},
    io::{Read, Write},
    os::unix::{
        fs::{FileExt, OpenOptionsExt},
        net::UnixStream,
    },
    process,
    sync::mpsc::RecvTimeoutError,
    thread,
    time::{Duration, Instant},
};

unsafe extern "C" {
    fn getuid() -> u32;
    fn fork() -> i32;
    fn getppid() -> i32;
    fn waitpid(pid: i32, status: *mut i32, options: i32) -> i32;
}

const CHECK: Duration = Duration::from_millis(200);
const UNVERIFIED: i32 = 3;
const REJECTED: i32 = 4;
const RECLAIMED: i32 = 6;

#[derive(Clone, Copy)]
struct Curve {
    low: f32,
    high: f32,
    slope: f32,
}

impl Curve {
    fn parse(args: &[String]) -> Option<Self> {
        let [low, high, slope] = args else {
            return None;
        };
        let low = low.parse::<u8>().ok()?;
        let high = high.parse::<u8>().ok()?;
        let slope = slope.parse::<u8>().ok()?;
        if !(40..=75).contains(&low)
            || !(low + 5..=90).contains(&high)
            || !(5..=15).contains(&slope)
        {
            return None;
        }
        Some(Self {
            low: low.into(),
            high: high.into(),
            slope: slope as f32 / 10.,
        })
    }

    fn fraction(self, temp: f32) -> f32 {
        let x = ((temp - self.low) / (self.high - self.low)).clamp(0., 1.);
        x + (self.slope - 1.) * x * (1. - x)
    }
}

fn number(smc: &Smc, key: &str) -> Option<f32> {
    smc.read(key).ok()?.as_f32()
}
fn mode(smc: &Smc, fan: &Fan) -> Option<u32> {
    smc.read(fan.md_key.as_ref()?).ok()?.as_u32()
}
fn flag(smc: &Smc) -> Option<u32> {
    match smc.read("Ftst") {
        Ok(value) => value.as_u32(),
        Err(macfan::smc::SmcError::KeyNotFound) => Some(0),
        Err(_) => None,
    }
}

fn discover(smc: &Smc) -> Option<Vec<Fan>> {
    let count = smc.read("FNum").ok()?.as_u32()?;
    if !(1..=8).contains(&count) {
        return None;
    }
    let fans = fan::discover(smc).ok()?;
    (fans.len() == count as usize && fans.iter().all(|f| f.md_key.is_some())).then_some(fans)
}

fn automatic(smc: &Smc, fans: &[Fan]) -> bool {
    flag(smc) == Some(0) && fans.iter().all(|f| matches!(mode(smc, f), Some(0 | 3)))
}

fn verify(smc: &Smc, fans: &[Fan]) -> bool {
    (0..3).all(|_| {
        thread::sleep(Duration::from_millis(80));
        automatic(smc, fans)
    })
}

// Only used for an explicit recovery, or after an armed worker failed cleanup.
// Re-read actual modes; macfan's convenience read_mode treats a read failure as Auto.
fn recover(mask: u8) -> bool {
    let Ok(smc) = Smc::open() else { return false };
    let Some(fans) = discover(&smc) else {
        return false;
    };
    for _ in 0..3 {
        if verify(&smc, &fans) {
            return true;
        }
        let manual: Vec<_> = fans
            .iter()
            .filter(|f| mask & (1 << f.index) != 0 && mode(&smc, f) == Some(1))
            .cloned()
            .collect();
        let _ = control::force_auto(&smc, &manual);
        // Upstream skips the flag reset on partial failure. Still ask macOS to resume.
        if flag(&smc) == Some(1) {
            let _ = smc.write("Ftst", &[0]);
        }
    }
    verify(&smc, &fans)
}

fn lease_held(file: &File) -> bool {
    matches!(file.try_lock(), Err(TryLockError::WouldBlock))
}

struct Session {
    sensor: String,
    count: usize,
    curve: Option<Curve>,
}

impl Session {
    fn parse(args: &[String]) -> Option<Self> {
        let [action, _, sensor, count, rest @ ..] = args else {
            return None;
        };
        if sensor != "TCMb" {
            return None;
        }
        let count = count.parse().ok()?;
        if !(1..=8).contains(&count) {
            return None;
        }
        let curve = match action.as_str() {
            "curve" => Some(Curve::parse(rest)?),
            "manual" if rest.is_empty() => None,
            _ => return None,
        };
        Some(Self {
            sensor: sensor.clone(),
            count,
            curve,
        })
    }
}

// MacMeter updates the existing locked file in place. One big-endian UInt16
// per fan, zero releases just that fan. Never accept limits from the client.
fn manual_targets(file: &File, fans: &[Fan]) -> Result<Vec<f32>, i32> {
    let mut bytes = [0; 16];
    file.read_exact_at(&mut bytes[..2 * fans.len()], 0)
        .map_err(|_| 1)?;
    fans.iter()
        .enumerate()
        .map(|(i, f)| {
            let rpm = u16::from_be_bytes([bytes[2 * i], bytes[2 * i + 1]]) as f32;
            if rpm == 0. || (f.min..=f.max).contains(&rpm) {
                Ok(rpm)
            } else {
                Err(1)
            }
        })
        .collect()
}

fn worker(session: Session, lease: File, parent: u32, mut guard: UnixStream) -> Result<(), i32> {
    let smc = Smc::open().map_err(|_| 1)?;
    let fans = discover(&smc).ok_or(1)?;
    if fans.len() != session.count || !automatic(&smc, &fans) {
        return Err(1);
    }
    for f in &fans {
        if !(100.0..16000.).contains(&f.min)
            || !(f.min < f.max && f.max <= 16000.)
            || number(&smc, &format!("F{}Mn", f.index)) != Some(f.min)
            || number(&smc, &format!("F{}Mx", f.index)) != Some(f.max)
        {
            return Err(1);
        }
    }
    let live = || unsafe { getppid() == parent as i32 } && lease_held(&lease);
    let temperature = || {
        number(&smc, &session.sensor)
            .filter(|t| (5.0..95.).contains(t))
            .ok_or(1)
    };
    let mut controller: Option<Controller> = None;
    let mut last = vec![0.; fans.len()];
    let mut started = vec![Instant::now(); fans.len()];
    let mut owned = 0u8;
    while live() {
        let temp = temperature()?;
        let targets = if let Some(curve) = session.curve {
            let run = temp > curve.low && (controller.is_some() || temp >= curve.low + 1.);
            fans.iter()
                .map(|f| {
                    if run {
                        f.min + curve.fraction(temp) * (f.max - f.min)
                    } else {
                        0.
                    }
                })
                .collect()
        } else {
            manual_targets(&lease, &fans)?
        };
        let mut release = targets.iter().all(|rpm| *rpm == 0.);
        if !release {
            if controller.is_none() {
                if !automatic(&smc, &fans) {
                    return Err(1);
                }
                controller = Some(Controller::spawn(fans.clone()).map_err(|_| 1)?);
            }
            let c = controller.as_ref().unwrap();
            let deadline = Instant::now() + Duration::from_secs(10);
            'apply: for (index, f) in fans.iter().enumerate() {
                if !live() {
                    return Ok(());
                }
                let bit = 1u8 << index;
                let rpm = targets[index];
                let current = mode(&smc, f);
                if owned & bit != 0 {
                    if current != Some(1) {
                        return Err(RECLAIMED);
                    }
                    if started[index].elapsed() >= Duration::from_secs(12)
                        && !number(&smc, &format!("F{}Ac", f.index))
                            .is_some_and(|v| v.is_finite() && v > 0.)
                    {
                        return Err(REJECTED);
                    }
                } else if !matches!(current, Some(0 | 3)) {
                    return Err(1);
                }
                if last[index] == rpm
                    || (session.curve.is_some() && (last[index] - rpm).abs() < 50. && rpm < f.max)
                {
                    continue;
                }
                if owned & bit == 0 {
                    owned |= bit;
                    guard.write_all(&[owned]).map_err(|_| 1)?;
                    started[index] = Instant::now();
                }
                if rpm == 0. {
                    c.send(Cmd::SetAuto { index });
                } else {
                    c.send(Cmd::SetTarget { index, rpm });
                }
                loop {
                    if !live() {
                        return Ok(());
                    }
                    let t = temperature()?;
                    if session.curve.is_some_and(|curve| t <= curve.low) {
                        // Cancel the pending command and return to curve standby.
                        release = true;
                        break 'apply;
                    }
                    if Instant::now() >= deadline {
                        return Err(REJECTED);
                    }
                    match c.rx.recv_timeout(CHECK) {
                        Ok(Note::Applied) => break,
                        Ok(Note::Info(_)) | Err(RecvTimeoutError::Timeout) => (),
                        _ => return Err(REJECTED),
                    }
                }
                if !(0..25).any(|_| {
                    thread::sleep(Duration::from_millis(20));
                    if rpm == 0. {
                        return matches!(mode(&smc, f), Some(0 | 3));
                    }
                    mode(&smc, f) == Some(1)
                        && number(&smc, &fan::tg_key(f)).is_some_and(|v| (v - rpm).abs() <= 50.)
                }) {
                    return Err(REJECTED);
                }
                if rpm == 0. {
                    owned &= !bit;
                    guard.write_all(&[owned]).map_err(|_| 1)?;
                }
                last[index] = rpm;
            }
        }
        if release {
            if let Some(c) = controller.take() {
                drop(c);
                // Keep the supervisor armed until three consecutive reads confirm
                // automatic control. Only retry the read-only check for curves.
                let attempts = if session.curve.is_some() { 3 } else { 1 };
                if !(0..attempts).any(|_| verify(&smc, &fans)) {
                    return Err(UNVERIFIED);
                }
                owned = 0;
                guard.write_all(&[owned]).map_err(|_| 1)?;
                last.fill(0.);
            }
            if session.curve.is_none() {
                return Ok(());
            }
        }
        // Stop before the controller's periodic reassertion if macOS takes over.
        for _ in 0..5 {
            thread::sleep(CHECK);
            if !live() {
                return Ok(());
            }
            if controller.is_some()
                && fans.iter().any(|f| {
                    let m = mode(&smc, f);
                    if owned & (1 << f.index) != 0 {
                        m != Some(1)
                    } else {
                        !matches!(m, Some(0 | 3))
                    }
                })
            {
                return Err(RECLAIMED);
            }
        }
    }
    Ok(())
}

fn supervise(session: Session, file: File) -> i32 {
    let Ok((mut reader, writer)) = UnixStream::pair() else {
        return 1;
    };
    let parent = process::id();
    // Fork before opening IOKit or spawning any threads. The parent has its own
    // lifetime and can verify/repair control even when the worker is killed.
    let pid = unsafe { fork() };
    if pid < 0 {
        return 1;
    }
    if pid == 0 {
        drop(reader);
        let result = worker(session, file, parent, writer);
        process::exit(result.err().unwrap_or(0));
    }
    drop(writer);
    let mut armed = [0];
    let mut state = [0];
    while reader.read_exact(&mut state).is_ok() {
        armed = state;
    }
    let mut status = 0;
    while unsafe { waitpid(pid, &mut status, 0) } < 0 {
        if std::io::Error::last_os_error().kind() != std::io::ErrorKind::Interrupted {
            status = 1;
            break;
        }
    }
    if armed[0] != 0 && !recover(armed[0]) {
        return UNVERIFIED;
    }
    if status & 0x7f != 0 {
        1
    } else {
        (status >> 8) & 255
    }
}

fn main() {
    let args: Vec<_> = env::args().skip(1).collect();
    if args == ["version"] {
        println!("macmeter-fanctl 26 macfan 0.4.1");
        return;
    }
    if args == ["status"] {
        // Read-only even when called by an administrator.
        let smc = Smc::open().expect("SMC unavailable");
        let fans = discover(&smc).expect("No supported fans");
        println!(
            "macfan 0.4.1 fans={} automatic={} Ftst={:?}",
            fans.len(),
            automatic(&smc, &fans),
            flag(&smc)
        );
        return;
    }
    if !macfan::smc::is_root() || unsafe { getuid() } != 0 {
        process::exit(2);
    }
    let lock = File::create("/var/run/com.healer.macmeter.macfan.lock").unwrap();
    if lock.try_lock().is_err() {
        process::exit(7);
    }
    if args == ["restore"] {
        process::exit(if recover(u8::MAX) { 0 } else { UNVERIFIED });
    }
    let Some(token) = args.get(1) else {
        process::exit(2)
    };
    if token.len() != 32 || !token.bytes().all(|c| c.is_ascii_hexdigit()) {
        process::exit(2);
    }
    let Some(session) = Session::parse(&args) else {
        process::exit(2)
    };
    let path = format!("/private/tmp/macmeter-{token}");
    let Ok(file) = OpenOptions::new()
        .read(true)
        .custom_flags(0x100 | 0x4) // Darwin O_NOFOLLOW | O_NONBLOCK
        .open(path)
    else {
        process::exit(2)
    };
    if !file.metadata().is_ok_and(|m| m.is_file()) || !lease_held(&file) {
        process::exit(2);
    }
    process::exit(supervise(session, file));
}
