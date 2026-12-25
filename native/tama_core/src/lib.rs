//! Native core of the Tama app.
//!
//! The Tamagotchi Paradise emulator is Capybara by infinition (GPL-3.0,
//! third_party/capybara): an ARMv7-M core with the Sonix SNC73410 peripherals, running the real
//! firmware from a 16 MB flash dump. Its `emulator` module is compiled here as it is; this file
//! only adds a C ABI for the app (Dart FFI on iOS and Android).

#![allow(clippy::missing_safety_doc)]

#[path = "../../../third_party/capybara/src/emulator/mod.rs"]
pub mod emulator;
#[path = "../../../third_party/capybara/src/touches.rs"]
pub mod touches;
pub mod recomp;

use std::ffi::{c_char, CStr};
use std::path::PathBuf;
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::Arc;
use std::time::{Duration, Instant};

use emulator::peripherals::snsys::CYCLES_PAR_SECONDE;
use emulator::{Machine, StepResult};

pub struct Tama {
    m: Machine,
    // the firmware's pin-read function (found by its bytes): read on the screen's TE pin, it is
    // the wait for the next frame, which the run skips instead of emulating poll after poll
    lecture_broche: Option<u32>,
    lecture_cherchee: u64,
    attentes_sautees: u64,
    recomp: recomp::Recomp,
    /// Values held by the memory tool: (region, address, bytes), put back after every slice.
    gels: Vec<(u32, u32, Vec<u8>)>,
    /// Off: Capybara's interpreter alone (for comparisons).
    pub recomp_on: bool,
    // sound, followed as Capybara does: the voice table is looked up at the start of every sound
    son_jouait: bool,
    derniere_recherche: u64,
    note_perimee: f32,
    perimee_jusqu: u64,
    note: f32,      // the note playing now
    note_vue: f32,  // the last note heard during the last run (short notes are not lost)
    sons: u32,      // sounds started so far (the app notices calls with it)
    // the date screens of a new start, confirmed by themselves (the form is filled in from the clock)
    auto_jusqu: u64,
    auto_prochain: u64,
    auto_relache: u64,
    auto_n: u32,
    drapeau: u32,               // address of the sound flag (0: not looked up yet)
    veille_depuis: Option<u64>, // since when the core sits parked, powered off
    redemarrages: u32,
    reveils: u32,
    veilles_sautees: u64, // console cycles skipped while asleep (for the record)
    // the dial: queued steps, played on the encoder lines in emulated time
    tours: std::collections::VecDeque<bool>,
    phase: u8,
    phase_a: u64,
    // the pet's record in RAM (the settings block's working copy) and the care kept up by itself
    bloc: Option<(usize, usize)>, // (RAM offset of the block, offset of the pet in it)
    soins_auto: u32,
    soins_a: u64,
    /// Kept awake (tama_stay_awake): the next look at the idle timer, and for each place it may be
    /// at: its last value and for how many seconds it has counted like it.
    eveil: bool,
    eveil_a: u64,
    oisif: [(u16, u8); 4],
    boucle: (u32, u64, u32, u32), // a spin loop (pc, since, hits, frames): waiting for the watchdog
    // a second program behind a boot loader (see `etage2`): (armed, writes of the engine's control
    // register seen, blocks done, instructions since the last block)
    etage2: (bool, u64, u32, u32),
    // every change of the note, with the console's clock at that moment (for a player that keeps time)
    horloge: u64,
    notes: std::collections::VecDeque<(u64, f32)>,
    note_dite: f32,
    /// Run a firmware of the wide-panel boards as if it sat on the Paradise's board (its pins,
    /// its panel): to try such a firmware patched for the Paradise.
    carte_paradise: bool,
    /// The first program as the chip's loader put it into the program RAM: every reset loads it
    /// anew there (a program that was started from it, or over it, is gone after a reset).
    pram_depart: Vec<u8>,
    // the pages of the dump the loader decrypted (the startup code), as they are in the file
    pages_du_fichier: Vec<(usize, Vec<u8>)>,
    /// The reset under way was asked by the program (the program RAM stays as it is).
    reset_doux: bool,
    /// The dump is of the kind with a second program (whatever board it runs on).
    etage2_type: bool,
    /// The panel lies on its side (the boards with a second program): the screen is given turned.
    couche: bool,
}

unsafe fn path_of(p: *const c_char) -> Option<PathBuf> {
    if p.is_null() {
        return None;
    }
    CStr::from_ptr(p).to_str().ok().map(PathBuf::from)
}

#[no_mangle]
pub extern "C" fn tama_new() -> *mut Tama {
    Box::into_raw(Box::new(Tama {
        m: Machine::new(),
        lecture_broche: None,
        lecture_cherchee: 0,
        attentes_sautees: 0,
        recomp: recomp::Recomp::default(),
        gels: Vec::new(),
        recomp_on: true,
        son_jouait: false,
        derniere_recherche: 0,
        note_perimee: 0.0,
        perimee_jusqu: 0,
        note: 0.0,
        note_vue: 0.0,
        sons: 0,
        auto_jusqu: 0,
        auto_prochain: 0,
        auto_relache: 0,
        auto_n: 0,
        drapeau: 0,
        veille_depuis: None,
        boucle: (0, 0, 0, 0),
        etage2: (false, 0, 0, 0),
        couche: false,
        etage2_type: false,
        pram_depart: Vec::new(),
        pages_du_fichier: Vec::new(),
        reset_doux: false,
        carte_paradise: false,
        horloge: 0,
        notes: std::collections::VecDeque::new(),
        note_dite: 0.0,
        redemarrages: 0,
        veilles_sautees: 0,
        reveils: 0,
        tours: std::collections::VecDeque::new(),
        phase: 0,
        phase_a: 0,
        bloc: None,
        soins_auto: 0,
        soins_a: 0,
        eveil: false,
        eveil_a: 0,
        oisif: [(0, 0); 4],
    }))
}

#[no_mangle]
pub unsafe extern "C" fn tama_free(t: *mut Tama) {
    if !t.is_null() {
        let mut b = Box::from_raw(t);
        let _ = b.m.ecrire_sauvegarde();
    }
}

/// Loads a 16 MB dump with its device key (has_key 0: try without). Returns 1 when the firmware
/// can boot, 0 when it stays encrypted (key needed), -1 on error.
#[no_mangle]
pub unsafe extern "C" fn tama_load(t: *mut Tama, dump: *const c_char, key: u32, has_key: i32) -> i32 {
    let t = &mut *t;
    let Some(p) = path_of(dump) else { return -1 };
    t.m.device_key = if has_key != 0 { Some(key) } else { None };
    match t.m.load_firmware_file(&p) {
        Ok(r) => {
            // The loader decrypts the startup code in place. An export must give it back as the
            // file has it: flashed in clear under a table that says scrambled, the toy stays dead.
            let fichier = std::fs::read(&p).unwrap_or_default();
            t.pages_du_fichier = fichier
                .chunks(0x1000)
                .zip(t.m.bus.flash.data.chunks(0x1000))
                .enumerate()
                .filter(|(_, (a, b))| a != b)
                .map(|(i, (a, _))| (i * 0x1000, a.to_vec()))
                .collect();
            // The dumps were read with a weak battery flag set: without this the firmware shows its
            // battery message and switches off (as Capybara does on load).
            t.m.remplacer_la_pile();
            t.pram_depart = t.m.bus.pram.data.clone();
            t.armer_etage2();
            if r.bootable { 1 } else { 0 }
        }
        Err(_) => -1,
    }
}

/// Follows a save file (the game's flash pages). Returns 1 when it existed and was applied,
/// 0 for a new game, -1 on error. The firmware restarts on the save.
#[no_mangle]
pub unsafe extern "C" fn tama_open_save(t: *mut Tama, path: *const c_char) -> i32 {
    let t = &mut *t;
    let Some(p) = path_of(path) else { return -1 };
    let r = t.m.ouvrir_sauvegarde(p);
    t.m.remplacer_la_pile();
    let running = t.m.is_running;
    t.m.reset();
    t.m.is_running = running;
    t.armer_etage2();
    match r {
        Ok(true) => 1,
        Ok(false) => 0,
        Err(_) => -1,
    }
}

/// Writes the save when the game changed its flash. 1 written, 0 nothing to do, -1 error.
#[no_mangle]
pub unsafe extern "C" fn tama_write_save(t: *mut Tama) -> i32 {
    let t = &mut *t;
    if !t.m.sauvegarde_a_ecrire() {
        return 0;
    }
    match t.m.ecrire_sauvegarde() {
        Ok(()) => 1,
        Err(_) => -1,
    }
}

/// Runs the console for up to `cycles` CPU cycles (96 000 000 per second), at most `budget_ms`
/// of real time. Returns the cycles done.
#[no_mangle]
pub unsafe extern "C" fn tama_run(t: *mut Tama, cycles: u64, budget_ms: u32) -> u64 {
    let t = &mut *t;
    if !t.m.is_running {
        return 0;
    }
    let t0 = Instant::now();
    let limit = Duration::from_millis(budget_ms.max(1) as u64);
    t.note_vue = 0.0;
    // short slices: the sound is looked at after each, and a note's start and end are heard to
    // the millisecond
    t.m.instructions_per_frame = 2_000;
    let mut done: u64 = 0;
    while done < cycles && t0.elapsed() < limit {
        // Deep sleep: the core is parked until the clock block's alarm (or a key) wakes it, and
        // only the seconds counter runs. Running the parked loop instruction by instruction would
        // burn the phone's battery for nothing: the time is skipped ahead instead, a tenth of a
        // second at a time, so the alarm rings on time and the firmware wakes as on the toy.
        if t.saut_de_veille() {
            // straight to the alarm (or 10 s at a time): nothing else can happen while parked
            let pas = (cycles - done).min(t.cycles_avant_alarme()).min(10 * CYCLES_PAR_SECONDE as u64).max(1);
            t.m.periph.snsys.tick(pas as u32);
            if t.m.periph.snsys.reveil_demande {
                // the clock's alarm woke it, not a key: the power block says so (a key wake left
                // its flag standing would make the firmware light the screen as for a key)
                use emulator::peripherals::PmuController as Pmu;
                let st = &mut t.m.periph.pmu.status;
                *st = (*st & !Pmu::FLAG_WAKEUP_PIN) | Pmu::FLAG_RTC | Pmu::FLAG_WAKEUP_INT;
            }
            t.m.cpu.cycles += pas;
            done += pas;
            t.horloge += pas;
            t.veilles_sautees += pas;
            continue;
        }
        let avant = t.m.cpu.cycles;
        if !t.tranche(avant + (cycles - done)) {
            break;
        }
        let apres = t.m.cpu.cycles;
        if apres < avant {
            // a wake from deep sleep resets the core, and its cycle counter with it
            t.reveils += 1;
            done += apres;
            t.horloge += apres;
            t.recaler();
        } else {
            done += apres - avant;
            t.horloge += apres - avant;
        }
        t.suivre_le_son();
        t.date_auto();
        t.suivre_la_veille();
        t.tourner();
        t.soigner();
        t.rester_eveille();
        t.geler();
    }
    done
}

