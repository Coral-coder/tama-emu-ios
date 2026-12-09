// Tama serial bridge for any ESP32 with Bluetooth LE (ESP32, ESP32-C3, ESP32-S3, ESP32-C6).
//
// Wires a Tamagotchi's link port (UART, 460800 baud 8N1, 3.3 V) to:
//   * the Tama app over Bluetooth LE (Nordic UART Service, "Tama Bridge"),
//   * the Tama app over Wi-Fi (TCP port 23): its own network "Tama-Bridge" or your home network,
//   * another Tama Bridge over Bluetooth, directly (two real toys on a playdate, no phone needed).
// Its settings are kept on the board and changed from the app (Tools -> Dongle) over Bluetooth.
//
// Wiring: bridge TX -> toy RX, bridge RX <- toy TX, GND <-> GND (pins per chip below).
// Needs the library ArduinoJson, and for the Heltec boards "ESP8266 and ESP32 OLED driver for
// SSD1306 displays" (Library Manager); the esp32 core 3.3.x (4.x changed the Bluetooth library). Prebuilt files and a Windows flasher are on the
// repository's Releases page (esp32-bridge-*).

#include <ArduinoJson.h>
#include <BLE2902.h>
#include <BLEDevice.h>
#include <BLEServer.h>
#include <BLEUtils.h>
#include <ESPmDNS.h>
#include <Preferences.h>
#include <Update.h>
#include <WiFi.h>
#include <freertos/FreeRTOS.h>
#include <freertos/stream_buffer.h>
#include <driver/gpio.h>
#include <esp_ota_ops.h>
#include <esp_sleep.h>

// The chip programmer (chipprog.h) is only in the builds made with -DCHIP_PROG: the bridge itself
// is without it.
#ifdef CHIP_PROG
#include "chipprog.h"
#endif
// The bridge as a USB network adapter (usbnet.h): only in the builds made with -DUSB_NET.
#ifdef USB_NET
#include "usbnet.h"
#endif
#if defined(BOARD_HELTEC_V3) || defined(BOARD_HELTEC_V4) || defined(BOARD_TLORA_V161)
#include <SSD1306Wire.h>
#include <Wire.h>
#endif

#define FW_VERSION "2.10"
#ifdef CHIP_PROG
#define CHIP_NOTE " with the chip programmer"
#else
#define CHIP_NOTE ""
#endif
#ifdef USB_NET
#undef CHIP_NOTE
#define CHIP_NOTE " as a USB network adapter (192.168.7.1)"
#endif

#if defined(BOARD_HELTEC_V3) || defined(BOARD_HELTEC_V4)
// Heltec WiFi LoRa 32 V3 / V4 (ESP32-S3 with a 0.96" screen): toy line on header pins 47 / 48
// (43 / 44 go to the board's own USB chip)
static const int PIN_RX = 47, PIN_TX = 48;
#ifdef BOARD_HELTEC_V4
static const char *CHIP = "Heltec V4";
#else
static const char *CHIP = "Heltec V3";
#endif
#define HAS_SCREEN 1
#define SCREEN_SDA 17
#define SCREEN_SCL 18
#define SCREEN_RST 21
#define SCREEN_POWER 36  // Vext: LOW powers the screen
#define BOARD_LED 35
#define BOARD_BUTTON 0  // the PRG button: a click turns the screen's pages, held it switches the bridge off
#elif defined(BOARD_TLORA_V161)
// LilyGO T-LoRa (T3) V1.6.1, ESP32 with a 0.96" screen (LilyGO's schematic T3_V1.6.1): toy line
// on the right header JP2, RX = IO34 (pin 10), TX = IO4 (pin 2); GND on JP1 pin 2 or 4. The LoRa
// radio has 5, 18, 19, 23, 26, 27, 32, 33, the SD card slot 2, 13, 14, 15, the screen 21, 22,
// the battery 35, the LED 25.
static const int PIN_RX = 34, PIN_TX = 4;
static const char *CHIP = "T-LoRa V1.6.1";
#define HAS_SCREEN 1
#define SCREEN_SDA 21
#define SCREEN_SCL 22
#define BOARD_LED 25
#elif CONFIG_IDF_TARGET_ESP32C3
static const int PIN_RX = 20, PIN_TX = 21;
static const char *CHIP = "ESP32-C3";
#elif CONFIG_IDF_TARGET_ESP32S3
static const int PIN_RX = 44, PIN_TX = 43;
static const char *CHIP = "ESP32-S3";
#elif CONFIG_IDF_TARGET_ESP32C6
static const int PIN_RX = 17, PIN_TX = 16;
static const char *CHIP = "ESP32-C6";
#else
static const int PIN_RX = 34, PIN_TX = 13;  // the original ESP32 (T-LoRa v1.3, DevKit)
static const char *CHIP = "ESP32";
#endif

