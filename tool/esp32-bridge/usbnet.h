// The bridge as a USB network adapter (builds made with -DUSB_NET, ESP32-S3 only): plugged into a
// phone or computer by its own USB port it shows up as a wired network card (CDC-NCM, which an
// iPhone with USB-C, Android, macOS, Windows 11 and Linux take without a driver). The bridge is
// 192.168.7.1 on that wire and hands the other side an address; the app then reaches the toy's
// line at 192.168.7.1 port 23, as it does over Wi-Fi. No way out is announced (no router, no
// name server), so the phone keeps its own internet.
//
// Not tried on a real board or phone yet.
#pragma once
#include <Arduino.h>
#include <esp_mac.h>
#include <esp_netif.h>
#include <lwip/esp_netif_net_stack.h>

#include "esp32-hal-tinyusb.h"
#include "tusb.h"

static esp_netif_t *usbNetif = nullptr;
static volatile uint32_t usbNetIn = 0, usbNetOut = 0;
uint8_t tud_network_mac_address[6] = {0x02, 0x54, 0x41, 0x4D, 0x41, 0x01};  // the phone's side of the wire
static char usbMacText[13];

// ---- what the USB side calls ----
extern "C" void tud_network_init_cb(void) {}

extern "C" bool tud_network_recv_cb(const uint8_t *src, uint16_t size) {
  if (usbNetif && size) {
    void *copy = malloc(size);
    if (copy) {
      memcpy(copy, src, size);
      usbNetIn++;
      if (esp_netif_receive(usbNetif, copy, size, NULL) != ESP_OK) free(copy);
    }
  }
  tud_network_recv_renew();
  return true;
}

extern "C" uint16_t tud_network_xmit_cb(uint8_t *dst, void *ref, uint16_t arg) {
  memcpy(dst, ref, arg);
  return arg;
}

// ---- what the network side calls ----
static esp_err_t usbNetSend(void *h, void *buffer, size_t len) {
  if (!tud_ready()) return ESP_FAIL;
  for (int t = 0; t < 100; t++) {
    if (tud_network_can_xmit(len)) {
      tud_network_xmit(buffer, len);
      usbNetOut++;
      return ESP_OK;
    }
    vTaskDelay(1);
  }
  return ESP_FAIL;
}
static void usbNetFree(void *h, void *buffer) { free(buffer); }

// ---- the interface in the device's description ----
static uint16_t usbNetDescriptor(uint8_t *dst, uint8_t *itf) {
  uint8_t name = tinyusb_add_string_descriptor("Tama Bridge network");
  uint8_t mac = tinyusb_add_string_descriptor(usbMacText);
  uint8_t notif = tinyusb_get_free_in_endpoint();
  uint8_t data = tinyusb_get_free_duplex_endpoint();
  uint8_t d[TUD_CDC_NCM_DESC_LEN] = {TUD_CDC_NCM_DESCRIPTOR(*itf, name, mac, (uint8_t)(0x80 | notif), 64, data, (uint8_t)(0x80 | data), 64, CFG_TUD_NET_MTU)};
  *itf += 2;
  memcpy(dst, d, TUD_CDC_NCM_DESC_LEN);
  return TUD_CDC_NCM_DESC_LEN;
}

// Before the USB starts (it starts ahead of setup()): the interface is announced from here.
struct UsbNetAnnounce {
  UsbNetAnnounce() {
    snprintf(usbMacText, sizeof(usbMacText), "%02X%02X%02X%02X%02X%02X", tud_network_mac_address[0], tud_network_mac_address[1], tud_network_mac_address[2],
             tud_network_mac_address[3], tud_network_mac_address[4], tud_network_mac_address[5]);
    tinyusb_enable_interface(USB_INTERFACE_CUSTOM, TUD_CDC_NCM_DESC_LEN, usbNetDescriptor);
  }
};
static UsbNetAnnounce usbNetAnnounce;

// From setup(), once the network stack runs (after Wi-Fi was started).
static void usbNetStart() {
  static esp_netif_ip_info_t ip;
  ip.ip.addr = ESP_IP4TOADDR(192, 168, 7, 1);
  ip.gw.addr = ESP_IP4TOADDR(192, 168, 7, 1);
  ip.netmask.addr = ESP_IP4TOADDR(255, 255, 255, 0);
  esp_netif_inherent_config_t base = {};
  base.flags = (esp_netif_flags_t)(ESP_NETIF_DHCP_SERVER | ESP_NETIF_FLAG_AUTOUP);
  base.ip_info = &ip;
  base.if_key = "usbnet";
  base.if_desc = "usb network";
  base.route_prio = 5;
  esp_netif_driver_ifconfig_t driver = {};
  driver.handle = (esp_netif_iodriver_handle)1;
  driver.transmit = usbNetSend;
  driver.driver_free_rx_buffer = usbNetFree;
  struct esp_netif_netstack_config stack = {};
  stack.lwip.init_fn = ethernetif_init;
  stack.lwip.input_fn = ethernetif_input;
  esp_netif_config_t cfg = {};
  cfg.base = &base;
  cfg.driver = &driver;
  cfg.stack = &stack;
  usbNetif = esp_netif_new(&cfg);
  if (!usbNetif) return;
  uint8_t mine[6] = {0x02, 0x54, 0x41, 0x4D, 0x41, 0x02};  // the bridge's side
  esp_netif_set_mac(usbNetif, mine);
  // no way out is offered: the phone keeps its own internet
  uint8_t off = 0;
  esp_netif_dhcps_option(usbNetif, ESP_NETIF_OP_SET, ESP_NETIF_ROUTER_SOLICITATION_ADDRESS, &off, sizeof(off));
  esp_netif_dhcps_option(usbNetif, ESP_NETIF_OP_SET, ESP_NETIF_DOMAIN_NAME_SERVER, &off, sizeof(off));
  esp_netif_action_start(usbNetif, NULL, 0, NULL);
}
