// Holds a key down and reports where the program is, every quarter of a second of console time.
//   hold <image> <pin hex> <seconds>
use std::ffi::CString;
fn main() {
    let a: Vec<String> = std::env::args().collect();
    let pin = u32::from_str_radix(&a[2], 16).unwrap();
    let secs: u64 = a[3].parse().unwrap();
    unsafe {
        let t = tama_core::tama_new();
        let p = CString::new(a[1].clone()).unwrap();
        println!("load {}", tama_core::tama_load(t, p.as_ptr(), 0x5AAF34FB, 1));
        let cps = tama_core::tama_cycles_per_second();
        tama_core::tama_run(t, cps * 2, 60_000);
        let mut d = [0u32; 4];
        tama_core::tama_debug(t, d.as_mut_ptr());
        println!("before: pc {:08X}", d[0]);
        tama_core::tama_press(t, pin);
        let mut last = 0;
        for i in 0..secs * 4 {
            tama_core::tama_run(t, cps / 4, 60_000);
            tama_core::tama_debug(t, d.as_mut_ptr());
            if d[0] & !0x3F != last {
                println!("{:5.2} s: pc {:08X} running {}", (i + 1) as f64 / 4.0, d[0], tama_core::tama_running(t));
                last = d[0] & !0x3F;
            }
        }
    }
}
