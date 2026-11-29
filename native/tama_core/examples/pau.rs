// Sends frames (hex, one per argument) to a program on the link port and prints what comes back.
//   pau <image> <frame hex> ...
use std::ffi::CString;
fn main() {
    let a: Vec<String> = std::env::args().collect();
    unsafe {
        let t = tama_core::tama_new();
        let p = CString::new(a[1].clone()).unwrap();
        tama_core::tama_load(t, p.as_ptr(), 0x5AAF34FB, 1);
        let cps = tama_core::tama_cycles_per_second();
        tama_core::tama_run(t, cps * 2, 60_000);
        let mut buf = vec![0u8; 8192];
        for h in &a[2..] {
            let f: Vec<u8> = (0..h.len() / 2).map(|i| u8::from_str_radix(&h[2 * i..2 * i + 2], 16).unwrap()).collect();
            tama_core::tama_link_give(t, f.as_ptr(), f.len() as u32);
            tama_core::tama_run(t, cps, 60_000);
            let n = tama_core::tama_link_take(t, buf.as_mut_ptr(), buf.len() as u32) as usize;
            println!("sent {} bytes, got {} back: {}", f.len(), n, buf[..n.min(24)].iter().map(|b| format!("{b:02x}")).collect::<String>());
        }
    }
}
