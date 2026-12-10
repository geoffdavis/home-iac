# console_server

An Opengear-style serial console server on a Debian host (written for
rpi4-mgmt, a Pi 4 with an FT4232H cabled to the cluster Pi 5 debug headers).

```
browser ──https:443──▶ nginx ──auth_request──▶ Authelia (nas-sdg, auth.admin.home.geoffdavis.com)
   │                     │   └─ Authelia unreachable ─▶ 302 to :8443
   └──https:8443─▶ nginx (basic auth, local break-glass account)
                         │
                         └─ /<console>/ ──unix socket──▶ ttyd@<console> ──▶ console <console>
ssh (FreeIPA user, HBAC) ───────────────────────────────────────────────▶ console <console>
                                                                              │
                                              conserver (loopback, logs every byte) ──▶ /dev/serial/by-id/…
```

## Why each piece

- **conserver** owns the serial ports permanently, so output is captured to
  `/var/log/conserver/<console>.log` whether or not anyone is attached (a
  kernel panic at 3 a.m. is on disk), and several people can watch one port
  while one writes.
- **ttyd** gives each console a browser terminal. Debian 13 does not
  package it; the role installs upstream's static binary, pinned by
  version and SHA-256.
- **nginx** fronts ttyd on UNIX sockets, does the SSO check and the
  break-glass login, and serves the port list.
- **FreeIPA**: the host is enrolled, IPA users in `console-users` may ssh
  in (HBAC rule) and the web certificate comes from the IPA CA through
  certmonger, which renews it and reloads nginx.

## SSO and fallback

Authelia's session cookie is scoped to `home.geoffdavis.com`, so a host
named under it (`rpi4-mgmt.mgmt.home.geoffdavis.com`) gets the same login as
the admin tier. nginx asks Authelia's `/api/authz/auth-request` about every
request; rpi4-mgmt reaches Authelia's overlay address over the UDM's
`100.64.0.0/10` route through nas-sdg, so it does not need to be a netbird
peer. Who may pass is Authelia's access rule for this domain (group
`console-users`), kept in nix-personal next to the other rules.

If Authelia cannot be reached, the auth subrequest fails with 500 and the
browser is sent to the break-glass port, `:8443`, which always takes a local
login. The break-glass password lives in 1Password
(`nas-overlay/rpi4-mgmt-console-breakglass`).

## Variables

See `defaults/main.yml`. The only required one is `console_server_consoles`
(host_vars): `name`, `channel` (the hardware label), `device` (a
`/dev/serial/by-id` path), optional `baud`.

## Using it

- Web: `https://<host>/`, then a console.
- ssh: `ssh -t <host> console <name>` as an IPA user in `console-users`.
- In conserver: `Ctrl-E c ?` help, `Ctrl-E c .` detach, `Ctrl-E c l 0` send
  BREAK (on a Pi 5, BREAK followed by a key is Magic SysRq).
- Logs: `/var/log/conserver/<name>.log` (rotated by the package's logrotate
  rule); who used the web UI: `/var/log/nginx/console-server.log`.

## Gotchas (each one bit during the first deploy)

- **Debian's conserver** runs as user `conservr` (group `dialout`), not a
  `conservr` group, so `conserver.cf` is `root:root 0644`. It refuses to
  start without a `master` on every console (`default * { master
  localhost; }`), and its daemon flags come from
  `/etc/conserver/server.local`, which replaces (not extends) the
  packaged `OPTS`: keep `-p 3109` there.
- **`proxy_ssl_verify_depth`** defaults to 1, which fails Authelia's
  Let's Encrypt chain; the auth subrequest then errors and every visitor is
  sent to break-glass. The role sets 3.
- **`Host $http_host`**, not `$host`, on the ttyd locations. ttyd's
  `--check-origin` compares the browser's `Origin` with `Host`; `$host`
  drops the port, so on `:8443` every websocket was refused and the page
  showed a terminal that disconnected at once.
- **`HTTP/<fqdn>` needs `force: true`**: IPA can't resolve the
  `mgmt.home.geoffdavis.com` zone, so `service-add` otherwise fails with
  "no DNS A/AAAA record".
- **The web certificate depends on the IPA CA.** certmonger stuck in
  `CA_UNREACHABLE` meant Dogtag on ipa-sdg was down (see
  `freeipa_autopatch`'s README for why that happened and what restarts it
  now).
- The host's local `geoff` account (from the image) takes precedence over
  the IPA `geoff` for ssh; web logins go through Authelia and use IPA.
