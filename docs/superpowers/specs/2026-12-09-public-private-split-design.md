# Public/Private Split: `homelab-iac` (public code) + `home-iac` (private instance) — Design

## Goal

Keep every piece of non-secret, reusable code public, so it can be linked and
shared without gists. Keep instance data, operational state and anything that
runs with credentials private.

The nix side already works this way: **nix-common is the public code, and
nix-personal is the private instance that pins it by rev**. This design gives
the Ansible/OpenTofu side the same shape.

## Decisions (2026-12-09)

- **`home-iac` becomes the private instance repo, with no rename.** It's wired
  in by name in several places that break or degrade on rename:
  - `my.ghRunners.repos` (runner registration)
  - the Digger/OpenTaco project
  - the 1Password Connect workflows
  - nix-personal docs, the NetBox skill and agent memory

  Its history already contains addresses and topology, and making it private
  takes that out of public view along with it.
- **`homelab-iac` is the new public repo**, built from a scrubbed snapshot with
  **fresh history**. It holds the Ansible collection, OpenTofu modules,
  generic docs and lint/test CI.
- **The `home-ops` name is not reused.** That repo was deleted, and the name
  invites confusion with old references and with `pi-talos-home-ops`.
- **Bare hostnames are fine in public** (nas-sdg, torrey, voronica).

## The rule: what is public

| Public | Private |
|---|---|
| Ansible roles, playbooks, filter plugins, tests with scrubbed fixtures | Inventory, `host_vars`/`group_vars` carrying instance values, NetBox `local_context_data` |
| OpenTofu **modules** | OpenTofu **environments** (account IDs, bucket names, state backend) |
| nix modules (nix-common) | host configs (nix-personal) |
| Generic design docs: mechanisms, trade-offs | Instance appendices: host tables, windows, peers, which host has which weakness |
| CI on **GitHub-hosted** runners, no secrets (lint, unit tests) | **Every workflow on a self-hosted runner or holding a credential**, plus operational state: the Maintenance issue, deploy/reboot/patch comments |
| Bare hostnames | Addresses (RFC1918, netbird 100.92/16), MACs, `*.netbird.cloud` FQDNs, internal domains (`*.mgmt.home.*`), `op://` references and 1Password vault/item names, sops recipients and file layout |

Secrets themselves are in neither repo as plaintext. They live in 1Password,
sops-nix (nix-personal) or GitHub Actions secrets, as today.

## Step 0: close the existing self-hosted exposure (before anything else)

**nix-common is public and runs `pull_request` jobs on the self-hosted pool with no fork guard**
(`.github/workflows/ci.yml`, both jobs `runs-on: [self-hosted, nix, x86_64-linux]`).

**Why it matters:**
- Every public repo's fork-PR approval policy is `first_time_contributors`.
  Anyone with one merged contribution, or any first-timer who gets approved,
  has their PR code run on a fleet runner.
- Those runners are **trusted nix clients** (`modules/nas/gh-runners.nix`).
  They can add unsigned store paths that the fleet cache then serves.
- `claude-code-review.yml` already guards with
  `github.event.pull_request.head.repo.full_name == github.repository`,
  and `ci.yml` doesn't.

**Done 2026-12-09:**
1. geoffdavis/nix-common#300 (`27f4d01`) gates `lint`, `flake-check` and
   `module-contract` on the PR head being in the repo. All three are
   self-hosted, so fork PRs now get no CI. A skipped required check counts as
   passing, so to test a fork PR, push its head to a branch in the repo first.
2. The fork-PR approval policy is **`all_external_contributors`** on every
   public source repo with workflows: nix-common, home-iac, geoffdavis-website,
   esphome-config, t2-touchid-nix, opendeck-teams-for-linux and
   omnifocus-claude-extension. No public fork has runners registered.
   This setting is the real guard: `pull_request` runs the PR's own copy of
   the workflow, so a fork PR could otherwise edit the guard away.
