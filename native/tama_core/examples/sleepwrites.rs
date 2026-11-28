// What does a firmware write to the chip right before it goes to its deep sleep? Runs a dump
// until it sleeps and prints its last register writes (not the ports, not the panel).
//   sleepwrites <dump> <seconds at most>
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
        let mut seen: Vec<(u32, u32)> = vec![];
        let mut tail: std::collections::VecDeque<(u32, u32, u32)> = Default::default();
        for i in 0..secs * 20 {
            tama_core::tama_run(t, cps / 20, 60_000);
            let m = tama_core::machine(t);
            for e in m.bus.mmio_trace.log.drain(..) {
                let page = e.addr & !0xFFF;
                if matches!(page, 0x4001_8000 | 0x4001_9000 | 0x4001_A000 | 0x4000_E000 | 0x4000_F000) {
                    continue;
                }
                if (0x4500_0200..0x4500_0400).contains(&e.addr) || page == 0x4000_1000 {
                    let k = (e.addr, e.value);
                    if !seen.contains(&k) {
                        seen.push(k);
                        println!("  first: {:08X} = {:08X} (pc {:08X}, {:.1} s)", e.addr, e.value, e.pc, i as f64 / 20.0);
                    }
                }
                tail.push_back((e.pc, e.addr, e.value));
                if tail.len() > 200000 {
                    tail.pop_front();
                }
            }
            if tama_core::tama_sleeping(t) != 0 {
                println!("asleep after {:.1} s", i as f64 / 20.0);
                break;
            }
        }
        let _ = tail;
    }
}
