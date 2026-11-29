// Talks text to a dump's serial console: sends each argument as a line at the given second and
// prints everything the console says.   console <dump> <seconds> <second>:<text> ...
use std::ffi::CString;
fn main() {
    let a: Vec<String> = std::env::args().collect();
    let secs: u64 = a[2].parse().unwrap();
    let lines: Vec<(u64, String)> = a[3..].iter().filter_map(|l| l.split_once(':')).map(|(s, t)| (s.parse().unwrap(), t.to_string())).collect();
    unsafe {
        let t = tama_core::tama_new();
        if std::env::var("BOARD").as_deref() == Ok("paradise") {
            tama_core::tama_set_board(t, 1);
        }
        let p = CString::new(a[1].clone()).unwrap();
        tama_core::tama_load(t, p.as_ptr(), 0x5AAF34FB, 1);
        let cps = tama_core::tama_cycles_per_second();
        let mut buf = vec![0u8; 65536];
        for tenth in 0..secs * 10 {
            for (s, text) in &lines {
                if *s * 10 == tenth {
                    let l = format!("{text}\r\n");
                    tama_core::tama_link_give(t, l.as_ptr(), l.len() as u32);
                    println!("[{s} s] > {text}");
                }
            }
            tama_core::tama_run(t, cps / 10, 60_000);
            let n = tama_core::tama_link_take(t, buf.as_mut_ptr(), buf.len() as u32) as usize;
            if n > 0 {
                let s: String = buf[..n].iter().map(|&b| if b == b'\n' || (0x20..0x7f).contains(&b) { b as char } else if b == b'\r' { ' ' } else { '.' }).collect();
                for l in s.lines().filter(|l| !l.trim().is_empty()) {
                    println!("[{:.1} s] {}", tenth as f64 / 10.0, l);
                }
            }
        }
    }
}
