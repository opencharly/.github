# opencharly/.github — org-wide community-health defaults

This repository is GitHub's org-level source of **default community-health
files**. Any repository in the `opencharly` org that does **not** ship its own
copy inherits the files here — so a change lands **once**, not in every repo.

## What lives here

- **`.github/PULL_REQUEST_TEMPLATE.md`** — the OpenCharly PR template: HOP's
  `## Issue`, `## Problem statement`, `## Root cause analysis`, `## Spike`, `## Changes` and
  `## Verification`, then `## Rulebook compliance`,
  `## Change classification` and `## Filed issues`. The validator judges the
  description as text, so its evidence is the output pasted under `## Verification`.
- **`labels/` + `scripts/labels.sh`** — the org-wide issue-label taxonomy: a
  closed set of labels on eight axes, exactly one `category:`, one `type:` and one
  `basis:` per issue plus the optional `requires:`, `hive:`, `rule:`, `design:` and
  `origin:` axes, with no bare value naming two axes except on a pair of axes that
  declares it shares values, and the
  sync/audit/classify/apply/migrate/validate/retire/render/sample/explain
  tooling and its offline mock-`gh` test `scripts/labels-test.sh`.
- **`scripts/org-ruleset.sh`** — the SINGLE organization-wide owner of BOTH the
  required `validate / validate` check AND branch protection. On GitHub Team it
  creates **two org rulesets from ONE payload builder**, with identical rules: the
  first targets every active non-fork `main`-default repo, the second the active
  **forks** on their default branch (`~DEFAULT_BRANCH`, so `stable`/`master` are
  covered). Both carry the `workflows` rule (pointing at this repo's required
  workflow) *and* the ordinary branch rules (strict required status check, no
  force-push, no deletion, no creation). It also enforces the per-repo settings that
  have no org default, from its one `repo_settings()` table (`allow_auto_merge`,
  `delete_branch_on_merge`, `allow_update_branch`, and the squash title and body that
  make the squash commit carry the PR body). `apply` enables both rulesets, deletes the
  redundant per-repo rulesets, and enforces the settings; `verify` asserts the whole end
  state, including the fork set. A repository's OWN rulesets are listed with
  `repos/<repo>/rulesets?includes_parents=false`: without it the endpoint also returns
  the org rulesets the repo inherits, ruleset B among them, which is never a per-repo
  ruleset to remove. Each repository's settings are read in ONE `gh api` call, because a pass
  covers every repository of the org and the REST budget (5,000 calls an hour, shared by
  every session on the account) is the limit. Its offline mock-`gh` test is
  `scripts/org-ruleset_test.sh`.
- **`scripts/retire-per-repo-dispatchers.sh`** +
  **`.github/workflows/retire-per-repo-dispatchers.yml`** — the one-shot cutover
  step that DELETES each repo's redundant `.github/workflows/pr-validator.yml`
  dispatcher stub. It runs as a workflow because a delete on a protected `main`
  needs a ruleset-bypass commit author — the `charly-auto-merge` App (the workflow
  mints that token). Run it BEFORE `scripts/org-ruleset.sh apply`, which refuses
  while any dispatcher survives, so the org required workflow is never a second
  producer of the required check. Idempotent (absent files skipped); its offline
  mock-`gh` test is `scripts/retire-per-repo-dispatchers_test.sh`.
- **`.github/workflows/pr-validator.yml`** — the org-wide `charly/pr-validator` gate.
  A **reusable workflow** (`on: workflow_call`) that also self-gates this `.github`
  repo (`on: pull_request`). It runs a fresh, independent charly review (the plugin-review plugin, welded
  into the charly release) as the PR validator. A `PASS` takes two draws of the model (a first
  `PASS` is drawn again); the merge queue's run draws none and certifies that the latest verdict
  is that `PASS` for the head, the description and the rules it was given. It posts its verdict as one PR comment,
  and sets the required
  `charly/pr-validator` check from a deterministic `Verdict: PASS|BLOCK`
  (PASS → exit 0 — **only for a review that exited 0**: a non-zero review exit
  may carry only a real BLOCK finding, so any other verdict it wrote is
  discarded (fail-closed) — BLOCK → exit 1, no trustworthy verdict →
  **INCONCLUSIVE** + exit 3 — the required check stays RED, so a provider that
  never answered can neither pass unreviewed code nor be mistaken for a code
  finding).
