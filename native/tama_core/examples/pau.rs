// Sends frames (hex, one per argument) to a program on the link port and prints what comes back.
//   pau <image> <frame hex> ...
use std::ffi::CString;
fn main() {
    let a: Vec<String> = std::env::args().collect();
    unsafe {
        let t = tama_core::tama_new();
        let p = CString::new(a[1].clone()).unwrap();
        tama_core::tama_load(t, p.as_ptr(), 0x5AAF34FB, 1);
        // KEYS=<pins hex, comma separated>: held from the start (B and C: the flash app of a hooked ROM)
        let keys: Vec<u32> = std::env::var("KEYS").ok().map(|k| k.split(',').map(|p| u32::from_str_radix(p, 16).unwrap()).collect()).unwrap_or_default();
        for &k in &keys {
            tama_core::machine(t).appuyer(k);
        }
        let cps = tama_core::tama_cycles_per_second();
        tama_core::tama_run(t, cps * 2, 60_000);
        for &k in &keys {
            tama_core::machine(t).relacher(k);
        }
        let mut buf = vec![0u8; 8192];
        for h in &a[2..] {
            let f: Vec<u8> = (0..h.len() / 2).map(|i| u8::from_str_radix(&h[2 * i..2 * i + 2], 16).unwrap()).collect();
            tama_core::tama_link_give(t, f.as_ptr(), f.len() as u32);
            let t0 = tama_core::tama_clock(t);
            let mut n = 0usize;
            // until the answer has come (and a little more), three seconds at most
            for _ in 0..300 {
                tama_core::tama_run(t, cps / 100, 60_000);
                n += tama_core::tama_link_take(t, buf.as_mut_ptr().add(n), (buf.len() - n) as u32) as usize;
                if n > 2 && buf[n - 1] == 0 {
                    break;
                }
            }
            let ms = (tama_core::tama_clock(t) - t0) * 1000 / cps;
            let _n0 = tama_core::tama_link_take(t, buf.as_mut_ptr(), buf.len() as u32) as usize;
            println!("sent {} bytes, got {} back after {ms} ms: {}", f.len(), n, buf[..n.min(48)].iter().map(|b| format!("{b:02x}")).collect::<String>());
        }
    }
}