3. Rule going forward: a public repo's self-hosted jobs run only on `push`,
   `schedule`, `workflow_dispatch` or same-repo PRs. homelab-iac uses
   GitHub-hosted runners only, and gets the approval policy when it's created.

**Still open:** geoffdavis-website (public) has five self-hosted runners
registered (`modules/nas/gh-runners.nix`), but all its workflows now run on
`ubuntu-latest`. Registered runners on a public repo are reachable by any
approved PR that edits a workflow. Drop the registrations unless the planned
buildctl cutover needs them, and in that case gate those jobs to `push`.

## Step 1: make `home-iac` private

- Visibility change on GitHub. The user does this; it's a repo setting with
  consequences (forks detach, stars reset).
- Branch protection on a private personal repo needs GitHub Pro, which the
  account already has (nix-personal, private, enforces required checks).
- **History check before and after:** run `gitleaks detect` over the full history.
  - A leaked *secret* would need rotating, because the repo was public. Pre-commit
    gitleaks has run on every commit since the repo started, so none is expected.
  - Addresses and topology were exposed while it was public. That can't be
    undone and needs no rotation.
- PR #64 (fleet maintenance design and this spec) goes private with the repo.
  A scrubbed, generic version of the maintenance design is published in
  homelab-iac later (step 4).

## Step 2: scaffold `homelab-iac`

```
homelab-iac/
  ansible_collections/geoffdavis/homelab/   # collection geoffdavis.homelab
    galaxy.yml
    roles/            # moved roles, each with meta/argument_specs.yml
    playbooks/        # generic playbooks (inventory-agnostic)
    plugins/filter/   # netbox_sync.py, netbox_reservations.py
    tests/            # unit tests + scrubbed fixtures
  tofu/modules/       # s3-buckets, …
  docs/               # generic designs, role docs
  .gitleaks.toml      # public-repo guard (step 5)
```

- **CI:** GitHub-hosted only. ansible-lint, `ansible-test sanity`, the unit
  tests, gitleaks with the public rules.
- **Renovate:** `github-actions` and `pre-commit` only.
- **Licence:** MIT, matching nix-common.

## Step 3: extract the roles

28 files under `ansible/roles/` carry instance values today, mostly in
`defaults/` and READMEs. Examples: hub and replica addresses in
`freeipa_rsyslog`/`jetkvm_freeze_catcher` defaults, UniFi and NetBox endpoints
in the `unifi_network_*`/`netbox_import_*` defaults, and VM networking in
`nixos_freeipa_vm`. For each role:

1. **Instance values leave `defaults/`.** Each one becomes either a required
   variable declared in `meta/argument_specs.yml` (no default, with a
   description), or a neutral default using RFC 5737/3849 documentation
   addresses (`192.0.2.0/24`, `example.net`).
2. **The real values move to home-iac:** `group_vars`/`host_vars`, or the NetBox
   config contexts that already feed the inventory.
3. **Tests move with the role.** Their fixtures are rewritten onto documentation
   addresses.
4. **The README splits.** The mechanism goes public; anything instance-specific
   (which host, which vault item) stays in home-iac's docs.
5. **Verify** by running the role from the collection against home-iac's
   inventory with `--check --diff`. The diff has to be empty before home-iac
   deletes its local copy.

Order: the roles with the fewest instance values first (`freeipa_autopatch`,
`jetkvm_macros`), then the UniFi/NetBox ones. `netbox_status_gate.yml` and the
filter plugins move early, because several roles use them.

**New roles from the fleet maintenance design** (`apt_autopatch`, `apt_metrics`,
`netbox_maint_schema`) are written in homelab-iac from the start.

## Step 4: home-iac consumes the collection

- `ansible/collections/requirements.yml` gets a git source pinned to a full SHA:
  ```yaml
  collections:
    - name: https://github.com/geoffdavis/homelab-iac.git#ansible_collections/geoffdavis/homelab
      type: git
      version: <full sha>
  ```
- `task update:homelab` bumps the SHA and rolls the homelab-iac changelog into
  the commit body, the same flow as `task update:common`.
