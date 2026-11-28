// Lets a dump go to sleep, then wakes it with keys held and says which program runs.
//   wakekeys <dump> <pins hex, comma separated> <hold ms>
use std::ffi::CString;
fn main() {
    let a: Vec<String> = std::env::args().collect();
    let pins: Vec<u32> = a[2].split(',').filter(|p| !p.is_empty()).map(|p| u32::from_str_radix(p, 16).unwrap()).collect();
    let hold: u64 = a[3].parse().unwrap();
    unsafe {
        let t = tama_core::tama_new();
        let p = CString::new(a[1].clone()).unwrap();
        tama_core::tama_load(t, p.as_ptr(), 0x5AAF34FB, 1);
        let cps = tama_core::tama_cycles_per_second();
        let mut s = 0;
        while tama_core::tama_sleeping(t) == 0 && s < 300 {
            tama_core::tama_run(t, cps, 60_000);
            s += 1;
        }
        println!("asleep after {s} s: {}", tama_core::tama_sleeping(t));
        for &pin in &pins {
            tama_core::tama_press(t, pin);
        }
        // (the app's first press only wakes the console; on the toy the keys are simply still down)
        for &pin in &pins {
            tama_core::machine(t).appuyer(pin);
        }
        tama_core::tama_run(t, cps * hold / 1000, 60_000);
        for &pin in &pins {
            tama_core::tama_release(t, pin);
        }
        tama_core::tama_run(t, cps * 3, 60_000);
        let q = &tama_core::machine(t).bus.pram.data;
        let sp0 = u32::from_le_bytes([q[0], q[1], q[2], q[3]]);
        println!("after waking with {:?} held {hold} ms: {}", a[2], if sp0 == 0x1801_F000 { "the flash app" } else { "the game" });
    }
}
