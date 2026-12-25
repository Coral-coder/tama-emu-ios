#include <stdint.h>
/* The places differ from game to game: games.sh */
#define BLOCK ((volatile uint8_t *)BLOCK_ADDR)   /* the game's working copy of its settings */
#define REC   (BLOCK + REC_OFF)                   /* the pet's record */
#define COND  REC[0x10]                           /* 0 well, 1 sitter, 2 cold, 3 injury, 4.. dying */
/* The game's countdowns to a death (seconds, 0 = none): a cold starts 36 hours, so does an empty
   stomach. They run on by themselves, the sitter included; only curing and feeding stop them. */
#define SICK_LEFT   (*(volatile uint32_t *)(REC + CD_OFF))
#define HUNGER_LEFT (*(volatile uint32_t *)(REC + CD_OFF + 4))
#define NOW   ((volatile uint16_t *)NOW_ADDR)    /* year, month, day, hour, minute, second */
#define FLAGS ((volatile uint8_t *)FLAGS_ADDR)
#define PINS  (*(volatile uint32_t *)0x40018000u) /* port 0; buttons pull low: A 9, B 11, C 10, wheel 8 */
#define NEXT  (*(volatile uint16_t *)NEXT_ADDR) /* the screen the game goes to when this one leaves */

/* our settings, in the unused end of the settings block (saved with it) */
#define CFG   (BLOCK + 0xFC0)  /* clear of what the menu (F00..F07) and six fields (F04..F6D) keep there */
#define MAGIC 0x5A
enum { F_SITTER = 1, F_NOMESS = 2, F_FEED = 4, F_PLAY = 8 };
/* CFG[0] magic, [1] switches, [2] sitter hour, [3] sitter minute, [4..5] day last touched,
   [6..7] day the sitter was last sent,
   [8] the menu asks for the connection screen, [9] how long A + C have been held */

static uint16_t today(void) { return (uint16_t)((NOW[0] - 2024) * 372 + NOW[1] * 31 + NOW[2]); }
static uint16_t get16(int i) { return (uint16_t)(CFG[i] | CFG[i + 1] << 8); }
static void set16(int i, uint16_t v) { CFG[i] = v & 255; CFG[i + 1] = v >> 8; }
static int has_pet(void) { return REC[4] || REC[5]; }

static void healthy(void) { SICK_LEFT = 0; REC[0x20] = 0; }
static void full(void) { REC[0x1C] = 6; HUNGER_LEFT = 0; }
/* what the sitter does beyond the game's own */
static void sat(void) { REC[POOP_OFF] = 0; REC[0x1D] = 20; full(); healthy(); }

static void care(void) {
  if (!has_pet() || COND > 3) return;
  if (CFG[0] != MAGIC) {
    /* no settings: the sitter still cleans */
    if (COND == 1) sat();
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
  if (COND == 1) { sat(); return; }
  if (f & F_NOMESS) {
    REC[POOP_OFF] = 0;
    if (COND == 2) COND = 0;
    if (COND == 0) healthy();
  }
  if (f & F_FEED) full();
  if (f & F_PLAY) REC[0x1D] = 20;
}

void tick(void) { care(); }

static void touched(void) {
  if (CFG[0] == MAGIC && (PINS & 0x0F00) != 0x0F00) set16(4, today());
  care();
}

/* A home screen's (or the farewell's) own update, then ours. The game's update returns LEAVE when
   the screen is done and the one in NEXT comes up. */
enum { SPACE_SCREEN = 29, LEAVE = 2 };
typedef uint32_t (*update_fn)(uint32_t, uint32_t, uint32_t, uint32_t);

static uint32_t screen(uint32_t game, int space, uint32_t a, uint32_t b, uint32_t c, uint32_t d) {
  touched();
  uint32_t r = ((update_fn)(game | 1))(a, b, c, d);
  if (CFG[8] == 1) { /* Connect in the menu: straight to the download screen, asleep or not */
    CFG[8] = 0;
    NEXT = DOWNLOAD_SCREEN;
    return LEAVE;
  }
  /* The menu opens on the space view only, which a sleeping or departed pet does not let you reach:
     A + C held on the other screens goes there, and holding on opens the menu. */
  if (!space) {
    if (PINS & 0x0600) {
      CFG[9] = 0;
    } else if (++CFG[9] >= 30) {
      CFG[9] = 0;
      NEXT = SPACE_SCREEN;
      return LEAVE;
    }
  }
  return r;
}

#define SCREEN(name, game, space)                                              \
  uint32_t name(uint32_t a, uint32_t b, uint32_t c, uint32_t d) {              \
    return screen(game, space, a, b, c, d);                                    \
  }
SCREEN(home_screen, G_HOME, 0)
SCREEN(space_screen, G_SPACE, 1)
SCREEN(field_screen, G_FIELD, 0)
SCREEN(cell_screen, G_CELL, 0)
SCREEN(dead_screen, G_DEAD, 0)
/* while the sitter is there the game stays on a screen of its own: without it, neither Connect nor
   the menu (and its switches) could be reached until the sitter left */
SCREEN(sitter_screen, G_SITTER, 0)
#ifdef G_FIELD2
SCREEN(field2_screen, G_FIELD2, 0)
#endif
#ifdef G_GALAXY
SCREEN(galaxy_screen, G_GALAXY, 0)
#endif
