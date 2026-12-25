// What the Apple TV app asks of a real game (numbers only, for .github/workflows/real-games.yml):
// how long this machine takes for a second of the console, how short the notes of its melodies
// are, and what a console that is left alone does when it is woken from its power-save sleep at
// once.
//   real_games <dump> <key hex> <save-out> [seconds left alone]
use std::ffi::CString;
use std::time::Instant;
use tama_core::*;

const N: usize = 160 * 128;

fn main() {
    let a: Vec<String> = std::env::args().collect();
    let key = u32::from_str_radix(&a[2], 16).unwrap();
    let alone: u64 = a.get(4).map_or(300, |s| s.parse().unwrap());
    unsafe {
        let t = tama_new();
        let p = CString::new(a[1].clone()).unwrap();
        let s = CString::new(a[3].clone()).unwrap();
        println!("load {}", tama_load(t, p.as_ptr(), key, 1));
        tama_open_save(t, s.as_ptr());
        tama_sync_clock(t, 62_000_000);
        tama_auto_date(t, 180);
        let cps = tama_cycles_per_second();
        let (mut at, mut hz) = ([0u64; 64], [0f32; 64]);
        let mut fb = vec![0u16; N];

        // a minute of play: a key every few seconds
        let mut wall: Vec<f64> = vec![];
        let mut notes: Vec<(u64, f32)> = vec![];
        for i in 0..60u32 {
            let pin = [0x0B, 0x0B, 0x09, 0x0B, 0x0A][(i / 3) as usize % 5];
            let mut e = 0.0;
            for k in 0..20 {
                if i % 3 == 1 && k == 0 { tama_press(t, pin) }
                if i % 3 == 1 && k == 3 { tama_release(t, pin) }
                let t0 = Instant::now();
                tama_run(t, cps / 20, 60_000);
                e += t0.elapsed().as_secs_f64() * 1000.0;
                let n = tama_note_events(t, at.as_mut_ptr(), hz.as_mut_ptr(), 64) as usize;
                notes.extend((0..n).map(|k| (at[k], hz[k])));
            }
            if tama_sleeping(t) == 0 { wall.push(e) }
        }
        wall.sort_by(|a, b| a.partial_cmp(b).unwrap());
        println!("a console second takes: median {:.0} ms, 90% {:.0} ms, worst {:.0} ms ({} s awake)",
            wall[wall.len() / 2], wall[wall.len() * 9 / 10], wall[wall.len() - 1], wall.len());
        let mut long: Vec<f64> = notes.windows(2).filter(|w| w[0].1 > 0.0).map(|w| (w[1].0 - w[0].0) as f64 * 1000.0 / cps as f64).collect();
        long.sort_by(|a, b| a.partial_cmp(b).unwrap());
        if !long.is_empty() {
            println!("{} notes: shortest {:.0} ms, 10% {:.0} ms, median {:.0} ms, longest {:.0} ms", long.len(), long[0], long[long.len() / 10], long[long.len() / 2], long[long.len() - 1]);
        }
        println!("save {}", tama_write_save(t));

        // left alone and kept awake, as on the Apple TV: its screen stays on, and it goes on with
        // what it shows by itself, just as it does when it is not kept awake (until that sleeps)
        let mut fb2 = vec![0u16; N];
        let state = CString::new(format!("{}.state", a[3])).unwrap();
        tama_snapshot(t, state.as_ptr());
        let twin = tama_new();
        tama_load(twin, p.as_ptr(), key, 1);
        for x in [t, twin] { tama_restore(x, state.as_ptr()); tama_note_events(x, at.as_mut_ptr(), hz.as_mut_ptr(), 64); }
        std::fs::remove_file(format!("{}.state", a[3])).ok();
        tama_stay_awake(t, 1);
        let (mut dark, mut worst, mut slept, mut heard) = (0.0f64, 0.0f64, 0, 0);
        let (mut own, mut same) = (None, true);
        for i in 0..alone * 20 {
            tama_run(t, cps / 20, 60_000);
            tama_screen_full(t, fb.as_mut_ptr(), N as u32);
            dark = if fb.iter().all(|&v| v == 0) { dark + 0.05 } else { 0.0 };
            worst = worst.max(dark);
            slept += (tama_sleeping(t) == 1) as i32;
            heard += tama_note_events(t, at.as_mut_ptr(), hz.as_mut_ptr(), 64);
            if own.is_none() {
                tama_run(twin, cps / 20, 60_000);
                tama_screen_full(twin, fb2.as_mut_ptr(), N as u32);
                if tama_sleeping(twin) == 1 { own = Some(i as f64 / 20.0) } else if fb2.iter().any(|&v| v != 0) { same &= fb == fb2 }
            }
        }
        println!("by itself it sleeps after {:.0} s; kept awake: asleep {slept} times in {alone} s, dark for {worst:.2} s at most, {heard} changes of the note, the same pictures until then: {same}", own.unwrap_or(-1.0));
        let good = slept == 0 && worst < 0.5;
        if !good { println!("NOT AWAKE") }
        println!("save {}", tama_write_save(t));
        tama_free(t);
        if !good { std::process::exit(1) }
    }
}
