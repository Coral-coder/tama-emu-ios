// Which pins does a firmware drive? Runs a dump and sums up its writes to the three GPIO ports:
// the direction it sets (1: output) and which data bits it changes, how often.
//   pins <dump> <seconds>
use std::collections::BTreeMap;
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
        // per (port, register): last value, and per bit the number of changes
        let mut last: BTreeMap<(u32, u32), u32> = BTreeMap::new();
        let mut flips: BTreeMap<(u32, u32, u32), u64> = BTreeMap::new();
        let mut others: BTreeMap<u32, u64> = BTreeMap::new();
        for _ in 0..secs * 50 {
            tama_core::tama_run(t, cps / 50, 60_000);
            let m = tama_core::machine(t);
            for e in m.bus.mmio_trace.log.drain(..) {
                let page = e.addr & !0xFFF;
                let port = match page {
                    0x4001_8000 => 0,
                    0x4001_9000 => 1,
                    0x4001_A000 => 2,
                    _ => {
                        *others.entry(page).or_default() += 1;
                        continue;
                    }
                };
                let reg = e.addr & 0xFFF;
                let was = last.insert((port, reg), e.value).unwrap_or(if reg == 0 { 0xFFFF_FFFF } else { 0 });
                let diff = was ^ e.value;
                for b in 0..32 {
                    if diff >> b & 1 != 0 {
                        *flips.entry((port, reg, b)).or_default() += 1;
                    }
                }
            }
        }
        for ((port, reg), v) in &last {
            println!("P{port} +{reg:02X} = {v:08X}");
        }
        for ((port, reg, bit), n) in &flips {
            println!("P{port}.{bit:<2} +{reg:02X} changed {n}");
        }
        for (page, n) in &others {
            println!("page {page:08X}: {n} writes");
        }
    }
}
