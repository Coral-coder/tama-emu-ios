// A programmer for the toy's flash chip (an 8-legged SPI NOR flash, 16 MB), for a toy that no
// longer starts: six wires from the chip's legs to this board (chip select, clock, data in,
// data out, 3.3 V, ground), and the app reads, compares and writes the chip in 4 KB sectors.
//
// The app talks to it over the board's USB serial port, or over TCP port 2324, in frames:
//   in : A5 'T' 'P' cmd | address (4, little endian) | length (2) | payload | CRC-32 of all before
//   out: 5A 'T' 'P' cmd | status (1) | length (2) | payload | CRC-32 of all before
//   1 SETUP  payload: pins cs, clk, mosi, miso (1 each), speed in kHz (2).  -> JEDEC id (3), status register (1)
//   2 READ   payload: count (2, up to 4096)                               -> the bytes
//   3 CRC    payload: count (4)                                           -> CRC-32 of the range (4)
//   4 WRITE  payload: one sector of 4096 bytes for `address`              -> CRC-32 of the sector now (4);
//            status 0 written and read back, 3 it already held these bytes, 1 it does not hold them
//   5 RELEASE                                                             -> the pins let go
// Status 0xFF: not set up, or a bad frame.
#pragma once
#include <Arduino.h>
#include <SPI.h>

class ChipProg {
 public:
  typedef void (*Sink)(const uint8_t *, size_t);

  void feed(const uint8_t *d, size_t n, Sink out) {
    for (size_t i = 0; i < n; i++) {
      if (len < sizeof(in)) in[len++] = d[i];
      // a frame starts with A5 'T' 'P': anything else in front is dropped
      while (len > 0 && !(in[0] == 0xA5 && (len < 2 || in[1] == 'T') && (len < 3 || in[2] == 'P'))) {
        memmove(in, in + 1, --len);
      }
      if (len < 10) continue;
      size_t pl = in[8] | (in[9] << 8);
      if (pl > 4096) {
        len = 0;
        continue;
      }
      if (len < 10 + pl + 4) continue;
      uint32_t want = in[10 + pl] | (in[11 + pl] << 8) | (in[12 + pl] << 16) | ((uint32_t)in[13 + pl] << 24);
      if (crc(in, 10 + pl) == want) handle(in[3], in[4] | (in[5] << 8) | (in[6] << 16) | ((uint32_t)in[7] << 24), in + 10, pl, out);
      len = 0;
    }
  }

  bool busy() const { return ready; }

 private:
  uint8_t in[10 + 4096 + 4];
  size_t len = 0;
  uint8_t sector[4096], now[4096];
  SPIClass *spi = nullptr;
  int cs = -1, clk = -1, mosi = -1, miso = -1;
  uint32_t hz = 2000000;
  bool ready = false;

  static uint32_t crc(const uint8_t *p, size_t n, uint32_t c = 0xFFFFFFFF, bool last = true) {
    for (size_t i = 0; i < n; i++) {
      c ^= p[i];
      for (int k = 0; k < 8; k++) c = (c & 1) ? (0xEDB88320u ^ (c >> 1)) : (c >> 1);
    }
    return last ? ~c : c;
  }

  void reply(Sink out, uint8_t cmd, uint8_t status, const uint8_t *p, size_t n) {
    static uint8_t f[7 + 4096 + 4];
    f[0] = 0x5A, f[1] = 'T', f[2] = 'P', f[3] = cmd, f[4] = status, f[5] = n & 255, f[6] = n >> 8;
    if (n) memcpy(f + 7, p, n);
    uint32_t c = crc(f, 7 + n);
    f[7 + n] = c, f[8 + n] = c >> 8, f[9 + n] = c >> 16, f[10 + n] = c >> 24;
    out(f, 11 + n);
  }

