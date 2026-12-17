# zigbee_sniffer_capture

The always-on Zigbee capture on `rpi2-sniffer` (vault note "Capture Zigbee
Traffic"):

- **ZShark** (`zshark.service`), dresden elektronik's sniffer tool, drives a
  ConBee II on sniffer firmware, headless (`QT_QPA_PLATFORM=offscreen`), and
  sends ZEP to `127.0.0.1:17754`. It comes from dresden elektronik's apt repo
  (closed source, armhf `.deb`), installed here with its signing key.
- **The ring** (`zigbee-capture.service`): tcpdump on `lo`, 50 × 20 MB in
  `/var/lib/zigbee-capture`. A drop-in moves the last run to `prev/` on
  start, because tcpdump starts again at `pcap00`.

Host vars: `zigbee_sniffer_capture_device` (the ConBee's by-id path) and
`zigbee_sniffer_capture_channel`, which must follow ZHA's channel.

Restarting either service (a unit change) leaves a few seconds' gap; the
previous ring is kept.

Known quirk kept as-is: the ZShark unit orders after `dev-ttyACM0.device`
while ExecStart uses the by-id path.
