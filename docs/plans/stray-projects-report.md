# Stray projects outside `~/projects` — survey, 2026-08-14

**Nothing has been moved.** This is a report; every move below needs a decision, and several
need work done *before* the move rather than after.

## Method, and what it does not cover

Two passes over `leif@` on all ten Linux VMs:

```bash
find ~ -maxdepth 4 -name .git -type d \
  -not -path "*/.venv/*" -not -path "*/node_modules/*" -not -path "*/.cache/*"
find ~ -maxdepth 2 \( -name pyproject.toml -o -name package.json -o -name Cargo.toml -o -name go.mod \)
```

**Not covered**: anything deeper than four levels; project directories with neither a `.git` nor a
recognised manifest; anything outside `$HOME`; and the Windows guest (vm-327). An earlier
`-maxdepth 2` pass reported eight strays — the depth-4 pass found **thirty-one**, so treat the
number below as a floor, not a total.

`~/.nvm`, `~/.config/nvm` and `~/trade-flow/noVNC` are **excluded, not missed**: the first two are
tool installations that happen to be git checkouts, and noVNC is vendored inside trade-flow.

## Summary

| Host | Strays | Size | Notes |
|---|---|---|---|
| .22 vbtpro | 17 | ~9 G | no `~/projects` at all; two directory trees that appear to be duplicates |
| .25 ai | 5 + 1 | 8.0 G | `~/datalumina` (vendor/course material), `~/langchain` (non-git) |
| .23 fin | 2 | 196 M | `~/projects` exists but is empty; one systemd coupling |
| .24 jesse | 2 | 1.9 G | `~/projects` exists but is empty |
| .29 prod | 1 | 173 M | **a git repo inside `~/.ssh`** — superseded work, safe to delete |
| .20, .21, .26, .28, .30 | 0 | — | clean |

## The one to look at first: `.29:~/.ssh/knowledge-scout`

```
drwx------  leif leif  /home/leif/.ssh            (700)
drwxrwxr-x  leif leif  /home/leif/.ssh/knowledge-scout   (775, 173 M)
git@github.com:BigCandyBunny/knowledge-scout.git
```

A 173 MB application checkout living inside `~/.ssh` on a **prod** host. It contains no keys, and
the parent directory's `700` keeps the contents unreadable to other users, so this is not an active
exposure. It is still wrong in ways that will bite:

- the checkout itself is `775` — group- and world-readable the moment anything relaxes the parent,
  and `~/.ssh` is exactly the directory people write scripts to `chmod` defensively;
- any backup, sync or audit tool scoped to `~/.ssh` now carries 173 MB of application code;
- `ssh` enforces strict permissions in this directory, so a future `chmod -R` in either direction
  can break either the repo or key-based login.

**It is superseded work, not misfiled work.** knowledge-scout was the precursor to CatalyzeAI,
which is the maintained successor. The dates agree: this checkout's last commit is 2026-03-16, the
`knowledge-scout` remote was last pushed 2026-03-23, and `BigCandyBunny/CatalyzeAI` 2026-07-31. The
live deployment also already exists in the right place — `.28:~/projects/knowledge-scout/` is a
compose wrapper around a properly nested checkout, which is why the stray scan did not flag it.

The checkout is **clean**: 0 uncommitted files, 0 unpushed commits, matching `origin/main`. Nothing
here exists only on this host, so the fix is deletion, not relocation:

```bash
ssh leif@192.0.2.29 'rm -rf ~/.ssh/knowledge-scout'
# recoverable at any time: git clone git@github.com:BigCandyBunny/knowledge-scout.git
```

Recovering 173 MB is beside the point; getting application code out of `~/.ssh` is the point.

## `.22 vbtpro` — no `~/projects`, and likely duplicated trees

Top-level: `modern-statarb` (2.2 G), `entreprenerdly` (559 M), `trade-flow` (1.4 G), `vbt-pro` (1.4 G).

Two grouped trees, both on `/dev/sda1` (the same disk as `$HOME`):

| Tree | Size | Repos |
|---|---|---|
| `~/robot-wealth/` | 2.4 G | crypto-pod, equity-stat-arb, rw_api_test, Trade-Like-A-Quant, yolo-repo |
| `~/sdb1_backup/` | 966 M | crypto-pod, tlaqData, rw-api-tools, macro-pod, Trade-Like-A-Quant, tools-and-techniques, rwRtools |
| `~/dave-ebbelaar/` | 2.5 M | ai-cookbook |

`crypto-pod` and `Trade-Like-A-Quant` appear in **both** trees. The name `sdb1_backup` says it was
copied off a second disk, and it now sits on the same physical disk as the original — so it is not a
backup in any useful sense. **Establish whether `sdb1_backup` is redundant before organising it**;
deduplicating may remove the problem rather than relocate it.

## `.25 ai` — vendor material, not your projects

`~/datalumina/` is 7.7 G across five upstream repos (ai-cookbook, genai-accelerator-labs, dl-dev,
pgvectorscale-rag-solution, ai-news-aggregator) and `~/langchain` is 305 M with no git at all.
`dl-dev` carries 20 uncommitted files.

These are course/vendor checkouts rather than your own work. `~/projects` is arguably the wrong
destination — a `~/vendor` or `~/reference` tree states what they are. Worth deciding before moving,
because moving them into `~/projects` makes them look like first-class work forever after.

## Hazards that apply to every move

**1. Every stray but one carries a path-locked venv.** Proven, not assumed:

```
/home/leif/orb/.venv/bin/activate:77   VIRTUAL_ENV='/home/leif/orb/.venv'
/home/leif/orb/.venv/pyvenv.cfg:1      home = /home/leif/.local/share/uv/python/cpython-3.11.11-...
```

`.venv/bin/*` shebangs are absolute too. A moved project has a broken venv until it is recreated,
and the failure is at *run* time, not move time. Only `coin-screener-script` (248 K, no venv) is
exempt.

**2. `.23` has a systemd unit hard-coded to a stray path.**

```
/etc/systemd/system/ibgateway.service
  EnvironmentFile=/home/leif/agenttrade/.env
```

The unit is `enabled` and currently in `failed` state for unrelated reasons. Moving `agenttrade`
without editing the unit converts a fixable failure into a confusing one, and nothing announces it
until the next boot.

**3. Four strays have no remote and unpushed work.** These have no recovery copy anywhere:

| Host | Project | Uncommitted files |
|---|---|---|
| .22 | entreprenerdly | 10 |
| .22 | vbt-pro | 15 |
| .23 | orb | 8 |
| .24 | bot | 20 |

Push or archive these **before** any move touches them.

## Suggested order, if you decide to proceed

1. `.29` — delete outright. Verified clean against `origin/main`, superseded by CatalyzeAI, and
   already deployed properly on `.28`. No move, no venv, no coupling, nothing to re-clone.
2. `.22` — settle the `sdb1_backup` duplication question first; it may delete more than it moves.
3. `.24` — `coin-screener-script` is the one genuinely trivial move (no venv, has a remote).
4. `.23` — edit `ibgateway.service` in the same change as the move, then `daemon-reload` and confirm
   the unit reaches its previous state.
5. `.25` — decide `~/projects` vs a vendor tree before touching anything.
6. Recreate every venv from its project's own dependency spec; do not copy `.venv` directories.

Nothing here is urgent. The only finding I would not leave indefinitely is `.29`.
