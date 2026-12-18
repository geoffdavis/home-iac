# debian_autopatch

Unattended upgrades for the Debian-family Pis that aren't NixOS:
rpi2-sniffer (Raspbian 13, armhf) and rpi4-mgmt (Raspberry Pi OS 13, arm64).

- `unattended-upgrades` installs everything from the distro (Debian stable,
  stable-updates and security, or Raspbian) and the Raspberry Pi archive,
  plus any `debian_autopatch_extra_origins` for third-party repos.
- `apt-daily-upgrade.timer` runs it at 03:00 (+ up to 20 min).
- When an upgrade writes `/var/run/reboot-required`, the host reboots at
  `debian_autopatch_reboot_time` (04:00 by default; staggered per host).
- `debian_autopatch_hold` packages are held and never upgraded unattended
  (rpi2-sniffer holds `zshark`, the ConBee sniffer firmware tool).

Logs: `/var/log/unattended-upgrades/`. Dry run on a host:
`sudo unattended-upgrade --dry-run -d`.

```sh
task ansible:run-static -- playbooks/debian-autopatch.yml --check --diff
task ansible:run-static -- playbooks/debian-autopatch.yml
```
