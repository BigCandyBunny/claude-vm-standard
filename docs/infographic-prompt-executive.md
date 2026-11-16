# Infographic prompt — executive edition

Merges the .22 draft (`~/projects/infographics_prompt_2.md`) with the fleet work on .15, against
the 37 repos on github.com/BigCandyBunny. No trading algorithms or trading tools: their repos,
their numbers and VectorBT PRO are all out. Paste everything between the two lines into NotebookLM.

---

Create a one-page, portrait infographic for CEOs, CFOs and CTOs in the energy, process and
manufacturing industries. Title: **"Engineered, Not Improvised: How AI Writes Production Code
Under Industrial-Grade Controls."** Subtitle: "A daily engineering practice across a private
Proxmox fleet and 37 GitHub repositories — Python, TypeScript, Vue and Svelte."

Tone: confident, plant-floor pragmatic, zero hype. Speak the language of process safety, quality
management and financial control, not software jargon. Every claim is backed by a number. Visual
style: clean industrial. Dark navy and steel grey, one safety-orange accent used only for gates and
interlocks, thin line icons, a P&ID-style flow diagram as the spine of the page. No robots, no
glowing brains.

**Section 1 — The hook (top band).** One sentence: "AI coding is only as trustworthy as the
controls around it. This is a control system, not a chatbot." Three headline numbers in large type:
- **9 machines, 1 standard, 0 drift.** Every VM is verified against the standard each week, and a
  healthy fleet reports zero changes.
- **Every guardrail is attacked on purpose.** The safety hooks are mutation-tested: 22 of 22 and
  28 of 28 injected faults caught.
- **One gate, two callers.** The quality check that runs on the workstation is the one CI runs, so
  the two cannot drift apart.

**Section 2 — The plant (fleet diagram).** Draw the estate as a small process plant. One Proxmox
server hosts **9 Linux VMs**: 5 production units and 4 development units. A **MacMini control
room** runs the orchestration. **GitHub is the master recipe.** No machine is the source of truth;
the standard flows GitHub → control room → Ansible → every VM. Connect the units with a private
Tailscale mesh and SSH, one key per host and never shared. Label services inside the units:
PostgreSQL with pgvector, Redis, Docker, Caddy, FastAPI, systemd and launchd timers. Caption:
"One standard, many hosts. A deployed copy cannot be edited, so the configuration cannot fork."

**Section 3 — The production line (left-to-right flow, the centrepiece).** Show code moving through
stations like product through a line, each with a safety-orange gate:
1. **Spec first.** Every sprint starts as a written outcome with acceptance criteria and a
   decisions log. Gate: no behaviour-changing commit without an active sprint and a logged reason.
2. **Test first.** A test must fail on an assertion before the code is written. Gate: a hook blocks
   the edit otherwise.
3. **Build.** Claude Code implements; "builder" agents work in parallel on independent pieces.
4. **Adversarial review.** Fresh-context reviewer agents (correctness, failure modes, security,
   operational readiness) try to break the change and return GO or NO-GO. Gate: risky code cannot be
   pushed until a review has finished.
5. **Quality gate.** Format, lint, type check and the full test suite (`make check`). Gate: the push
   is refused unless it passes.
6. **CI on GitHub.** The identical gate runs again; branch protection; squash-merged pull requests.
Caption: "Six stations. Four automatic interlocks. Nothing reaches main on trust."

**Section 4 — Operations after go-live (a shift-log timeline).** The controls continue after
deployment:
- **Every 6 hours:** each VM updates its own AI tooling, with no central dependency.
- **Daily 06:12:** the database backup is pulled and proved by an actual restore.
- **Daily 06:40:** an estate watchdog runs about 40 checks across the hosts, GitHub and the public
  website, then reports to a phone at 07:00. A report that never arrives raises its own alarm.
- **Weekly:** the fleet is verified against the standard.
- **Monthly:** patching. Development units reboot automatically; production units are reported,
  never rebooted unattended.
Caption: "A failure must be loud. A silent pass is treated as a fault."

**Section 5 — Why a CFO should care (three cards).**
- **Audit trail by construction.** Every change carries a spec, a test, a review and a CI record in
  version control, like a batch record: who, what, why, and the evidence.