/// What Capybara's core does with the cycles of its instructions (entretenir_peripheriques).
fn entretenir(m: &mut Machine, e: u32) {
    use emulator::peripherals::{adc_pile, gpio_port};
    let c = &mut m.cpu;
    let p = &mut m.periph;
    c.nvic.tick_systick(e);
    if p.port1.tick(e) {
        c.nvic.request_irq(gpio_port::PORT1_IRQ);
    }
    if let Some(irq) = p.tic.tick(e) {
        c.nvic.request_irq(irq);
    }
    if p.adc_pile.irq_a_lever | p.adc_pile.tick(e) {
        p.adc_pile.irq_a_lever = false;
        c.nvic.request_irq(adc_pile::IRQ);
    }
    if p.timers.tick(e) {
        c.nvic.request_irq(16);
    }
    p.uart.tick(e, CYCLES_PAR_SECONDE as u32);
    if p.uart.irq_pending {
        c.nvic.request_irq(37);
    }
    p.snsys.tick(e);
}

/// Care bits of tama_care / tama_auto_care.
pub const SOIN_REPAS: u32 = 1;
pub const SOIN_JEU: u32 = 2;
pub const SOIN_REMEDE: u32 = 4;
/// Removes the poop.
pub const SOIN_MENAGE: u32 = 8;
/// Puts the pet on screen to sleep.
pub const SOIN_DODO: u32 = 16;
/// Wakes the pet on screen.
pub const SOIN_REVEIL: u32 = 32;
/// Lets a pet that still cries, sulks or looks sick after the care look content again.
pub const SOIN_HUMEUR: u32 = 64;

// The pet's behaviour on the field, as the firmware numbers it (the same on every edition seen:
// Water, Jade, Tropical, Neon). It picks the idle animation; the game sets it when it builds the
// field, when a meter crosses a limit and at bedtime, and reads it whenever the pet goes back to
// idling (after the dial was touched, for one).
const C_DODO: u16 = 0x02; // asleep (Zzz)
const C_NORMAL: u16 = 0x07; // hunger 3..4
const C_FACHE: u16 = 0x0C; // happiness 5 or less
const C_CONTENT: u16 = 0x0D; // hunger 5 or more, happiness 10 or more
const C_PLEURE: u16 = 0x0E; // hunger 2 or less
const C_MALADE: u16 = 0x17; // sick (the skull)
const C_APPEL: u16 = 0x1B; // crying for the first care, after hatching

/// The pet's condition, at +0x10 of its record, as the firmware numbers and names it: 0 normal,
/// 1 looked after by the sitter hired in the lab, 2 a cold, 3 an injury, 4 to 6 on its way to
/// death and dead, 7 ascended. The hired sitter is nothing but this 1: whoever writes over it
/// sends the sitter away.
const E_GARDE: u8 = 1;
/// The time of day at which the sitter leaves.
const FIN_DE_GARDE: u32 = 19 * 3600;
const COMPORTEMENTS: [u16; 7] = [C_DODO, C_NORMAL, C_FACHE, C_CONTENT, C_PLEURE, C_MALADE, C_APPEL];

impl Tama {
    /// The memory tool's held values, written back over whatever the game did.
    fn geler(&mut self) {
        if self.gels.is_empty() {
            return;
        }
        let gels = std::mem::take(&mut self.gels);
        for (r, a, v) in &gels {
            if let Some(m) = memoire(&mut self.m, *r) {
                let a = *a as usize;
                if a + v.len() <= m.len() && &m[a..a + v.len()] != &v[..] {
                    m[a..a + v.len()].copy_from_slice(v);
                    if *r == MEM_FLASH {
                        self.m.bus.flash.revision += 1;
                    }
                }
            }
        }
        self.gels = gels;
    }

    /// Bytes of the firmware's GPIO pin-read function (r0 = port << 4 | pin), the same in every
    /// edition (Water, Land, Sky, Jade: 0x5D0C, Tropical, Glacier: 0x58C4, Neon: 0x5CEC).
    const LECTURE_BROCHE: [u8; 10] = [0x87, 0xB0, 0x8D, 0xF8, 0x1B, 0x00, 0x05, 0x91, 0x04, 0x92];
    /// The screen's TE line, port 1 pin 10, as the firmware names it.
    const BROCHE_TE: u32 = 0x1A;

    /// The TE line as this board has it: the wide-panel boards have it on port 1 pin 12.
    fn broche_te(&self) -> u32 {
        if self.couche {
            0x1C
        } else {
            Self::BROCHE_TE
        }
    }

    /// The keys as this board has them. The app names them by the Paradise's pins (A 0x09,
    /// B 0x0B, C 0x0A); the wide-panel boards have them on port 1, pins 15, 14 and 13.
    fn broche_touche(&self, pin: u32) -> u32 {
        match (self.couche, pin) {
            (true, 0x09) => 0x1F,
            (true, 0x0B) => 0x1E,
            (true, 0x0A) => 0x1D,
            _ => pin,
        }
    }

    /// Looks for the pin-read function in program memory (once the boot has filled it).
    fn chercher_lecture(&mut self) {
        let now = self.m.cpu.cycles;
        if self.lecture_broche.is_some() || now < self.lecture_cherchee {
            return;
        }
        self.lecture_cherchee = now + 2 * CYCLES_PAR_SECONDE as u64;
        let m = &mut self.m;
        let mut code = vec![0u8; 0x10000];
        for i in (0..0x10000u32).step_by(2) {
            let w = m.bus.read_u16(i, &mut m.periph, &m.cpu.nvic);
            code[i as usize] = w as u8;
            code[i as usize + 1] = (w >> 8) as u8;
        }
        let sig = Self::LECTURE_BROCHE;
        let mut trouve = (0..code.len() - sig.len()).step_by(2).filter(|&i| code[i..i + sig.len()] == sig);
        if let (Some(a), None) = (trouve.next(), trouve.next()) {
            self.lecture_broche = Some(a as u32);
        }
    }

    /// One slice of the console, instruction by instruction (what Capybara's run_frame does),
    /// except that a read of the TE pin skips the time until the pin changes. False when the
    /// core stopped.
    // ---- a second program behind a boot loader ----
    //
    // Some firmwares of this chip are two programs: the one the chip's own loader starts is a
    // boot loader, and the flash holds a second, separately encrypted program behind a header
    // "SN_FWIN" at 0x100000. The boot loader decrypts it into the program RAM with the chip's AES
    // engine (0x40029000) and jumps into it. Capybara has no model of that engine, and it is not
    // ours to change, so the engine is played here: while such a boot loader runs, the core goes
    // instruction by instruction and watches the engine's registers in Capybara's record of
    // accesses to registers it does not know.
    //
    // The engine, as the boot loader's driver uses it: control at +0 (bit 0 starts, bits 28-29 the
    // key size 128/192/256), busy at +4, source and destination addresses at +0x10 and +0x14, the
    // length minus 16 at +0x18, the key words at +0x1C.. +0x28, +0x40, +0x44, +0x80, +0x84. A block
    // goes in and comes out with its 16 bytes in reverse order, and the key is the words from the
    // last to the first, each with its high byte first.

    const AES_BASE: u32 = 0x4002_9000;

    fn armer_etage2(&mut self) {
        let f = &self.m.bus.flash.data;
        let la = f.len() > 0x101000 && &f[0x100000..0x100007] == b"SN_FWIN";
        // a dump of that kind made over for the Paradise's board says so itself (tool/mylab_on_paradise.py)
        const MARQUE: &[u8] = b"TAMA: MY LAB FOR THE PARADISE BOARD";
        if la && f.len() > 0x195200 && &f[0x195110..0x195110 + MARQUE.len()] == MARQUE {
            self.carte_paradise = true;
        }
        self.etage2 = (la, 0, 0, 0);
        self.etage2_type = la;
        self.couche = la && !self.carte_paradise;
        if la {
            self.lecture_broche = None;
            self.lecture_cherchee = 0;
        }
        let t = &mut self.m.bus.mmio_trace;
        t.enabled = la;
        if la {
            t.unknown.clear();
            t.all.clear();
        }
        t.forcees.remove(&Self::AES_BASE);
        // this board has the screen's frame signal on P1.12, where the Paradise has it on P1.10
        if la && self.carte_paradise {
            // such a firmware on the Paradise's own board: frame signal on P1.10, a panel of
            // 128 x 128 that shows the first 128 lines of what is sent
            use emulator::peripherals::gpio_port::TE_DEMI_PERIODE;
            self.m.periph.port1.periodique = Some((10, TE_DEMI_PERIODE));
            // (the frames stay 160 lines long: the buffer takes them whole, and the screen
            // given out is its first 128 lines, as that panel would show them)
            if self.m.periph.display.vram.len() != 128 * 160 {
                self.m.periph.display.vram = vec![0; 128 * 160];
            }
        }
        if self.couche {
            use emulator::peripherals::gpio_port::TE_DEMI_PERIODE;
            self.m.periph.port1.periodique = Some((12, TE_DEMI_PERIODE));
            // and a panel of 128 x 160: the frames the firmware sends are that long
            if self.m.periph.display.vram.len() != 128 * 160 {
                self.m.periph.display.vram = vec![0; 128 * 160];
            }
        }
    }

    /// The wide panel (128 x 160, mounted a quarter turn round) as the 160 x 128 picture seen.
    fn ecran_large(&mut self, o: &mut [u16]) -> bool {
        let d = &mut self.m.periph.display;
        if d.vram.len() >= 128 * 160 {
            for y in 0..128 {
                for x in 0..160 {
                    o[y * 160 + x] = d.vram[(159 - x) * 128 + y];
                }
            }
        }
        let changed = d.dirty;
        d.dirty = false;
        changed
    }