#if defined(BOARD_LED)
static const int LED = BOARD_LED;
#elif defined(LED_BUILTIN)
static const int LED = LED_BUILTIN;
#else
static const int LED = 2;
#endif

#if CONFIG_IDF_TARGET_ESP32
HardwareSerial Toy(2);
#else
HardwareSerial Toy(1);
#endif

#define NUS_SERVICE "6E400001-B5A3-F393-E0A9-E50E24DCCA9E"
#define NUS_RX "6E400002-B5A3-F393-E0A9-E50E24DCCA9E"  // written by the app (or a peer bridge)
#define NUS_TX "6E400003-B5A3-F393-E0A9-E50E24DCCA9E"  // notified to the app (or a peer bridge)
#define CFG_SERVICE "7A3E0001-6B5C-4C1D-9C2A-5D1E8F7A0001"
#define CFG_CHAR "7A3E0002-6B5C-4C1D-9C2A-5D1E8F7A0001"  // JSON lines both ways
#define OTA_CHAR "7A3E0003-6B5C-4C1D-9C2A-5D1E8F7A0001"  // the new firmware's bytes (update from the app)

// ---- update over Bluetooth ---------------------------------------------------------------------
// The app sends {"ota":{"size":n,"md5":"..."}} on the settings line, then the firmware image in
// writes to OTA_CHAR (each one answered, so nothing is lost), then {"otaEnd":true}. The image goes
// into the second program slot; only a complete image with the right MD5 is started.
volatile bool otaOn = false;
volatile uint32_t otaGot = 0, otaSize = 0;
volatile bool otaFailed = false;
volatile bool otaByCable = false;  // the image comes over the USB cable (tama-iCOM), not Bluetooth

// After an update the new firmware starts "on trial": the core would accept it at once, but here
// it is accepted only once it has run for a while with Bluetooth up (or the app has connected to
// it). If it crashes or resets before that, the board goes back to the firmware it had.
const uint32_t TRIAL_MS = 20000;
bool trialDone = false;
// the core (esp32-hal-misc.c, a C file) asks this at start: true leaves the decision to us
extern "C" bool verifyRollbackLater() { return true; }

void acceptFirmware() {
  if (trialDone) return;
  trialDone = true;
  const esp_partition_t *run = esp_ota_get_running_partition();
  esp_ota_img_states_t st;
  if (run && esp_ota_get_state_partition(run, &st) == ESP_OK && st == ESP_OTA_IMG_PENDING_VERIFY) {
    esp_ota_mark_app_valid_cancel_rollback();
    Serial.println("new firmware accepted");
  }
}

// a restart on purpose (settings, update): the firmware that is running has proved itself
void restartNow(uint32_t waitMs) {
  acceptFirmware();
  delay(waitMs);
  ESP.restart();
}

// ---- settings (kept on the board) -------------------------------------------------------------
struct Settings {
#ifdef USB_NET
  String name = "tama-iCOM";  // the adapter that is a USB network card too
#else
  String name = "Tama Bridge";
#endif
  uint32_t baud = 460800;
  uint8_t wifiMode = 1;  // 0 off, 1 its own network, 2 join a network
  String apPass = "tamagotchi";
  String ssid, pass;     // the network to join
  bool peerOn = false;   // link to another bridge over Bluetooth
  String peer;           // its address
} S;
Preferences prefs;

void loadSettings() {
  prefs.begin("tama", true);
  S.name = prefs.getString("name", S.name);
#ifdef USB_NET
  if (S.name == "Tama Bridge") S.name = "tama-iCOM";  // a board that was a plain bridge before
#endif
  S.baud = prefs.getUInt("baud", S.baud);
  S.wifiMode = prefs.getUChar("wifi", S.wifiMode);
  S.apPass = prefs.getString("appass", S.apPass);
  S.ssid = prefs.getString("ssid", "");
  S.pass = prefs.getString("pass", "");
  S.peerOn = prefs.getBool("peeron", false);
  S.peer = prefs.getString("peer", "");
  prefs.end();
}

void saveSettings() {
  prefs.begin("tama", false);
  prefs.putString("name", S.name);
  prefs.putUInt("baud", S.baud);
  prefs.putUChar("wifi", S.wifiMode);
  prefs.putString("appass", S.apPass);
  prefs.putString("ssid", S.ssid);
  prefs.putString("pass", S.pass);
  prefs.putBool("peeron", S.peerOn);
  prefs.putString("peer", S.peer);
  prefs.end();
}

uint32_t bytesIn = 0, bytesOut = 0;  // from / to the toy
// The board's own USB port as a plain serial adapter to the toy's line (boards whose USB port is
// the chip's own: S3, C3, C6): what a computer sends goes to the toy, what the toy says comes
// back, so the board stands in for a USB serial dongle (Paramix Studio, ParaLab: 460800 baud).
// Not in the chip programmer's build, which talks over that port itself.
#if ARDUINO_USB_CDC_ON_BOOT && !defined(CHIP_PROG)
#define USB_LINK 1
uint32_t usbSeen = 0;  // when the computer last sent something (0: never; nothing is sent back before)
#endif