- **Silent failures hunted first.** The house rules target the costliest bug class: a check that
  passes because it looked at nothing, an empty result read as "all clear". It is the same failure
  as a stuck sensor reading normal. Example: an empty inventory once "succeeded" while patching
  nothing; the deploy now refuses to run on fewer than 5 hosts.
- **Cost-matched effort.** Direct work for small changes; multi-agent orchestration only when
  parallel work pays for itself.

**Section 6 — Proof in practice (two case strips).**
- **Trusted operational AI for predictive maintenance.** Two cases: oil and gas wells on the
  public Petrobras 3W dataset, and wind turbines on EDP 10-minute SCADA data. Every prediction is
  calibrated, explained and drift-monitored, passes a staged human-oversight ladder, and is written
  to a tamper-evident audit trail. Each control maps to the **EU AI Act, NIS2 and IEC 62443**.
  Delivered by the same infrastructure recipe every time: OpenTofu, then Ansible, then Docker
  Compose with Caddy.
- **Guardrails for an autonomous grid agent.** A grid-flexibility agent runs on replayed
  **real ENTSO-E load data for Norway's NO1 zone**. A deterministic guardrail layer clamps, blocks
  or escalates each proposal, an operator holds an emergency override, and incidents export as
  NVE/RME, REMIT and EU AI Act reports.
Caption: "The same discipline a plant applies before handing a unit to operations."

**Section 7 — The toolkit (icon strip).** Claude Code · skills (sprint specs, code-challenge,
ci-standard, graphify knowledge graph, STORM research) · hooks (TDD, spec, review, CI, standard) ·
12 specialist agents · Ansible · OpenTofu · Proxmox · Python (uv, ruff, pyright, pytest) ·
TypeScript / Vue 3 / Svelte 5 · FastAPI · PostgreSQL + pgvector · Redis · Docker · Caddy · SSH ·
Tailscale · GitHub Actions.

**Section 8 — Close (bottom band).** "40 years in chemical, process, energy and automotive
manufacturing. PhD in thermodynamics and numerical analysis. Now applying process-safety thinking to
AI-built software." Call to action: "Ask how this control system applies to your plant data,
maintenance and operations tooling." Name: Leif Naess, just Results Consulting — justresults.no.

Do not invent numbers that are not in the sources. If a number is missing, show the label without a
figure. Do not mention trading, markets or finance strategies.

---

## Sources to add to the notebook

- `~/.claude/CLAUDE.md` and `~/.claude/house/{sdd,verification,enforcement,ci,python,fleet}.md`
- `claude-vm-standard`: `CLAUDE.md`, `README.md`, and `docs/infographic-prompt.md`
- READMEs of `ops-pred-demo`, `agentic-guardrails`, `predictive-failure-agent`, `proxmox-estate`
- **Do not add** any of the trading repos: `yolo`, `yolo-carry-factor`, `trade-flow`,
  `modern-statarb`, `equity-bond-flow`, `log-optimal-portfolio`, `research`, `jev-case`,
  `rw_api_test`, `vectorbtpro`

## Figures and their basis

Measured on .15 (bb), 2026-10-28:
- `gh repo list BigCandyBunny`: 37 repos; 10 of them trading, excluded above.
- `ansible-inventory --graph`: 9 `claude_vms`, 5 `prod`, 4 `dvlp`.
- `~/.claude/agents`: 12 agents. `guard.py`: 2,929 lines, the same count .22 measured.
- Repo READMEs: `ais-os-cockpit` is Svelte 5 and served over the tailnet. `CatalyzeAI` uses pgvector.
  `aios` uses Redis and Docker. `ops-pred-demo` covers 3W, EDP and the EU AI Act / NIS2 / IEC 62443
  mapping. `agentic-guardrails` uses ENTSO-E NO1 data.

Taken from the house files and this repo's README, not re-measured: 22/22 and 28/28 mutants
killed; ~40 watchdog checks; the schedule times; the 5-host floor; `changed=0` on a healthy fleet.

Dropped from the .22 draft: the 526,589-row parity figure, the YOLO case, VectorBT PRO, and the
"SQLite ledgers" service label (each was trading-specific). Also dropped: the "since Claude Code
launched in 2025" claim, which is unverified (the oldest repo push in `gh repo list` is 2025-07-31).

The predictive-maintenance demos run on synthetic fixtures when no data is present, and their own
READMEs call the resulting metrics optimistic. The prompt cites no model accuracy for that reason.