- **`.github/workflows/org-wide-pr-validator-required.yml`** — the org-level
  REQUIRED WORKFLOW the org ruleset names. GitHub runs it on every PR in every
  targeted repo (definition read once from this repo at the pinned ref); it calls
  the reusable `pr-validator.yml@main` above, so the gate logic stays one source,
  and it carries the per-PR `concurrency` dedupe + `actions: write` (the #163
  constraint — see the file header). This file replacing the per-repo dispatcher
  is why no repo carries validator config of its own.
- **`.github/workflows/workflow-checks.yml`** checks the action runtime pins and
  executes the pinned Node runtime and artifact upload against GitHub. It also
  runs the existing owner-script policy tests and governance reconciliation.
  Validate changes to the review/landing path by running `pr-validator.yml` on
  the actual PR branch and checking the live GitHub state and complete job log.
- **A red run that no push answers — MANUAL (the REST re-run).** This is the way after a corrected
  body, after the keeper's sign-off, and after a rule that a `BLOCK` cites changed on the umbrella's
  `main`. When the merge queue refuses a `PASS` because the description,
  a rule or the sign-off changed, its `certify` job starts that run itself: the error of the job says
  so, or says why not.
  A REQUIRED workflow acts ONLY on the default push-driven `pull_request` types and IGNORES `on.types` — MEASURED *and* confirmed
  by the GitHub docs ("Troubleshooting rules": ruleset workflows ignore `branches`/`paths`/
  `types`; they run only on the default activity types `opened, synchronize, reopened`), so a
  body edit does NOT fire it, even with `edited` listed. A corrected PR body is therefore
  cleared by explicitly re-running the EXISTING failed `charly/pr-validator` run:
  **`gh api -X POST repos/<owner>/<repo>/actions/runs/<run-id>/rerun`** — find the run with
  `gh run list --repo <owner>/<repo> --json databaseId,name,headSha,conclusion`, whose `name` is
  `charly/pr-validator`. Not `gh run rerun`:
  this workflow is defined HERE, and gh (measured on 2.100.0) resolves a run's workflow against
  the TARGET repo, gets `HTTP 404 … /actions/workflows/<id>` and exits 1 without re-running
  anything (opencharly/layer-charly-internals#71). The re-run is a new attempt on the SAME
  `GITHUB_SHA` with a NEW `validate / validate` check run; the merge gate reads the newest check
  run per name, so a passing re-run supersedes the failure without an empty re-freeze commit
  (measured on opencharly/docs#142). There is **no automatic `rerun`-label channel**
  any more: the `rerun` label + scheduled sweep was RETIRED because a label added for any reason
  — including a comment — re-ran the gate without a body change.

## How the gate is installed in an org repo

**It is not.** The gate is a **single source** in this repo — the ONE org ruleset
(`scripts/org-ruleset.sh`) names the required workflow and requires the
`validate / validate` check for every repo, so no repo installs anything. The old
per-repo `.github/workflows/pr-validator.yml` dispatcher stub existed only because
org required-workflows need GitHub Team (the org was on the free plan when that
pattern began); the org ruleset now replaces it, and
`.github/workflows/retire-per-repo-dispatchers.yml` deletes the stub in every repo.
The one-time cutover order is:

```console
$ gh workflow run retire-per-repo-dispatchers.yml   # delete the per-repo stubs first
$ scripts/org-ruleset.sh apply                      # then enable the org ruleset
$ scripts/org-ruleset.sh verify                     # assert the whole end state
```

### The gate runs on SAME-REPO PRs, whatever the repo is

The required workflow's `validate` job gates on
**`github.event.pull_request.head.repo.full_name == github.repository`** — the head
repo is a *different* repository than the base. It runs for **every same-repo PR**,
including PRs in a first-party **fork** repo (the org vendors several upstreams as
forks: `dsh-github`, `crabbox`, the `pi-*` family), and skips only a genuine
**external contribution** (a head repo that is a *different* repo — whose fork
secrets are unavailable and whose code is untrusted). A null head repo (a deleted
fork) resolves to the empty string, which is `!= github.repository`, so the job
skips — the safe default.

**This predicate is load-bearing.** The retired `head.repo.fork == false` test asked
"is the head repo itself a fork?", which is true for **every** PR in a fork repo, so
it skipped the org's own PRs. Combined with the ruleset's REQUIRED
`validate / validate` check, that made such a PR un-mergeable — the required check was
never produced (`measured 2026-10-07, opencharly/dsh-github#2`: `dsh-github` main
carries the ruleset while every pre-existing fork does not, and `gh pr merge` reports
`Required status check "validate / validate" is expected`). The predicate is the same-repository
guard in `.github/workflows/org-wide-pr-validator-required.yml`.

**First-party forks are gated too.** A second org ruleset (same payload builder, same
rules including the `workflows` rule) targets the active forks on `~DEFAULT_BRANCH`, so a
fork's `validate / validate` is produced by the ORG's required workflow — **no per-fork
validator caller is copied**. The fork's ONLY per-repo file is the tag-on-merge caller,
landed by pull request and reported on by this repo. Because the `workflows` rule blocks a direct push,
a **user-token `gh repo sync` fails**; mirror sync runs through
`.github/workflows/sync-forks.yml` with the charly-auto-merge App token (the ruleset
bypass actor). A fork created after the last `apply` is absent from the fork ruleset's
include list, and `verify` fails naming it until the next `apply`. The onboarding
checklist is in `/charly-internals:repo-setup`.

## New repos: bootstrap the initial `main`

The org ruleset carries the `creation` rule on `refs/heads/main`, so a **brand-new
repo cannot create its first `main` by any keeper path** — `git push`, the
contents API, repo `auto_init`, and branch rename are all rejected (measured:
`GH013 Cannot create ref due to creations being restricted` on a push; the contents
API returns `409 Cannot create ref due to creations being restricted` on a repo with
no refs and `404 Branch main not found` on a repo with other refs but no `main`;
rename `422 repository rules do not permit renaming branch ... to 'main'`).
The ruleset's only bypass actor is the `charly-auto-merge` App — and without a
`main` the required workflow cannot run, so the required check can never be
produced (a deadlock).

Bootstrap a new repo's `main` with the App-token workflow:

```console
$ gh workflow run bootstrap-repo-main.yml -f repos="my-new-repo"   # in opencharly/.github
$ gh api --method PATCH repos/opencharly/my-new-repo -f default_branch=main
```

`scripts/bootstrap-repo-main.sh` (run by
`.github/workflows/bootstrap-repo-main.yml`) creates `refs/heads/main` from the
head of one of the repo's other branches via the **git-data refs API** — the API with no
branch-must-exist precondition (the contents API requires the branch to already
exist). It **never** moves an existing `main` and skips a repo with nothing to seed
from, so it is safe and idempotent. On a `main` it created it also installs the tag-on-merge caller,
and the run fails when it cannot. The ref creation needs only the App's
`contents: write` bypass; setting the repo's **default branch** is a repo-settings
change the App cannot make (`403 Resource not accessible by integration`), so that
final step uses the keeper's admin token.

## Setting up a new repository — what is automatic, what you add

The org targets every **active non-fork `main`-default** repo with ruleset A
(`discover_repos` in `scripts/lib-org.sh`) and every active **fork** with ruleset B
(`discover_forks`), so most of the gate is inherited with **nothing copied into the
repo**:

| Concern | Automatic (the org / this repo) | The repo must add |
|---|---|---|
| PR validation (`validate / validate`) | The org ruleset's `workflows` rule runs `org-wide-pr-validator-required.yml` (definition here) → the reusable `pr-validator.yml`. No per-repo file. | nothing |
| Branch protection (no force-push / delete / create; strict required check) | The ONE org ruleset. | nothing |
| Native auto-merge (squash) | Armed by the validator on PASS; needs the per-repo setting `allow_auto_merge=true` (enforced by `scripts/org-ruleset.sh apply`). | nothing (the script sets it) |
| Remote branch cleanup at merge | `delete_branch_on_merge=true` (enforced by the same script). | nothing |
| The merge's record: the squash commit carries the PR title and body | `squash_merge_commit_title=PR_TITLE` + `squash_merge_commit_message=PR_BODY` (enforced by the same script). No `CHANGELOG/` is written. | nothing |
| CalVer tag at the merge commit | The org reusable `tag-on-merge.yml`. | **`.github/workflows/tag-on-merge.yml`** — the per-repo caller (fires on a `push` to the default branch) |
| A plugin's release image (what DESIGN says a plugin release publishes) | The org reusable `plugin-release.yml`: one multi-platform OCI image tagged with the release at `ghcr.io/<owner>/<name>`, each platform's image carrying its binary, the index listing the plugin candy, the CUE module and the repository document. | **`.github/workflows/release.yml`** — a plugin repository's thin caller, with no build logic (publishes on the successful completion of `tag-on-merge`, builds without publishing on `pull_request` and `workflow_dispatch`; the canonical text is the header of `plugin-release.yml`) |
| The repo's own build/deploy CI (a real gate) | — | the repo's `.github/workflows/` (e.g. `deploy.yml` where it is NOT the hand-rolled candy stub) |
| **Fork**: the same `validate / validate` and branch rules | Ruleset B for the active forks (`~DEFAULT_BRANCH`), the SAME required workflow. **No per-fork validator caller.** | **only** `.github/workflows/tag-on-merge.yml`, landed by pull request and reported on by this repo's `scope=forks` reconcile; sync from upstream with `sync-forks.yml` |

**Checklist for a brand-new repo:**

1. Create `opencharly/<name>` (non-fork) and push its first commit to another branch
   (`git push origin HEAD:refs/heads/seed`), because the bootstrap needs a commit to start `main` from.
   Bootstrap `main` with `bootstrap-repo-main.yml`, which takes write access to this repository, then
   have the keeper set the default branch (above).
2. Check that the bootstrap installed `.github/workflows/tag-on-merge.yml`, a copy of the template
   `tag-on-merge-dispatcher.yml` in this repo's `.github/workflows/`; when it is missing, add that
   copy by pull request — WITHOUT it the repo merges via the org validator but **never gets a CalVer
   tag**. Add the repo's own CI (`deploy.yml`) too.
3. Run `scripts/org-ruleset.sh apply` so the per-repo settings of its
   `repo_settings()` table are enforced for the new repo (the org ruleset itself covers
   it automatically once it is active + non-fork + `main`-default).
4. Land the first change via a PR; the org validator is the gate (never a direct push). When that PR
   merged by itself and `git ls-remote --tags origin` shows a tag at the merge, the review, the
   auto-merge and the tagging all work.
5. Add it to the umbrella as a submodule and bump the pin via `charly task sync` + PR.

**Excluded by design** — excluded from the ORG-WIDE AUTOMATIC coverage only.
Exclusion itself is not a prohibition on landing, but these categories are NOT landing
targets:

- **archived repos** — `pod-immich-ml`: read-only, so GitHub rejects pushes and new PRs;
- **vendored upstreams on a non-`main` default** — `pixelflux` → `av1`: consumed as a pin,
  not landed against;
- **artifact-branch sinks** — `omarchy-eval-artifacts` → `runs`: a branch that receives
  published output, not a landing target;
- **archived forks** — `org-ruleset.sh verify` names any it finds; they receive no gate
  because GitHub rejects pushes and new PRs.

A first-party **fork is not in this set**: it is gated by ruleset B and, if it should mint
CalVer, carries the tag-on-merge caller. A repo that should have the
full ORG-WIDE coverage must be active and, for ruleset A, default to `main`.

## Required org-level configuration

Nothing is hardcoded and no credential is committed. The workflow reads
provider/model/endpoint/key from the GitHub environment and passes them to the
charly review step as the `AI_REVIEW_*` env (`provider` / `model` / `base_url` / `api_key`). Set these as **org-level** variables/secret (Settings → Secrets and variables → Actions → New repository secret / New variable, org level, **visibility: all**):

| Name | Kind | Purpose |
|---|---|---|
| `AI_REVIEW_PROVIDER` | variable | The provider's label, used for attribution |
| `AI_REVIEW_BASE_URL` | variable | The endpoint |
| `AI_REVIEW_MODEL` | variable | The exact model id in the provider's catalog, sent verbatim |
| `AI_REVIEW_API_KEY` | secret | The provider's key (never committed) |
| `AI_REVIEW_AUTO_CLOSE_AFTER` | variable | Bound on a thread's `BLOCK` + engine/eval `INCONCLUSIVE` verdicts (unset means `5`, `0` disables it) |
| `AI_REVIEW_AUTO_CLOSE_INCONCLUSIVE_AFTER` | variable | Independent bound on a thread's engine/eval `INCONCLUSIVE` verdicts (unset means `5`, `0` disables it; INFRA never counts) |

The values in force: `gh variable list --org opencharly`. No model catalog is embedded.

### Swap the model backend

The engine speaks one OpenAI-compatible chat-completions protocol with Bearer auth, so any endpoint
that does serves the gate, and no code names a provider. It sends a request parameter only when its
variable is set.

| Backend | `AI_REVIEW_PROVIDER` | `AI_REVIEW_BASE_URL` | `AI_REVIEW_MODEL` | Request parameters |
|---|---|---|---|---|
| Ollama Cloud | `ollama-cloud` | `https://ollama.com/v1` | `deepseek-v4.1-flash:1214` | `AI_REVIEW_MAX_TOKENS` `393216`, `AI_REVIEW_TEMPERATURE` `1.0`, `AI_REVIEW_TOP_P` `0.95`, `AI_REVIEW_FREQUENCY_PENALTY` `0.5`, `AI_REVIEW_PRESENCE_PENALTY` `1.0`, `AI_REVIEW_REASONING_EFFORT` `low` |
| Anthropic | `anthropic` | `https://api.anthropic.com/v1/` | `claude-sonnet-5-5` | `AI_REVIEW_MAX_TOKENS` `128000`, `AI_REVIEW_TEMPERATURE` `1.0`, `AI_REVIEW_REASONING_EFFORT` `low` (this endpoint ignores it); `AI_REVIEW_TOP_P` and both penalties unset |

1. Set the key from stdin: `gh secret set AI_REVIEW_API_KEY --org opencharly --visibility all`.
2. Set every variable of the row, the first three first:
   `gh variable set <NAME> --org opencharly --visibility all --body <value>`.
3. Delete every request parameter the row does not list:
   `gh variable delete <NAME> --org opencharly`.
4. A variable of the same name on a repository overrides the org's there; remove or update it too.

The next run uses the result: its log prints the parameters on the engine's `request —` line, and its
verdict's `Model:` names the provider and the model. A review that starts between the first command and
the last can end without a verdict: re-run it with the REST command above.

### The engine's version

plugin-review is welded into the charly release. The gate runs the **latest published charly
release**, resolved per run from the release API
(`GET /repos/opencharly/charly/releases/latest`); every review logs `engine_source=latest` and
the resolved tag, unless an override is set. The engine binary is always the resolved release's
digest-verified asset, installed into the job's own directory; a charly installed on the runner is
never run.
`vars.CHARLY_VERSION` is an **emergency override** only: set it
(repo-scoped, **never at org scope**) to the last-good tag when a release breaks validation,
and the run announces `engine_source=override` with the latest tag beside it. An
unresolvable latest release **fails loudly** (`exit 3`, the INCONCLUSIVE class) rather than
silently downgrading to an older engine. A run that ends without a verdict judged nothing: it says
nothing against the pull request. The override stays until the fixed release is out, also after the
pull request that needed it has merged, because every later review here would fail again. Then remove it:

```
gh variable set    CHARLY_VERSION --repo opencharly/<repo> --body <last-good-tag>
gh variable delete CHARLY_VERSION --repo opencharly/<repo>
```

`vars.CONFIG_CHARLY_VERSION` is the same kind of emergency override for the `config` check
alone (the `charly box validate` job): set it repo-scoped, **never at org scope**, when the
latest release cannot run it, and that job alone is pinned to the last release that can. Unset,
the job installs the latest release, and a release it cannot resolve fails the job loudly. The
review keeps running on the latest engine. Remove the override once a release can run
`charly box validate`:

```
gh variable set    CONFIG_CHARLY_VERSION --repo opencharly/<repo> --body <last-good-tag>
gh variable delete CONFIG_CHARLY_VERSION --repo opencharly/<repo>
```

`vars.RULES_COMMIT` is the emergency override for the rules. A review fails in its step `Give the engine
the rules` when `main` of the umbrella lacks a file or heading the validator is given, and so does the
review of the pull request that repairs it. The keeper then names the last commit of `main` that gave a
verdict; an earlier verdict's line `Rules:` holds one. The gate takes the variable only on the umbrella,
where the repair lands, and only for a commit of its `main`. Any other value fails the run. Remove it as
soon as the repair has merged:

```
gh variable set    RULES_COMMIT --repo opencharly/opencharly --body <full-commit-id>
gh variable delete RULES_COMMIT --repo opencharly/opencharly
```

The resolved release can still be unobtainable, so the gate measures the fetch and names the
class it got instead of guessing at one. `asset unreachable — <url> answered HTTP <status>`
means GitHub's download path failed to serve the asset: the engine tag and the release are both
intact, so the remedy is a **re-run**, and moving an override cannot help. `asset absent` means
the published release does not serve the asset (re-upload it, or move an override). `asset unreadable`
means the fetch answered but the bytes are not the asset — an HTML or proxy page, or a partial
body — so there is no review to read: re-upload that asset and re-run, and if the body is an HTML
or proxy page the run's egress is intercepted, which is the keeper's (the runner's network path,
not the release). A tag with no published release keeps the older `engine pin unresolvable` class. Measured 2026-11-09:
the download path answers **504** with a 92-byte gateway page for individual assets while
the release API reports every asset `uploaded` at its full size — so the API cannot see the
condition at all, and only a real fetch can. The same bytes answer over the API asset route
(`GET /repos/opencharly/charly/releases/assets/<id>` with `Accept: application/octet-stream`);
the gate deliberately does NOT fall back to that route, because a silent second fetch would
hide the class instead of naming it (C5). It is the keeper's diagnostic when the path is
down.

## What the review can and cannot do

The model reads the pull request in one call: the description, the full diff, the commits and the
threads, together with the rules from the umbrella's `main` and the repository's own `AGENTS.md` from
its default branch. It has no tools and no shell. It derives what it can from those texts and checks
the author's pasted evidence for consistency; it cannot re-run a bed, a generator or a linter, and it
says so. On a pull request and in the queue, the deterministic jobs judge the
head merged into its base: the lint, by the base's lint configuration and by the pull request's own
where that differs, and, where the repository's class plans them, the Go suite and the configuration
check. An author therefore pastes complete evidence.

## The `charly-auto-merge` App (org secrets)

The App makes the org's protected-main writes (bootstrapping `main`, syncing
forks), the validator's bot actions, and every CalVer tag: GitHub refuses
`GITHUB_TOKEN` a tag at a merge whose workflow files differ from the default
branch's current head, and a `GITHUB_TOKEN` tag fires no `push: tags` workflow.

Setup (already done org-wide):

- GitHub App `charly-auto-merge` (id 4675576), installed on `opencharly`
  with All-repositories access. It is ALSO the ruleset bypass actor, so it
  additionally needs the **`workflows: write`** permission (Repository
  permissions → Workflows: Read and write) for the org cutover's dispatcher
  deletions (`.github/workflows/*`), on top of `contents: write`.
- Org secrets `CHARLY_AUTO_MERGE_APP_ID` + `CHARLY_AUTO_MERGE_PRIVATE_KEY`.

## Issue-label taxonomy

Every issue in the org carries **exactly one `category:`, one `type:` and one `basis:`**
from the closed sets in `labels/taxonomy.json`, and **any number of optional `requires:`
values** when the fresh proof needs a specific environment. The same labels exist in every
non-archived repo; the required axes and `requires` are generic (their tests name no
product repository), and there is **no fallback value**: an issue that cannot be decided is
improved or split.

| Axis | Values |
|---|---|
| `category` | runtime, delivery, verification, experience, governance, hygiene |
| `type` | fix, repo, feat, decision, spec, docs, chore |
| `basis` | rulebook, outdated, behavior, request, debt |
| `requires` | none, amd64, arm64, gpu-nvidia, gpu-amd, gpu-intel, kvm, vm, kubernetes, local, rootful, podman, docker, containerd, libvirt, qemu, krun, distro-<id> (13) |
| `hive` | area: charly, verify, platform, deploy, services, desktop, ai, devtools; target: the 13 `#Distros` ids, the engines podman/docker/containerd, the VM backends libvirt/qemu/krun, the substrates pod/vm/kubernetes/local/kindcluster/kubevirt/firecracker |
| `rule` | c0–c12, u1–u5, s1–s4, l1–l3 |
| `design` | d-<area>, one per requirement area of `DESIGN.md` |
| `origin` | regression, block, automation, person, session |

`requires` is one of the **optional, multi-valued** axes: the test environment a fresh C11
proof needs — hardware, substrate, container engine or VM backend, or a host distro. Absence
declares no special environment; `requires:none` is an explicit "checked, needs nothing"
value and is never mandatory. Its values are the shipped schema's own words: `gpu`
nvidia/amd/intel, `device` kvm, `platform` amd64/arm64, `substrate` vm/kubernetes/local,
`privilege` rootful, the engines podman/docker/containerd, the VM backends
libvirt/qemu/krun (libkrun is spelled `krun`), and the closed `#DistroID` vocabulary as
`distro-<id>`. A multi-valued axis takes every selected form answer: `audit --apply` adds
all of them in one edit, and `apply --replace-axis` refuses it.

Four more axes are optional, so no tool requires them; the rulebook decides when a value is
owed. A value that depends on the remedy is decided twice: at filing from the issue alone, and
again by whoever posts the issue's `PLAN`, from the remedy it names. `hive` (multi-valued) names the hives the work
belongs to: one area hive, read from the org map's section of the issue's repository at filing
and of the remedy's repository from the `PLAN` on, plus any distro, backend or substrate hive the
work is specific to, in the shipped schema's own words (the hive model is the umbrella's
`HIVE.md`). `rule` (multi-valued) names the rulebook ids the issue names as violated, and from
the `PLAN` on also those whose obligation the remedy changes; `design` (multi-valued) names the
`DESIGN.md` areas the issue is about; `origin` (single-valued) says how the issue came to be filed. A form
states an optional single-valued axis as "at most one".