- A CI check in home-iac fails if the pinned SHA isn't on homelab-iac's `main`.
- **Cross-repo change = two steps,** as in nix: merge in homelab-iac, then bump in home-iac.
- **OpenTofu:** `environments/home` stays in home-iac and references
  `git::https://github.com/geoffdavis/homelab-iac.git//tofu/modules/s3-buckets?ref=<sha>`.
  Digger stays configured in home-iac.
- **Docs:** generic designs (the fleet maintenance mechanism, NetBox→UDM sync
  mechanics, JetKVM provisioning steps without addresses) get public versions
  in `homelab-iac/docs/`. Each instance version in home-iac links to its public
  counterpart and keeps the appendix: hosts, windows, peers, addresses.

## Step 5: guard the public repos

`.gitleaks.toml` in every public repo (homelab-iac, nix-common,
geoffdavis-website, esphome-config, home-assistant, NoLongerEvil-HomeAssistant),
run by pre-commit **and** by GitHub-hosted CI. CI matters because pre-commit can
be skipped locally. Rules on top of gitleaks' defaults:

| Rule | Pattern (sketch) | Allowlist |
|---|---|---|
| private-ipv4 | `\b(10\|172\.(1[6-9]\|2\d\|3[01])\|192\.168)(\.\d{1,3}){2,3}\b` | none (examples use RFC 5737) |
| netbird-cgnat | `\b100\.(6[4-9]\|[7-9]\d\|1[01]\d\|12[0-7])(\.\d{1,3}){2}\b` | none |
| netbird-fqdn | `[a-z0-9-]+\.netbird\.cloud` | none |
| internal-domain | `\.mgmt\.home\.\|\.iot\.home\|\.admin\.home` | none |
| onepassword-ref | `op://[^\s"']+` | none |
| mac-address | `\b([0-9a-f]{2}:){5}[0-9a-f]{2}\b` (case-insensitive) | none |
| doc-ranges | `192\.0\.2\.\|198\.51\.100\.\|203\.0\.113\.\|example\.(net\|org\|com)` | always allowed |

**Audit the existing public repos once** with these rules (`gitleaks detect`
over history):
- nix-common is expected clean, since its AGENTS.md keeps work context out.
- **esphome-config** is the likeliest to carry addresses and MACs.
- Findings in history can't be scrubbed from existing clones. Each one is
  either accepted, or that repo gets the same treatment as home-iac: private
  instance + fresh public snapshot.

## Effect on the fleet maintenance design

- **The verify key can be a home-iac runner credential.** home-iac is private,
  so the private-only rule for runner credentials holds.
- The planner, sweep, command workflows and the Maintenance issue stay in
  home-iac, now private. Commands and host state are no longer world-readable.
- What's public: `my.maintenance`/`fleet-maint` (nix-common), the new Ansible
  roles (homelab-iac), and later a generic version of the design document.

## Rollout

| Step | Repo(s) | Who | Notes |
|---|---|---|---|
| 0 | nix-common + repo settings | **done** (nix-common#300, settings 2026-12-09) | fork guard on self-hosted PR jobs; `all_external_contributors` everywhere public |
| 1 | home-iac | the user (visibility) | gitleaks history scan before and after |
| 2 | homelab-iac (new) | creating the repo needs the user's OK; scaffold by Claude | GitHub-hosted CI, gitleaks guard |
| 3–4 | homelab-iac, home-iac | Claude, PR pairs | one role (or small group) per PR pair; `--check --diff` must be empty |
| 5 | all public repos | Claude | guard + one-time history audit |

## Open questions

1. **nix-common's self-hosted CI.** After the step 0 guard, fork PRs get no
   CI at all (lint is self-hosted too). Is that enough, or should nix-common's
   PR CI move to GitHub-hosted runners entirely? That's slower (no fleet cache) but takes the
   public repo off the fleet's runners.
2. **esphome-config** might need the same split as home-iac, depending on what
   the step 5 audit finds.
3. **Collection name:** `geoffdavis.homelab` is the default. Publishing to Ansible
   Galaxy is optional and out of scope; git sources work without it.