// ---- Bluetooth: the app side (server) ---------------------------------------------------------
BLEServer *srv = nullptr;
BLECharacteristic *txChar = nullptr, *cfgChar = nullptr;
volatile bool appConnected = false;
volatile uint32_t advertiseAt = 0;  // when to advertise again after a connection (0: nothing due)
uint16_t payload = 20;
String cfgIn;          // a JSON line being received
volatile bool cfgPending = false;
String cfgLine;

// Connection timing within Apple's rules for accessories (Technical Q&A QA1931): interval 15 to
// 30 ms, no latency, supervision timeout 4 s (units of 1.25 ms and 10 ms). The bridge asked for
// nothing before, so the link kept whatever the phone picked; a long supervision timeout lets it
// ride out a moment when the radio is busy (Wi-Fi shares it) instead of dropping the connection.
const uint16_t CONN_MIN = 12, CONN_MAX = 24, CONN_LATENCY = 0, CONN_TIMEOUT = 400;

class ServerEvents : public BLEServerCallbacks {
  void onConnect(BLEServer *s) override {
    appConnected = true;
    // advertise again a little later, not while the phone is still finding the services:
    // the bridge stays visible for a peer bridge either way
    advertiseAt = millis() + 3000;
  }
#if defined(CONFIG_NIMBLE_ENABLED)
  void onConnect(BLEServer *s, ble_gap_conn_desc *desc) override {
    s->updateConnParams(desc->conn_handle, CONN_MIN, CONN_MAX, CONN_LATENCY, CONN_TIMEOUT);
  }
#elif defined(CONFIG_BLUEDROID_ENABLED)
  void onConnect(BLEServer *s, esp_ble_gatts_cb_param_t *param) override {
    s->updateConnParams(param->connect.remote_bda, CONN_MIN, CONN_MAX, CONN_LATENCY, CONN_TIMEOUT);
  }
#endif
  void onDisconnect(BLEServer *s) override {
    appConnected = false;
    payload = 20;
    advertiseAt = 0;
    BLEDevice::startAdvertising();
  }
};

// What the app sends over Bluetooth comes in pieces of a couple of hundred bytes with pauses
// between them. A toy that waits for a packet of 4 KB (a playdate) takes a pause in the middle
// for its end. So the pieces are gathered and go onto the toy's line in one run once nothing
// more has come for a moment (or the buffer fills): the toy sees what a wire would bring.
StreamBufferHandle_t bleIn = nullptr;
volatile uint32_t bleInAt = 0;
void bleToToy() {
  if (!bleIn) return;
  size_t n = xStreamBufferBytesAvailable(bleIn);
  if (!n || (millis() - bleInAt < 25 && n < 6000)) return;
  static uint8_t b[1024];
  while ((n = xStreamBufferReceive(bleIn, b, sizeof(b), 0)) > 0) Toy.write(b, n);
}

class RxEvents : public BLECharacteristicCallbacks {
  void onWrite(BLECharacteristic *c) override {
    // into a buffer, not onto the toy's line at once: see bleToToy()
    String v = c->getValue();
    if (v.length() && bleIn) {
      xStreamBufferSend(bleIn, v.c_str(), v.length(), pdMS_TO_TICKS(200));
      bleInAt = millis();
    }
    bytesOut += v.length();
  }
};

class OtaEvents : public BLECharacteristicCallbacks {
  void onWrite(BLECharacteristic *c) override {
    if (!otaOn || otaFailed || otaByCable) return;
    size_t n = c->getLength();
    if (n == 0) return;
    if (Update.write(c->getData(), n) != n) {
      otaFailed = true;
      return;
    }
    otaGot += n;
  }
};

class CfgEvents : public BLECharacteristicCallbacks {
  void onWrite(BLECharacteristic *c) override {
    cfgIn += c->getValue();
    int nl = cfgIn.indexOf('\n');
    if (nl >= 0) {
      cfgLine = cfgIn.substring(0, nl);
      cfgIn = cfgIn.substring(nl + 1);
      cfgPending = true;  // handled in loop(), not in the Bluetooth task
    }
  }
};

void notifyChunks(BLECharacteristic *c, const uint8_t *d, size_t n) {
  // the packet size the phone agreed to
  uint16_t mtu = srv ? srv->getPeerMTU(srv->getConnId()) : 23;
  payload = mtu > 23 ? min((int)mtu - 3, 244) : 20;
  for (size_t o = 0; o < n; o += payload) {
    size_t k = min((size_t)payload, n - o);
    c->setValue((uint8_t *)d + o, k);
    c->notify();
    // paced to what a phone takes (about 25 KB/s): faster, the Bluetooth stack drops packets
    // and a long answer from the toy arrives with holes
    delay(n > payload ? 10 : 2);
  }
}

