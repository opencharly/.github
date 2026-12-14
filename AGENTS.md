# AGENTS.md — opencharly/.github

The `opencharly` org's GitHub-level configuration repo. It is the SINGLE SOURCE
for the org-wide PR gate, the org branch ruleset, the CalVer tag-on-merge
mechanism, and the inherited community-health files — so a change lands **once**,
not in every repo.

Canonical files:

- `.github/workflows/org-wide-pr-validator-required.yml` — the org-level REQUIRED
  workflow the org ruleset names; it calls the reusable `pr-validator.yml`.
- `.github/workflows/pr-validator.yml` — the reusable `charly/pr-validator` gate
  (a fresh independent `charly review`; `Verdict: PASS|BLOCK`; the required
  `validate / validate` check). A `PASS` takes two draws of the model; the merge queue's run draws
  none and certifies that `PASS` for the head and the description. Every HOP message it reads or writes — the verdict, the
  contract's `BLOCK`, its `RCA` and `ASK` notices, the author it addresses, the threads the engine
  reads — goes through the umbrella's `scripts/gh/cli.ts` (HOP.md section 2) from its clone of
  the umbrella's `main`; the engine posts nothing. Its coverage is
  `scripts/auto-close-count_test.sh` and `scripts/hop-gate-steps_test.sh`.
- `.github/workflows/tag-on-merge.yml` (+ `tag-on-merge-dispatcher.yml`) — the
  org-wide CalVer tag at every merge commit. It tags on the caller's `push` alone, one run per
  repository under its own concurrency group. A reusable job's group never equals a group its
  caller holds: GitHub reads that as a deadlock and fails the job at 0 s.
- `.github/PULL_REQUEST_TEMPLATE.md` — the inherited PR template: a HOP `PR` message
  (`## PR`, `From: your-slug`), HOP's pull request template (`## Issue`, `## Changes`,
  `## Verification`) plus the sections the rulebook's L1 names, ending with HOP's notice and the
  author's trailer block.
- `labels/taxonomy.json` + `labels/category-rules.json` + `scripts/labels.sh` — the
  org-wide issue-label taxonomy: eight closed axes, exactly one `category:`, one
  `type:` and one `basis:` per issue plus the optional `requires:`, `hive:`, `rule:`,
  `design:` and `origin:` axes, no fallback value, and no bare value naming two axes
  except on a pair of axes that declares `shares_values_with` (`hive` with `requires`). The axes are declared in
  `taxonomy.json`; sync, audit, form application and render iterate them, and only the
  per-axis proposals, `verify-close`'s type map and the `audit --json` field names name an axis. The rules are generic (no repository names,
  no repo→category defaults); a new repository inherits via bootstrap/label-sync.
  The sync/shards/audit/classify/apply/migrate/validate/retire/render/verify-close/sample/explain
  verbs live in the ONE script; its offline mock-`gh` test is `scripts/labels-test.sh`. The
  org-default issue form is `.github/ISSUE_TEMPLATE/issue.yml`, the output of `labels.sh render`:
  HOP's issue template (the umbrella's `HOP.md`, section 12) — the required Problem statement,
  prefilled with HOP's prompts, then the optional Root cause analysis, Spike and Remedies —
  followed by one dropdown per label axis, with no static labels. A form submits each field as a
  `### ` heading and can choose a label only by writing its answer into the body, so
  `labels.sh audit --apply`, once those answers are labels, rewrites the body into an `ISSUE`
  message in HOP's template from the filer's slug, written by the umbrella's `cli.ts build`:
  every axis's answer leaves, the four headings become `## `, an empty section and an
  untouched prefill line leave, and HOP's notice is appended. A filed issue never repeats
  its labels, HOP reads its root cause analysis and spike, and a fenced `### ` heading is
  evidence and is never touched.
- `.github/workflows/label-sync.yml` + `label-audit.yml` — provision the labels
  (dry-run by default; `labels.sh shards` cuts the repositories into shards of 20, and each
  shard is one job with its own App token, run one at a time, so a sync never outlives its
  token's hour or exhausts the installation's quota) and report missing-required, doubled-single-valued, forbidden and
  unknown labels
  daily (report-only until the backfill). The canonical label tests live in the
  umbrella's `/charly-internals:issues` (`references/labels.md`).
