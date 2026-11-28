// What a firmware says to its panel: the pin changes of the three ports and the bytes it sends
// on the panel's SPI, in order, split into commands and their data by the D/C line (P0.5).
// Long data (a picture) is given by its length only.
//   panel <dump> <seconds>
use std::ffi::CString;
fn main() {
    let a: Vec<String> = std::env::args().collect();
    let secs: u64 = a[2].parse().unwrap();
    unsafe {
        let t = tama_core::tama_new();
        let p = CString::new(a[1].clone()).unwrap();
        tama_core::tama_load(t, p.as_ptr(), 0x5AAF34FB, 1);
        let cps = tama_core::tama_cycles_per_second();
        {
            let m = tama_core::machine(t);
            m.bus.mmio_trace.log_pc = Some((0, u32::MAX));
            m.bus.mmio_trace.log_ecritures_seules = true;
        }
        let mut data = [0xFFFF_FFFFu32; 3];
        let mut dir = [0u32; 3];
        let mut dc = 1u32;
        let mut cmd: Option<u8> = None;
        let mut args: Vec<u8> = vec![];
        let mut lines = 0;
        let flush = |cmd: &mut Option<u8>, args: &mut Vec<u8>, lines: &mut u32| {
            if let Some(c) = cmd.take() {
                if args.len() > 24 {
                    println!("  cmd {c:02X}  + {} bytes", args.len());
                } else {
                    println!("  cmd {c:02X}  {}", args.iter().map(|b| format!("{b:02X}")).collect::<Vec<_>>().join(" "));
                }
                *lines += 1;
            }
            args.clear();
        };
        'run: for _ in 0..secs * 200 {
            tama_core::tama_run(t, cps / 200, 60_000);
            let m = tama_core::machine(t);
            for e in m.bus.mmio_trace.log.drain(..) {
                let page = e.addr & !0xFFF;
                let reg = e.addr & 0xFFF;
                let port = match page {
                    0x4001_8000 => Some(0),
                    0x4001_9000 => Some(1),
                    0x4001_A000 => Some(2),
                    _ => None,
                };
                if let Some(pt) = port {
                    let (old, what) = if reg == 0 { (&mut data[pt], "=") } else if reg == 4 { (&mut dir[pt], "dir") } else { continue };
                    let diff = *old ^ e.value;
                    *old = e.value;
                    for b in 0..16 {
                        if diff >> b & 1 != 0 {
                            if pt == 0 && b == 5 && reg == 0 {
                                dc = e.value >> 5 & 1;
                                continue;
                            }
                            if pt == 0 && b == 5 {
                                continue;
                            }
                            flush(&mut cmd, &mut args, &mut lines);
                            println!("P{pt}.{b} {what} {}   (pc {:08X})", e.value >> b & 1, e.pc);
                        }
                    }
                } else if e.addr == 0x4000_E01C {
                    if dc == 0 {
                        flush(&mut cmd, &mut args, &mut lines);
                        cmd = Some(e.value as u8);
                    } else if args.len() < 64 {
                        args.push(e.value as u8);
                    } else {
                        args.push(0);
                        args.truncate(65);
                    }
                }
                if lines > 140 {
                    break 'run;
                }
            }
        }
        flush(&mut cmd, &mut args, &mut lines);
    }
}
