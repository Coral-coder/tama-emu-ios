// A small program of our own that stands in for a game when the Apple TV app is checked: it runs
// in the emulator like one (screen, keys, dial, its state in the flash). Not made from any ROM.
//
//   nothing pressed  blue, A red   B green   C yellow   the dial's push magenta
//   a white column   moves one step (8 pixels) with each click of the dial
//   white squares    along the top: how often B was pressed, kept in the flash (= in the save)
//   four fields      along the bottom: the last four keys pressed, in their colours, newest right
//
// build.sh makes ../ui/CheckProgram.swift from it.
typedef unsigned int u32;
typedef unsigned short u16;
#define R(a) (*(volatile u32 *)(a))
#define KEYS R(0x40018000)  // port 0: A 9, B 11, C 10, push 8; low when pressed
#define DIAL R(0x4001A000)  // port 2: pins 0 and 1
#define DMA 0x4000F000
#define PANEL 0x4000E01C
#define FLASH 0x40022000
#define PAGE 0x60EFE000
#define screen ((volatile u16 *)0x18008000)
#define page ((volatile u32 *)0x18004000)

static void flash(u32 way) {
  R(FLASH + 0x10C) = PAGE;
  R(FLASH + 0x104) = 4096;
  R(FLASH + 0x100) = (u32)page;
  R(FLASH + 0x108) = way;
  R(FLASH + 0x108) = way | 1;
}

void start(void) {
  flash(2);
  u32 count = page[0] == 0x4B434843 ? page[1] : 0;
  u32 at = 8, was = 0, dial = 3, last[4] = {0, 0, 0, 0};
  for (;;) {
    u32 k = ~KEYS;
    u32 back = 0x001F;
    if (k >> 9 & 1) back = 0xF800;
    if (k >> 11 & 1) back = 0x07E0;
    if (k >> 10 & 1) back = 0xFFE0;
    if (k >> 8 & 1) back = 0xF81F;
    u32 key = back == 0x001F ? 0 : back;
    if (key && key != was) {
      for (u32 i = 0; i < 3; i++) last[i] = last[i + 1];
      last[3] = key;
    }
    if (key == 0x07E0 && was != key) {
      for (u32 i = 0; i < 1024; i++) page[i] = 0;
      page[0] = 0x4B434843;
      page[1] = ++count;
      flash(0);
    }
    was = key;
    for (u32 y = 0; y < 128; y++)
      for (u32 x = 0; x < 128; x++) {
        // the dial's pins change for a moment only: looked at all the time
        u32 d = DIAL & 3;
        if (d != dial) {
          if (dial == 3 && d == 1) at = (at - 1) & 15;
          if (dial == 3 && d == 2) at = (at + 1) & 15;
          dial = d;
        }
        u32 c = back;
        if (y >= 32 && y < 96 && x >> 3 == at) c = 0xFFFF;
        if (y >= 8 && y < 16 && (x & 8) && x >> 4 < count) c = 0xFFFF;
        if (y >= 112) c = last[x >> 5];
        screen[y * 128 + x] = c;
      }
    R(DMA + 0x114) = 128 * 128;
    R(DMA + 0x10C) = PANEL;
    R(DMA + 0x108) = 0x18008000;
    R(DMA + 0x100) = 1;
    R(DMA + 0x08) = 1;
  }
}

__attribute__((section(".vectors"), used)) void *const vectors[2] = {(void *)0x18003F00, (void *)start};