    fn tranche_etage2(&mut self, jusqu: u64) -> bool {
        if !self.m.is_running {
            return false;
        }
        let mut left = self.m.instructions_per_frame;
        while left > 0 && self.m.cpu.cycles < jusqu {
            match self.m.step() {
                StepResult::Ok(_) => {}
                _ => {
                    self.m.is_running = false;
                    return false;
                }
            }
            left -= 1;
            let Some(c) = self.m.bus.mmio_trace.unknown.get(&Self::AES_BASE) else { continue };
            let (ecrits, val) = (c.writes, c.last_write);
            if ecrits == self.etage2.1 {
                // the second program runs from the program RAM once the engine has been quiet a while
                if self.etage2.2 > 0 {
                    self.etage2.3 += 1;
                    if self.etage2.3 > 200_000 && self.m.cpu.regs.pc < 0x1_0000 {
                        self.etage2.0 = false;
                        let t = &mut self.m.bus.mmio_trace;
                        t.enabled = false;
                        t.unknown.clear();
                        t.all.clear();
                        t.forcees.remove(&Self::AES_BASE);
                        self.recomp.clear();
                        break;
                    }
                }
                continue;
            }
            self.etage2.1 = ecrits;
            // the driver reads the register back and changes single fields: it keeps what was
            // written, less the start bits, which fall back by themselves
            let garde = self.m.bus.mmio_trace.forcees.get(&Self::AES_BASE).copied().unwrap_or(0);
            let tout = (garde & !0xF000_00F0) | (val & !5) | (if val & 0xF000_0000 != 0 { 0 } else { garde & 0x3000_0000 }) | (if val & 0xF0 != 0 { 0 } else { garde & 0xF0 });
            self.m.bus.mmio_trace.forcees.insert(Self::AES_BASE, tout & !5);
            if val & 1 != 0 {
                self.bloc_aes(tout);
                self.etage2.2 += 1;
                self.etage2.3 = 0;
            }
        }
        true
    }

    fn bloc_aes(&mut self, ctrl: u32) {
        use emulator::aes::Aes;
        let reg = |t: &Tama, o: u32| t.m.bus.mmio_trace.unknown.get(&(Self::AES_BASE + o)).map(|e| e.last_write).unwrap_or(0);
        let mots = match (ctrl >> 28) & 3 {
            0 => 4,
            1 => 6,
            _ => 8,
        };
        if mots == 6 {
            return; // 192 bits: not seen, and not in Capybara's AES
        }
        const CLE: [u32; 8] = [0x1C, 0x20, 0x24, 0x28, 0x40, 0x44, 0x80, 0x84];
        let mut cle = Vec::with_capacity(mots * 4);
        for i in (0..mots).rev() {
            cle.extend_from_slice(&reg(self, CLE[i]).to_be_bytes());
        }
        let aes = Aes::new(&cle);
        let (src, dst, n) = (reg(self, 0x10), reg(self, 0x14), reg(self, 0x18) as usize + 16);
        for b in (0..n.min(0x1_0000)).step_by(16) {
            let mut bloc = [0u8; 16];
            for i in 0..16 {
                bloc[15 - i] = self.octet(src + (b + i) as u32);
            }
            let sorti = aes.encrypt_block(&bloc);
            for i in 0..16 {
                self.poser(dst + (b + i) as u32, sorti[15 - i]);
            }
        }
    }

    fn octet(&self, a: u32) -> u8 {
        let b = &self.m.bus;
        match a {
            0x1800_0000..=0x1803_FFFF => b.sram.data.get((a - 0x1800_0000) as usize).copied().unwrap_or(0),
            0..=0xFFFF => b.pram.data.get(a as usize).copied().unwrap_or(0),
            0x6000_0000..=0x60FF_FFFF => b.flash.data.get((a - 0x6000_0000) as usize).copied().unwrap_or(0xFF),
            _ => 0,
        }
    }

    fn poser(&mut self, a: u32, v: u8) {
        let b = &mut self.m.bus;
        match a {
            0x1800_0000..=0x1803_FFFF => {
                if let Some(x) = b.sram.data.get_mut((a - 0x1800_0000) as usize) {
                    *x = v
                }
            }
            0..=0xFFFF => {
                if let Some(x) = b.pram.data.get_mut(a as usize) {
                    *x = v
                }
            }
            _ => {}
        }
    }

    fn tranche(&mut self, jusqu: u64) -> bool {
        if !self.m.is_running {
            return false;
        }
        if self.etage2.0 {
            return self.tranche_etage2(jusqu);
        }
        self.chercher_lecture();
        let lecture = self.lecture_broche.unwrap_or(u32::MAX);
        let mut left = self.m.instructions_per_frame;
        // (a slice ends at the cycles asked for: skipped screen waits make a slice of
        // instructions worth many milliseconds, and the caller paces real time)
        while left > 0 && self.m.cpu.cycles < jusqu {
            if self.m.cpu.regs.pc == lecture && self.m.cpu.regs.get_reg(0) == self.broche_te() {
                self.attendre_te();
            }
            if self.recomp_on {
                let (n, exit) = self.recomp.run(&mut self.m, left, lecture, &mut |m, e| entretenir(m, e));
                left = left.saturating_sub(n);
                match exit {
                    recomp::Exit::Stopped => {
                        self.m.is_running = false;
                        return false;
                    }
                    recomp::Exit::Ok if n > 0 => continue,
                    _ => {}
                }
                if left == 0 {
                    break;
                }
            }
            // the interpreter takes this one (exceptions, IT blocks, the TE read, odd places)
            if self.m.cpu.regs.pc == lecture && self.m.cpu.regs.get_reg(0) == self.broche_te() {
                self.attendre_te();
            }
            match self.m.step() {
                StepResult::Ok(_) => {}
                _ => {
                    self.m.is_running = false;
                    return false;
                }
            }
            left -= 1;
        }
        true
    }

    /// The firmware polls the TE pin for the next frame: the peripherals run on without the
    /// core until the pin changes, an interrupt is due, or a millisecond went by (the SysTick
    /// must not lose a tick). On the toy the core does nothing else meanwhile either.
    fn attendre_te(&mut self) {
        const PAS: u32 = 2048;
        let masque = 1u32 << (self.broche_te() & 0xF);
        let avant = self.m.periph.port1.entrees & masque;
        let mut fait = 0u32;
        while fait < CYCLES_PAR_SECONDE as u32 / 1000 {
            self.entretenir(PAS);
            fait += PAS;
            let n = &self.m.cpu.nvic;
            if self.m.periph.port1.entrees & masque != avant || n.systick_pending || n.en_attente || self.m.periph.snsys.reveil_demande {
                break;
            }
        }
        self.m.cpu.cycles += fait as u64;
        self.attentes_sautees += fait as u64;
    }

    fn entretenir(&mut self, e: u32) {
        entretenir(&mut self.m, e);
    }

    /// Plays the queued dial steps: each step is the two encoder lines in quadrature (A down,
    /// B down, A up, B up), 12 ms of console time apart, so the firmware sees every edge.
    fn tourner(&mut self) {
        let now = self.m.cpu.cycles;
        let Some(&droite) = self.tours.front() else { return };
        if now < self.phase_a {
            return;
        }
        let (a, b) = if droite { (0x20, 0x21) } else { (0x21, 0x20) };
        match self.phase {
            0 => self.m.appuyer(a),
            1 => self.m.appuyer(b),
            2 => self.m.relacher(a),
            _ => self.m.relacher(b),
        }
        self.phase += 1;
        self.phase_a = now + CYCLES_PAR_SECONDE as u64 / 1000 * 12;
        if self.phase == 4 {
            self.phase = 0;
            self.tours.pop_front();
        }
    }

    /// The settings block in flash: Neon keeps a ring of five pages (the highest number at
    /// +0xAD0 is the newest), the others 0xEFE000 (copy at 0xEFF000).
    fn bloc_flash(&self) -> Option<&[u8]> {
        let f = &self.m.bus.flash.data;
        let ok = |a: usize| {
            if a + 0x1000 > f.len() {
                return false;
            }
            let p = &f[a..a + 0x1000];
            let c = crc16_arc(&p[4..]);
            u16::from_le_bytes([p[0], p[1]]) == c && u16::from_le_bytes([p[2], p[3]]) == !c
        };
        let neon = f.len() >= 0xD86000 && u32::from_le_bytes([f[0xD85000], f[0xD85001], f[0xD85002], f[0xD85003]]) < 0x100;
        if neon {
            let mut best: Option<usize> = None;
            for i in 0..5 {
                let a = 0xD86000 + i * 0x1000;
                if !ok(a) {
                    continue;
                }
                let seq = |a: usize| u32::from_le_bytes([f[a + 0xAD0], f[a + 0xAD1], f[a + 0xAD2], f[a + 0xAD3]]);
                if best.is_none_or(|b| (seq(a).wrapping_sub(seq(b)) as i32) > 0) {
                    best = Some(a);
                }
            }
            return best.map(|a| &f[a..a + 0x1000]);
        }
        [0xEFE000usize, 0xEFF000].into_iter().find(|&a| ok(a)).map(|a| &f[a..a + 0x1000])
    }

    /// Flash addresses of the valid settings blocks (Neon: its newest ring page; the others: the
    /// block and its copy).
    fn blocs_flash_adresses(&self) -> Vec<usize> {
        let Some(p) = self.bloc_flash() else { return Vec::new() };
        let f = &self.m.bus.flash.data;
        let base = p.as_ptr() as usize - f.as_ptr() as usize;
        let neon = base >= 0xD86000 && base < 0xD8B000;
        if neon {
            return vec![base];
        }
        [0xEFE000usize, 0xEFF000]
            .into_iter()
            .filter(|&a| {
                let q = &f[a..a + 0x1000];
                let c = crc16_arc(&q[4..]);
                u16::from_le_bytes([q[0], q[1]]) == c
            })
            .collect()
    }

    /// Writes bytes into the settings block: its working copy in RAM and the save in flash (the
    /// checksum made right), so a restart keeps the change.
    fn ecrire_bloc(&mut self, offset: usize, octets: &[u8]) -> bool {
        if offset < 4 || offset + octets.len() > 0x1000 {
            return false;
        }
        let Some((o, _)) = self.trouver_bloc() else { return false };
        self.m.bus.sram.data[o + offset..o + offset + octets.len()].copy_from_slice(octets);
        for a in self.blocs_flash_adresses() {
            let flash = &mut self.m.bus.flash;
            let p = &mut flash.data[a..a + 0x1000];
            p[offset..offset + octets.len()].copy_from_slice(octets);
            let c = crc16_arc(&p[4..]);
            p[0..2].copy_from_slice(&c.to_le_bytes());
            p[2..4].copy_from_slice(&(!c).to_le_bytes());
            flash.pages_salies.insert(a / 0x1000);
            flash.revision = flash.revision.wrapping_add(1);
        }
        true
    }

    /// Where the pet's record sits in this edition's settings block.
    fn place_du_tama(&self) -> usize {
        let f = &self.m.bus.flash.data;
        let id = |a: usize| if a + 4 <= f.len() { u32::from_le_bytes([f[a], f[a + 1], f[a + 2], f[a + 3]]) } else { u32::MAX };
        if id(0xD85000) < 0x100 || (5..=7).contains(&id(0xD29000)) {
            0x114 // Tropical, Glacier, Neon Planets
        } else if id(0xD49000) == 4 {
            0x108 // Jade Forest
        } else {
            0x104 // Land, Water, Sky
        }
    }