void sendCfg(JsonDocument &doc) {
  String s;
  serializeJson(doc, s);
  s += "\n";
  if (appConnected && cfgChar) notifyChunks(cfgChar, (const uint8_t *)s.c_str(), s.length());
}

// ---- Bluetooth: the peer side (client to another bridge) --------------------------------------
BLEClient *peerClient = nullptr;
BLERemoteCharacteristic *peerRx = nullptr;
volatile bool peerConnected = false;
uint32_t peerRetryAt = 0;

void onPeerData(BLERemoteCharacteristic *, uint8_t *d, size_t n, bool) {
  Toy.write(d, n);
  bytesOut += n;
}

class PeerEvents : public BLEClientCallbacks {
  void onConnect(BLEClient *) override {}
  void onDisconnect(BLEClient *) override {
    peerConnected = false;
    peerRx = nullptr;
  }
};

void peerTry() {
  if (!S.peerOn || S.peer.isEmpty() || peerConnected || millis() < peerRetryAt) return;
  // Not while the app is connected: a try holds the radio and this loop for up to half a minute
  // (the Bluetooth library's connect timeout) when the other bridge is not around.
  if (appConnected) return;
  peerRetryAt = millis() + 5000;
  if (!peerClient) {
    peerClient = BLEDevice::createClient();
    peerClient->setClientCallbacks(new PeerEvents());
  }
  if (!peerClient->connect(BLEAddress(S.peer.c_str()))) return;
  peerClient->setMTU(247);
  BLERemoteService *svc = peerClient->getService(NUS_SERVICE);
  if (!svc) {
    peerClient->disconnect();
    return;
  }
  BLERemoteCharacteristic *tx = svc->getCharacteristic(NUS_TX);
  peerRx = svc->getCharacteristic(NUS_RX);
  if (!tx || !peerRx) {
    peerClient->disconnect();
    return;
  }
  tx->registerForNotify(onPeerData);
  peerConnected = true;
}

void peerSend(const uint8_t *d, size_t n) {
  if (!peerConnected || !peerRx) return;
  for (size_t o = 0; o < n; o += 180) peerRx->writeValue((uint8_t *)d + o, min((size_t)180, n - o), false);
}

// a search for other bridges, for the app to pick one
void scanPeers() {
  BLEScan *sc = BLEDevice::getScan();
  sc->setActiveScan(true);
  BLEScanResults *r = sc->start(4, false);
  JsonDocument doc;
  JsonArray a = doc["found"].to<JsonArray>();
  for (int i = 0; r && i < r->getCount(); i++) {
    BLEAdvertisedDevice d = r->getDevice(i);
    if (!d.isAdvertisingService(BLEUUID(NUS_SERVICE))) continue;
    JsonObject o = a.add<JsonObject>();
    o["name"] = d.getName().c_str();
    o["addr"] = d.getAddress().toString().c_str();
    o["rssi"] = d.getRSSI();
  }
  sc->clearResults();
  sendCfg(doc);
}

// ---- Wi-Fi --------------------------------------------------------------------------------------
WiFiServer server(23);

#ifdef CHIP_PROG
// The chip programmer (chipprog.h): on the USB serial port, and on TCP port 2324.
ChipProg chip;
WiFiServer chipServer(2324);
WiFiClient chipClient;
void chipToUsb(const uint8_t *d, size_t n) { Serial.write(d, n); }
void chipToTcp(const uint8_t *d, size_t n) {
  if (chipClient && chipClient.connected()) chipClient.write(d, n);
}
#endif
WiFiClient client;

#ifdef USB_NET
// ---- update over the USB cable (tama-iCOM) ----------------------------------------------------
// Far faster than Bluetooth and not hurt when Bluetooth drops. The app connects to 192.168.7.1
// port 2326, sends one line {"size":n,"md5":"..."}, waits for {"ota":"ready"}, sends the image
// and gets {"ota":"done"} (the bridge then restarts on it) or {"ota":"error","msg":"..."}. Taken
// only from the cable (192.168.7.x), never from Wi-Fi. The same checks as over Bluetooth: the
// size and the MD5, and the old firmware comes back if the new one does not start properly.
const uint16_t CABLE_OTA_PORT = 2326;
#ifdef HAS_SCREEN
void screenDraw();
#endif
WiFiServer cableOta(CABLE_OTA_PORT);

void cableOtaAnswer(WiFiClient &c, const char *state, const char *msg = nullptr) {
  JsonDocument d;
  d["ota"] = state;
  d["got"] = (uint32_t)otaGot;
  if (msg) d["msg"] = msg;
  serializeJson(d, c);
  c.print('\n');
  c.flush();
}

