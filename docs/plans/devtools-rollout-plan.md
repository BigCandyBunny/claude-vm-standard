# Rollout — yazi, lazygit and LazyVim on every Ubuntu VM

Install three interactive tools, version-pinned, on the nine Ubuntu VMs, the way
`provision-shell.yml` installs starship: Ansible owns them, a probe skips the download when the pin
is already there, and an assert after install refuses to report a half-install as success.

Written 2026-09-16, approved the same day with two changes (nvim 0.12.5, no ffmpeg). The rollout ran
that afternoon — see "Outcome" at the end.

## Premise correction — .22 has none of these

The request said the tools are already on .15 and .22. They are on .15 (bb, the MacMini). They are
**not** on .22, checked as `leif` with a login-shell `PATH`, a `find / -xdev` for the binary names,
`snap list`, apt history and every `/home/*/.config/{nvim,yazi,lazygit}`: nothing. vm-222 is in
the rollout like the rest.

## What .15 actually has (the reference)

| Tool | Version | How | Config |
| --- | --- | --- | --- |
| yazi | 26.9.1 | brew | none (`~/.config/yazi` does not exist) |
| lazygit | 0.65.1 | brew | `~/.config/lazygit/config.yml`, 0 bytes |
| nvim | 0.11.5 | brew | `~/.config/nvim` = LazyVim starter, byte-identical to upstream `LazyVim/starter` except `lazy-lock.json` and `lazyvim.json` (`diff -rq`, rc=0); no extras enabled; `example.lua` is the stock disabled spec |
| yazi extras | fd, rg, fzf, zoxide, jq, 7zz, ffmpeg, ffmpegthumbnailer, poppler, imagemagick | brew | — |
| tree-sitter-cli | absent | — | LazyVim lists it as required for nvim-treesitter; .15 runs without it |

So the standard is "stock tools, stock LazyVim starter, plugin versions pinned by .15's
`lazy-lock.json`". There is no dotfile to replicate beyond that lock.

## Scope — `linux_vms`, confirmed against `ansible-inventory --graph`

| Host | IP | Group | Ubuntu | Free disk | gcc | In this rollout |
| --- | --- | --- | --- | --- | --- | --- |
| vm-420 | 192.0.2.20 | dvlp | 24.04.4 | 12G | no | yes — **canary** |
| vm-421 | 192.0.2.21 | dvlp | 24.04.4 | 12G | no | yes |
| vm-423 | 192.0.2.23 | dvlp | 24.04.4 | 23G | yes | yes |
| vm-428 | 192.0.2.28 | dvlp | 24.04.5 | 7.0G | no | yes |
| vm-222 | 192.0.2.22 | prod | 24.04.5 | 22G | yes | yes |
| vm-224 | 192.0.2.24 | prod | 24.04.3 | **1.1G** (94% used) | yes | **held back** — see below |
| vm-225 | 192.0.2.25 | prod | 24.04.4 | 39G | yes | yes (already has rg, ffmpeg) |
| vm-229 | 192.0.2.29 | prod | 24.04.4 | 32G | yes | yes — Ubuntu, so in scope although untagged for Claude |
| vm-230 | 192.0.2.30 | prod | 24.04.4 | 14G | yes | yes |
| vm-326 | 192.0.2.26 | prod | **not Ubuntu** | — | — | **no** — `qm config 326` names it `omarchy` (Arch); ssh to .26 times out |

The MacMini (.15) is out of scope: it is the reference, and the play targets `linux_vms`.
No host has yazi, lazygit or nvim today. Every host has git 2.43.0 (LazyVim needs >= 2.19), curl,
make, jq, snapd, and passwordless sudo for `leif`.

**vm-224**: 16G of 17G used; docker 4.2G, snapd 4.0G, `/home` 3.5G. Without ffmpeg the apt set
is six packages, but LazyVim's plugin tree is 177M on .15 (115M plugins, 53M mason) and nvim's
tarball unpacks to about 40M. Freeing that disk is
a decision about docker images and snap revisions, so it is yours; the play runs there in phase 7
once `df /` shows >= 3G free.

## What gets installed, and from where

