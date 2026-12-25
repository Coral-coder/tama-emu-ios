// C interface of native/tama_core (the Capybara Tamagotchi Paradise emulator, GPL-3.0).
#pragma once
#include <stdint.h>

typedef struct Tama Tama;

Tama *tama_new(void);
void tama_free(Tama *t);
/// 1 bootable, 0 encrypted (key missing or wrong), -1 error.
int32_t tama_load(Tama *t, const char *dump, uint32_t key, int32_t has_key);
/// 1 save applied, 0 new game, -1 error.
int32_t tama_open_save(Tama *t, const char *path);
/// 1 written, 0 nothing to write, -1 error.
int32_t tama_write_save(Tama *t);
uint64_t tama_run(Tama *t, uint64_t cycles, uint32_t budget_ms);
uint64_t tama_cycles_per_second(void);
int32_t tama_running(const Tama *t);
/// 128 x 128 RGB565; returns 1 when it changed.
int32_t tama_screen(Tama *t, uint16_t *out);
/// out[0] width, out[1] height: 128 x 128, or 160 x 128 on the boards with the wide panel.
void tama_screen_size(const Tama *t, uint32_t *out);
/// The whole screen as RGB565 into out, which holds cap values; 1 when it changed, -1 too small.
int32_t tama_screen_full(Tama *t, uint16_t *out, uint32_t cap);
/// Pins: A 0x09, B 0x0B, C 0x0A, wheel press 0x08, encoder 0x20 / 0x21.
void tama_press(Tama *t, uint32_t pin);
void tama_release(Tama *t, uint32_t pin);
float tama_note(Tama *t);
/// The console's clock: cycles run (and skipped asleep) since it was loaded.
uint64_t tama_clock(const Tama *t);
/// The changes of the note since the last call, oldest first: the clock at each and the note in Hz
/// (0: silence). Returns how many, at most max.
uint32_t tama_note_events(Tama *t, uint64_t *at, float *hz, uint32_t max);
uint32_t tama_sounds(const Tama *t);
int32_t tama_sleeping(const Tama *t);
/// Local time in seconds since 2025-01-01 (the firmware's epoch).
int32_t tama_sync_clock(Tama *t, uint64_t local_secs_since_2025);
void tama_auto_date(Tama *t, uint32_t seconds);
void tama_advance(Tama *t, uint32_t seconds);
uint32_t tama_idle_seconds(Tama *t);
int32_t tama_export_flash(const Tama *t, const char *path);
uint32_t tama_mem_size(Tama *t, uint32_t region);
uint32_t tama_mem_read(Tama *t, uint32_t region, uint32_t addr, uint8_t *out, uint32_t n);
uint32_t tama_mem_write(Tama *t, uint32_t region, uint32_t addr, const uint8_t *data, uint32_t n);
void tama_mem_freeze(Tama *t, uint32_t region, uint32_t addr, const uint8_t *data, uint32_t n);
void tama_mem_unfreeze_all(Tama *t);
uint64_t tama_waits_skipped(const Tama *t);
/// Wakes the console from its power-save sleep. 1 when it was asleep.
int32_t tama_wake(Tama *t);
/// Keeps the console from its power-save sleep while on (1); no key is pressed for it.
void tama_stay_awake(Tama *t, int32_t on);
/// One step of the dial (right 1, left 0), queued and played in console time.
void tama_turn(Tama *t, int32_t right);
/// The pet, read live: out[0] found (1/0), [1] character, [2] stage, [3] hunger 0..6,
/// [4] happiness 0..20, [5] sick, [6] planet level, [7] address of the settings block.
void tama_pet(Tama *t, int32_t *out);
/// Whether the game's own sitter looks after the pet now (1): all care from outside then waits.
int32_t tama_sitter(Tama *t);
/// Care kept up by itself every 10 s of game time: 1 feed, 2 play, 4 cure, 8 clean (no poop),
/// 64 cheer up (0 off). Sleep and wake (16, 32) are not repeated.
void tama_auto_care(Tama *t, uint32_t what);
/// Care now: 1 feed, 2 play, 4 cure, 8 clean (removes the poop, on screen at once), 16 sleep,
/// 32 wake, 64 cheer up (a pet with full meters that still cries, sulks or looks sick looks
/// content again). 16, 32 and 64 only act while the pet's field is on screen and show at the next
/// touch of the dial (one tama_turn step is enough and does not zoom); sleep is the picture only, the game's
/// bedtime is not changed. 1 done, 0 no pet.
int32_t tama_care(Tama *t, uint32_t what);
/// The reset button: the core restarts on its save.
void tama_reset(Tama *t);
/// Lets go of every key and the dial.
void tama_release_all(Tama *t);
