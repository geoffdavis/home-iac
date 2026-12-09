# Fleet Maintenance: Reboots, Patching, Hands-off Deploy — Design

> **Where this lives, and paths.** This is the cross-repo design, kept in
> home-iac as the fleet-ops repo. home-iac is the **private** instance repo
> under the public/private split
> (`2026-12-09-public-private-split-design.md`). The reusable roles it adds go
> to the public `homelab-iac` collection, and a generic version of this design
> is published there later. Each repo's implementation plan lives in that repo
> and links back here.
> - Unqualified paths (`modules/…`, `hosts/…`, `scripts/…`,
>   `.github/workflows/deploy.yml`, `flake.nix`) are in **nix-personal**.
> - `ansible/…` paths are in **home-iac**.
> - `packages/…` and `custom_templates/…` are in **homeassistant_config**.
> - `nixos/…` and `kubernetes/…` are in **pi-talos-home-ops**.
> - Paths in **nix-common** are named as such.
>
> Drafted in nix-personal#932 (closed unmerged; moved here).

## Overview

Three separate verbs, one control plane, one dashboard:

| Verb | What it does | Trigger | Touches |
|---|---|---|---|
| **deploy** | `switch` to a PR's Hydra-built closure. **Never reboots.** | `.deploy` on a PR (bare = every host the PR changes) | NixOS appliances |
| **reboot** | Schedules a guarded reboot *on the host* and walks away, **only if the host needs one** (changed kernel/initrd/modules, or 30 days up) | twice-weekly window sweep, or `.reboot … now` on the Maintenance issue for urgent patches | NixOS appliances (k3s nodes via kured). Not printers: Home Assistant's idle power-off already power-cycles them (section 3a) |
| **patch** | Applies package/firmware updates on non-nix targets | sweep (reporting) + `.patch <target>` (acting) | Rocky IPA VMs, Raspbian Pis (rpi4-mgmt, rpi2-sniffer), HAOS, UniFi, JetKVM |

**NetBox is the host list.** Which hosts exist, their status, and their
maintenance policy, ring, window and peers come from NetBox, the same source
home-iac's Ansible inventory already uses. The flake only answers "can
deploy-rs reach this host, and with what closure". Changing a window or
pausing a host is a NetBox edit, not a deploy.

GitHub Actions on the existing self-hosted runners stays the orchestrator.
Grafana stays the read-only view. A pinned **Maintenance issue in
home-iac** becomes the action surface. home-iac is the fleet-ops repo in
spirit: it already holds NetBox, Ansible and the scheduled reconcile, and
has its own runners on nas-sdg. It is re-rendered by the sweep and takes commands as
comments, the same way `.deploy` works on PRs.