One mechanism for the three tools: a pinned GitHub release asset, version-probed before download
so a converged host makes zero network requests, asserted after install. Every asset name below
was confirmed to exist with `gh api repos/<r>/releases/tags/<tag>` on 2026-09-16.

| What | Pin | Asset | Lands at |
| --- | --- | --- | --- |
| yazi + ya | 26.9.1 (= .15) | `yazi-x86_64-unknown-linux-gnu.deb` | `/usr/bin/yazi`, via `apt` (dpkg tracks it) |
| lazygit | 0.65.1 (= .15) | `lazygit_0.65.1_linux_x86_64.tar.gz` | `/usr/local/bin/lazygit` |
| neovim | 0.12.5 (current release; .15 is on 0.11.5) | `nvim-linux-x86_64.tar.gz` | `/opt/nvim-linux-x86_64/`, symlink `/usr/local/bin/nvim` |
| tree-sitter-cli | 0.27.0 | `tree-sitter-linux-x64.gz` | `/usr/local/bin/tree-sitter` |

Neovim is pinned to 0.12.5, the current release, on your decision (2026-09-16); .15 stays on brew's
0.11.5 until brew moves it. The plugin lock is still .15's, so the canary is also the proof that
that lock is happy on 0.12. Ubuntu 24.04's apt neovim is 0.9.5; LazyVim requires >= 0.11.2, which
is why apt is not an option.

yazi is the `.deb` from the release, not the project's apt repository. Same version either way;
the `.deb` gives an exact pin and keeps unattended-upgrades from moving it, which is the point of
pinning. The docs' apt-repo route is the alternative if you would rather yazi track upstream.

**apt, from the Ubuntu 24.04 archive** (the yazi "additional features" plus LazyVim's build deps;
six new packages on .22 per `apt-get -s`):

| Package | Version | For |
| --- | --- | --- |
| file | 5.45 | yazi's one hard prerequisite |
| 7zip | 23.01 | archive preview / extract |
| poppler-utils | 24.02 | PDF preview |
| fd-find | 9.0.0 | file search; ships as `fdfind`, so the play adds `/usr/local/bin/fd -> fdfind` (yazi and LazyVim both call `fd`) |
| ripgrep | 14.1.0 | content search, LazyVim live grep |
| fzf | 0.44.1 | LazyVim (needs >= 0.25.1) |
| zoxide | 0.9.3 | yazi history navigation |
| xclip | 0.13 | Linux clipboard |
| gcc | 13.2 | nvim-treesitter parser builds; absent on .20/.21/.28 |

**Deliberately left out**, each with the reason at the line:

- **ffmpeg** (video thumbnails) — your decision, 2026-09-16: it pulls 97 packages for a
  feature no headless VM will use.
- **ImageMagick** — yazi needs >= 7.1.1 (`magick`); 24.04 ships 6.9.12. Not available without a
  third-party build.
- **resvg** (SVG preview) — not in the archive; `cargo install` only, and cargo exists on .22 alone.
- **Nerd Font** — rendered by the terminal on your Mac, not by the VM. Nothing to install headless.
- **wl-clipboard** — no Wayland session on a headless VM; xclip covers the doc's requirement.
- **`~/.zshrc` changes** (`alias lg=lazygit`, `EDITOR=nvim`, `source <(fzf --zsh)` as on .15) —
  `provision-shell.yml` owns `.zshrc` whole via `files/zshrc.standard`. Changing the shell standard
  is a separate decision; listed as a follow-up.

**fzf 0.44 vs yazi's ">= 0.53"** — UNVERIFIED what degrades. LazyVim is satisfied. If yazi's fzf
jump misbehaves on the canary, the fix is a fourth pinned GitHub asset (fzf 0.6x) replacing the apt
package, same pattern as the others.

## LazyVim

`ansible/files/nvim-standard/` = .15's `~/.config/nvim` captured whole (starter + `lazy-lock.json`
+ `lazyvim.json`, `.git` absent as the docs prescribe). The play copies it to `~/.config/nvim`
with `backup: true`, then bootstraps headless:

```
nvim --headless "+Lazy! restore" +qa
```