    /// Where the game counts down to a death by a cold, in the pet's record; the countdown to a
    /// death by hunger follows it (seconds, 0 = none). The game starts 36 hours of it and runs it
    /// on while the sitter is there, and its own medicine and meals are what stop it.
    fn place_des_comptes(&self) -> Option<usize> {
        let f = &self.m.bus.flash.data;
        let id = |a: usize| if a + 4 <= f.len() { u32::from_le_bytes([f[a], f[a + 1], f[a + 2], f[a + 3]]) } else { u32::MAX };
        if id(0xD85000) < 0x100 {
            Some(0x8C) // Neon Planets
        } else if (5..=7).contains(&id(0xD29000)) {
            Some(0x84) // Tropical, Glacier
        } else if (1..=4).contains(&id(0xD49000)) {
            Some(0x7C) // Land, Water, Sky, Jade Forest
        } else {
            None
        }
    }

    /// Stops the countdown to a death by a cold, by hunger, or both.
    fn arreter_les_comptes(&mut self, froid: bool, faim: bool) {
        let Some(c) = self.place_des_comptes() else { return };
        let Some((o, t)) = self.trouver_bloc() else { return };
        let r = &mut self.m.bus.sram.data[o + t..];
        if r[4] == 0 && r[5] == 0 {
            return; // no pet (yet)
        }
        if froid {
            r[c..c + 4].fill(0);
        }
        if faim {
            r[c + 4..c + 8].fill(0);
        }
    }

    /// Finds the settings block's working copy in RAM (once): the place where nearly all of its
    /// 4 KB match the flash copy (the clock differs).
    fn trouver_bloc(&mut self) -> Option<(usize, usize)> {
        if let Some(b) = self.bloc {
            return Some(b);
        }
        let page = self.bloc_flash()?.to_vec();
        let ram = &self.m.bus.sram.data;
        // a few marks to try first: non-zero bytes past the header
        let marques: Vec<usize> = (0x20..0x1000).filter(|&i| page[i] != 0 && page[i] != 0xFF).take(32).collect();
        if marques.len() < 4 {
            return None;
        }
        let mut o = 0;
        while o + 0x1000 <= ram.len() {
            if marques.iter().filter(|&&i| ram[o + i] == page[i]).count() >= marques.len() * 3 / 4 {
                let same = (4..0x1000).filter(|&i| ram[o + i] == page[i]).count();
                if same > 0x1000 * 9 / 10 {
                    let b = (o, self.place_du_tama());
                    self.bloc = Some(b);
                    return Some(b);
                }
            }
            o += 1;
        }
        None
    }

    /// The game's own sitter is looking after the pet.
    fn gardee(&mut self) -> bool {
        let Some((o, t)) = self.trouver_bloc() else { return false };
        let r = &self.m.bus.sram.data[o + t..o + t + 0x11];
        r[0x10] == E_GARDE && (r[4] != 0 || r[5] != 0)
    }

    /// The game's time of day, in seconds: the settings' clock origin plus the console's counter.
    fn heure_du_jour(&mut self) -> Option<u32> {
        let (o, _) = self.trouver_bloc()?;
        let ram = &self.m.bus.sram.data;
        let origine = u32::from_le_bytes([ram[o + 16], ram[o + 17], ram[o + 18], ram[o + 19]]);
        Some(((origine as u64 + self.m.periph.snsys.secondes as u64) % 86400) as u32)
    }

    /// The console's seconds counter jumps ahead; an alarm that fell due on the way rings.
    fn sauter(&mut self, seconds: u32) {
        use emulator::peripherals::SnSysRegisters as Sys;
        let s = &mut self.m.periph.snsys;
        let avant = s.secondes;
        s.secondes = s.secondes.saturating_add(seconds);
        let echeance = s.read_reg(Sys::ALARME);
        if echeance != 0 && avant <= echeance && s.secondes > echeance {
            s.declencher_reveil();
        }
    }

    /// Care kept up by itself (fed, played with, cured, cleaned, cheered up), checked every 10 s
    /// of console time. Sleep and wake are orders, not states to keep: they are not repeated.
    fn soigner(&mut self) {
        let now = self.m.cpu.cycles;
        if now < self.soins_a {
            return;
        }
        self.soins_a = now + 10 * CYCLES_PAR_SECONDE as u64;
        // a pet in the sitter's care must not die of what it came with
        if self.gardee() {
            self.arreter_les_comptes(true, true);
        }
        if self.soins_auto == 0 {
            return;
        }
        let f = self.soins_auto & !(SOIN_DODO | SOIN_REVEIL);
        self.soins(f);
    }

    /// The firmware's idle timer: 16 bits that count 20 a second and start again at 0 with every
    /// key and every step of the dial; at 600 or 1200, by the scene, the console goes to sleep.
    /// Water, Land, Sky and Jade have it at the first address, Tropical, Glacier and All lands at
    /// the second, Neon at the third, My Lab at the fourth (found with the real games: tool/real_games).
    const OISIF: [usize; 4] = [0x1BFE, 0x1CBE, 0x1376, 0x1712];

    /// Keeps the console awake: once a second the idle timer is looked at, and before it gets far
    /// it is put back, as if a key had been pressed a moment ago (no key is: the game sees
    /// nothing). Only a word that counts just like that timer is touched. A console that sleeps
    /// all the same (another firmware) is woken.
    fn rester_eveille(&mut self) {
        if !self.eveil {
            return;
        }
        let now = self.m.cpu.cycles;
        if now < self.eveil_a {
            return;
        }
        self.eveil_a = now + CYCLES_PAR_SECONDE as u64;
        for (k, &a) in Self::OISIF.iter().enumerate() {
            let d = &mut self.m.bus.sram.data;
            let v = u16::from_le_bytes([d[a], d[a + 1]]);
            let (avant, suite) = self.oisif[k];
            let suite = if (18..=22).contains(&v.wrapping_sub(avant)) { suite.saturating_add(1) } else { 0 };
            self.oisif[k] = (v, suite);
            if suite >= 8 && v >= 300 {
                d[a..a + 2].copy_from_slice(&60u16.to_le_bytes());
                self.oisif[k].0 = 60;
            }
        }
        self.reveiller();
    }

    /// Whether this is the Neon edition (its settings ring at 0xD86000).
    fn est_neon(&self) -> bool {
        let f = &self.m.bus.flash.data;
        f.len() >= 0xD86000 && u32::from_le_bytes([f[0xD85000], f[0xD85001], f[0xD85002], f[0xD85003]]) < 0x100
    }

    /// Where the poop count sits in the pet's record: +0x3C, on Neon one byte further.
    fn place_du_caca(&self) -> usize {
        if self.est_neon() {
            0x3D
        } else {
            0x3C
        }
    }

    /// The field scene as it lives in RAM while the pet's field is on screen (the two zoom levels
    /// between space and the cell): (address of the scene's object, address of the behaviour id).
    /// The firmware keeps a pointer to the object in a fixed variable (Water, Land, Sky:
    /// 0x180062B4, Jade: 0x18006274, Tropical, Glacier: 0x1800633C, Neon: 0x180059F8) and the
    /// pet's behaviour 0x268 bytes before that variable. Outside the field (space, the cell, a
    /// menu's game) that memory holds other things: None then.
    fn scene(&self) -> Option<(usize, usize)> {
        let g = match self.place_du_tama() {
            0x104 => 0x62B4,
            0x108 => 0x6274,
            _ if self.est_neon() => 0x59F8,
            _ => 0x633C,
        };
        let ram = &self.m.bus.sram.data;
        let mot = |a: usize| u32::from_le_bytes([ram[a], ram[a + 1], ram[a + 2], ram[a + 3]]);
        let demi = |a: usize| u16::from_le_bytes([ram[a], ram[a + 1]]);
        if g + 4 > ram.len() {
            return None;
        }
        let p = mot(g);
        let o = p.wrapping_sub(0x1800_0000) as usize;
        // the object: a heap block of 0x1C bytes, starting with two zero bytes
        if p & 3 != 0 || o < 0x8000 || o + 0x10 > ram.len() || mot(o - 4) != 0x1C || demi(o) != 0 {
            return None;
        }
        // the behaviour: a known id, after two words that are always 1
        let c = g - 0x268;
        if demi(c - 4) != 1 || demi(c - 2) != 1 || !COMPORTEMENTS.contains(&demi(c)) {
            return None;
        }
        Some((o, c))
    }

    /// Feeds (bit 1), plays (bit 2), cures (bit 4): the pet's record in RAM, as the game's own
    /// meal, game and medicine would leave it (hunger 6, happiness 20, not sick). Cleans (bit 8):
    /// the poop count of the record and of the field on screen. Sleep (16), wake (32) and cheer
    /// up (64) set the behaviour of the pet on screen, which the game only works out when it
    /// builds the field or when a meter crosses a limit by itself: it does not see the record
    /// change under it, so a crying or sick pet went on crying after the care.
    ///
    /// While the game's own sitter looks after the pet nothing of it is touched (E_GARDE): only
    /// the pictures of sleep and wake still work.
    fn soins(&mut self, quoi: u32) -> bool {
        let Some((o, t)) = self.trouver_bloc() else { return false };
        let caca = self.place_du_caca();
        let scene = self.scene();
        let ram = &mut self.m.bus.sram.data;
        let p = o + t;
        if ram[p + 4] == 0 && ram[p + 5] == 0 {
            return false; // no pet (yet)
        }
        let quoi = if ram[p + 0x10] == E_GARDE { quoi & (SOIN_DODO | SOIN_REVEIL) } else { quoi };
        if quoi & SOIN_REPAS != 0 && ram[p + 0x1C] < 6 {
            ram[p + 0x1C] = 6;
        }
        if quoi & SOIN_JEU != 0 && ram[p + 0x1D] < 20 {
            ram[p + 0x1D] = 20;
        }
        if quoi & SOIN_REMEDE != 0 {
            ram[p + 0x10] = 0;
        }
        // the meal and the medicine also stop what hunger and a cold had started
        self.arreter_les_comptes(quoi & SOIN_REMEDE != 0, quoi & SOIN_REPAS != 0);
        let ram = &mut self.m.bus.sram.data;
        if quoi & SOIN_MENAGE != 0 {
            // the record (read when the field is built) and the field on screen (its own count:
            // the poops go at once)
            ram[p + caca] = 0;
            if let Some((objet, _)) = scene {
                ram[objet + 4] = 0;
            }
        }
        let Some((_, c)) = scene else { return true };
        let actuel = u16::from_le_bytes([ram[c], ram[c + 1]]);
        // what the game picks when it builds the field with these meters (seen on Water)
        let content = ram[p + 0x10] <= E_GARDE && ram[p + 0x1C] >= 5 && ram[p + 0x1D] >= 10;
        let mut voulu = None;
        if quoi & SOIN_HUMEUR != 0 && content && [C_FACHE, C_PLEURE, C_MALADE, C_APPEL].contains(&actuel) {
            voulu = Some(C_CONTENT);
        }
        if quoi & SOIN_REVEIL != 0 && actuel == C_DODO {
            voulu = Some(if content { C_CONTENT } else { C_NORMAL });
        }
        if quoi & SOIN_DODO != 0 && actuel != C_DODO {
            voulu = Some(C_DODO);
        }
        if let Some(v) = voulu {
            ram[c..c + 2].copy_from_slice(&v.to_le_bytes());
        }
        true
    }

