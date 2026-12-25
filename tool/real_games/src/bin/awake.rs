// Where a console left alone decides to go to its power-save sleep: which words of its memory,
// held as they are, keep it awake. Prints addresses and counts only.
//   awake <dump> <key hex> <work folder>
use std::collections::HashSet;
use std::ffi::CString;
use tama_core::*;

unsafe fn run(t: *mut Tama, s: f64) { tama_run(t, (tama_cycles_per_second() as f64 * s) as u64, 600_000); }
unsafe fn tap(t: *mut Tama, pin: u32) { tama_press(t, pin); run(t, 0.12); tama_release(t, pin); }
unsafe fn parked(t: *mut Tama) -> bool { let mut d = [0u32; 3]; tama_debug(t, d.as_mut_ptr()); d[1] & 1 != 0 && d[0] < 0x4000 }

/// The address and width an instruction loads from, when it is a load.
unsafe fn load(t: *mut Tama) -> Option<(u32, u32)> {
    let m = machine(t);
    let pc = m.cpu.regs.pc;
    let w = m.bus.read_u16(pc, &mut m.periph, &m.cpu.nvic) as u32;
    let r = |i: u32| m.cpu.regs.get_reg(i as usize as _);
    let (rn, i5) = (r(w >> 3 & 7), w >> 6 & 31);
    match w >> 11 {
        0b01101 => return Some((rn.wrapping_add(i5 * 4), 4)),
        0b01111 => return Some((rn.wrapping_add(i5), 1)),
        0b10001 => return Some((rn.wrapping_add(i5 * 2), 2)),
        _ => {}
    }
    match w >> 9 {
        0b0101100 => return Some((rn.wrapping_add(r(w >> 6 & 7)), 4)),
        0b0101101 | 0b0101111 => return Some((rn.wrapping_add(r(w >> 6 & 7)), 2)),
        0b0101110 | 0b0101011 => return Some((rn.wrapping_add(r(w >> 6 & 7)), 1)),
        _ => {}
    }
    let size = match w & 0xFF70 { 0xF810 | 0xF890 => 1, 0xF830 | 0xF8B0 => 2, 0xF850 | 0xF8D0 => 4, 0xF910 | 0xF990 => 1, 0xF930 | 0xF9B0 => 2, _ => return None };
    let n = w & 15;
    if n == 15 { return None }
    let w2 = m.bus.read_u16(pc + 2, &mut m.periph, &m.cpu.nvic) as u32;
    let b = r(n);
    if w & 0x80 != 0 { return Some((b.wrapping_add(w2 & 0xFFF), size)) }
    if w2 & 0x800 == 0 { return Some((b.wrapping_add(r(w2 & 15) << (w2 >> 4 & 3)), size)) }
    let i = w2 & 0xFF;
    Some((if w2 & 0x400 == 0 { b } else if w2 & 0x200 != 0 { b.wrapping_add(i) } else { b.wrapping_sub(i) }, size))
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
        let late = CString::new(format!("{}/late", a[3])).unwrap();
        tama_snapshot(t, first.as_ptr());
        let (unit, most) = if quick { (0.01, 0.2) } else { (0.5, 90.0) };
        let mut s = 0.0;
        while !parked(t) && s < most { run(t, unit); s += unit; }
        println!("left alone it sleeps after {s} s");
        tama_restore(t, first.as_ptr());
        run(t, (s - 13.0 * unit * 2.0).max(0.0));
        tama_snapshot(t, late.as_ptr());

        // what runs in the last seconds and did not run before, and what was read just before it
        let place = |pc: u32| if pc < 0x10_0000 { pc as usize / 2 } else { 0x8_0000 + (pc as usize & 0xFF_FFFF) / 2 };
        let mut seen = vec![false; 0x8_0000 + 0x80_0000];
        let cps = tama_cycles_per_second();
        let start = machine(t).cpu.cycles;
        let at = |t: *mut Tama| (machine(t).cpu.cycles - start) as f64 / cps as f64;
        while at(t) < 10.0 * unit * 2.0 && !parked(t) { seen[place(machine(t).cpu.regs.pc)] = true; step_one(t); }
        let mut ring = vec![(0u32, 0u32, 0u32); 24];
        let (mut k, mut found, mut have, mut news) = (0usize, vec![], HashSet::new(), 0);
        while at(t) < 14.0 * unit * 2.0 && !parked(t) && news < 4000 {
            let pc = machine(t).cpu.regs.pc;
            if !seen[place(pc)] {
                seen[place(pc)] = true;
                news += 1;
                for &(from, adr, n) in ring.iter().rev() {
                    if (0x1800_0000..0x1804_0000).contains(&adr) && have.insert(adr) { found.push((adr, n, from, at(t))) }
                }
            }
            if let Some((adr, n)) = load(t) { ring[k % 24] = (pc, adr, n); k += 1 }
            step_one(t);
        }
        println!("{news} places run for the first time, {} words read before them, {:.2} s in", found.len(), at(t));

        // each held as it was, ten seconds before
        let mut won = 0;
        for &(adr, n, from, when) in found.iter().take(if quick { 3 } else { 150 }) {
            tama_restore(t, late.as_ptr());
            let o = (adr - 0x1800_0000) as usize;
            let was = machine(t).bus.sram.data[o..o + n as usize].to_vec();
            let mut slept = false;
            for _ in 0..if quick { 2 } else { 180 } {
                run(t, 0.1);
                machine(t).bus.sram.data[o..o + n as usize].copy_from_slice(&was);
                if parked(t) { slept = true; break }
            }
            if !slept {
                won += 1;
                let v = was.iter().rev().fold(0u32, |v, &b| v << 8 | b as u32);
                println!("{adr:08X} ({n} bytes, was {v:X}) read at {from:08X}, first at {when:.2} s: held, it stays awake");
            }
        }
        println!("{won} keep it awake");
        std::process::exit(0);
    }
}