void cableOtaPoll() {
  if (!cableOta.hasClient()) return;
  WiFiClient c = cableOta.available();
  IPAddress from = c.remoteIP();
  if (from.type() != IPv4 || from[0] != 192 || from[1] != 168 || from[2] != 7) {
    c.stop();  // not from the cable
    return;
  }
  c.setNoDelay(true);
  if (otaOn) {
    cableOtaAnswer(c, "error", "an update is already coming in");
    c.stop();
    return;
  }
  // the first line: size and MD5
  String line;
  uint32_t until = millis() + 5000;
  while (c.connected() && millis() < until && line.length() < 200) {
    if (!c.available()) {
      delay(2);
      continue;
    }
    int ch = c.read();
    if (ch == '\n') break;
    if (ch >= 0) line += (char)ch;
  }
  JsonDocument in;
  uint32_t size = 0;
  if (!deserializeJson(in, line)) size = in["size"] | 0;
  const char *md5 = in["md5"] | "";
  otaGot = 0;
  if (size == 0 || !Update.begin(size)) {
    cableOtaAnswer(c, "error", size == 0 ? "no size" : Update.errorString());
    c.stop();
    return;
  }
  if (strlen(md5) == 32) Update.setMD5(md5);
  otaFailed = false;
  otaSize = size;
  otaByCable = true;
  otaOn = true;
  cableOtaAnswer(c, "ready");
  static uint8_t b[4096];
  uint32_t last = millis(), drawn = 0;
  while (otaGot < otaSize) {
    int k = c.available();
    if (k > 0) {
      k = c.read(b, min((uint32_t)k, min((uint32_t)sizeof(b), otaSize - otaGot)));
      if (k <= 0) break;
      if (Update.write(b, k) != (size_t)k) {
        otaFailed = true;
        break;
      }
      otaGot += k;
      last = millis();
#ifdef HAS_SCREEN
      if (millis() - drawn > 250) {
        drawn = millis();
        screenDraw();
      }
#endif
    } else {
      if (!c.connected() || millis() - last > 10000) break;  // the cable went, or nothing for 10 s
      delay(1);
    }
  }
  bool ok = !otaFailed && otaGot == otaSize && Update.end(true);
  String msg = ok ? "" : (otaFailed ? Update.errorString() : (otaGot != otaSize ? "incomplete" : Update.errorString()));
  if (!ok) Update.abort();
  otaOn = false;
  otaByCable = false;
  cableOtaAnswer(c, ok ? "done" : "error", ok ? nullptr : msg.c_str());
  delay(100);
  c.stop();
  if (ok) restartNow(500);
}
#endif

void startServers() {
  server.begin();
  server.setNoDelay(true);
#ifdef CHIP_PROG
  chipServer.begin();
#endif
#ifdef USB_NET
  cableOta.begin();
#endif
}

void startWifi() {
  WiFi.disconnect(true);
  if (S.wifiMode == 0) {
    WiFi.mode(WIFI_OFF);
#ifdef USB_NET
    // the cable is a network too: it needs the network stack and the ports with Wi-Fi off
    Network.begin();
    startServers();
#endif
    return;
  }
  if (S.wifiMode == 2 && S.ssid.length()) {
    WiFi.mode(WIFI_STA);
    WiFi.setHostname("tama-bridge");
    WiFi.begin(S.ssid.c_str(), S.pass.c_str());
  } else {
    WiFi.mode(WIFI_AP);
    WiFi.softAP("Tama-Bridge", S.apPass.length() >= 8 ? S.apPass.c_str() : "tamagotchi");
  }
  startServers();
  MDNS.begin("tama-bridge");
  MDNS.addService("tama", "tcp", 23);
}

String wifiIp() {
  if (S.wifiMode == 1) return WiFi.softAPIP().toString();
  if (S.wifiMode == 2 && WiFi.status() == WL_CONNECTED) return WiFi.localIP().toString();
  return "";
}

// ---- the screen (Heltec boards, T-LoRa V1.6.1) ----------------------------------------------------------------
#ifdef HAS_SCREEN
SSD1306Wire screen(0x3c, SCREEN_SDA, SCREEN_SCL);
uint32_t screenAt = 0;

void screenStart() {
#ifdef SCREEN_POWER
  pinMode(SCREEN_POWER, OUTPUT);
  digitalWrite(SCREEN_POWER, LOW);
#endif
#ifdef SCREEN_RST
  pinMode(SCREEN_RST, OUTPUT);
  digitalWrite(SCREEN_RST, LOW);
  delay(20);
  digitalWrite(SCREEN_RST, HIGH);
#endif
  screen.init();
  screen.flipScreenVertically();
  screen.setFont(ArialMT_Plain_10);
}

#ifdef BOARD_BUTTON
// The board's button: a click goes to the next page (status, about, switch off); held for two
// seconds on any page the bridge switches off (deep sleep, screen and radios off). Only RST, or
// plugging the power in again, starts it then.
const uint32_t HOLD_MS = 2000;
uint8_t page = 0;
uint32_t buttonSince = 0;  // when the press began (0: not pressed)
bool buttonHeld() { return buttonSince != 0 && millis() - buttonSince > 400; }