    /// Console cycles until the clock block's alarm rings (no alarm: a long time).
    fn cycles_avant_alarme(&self) -> u64 {
        use emulator::peripherals::SnSysRegisters as Sys;
        let s = &self.m.periph.snsys;
        let echeance = s.read_reg(Sys::ALARME);
        if echeance == 0 || s.secondes > echeance {
            return u64::MAX;
        }
        // it rings once the counter has gone past the deadline; the part of the current second
        // already counted is not known here, so the last second goes by in tenths
        let secondes = (echeance - s.secondes) as u64;
        (secondes * CYCLES_PAR_SECONDE as u64).max(CYCLES_PAR_SECONDE as u64 / 10)
    }

    /// Whether the run can skip ahead: asleep, no alarm pending, nothing to press or turn.
    fn saut_de_veille(&self) -> bool {
        self.en_veille() && !self.m.periph.snsys.reveil_demande && self.tours.is_empty() && self.auto_relache == 0
            && self.m.periph.uart.rx_in.is_empty()
    }

    /// Deep sleep, on every edition: Capybara knows Water's sleep loop (0x23D0); the others park
    /// elsewhere in PRAM (Neon: 0x224C) after asking the clock block to power the core off (bit 0
    /// of 0x45000300). Either way only a key (or the alarm) wakes the console.
    fn garee(&self) -> bool {
        self.m.periph.snsys.read_reg(0x300) & 1 != 0 && self.m.cpu.regs.pc < 0x4000
    }

    /// Parked for half a second at least (the boot also runs a moment in PRAM with the bit set).
    fn en_veille(&self) -> bool {
        self.m.en_veille_profonde()
            || (self.garee() && self.veille_depuis.is_some_and(|d| self.m.cpu.cycles.saturating_sub(d) > CYCLES_PAR_SECONDE as u64 / 2))
    }

    fn suivre_la_veille(&mut self) {
        if self.garee() {
            if self.veille_depuis.is_none() {
                self.veille_depuis = Some(self.m.cpu.cycles);
            }
        } else {
            self.veille_depuis = None;
        }
        // A reset asked of the core itself (AIRCR, SYSRESETREQ: `str r1, [r0]` and then a branch to
        // itself, as Paramix's start stub does): Capybara ignores that register. On the chip this
        // reset puts every peripheral back as after power-on but leaves the program RAM as it is,
        // and the core starts what is there: that is how a program copied into it gets started.
        {
            let pc = self.m.cpu.regs.pc;
            let r0 = self.m.cpu.regs.get_reg(0);
            let r1 = self.m.cpu.regs.get_reg(1);
            if r0 == 0xE000_ED0C && r1 & 0xFFFF_0004 == 0x05FA_0004 {
                let m = &mut self.m;
                if m.bus.read_u16(pc, &mut m.periph, &m.cpu.nvic) == 0xE7FE {
                    self.redemarrages += 1;
                    self.m.reset();
                    self.m.is_running = true;
                    self.reset_doux = true;
                    self.recaler();
                    return;
                }
            }
        }
        // The firmware ends some jobs ("reset all") by spinning until the chip's watchdog restarts
        // it; Capybara has no watchdog. Two seconds in the same few bytes of code is that spin.
        let pc = self.m.cpu.regs.pc;
        let now = self.m.cpu.cycles;
        let b = &mut self.boucle;
        b.3 += 1;
        if pc >= 0x1000_0000 && pc.abs_diff(b.0) <= 8 {
            b.2 += 1;
        }
        if now.saturating_sub(b.1) > 2 * CYCLES_PAR_SECONDE as u64 {
            // nearly every look in two seconds found the core in the same few bytes: a spin
            let spin = b.3 > 20 && b.2 * 10 >= b.3 * 9;
            *b = (pc, now, 0, 0);
            if spin {
                self.redemarrages += 1;
                self.m.reset();
                self.m.is_running = true;
                self.recaler();
                return;
            }
        }
        // tells the core it sleeps, so its clock alarm wakes it on every edition (Capybara only
        // recognises Water's sleep loop)
        if !self.m.periph.pmu.deep_sleep_active && self.en_veille() {
            self.m.periph.pmu.deep_sleep_active = true;
        }
    }

    /// A key wakes a sleeping console (the core restarts, as on the toy).
    fn reveiller(&mut self) -> bool {
        if !self.en_veille() {
            return false;
        }
        self.m.periph.pmu.deep_sleep_active = true;
        let r = self.m.reveiller_par_broche();
        if r {
            self.recaler();
        }
        r
    }

    /// The core was reset (its cycle counter restarted): the deadlines kept in cycles follow.
    fn recaler(&mut self) {
        // the chip's loader runs at every reset and puts the first program back
        let doux = std::mem::take(&mut self.reset_doux);
        if doux {
            let d = &self.m.bus.pram.data;
            let mot = |o: usize| u32::from_le_bytes([d[o], d[o + 1], d[o + 2], d[o + 3]]);
            let (sp, pc) = (mot(0), mot(4) & !1);
            self.m.cpu.regs.set_reg(13, sp);
            self.m.cpu.regs.pc = pc;
        } else if !self.pram_depart.is_empty() && self.m.bus.pram.data != self.pram_depart {
            self.m.bus.pram.data.copy_from_slice(&self.pram_depart);
            let d = &self.pram_depart;
            let mot = |o: usize| u32::from_le_bytes([d[o], d[o + 1], d[o + 2], d[o + 3]]);
            self.m.cpu.regs.set_reg(13, mot(0));
            self.m.cpu.regs.pc = mot(4) & !1;
        }
        self.recomp.clear();
        self.armer_etage2();
        let now = self.m.cpu.cycles;
        self.veille_depuis = None;
        self.bloc = None;
        self.boucle = (0, now, 0, 0);
        self.m.periph.pmu.deep_sleep_active = false;
        self.derniere_recherche = 0;
        self.perimee_jusqu = 0;
        if self.auto_jusqu > 0 {
            self.auto_jusqu = now + 60 * CYCLES_PAR_SECONDE as u64;
        }
        self.auto_prochain = 0;
        self.phase_a = now;
        self.soins_a = now;
        self.eveil_a = now;
        self.oisif = [(0, 0); 4];
        if self.auto_relache != 0 {
            self.auto_relache = now + 1;
        }
    }

    fn pixel(&self, x: usize, y: usize) -> (i32, i32, i32) {
        let v = self.m.periph.display.vram.get(y * 128 + x).copied().unwrap_or(0) as i32;
        (((v >> 11) & 31) * 255 / 31, ((v >> 5) & 63) * 255 / 63, (v & 31) * 255 / 31)
    }

    fn proche(&self, x: usize, y: usize, c: (i32, i32, i32)) -> bool {
        let p = self.pixel(x, y);
        (p.0 - c.0).abs() < 30 && (p.1 - c.1).abs() < 30 && (p.2 - c.2).abs() < 30
    }

    /// The "set current date / time" notice, or the form under it (year, month, ... with + OK <-).
    /// 1: the notice, 2: the date form, 0: anything else.
    fn ecran_de_date(&self) -> u8 {
        let blanc = (255, 255, 255);
        let cyan = (0, 182, 255);
        let avis = self.proche(2, 2, cyan) && self.proche(2, 64, cyan) && self.proche(125, 125, cyan) && self.proche(64, 64, blanc)
            && self.proche(64, 8, blanc) && self.proche(64, 100, blanc) && self.proche(20, 64, blanc);
        let marine = (0, 0, 98);
        let formulaire = self.proche(2, 2, (0, 52, 139)) && self.proche(124, 4, (0, 52, 139)) && self.proche(5, 124, marine)
            && self.proche(64, 100, marine) && self.proche(64, 124, (222, 0, 197)) && self.proche(64, 115, (255, 129, 230))
            // not the birthday form (month and day only: dark blue where the date form has its rows)
            && !self.proche(64, 70, marine) && !self.proche(30, 88, (0, 170, 255));
        if formulaire {
            return 2;
        }
        if avis {
            1
        } else {
            0
        }
    }

    /// While the date screens of a new start show, presses OK (B) every 1.5 s: the firmware fills
    /// the form from its clock, which follows the phone.
    fn date_auto(&mut self) {
        let now = self.m.cpu.cycles;
        if self.auto_relache != 0 && now >= self.auto_relache {
            self.m.relacher(0x0B);
            self.auto_relache = 0;
        }
        if now >= self.auto_jusqu || now < self.auto_prochain || self.auto_relache != 0 {
            return;
        }
        let e = self.ecran_de_date();
        if e == 2 {
            self.auto_n |= 1 << 8; // the form was seen
        }
        if e == 1 && self.auto_n & (1 << 8) != 0 {
            self.auto_jusqu = 0; // a notice after the date form (the birthday): that one is the player's
            return;
        }
        if e != 0 {
            let cps = CYCLES_PAR_SECONDE as u64;
            self.auto_n += 1;
            if self.auto_n & 0xFF > 20 {
                self.auto_jusqu = 0;
                return;
            }
            self.m.appuyer(0x0B);
            self.auto_relache = now + cps / 8;
            self.auto_prochain = now + cps * 3 / 2;
        }
    }

    /// Capybara's note tracking (app.rs, note_jouee): the voice table is searched at the start of
    /// each sound (and again every half second while it gave nothing), and the stale note left
    /// from the previous sound is held as silence for up to 50 ms.
    /// The firmware's "a sound is playing" flag. Capybara knows Water's (and Jade's, 8 further);
    /// Tropical and Glacier keep the same variables 0xE4 bytes higher.
    fn drapeau_son(&mut self) -> u32 {
        if self.drapeau == 0 {
            let f = &self.m.bus.flash.data;
            let id = |a: usize| if a + 4 <= f.len() { u32::from_le_bytes([f[a], f[a + 1], f[a + 2], f[a + 3]]) } else { u32::MAX };
            let decalage = if (5..=7).contains(&id(0xD29000)) {
                0xE4
            } else if id(0xD49000) == 4 {
                8
            } else {
                0
            };
            self.drapeau = Machine::SON_EN_COURS + decalage;
        }
        self.drapeau
    }

