// Starts a dump with a key held from the reset on, and says which program ends up running.
//   bootkey <dump> <pin hex> <seconds>
use std::ffi::CString;
fn main() {
    let a: Vec<String> = std::env::args().collect();
    let pin = u32::from_str_radix(&a[2], 16).unwrap();
    let secs: u64 = a[3].parse().unwrap();
    unsafe {
        let t = tama_core::tama_new();
        if std::env::var("BOARD").as_deref() == Ok("paradise") {
            tama_core::tama_set_board(t, 1);
        }
        let p = CString::new(a[1].clone()).unwrap();
        println!("load {}", tama_core::tama_load(t, p.as_ptr(), 0x5AAF34FB, 1));
        // the key goes down on the port itself: tama_press would also wake a sleeping console
        tama_core::machine(t).appuyer(pin);
        let cps = tama_core::tama_cycles_per_second();
        for i in 0..secs {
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