`restore` installs every plugin at the locked commit, so nine VMs and .15 run identical plugin
trees. It needs network and git on the host, takes about a minute, and its exit code is the
assert. Mason's language servers (pyright etc.) install on first interactive launch, as on .15 —
that is LazyVim's own behaviour and the play does not pre-empt it.

No host has an existing `~/.config/nvim`, `~/.local/share/nvim` or `~/.local/state/nvim`
(survey, 2026-09-16), so the docs' backup step has nothing to back up; `backup: true` covers the
day that changes.

## Code, before any host is touched (phase 0)

In `claude-vm-standard`, on a branch, one PR:

- `ansible/provision-devtools.yml` — modelled on `provision-shell.yml`: `hosts: linux_vms`,
  `ignore_unreachable`, ping-then-`host_reached`, an arch assert (`x86_64`, every asset is), an
  Ubuntu assert (so omarchy fails loudly if it ever answers), version probe → conditional download
  → install → re-probe → assert, per tool; apt block; the `fd` symlink; the LazyVim copy and
  headless restore; the Report play naming what changed and what was never reached.
- `ansible/files/nvim-standard/` — captured from .15 as above.
- `ansible/verify.yml` — a `devtools`-tagged play asserting the four pins and `Lazy` health,
  `changed=0` on a healthy fleet.
- `ansible/tests/devtools-negative-tests.sh` — pin agreement between the play and `verify.yml`
  (the `shell-negative-tests.sh` pattern), the arch assert, the "restore failed must fail" case.
  Wired into `Makefile` `check` and `ci.yml` via the one gate.
- `README.md` and `CLAUDE.md` §2 layout — the new play, files and suite.
- `make check` green before the PR.

## Phases

| # | What | Hosts | Command (from `claude-vm-standard/ansible`) | Verification | Rollback |
| --- | --- | --- | --- | --- | --- |
| 0 | Land the code | — | PR, `make check`, merge | CI Gate green | `git revert` |
| 1 | Preflight | all | `scripts/preflight.sh` | 19/19 PASS (today 18/19: "golden checkout current" FAILs; fix below) | — |
| 2 | Canary, dry | vm-420 (.20) | `ansible-playbook provision-devtools.yml --limit vm-420 --check --diff` | diff shows the nvim-standard copy, the apt set, no download (check mode skips them by design) | nothing written |
| 3 | Canary, real | vm-420 (.20) | `ansible-playbook provision-devtools.yml --limit vm-420` | summary names vm-420 under every tool; then **you** `ssh 192.0.2.20`, run `nvim` (LazyVim dashboard, `:LazyHealth`), `yazi` (preview a PDF and a zip), `lazygit` in a repo | `sudo apt remove yazi`; `sudo rm /usr/local/bin/{lazygit,nvim,tree-sitter,fd}`; `sudo rm -rf /opt/nvim-linux-x86_64`; `rm -rf ~/.config/nvim ~/.local/share/nvim ~/.local/state/nvim ~/.cache/nvim`; apt deps stay (harmless) or `apt remove` the list above |
| 4 | Fleet | 7 hosts: .21 .22 .23 .25 .28 .29 .30 | `ansible-playbook provision-devtools.yml --limit '!vm-420,!vm-224,!vm-326'` | summary: every host listed, `ERRORED: none`, `NEVER REACHED: none` | as phase 3, per host |
| 5 | Verify | 8 hosts | `ansible-playbook verify.yml --tags devtools --limit '!vm-224,!vm-326'` | `changed=0`, `failed=0` | — |
| 6 | Idempotence | 8 hosts | re-run phase 4 including vm-420 | `changed=0`, and no download tasks ran | — |
| 7 | vm-224 | .24 | after you free disk: phases 3 → 5 with `--limit vm-224` | same as 3 and 5 | same as 3 |

Phase 4 runs all seven in parallel (`serial` 100%, as `provision-shell.yml` does): nothing
reboots, nothing restarts, and each host's downloads come from GitHub, not from bb.

## Preflight today — 18/19

`golden checkout current` FAILs: the read-only `claude-config` checkout on bb is behind
`origin/master`. It guards `deploy-claude-standard.yml`, which this rollout does not run, but the
rule is any FAIL stops. Yours to run:

```bash
git -C /Users/leifnaess/Claude-Workspace/sources/claude-config pull --ff-only
```

## Assumptions not verified by a command

- That `Lazy! restore` from .15's lock completes headless on Linux with nvim 0.12.5 and no
  tree-sitter-related failures. Phase 3 is the proof; if it fails the play fails, by design.
- What yazi loses on fzf 0.44 (above).
- That you want vm-229 (prod, untagged for Claude) included. It is Ubuntu; "Ubuntu VMs" says yes.
- That "additional features" means the yazi optional-dependency list, minus what 24.04 cannot
  supply, and not yazi plugins or flavors (`ya pack`). None are installed on .15.

## Follow-ups, not in this rollout

1. Shell standard: `alias lg`, `EDITOR=nvim`, `source <(fzf --zsh)` in `files/zshrc.standard`.
2. fzf as a pinned GitHub asset if the canary shows yazi wants >= 0.53.
3. Estate watchdog / weekly `vm-verify.sh` picking up `--tags devtools`.
4. Freeing vm-224 (docker 4.2G, snapd 4.0G) so phase 7 can run.

## Outcome — 2026-09-16

Complete on **all 9** Ubuntu VMs: .20 (canary), .21, .22, .23, .25, .28, .29, .30 on the day,
and .24 the same evening once Leif had freed disk (phase 7 below). vm-326 is Arch and out of scope.

| Phase | Result |
| --- | --- |
| 0 | `make check` rc=0, 201 checks. One flake seen once in `watchdog-findings-tests.sh` (a date-boundary case, untouched by this change; 40/40 on every re-run) |
| 1 | 18/19 — `golden checkout current` FAILs, guards the claude-config deploy, not this play; proceeded on Leif's "continue" |
| 2 | vm-420 `--check --diff`: 3 would change, 0 failed |
| 3 | vm-420: all four pins took; `:checkhealth lazyvim` headless — every requirement OK, no warnings |
| 4 | first fleet run: tools landed on all 7, **LazyVim restore failed on all 7** (below); second run after the fix: 32 plugins at their locked commit after 1 restore on every host |
| 5 | `verify.yml --tags devtools` on 8 hosts: failed=0, changed=0 |
| 6 | second `provision-devtools.yml` on 8 hosts: changed=0 |

**What the fleet taught that the canary only hinted at.** On a host with no plugin tree, lazy's
first headless session installs `gitsigns.nvim` and `nvim-treesitter` at their `main` branch
heads rather than the locked commits, exits 0, and **rewrites `lazy-lock.json` with those heads**.
On vm-420 the play's second run happened to re-copy the standard lock before restoring, so it
converged and read as "needs two restores". On the seven fleet hosts the retry loop in
`lazy_lock.py` re-ran restore against the rewritten lock three times and restored to lazy's own
output every time. The fix is in the script: the lock is read once and written back before each
retry. `tests/test_lazy_lock.py` models exactly that behaviour with a stub nvim that rewrites the
lock, and the play asserts the commit compare whether or not the restore ran, so the failure was
loud both times rather than a tree that looked installed.

Two smaller corrections from the canary, both caught by the second run being `changed=4` rather
than `changed=0`: the lazygit version regex lost an escape in a folded YAML scalar and read every
host as `absent`; and Ubuntu's `7zip` package installs `7z`, not `7zz`, so the verify probe now
asks for `7z`.

`nvim-treesitter` downloads its parsers on the first interactive launch, as Mason installs its
servers then. Neither is pre-empted by the play.

Phase 7 (vm-224) waits on disk: `df /` shows 1.1G free, docker 4.2G and snapd 4.0G. Once it
reads >= 3G:

```bash
cd ~/projects/claude-vm-standard/ansible
ansible-playbook provision-devtools.yml --limit vm-224
ansible-playbook verify.yml --tags devtools --limit vm-224
```

Phase 7 ran the same evening at 3.2G free: changed=16, failed=0, LazyVim at its lock after 2
restores (the retry with the lock put back, as designed); verify failed=0 changed=0; second run
changed=0. 2.8G free afterwards, so the install cost about 0.4G.