- `scripts/org-ruleset.sh` — the SINGLE owner of the TWO org rulesets built by ONE
  payload builder (A: active non-fork `main`-default repos; B: the active FORKS on
  `~DEFAULT_BRANCH`, reusing the SAME required workflow so NO per-fork validator
  caller is copied) and of the per-repo auto-merge settings; `scripts/*_test.sh` are
  its offline mock-`gh` tests.
- `scripts/retire-per-repo-dispatchers.sh` (`SCOPE=targets|forks`) — deletes the
  redundant per-repo validator stubs. The fork scope deletes a fork's copy on the
  fork's DEFAULT branch; the default scope stays `discover_repos`, so widening it
  would delete the installed fork callers.
- `scripts/reconcile-tag-on-merge-callers.sh` (`SCOPE=targets|forks`) — REPORTS every
  repo's tag-on-merge caller against the canonical template; it is read-only. A caller
  change lands as a pull request through the validator and the merge queue, never from
  this tool; the shim's interface is frozen and `check-caller-permissions.py` proves a
  template matches the reusable's declaration. The scope selects the population only.
- `scripts/sync-forks.sh` + `.github/workflows/sync-forks.yml` — fast-forwards a
  fork from its upstream with the App token (the ruleset bypass actor), because
  org ruleset B's `workflows` rule blocks a user-token `gh repo sync` (#179). It
  never forces; a conflict is reported.
- `scripts/retired-records.json` — the ORG's table of the mentions of a
  withdrawn name that are NOT carriers (history, a denial, an explanation), each
  with its reason. The retired-sweep arm reads it; a record that covers no hit
  is itself a finding, so the table is a live classification and not a list of
  excuses. The sweep reads the table from `main`, so a PR elsewhere that deletes a
  covered mention turns its record STALE: the record's removal lands HERE as that
  PR's producer, and the consumer's validator is re-run once it merges. Until the
  consumer merges, its repo's `main` still carries the mention with no record, so
  every other open PR there is red on it; list that repo's open PRs before the
  removal lands.
- `README.md` — user overview only; never agent guidance.

## Load these skills first (C0)

- `/charly-internals:repo-setup` — the org ruleset, the required workflow, native
  auto-merge, tag-on-merge CalVer, and the new-repo checklist.
- `/charly-internals:git-workflow` — the landing mechanics the gate enforces
  (branch loop, the two-step PR + `pr-validator` merge/tag, CalVer-at-merge).

## Build / validate / test

- `.github/workflows/workflow-checks.yml` checks immutable action runtime pins,
  executes the pinned Node runtime and artifact upload against GitHub, and runs
  the owner-script policy tests. Its lint step runs actionlint WITH shellcheck, so a
  write-only shell variable or an unreachable branch fails it: run the linter in that
  shape, and on a host without a pinned shellcheck, shim it rather than pass
  `-shellcheck=`, which hides the class the lint exists for. The validator itself is tested live through
  `pr-validator.yml` on the PR branch; no simulated review or service replaces it.
- The merge gate is the **org-wide** `charly/pr-validator` (required check
  `validate / validate`); this repo is its own first consumer.
- The **retired-sweep arm** — the org-wide reach for a withdrawn name — runs as
  a STEP of the required `validate` job, in every repository, against the
  `opencharly/spec` tag this repo pins. It is a step and not a job of its own
  because GitHub reports a SKIPPED job to the merge gate as a success, so a
  sweep in a job of its own could be defeated. The names and the sweep are the
  CONTRACT's; this repo holds only the table that classifies a mention, and the
  pin that moves only through a PR here. Its coverage is
  `scripts/retired-sweep-arm_test.sh`, which extracts the shipped step's text
  and runs THAT against fixtures.
- The **engine build fetches a module the proxy refuses from its own VCS.**
  Go's `GOPROXY` is a list whose COMMA separator advances past an entry only on
  HTTP 404 or 410; every other status is terminal. The self-hosted runners'
  egress answers 403 from `proxy.golang.org` for any module its cache does not
  hold, so a comma list aborts there. `image-build.yml` therefore sets
  `GOPROXY: https://proxy.golang.org|direct`, whose PIPE separator falls through
  on ANY error and hands the module to its own VCS — github.com, which the same
  job already reaches.
- The **`validate` job loads the org rulebook and asserts it is in force** before it
  reviews anything: `Load the org rulebook` reads `rulebook/rulebook.md` from its
  `runner-config/` checkout of `opencharly/action-review` and exports it as the engine's
  `AI_REVIEW_PROMPT`. The engine replaces its generic prompt with that value, so a
  missing rulebook does not fail — it silently falls back to the generic prompt, which
  still returns a plausible verdict, so nothing reddens and the drift stays invisible.
  The assert makes it loud; its coverage is `scripts/assert-org-rulebook_test.sh`. A step that lives inside the
  reusable is judged by EXTRACTING its shipped text and running THAT — the
  extraction is the shared one in `scripts/lib-org.sh`, so the step-level tests
  cannot drift apart in how they read the workflow.
