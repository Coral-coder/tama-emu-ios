// Where a console left alone decides to go to its power-save sleep: which words of its memory,
// held as they are, keep it awake. Prints addresses and counts only.
//   awake <dump> <key hex> <work folder> <address:bytes>...
use std::ffi::CString;
use tama_core::*;

unsafe fn run(t: *mut Tama, s: f64) { tama_run(t, (tama_cycles_per_second() as f64 * s) as u64, 600_000); }
unsafe fn tap(t: *mut Tama, pin: u32) { tama_press(t, pin); run(t, 0.12); tama_release(t, pin); }
unsafe fn parked(t: *mut Tama) -> bool { let mut d = [0u32; 3]; tama_debug(t, d.as_mut_ptr()); d[1] & 1 != 0 && d[0] < 0x4000 }

type Watch = (u32, u32);
unsafe fn look(t: *mut Tama, w: &[Watch]) -> String {
    w.iter().map(|&(a, n)| { let o = (a - 0x1800_0000) as usize; machine(t).bus.sram.data[o..o + n as usize].iter().rev().fold(0u32, |v, &b| v << 8 | b as u32).to_string() }).collect::<Vec<_>>().join(" ")
}

fn main() {
    let a: Vec<String> = std::env::args().collect();
    let key = u32::from_str_radix(&a[2], 16).unwrap();
    let quick = std::env::var("QUICK").is_ok(); // only a look whether this program itself works
    unsafe {
        let t = tama_new();
        let p = CString::new(a[1].clone()).unwrap();
        println!("load {}", tama_load(t, p.as_ptr(), key, 1));
        tama_sync_clock(t, 62_000_000);
        tama_auto_date(t, 180);
        for i in 0..if quick { 1 } else { 14u32 } { tap(t, [0x0B, 0x0B, 0x09, 0x0B, 0x0A][i as usize % 5]); run(t, if quick { 0.1 } else { 2.9 }); }
        let first = CString::new(format!("{}/first", a[3])).unwrap();
        tama_snapshot(t, first.as_ptr());
        let (unit, most) = if quick { (0.01, 0.2) } else { (0.5, 90.0) };
        let mut s = 0.0;
        while !parked(t) && s < most { run(t, unit); s += unit; }
        println!("left alone it sleeps after {s} s");

        let w: Vec<Watch> = a[4..].iter().map(|x| { let (p, n) = x.split_once(':').unwrap(); (u32::from_str_radix(p, 16).unwrap(), n.parse().unwrap()) }).collect();
        println!("words {}", a[4..].join(" "));
        for (name, pin, touch) in [("alone", 0, 0.0), ("key A at 40 s", 0x09, 40.0), ("dial at 40 s", 1, 40.0)] {
            tama_restore(t, first.as_ptr());
            println!("-- {name}");
            let mut x = 0.0;
            let end = if touch > 0.0 { 52.0 } else { s };
            while x < end {
                let fine = (touch > 0.0 && x > touch - 1.01 && x < touch + 3.0) || (touch == 0.0 && x > end - 3.0);
                println!("{x:5.1} {}", look(t, &w));
                if touch > 0.0 && (x - touch).abs() < 0.01 { if pin == 1 { tama_turn(t, 1); } else { tama_press(t, pin); } }
                if touch > 0.0 && (x - touch - 0.25).abs() < 0.01 && pin != 1 { tama_release(t, pin); }
                let d = if fine { 0.25 } else { 4.0f64.min(if touch > 0.0 && x < touch - 1.0 { touch - 1.0 - x } else { 4.0 }).max(0.25) };
                run(t, d * unit * 2.0);
                x += d;
            }
        }
        std::process::exit(0);
    }
}
