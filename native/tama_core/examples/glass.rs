// What would the Paradise's panel show? A model of its controller (the ST7735 family, 132
// columns of memory, the glass at columns 2..129 and rows 1..128): the direction byte (MADCTL)
// and the window the firmware sets are followed on the panel's SPI, and the pixels of the last
// frame are laid out as the controller would. Writes the glass as a PPM picture.
//   glass <dump> <seconds> <out.ppm> [second:pin ...]      (BOARD=paradise for another board's dump)
use std::ffi::CString;
fn main() {
    let a: Vec<String> = std::env::args().collect();
    let secs: u64 = a[2].parse().unwrap();
    let keys: Vec<(u64, u32)> = a.iter().skip(4).filter_map(|k| k.split_once(':')).map(|(s, p)| (s.parse().unwrap(), u32::from_str_radix(p, 16).unwrap())).collect();
    unsafe {
        let t = tama_core::tama_new();
        if std::env::var("BOARD").as_deref() == Ok("paradise") {
            tama_core::tama_set_board(t, 1);
        }
        let p = CString::new(a[1].clone()).unwrap();
        tama_core::tama_load(t, p.as_ptr(), 0x5AAF34FB, 1);
        let cps = tama_core::tama_cycles_per_second();
        {
            let m = tama_core::machine(t);
            m.bus.mmio_trace.log_pc = Some((0, u32::MAX));
            m.bus.mmio_trace.log_ecritures_seules = true;
        }
        let (mut madctl, mut cas, mut ras) = (0u8, [0u8; 4], [0u8; 4]);
        let (mut dc, mut cmd, mut n, mut p0) = (1u32, 0u8, 0usize, 0xFFFF_FFFFu32);
        for tick in 0..secs * 100 {
            for &(s, pin) in &keys {
                if s * 100 == tick {
                    tama_core::tama_press(t, pin);
                }
                if s * 100 + 40 == tick {
                    tama_core::tama_release(t, pin);
                }
            }
            tama_core::tama_run(t, cps / 100, 60_000);
            let m = tama_core::machine(t);
            for e in m.bus.mmio_trace.log.drain(..) {
                if e.addr == 0x4001_8000 {
                    p0 = e.value;
                    dc = p0 >> 5 & 1;
                } else if e.addr == 0x4000_E01C {
                    if dc == 0 {
                        cmd = e.value as u8;
                        n = 0;
                    } else {
                        match cmd {
                            0x36 if n == 0 => madctl = e.value as u8,
                            0x2A if n < 4 => cas[n] = e.value as u8,
                            0x2B if n < 4 => ras[n] = e.value as u8,
                            _ => {}
                        }
                        n += 1;
                    }
                }
            }
        }
        let (xs, xe) = (u16::from_be_bytes([cas[0], cas[1]]) as usize, u16::from_be_bytes([cas[2], cas[3]]) as usize);
        let (ys, ye) = (u16::from_be_bytes([ras[0], ras[1]]) as usize, u16::from_be_bytes([ras[2], ras[3]]) as usize);
        println!("MADCTL {madctl:02X} (MY {} MX {} MV {} BGR {}), columns {xs}..{xe}, rows {ys}..{ye}", madctl >> 7, madctl >> 6 & 1, madctl >> 5 & 1, madctl >> 3 & 1);
        // the stream of the last frame, as the display buffer holds it
        let m = tama_core::machine(t);
        let stream = &m.periph.display.vram;
        let (mv, mx, my) = (madctl & 0x20 != 0, madctl & 0x40 != 0, madctl & 0x80 != 0);
        let mut mem = vec![0u16; 132 * 162];
        let mut i = 0;
        'fill: for v in ys..=ye {
            for u in xs..=xe {
                if i >= stream.len() {
                    break 'fill;
                }
                let (col, row) = if mv { (v, u) } else { (u, v) };
                let x = if mx { 131usize.wrapping_sub(col) } else { col };
                let y = if my { 161usize.wrapping_sub(row) } else { row };
                if x < 132 && y < 162 {
                    mem[y * 132 + x] = stream[i];
                }
                i += 1;
            }
        }
        let mut ppm = b"P6\n128 128\n255\n".to_vec();
        for gy in 0..128 {
            for gx in 0..128 {
                let v = mem[(gy + 1) * 132 + gx + 2];
                ppm.extend_from_slice(&[((v >> 11) as u8 & 31) << 3, ((v >> 5) as u8 & 63) << 2, (v as u8 & 31) << 3]);
            }
        }
        std::fs::write(&a[3], ppm).unwrap();
    }
}