- The **engine-pin ASSET PROBE** in `Ensure charly` decides whether the pinned release's
  assets are actually FETCHABLE before a review is attempted, and NAMES the class when
  they are not: a 5xx / transport failure / a body that is not the asset is the DOWNLOAD
  PATH failing (the pin and the release are both fine — the remedy is a RE-RUN), a 4xx is
  the release not serving the asset (re-upload), and a dead tag is the pin itself. It
  exists because the gate called every one of those "a partial upload" and sent the
  keeper to move a pin that was already correct (opencharly/.github#285). Its coverage
  is `scripts/engine-pin-asset_test.sh` — it extracts the shipped step and runs THAT
  against a stubbed `curl`, because the live endpoint is intermittent and a live-driven
  discrimination could not be deterministic — and `scripts/proof-engine-pin.sh` runs the
  same shipped text live for the measurement.
- The **engine and its released plugin bundle are ONE unit.** `Ensure charly` installs the
  resolved release's digest-verified `charly-linux-amd64` and extracts its
  `charly-plugins-linux-amd64.tar.gz` into the job's own directory — a charly installed on the
  runner is never run — exports `CHARLY_PLUGIN_DIR`, and refuses a bundle without
  `plugin-review` as INFRA (`incomplete-bundle`). The review step sets
  `CHARLY_PLUGIN_ONLY`, so the engine never host-builds a plugin on a runner; a build that
  somehow happens is `engine-build` and INFRA (opencharly/.github#400). Its coverage is
  `scripts/ensure-charly_test.sh` (run by `workflow-checks.yml`), which extracts the shipped
  step and fails when the installed charly is run or the release binary or bundle is not used.
- **A tool script's test drives the WIRED function**, not only its parts: `workflow-checks`
  exercises the function `main` calls (its URL, its marker, its failure path), so a defect in the
  seam cannot pass a green suite; and a coverage claim in a PR body names its executed case.
- **A gate warning in a file this change touches is cured or filed**; "pre-existing" is never a
  disposition, because a warning in a touched file is the cutover's own output.
- The **comments in this repo are present-state** (D-CODE-4): a workflow's or a script's
  comment states what the code IS, and the incident history lives in the PR body.
  `scripts/check-comment-present-state.py` fails a new comment that narrates an incident,
  uses a history frame from its class list, or gives an issue number as the reason; a step
  of `workflow-checks.yml` runs it with its self-test, and its baseline
  (`scripts/comment-present-state-baseline.json`) is a hit count per file that only counts
  DOWN in the change that removes mentions.
- The issue-label taxonomy's test is `scripts/labels-test.sh`, a step in
  `workflow-checks.yml`: it runs the shipped script against a mock `gh` and covers
  sync (dry-run and apply), the quota, permission and refused-token classes, the shards, audit findings, the
  form-answer apply, TSV apply and --replace-axis, sample disjointness/record,
  retire dry-run, render, verify-close, the decision/request classification, the
  cross-axis uniqueness refusal and its declared-sharing exception, the "at most one"
  form text of an optional single-valued axis, migrate rename/backfill/dry-run/idempotence, the
  retired-axis audit, the optional multi-valued requires apply (many values allowed,
  every selected value applied, --replace-axis refused), the rendered form's YAML parse, and
  the rewrite into an `ISSUE` message in HOP's template (every axis's answer leaves, empty
  sections and untouched prefill lines leave, a fenced heading survives, the notice is appended
  once, a second run
  does not PATCH, and an incomplete or invalid answer never rewrites the body).
- `scripts/org-ruleset.sh verify` asserts the whole org end state, including the
  fork set (ruleset B's scope, no repo-scoped branch ruleset, the tag caller, and
  the settings).
- The caller reconcile's coverage is `scripts/reconcile-fork-callers_test.sh` (the PURE decision
  table: state detection, the wanted caller with the SHA policy in every scope, and
  install/replace/noop — no GitHub boundary is mocked) plus
  `scripts/reconcile-tag-on-merge-callers_live_test.sh` (the transport, live against the real
  API or visibly skipped when a credential is absent, with the write leg gated on
  `RECONCILE_LIVE_REPO`); `scripts/sync-forks_test.sh` covers the mirror sync (fast-forward
  read-back, merge accepted, conflict reported, allow-list).