`category` is the capability the remedy changes, `type` is the remedy, and `basis` is what
the issue is measured against — so a label combination such as `basis:behavior type:fix` or
`basis:outdated` is an exact, queryable work order. The bare value sets are disjoint: no
value names two axes, except on a pair of axes that declares `shares_values_with`. `hive`
declares it for `requires`, because both name the same closed schema word in two roles —
`hive:podman` is the work, `requires:podman` the proof's host — and every query names the
full `axis:value`. A DESIGN-cited live defect is `basis:behavior`, a deliberate DESIGN
amendment is `basis:request`, and design debt/DESIGN gaps are `basis:debt`; the D-id is
named in the issue's text.

A value's test is its label's `test` in `taxonomy.json`. Where the label names a `shared_test`, its
test is that entry of `shared_tests` read together with the label's own `test`. For a `category:`,
`type:` or `basis:` label the own `test` is a full test, and a case that the shared test settles is
settled, whatever the own `test` says. For every other label with a shared test it holds only the
label's own facts: for a shared test that says `<ID>`, the id. An axis that lists `shared_tests` has
every label name one of them. `labels.sh validate` refuses a label without a test, a label that
names no shared test of its axis or whose own facts are not in their form, a shared test that no
label uses, and one text in three labels whose own `test` is a full test.
To print one axis with its shared tests:

```sh
jq -r --arg a hive '(.labels | map(select(.axis == $a))) as $l
  | (.shared_tests | to_entries[] | select(.key as $k | any($l[]; .shared_test == $k)) | "## \(.key)\n\(.value)\n"),
    ($l[] | "\(.name)\t[\(.shared_test // "own test")] \(.test)")' labels/taxonomy.json
```

The axes are declared once, in
`taxonomy.json`: sync, audit, applying a form's answers and rendering the form iterate them, so
a new axis is a taxonomy edit. What reads one axis's meaning — the proposal of each value in
`classify` and `explain`, and the field names of `audit --json` — names its axis.

`labels/category-rules.json` records the **generic** path/action evidence the
classifier uses. It contains **no repository names and no repo→category defaults**:
every category is available in every repository, and a new or future repository needs
no rule change. A new repository inherits the labels from the bootstrap/label-sync;
no per-repo label config is needed.
`scripts/labels.sh` owns sync, shards, audit, classify, apply, migrate, validate, retire,
render, sample and explain; its offline mock-`gh` test is
`scripts/labels-test.sh`. `migrate` renames a label in place, or backfills every
issue/PR carrier before deleting the old label when both names exist; `validate`
enforces the cross-axis uniqueness of bare values (a declared sharing pair excepted) and the
renames[] contract, and with `--design <DESIGN.md>` that the `design:` labels are the areas of that
file. The daily run of the label audit makes this comparison, and a difference fails it.
`.github/workflows/label-sync.yml` provisions the labels (dry-run by default), one shard of
20 repositories per job, each job with its own App token, one job at a time, so no sync outlives
its token's hour;
`.github/workflows/label-audit.yml` runs daily over every open issue: it adds the issue
form's valid answers as the labels an issue lacks, and fails on a missing-required,
doubled-single-valued, forbidden or unknown label.
An issue filed in this repository is audited when it is opened, edited or reopened. `.github/ISSUE_TEMPLATE/issue.yml`
is the org-default issue form, inherited by every repository without its own template: it asks
for HOP's issue template — the Problem statement, and the Root cause analysis, Spike and
Remedies the filer already has — then one dropdown per label axis, and applies no static labels.
The audit turns those dropdown answers into labels and then rewrites the body into HOP's
template, so a filed issue never repeats its labels and reads like one filed by an agent. The tests
in `taxonomy.json` decide between two values of a required axis; what they leave to the reader is in
the umbrella's `/charly-internals:issues` (`references/labels.md`).

