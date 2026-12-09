# Tama Bridge (ESP32)

A small ESP32 between a Tamagotchi's link port and the Tama app: for an iPhone (which cannot use
USB serial adapters), over **Bluetooth LE** or **Wi-Fi**, and between two real toys directly
(two bridges talking Bluetooth: a playdate with no phone).

## Getting the firmware on the board

**In the browser (any computer, Chrome or Edge):** https://coral-coder.github.io/tama-emu-ios/ —
plug the board in, press Install, pick its port.

**Windows (easiest):** Releases page of this repository → the newest `esp32-bridge-…` →
download `Tama-Bridge-Windows-flasher.zip`, unzip it, plug the ESP32 in with USB and
double-click **flash.bat**. It finds the board, recognises its chip and writes the right firmware.
If the board is not found: install its USB driver (CP210x or CH340), or hold **BOOT** while
plugging it in.

**Other systems:** write the `.bin` for your chip at address `0x0` with esptool, or in Chrome at
https://espressif.github.io/esptool-js/.

**From the source:** Arduino IDE with *esp32 by Espressif* **3.3.x** (not 4.x) and the libraries
*ArduinoJson* and (Heltec) *ESP8266 and ESP32 OLED driver for SSD1306 displays*; for a Heltec,
add `#define BOARD_HELTEC_V3` (or `_V4`) at the top; open
`esp32-bridge.ino`, partition scheme *Minimal SPIFFS (1.9MB APP with OTA)*, upload. Not *Huge APP*:
it has one program slot only ("No OTA"), so the app could not update the bridge over Bluetooth.

## Boards and wiring

Any ESP32 with Bluetooth LE. Not the ESP32-S2 (no Bluetooth).

| Chip | Bridge RX (from toy TX) | Bridge TX (to toy RX) |
|---|---|---|
| ESP32 (T-LoRa v1.3, DevKit) | GPIO 34 | GPIO 13 |
| ESP32-C3 (SuperMini, XIAO C3) | GPIO 20 | GPIO 21 |
| ESP32-S3 (XIAO S3) | GPIO 44 | GPIO 43 |
| ESP32-C6 (XIAO C6, DevKit) | GPIO 17 | GPIO 16 |
| Heltec WiFi LoRa 32 V3 / V4 (screen) | GPIO 47 | GPIO 48 |
| LilyGO T-LoRa (T3) V1.6.1 (screen) | GPIO 34 (JP2 pin 10) | GPIO 4 (JP2 pin 2) |

Wiring picture for the T-LoRa V1.6.1: [docs/img/tlora-v161-wiring.png](../../docs/img/tlora-v161-wiring.png)

The Heltec boards show the bridge's state on their screen: the app connection, the link to
another bridge, the Wi-Fi address and the bytes to and from the toy. The Windows flasher asks
which board it is when it finds an ESP32-S3.

Plus **GND to GND**. Three wires only: do not connect the toy's power. The line is 3.3 V.
If nothing comes through, swap TX and RX. Smallest boards: ESP32-C3 SuperMini (about 22 × 18 mm),
Seeed XIAO (21 × 17.5 mm).

## Using it with the app

* **Tools → Dongle:** finds the bridge over Bluetooth and shows its settings: its name, the line
  speed, Wi-Fi (its own network, or join yours), and the link to another bridge.
* **Tools → Hardware:** connect to it for play: *Scan for bridges* (Bluetooth), or Wi-Fi to
  `192.168.4.1` port 23 (its own network **Tama-Bridge**, password `tamagotchi`) or to the address
  the Dongle page shows when it has joined your network (also `tama-bridge.local`).
* Then in a game: **⋯ → Link with my real unit**, or Paramix's Device page.

## If Bluetooth drops while connecting

* Firmware 2.10 or later asks the phone for connection timing an iPhone holds on to (a longer
  timeout), which is the first thing to try: update over USB or from the Dongle page.
* The bridge's own Wi-Fi network shares the radio with Bluetooth. Espressif lists Bluetooth beside
  a Wi-Fi access point that a device has joined as "supported, but unstable". If the iPhone has
  joined **Tama-Bridge** (Settings → Wi-Fi), forget that network or turn its Auto-Join off, or set
  the bridge's Wi-Fi to *Off* in Tools → Dongle when you only use Bluetooth.
* Boards with an antenna connector (the Seeed XIAO ESP32-S3) need their antenna attached.
* With the link to another bridge on and that bridge switched off, firmware before 2.10 kept trying
  to reach it while the app was connected.

## Updates and going back

An update from the app goes into the second program slot and starts only when it arrived whole
(size and MD5). From 2.10 the new firmware also starts on trial: if it resets or crashes in its
first 20 seconds, before the app has connected to it, the board goes back to the firmware it had.

A tama-iCOM (the USB network build) plugged into the phone takes updates over that cable from
2.10 on: the app sends the image to 192.168.7.1 port 2326, which only answers on the cable, not on
Wi-Fi. That takes seconds instead of minutes, and a Bluetooth drop does not stop it. The first
2.10 still has to go on over Bluetooth or the web flasher. With Wi-Fi off (Tools → Dongle) the
cable keeps working.

## Two real toys, no phone

Each toy gets a bridge. In **Tools → Dongle**, connected to one of them: **Link to another
bridge** → pick the other → on. The two bridges keep the link (also after a restart); start the
playdate on both toys. Turn the link on in one bridge only.

The line runs at 460800 baud (the Paradise); for a first-generation toy's comm board, change it in
the Dongle page.