void powerOff() {
  screen.clear();
  screen.setFont(ArialMT_Plain_16);
  screen.drawString(0, 20, "Off");
  screen.setFont(ArialMT_Plain_10);
  screen.drawString(0, 44, "RST switches it on");
  screen.display();
  delay(1200);
  screen.displayOff();
#ifdef SCREEN_POWER
  digitalWrite(SCREEN_POWER, HIGH);  // Vext off: the screen's supply
#endif
  digitalWrite(LED, LOW);
  WiFi.mode(WIFI_OFF);
  BLEDevice::deinit(true);
  acceptFirmware();  // waking up again is a restart: not a failed update
  // wait for the button to come up, so the press that switched it off is over
  while (digitalRead(BOARD_BUTTON) == LOW) delay(20);
  esp_deep_sleep_start();  // no wake-up source: only a reset starts it again
}

void buttonPoll() {
  bool down = digitalRead(BOARD_BUTTON) == LOW;
  uint32_t now = millis();
  if (down && buttonSince == 0) {
    buttonSince = now ? now : 1;
    screenAt = 0;
  } else if (down && now - buttonSince >= HOLD_MS) {
    powerOff();
  } else if (!down && buttonSince != 0) {
    if (now - buttonSince > 30 && now - buttonSince < 400) page = (page + 1) % 3;  // a click
    buttonSince = 0;
    screenAt = 0;
  }
  if (buttonHeld()) screenAt = min(screenAt, now + 60);  // the bar moves
}
#endif

String wifiIp();
void screenDraw() {
  if (millis() < screenAt) return;
  screenAt = millis() + 500;
  screen.clear();
  if (otaOn) {
    screen.setFont(ArialMT_Plain_16);
    screen.drawString(0, 0, "Updating");
    screen.drawString(0, 22, String(otaSize ? (uint32_t)((uint64_t)otaGot * 100 / otaSize) : 0) + " %");
    screen.setFont(ArialMT_Plain_10);
    screen.drawString(0, 50, "Keep it powered");
    screen.display();
    return;
  }
#ifdef BOARD_BUTTON
  if (buttonHeld()) {
    // held: a bar fills, then the bridge switches off
    uint32_t ms = millis() - buttonSince;
    screen.setFont(ArialMT_Plain_16);
    screen.drawString(0, 0, "Switch off");
    screen.setFont(ArialMT_Plain_10);
    screen.drawString(0, 22, "Keep holding ...");
    screen.drawRect(0, 40, 128, 12);
    screen.fillRect(2, 42, (int)min((uint32_t)124, ms * 124 / HOLD_MS), 8);
    screen.display();
    return;
  }
  if (page == 1) {
    screen.setFont(ArialMT_Plain_16);
    screen.drawString(0, 0, "About");
    screen.setFont(ArialMT_Plain_10);
    screen.drawString(0, 18, String(CHIP) + "  firmware " + FW_VERSION);
    screen.drawString(0, 29, BLEDevice::getAddress().toString().c_str());
    screen.drawString(0, 40, String("Toy pins: RX ") + PIN_RX + "  TX " + PIN_TX);
    screen.drawString(0, 51, String("Up ") + (millis() / 60000) + " min");
    screen.display();
    return;
  }
  if (page == 2) {
    screen.setFont(ArialMT_Plain_16);
    screen.drawString(0, 0, "Switch off");
    screen.setFont(ArialMT_Plain_10);
    screen.drawString(0, 20, "Hold the button 2 s:");
    screen.drawString(0, 31, "the bridge switches off.");
    screen.drawString(0, 46, "RST switches it on again.");
    screen.display();
    return;
  }
#endif
  screen.setFont(ArialMT_Plain_16);
  screen.drawString(0, 0, S.name);
  screen.setFont(ArialMT_Plain_10);
  screen.drawString(0, 18, String("App: ") + (appConnected ? "Bluetooth" : "-") + ((client && client.connected()) ? " + Wi-Fi" : ""));
  screen.drawString(0, 29, String("Peer: ") + (S.peerOn ? (peerConnected ? "linked" : "looking...") : "off"));
  String ip = wifiIp();
  screen.drawString(0, 40, String("Wi-Fi: ") + (ip.length() ? ip : (S.wifiMode == 0 ? "off" : "joining...")));
  screen.drawString(0, 51, String("Toy ") + S.baud + "  in " + bytesIn + " out " + bytesOut);
  screen.display();
}
#endif