## Org-wide CI runners — the label contract

The OpenCharly CI fleet is **charly-deployed and org-scoped**, and it registers two
labels:

| Label | Selected by | Notes |
|---|---|---|
| `opencharly-ubuntu` | `vars.CI_RUNNER_LABEL` (value set org-wide, visibility `all`) and the Docker jobs' `vars.CI_DOCKER_RUNNER_LABEL` | the Ubuntu + Docker pool; the one a workflow should name |
| `opencharly` | `vars.REVIEW_RUNNER_LABEL` | the review fleet (validator); also present on the Ubuntu pool |

Consequences a repo author must know:

- **A hosted label is NOT captured.** A job that says `runs-on: ubuntu-latest` runs on
  GitHub-hosted runners even though a self-hosted runner carries that label — measured:
  every `ubuntu-latest` job stayed on hosted while the fleet was idle. A repo moves to the
  fleet by naming the variable or the fleet label; nothing on the runner side can redirect
  a hosted label.
- **The variable is the no-edit path.** `runs-on: ${{ vars.CI_RUNNER_LABEL || 'opencharly' }}`
  resolves to `opencharly-ubuntu` for every repo because the org variable's visibility is
  `all`; a repo that hardcodes `ubuntu-latest` needs a one-line edit.
- **The blast radius is org-wide by design.** The fleet serves every repository in the
  org. Narrow it with a runner group and a repository selection if that trade is ever no
  longer wanted.