    fn sram_u8(&self, a: u32) -> u8 {
        self.m.bus.sram.data.get(a.wrapping_sub(0x1800_0000) as usize).copied().unwrap_or(0)
    }

    fn sram_u32(&self, a: u32) -> u32 {
        let i = a.wrapping_sub(0x1800_0000) as usize;
        let d = &self.m.bus.sram.data;
        if i + 4 > d.len() {
            return 0;
        }
        u32::from_le_bytes([d[i], d[i + 1], d[i + 2], d[i + 3]])
    }

    fn son_en_cours(&mut self) -> bool {
        let a = self.drapeau_son();
        self.sram_u8(a) != 0
    }

    /// Capybara's note_courante, with this edition's flag.
    fn note_courante(&mut self) -> f32 {
        if !self.son_en_cours() {
            return 0.0;
        }
        for &base in &self.m.voix {
            if self.sram_u32(base) != 0x05B8_D800 || self.sram_u8(base + 8) == 0 {
                continue;
            }
            let hauteur = Machine::hauteur_de_voix(self.sram_u32(base + 4));
            if hauteur > 0.0 && self.sram_u32(base + 0xC) > 0 {
                return hauteur;
            }
        }
        0.0
    }

    fn suivre_le_son(&mut self) {
        let joue = self.son_en_cours();
        let now = self.m.cpu.cycles;
        let demi = CYCLES_PAR_SECONDE as u64 / 2;
        if joue && (!self.son_jouait || (self.m.voix.is_empty() && now.saturating_sub(self.derniere_recherche) > demi)) {
            self.m.localiser_les_voix();
            self.derniere_recherche = now;
        }
        if joue && !self.son_jouait {
            self.sons = self.sons.wrapping_add(1);
            self.note_perimee = self.note_courante();
            self.perimee_jusqu = now + CYCLES_PAR_SECONDE as u64 / 20;
        }
        self.son_jouait = joue;
        let mut note = self.note_courante();
        if note > 0.0 && now < self.perimee_jusqu {
            if (note - self.note_perimee).abs() < 0.5 {
                note = 0.0;
            } else {
                self.perimee_jusqu = 0;
            }
        }
        self.note = note;
        if note > 0.0 {
            self.note_vue = note;
        }
        if note != self.note_dite {
            self.note_dite = note;
            if self.notes.len() >= 256 {
                self.notes.pop_front();
            }
            self.notes.push_back((self.horloge, note));
        }
    }
}

/// Sounds the console started so far (a counter: the app sees a call for attention with it).
#[no_mangle]
pub unsafe extern "C" fn tama_sounds(t: *const Tama) -> u32 {
    (*t).sons
}

#[no_mangle]
pub extern "C" fn tama_cycles_per_second() -> u64 {
    CYCLES_PAR_SECONDE
}

#[no_mangle]
pub unsafe extern "C" fn tama_running(t: *const Tama) -> i32 {
    (*t).m.is_running as i32
}

/// Copies the 128 x 128 screen as RGB565 into out (16384 values). Returns 1 when it changed.
#[no_mangle]
pub unsafe extern "C" fn tama_screen(t: *mut Tama, out: *mut u16) -> i32 {
    let t = &mut *t;
    if t.couche {
        // 128 x 128 for callers that know no other size: the middle of the wide screen
        let mut large = vec![0u16; 160 * 128];
        let changed = t.ecran_large(&mut large);
        let o = std::slice::from_raw_parts_mut(out, 128 * 128);
        for y in 0..128 {
            o[y * 128..y * 128 + 128].copy_from_slice(&large[y * 160 + 16..y * 160 + 144]);
        }
        return changed as i32;
    }
    let d = &mut t.m.periph.display;
    let n = d.vram.len().min(128 * 128);
    if t.carte_paradise && t.etage2_type && d.vram.len() >= 128 * 128 {
        // the wide-panel firmware made over for the Paradise's panel: it tells that panel to swap
        // its axes and mirror one (MADCTL 0x68) and sends 128 x 128; the panel lays the stream
        // out like this (examples/glass.rs follows the commands themselves and gives the same)
        let o = std::slice::from_raw_parts_mut(out, 128 * 128);
        for gy in 0..128 {
            for gx in 0..128 {
                o[gy * 128 + gx] = d.vram[(127 - gx) * 128 + gy];
            }
        }
    } else {
        std::ptr::copy_nonoverlapping(d.vram.as_ptr(), out, n);
    }
    let changed = d.dirty;
    d.dirty = false;
    changed as i32
}

/// The size of this console's screen: out[0] width, out[1] height (128 x 128, or 160 x 128 on
/// the boards with the wide panel).
#[no_mangle]
pub unsafe extern "C" fn tama_screen_size(t: *const Tama, out: *mut u32) {
    let t = &*t;
    *out = if t.couche { 160 } else { 128 };
    *out.add(1) = 128;
}

/// The whole screen as RGB565 into out, which holds `cap` values (at least width x height of
/// tama_screen_size). Returns 1 when it changed, 0 when not, -1 when out is too small.
#[no_mangle]
pub unsafe extern "C" fn tama_screen_full(t: *mut Tama, out: *mut u16, cap: u32) -> i32 {
    let t = &mut *t;
    if !t.couche {
        return if cap >= 128 * 128 { tama_screen(t, out) } else { -1 };
    }
    if cap < 160 * 128 {
        return -1;
    }
    t.ecran_large(std::slice::from_raw_parts_mut(out, 160 * 128)) as i32
}

/// Pins: A 0x09, B 0x0B, C 0x0A, wheel press 0x08, encoder 0x20 / 0x21.
#[no_mangle]
pub unsafe extern "C" fn tama_press(t: *mut Tama, pin: u32) {
    let t = &mut *t;
    if t.reveiller() {
        return; // the press wakes the console, as on the toy
    }
    let pin = t.broche_touche(pin);
    t.m.appuyer(pin);
}

#[no_mangle]
pub unsafe extern "C" fn tama_release(t: *mut Tama, pin: u32) {
    let t = &mut *t;
    let pin = t.broche_touche(pin);
    t.m.relacher(pin);
}

/// Which board the firmware sits on: 0 its own (told from the dump), 1 the Paradise's whatever
/// the dump is. Call it before tama_load.
#[no_mangle]
pub unsafe extern "C" fn tama_set_board(t: *mut Tama, board: u32) {
    (*t).carte_paradise = board == 1;
}

/// The console's clock: cycles run (and skipped asleep) since it was loaded. It only goes on.
#[no_mangle]
pub unsafe extern "C" fn tama_clock(t: *const Tama) -> u64 {
    (*t).horloge
}

/// The changes of the note since the last call, oldest first: for each, the clock (tama_clock)
/// at which it changed into `at`, and the note in Hz (0: silence) into `hz`. Returns how many
/// (at most `max`). A player that maps the clock to real time plays the melody in time, however
/// unevenly the console was run.
#[no_mangle]
pub unsafe extern "C" fn tama_note_events(t: *mut Tama, at: *mut u64, hz: *mut f32, max: u32) -> u32 {
    let t = &mut *t;
    let mut n = 0;
    while n < max {
        let Some((c, h)) = t.notes.pop_front() else { break };
        *at.add(n as usize) = c;
        *hz.add(n as usize) = h;
        n += 1;
    }
    n
}

/// The note the console plays now in Hz, 0 when silent.
#[no_mangle]
pub unsafe extern "C" fn tama_note(t: *mut Tama) -> f32 {
    let t = &*t;
    if t.note > 0.0 { t.note } else { t.note_vue }
}

#[no_mangle]
pub unsafe extern "C" fn tama_sleeping(t: *const Tama) -> i32 {
    (*t).en_veille() as i32
}

/// Snapshot of the whole machine (CPU, memories, peripherals) to a file. 0 ok, -1 error.
/// Writes the whole 16 MB flash as the toy holds it now: the original dump with the game's save
/// in it, the startup code still scrambled. Flashed to the real toy, it carries on with this save.
#[no_mangle]
pub unsafe extern "C" fn tama_export_flash(t: *const Tama, path: *const c_char) -> i32 {
    let Some(p) = path_of(path) else { return -1 };
    let t = &*t;
    let mut image = t.m.bus.flash.data.clone();
    for (a, page) in &t.pages_du_fichier {
        image[*a..*a + page.len()].copy_from_slice(page);
    }
    match std::fs::write(p, &image) {
        Ok(()) => 0,
        Err(_) => -1,
    }
}

#[no_mangle]
pub unsafe extern "C" fn tama_snapshot(t: *const Tama, path: *const c_char) -> i32 {
    let Some(p) = path_of(path) else { return -1 };
    match (*t).m.instantane().ecrire(&p) {
        Ok(()) => 0,
        Err(_) => -1,
    }
}

#[no_mangle]
pub unsafe extern "C" fn tama_restore(t: *mut Tama, path: *const c_char) -> i32 {
    let Some(p) = path_of(path) else { return -1 };
    match emulator::etat::Instantane::lire(&p) {
        Ok(s) => {
            (*t).m.restaurer(&s);
            0
        }
        Err(_) => -1,
    }
}

// ---- device key search (the dump's AES IV mask; about four billion candidates) ----

static KEY_PROGRESS: AtomicU64 = AtomicU64::new(0);
static KEY_STOP: AtomicBool = AtomicBool::new(false);

/// Searches the device key of a dump (blocking; call it on a background thread). Returns 1 and
/// writes the key when found, 0 when not found or stopped.
#[no_mangle]
pub unsafe extern "C" fn tama_find_key(dump: *const c_char, threads: u32, out_key: *mut u32) -> i32 {
    let Some(p) = path_of(dump) else { return 0 };
    let Ok(buf) = std::fs::read(p) else { return 0 };
    KEY_PROGRESS.store(0, Ordering::Relaxed);
    KEY_STOP.store(false, Ordering::Relaxed);
    let prog = Arc::new(AtomicU64::new(0));
    let stop = Arc::new(AtomicBool::new(false));
    let (p2, s2) = (Arc::clone(&prog), Arc::clone(&stop));
    let watcher = std::thread::spawn(move || {
        while !s2.load(Ordering::Relaxed) {
            KEY_PROGRESS.store(p2.load(Ordering::Relaxed), Ordering::Relaxed);
            if KEY_STOP.load(Ordering::Relaxed) {
                s2.store(true, Ordering::Relaxed);
            }
            std::thread::sleep(Duration::from_millis(100));
        }
    });
    let found = emulator::sonix::recherche_cle::chercher(&buf, threads.max(1) as usize, Arc::clone(&prog), Arc::clone(&stop));
    stop.store(true, Ordering::Relaxed);
    let _ = watcher.join();
    match found {
        Some(k) => {
            *out_key = k;
            1
        }
        None => 0,
    }
}