// ---- settings channel ---------------------------------------------------------------------------
void sendState() {
  JsonDocument doc;
  doc["v"] = FW_VERSION;
  doc["chip"] = CHIP;
  // can be updated from the app: only with a second program slot (partition scheme with OTA)
  doc["ota"] = esp_ota_get_next_update_partition(NULL) != NULL;
#ifdef USB_NET
  doc["net"] = true;  // the build that is a USB network card too (tama-iCOM): updates stay on it
#endif
  doc["mac"] = BLEDevice::getAddress().toString().c_str();
  doc["name"] = S.name;
  doc["baud"] = S.baud;
  doc["pins"]["rx"] = PIN_RX;
  doc["pins"]["tx"] = PIN_TX;
  JsonObject w = doc["wifi"].to<JsonObject>();
  w["mode"] = S.wifiMode;
  w["ssid"] = S.ssid;
  w["ip"] = wifiIp();
  w["connected"] = S.wifiMode == 1 || WiFi.status() == WL_CONNECTED;
  w["client"] = (bool)(client && client.connected());
  JsonObject p = doc["peer"].to<JsonObject>();
  p["on"] = S.peerOn;
  p["addr"] = S.peer;
  p["connected"] = (bool)peerConnected;
  sendCfg(doc);
}

void handleCfg(const String &line) {
  JsonDocument in;
  if (deserializeJson(in, line)) return;
  if (in["scan"].is<bool>()) {
    scanPeers();
    return;
  }
  if (in["ota"].is<JsonObject>()) {
    JsonDocument out;
    uint32_t size = in["ota"]["size"] | 0;
    const char *md5 = in["ota"]["md5"] | "";
    if (otaOn) Update.abort();
    otaOn = false;
    otaFailed = false;
    otaGot = 0;
    otaSize = size;
    if (size == 0 || !Update.begin(size)) {
      out["ota"] = "error";
      out["msg"] = size == 0 ? "no size" : Update.errorString();
    } else {
      if (strlen(md5) == 32) Update.setMD5(md5);
      otaOn = true;
      out["ota"] = "ready";
    }
    sendCfg(out);
    return;
  }
  if (in["otaEnd"].is<bool>()) {
    JsonDocument out;
    bool ok = otaOn && !otaFailed && otaGot == otaSize && Update.end(true);
    out["ota"] = ok ? "done" : "error";
    out["got"] = (uint32_t)otaGot;
    if (!ok) {
      out["msg"] = otaFailed ? Update.errorString() : (otaGot != otaSize ? "incomplete" : Update.errorString());
      Update.abort();
    }
    otaOn = false;
    sendCfg(out);
    if (ok) restartNow(800);
    return;
  }
  if (in["otaAbort"].is<bool>()) {
    if (otaOn) Update.abort();
    otaOn = false;
    sendState();
    return;
  }
  if (in["restart"].is<bool>()) restartNow(200);
  if (in["set"].is<JsonObject>()) {
    JsonObject s = in["set"];
    bool wifi = false, restart = false;
    if (s["name"].is<const char *>()) {
      S.name = s["name"].as<String>();
      restart = true;  // the Bluetooth name is set at start
    }
    if (s["baud"].is<uint32_t>()) {
      S.baud = s["baud"];
      Toy.updateBaudRate(S.baud);
    }
    if (s["wifi"].is<uint8_t>()) {
      S.wifiMode = s["wifi"];
      wifi = true;
    }
    if (s["ssid"].is<const char *>()) {
      S.ssid = s["ssid"].as<String>();
      wifi = true;
    }
    if (s["pass"].is<const char *>()) {
      S.pass = s["pass"].as<String>();
      wifi = true;
    }
    if (s["appass"].is<const char *>()) {
      S.apPass = s["appass"].as<String>();
      wifi = true;
    }
    if (s["peer"].is<const char *>()) {
      S.peer = s["peer"].as<String>();
      if (peerClient && peerConnected) peerClient->disconnect();
      peerRetryAt = 0;
    }
    if (s["peeron"].is<bool>()) {
      S.peerOn = s["peeron"];
      if (!S.peerOn && peerClient && peerConnected) peerClient->disconnect();
      peerRetryAt = 0;
    }
    saveSettings();
    if (wifi) startWifi();
    sendState();
    if (restart) restartNow(300);
    return;
  }
  sendState();  // {"get":1} or anything else
}

