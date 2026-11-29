// Starts a dump with a key held from the reset on, and says which program ends up running.
//   bootkey <dump> <pins hex, comma separated> <seconds>
use std::ffi::CString;
fn main() {
    let a: Vec<String> = std::env::args().collect();
    let pins: Vec<u32> = a[2].split(',').filter(|p| !p.is_empty()).map(|p| u32::from_str_radix(p, 16).unwrap()).collect();
    let secs: u64 = a[3].parse().unwrap();
    unsafe {
        let t = tama_core::tama_new();
        if std::env::var("BOARD").as_deref() == Ok("paradise") {
            tama_core::tama_set_board(t, 1);
        }
        let p = CString::new(a[1].clone()).unwrap();
        println!("load {}", tama_core::tama_load(t, p.as_ptr(), 0x5AAF34FB, 1));
        // the key goes down on the port itself: tama_press would also wake a sleeping console
        for &pin in &pins {
            tama_core::machine(t).appuyer(pin);
        }
        let cps = tama_core::tama_cycles_per_second();
        // TAP=<ms>: the keys go up again after that long (a press, not a hold)
        if let Some(ms) = std::env::var("TAP").ok().and_then(|v| v.parse::<u64>().ok()) {
            tama_core::tama_run(t, cps * ms / 1000, 60_000);
            for &pin in &pins {
                tama_core::machine(t).relacher(pin);
            }
        }
        // FRAME=<hex>: after two seconds the keys go up and these bytes arrive on the link port;
        // OUT=<prefix>: the screen of every second as a picture
        let frame: Vec<u8> = std::env::var("FRAME").ok().map(|h| (0..h.len() / 2).map(|i| u8::from_str_radix(&h[2 * i..2 * i + 2], 16).unwrap()).collect()).unwrap_or_default();
        let mut scr = vec![0u16; 128 * 128];
        // RESETS=<n>: the reset button after every two seconds, n times in all
        let resets: u64 = std::env::var("RESETS").ok().and_then(|v| v.parse().ok()).unwrap_or(0);
        for i in 0..secs {
            if i > 0 && i % 2 == 0 && i / 2 <= resets {
                tama_core::tama_reset(t);
                println!("   -- reset --");
            }
            if i == 2 && !frame.is_empty() {
                for &pin in &pins {
                    tama_core::machine(t).relacher(pin);
                }
                tama_core::tama_link_give(t, frame.as_ptr(), frame.len() as u32);
            }
            if let Ok(out) = std::env::var("OUT") {
                tama_core::tama_screen(t, scr.as_mut_ptr());
                let mut ppm = b"P6\n128 128\n255\n".to_vec();
                for &v in &scr {
                    ppm.extend_from_slice(&[((v >> 11) as u8 & 31) << 3, ((v >> 5) as u8 & 63) << 2, (v as u8 & 31) << 3]);
                }
                std::fs::write(format!("{out}{i:02}.ppm"), ppm).unwrap();
            }
            tama_core::tama_run(t, cps, 60_000);
            let mut d = [0u32; 4];
            tama_core::tama_debug(t, d.as_mut_ptr());
            let m = tama_core::machine(t);
            // the flash app is told by its vector table: its stack sits at 0x1801F000
            let q = &m.bus.pram.data;
            let sp0 = u32::from_le_bytes([q[0], q[1], q[2], q[3]]);
            println!("{i}: pc {:08X}, program RAM starts with stack {:08X}{}", d[0], sp0, if sp0 == 0x1801_F000 { "  <- the flash app" } else { "" });
        }
    }
}
