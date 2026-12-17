# zigbee_sniffer_wifi

For a Pi that's on Wi-Fi only (`rpi2-sniffer`, an RTL8188CUS USB dongle):

- **`wifi-watchdog.timer`** runs `/usr/local/sbin/wifi-watchdog` every
  2 min (from 5 min after boot). It pings the default gateway on `wlan0` and
  escalates on consecutive failures: 2nd reconnects (rescan, then `nmcli con
  up` on each saved Wi-Fi profile), 4th reloads `rtl8192cu`, 8th reboots.
  `journalctl -t wifi-watchdog`.
- **Power save off** on every saved Wi-Fi profile
  (`802-11-wireless.powersave disable`). Takes effect on the next
  activation of the profile.
- **Persistent journal** (`Storage=persistent`, 200 MB), so
  `journalctl -b -1` shows the boot before a power loss.

Not managed: the Wi-Fi profiles themselves (SSID and PSK), which Raspberry
Pi Imager wrote as netplan-generated NetworkManager profiles. Nothing pins
the Pi to an access point, on purpose: it may move.