- **Not served:** `windows-latest`, `xcode-27` (no Windows/macOS capacity exists) and
  `blacksmith-*` (those workflows depend on Blacksmith's own actions). A job on one of
  those labels stays unsupported; it is never faked on Linux.
- **Repo-scoped instead?** A single project that should not share the fleet registers its
  own runner with `RUNNER_URL=https://github.com/<owner>/<repo>` — see
  `/charly-distros:github-runner-ubuntu`'s `charly-register-runners`.

### What runs where

| Workload | Runner | Why |
|---|---|---|
| `charly/pr-validator` | self-hosted (`vars.REVIEW_RUNNER_LABEL`) | already moved; needs only curl + the charly release |
| `tag-on-merge` (every repo) | self-hosted (`vars.CI_RUNNER_LABEL`) | GitHub Actions + bash only — moved, one edit covers every caller |
| repo CI that opts in | self-hosted (`vars.CI_RUNNER_LABEL`) | the repo's own workflows use the variable idiom |
| Windows jobs (`windows-latest`) | GitHub-hosted | no Windows capacity exists |
| macOS jobs (`xcode-27`) | GitHub-hosted | no macOS capacity exists |
| Blacksmith testboxes | GitHub-hosted / Blacksmith | the `useblacksmith/*` actions need Blacksmith's service |

**A hosted label cannot be captured by a self-hosted runner.** A job that says
`runs-on: ubuntu-latest` (or `ubuntu-22.04`/`ubuntu-24.04`) is scheduled on GitHub-hosted
runners even when a self-hosted runner carries the same label — measured: a dispatched CI
run put every `ubuntu-latest` job on hosted runners while the fleet stayed idle. Vendored
forks and repos with those literal labels need the per-workflow edit to the variable idiom;
nothing on the runner side can redirect them.

## First-party forks: the same gate, no copied caller

A fork is gated by the SAME org mechanism as every other repo: ruleset B
(`scripts/org-ruleset.sh`) targets the active forks on `~DEFAULT_BRANCH` and carries the
`workflows` rule naming this repo's required workflow, so `validate / validate` is produced
by the org's own workflow. **No `pr-validator.yml` is copied into a fork.** A surviving one
is a duplicate producer; `scripts/retire-per-repo-dispatchers.sh` (`SCOPE=forks`) deletes it.

The one per-fork file is the tag-on-merge caller: GitHub has no org-level post-merge
mechanism, so each fork carries `.github/workflows/tag-on-merge.yml`, landed by pull request.
`scripts/reconcile-tag-on-merge-callers.sh` (`SCOPE=forks`) reports each copy that is absent or
differs from the template, `.github/workflows/tag-on-merge-dispatcher.yml`; it writes nothing.

Because the `workflows` rule blocks direct pushes, a user-token `gh repo sync` fails on a
gated fork. Sync through `.github/workflows/sync-forks.yml`, which uses the charly-auto-merge
App token — the ruleset's bypass actor. It never forces; a conflict is reported.

## The org-wide required workflow (ONE config, no per-repo copy)

Branch protection AND the required validator used to be applied per repo (a branch
ruleset + a copied `.github/workflows/pr-validator.yml` dispatcher). On GitHub Team
they are now TWO organization rulesets from ONE payload builder
(`scripts/org-ruleset.sh`): ruleset A for active non-fork `main`-default repos, ruleset B
for the active forks on `~DEFAULT_BRANCH`. Both carry the `workflows` rule (naming
`org-wide-pr-validator-required.yml` here) and the branch rules (strict required
`validate / validate`, no force-push/deletion/create). Cutover order: retire the per-repo
validator stubs for `scope=targets` and `scope=forks`, then
`scripts/org-ruleset.sh apply`, then `scripts/org-ruleset.sh verify`.
