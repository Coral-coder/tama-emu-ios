#include <stdint.h>
/* Tropical */
#define BLOCK ((volatile uint8_t *)0x18000BE4u)   /* the game's working copy of its settings */
#define REC   (BLOCK + 0x114)                     /* the pet's record */
#define COND  REC[0x10]                           /* 0 well, 1 sitter, 2 cold, 3 injury, 4.. dying */
#define NOW   ((volatile uint16_t *)0x18001BECu)  /* year, month, day, hour, minute, second */
#define FLAGS ((volatile uint8_t *)0x18001BE8u)
#define PINS  (*(volatile uint32_t *)0x40018000u) /* port 0; buttons pull low: A 9, B 11, C 10, wheel 8 */

/* our settings, in the unused end of the settings block (saved with it) */
#define CFG   (BLOCK + 0xF10)
#define MAGIC 0x5A
enum { F_SITTER = 1, F_NOMESS = 2, F_FEED = 4, F_PLAY = 8 };
/* CFG[0] magic, [1] switches, [2] sitter hour, [3] sitter minute, [4..5] day last touched,
   [6..7] day the sitter was last sent */

static uint16_t today(void) { return (uint16_t)((NOW[0] - 2024) * 372 + NOW[1] * 31 + NOW[2]); }
static uint16_t get16(int i) { return (uint16_t)(CFG[i] | CFG[i + 1] << 8); }
static void set16(int i, uint16_t v) { CFG[i] = v & 255; CFG[i + 1] = v >> 8; }
static int has_pet(void) { return REC[4] || REC[5]; }

static void care(void) {
  if (CFG[0] != MAGIC || !has_pet()) {
    /* no settings: the sitter still cleans */
    if (has_pet() && COND == 1) { REC[0x3C] = 0; REC[0x1C] = 6; REC[0x1D] = 20; }
    return;
  }
  uint8_t f = CFG[1];
  if ((f & F_SITTER) && COND != 1 && (COND == 0 || COND == 2 || COND == 3)) {
    uint16_t d = today();
    unsigned now = NOW[3] * 60u + NOW[4], at = CFG[2] * 60u + CFG[3];
    if (now >= at && now < 19 * 60 - 1 && get16(4) != d && get16(6) != d) {
      COND = 1;          /* what hiring does */
      FLAGS[0] |= 0x80;
      set16(6, d);
    }
  }
  if (COND == 1) { REC[0x3C] = 0; REC[0x1C] = 6; REC[0x1D] = 20; return; }
  if (f & F_NOMESS) { REC[0x3C] = 0; if (COND == 2) COND = 0; }
  if (f & F_FEED) REC[0x1C] = 6;
  if (f & F_PLAY) REC[0x1D] = 20;
}

void tick(void) { care(); }

void touched(void) {
  if (CFG[0] == MAGIC && (PINS & 0x0F00) != 0x0F00) set16(4, today());
  care();
}
