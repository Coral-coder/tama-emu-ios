// How a console left alone can be kept from its power-save sleep: which touch of its pins the
// firmware takes as "someone is here" without doing anything, and where its idle clock is.
// Prints addresses and counts only.   awake <dump> <key hex> <work folder>
use std::ffi::CString;
use tama_core::*;

const N: usize = 128 * 128;

unsafe fn run(t: *mut Tama, s: f64) {
    // QUICK: only a look whether this program itself works
    let k = if std::env::var("QUICK").is_ok() { 0.02 } else { 1.0 };
    tama_run(t, (tama_cycles_per_second() as f64 * s * k) as u64, 600_000);
}
unsafe fn tap(t: *mut Tama, pin: u32) { tama_press(t, pin); run(t, 0.12); tama_release(t, pin); }
unsafe fn heard(t: *mut Tama) -> usize {
    let (mut at, mut hz) = ([0u64; 256], [0f32; 256]);
    let n = tama_note_events(t, at.as_mut_ptr(), hz.as_mut_ptr(), 256) as usize;
    (0..n).filter(|&k| hz[k] > 0.0).count()
}
unsafe fn screen(t: *mut Tama) -> Vec<u16> { let mut fb = vec![0u16; N]; tama_screen(t, fb.as_mut_ptr()); fb }
unsafe fn words(t: *mut Tama) -> Vec<u32> {
    machine(t).bus.sram.data.chunks_exact(4).map(|c| u32::from_le_bytes([c[0], c[1], c[2], c[3]])).collect()
}

fn main() {
    let a: Vec<String> = std::env::args().collect();
    let key = u32::from_str_radix(&a[2], 16).unwrap();
    unsafe {
        let t = tama_new();
        let p = CString::new(a[1].clone()).unwrap();
        println!("load {}", tama_load(t, p.as_ptr(), key, 1));
        tama_sync_clock(t, 62_000_000);
        tama_auto_date(t, 180);
        for i in 0..14u32 { tap(t, [0x0B, 0x0B, 0x09, 0x0B, 0x0A][i as usize % 5]); run(t, 2.9); }
        run(t, 6.0);
        tap(t, 0x09);
        run(t, 2.0);
        heard(t);
        let state = CString::new(format!("{}/state", a[3])).unwrap();
        println!("snapshot {}", tama_snapshot(t, state.as_ptr()));
        let again = || { tama_restore(t, state.as_ptr()); heard(t); };

        // left alone
        again();
        let (mut s, mut seen) = (0.0, vec![]);
        while tama_sleeping(t) == 0 && s < 90.0 { run(t, 0.5); s += 0.5; if (s % 5.0) == 0.0 { seen.push(screen(t)); } }
        println!("left alone it sleeps after {s} s, {} notes", heard(t));

        // touched every 5 s in ways that should do nothing
        let c = tama_cycles_per_second() as f64;
        for (name, pins, secs) in [
            ("one line of the dial, 12 ms", vec![0x20u32], 0.012), ("the other line, 12 ms", vec![0x21], 0.012),
            ("one line, 1 ms", vec![0x20], 0.001), ("one line, 0.1 ms", vec![0x20], 0.0001),
            ("key A, 1 ms", vec![0x09], 0.001), ("key A, 0.1 ms", vec![0x09], 0.0001),
            ("push, 1 ms", vec![0x08], 0.001), ("push, 5 ms", vec![0x08], 0.005),
        ] {
            again();
            let (mut slept, mut same) = (None, vec![]);
            for i in 0..18 {
                for &p in &pins { machine(t).appuyer(p); }
                tama_run(t, (c * secs) as u64, 600_000);
                for &p in &pins { machine(t).relacher(p); }
                run(t, 5.0 - secs);
                if tama_sleeping(t) == 1 { slept = Some(i * 5 + 5); break }
                if let Some(f) = seen.get(i) { let g = screen(t); same.push(f.iter().zip(&g).filter(|(a, b)| a == b).count() * 100 / N); }
            }
            println!("{name}: sleeps {}, {} notes, picture like left alone {same:?} %", slept.map_or("never in 90 s".into(), |s: usize| format!("by {s} s")), heard(t));
        }

        // the idle clock: what counts evenly while alone and starts again with a key, or what
        // takes over such a counter's value with a key
        again();
        let mut m = vec![];
        for _ in 0..6 { m.push(words(t)); run(t, 3.0); }
        let last = words(t);
        tap(t, 0x09);
        run(t, 1.0);
        let after = words(t);
        let n = last.len();
        let step = |i: usize| -> Option<i64> {
            let d: Vec<i64> = (0..5).map(|k| m[k + 1][i].wrapping_sub(m[k][i]) as i32 as i64).collect();
            let (lo, hi) = (*d.iter().min().unwrap(), *d.iter().max().unwrap());
            (lo != 0 && hi != 0 && lo.signum() == hi.signum() && (hi - lo).abs() * 10 <= hi.abs().max(10)).then(|| d.iter().sum::<i64>() / 5)
        };
        let mut found: Vec<(usize, i64, bool)> = vec![];
        let free: Vec<i64> = (0..n).filter_map(|i| step(i).filter(|&d| { let g = after[i].wrapping_sub(last[i]) as i32 as i64; g.signum() == d.signum() && g.abs() < d.abs() })).collect();
        for i in 0..n {
            if let Some(d) = step(i) {
                let g = after[i].wrapping_sub(m[0][i]) as i32 as i64;
                if g.abs() < d.abs() * 3 { found.push((i, d, true)); }
            } else if (0..5).all(|k| m[k][i] == m[5][i]) && last[i] == m[5][i] && after[i] != last[i] {
                let g = after[i].wrapping_sub(last[i]) as i32 as i64;
                if g > 5 && free.iter().any(|&d| (g - d * 6).abs() < d.abs()) { found.push((i, g / 6, false)); }
            }
        }
        println!("{} words count evenly and go on, {} could be the idle clock", free.len(), found.len());
        for &(i, d, counts) in found.iter().take(24) {
            again();
            let start = m[0][i];
            let mut slept = None;
            for k in 0..30 {
                let v = if counts { start } else { start.wrapping_add((d as f64 / 3.0 * 2.0 * k as f64) as u32) };
                machine(t).bus.sram.data[i * 4..i * 4 + 4].copy_from_slice(&v.to_le_bytes());
                run(t, 2.0);
                if tama_sleeping(t) == 1 { slept = Some(k * 2 + 2); break }
            }
            println!("{:08X} {} {d} in 3 s: held, sleeps {}", 0x1800_0000 + i * 4, if counts { "counts" } else { "takes" }, slept.map_or("never in 60 s".into(), |s: u32| format!("by {s} s")));
        }
        std::process::exit(0);
    }
}