/// Candidates tried so far (of 4 294 967 296).
#[no_mangle]
pub extern "C" fn tama_find_key_progress() -> u64 {
    KEY_PROGRESS.load(Ordering::Relaxed)
}

#[no_mangle]
pub extern "C" fn tama_find_key_stop() {
    KEY_STOP.store(true, Ordering::Relaxed);
}

// ---- clock: the game's time is the settings' clock origin (days and seconds since 2025-01-01,
// at +12 / +16 of a settings page with a CRC-16/ARC over bytes 4.. at +0 and its inverse at +2)
// plus the console's seconds counter. Setting the origin makes the game show the phone's time. ----

const SETTINGS_PAGES: [usize; 7] = [0xEFE000, 0xEFF000, 0xD86000, 0xD87000, 0xD88000, 0xD89000, 0xD8A000];

fn crc16_arc(d: &[u8]) -> u16 {
    let mut c: u16 = 0;
    for &b in d {
        c ^= b as u16;
        for _ in 0..8 {
            c = if c & 1 != 0 { (c >> 1) ^ 0xA001 } else { c >> 1 };
        }
    }
    c
}

/// Sets the game's clock to `local_secs_since_2025` (the phone's local time, seconds since
/// 2025-01-01 00:00). Call it after loading the dump and its save, before the console runs on.
/// Returns how many settings pages were set (0: no valid settings page).
#[no_mangle]
pub unsafe extern "C" fn tama_sync_clock(t: *mut Tama, local_secs_since_2025: u64) -> i32 {
    let t = &mut *t;
    let counter = t.m.periph.snsys.secondes as i64;
    let origin = local_secs_since_2025 as i64 - counter;
    if origin < 0 {
        return 0;
    }
    let (days, sec) = ((origin / 86400) as u32, (origin % 86400) as u32);
    let mut n = 0;
    for &a in SETTINGS_PAGES.iter() {
        let flash = &mut t.m.bus.flash;
        if a + 0x1000 > flash.data.len() {
            continue;
        }
        let p = &mut flash.data[a..a + 0x1000];
        let c = crc16_arc(&p[4..]);
        let stored = u16::from_le_bytes([p[0], p[1]]);
        let inv = u16::from_le_bytes([p[2], p[3]]);
        let d0 = u32::from_le_bytes([p[12], p[13], p[14], p[15]]);
        let s0 = u32::from_le_bytes([p[16], p[17], p[18], p[19]]);
        if stored != c || inv != !c || d0 > 40000 || s0 >= 86400 {
            continue;
        }
        p[12..16].copy_from_slice(&days.to_le_bytes());
        p[16..20].copy_from_slice(&sec.to_le_bytes());
        let c2 = crc16_arc(&p[4..]);
        p[0..2].copy_from_slice(&c2.to_le_bytes());
        p[2..4].copy_from_slice(&(!c2).to_le_bytes());
        flash.pages_salies.insert(a / 0x1000);
        flash.revision = flash.revision.wrapping_add(1);
        n += 1;
    }
    n
}

/// Time the app was not running the console (suspended by the phone): the console's seconds
/// counter jumps ahead by it, as the real clock chip keeps counting while the toy sleeps, and a
/// wake-up alarm that fell due in that time rings. The firmware works out the date (and how hungry
/// the pet got) from that counter.
///
/// With the game's sitter on, one jump past the hour it leaves made the firmware count the whole
/// time away as neglect (a pet found starved, sick and among poop). So the jump stops just before
/// that hour, the console is run until the sitter has left, as on the toy, and only then jumps on.
#[no_mangle]
pub unsafe extern "C" fn tama_advance(t: *mut Tama, seconds: u32) {
    let mut reste = seconds;
    let jusqu_au_depart = {
        let t = &mut *t;
        if t.gardee() {
            t.arreter_les_comptes(true, true);
            t.heure_du_jour().map(|h| (FIN_DE_GARDE + 86400 - h) % 86400)
        } else {
            None
        }
    };
    if let Some(fin) = jusqu_au_depart {
        if reste.saturating_add(5) > fin {
            let saut = fin.saturating_sub(5).min(reste);
            (*t).sauter(saut);
            reste -= saut;
            // run until the sitter has left (two minutes of console time at most)
            let t0 = Instant::now();
            let mut couru: u64 = 0;
            let mut parti: u64 = 0; // console time since the sitter left
            while couru < 120 * CYCLES_PAR_SECONDE as u64 && t0.elapsed() < Duration::from_secs(15) {
                let fait = tama_run(t, CYCLES_PAR_SECONDE as u64 / 2, 1000);
                if fait == 0 {
                    break;
                }
                couru += fait;
                if !(*t).gardee() {
                    parti += fait;
                    // three seconds for the firmware to finish seeing the sitter off
                    if parti >= 3 * CYCLES_PAR_SECONDE as u64 || (*t).saut_de_veille() {
                        break;
                    }
                }
            }
            reste = reste.saturating_sub((couru / CYCLES_PAR_SECONDE as u64) as u32);
        }
    }
    (*t).sauter(reste);
}

/// Console cycles skipped while the firmware waited for the screen (TE pin), since the start.
#[no_mangle]
pub unsafe extern "C" fn tama_waits_skipped(t: *const Tama) -> u64 {
    (*t).attentes_sautees
}

/// Seconds the console will stay parked in deep sleep by itself (until its alarm; 3600 when no
/// alarm is set), 0 while it is awake. In the background nothing needs to run before then.
#[no_mangle]
pub unsafe extern "C" fn tama_idle_seconds(t: *mut Tama) -> u32 {
    let t = &*t;
    if !t.m.is_running || !t.saut_de_veille() {
        return 0;
    }
    (t.cycles_avant_alarme() / CYCLES_PAR_SECONDE as u64).min(3600) as u32
}

/// For the next `seconds` of console time, the date screens are confirmed by themselves (a new
/// start asks for the date; the form is already filled in from the clock, set from the phone).
#[no_mangle]
pub unsafe extern "C" fn tama_auto_date(t: *mut Tama, seconds: u32) {
    let t = &mut *t;
    t.auto_jusqu = t.m.cpu.cycles + seconds as u64 * CYCLES_PAR_SECONDE as u64;
    t.auto_prochain = 0;
    t.auto_n = 0;
}

/// (kept for experiments) A save-less start made to look like a wake from deep sleep.
#[no_mangle]
pub unsafe extern "C" fn tama_boot_awake(t: *mut Tama) -> i32 {
    use emulator::peripherals::SnSysRegisters as Sys;
    let t = &mut *t;
    let s = &mut t.m.periph.snsys;
    if s.secondes < 2 {
        s.secondes = 3600;
    }
    let c = s.secondes;
    s.write_reg(Sys::ALARME, c - 1);
    let st = s.read_reg(Sys::STATUT_ALARME) | Sys::ALARME_ARMEE;
    s.write_reg(Sys::STATUT_ALARME, st);
    s.declencher_reveil();
    s.reveil_demande = false;
    1
}

/// Wakes the console from its power-save sleep (as a key press does), so its screen stays on.
/// Returns 1 when it was asleep.
#[no_mangle]
pub unsafe extern "C" fn tama_wake(t: *mut Tama) -> i32 {
    (*t).reveiller() as i32
}

/// Keeps the console awake while on (1): its power-save sleep never comes, and no key is pressed
/// for it. 0: it sleeps when left alone, as the toy does.
#[no_mangle]
pub unsafe extern "C" fn tama_stay_awake(t: *mut Tama, on: i32) {
    let t = &mut *t;
    t.eveil = on != 0;
    t.eveil_a = 0;
    t.oisif = [(0, 0); 4];
}

/// Debugging: the program counter, and the power-off request of the clock block (0x45000300).
#[no_mangle]
pub unsafe extern "C" fn tama_debug(t: *const Tama, out: *mut u32) {
    let t = &*t;
    *out = t.m.cpu.regs.pc;
    *out.add(1) = t.m.periph.snsys.read_reg(0x300);
    *out.add(2) = t.reveils;
}

/// Restarts the core, as the chip's watchdog does (the firmware waits for it after "reset all").
#[no_mangle]
pub unsafe extern "C" fn tama_reset(t: *mut Tama) {
    let t = &mut *t;
    t.m.reset();
    t.m.is_running = true;
    t.recaler();
}

/// Debugging: writes the work RAM and the flash save region to files.
#[no_mangle]
pub unsafe extern "C" fn tama_debug_dump(t: *const Tama, sram: *const c_char, flash: *const c_char) -> i32 {
    let t = &*t;
    let (Some(a), Some(b)) = (path_of(sram), path_of(flash)) else { return -1 };
    let _ = std::fs::write(a, &t.m.bus.sram.data);
    let _ = std::fs::write(b, &t.m.bus.flash.data);
    0
}

/// One step of the dial (right or left), queued and played in console time.
#[no_mangle]
pub unsafe extern "C" fn tama_turn(t: *mut Tama, right: i32) {
    let t = &mut *t;
    if t.tours.is_empty() && t.reveiller() {
        return; // the first touch wakes the console
    }
    if t.tours.len() < 32 {
        t.tours.push_back(right != 0);
    }
}

/// The pet, read live: out[0] found (1/0), [1] character, [2] stage, [3] hunger 0..6,
/// [4] happiness 0..20, [5] sick (never while the game's sitter is there: tama_sitter), [6] planet
/// level, [7] RAM address of the settings block.
#[no_mangle]
pub unsafe extern "C" fn tama_pet(t: *mut Tama, out: *mut i32) {
    let t = &mut *t;
    let o = std::slice::from_raw_parts_mut(out, 8);
    o.fill(0);
    let Some((b, p)) = t.trouver_bloc() else { return };
    let ram = &t.m.bus.sram.data;
    let r = &ram[b + p..b + p + 0x20];
    let niveau = if p == 0x114 { 0x88 } else { 0x7C };
    o[0] = 1;
    o[1] = u16::from_le_bytes([r[4], r[5]]) as i32;
    o[2] = ((r[0x18] >> 2) & 7) as i32;
    o[3] = r[0x1C] as i32;
    o[4] = r[0x1D] as i32;
    o[5] = if r[0x10] == E_GARDE { 0 } else { r[0x10] as i32 };
    o[6] = (ram[b + niveau] & 15) as i32;
    o[7] = (0x1800_0000 + b) as i32;
}

