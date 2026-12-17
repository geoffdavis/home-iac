# zigbee_sniffer_display

Status display for the Zigbee sniffer (`rpi2-sniffer`) on an Adafruit Mini
PiTFT 1.14" (240x135, ST7789). A Python service redraws every 5 s:

| Line | Shows | Colour |
|---|---|---|
| header | hostname, time | |
| capture | newest ring file, size, time since last write; or which of `zshark` / `zigbee-capture` is down | green; amber after 2 min with no writes; red if a service is down |
| Wi-Fi | SSID, signal, IP on `wlan0` | green; amber under 40%; red if disconnected |
| watchdog | the `wifi-watchdog` journal's last line and its age | grey |
| health | load, SoC temperature, disk use, uptime | red at 75 °C or 90% disk |

Button A (top, GPIO23) toggles the backlight; button B (GPIO24) redraws now.

## What the role sets up

- `config.txt`: `dtparam=spi=on` and `dtoverlay=spi0-0cs`. Without the
  overlay the kernel SPI driver owns CE0 (GPIO8) and the service fails with
  "Device or resource busy", because Blinka drives CE0 as a GPIO.
- apt: Pillow, spidev, rpi-lgpio, libgpiod, DejaVu fonts, venv.
- `/opt/pitft-status/venv` (with system site packages) holding Blinka,
  `adafruit-circuitpython-rgb-display` and `gpiod`, pinned. `gpiod` is in
  the venv because Blinka rejects trixie's python3-libgpiod 2.2.1.
- `/opt/pitft-status/pitft-status` (from `files/`), run by
  `pitft-status.service` as the `pitft` system user with the `spi`, `gpio`,
  `tcpdump` (capture files) and `systemd-journal` (watchdog log) groups.

A `config.txt` change only applies after a reboot, which stops capture for
about a minute; the role reports it and reboots only with
`-e zigbee_sniffer_display_reboot_if_needed=true`.

## Physical

The display plugs onto the GPIO header at the pin 1 end. On 2026-12-17 it
first wasn't seated on the header correctly, and the Pi rebooted; if the
screen stays dark or the Pi resets after fitting it, check the seating
before the software.