// ---- start and run ------------------------------------------------------------------------------
void setup() {
  pinMode(LED, OUTPUT);
  Serial.begin(115200);
#if defined(USB_LINK) && !defined(USB_NET)
  Serial.setTxTimeoutMs(0);  // a computer that stopped listening must not hold the bridge up
#endif
  loadSettings();
#if CONFIG_IDF_TARGET_ESP32
  Toy.setRxBufferSize(4096);  // the first ESP32 has little memory left beside Bluetooth and Wi-Fi
#else
  Toy.setRxBufferSize(16384);  // room for the toy line at 2 Mbaud while the screen is drawn
#endif
  Toy.begin(S.baud, SERIAL_8N1, PIN_RX, PIN_TX);
  // an idle UART line is high: without this an open or loose RX wire reads as a stream of noise
  gpio_pullup_en((gpio_num_t)PIN_RX);

  bleIn = xStreamBufferCreate(8192, 1);
  BLEDevice::init(S.name.c_str());
  // 247, not the 517 a phone would grant: with the pacing below that is about 25 KB/s, what a
  // phone takes. At 517 (firmware 2.4 to 2.8) the same pacing sent twice that, packets were
  // dropped and the answers of the toy arrived with holes: the link to the toy kept failing.
  BLEDevice::setMTU(247);
  srv = BLEDevice::createServer();
  srv->setCallbacks(new ServerEvents());
  BLEService *nus = srv->createService(NUS_SERVICE);
  txChar = nus->createCharacteristic(NUS_TX, BLECharacteristic::PROPERTY_NOTIFY);
  txChar->addDescriptor(new BLE2902());
  BLECharacteristic *rx = nus->createCharacteristic(NUS_RX, BLECharacteristic::PROPERTY_WRITE | BLECharacteristic::PROPERTY_WRITE_NR);
  rx->setCallbacks(new RxEvents());
  nus->start();
  BLEService *cfg = srv->createService(CFG_SERVICE);
  cfgChar = cfg->createCharacteristic(CFG_CHAR, BLECharacteristic::PROPERTY_WRITE | BLECharacteristic::PROPERTY_WRITE_NR | BLECharacteristic::PROPERTY_NOTIFY);
  cfgChar->addDescriptor(new BLE2902());
  cfgChar->setCallbacks(new CfgEvents());
  BLECharacteristic *ota = cfg->createCharacteristic(OTA_CHAR, BLECharacteristic::PROPERTY_WRITE);
  ota->setCallbacks(new OtaEvents());
  cfg->start();
  BLEAdvertising *adv = BLEDevice::getAdvertising();
  adv->addServiceUUID(NUS_SERVICE);
  adv->setScanResponse(true);
  BLEDevice::startAdvertising();

  startWifi();
#ifdef USB_NET
  usbNetStart();
#endif
#ifdef BOARD_BUTTON
  pinMode(BOARD_BUTTON, INPUT_PULLUP);
#endif
#ifdef HAS_SCREEN
  screenStart();
#endif
  Serial.printf("Tama Bridge %s" CHIP_NOTE " on %s: \"%s\", toy line %u baud (RX %d, TX %d)\n", FW_VERSION, CHIP, S.name.c_str(), S.baud, PIN_RX, PIN_TX);
  Serial.printf("free memory %u bytes, largest piece %u\n", (unsigned)ESP.getFreeHeap(), (unsigned)ESP.getMaxAllocHeap());
}

void loop() {
#ifdef BOARD_BUTTON
  if (!otaOn) buttonPoll();
#endif
  if (cfgPending) {
    cfgPending = false;
    handleCfg(cfgLine);
  }
  if (!trialDone && (appConnected || millis() > TRIAL_MS)) acceptFirmware();
  if (advertiseAt && millis() >= advertiseAt) {
    advertiseAt = 0;
    BLEDevice::startAdvertising();
  }
  if (otaOn) {
    // an update is coming in: nothing else runs, the screen shows how far it is
#ifdef HAS_SCREEN
    screenDraw();
#endif
    delay(5);
    return;
  }
#ifdef CHIP_PROG
  // the chip programmer's two doors
  {
    uint8_t cb[512];
    int k = Serial.available();
    if (k > 0) {
      k = Serial.readBytes(cb, min(k, (int)sizeof(cb)));
      chip.feed(cb, k, chipToUsb);
    }
    if (chipServer.hasClient()) {
      if (chipClient) chipClient.stop();
      chipClient = chipServer.available();
      chipClient.setNoDelay(true);
    }
    while (chipClient && chipClient.connected() && chipClient.available()) {
      k = chipClient.read(cb, sizeof(cb));
      if (k > 0) chip.feed(cb, k, chipToTcp);
    }
  }
#endif
  bleToToy();
#ifdef USB_NET
  cableOtaPoll();
#endif
  peerTry();
  if (server.hasClient()) {
    if (client) client.stop();
    client = server.available();
    client.setNoDelay(true);
  }
  uint8_t buf[512];
#ifdef USB_LINK
  {
    int k = Serial.available();
    if (k > 0) {
      k = Serial.readBytes(buf, min(k, (int)sizeof(buf)));
      Toy.write(buf, k);
      bytesOut += k;
      usbSeen = millis() | 1;
    }
  }
#endif
  while (client && client.connected() && client.available()) {
    int n = client.read(buf, sizeof(buf));
    if (n > 0) {
      Toy.write(buf, n);
      bytesOut += n;
    }
  }
  int n = Toy.available();
  if (n > 0) {
    n = Toy.read(buf, min(n, (int)sizeof(buf)));
    bytesIn += n;
    if (client && client.connected()) client.write(buf, n);
#ifdef USB_LINK
    if (usbSeen) Serial.write(buf, n);
#endif
    if (appConnected && txChar) notifyChunks(txChar, buf, n);
    peerSend(buf, n);
  }
#ifdef HAS_SCREEN
  screenDraw();
#endif
  digitalWrite(LED, appConnected || peerConnected || (client && client.connected()) ? HIGH : LOW);
  if (!n) delay(1);
}