The central idea is **schedule-and-detach**. A reboot workflow never waits
on the box it is rebooting. It hands the host a ticket (`fleet-maint
schedule …`), the host arms a transient systemd timer, and the job exits.
At fire time the host checks its own guards (and its peers' health), then
reboots. On boot it verifies itself and reports through metrics. Nothing
in GitHub has to survive the reboot, so nas-sdg, which hosts the runners,
Hydra, VictoriaMetrics and Alertmanager, can reboot itself on the same
path as everything else.

## Goals

1. Kernel updates actually get booted, without a human typing a command per host.
2. `.deploy` with no host deploys everything the PR changed, in safe rings.
3. Reboots are decoupled from deploys (explicit direction, 2026-12-09):
   the box being rebooted may host the workflow's own infrastructure.
4. One place to see fleet maintenance state (Grafana), and one place to
   act on it (the Maintenance issue), usable from a phone.
5. Fewer Pushover notifications. Expected maintenance is silent, the
   nightly digest is low-priority, and only failures page.
6. Non-nix targets report into the same view; acting on them stays deliberate.

## Non-goals

- Auto-rebooting workstations (windansea, slurricane, birdrock, viasat-laptop). They get reporting and nudges only.
- Work-managed machines (nix-oceaneering Ubuntu hosts). Out of scope; nothing work-specific goes into nix-common.
- Replacing branch-deploy, its locks, or the Hydra gate. All three are reused unchanged.
- JetKVM firmware and UDM firmware upgrades stay manual (they're OOB/edge, and a bad one strands you).

## Current state (2026-12-09)

- **Deploy:** `.deploy to <host>` via `github/branch-deploy` in
  `.github/workflows/deploy.yml` runs on `[self-hosted, nix, x86_64-linux, nas-sdg]`.
  It takes the host's Hydra closure for the exact SHA, deploys it with
  deploy-rs as `ci-runner@<host>.netbird.cloud`, and health-checks via
  `up{job="node"}`. The host list is a hard-coded `DEPLOY_HOSTS` env var (`:53`).
  Locks are sticky per-host lock branches enforced by `scripts/enforce-branch-lock.sh`.
- **Reboots:** none automated. `modules/metrics.nix:466-516` already emits
  `nixos_reboot_needed`, and `RebootPending` (48h) pushes to Pushover
  (`hosts/nas-sdg/alerting.nix:620`). ci-runner's sudo covers only
  `activate-rs` and canary cleanup (`modules/ci-runner.nix:110-130`), so it cannot reboot.
- **Pending updates:** `nixos_pending_update{node}` from `hosts/nas-sdg/monitoring-hub.nix:482-543`.
- **Maintenance windows:** `scripts/nas-maintenance.sh` (Alertmanager silences + healthchecks pause), NAS hosts only.
- **Non-nix:** only `freeipa_autopatch` in home-iac (dnf-automatic,
  `needs-restarting -r`, site-staggered self-reboot). JetKVM netbird check in the daily reconcile.
- **k3s cluster** (pi-talos-home-ops): its own deploy issueops, no reboot coordination, no storage.

## Tooling decision

| Option | Verdict | Why |
|---|---|---|
| **GitHub Actions + self-hosted runners** | **Chosen** | Already the control plane: runners on nas-sdg/nas-sct, 1Password Connect, branch-deploy locks, Hydra gate, audit trail in PRs/issues. Off-box: a command sent while nas-sdg is down queues until a runner comes back. |
| **Ansible** (home-iac) | **Chosen, for non-nix only** | Already holds NetBox inventory, the 1Password lookups and the IPA patch role. Invoked *by* Actions, never as a second scheduler. NixOS hosts stay out of Ansible. |
| **kured** | **Chosen, k3s cluster only** | k8s-native drain/cordon, one-node lock and windows. It needs `--reboot-sentinel-command` / `--reboot-command` pointed at `/run/current-system/sw/bin/…`, because NixOS has no `/bin/systemctl`. |
| Semaphore UI | Rejected (revisit if clicky buttons matter) | Light and in nixpkgs, but it adds a second auth/audit system, and it would live on nas-sdg, the box being rebooted. |
| Rundeck | Rejected | JVM, its own ACLs and job store; duplicates Actions; same on-nas-sdg problem. |
| AWX | Rejected | Operator needs k8s with persistent storage; the cluster deliberately has none. |
| AWS SSM (hybrid activations) | Rejected | An agent on every Pi, IAM for home hosts, a cloud dependency to reboot the LAN, and no NixOS patch baselines. Run Command alone doesn't justify it. |
| `system.autoUpgrade` + `allowReboot` | Rejected | Pull-based upgrades bypass the Hydra gate and the PR review flow. Its reboot logic is uncoordinated (both IPA hosts could go at once). |

## Architecture

### 1. Host agent: `my.maintenance` (nix-common, `modules/nixos/maintenance.nix`)

This lives in nix-common so pi-talos-home-ops nodes can use it too. It is
generic and contains no host names. It provides `fleet-maint` (a
`writeShellApplication`, jq-based) and its systemd units.

**Options**

```nix
my.maintenance = {
  enable = true;
  guards = [ ];               # extra local checks (scripts that must exit 0)
};
```

That's deliberately all. Policy, ring, window, peers and wake live in NetBox
(section 2) and reach the host in the planner's ticket. The host only
implements *how* to reboot safely, never *when* or *whether*. The built-in
guards switch themselves on from capabilities, following the repo's
capability-gating rule:
- `my.klipperPrinter` enables the printer guard
- `my.ghRunners` enables the busy-runner guard
- a Hydra worker enables the build-step guard
- `my.upsMonitor` as primary enables the on-line-power guard

**Subcommands**

- `fleet-maint status --json` returns `{host, booted, current, profile,
  reboot_needed, reasons[] (kernel|initrd|modules|uptime), reboot_needed_since, uptime, ticket, guards[],
  policy, ring}`. Reboot-needed compares `/run/booted-system` against
  **`/nix/var/nix/profiles/system`** (what the bootloader will actually
  boot), not `/run/current-system`. This catches `boot`-only activations,
  and it is the generation the 2026-09-14 systemd-boot regression got wrong.
- `fleet-maint needs-reboot [--max-uptime 30d]` exits 0 when needed (the kured sentinel). Uptime counts only when the flag is passed, because the host holds no policy.
- `fleet-maint schedule --at <OnCalendar> --ticket <id> [--if-needed] [--deadline <time>] [--peer <host>:<port>]…`
  - `--peer` values come from NetBox through the planner, and are probed at fire time.
  - Validates its arguments, records the ticket in `/run/fleet-maint/ticket.json`,
    and arms `systemd-run --unit=fleet-reboot --on-calendar=… fleet-maint fire`.
  - The timer is transient, so it disappears on any reboot. Stale tickets can't fire later.
- `fleet-maint cancel [--ticket <id>]` stops the timer and clears the ticket.
- `fleet-maint fire` is internal and runs these steps in order:
  1. If `--if-needed` was set and the reboot is no longer needed, stop.
  2. Run the built-in guards, then the declared `guards`, then probe the `peers`.
  3. If a guard fails, re-arm the timer 10 minutes later, until `--deadline`.
     The deadline is the end of this host's own sub-window (section 4), so a
     deferral never leaves it. Past the deadline, give up and record `deferred(reason)`.
  4. Write `expected_profile` (from `readlink -f /nix/var/nix/profiles/system`) into the ticket on `/var/lib`, so it survives the reboot.
  5. `systemctl reboot`.
- `fleet-maint-postboot.service`: a oneshot that runs after `network-online.target` and `netbird.service`.
  - Checks that booted equals the ticket's `expected_profile`, that `systemctl --failed` is empty and that the netbird peer is connected.
  - Writes the result to the textfile collector.
  - On failure, pushes Pushover at normal priority through the existing `modules/monitoring.nix` path.
  - On success it stays silent, and the digest reports it.

**Built-in guards** (consolidated from `scripts/deploy-preflight.sh` so deploy and reboot share them)

- no `switch-to-configuration` / deploy-rs activation running
- no `block`-mode shutdown inhibitor (`systemd-inhibit --list`). The printer hosts already take one during activation.
- printer idle (Moonraker on `127.0.0.1:7125`: not printing/paused, hotend < 50 °C) when `class = "printer"`
- no busy GitHub runner (`Runner.Worker` process) on hosts that run runners
- no running Hydra build steps on Hydra workers (avoids the aborted-Pi-kernel-step problem when nas-sdg activates)
- UPS on line power (`upsc` status `OL`) on tourmaline, the UPS primary
- no replication in flight (section 9): `syncoid-push.service` not active on
  a sender, and no inbound `zfs receive` on a target. A long reseed defers the
  reboot until `--deadline`, then the host skips to the next window. Never forced.

**Metrics** (textfile, reusing the existing `my.metrics` collector)

`fleet_maint_info{class,ring,policy}`, `fleet_reboot_needed`,
`fleet_reboot_needed_since_seconds`, `fleet_reboot_scheduled_timestamp_seconds`,
`fleet_reboot_deferred{reason}`, `fleet_reboot_last_result{ticket,result}`,
`fleet_system_profile_info{path}`. `nixos_reboot_needed` keeps emitting
until the dashboards and alerts have moved, then it goes.

**Privilege: two keys, neither can do the other's job.**
- **Deploy key**, unchanged: nix-personal's `CI_RUNNER_SSH_KEY` as `ci-runner`.
  It gains one NOPASSWD sudo rule, `fleet-maint status *`, so bare `.deploy`
  can read profiles. It can't schedule reboots.
- **Reboot key**: a new `fleet-maint` account, created by the module, whose
  `authorized_keys` entry uses `command="sudo /run/current-system/sw/bin/fleet-maint remote",restrict`.
  `remote` reads `SSH_ORIGINAL_COMMAND` and allows only `status`, `schedule`,
  `cancel`, `mark` and `unmark`.
  - `mark <host> --from <epoch> --until <epoch> --ticket <id>` writes
    `/var/lib/fleet-maintenance/<host>`, the syncoid-push pause marker
    (section 9). The wrapper honours it only between `from` and `until`.
  - It's bounded: `<host>` must match `^[a-z0-9-]+$` and be one of this
    host's own push targets; `until − from` is at most 6 h; and `from` is
    at most 7 days ahead.
  - That lets `.reboot nas-sdg` queue a marker for a window days away
    without pausing replication in the meantime.
  - `unmark <host> --ticket <id>` removes a marker carrying that ticket id.
    `.reboot cancel` uses it.
  - The worst it can do is delay replication toward one target for at most
    6 hours. It can't run anything. The private key lives in the `nas-overlay` vault and home-iac
  reads it through 1Password Connect, like its other CI keys. It can't deploy
  a closure, and the deploy key can't reboot.
- **Verify key**: a third key whose forced command allows only `status`. It
  can't change anything. It's a **runner credential** (next bullet) for
  home-iac, not in `nas-overlay` and not a GitHub Actions secret, so the
  verifier (section 4) needs neither 1Password Connect nor anything else on nas-sdg.
- **Runner credentials: a fleet rule, not a per-host one** (decided 2026-12-09).
  A secret used only by self-hosted runners lives in sops-nix, declared
  once per repo, and lands on **every runner host that serves that repo**.
  - Runners run on several hosts: nas-sdg (9 repos, including home-iac),
    nas-sct (the module's default 6), nas-cin (default list, offline), and
    windansea (darwin, launchd).
  - **Declared in the module:** `my.ghRunners.credentials.<repo>.<name>`
    (nix-personal `modules/nas/gh-runners.nix`), read from a fleet-shared
    `secrets/gh-runners.yaml` encrypted to every Linux runner host's age key.
    The module adds `LoadCredential=<name>:<sops path>` to that repo's
    runner units on each host whose `my.ghRunners.repos` includes it.
    Adding a runner host, or a repo to a host, brings the credentials along,
    so nothing is provisioned per host by hand.
  - **Scoped to one repo:** all runners on a host share the
    `github-runner-workdir` group, so a group-readable file would reach every
    repo's jobs on that host. That's the concern `hosts/nas-sct/default.nix`
    already raises about host secrets. `LoadCredential=` gives only that
    repo's units a private copy in `$CREDENTIALS_DIRECTORY`, and the root-only
    sops file stays root-only.
    - **To verify in P1:** that the runner passes `CREDENTIALS_DIRECTORY` through to job steps.
    - **Fallback** if it doesn't: an `ExecStartPre` copy into the unit's own `RuntimeDirectory`.
  - **Workflows don't pin to a host to get a credential.** Every host that can
    pick up the job has it. This removes the objection nas-sct's config
    raises for host-level keys (only the hosts that happen to have one can
    run the job).
  - **darwin (windansea):** launchd has no `LoadCredential`. Workflows that need
    a runner credential target Linux labels. A darwin equivalent is out of
    scope until something needs it.
  - **Private repos only.** A runner credential reaches *every* job on that
    repo's runners, whatever triggered it. Unlike a GitHub Actions secret,
    it isn't withheld from fork PRs.
    - That's fine for the private, single-committer fleet repos.
    - It's never acceptable for a **public** repo: nix-common is public and
      has runners on nas-sdg.
    - The module **asserts** that `credentials.<repo>` names only repos listed
      in a `my.ghRunners.privateRepos` set, so a public repo can't be given
      one by accident.
  - **What stays a GitHub Actions secret:** what GitHub-hosted runners or
    bootstrapping need: `BOT_PAT`, `CLAUDE_CODE_OAUTH_TOKEN`, `TFE_TOKEN`,
    `OP_CONNECT_TOKEN`.
  - Moving the existing runner-only secrets onto this rule is a separate
    follow-up, not part of this design: `CI_RUNNER_SSH_KEY`,
    `CACHE_PUSH_SSH_KEY`, and `NIX_APPLE_FIRMWARE_DEPLOY_KEY`.
    - The firmware key's only user is `build-birdrock.yml`, on Linux runners
      (pinned to nas-sdg today); windansea's darwin build doesn't reference that input.
    - As a runner credential it would be on every Linux runner serving
      nix-personal, which also lets `build-birdrock` drop its nas-sdg pin.
    - It stays fork-safe only because nix-personal is private. The
      workflow's own fork-PR skip remains as a second guard.
- **Where the verifier runs is a label, not a credential.** The verify key
  lands on nas-sdg too, because nas-sdg serves home-iac. Verifying nas-sdg
  must not run *on* nas-sdg, and GitHub labels can't say "not nas-sdg", so
  the non-hub runner hosts (nas-sct, and nas-cin when it's back) carry an
  extra `off-hub` label. nas-sdg's verify job uses
  `runs-on: [self-hosted, nix, x86_64-linux, off-hub]`. Other hosts' verify
  jobs can run anywhere.
  - Prerequisite: nas-sct (and later nas-cin) add `"home-iac"` to
    `my.ghRunners.repos`. They reach `nas-sdg.netbird.cloud:22` under the same
    netbird policy the reverse syncoid push uses.
- Neither account gets raw `reboot`/`systemctl`. The guards run as root
  inside `fire`, not on the caller's say-so.

### 2. Host list and maintenance metadata: NetBox

**NetBox is the source of truth for *which* hosts exist and *how* each is
maintained.** The flake is the source of truth for *how* to deploy a NixOS
host. The planner, the sweep and bare `.deploy` join the two on hostname.

**In NetBox**
- A tag `fleet-maint` on every device/VM in scope: NixOS appliances, k3s
  nodes, Raspbian Pis, IPA and HAOS VMs, workstations, JetKVMs.
- Device/VM **status** gates participation, matching the existing
  `ansible/tasks/netbox_status_gate.yml`: `active`/`staged` take part, and
  `offline`/`planned`/`decommissioning` are skipped. nas-cin drops out by
  being `offline` in NetBox, not by a special case in a workflow.
- A `maint` key in **config contexts**, the mechanism home-iac already uses
  for group_vars. Contexts merge by weight: site, then tag, then the
  device's `local_context_data`.

  ```yaml
  maint:
    executor: nix          # nix | ansible-apt | kured | self | ha | none
    policy: window         # window | manual | powerCycle | selfManaged | reportOnly
    ring: 1                # deploy + reboot order, 0 first
    window: {days: [Tue, Sat], start: "03:00", length: 75min}   # host-local
    peers: [{host: ipa-sct, port: 636}]        # must answer before this host reboots
    exclusive_with: [tourmaline]               # never the same slot
    wake: {via: home-assistant, printer: voronica}   # section 3a
  ```

  - **Site contexts** (sdg/sct/cin) carry `window`, so each site gets its
    local-time window for free. Staged hosts already resolve to their
    future site through home-iac's `staging_target_site` compose.
  - **Tag contexts** carry `executor` and the default `policy`:
    `nixos-appliance` → nix/window, `raspbian` → ansible-apt/selfManaged,
    `k3s-node` → kured, `workstation` → reportOnly.
  - **Per-device `local_context_data`** carries `ring`, `peers`,
    `exclusive_with` and `wake`.
- **Who owns which part** (decided 2026-12-09). NetBox owns host facts;
  git owns policy and structure, the same line home-iac already draws.
  - **In git:** the `fleet-maint`/`raspbian`/… tags and the site, tag and global
    config contexts (windows, per-type `executor`/`policy` defaults,
    `max_uptime`). They live in a home-iac playbook (`netbox-maint-schema.yml`,
    idempotent, through the NetBox API) that the daily `ansible-reconcile`
    applies.
    - These contexts are owned by the playbook: a UI edit to one is reverted
      at the next reconcile, and the reconcile's step summary says so.
    - Changing a window is a home-iac PR. Contexts survive a NetBox rebuild
      because git has them.
  - **In the NetBox UI:** per-host values (`ring`, `peers`, `exclusive_with`,
    `wake`) in each device's `local_context_data`, edited as part of that
    host's NetBox record. Nothing in git overwrites them. NetBox backups
    and its change log cover them.
  - **Reported by the sweep:** in-scope hosts missing the `fleet-maint` tag,
    `executor: nix` hosts with no `ring`, and hosts whose per-host values
    are all still defaults. Nothing goes missing silently.

**In the flake:** `.#deployNodes` lists the hosts that have a deploy-rs node.
It records capability only, with no policy. `DEPLOY_HOSTS` goes away.
Deployable now means "a deploy-rs node exists" ∩ "NetBox says
`executor: nix` and status active/staged".

**Drift is visible, not silent.** The sweep (in home-iac) gets the deployable
NixOS host list from **Hydra**: the job names in the `nix-personal:main`
jobset, on `nas-sdg.netbird.cloud:30560`. That needs no cross-repo token to
read private nix-personal. It lists, in the Maintenance issue:
- every NetBox `executor: nix` host with no deploy-rs node
- every deploy-rs node with no NetBox record
- every in-scope host missing the `fleet-maint` tag (from the inventory sweep)

A CI check on nix-personal PRs warns, without failing, when a PR adds a
deploy-rs node that NetBox doesn't know.

**Access:** the existing read-only token at
`op://nas-overlay/netbox-ansible-inventory-token/token`, through 1Password
Connect. That's the same path the daily reconcile uses.

**Failure mode:** if NetBox is unreachable, the reboot planner and bare
`.deploy` **fail closed** and say why. `.deploy to <host>` doesn't consult
NetBox, so it stays the break-glass path, just as today. NetBox is on
nas-sdg, and when nas-sdg is down the runners that would ask it are down too.

**Proposed values** (as NetBox config context; site windows apply unless noted)

| Host | Executor | Ring | Policy | Notes / peers |
|---|---|---|---|---|
| pacificbeach | nix | 0 | window | canary (aarch64 Pi 3) |
| windowpi | nix | 0 | window | canary (armv7, cross-built); stratum-1 down ~5 min is acceptable at 03:00 |
| torrey | nix | 1 | window | Hydra worker guard; Matrix down briefly |
| tourmaline | nix | 1 | window | UPS-on-line guard; backup netbird routing peer, never in the same slot as nas-sdg |
| hodad | nix | 1 | powerCycle | `wake` via HA; travels, so HA reports "No load" and the host is `away`, not a failure |
| voronica | nix | 1 | powerCycle | `wake` via HA |
| nas-sct | nix | 2 | window (manual until the section 9 drill passes) | peers: nas-sdg (`ipa-sdg` LDAPS answering), so both IPA replicas never go down together |
| nas-sdg | nix | 3 | window (manual until the section 9 drill passes) | peers: nas-sct + `ipa-sct`; tourmaline BGP up; runner/Hydra guards. Last in every ring order |
| nas-cin | nix | — | manual | NetBox status `offline`, so it's skipped automatically |
| rpi4-mgmt, rpi2-sniffer | ansible-apt | — | selfManaged | Raspbian; reboot themselves in the window only if `/var/run/reboot-required` or up ≥ 30d (section 7) |
| ipa-sdg/sct/cin | self | — | selfManaged | existing `freeipa_autopatch` |
| talos-pi5-01..03 | kured | — | window | k3s; kured owns the order |
| birdrock, windansea, slurricane, viasat-laptop | none | — | reportOnly | added to NetBox with role `workstation` if missing |

### 3. Bare `.deploy`

Bare `.deploy` sets branch-deploy's environment to `fleet`. `.deploy to <host>`
keeps working and goes through the same reusable workflow with one host.

1. **plan** (nas-sdg runner)
   - For each deployable host (`.#deployNodes` ∩ NetBox `executor: nix`, status active/staged), look up the Hydra closure for
     the PR's SHA (`scripts/hydra-closure.sh`), and ask the host for its
     `profile` via `ssh ci-runner@<host>.netbird.cloud sudo fleet-maint status --json`.
   - Each host lands in one bucket:
     - **changed**: the closure differs from the host's profile
     - **unchanged**
     - **wakeable**: no answer, but the host has `wake` set and its power source reports it off (a printer HA powered down; section 3a)
     - **away**: HA shows the outlet on with no load, i.e. the printer isn't on this outlet (hodad travelling). Skipped, not failed.
     - **offline**: no answer and no way to wake it
     - **busy**: a guard fails, e.g. a printer is printing
     - **no build**: Hydra has nothing for this SHA. This refuses the whole deploy, same as today.
2. **lock**: take every *changed* **and wakeable** host's lock through
   `enforce-branch-lock.sh` before doing anything. A wakeable host's profile
   can't be read until it's on, so it is locked as if it changed. If any is held by another branch, refuse and name the conflicts.
3. **rings**: jobs `ring-0` → `ring-1` → `ring-2` → `ring-3`, each a matrix
   over that ring's changed and wakeable hosts. Each ring `needs` the previous one, with
   `fail-fast: true`. Each matrix leg calls `deploy-host.yml` (the
   existing per-host steps extracted into a `workflow_call` workflow).
   The first failure stops later rings. Already-deployed hosts are left as
   they are, because rollback happens per host via magicRollback.
   A **wakeable** host's leg wraps the deploy in a power-on lease
   (section 3a): wake → `fleet-maint status` → deploy only if its profile
   differs from the closure, otherwise report `unchanged (woken)` → release.
   An `away` result from the wake ends the leg as `away`, not as a failure,
   and releases the lock.
4. **summary**: a single PR comment. Its table lists host, result
   (switched/unchanged/woken+switched/away/offline/busy/failed) and whether a reboot is pending.
   Hosts that are now `reboot_needed` read "queued for next window
   (Tue 03:00)"; the reboot pipeline picks them up from metrics.

**Parameters** use branch-deploy's `|` separator: `.deploy | only=torrey,hodad`,
`.deploy | skip=nas-sdg`, `.deploy | rings=0`. `.noop` gets the same
fan-out (pre-stage only). Deploy has no reboot parameter, by design.

### 3a. Printers: no scheduled reboots; a power-on lease for deploys

`packages/printer_power.yaml` in homeassistant_config already gives the
printers a graceful power lifecycle:
- `script.<key>_power_off` refuses while printing or paused, waits for the
  hotend to read below 50 °C, shuts the Pi down through Moonraker, waits
  for two missed pings, then cuts the relay.
- `printer_idle_power_off` runs it after an hour of quiet: Klipper ready,
  print idle, cool, drawing power, not Busy.
- `switch.<key>_power` turned on closes the relay, and the Pi boots in about a minute.

Every power cycle boots `/nix/var/nix/profiles/system`. So a deployed
kernel goes live the next time the printer is used. The printers get
`rebootPolicy = "powerCycle"`: the planner never schedules them, and the
dashboard shows "boots the new generation on next power-on" instead of
"reboot needed".

The open problem is the other direction: a printer is usually **off**
when a deploy (or a future MCU flash) wants it. The fix is a **power-on lease**, added to `printer_power.yaml`
as one script, so HA stays the only thing that touches printer power:

- `script.printer_maintenance_power_on` (field `printer`, `response_variables`)
  1. If the status is "No load", return `away` and change nothing.
  2. Note `was_on` from the relay state.
  3. Turn on `switch.<key>_power`.
  4. Force-poll `binary_sensor.<key>_ping` until it answers (up to 3 min).
     Then wait for `sensor.<key>_status` to leave "Booting", so sshd is up.
     Klipper doesn't need to be ready to deploy.
  5. If the status still reads "No load" 30 s after the relay closed,
     the printer isn't here. Turn the relay back off and return `away`.
  6. Return `{result: ready|away|timeout, was_on}`.
- The deploy leg calls it over the HA REST API with
  `?return_response`. That's `POST /api/services/script/printer_maintenance_power_on`
  on `home-assistant-sdg.netbird.cloud:8123`, reachable from the nas-sdg runner.
  The leg then runs the normal per-host deploy steps.
- **Release:** if `was_on` was false, the leg calls `script.turn_on` →
  `script.<key>_power_off`. That's the same orderly path, which refuses
  if someone started a print in the meantime. If `was_on` was true, the
  leg does nothing; the idle automation powers it off later as usual.

Why this is safe with what already exists:
- The deploy-rs activation holds the shutdown inhibitor (`modules/klipper-printer.nix`).
  If the idle automation fires mid-deploy, Moonraker's shutdown is refused,
  the Pi keeps answering ping, and the script leaves power on.
- Moonraker restarting on deploy resets the idle hour, so the printer isn't
  shut down right behind the deploy.
- An away printer is never touched, because both the script and the
  power-off key off the outlet's load.

**Credential:** a dedicated non-admin HA user (`fleet-ci`) with a
long-lived token in the `nas-overlay` vault, read through 1Password Connect
like the other CI secrets. HA has no per-entity permissions, so this token
can call any service. It is scoped by convention and audited in the HA
logbook (the context user is `fleet-ci`), not by ACL.

**Stale comment to fix alongside:** the `printer_power.yaml` header still
says voronica gets the inhibitor "with its move to NixOS". It runs
`my.klipperPrinter` now (`hosts/voronica/printer.nix`).

### 4. Reboots: schedule-and-detach

The **planner** (home-iac `reboot-plan.yml`, nas-sdg runner, needs NetBox
and VictoriaMetrics on `:8428`, uses the reboot key) runs from the sweep or a `.reboot` command:

1. Choose candidates: policy `window` and *needed*. **Needed** means
   `fleet_reboot_needed == 1` (kernel/initrd/modules changed), or uptime
   ≥ `maint.max_uptime`: 30d fleet-wide from a global NetBox config context,
   overridable per host (decided 2026-12-09). Uptime is a backstop that keeps
   the boot path exercised, so a bad bootloader or initrd shows up in a window
   rather than after a power cut. An explicit `.reboot` can only *move* a
   needed reboot earlier; it doesn't add an unneeded one (`force` is the
   escape hatch). Skip hosts on hold.
2. **Read every outstanding ticket first.** Planner runs are serialized by
   a GitHub Actions `concurrency: fleet-reboot-plan` group: queued, never
   cancelled. Each run calls `fleet-maint status` on every candidate *and*
   on every host in its exclusion groups, and treats tickets already armed
   as fixed slots. A later `.reboot nas-sdg now` therefore sees that
   nas-sct is already armed for 03:20 and plans around it. Urgent commands
   go through the same group, so two near-simultaneous commands are
   planned one after the other, never independently.
3. Assign slots inside each host's window by ring. **Urgent mode**
   (`.reboot … now`) uses the same slot logic, but the "window" starts at
   now + 2 min and the deadline is now + 2 h. Rings are 15 minutes apart;
   inside a ring, hosts sharing a peer edge or flagged mutually exclusive get
   separate slots (tourmaline vs nas-sdg as routing peers, nas-sct vs
   nas-sdg as IPA hosts). nas-sdg always gets the last slot.
   - **Exclusion peers get disjoint sub-windows.** Hosts in an exclusion
     pair (nas-sct/nas-sdg, tourmaline/nas-sdg) each get their own
     `[slot, deadline]` interval. The intervals don't overlap and are at
     least 5 minutes apart, for example nas-sct 03:30–03:50 and nas-sdg 03:55–04:15.
     - The ticket's `--deadline` is the end of the host's sub-window, and
       every deferral stays inside it, so two peers' possible fire times
       can't come within 5 minutes of each other however both of them defer.
     - Time separation alone isn't enough, so the fire-time peer probe
       requires the peer to answer *and* report uptime ≥ 10 min. A peer
       that went down shortly before is unreachable or freshly booted, so
       this host defers rather than joining it.
   - Separation plus the uptime probe replaces "both hosts passed their
     probes, then both went down" without a distributed lock. The cost is
     less room to defer: about two retries per sub-window. A host that
     can't fit skips to the next window, and `RebootOverdue` catches a
     host that keeps skipping.
4. Create one Alertmanager silence per host (`instance=<host>`, slot → **deadline + 30 min**, where deadline is the host's sub-window end).
   Suppression runs until the latest time the ticket may still fire, plus
   recovery, not until the original slot plus recovery: guards can defer the
   reboot anywhere up to `--deadline`. That over-silences a host that goes on
   time, by up to the rest of its window. It's acceptable because the
   healthchecks.io dead-man below is never silenced, so a host that really
   doesn't come back still alarms off-host.
   This happens from the planner, which runs next to Alertmanager on nas-sdg,
   so hosts need no Alertmanager access. Silences persist across nas-sdg's own reboot.
   **The healthchecks.io dead-man is never paused for a planned reboot.**
   A healthchecks.io pause only lifts at the next ping, so a host that never
   comes back would stay silent. Its grace (period 5 min, grace 13 min,
   `modules/monitoring.nix`) already rides out a normal reboot. Any host
   whose normal reboot takes longer gets a longer grace on its check,
   permanently, rather than a pause.
5. For each NAS host in the plan, `ssh fleet-maint@<sender> mark <host> --from <slot> --until <deadline + 45 min> --ticket <id>`
   on every sender that pushes into it (section 9).
6. `ssh … sudo fleet-maint schedule --at <slot> --ticket <run-id> --if-needed --deadline <window end>`
   (`--if-needed --max-uptime <maint.max_uptime>` always, unless the command said `force`;
   plus `--peer …` from step 3, and `--deadline` = the host's sub-window end) on each host.
7. Exit. Nothing keeps running.

After that, each host enforces ordering for itself at fire time. nas-sdg
won't go until nas-sct and `ipa-sct` answer. nas-sct won't go while
`ipa-sdg` is down. A failed guard defers the host instead of breaking the
order.

**Verification** runs on its own. home-iac `reboot-verify.yml` runs on a cron at
each window's end, on any runner. It reads `fleet_reboot_last_result`,
`fleet_reboot_deferred` and `up` from VictoriaMetrics, updates the
Maintenance issue, and sends the digest.

**If nas-sdg doesn't come back, the alarm comes from off the host.** Both the
postboot push and VictoriaMetrics live on nas-sdg, so neither can report
nas-sdg's own failed boot. Two independent paths:
1. **The healthchecks.io dead-man** (above): an external service that alarms
   within about 20 minutes of the last ping, with no dependency on nas-sdg's
   runners, metrics or postboot code.
2. **`reboot-verify` for nas-sdg runs on a non-hub runner** (label `off-hub`:
   nas-sct, or nas-cin when it's back). It checks over ssh (`fleet-maint status`
   through the status-only verify key, a home-iac runner credential;
   section 1), not through VictoriaMetrics.
   Nothing in that path touches nas-sdg: no Connect, no metrics, no runner. It reports to the Maintenance issue, which is
   on GitHub, not on nas-sdg.

The host-side postboot push stays for the failures it *can* see: wrong
generation, failed units, netbird not connecting.

**Holds:** `.hold <host> <duration>` writes a hold into `.github/fleet-holds.json`
on a `fleet-state` branch (the same pattern as the lock branches). The
planner skips held hosts, and an existing ticket for that host is cancelled.

### 5. Dashboard requirements

The dashboard answers four questions, in this order:

1. **Does anything need me?** Show exceptions first: failed, overdue,
   deferred (with the guard that blocked it), offline past its normal
   pattern, held. Anything green collapses to a count.
2. **What happens tonight?** Show the planned slots per host, so a reboot
   can be vetoed or held *before* it fires. A dashboard that only reports
   after the fact can't stop a 03:00 reboot during a print.
3. **How far behind is each thing?** One row per target, covering every kind:
   - **Identity:** class (nix appliance / NAS / k3s node / printer / Mac / Rocky / HAOS / UniFi / JetKVM), policy (window / manual / reportOnly), ring.
   - **Drift:** for nix, commits/days behind `main`; macOS, the pending `softwareupdate` items; dnf, security/all counts; HA, `update.*` entities; firmware, version vs latest.
   - **Reboot:** needed yes/no, why (kernel/initrd/modules), since when.
   - **Next action and its slot; last action and its result.**
   - **Who holds it:** a PR's sticky deploy lock, a `.hold`, a kured lock.
   - **Last seen / power.** Laptops and powered-off printers are offline normally; that's not an alarm. Printers show their HA status (Off, No load, Ready, …) and whether a new generation is waiting for the next power-on.
4. **What happened?** Per-host history of deploys, reboots and patches, with
   durations and results; the kernel/version timeline; fleet trends:
   median time from merge to booted, and how many hosts are N days behind.

Each row needs actions: reboot (next window / now), cancel, hold/unhold,
patch, and a link to the PR that last deployed it. "Now" still runs the
guards and says which one would defer it.

Constraints:
- Phone-usable.
- Actions must keep working while nas-sdg is down, because nas-sdg is one of the things it reboots.
- Every action is attributable, and replayable from the issue history.

This is why the design splits the dashboard in two:

| Half | Lives on | Covers |
|---|---|---|
| **Read** | Grafana on nas-sdg | questions 1, 3 and 4; the timelines and trends |
| **Act** | the Maintenance issue on GitHub | question 2 (tonight's plan, vetoed in place) and every action; works from the GitHub app and survives nas-sdg being down |

Grafana rows deep-link to the issue. If two panes turn out to be one too
many, a single page that reads VictoriaMetrics and posts the same issue
comments is the upgrade path. That page would be a front end over the
same commands, not a new control plane.

### 6. Sweep and the Maintenance issue

- **`fleet-sweep.yml`** runs nightly, before the earliest window.
  1. On window days (Tue, Sat), calls the reboot planner. Other nights it only reports.
  2. Collects the non-nix status (section 7).
  3. Re-renders the Maintenance issue body.
  4. If nothing needs doing, it does nothing and notifies no one.
- **The Maintenance issue** is pinned in **home-iac**, labelled `maintenance` (decided 2026-12-09).
  `fleet-sweep.yml` and `fleet-command.yml` live there too. Bare `.deploy`
  stays in nix-personal, because it is PR-bound. Its summary comment links
  to the Maintenance issue for the reboot follow-up. Its body is generated:
  - fleet table: host, class, ring, policy, behind main by N, reboot needed since, next slot, last result, hold
  - non-nix table: target, pending updates (security/all), reboot needed, last patched
  - last run summary and a command cheat sheet
- **Commands**, handled by `fleet-command.yml` on `issue_comment` for
  issues labelled `maintenance`. Only `author_association == OWNER` may
  run them, and each reply is a reaction plus a short comment.
  - **Urgent override, for high-priority patches:** `.reboot now` reboots every host that needs it, starting in 2 minutes. It follows the same ring order, guards, peer probes and silences as a window, so nas-sdg still goes last. `.reboot <host>[,<host>] now` narrows it to the named hosts.
  - `.reboot <host>` / `.reboot`: queue for the next window. This is mostly redundant, since the sweep would pick the host up anyway, but it is useful to clear a hold or confirm.
  - Every form is `--if-needed`. Add `| force` to reboot a host whose kernel hasn't changed, e.g. a wedged service. It is rare, and it is shown as such in the digest.
  - The typical urgent-CVE flow: merge the bump PR, `.deploy` it, then `.reboot now` on the Maintenance issue. Deploy and reboot stay separate commands.
  - `.reboot cancel <host>`, `.hold <host> 3d`, `.unhold <host>`.
    Cancelling a NAS reboot also runs `unmark` on its senders and expires
    the ticket's Alertmanager silence.
  - `.patch <target> [component]`: see section 7
  - `.sweep`: re-render now
- **Grafana** gets a "Fleet Maintenance" dashboard, provisioned alongside the
  others in `hosts/nas-sdg/grafana.nix`. It shows the same tables from
  metrics, plus timelines of reboots and deferrals. Each row links to the
  Maintenance issue. The pacificbeach rack panel's "Reboot needed" tile
  switches to `fleet_reboot_needed` and adds "next slot".

### 7. Non-nix targets

Every target reports the same metric shape (`fleet_updates_pending{kind}`,
`fleet_reboot_needed`, `fleet_maint_info{class="…"}`), so the issue and
Grafana treat them uniformly.

| Target | Report | Act |
|---|---|---|
| ipa-sdg/sct/cin (Rocky 10) | `freeipa_metrics` role adds a textfile from `needs-restarting -r` and `dnf -q check-update --security` | **Keep `freeipa_autopatch` self-managing.** It works and is staggered by site. The planner only has to keep the nas-sdg/nas-sct slots clear of the IPA reboot windows (04:30 sdg / 05:30 sct), so this design proposes NAS windows that end by 04:15. |
| rpi4-mgmt, rpi2-sniffer (Raspbian) | an `apt_metrics` role (the `freeipa_metrics` pattern) installs node_exporter plus a textfile with `/var/run/reboot-required` and `apt list --upgradable` security/all counts; scraped from nas-sdg over the LAN | an `apt_autopatch` role (the `freeipa_autopatch` pattern): unattended-upgrades for security origins daily, and a reboot timer templated from the NetBox `maint.window` that reboots only when `/var/run/reboot-required` exists or uptime ≥ `maint.max_uptime`. `.reboot <pi> now` → home-iac `fleet-reboot.yml` with `ansible.builtin.reboot`, again only if required. `.patch <pi>` runs a full `apt upgrade`. Both repos move into home-iac. |
| HAOS VMs on nas-sdg and nas-sct | sweep reads HA `update.*` entities via the HA API (token in `nas-overlay`) | `.patch ha-sdg core` → home-iac `fleet-patch.yml` → `update.install` with `backup: true`. Never automatic. |
| UniFi (UDM, switches, APs) | sweep lists upgradable devices via the UniFi API | APs/switches: UniFi's own scheduled auto-update. UDM: manual. |
| JetKVMs | existing reconcile check output | manual (existing `jetkvm-netbird-update.yml`) |
| k3s Pi nodes | `my.maintenance` metrics (shared module) | **kured** in pi-talos-home-ops via Flux. Settings: `--reboot-sentinel-command=/run/current-system/sw/bin/fleet-maint needs-reboot`, `--reboot-command=/run/current-system/sw/bin/systemctl reboot`, `--start-time/--end-time` matching the sdg window, `--concurrency=1`, sentinel `… needs-reboot --max-uptime 30d`. kured's lock plus drain keeps etcd quorum. kured has no "reboot now" trigger outside its window, so the urgent override for the cluster is a `.reboot now` in pi-talos-home-ops' own issueops. That runs a one-off job that cordons, drains and reboots one node at a time with the existing quorum/Ready checks. |
| Workstations | darwin: a launchd job feeds node_exporter's textfile collector (behind main, `softwareupdate --list` count, uptime), scraped over netbird; birdrock: `my.maintenance` in reportOnly mode | Nudge only. The digest lists them, and a local notification says "behind main by N days, run `task switch`" past a threshold. |

**Getting the Pis into the Ansible inventory:** give them a NetBox tag
(`raspbian`, which becomes the group) and add their **device role to the
existing `role:` OR list** in `ansible/netbox_inventory.yml`. Don't add a
`tag:` filter. The plugin flattens every query filter into one query
string, and NetBox ANDs *different* keys together, so `role=…&tag=…` would
silently match nothing. That's the "no hosts matched" failure the AGENTS.md
token note warns about. Reach them over the LAN from the nas-sdg runner
(`ansible_host` in `local_context_data`, as nas-sdg does) unless they're
netbird peers.

`.patch` commands run home-iac's `fleet-patch.yml` playbooks directly. The
issue, Ansible and NetBox are all in the same repo, so no cross-repo
dispatch is needed. New Ansible targets follow the existing rules: a NetBox tag, the
inventory filter, the CI key in `authorized_keys`, and a `class-nas-hub` →
`class-*` TCP/22 netbird policy.

### 8. Notifications

- Expected maintenance never pages. The planner silences each host for its slot.
- **One digest per window**, at Pushover priority −1 (quiet), for example
  "03:00 window: 6 rebooted, 1 deferred (torrey: Hydra step running), 0 failed; 2 HA updates pending".
  No digest on nights with no activity.
- **Failures page** at normal priority:
  - postboot verification failed on a host
  - a host isn't back by slot + 30 min
  - the planner itself failed
- `RebootPending` (needed for 48h, fires routinely today) is **replaced** by
  `RebootOverdue`: needed for more than 7 days on a `window` host. It only
  fires when the automation itself is stuck.
- Separate follow-up, not in this design: a 30-day audit of the noisiest alertnames through Alertmanager and the bridge.

### 9. NAS replication across reboots (verification, 2026-12-09)

The NAS boxes are fully automated (decided 2026-12-09), on the condition that
replication recovers when a box bounces mid-sync. Findings from reading the code:

**What already recovers**
- **Interrupted receive resumes.** The `syncoid-push` wrapper
  (`modules/nas/syncoid-push.nix`) calls syncoid 2.3.0 without
  `--no-resume`, so every receive is `zfs receive -s`. On the next run,
  syncoid reads the target's `receive_resume_token` and resumes with
  `zfs send -t`, then does a normal incremental to catch up (syncoid
  lines 400–420 and 541–564 in the pinned source). Raw (`-w`) streams resume too.
- **A pruned source snapshot self-heals.** If sanoid pruned the snapshot the
  token refers to while the box was down, syncoid matches "used in the initial
  send no longer exists", runs `zfs receive -A` to drop the partial state, and
  falls back to a normal incremental sync.
- **The interrupted run reruns.** It's a oneshot on an hourly timer with
  `Persistent = true` (missed runs fire at boot) and `restartIfChanged = false`.
  `ConditionPathIsMountPoint` skips cleanly if the pools aren't imported yet.
- `--recursive` replicates each child dataset separately, so a bounce
  costs at most the dataset in flight. Old sync snapshots are pruned
  after the next successful run.

**What doesn't (must fix before NAS hosts go `window`)**
1. **A failed push pages at `urgent` and bypasses Alertmanager.**
   - The wrapper sends Pushover priority 2 directly (re-delivered every 5 min
     for an hour), so the planner's silences can't mute it.
   - Two cases trigger it:
     - a target that reboots mid-receive
     - the :05 run landing while a target is down
   - **Fix:** the existing `/var/lib/fleet-maintenance/<host>` marker gains
     an active interval (`from=<epoch> until=<epoch> ticket=<id>`). The
     wrapper honours it only inside that interval and ignores it before and
     after. A marker without `from`/`until`, as `nas-maintenance.sh` writes,
     stays open-ended, as today.
     The planner writes one, at schedule time, through the reboot key's
     bounded `mark` operation (section 1), on every sender that pushes
     *into* the host being rebooted, covering slot → **deadline + 45 min**.
     That's the latest time a deferred ticket may still fire, plus recovery.
     It covers the outage wherever deferral moves it, and it still clears
     itself. It's
     self-clearing, so nothing has to run after the reboot.
   - `nas-maintenance.sh` keeps writing open-ended markers for shipping/long outages.
2. **The boot-time catch-up can race the overlay.**
   - The `Persistent` catch-up fires right after boot. `After=netbird.service`
     only orders the unit after netbird *starts*, not after its peers connect.
   - A run that can't reach `<target>.netbird.cloud` yet fails and pages
     (fix 1). `RandomizedDelaySec = 120` makes this less likely, but nothing
     guarantees it.
   - **Fix:** before each spec, the wrapper waits up to 5 minutes for the
     target's ssh to answer. A target still unreachable inside a live
     maintenance marker is a skip, not a failure.
3. **No historical evidence either way.** nas-sdg's journal keeps about 12 h of
   `syncoid-push` (it rotates by size on a busy host) and only the current boot
   (since 2026-10-29). Nothing from the 2026-09-14 fleet reboot survives to show
   how a real bounce behaved. That's one reason for the drill below.

**restic** (Macs → `restic-rest-server` on nas-sdg; backrest on nas-sdg)
- A client cut off mid-backup fails and retries on its next hourly run.
- Backups take non-exclusive locks, so a stale lock left by the cut-off
  client doesn't block the next backup. It only delays `prune`/`check`,
  which need an exclusive lock, until restic treats the lock as stale
  (not refreshed for 30 min).
- Expected to recover. The drill covers it.
- Open item: confirm backrest's prune/check schedules stay clear of the
  Tue/Sat 03:00–04:15 window.

**Verification gate: a nixosTest drill (`tests/replication-interrupt.nix`)**
Two VMs with ZFS on virtio disks, an encrypted source, about 1 GiB of data
and the real `my.syncoidPush` module, throttled so the send takes minutes.
`my.monitoring.pushScript` is stubbed to record its calls.
1. Crash the **target** mid-receive, boot it, rerun. Assert the resume path ran and the target's newest snapshot matches the source's.
2. Crash the **sender** mid-send, boot it. Assert the `Persistent` catch-up completes on its own.
3. Interrupt, prune the token's snapshot on the source, rerun. Assert the reset-and-incremental path converges.
4. With a live expiring marker for the target, crash the target. Assert **no** push call; with an expired marker, assert the urgent push fires.
5. Boot the sender with the target's ssh delayed 90 s. Assert the wait-for-target loop succeeds with no push.

**The NAS hosts stay `manual` in NetBox until this drill passes in CI and fixes 1–2 have landed.**
They flip to `window` in the same P1 PR that adds the drill.

### 10. Where updates come from: Renovate for workflows, nix tasks for everything in a closure

**Problem (2026-12-09).** Renovate's model fights the nix one. In the 30 days
to 2026-12-09, nix-personal merged **26 Renovate PRs**:
- Several were the same image repeatedly: sonarr, prowlarr, radarr and valkey three times each, reolinkproxy twice.
- Each one was a full cycle: a Hydra build of nas-sdg, a `.deploy to nas-sdg`
  before merge (the "deploy from the open PR, then merge" rule), and a
  fight for nas-sdg's sticky deploy lock with whatever else was open.
- Renovate can't compute nix hashes, so `dockerTools.pullImage` pins (NetBox) need
  `renovate-fixup.yml` to push hash commits back with `BOT_PAT`. Every
  rebase re-triggers the fixup and the Hydra build, and `gitIgnoredAuthors`
  exists only to keep that loop from stalling Renovate.

Bare `.deploy` and the P5 autopilot want **one bot PR a week** that can be
deployed and merged; Renovate produces many small PRs that rebase.

**Decision: split by what the pin lands in.**

| Pins | Owner | Why |
|---|---|---|
| GitHub Actions (`uses: …@sha`) in every repo | **Renovate**, `enabledManagers: ["github-actions"]` (nix-common's config today) | Not part of any host closure; Renovate's SHA pinning and changelogs are exactly right |
| Flux / Helm / Kubernetes manifests (pi-talos-home-ops) | **Renovate**, unchanged | Not nix-built; no hashes to compute |
| Terraform / uv / pre-commit (home-iac) | **Renovate**, unchanged | Not nix |
| flake inputs | `update-flake-lock` (unchanged) | already the nix-native path |
| Container images in nix modules (~23 pins: oci-containers, `pullImage`), NetBox plugin wheels | **new `task update:images`**, folded into the Monday bump PR | lands in a host closure, needs nix hashes, and should deploy together with the flake bump |
| VM seed images (HAOS qcow2, `modules/home-assistant-vm.nix`) | `task update:images`, **monthly** | only seeds a VM's first boot. HAOS updates itself via its Supervisor (`.patch ha-*`, section 7) and the Rocky IPA VMs via dnf-automatic. The seed just has to be current enough for a disaster-recovery rebuild |

Every nix repo sets `enabledManagers` explicitly, so the split doesn't
depend on Renovate's defaults: nix-oceaneering and nix-viasat run bare
`config:recommended` today.

**`task update:images`**
- **One weekly PR.** The Monday `update-flake-lock` run calls the task on the
  same branch, so a week's bumps are one PR, one Hydra build and one bare
  `.deploy`. Kernels that changed are booted in Tuesday's window.
- **One commit per image**, so a bad bump is a one-line revert on the PR
  branch. Deploying from the PR catches it before merge.
- **Resolution:**
  - Runtime-pulled oci-container images pin `repo:tag@sha256:…`. They need a
    digest, not a nix hash, and nothing has to download the image.
  - `pullImage` pins also get their nix `hash` from `nix-prefetch-docker`,
    run with the flake's own nixpkgs in the same job. That retires
    `renovate-fixup.yml`, its `BOT_PAT` push loop and the `gitIgnoredAuthors` setting.
- **Tooling: nvchecker + skopeo, not nvfetcher** (researched 2026-12-09, below).
  `scripts/update-images.py` (replacing `scripts/renovate-fixup.py`), about 150 lines:
  1. `images.toml` is an nvchecker config. Its extra keys (`hold`, `separate`,
     `pin`, `release_notes`, `file`) are the policy, and nvchecker ignores keys
     it doesn't know. nvchecker chooses each image's new tag.
  2. `skopeo inspect` resolves the digest without downloading the image.
  3. `nix-prefetch-docker` runs only for the one `pullImage` pin (NetBox).
  4. The script rewrites the pin in place using the same patterns
     `renovate.json`'s custom managers match. No module refactor is needed,
     and there's one commit per image.
  5. NetBox plugin wheels keep `scripts/update-netbox-plugins.sh --sync`.

**nvfetcher vs skopeo: what was tested (2026-12-09)**
- **Tag selection works.** nvchecker 2.20 is the engine nvfetcher itself
  uses for checking. With one `include_regex` per image, it chose the
  currently pinned tag for **19 of the 20** tag-tracked images across ghcr.io
  and Docker Hub: 4-part home-operations versions (`5.0.0.3119`),
  `-stable`, `-trixie`, `v`-prefixed. The run took 27 s, most of it Frigate's tag list.
- **The 20th is a Renovate bug nvchecker catches.** netbootxyz is pinned at
  `0.7.6-nbxyz4` (built 2025-06-19), but `0.7.6-nbxyz28` exists (built 2026-11-20).
  Renovate's docker versioning treats a suffix as a compatibility marker
  that must match exactly, so it never offered the 24 rebuilds in between.
- **Digest-only pins** (reolinkproxy, mineos): nvchecker's `image:tag` mode
  returns the image's creation time, which works as a change signal. The
  digest has to come from elsewhere.
  - The existing pins are the **linux/amd64 platform manifest** digest.
    reolinkproxy's `b705fe18…` is the amd64 entry in the `latest` index
    `c232e2b8…`.
  - `skopeo inspect … .Digest` returns the **index** digest, even with
    `--override-arch`. The script either pins the index on purpose (portable,
    and podman resolves it per platform) or reads the amd64 entry from
    `skopeo inspect --raw`. Pick one and convert all pins once.
- **Why not nvfetcher itself:**
  - Its only container fetcher, `fetch.docker`, runs `nix-prefetch-docker`,
    which **downloads the whole image** to compute a nix hash. 21 of the 22
    pins are runtime pulls by podman that need only a digest, and nvfetcher
    has no digest-only fetcher.
  - Its fetch cache is the shake database in `_sources/.shake`. nix-common
    commits only `generated.{json,nix}`, so on ephemeral runners every run
    re-prefetches every source: all ~20 images, several GB a week, partly
    from Docker Hub under anonymous pull limits shared with the fleet's own podman pulls.
  - `fetch.pypi` fetches sdists only, and the NetBox plugin pins are
    content-addressed wheel URLs that can't be templated.
  - Using nvfetcher would also mean rewriting every module to read
    `generated.nix`, where the script edits the pins in place.
- **Release notes need an explicit field.** The `org.opencontainers.image.source`
  label is usable for only some images. It's right for sonarr, filebrowser
  and rest-server; points at a packaging or base repo for jellyfin
  (`jellyfin-packaging`), netbox (`netbox-docker`) and connect-api (a
  chainguard base image); and is missing for frigate and postgres. So
  `images.toml` carries `release_notes = "<url>"` where the label is wrong
  or missing, and the label is only the fallback.

**What Renovate did that the task has to rebuild**
1. **Release notes in the PR body.** nix-personal's CLAUDE.md "Reviewing
   Renovate PRs" rule relies on them to catch migrations (filebrowser
   1.4 → 2.0). The task writes a table: image, old → new, and a link to the
   release notes, found through the image's `org.opencontainers.image.source`
   label (GitHub releases). The CLAUDE.md rule is renamed to cover bump PRs
   and keeps its checklist.
2. **Major-version holds** (today's `dependencyDashboardApproval`). A per-image
   policy (`track = "minor" | "digest" | "regex:…"`, `hold = true`) keeps
   majors out of the batch. They are listed in the PR body as "available,
   held" and applied on request: `task update:images -- --major radarr`,
   which opens its own PR.
3. **Per-package rules.**
   - **Frigate** (config `version:` must change in the same commit) and
     **NetBox + plugins** (grouped; one-way migrations, a backup first) never
     ride the weekly batch. The task opens a separate PR for each, with the
     warnings Renovate's `prBodyNotes` carry today.
   - Their entries are marked `separate = true` in the policy file.

**Cheaper alternative, not chosen:** keep Renovate for images, but put them
in one `groupName: apps` PR with a `schedule: ["before 6am on monday"]`.
That keeps Renovate's mature versioning and release notes, and cuts about
26 PRs a month to about 4. It still isn't the same PR as the flake bump, so
a week means two deploys, and it keeps the fixup loop. It's the fallback if
rebuilding release notes and major-version holds turns out to cost more
than expected.

## Safety rules

1. A deploy never reboots. A reboot never deploys. They share a guard library, not a pipeline.
2. Workflows never wait on a host they reboot. Hosts verify themselves after boot.
3. Only one IPA replica host, and only one netbird routing peer, is down at a time. This is enforced in three ways:
   - a serialized planner that plans around tickets already armed
   - disjoint per-host sub-windows that bound every deferral, at least 5 minutes apart
   - fire-time peer probes that require the peer to be up for at least 10 min
4. nas-sdg is always last, and only after nas-sct (and ipa-sct) answer.
5. A guard failure defers; it never forces. Past the deadline, the reboot is skipped and reported.
6. Postboot checks that the *expected* generation booted. This is the regression check for the 2026-09-14 incident.
7. The JetKVM freeze catcher stays disarmed. If it's ever re-armed, `fleet-maint fire` must disarm/inhibit it first (it can't tell a planned reboot from a freeze).
8. Workstations are never rebooted by automation.

## Rollout

Each phase is one PR per repo it touches. Phases land in order.

| Phase | Repos | Delivers | Behaviour change |
|---|---|---|---|
| **P0 foundations** | home-iac, nix-common, nix-personal | NetBox `fleet-maint` tag + `maint` config contexts (`netbox-maint-schema.yml`, wired into `ansible-reconcile`); per-host `local_context_data` filled in via the UI; `my.maintenance` (status, metrics, guards); `.#deployNodes` + NetBox join replacing `DEPLOY_HOSTS`; drift report; Grafana dashboard | none |
| **P1 reboot pipeline** | nix-common, nix-personal, home-iac | `schedule`/`fire`/`cancel`/`remote`/postboot and the `fleet-maint` forced-command account; `my.ghRunners.credentials` (fleet-shared sops file → `LoadCredential=` on the owning repo's runner units on every host) with the status-only verify key as its first entry; `home-iac` runners on nas-sct (and later nas-cin) plus the `off-hub` label; ci-runner `status` sudo rule; home-iac planner and verify workflows; the Maintenance issue with `.reboot`/`.hold`; manual only. **Plus** the syncoid-push fixes (expiring markers, wait-for-target) and the `replication-interrupt` drill, the gate for NAS `window` policy (section 9) | reboots possible on command |
| **P2 bare `.deploy`** | nix-personal, homeassistant_config | plan/lock/rings fan-out, `deploy-host.yml` extraction, summary comment; `script.printer_maintenance_power_on` + `fleet-ci` HA user for the printer power-on lease | `.deploy` works without a host, and wakes powered-off printers |
| **P3 sweep** | home-iac, nix-personal | nightly sweep (planning on Tue/Sat) and digest in home-iac; `RebootOverdue` replacing `RebootPending` in nix-personal's alerting | kernels get booted unattended, twice weekly |
| **P4 non-nix + cluster** | home-iac, pi-talos-home-ops, nix-common (darwin reporter) | Raspbian Pis into home-iac (`apt_metrics`, `apt_autopatch`, inventory role), IPA/HA/UniFi/JetKVM reporting, `.patch`, kured, workstation nudges | one view of the whole fleet |
| **U update sources** (independent of P0–P4) | nix-personal, nix-oceaneering, nix-viasat | Renovate narrowed to `github-actions` (plus pi-talos/home-iac unchanged); `task update:images` + policy file folded into the Monday bump; `renovate-fixup.yml` retired; CLAUDE.md review rule ported (section 10) | about 26 image PRs/month become one weekly bump PR |
| **P5 autopilot (optional)** | nix-personal | on bot-authored weekly bump PRs (flake inputs + images, section 10): Hydra green → auto `.deploy \| rings=0` → health soak → full `.deploy` → merge. This follows "deploy from the open PR, then merge". | routine bumps need no comments |

Test plan per phase:
- `nixosTests` for `fleet-maint`: guards defer, transient timer, postboot catching a wrong generation, `--if-needed` no-op.
- A dry-run mode for the planner (`.reboot | dry-run`).
- Canary-ring-only for the first two weeks of P3.

## Open questions

1. ~~Windows.~~ Settled 2026-12-09: **twice weekly**, with `.reboot … now` as the manual override for high-priority patches. The draft days and times are Tue + Sat 03:00–04:15 host-local (sct is Arizona, no DST; cin is Eastern), ending before the IPA autoreboots. Change the days if you prefer others.
2. ~~nas-sdg / nas-sct policy.~~ Settled 2026-12-09: **fully automated** (`window`), subject to the replication-resume verification in section 9.
3. ~~`maxUptime`.~~ Settled 2026-12-09: **30d**, as `maint.max_uptime` in a global NetBox context. A reboot happens only when needed, and 30 days up counts as needed.
4. ~~Maintenance issue home.~~ Settled 2026-12-09: **home-iac**, the fleet-ops repo in spirit.
5. ~~rpi4-mgmt.~~ Settled 2026-12-09: Raspbian. It moves into home-iac with rpi2-sniffer as Ansible `apt_autopatch` targets (section 7).
6. ~~Printers.~~ Settled 2026-12-09: no scheduled reboots, because HA's idle power-off power-cycles them. Deploys wake them through an HA power-on lease (section 3a).
7. ~~Unattended printer wakes.~~ Settled 2026-12-09: fine. The printers don't auto-home on power-on, so an unattended power-on lease (autopilot, in the window) is harmless.
8. ~~NetBox schema management.~~ Settled 2026-12-09: schema and shared defaults in git (home-iac playbook, applied by the daily reconcile), per-host values in the NetBox UI, gaps reported by the sweep (section 2).
9. ~~nvfetcher or skopeo script.~~ Researched 2026-12-09: **nvchecker for tag selection, skopeo for digests**, `nix-prefetch-docker` only for `pullImage`. nvfetcher's selection works, but its fetch step downloads every image and its cache doesn't survive ephemeral runners (section 10). Still to choose: pin index digests or amd64 manifest digests.