/// Whether the game's own sitter, hired in the lab, looks after the pet now (1, else 0). All care
/// from outside waits meanwhile, by itself.
#[no_mangle]
pub unsafe extern "C" fn tama_sitter(t: *mut Tama) -> i32 {
    let t = &mut *t;
    let Some((b, p)) = t.trouver_bloc() else { return 0 };
    let r = &t.m.bus.sram.data[b + p..b + p + 0x11];
    (r[0x10] == E_GARDE && (r[4] != 0 || r[5] != 0)) as i32
}

/// Care now, by bits: 1 feeds, 2 plays, 4 cures, 8 cleans (no poop), 16 puts the pet to sleep,
/// 32 wakes it, 64 cheers it up (a pet whose meters are full and that still cries, sulks or looks
/// sick on screen looks content again). 1 done, 0 no pet found. While the game's sitter is there
/// (tama_sitter) only 16 and 32 do anything.
///
/// 16, 32 and 64 act on the field on screen only (nothing happens in space, in the cell or in a
/// menu) and show the next time the pet goes back to idling: at the next touch of the dial
/// (one step is enough and does not zoom). Sleep is the picture only: the game's clock and bedtime are
/// not changed, and the field built anew (after a zoom out to space) shows the game's own state.
#[no_mangle]
pub unsafe extern "C" fn tama_care(t: *mut Tama, what: u32) -> i32 {
    (*t).soins(what) as i32
}

/// Care kept up by itself, every 10 s of console time: the bits 1, 2, 4, 8 and 64 of tama_care
/// (0: off; sleep and wake are not repeated).
#[no_mangle]
pub unsafe extern "C" fn tama_auto_care(t: *mut Tama, what: u32) {
    let t = &mut *t;
    t.soins_auto = what;
    t.soins_a = 0;
}

/// The settings block's working copy (4096 bytes into out), for looking into the game.
/// 1 when found.
#[no_mangle]
pub unsafe extern "C" fn tama_block(t: *mut Tama, out: *mut u8) -> i32 {
    let t = &mut *t;
    let Some((b, _)) = t.trouver_bloc() else { return 0 };
    std::ptr::copy_nonoverlapping(t.m.bus.sram.data[b..].as_ptr(), out, 0x1000);
    1
}

/// Lets go of every key and the dial (nothing stays held when the app looks away).
#[no_mangle]
pub unsafe extern "C" fn tama_release_all(t: *mut Tama) {
    let t = &mut *t;
    for p in [0x08, 0x09, 0x0A, 0x0B, 0x20, 0x21] {
        t.m.relacher(p);
    }
    t.tours.clear();
    t.phase = 0;
    t.auto_relache = 0;
}

/// Console cycles skipped while the console slept (not emulated: only its clock ran).
#[no_mangle]
pub unsafe extern "C" fn tama_skipped(t: *const Tama) -> u64 {
    (*t).veilles_sautees
}

/// Debugging: logs the accesses to one 4 KB page of registers (0 stops), and prints them.
#[no_mangle]
pub unsafe extern "C" fn tama_debug_trace(t: *mut Tama, page: u32, print: i32) {
    let t = &mut *t;
    if print != 0 {
        for e in &t.m.bus.mmio_trace.log {
            println!("pc {:08X} {} {:08X} = {:08X}", e.pc, if e.is_write { "W" } else { "R" }, e.addr, e.value);
        }
        t.m.bus.mmio_trace.log.clear();
    }
    t.m.bus.mmio_trace.log_page = if page != 0 { Some(page) } else { None };
}

/// The link port (the console's UART at 460800 baud, through which a real unit plays with
/// another): bytes the console sent, up to max into out. Returns how many.
#[no_mangle]
pub unsafe extern "C" fn tama_link_take(t: *mut Tama, out: *mut u8, max: u32) -> u32 {
    let t = &mut *t;
    let q = &mut t.m.periph.uart.tx_out;
    let n = q.len().min(max as usize);
    for i in 0..n {
        *out.add(i) = q.pop_front().unwrap_or(0);
    }
    n as u32
}

/// Bytes arriving on the link port (from the other console).
#[no_mangle]
pub unsafe extern "C" fn tama_link_give(t: *mut Tama, data: *const u8, n: u32) {
    let t = &mut *t;
    t.m.periph.uart.inject_rx_bytes(std::slice::from_raw_parts(data, n as usize));
}

/// Empties the link line both ways (when a link starts: the boot log waiting there is not for the
/// other console).
#[no_mangle]
pub unsafe extern "C" fn tama_link_clear(t: *mut Tama) {
    (*t).m.periph.uart.vider_la_ligne();
}

/// Writes n bytes at offset into the game's settings block (RAM and flash, checksum fixed). 1 ok.
#[no_mangle]
pub unsafe extern "C" fn tama_block_write(t: *mut Tama, offset: u32, data: *const u8, n: u32) -> i32 {
    let t = &mut *t;
    let d = std::slice::from_raw_parts(data, n as usize).to_vec();
    t.ecrire_bloc(offset as usize, &d) as i32
}

/// Where the pet's record and the planet level sit in the settings block: out[0] pet, out[1] level,
/// out[2] the countdown to a death by a cold, the one by hunger behind it (0: none known).
#[no_mangle]
pub unsafe extern "C" fn tama_pet_places(t: *mut Tama, out: *mut u32) {
    let t = &*t;
    let p = t.place_du_tama();
    *out = p as u32;
    *out.add(1) = if p == 0x114 { 0x88 } else { 0x7C };
    *out.add(2) = t.place_des_comptes().map_or(0, |c| (p + c) as u32);
}

/// The console's seconds counter (its clock is the settings' origin plus this).
#[no_mangle]
pub unsafe extern "C" fn tama_seconds(t: *const Tama) -> u32 {
    (*t).m.periph.snsys.secondes
}

/// Debugging (examples only): the machine inside.
#[doc(hidden)]
pub unsafe fn machine<'a>(t: *mut Tama) -> &'a mut Machine {
    &mut (*t).m
}

/// Debugging (examples only): one instruction as the run does it (TE waits skipped).
#[doc(hidden)]
pub unsafe fn step_one(t: *mut Tama) {
    let t = &mut *t;
    if t.etage2.0 {
        let n = t.m.instructions_per_frame;
        t.m.instructions_per_frame = 1;
        t.tranche_etage2(u64::MAX);
        t.m.instructions_per_frame = n;
        return;
    }
    t.chercher_lecture();
    if Some(t.m.cpu.regs.pc) == t.lecture_broche && t.m.cpu.regs.get_reg(0) == t.broche_te() {
        t.attendre_te();
    }
    t.m.step();
}

/// Debugging (examples only): the recompiler on or off.
#[doc(hidden)]
pub unsafe fn set_recomp(t: *mut Tama, on: bool) {
    (*t).recomp_on = on;
}

// ---- memory tool ----------------------------------------------------------------------------

/// Work RAM (SRAM, the game's live state, at 0x18000000 on the console).
pub const MEM_SRAM: u32 = 0;
/// The 16 MB flash (the ROM and its save areas, 0x1000.. and 0xEFE000..).
pub const MEM_FLASH: u32 = 1;
/// Program RAM (code and data copied there at boot, from 0x0).
pub const MEM_PRAM: u32 = 2;

fn memoire(m: &mut Machine, region: u32) -> Option<&mut Vec<u8>> {
    match region {
        MEM_SRAM => Some(&mut m.bus.sram.data),
        MEM_FLASH => Some(&mut m.bus.flash.data),
        MEM_PRAM => Some(&mut m.bus.pram.data),
        _ => None,
    }
}

/// Size of a memory region in bytes (0: no such region).
#[no_mangle]
pub unsafe extern "C" fn tama_mem_size(t: *mut Tama, region: u32) -> u32 {
    memoire(&mut (*t).m, region).map_or(0, |m| m.len() as u32)
}

/// Copies `n` bytes of a region from `addr` into `out`. Returns the bytes copied.
#[no_mangle]
pub unsafe extern "C" fn tama_mem_read(t: *mut Tama, region: u32, addr: u32, out: *mut u8, n: u32) -> u32 {
    let Some(m) = memoire(&mut (*t).m, region) else { return 0 };
    let a = (addr as usize).min(m.len());
    let k = (n as usize).min(m.len() - a);
    std::ptr::copy_nonoverlapping(m[a..].as_ptr(), out, k);
    k as u32
}

/// Writes `n` bytes into a region at `addr` (live; a flash write is kept with the save).
#[no_mangle]
pub unsafe extern "C" fn tama_mem_write(t: *mut Tama, region: u32, addr: u32, data: *const u8, n: u32) -> u32 {
    let t = &mut *t;
    let Some(m) = memoire(&mut t.m, region) else { return 0 };
    let a = addr as usize;
    if a >= m.len() {
        return 0;
    }
    let k = (n as usize).min(m.len() - a);
    std::ptr::copy_nonoverlapping(data, m[a..].as_mut_ptr(), k);
    if region == MEM_FLASH {
        t.m.bus.flash.revision += 1;
    }
    k as u32
}

/// Holds `n` bytes at `addr` (the game cannot change them); n = 0 lets go of that address.
#[no_mangle]
pub unsafe extern "C" fn tama_mem_freeze(t: *mut Tama, region: u32, addr: u32, data: *const u8, n: u32) {
    let t = &mut *t;
    t.gels.retain(|(r, a, _)| !(*r == region && *a == addr));
    if n > 0 {
        t.gels.push((region, addr, std::slice::from_raw_parts(data, n as usize).to_vec()));
        t.geler();
    }
}

/// Lets go of every held value.
#[no_mangle]
pub unsafe extern "C" fn tama_mem_unfreeze_all(t: *mut Tama) {
    (*t).gels.clear();
}

/// Debugging (examples only, feature "stats"): what still runs through Capybara.
#[doc(hidden)]
pub unsafe fn print_recomp_stats(t: *mut Tama) {
    #[cfg(feature = "stats")]
    {
        let s = &(*t).recomp.stats;
        let tot: u64 = s.values().sum();
        let mut v: Vec<_> = s.iter().collect();
        v.sort_by(|a, b| b.1.cmp(a.1));
        println!("native: {:.1}%", *s.get(&0).unwrap_or(&0) as f64 * 100.0 / tot.max(1) as f64);
        for (k, n) in v.iter().filter(|x| *x.0 != 0).take(40) {
            println!("  {:04X}  {:5.2}%", k, **n as f64 * 100.0 / tot as f64);
        }
    }
    let _ = t;
}

/// For the native-code generator (examples/aot_gen.rs): the hot blocks of this run.
#[doc(hidden)]
pub unsafe fn recomp_emit(t: *mut Tama, min_hits: u64) -> Vec<(u32, u64, u32, u64, String)> {
    (*t).recomp.emit(min_hits)
}