  // ---- the chip ----
  void start() {
    spi->beginTransaction(SPISettings(hz, MSBFIRST, SPI_MODE0));
    digitalWrite(cs, LOW);
  }
  void stop() {
    digitalWrite(cs, HIGH);
    spi->endTransaction();
  }
  void addr(uint8_t op, uint32_t a) {
    spi->transfer(op);
    spi->transfer(a >> 16);
    spi->transfer(a >> 8);
    spi->transfer(a);
  }
  uint8_t statusReg() {
    start();
    spi->transfer(0x05);
    uint8_t s = spi->transfer(0);
    stop();
    return s;
  }
  void writeEnable() {
    start();
    spi->transfer(0x06);
    stop();
  }
  bool idle(uint32_t ms) {
    uint32_t t0 = millis();
    while (statusReg() & 1) {
      if (millis() - t0 > ms) return false;
      delayMicroseconds(200);
    }
    return true;
  }
  void readAt(uint32_t a, uint8_t *to, size_t n) {
    start();
    addr(0x03, a);
    spi->transferBytes(nullptr, to, n);
    stop();
  }
  bool writeSector(uint32_t a, const uint8_t *d, uint8_t *status) {
    readAt(a, now, 4096);
    if (!memcmp(now, d, 4096)) {
      *status = 3;
      return true;
    }
    // a chip that protects its blocks: let go of that first
    if (statusReg() & 0x3C) {
      writeEnable();
      start();
      spi->transfer(0x01);
      spi->transfer(0x00);
      stop();
      idle(200);
    }
    bool blank = true, ff = true;
    for (int i = 0; i < 4096; i++) {
      if (now[i] != 0xFF) blank = false;
      if (d[i] != 0xFF) ff = false;
    }
    if (!blank) {
      writeEnable();
      start();
      addr(0x20, a);
      stop();
      if (!idle(1500)) return false;
    }
    if (!ff) {
      for (int p = 0; p < 4096; p += 256) {
        writeEnable();
        start();
        addr(0x02, a + p);
        spi->transferBytes(d + p, nullptr, 256);
        stop();
        if (!idle(100)) return false;
      }
    }
    readAt(a, now, 4096);
    *status = memcmp(now, d, 4096) ? 1 : 0;
    return true;
  }

  void handle(uint8_t cmd, uint32_t a, const uint8_t *p, size_t n, Sink out) {
    if (cmd == 1 && n >= 6) {
      release();
      cs = (int8_t)p[0], clk = (int8_t)p[1], mosi = (int8_t)p[2], miso = (int8_t)p[3];
      hz = (uint32_t)(p[4] | (p[5] << 8)) * 1000;
      if (hz < 100000) hz = 100000;
      if (hz > 20000000) hz = 20000000;
      pinMode(cs, OUTPUT);
      digitalWrite(cs, HIGH);
#if CONFIG_IDF_TARGET_ESP32
      spi = new SPIClass(HSPI);
#else
      spi = new SPIClass(FSPI);
#endif
      spi->begin(clk, miso, mosi, -1);
      ready = true;
      // wake it should it be in its power-down, then ask who it is
      start();
      spi->transfer(0xAB);
      stop();
      delay(2);
      uint8_t r[4];
      start();
      spi->transfer(0x9F);
      r[0] = spi->transfer(0), r[1] = spi->transfer(0), r[2] = spi->transfer(0);
      stop();
      r[3] = statusReg();
      reply(out, cmd, 0, r, 4);
      return;
    }
    if (cmd == 5) {
      release();
      reply(out, cmd, 0, nullptr, 0);
      return;
    }
    if (!ready) {
      reply(out, cmd, 0xFF, nullptr, 0);
      return;
    }
    if (cmd == 2 && n >= 2) {
      size_t count = p[0] | (p[1] << 8);
      if (count > 4096) count = 4096;
      readAt(a, now, count);
      reply(out, cmd, 0, now, count);
    } else if (cmd == 3 && n >= 4) {
      uint32_t count = p[0] | (p[1] << 8) | (p[2] << 16) | ((uint32_t)p[3] << 24), c = 0xFFFFFFFF;
      for (uint32_t o = 0; o < count; o += 4096) {
        size_t k = count - o < 4096 ? count - o : 4096;
        readAt(a + o, now, k);
        c = crc(now, k, c, false);
      }
      c = ~c;
      uint8_t r[4] = {(uint8_t)c, (uint8_t)(c >> 8), (uint8_t)(c >> 16), (uint8_t)(c >> 24)};
      reply(out, cmd, 0, r, 4);
    } else if (cmd == 4 && n == 4096) {
      memcpy(sector, p, 4096);
      uint8_t st = 1;
      if (!writeSector(a & ~0xFFFu, sector, &st)) st = 1;
      uint32_t c = crc(now, 4096);
      uint8_t r[4] = {(uint8_t)c, (uint8_t)(c >> 8), (uint8_t)(c >> 16), (uint8_t)(c >> 24)};
      reply(out, cmd, st, r, 4);
    } else {
      reply(out, cmd, 0xFF, nullptr, 0);
    }
  }

  void release() {
    if (spi) {
      spi->end();
      delete spi;
      spi = nullptr;
    }
    for (int pin : {cs, clk, mosi, miso}) {
      if (pin >= 0) pinMode(pin, INPUT);
    }
    ready = false;
  }
};