- The tag-on-merge CalVer's minute-collision coverage is `scripts/tag-on-merge-calver_test.sh`:
  it extracts the shipped `planCalver` and runs it with a fixture lookup (no API fake) for two
  same-minute merges, the idempotent reuse and the module form.

## Modify this repo

- The gate logic is ONE source: edit `pr-validator.yml` /
  `org-wide-pr-validator-required.yml` here, never a per-repo copy (there are
  none — `.github/workflows/retire-per-repo-dispatchers.yml` deletes any that
  survive).
- The validator rulebook in force is `rulebook/rulebook.md` of `opencharly/action-review`
  at the ref the gate checks out (`vars.REVIEW_CONFIG_REF`, default `main`); the
  `AI_REVIEW_*` defaults are that repo's `charly.yml`. No org variable carries the
  rulebook, so a merge there is in force on the next review, and the keeper serves another
  revision by pinning `REVIEW_CONFIG_REF`. A governance change is reconciled across the
  validator rulebook, the umbrella `AGENTS.md`, `charly/AGENTS.md`, and the
  skill source + its projection in the same change.
- The gate, the ruleset, and the template are self-modifying-security surfaces:
  a change here gets heightened review and must strengthen or preserve the gate.
- **A change to `pr-validator.yml` is the gate ITSELF (T4): it needs a
  KEEPER SIGN-OFF on the PR, and the sign-off goes up BEFORE the run that
  is expected to produce a verdict** — the posting ACCOUNT is the gate
  (`atrawog`/`aitrawog`, the keeper set), the sign-off names the head, and a sign-off
  posted at the keeper's direction says so. Without it the review BLOCKs on T4
  alone, whatever the diff proves (`opencharly/.github#196` was first BLOCKed on exactly
  this; `#287` repeats the shape). Raise it when you START the change, not after the
  first BLOCK: the gate cannot merge a promise of a future sign-off.
- **A called job's `permissions:` stay within the OLDEST installed caller's grant.** A called
  workflow whose job declares a scope above its caller's grant fails the WHOLE run at startup,
  with zero jobs and no verdict. Installed tag-on-merge callers are copies of the canonical
  template; the reconciler only REPORTS their drift and a caller change lands by pull request
  through the validator and the merge queue, so a new scope in the reusable breaks every
  repository whose copy has not been migrated. When a step needs a scope above the caller's
  ceiling, mint an
  App token for the OWNER installation AND this one repository (`owner` + `repositories`) and
  pass it to the step instead of widening the job: `owner` alone reaches every repository of the
  org (jactionlint `[github-app]`), and `owner` unset mints for the repository installation, which
  is refused where the App has no installation on it. A step that cannot mint its token reports
  the fact and does not fall back to `GITHUB_TOKEN`, and a `workflow_run` step checks a ref out by
  a name the event carries (`main`), never `github.workflow_sha`. `--self-test` of
  `scripts/check-caller-permissions.py` holds the shipped tagger to the oldest ceiling
  (`contents: write`, `pull-requests: read`).

- **A gate repair uses the narrowest bootstrap.** The required caller reads this repository's
  reusable from `main`, so a PR repairing it cannot be judged by its own text. The engine is
  the LATEST published charly release by default; when that release itself is the broken
  input, set a repo-scoped `CHARLY_VERSION` on this repository to a published release already
  proven to produce a verdict — the EMERGENCY OVERRIDE path (empty means latest, the normal
  state) — rerun, merge, and DELETE it: one repository, recorded in the PR body with its
  removal. Never set `CHARLY_VERSION` at org scope, add a ruleset bypass, patch the fleet's
  on-PATH charly, or merge past a red required check.

## Landing

- PR-only. Every change lands through a pull request; the org-required
  `charly/pr-validator` validates the diff and body and arms native auto-merge on
  PASS. Direct pushes to `main` are blocked.
- History is `git log` on the default branch: one squash commit per PR, whose
  message is the PR title and body (`squash_merge_commit_message=PR_BODY`, enforced
  by `scripts/org-ruleset.sh`), at its CalVer tag. No repository keeps a `CHANGELOG/`.
- The authoritative rulebook is the umbrella `AGENTS.md` in
  `opencharly/opencharly` and `charly/AGENTS.md` in the charly repo. Do not
  restate its rules here.
