## PR

From: your-slug

<!-- Your slug: a description is a HOP `PR` message (the umbrella's HOP.md section 2), and one whose `From:` is still `your-slug` is not a HOP message. -->

## Issue
Closes <issue>.
<!-- `Implements <issue>` for one share of a PLAN that spans several pull requests. The validator reads the issue's thread from this line. -->

## Problem statement
<!-- What happened before this change, and what should happen instead, in brief. For a feature: what is missing today. -->
- Observed behaviour:
- Expected behaviour:
- Impact: <!-- who or what is affected, and how badly -->

## Root cause analysis
<!-- Why it happened, in brief, as the issue's RCA found it. The full evidence stays on the issue. -->

## Spike
<!-- The SPIKE the PLAN relies on, and its result, in brief. The first line begins with `Supports`. -->

## Changes
<!-- Every file and behaviour the diff touches. -->
- Breaking change: <!-- under a `!` subject: what breaks for a consumer, and how a consumer recovers; delete the line otherwise -->

## Verification
- Gate: <!-- the change-class gate (/charly-check:check) -->
- Changed path ran live: <!-- yes / no, and which output below shows it -->

```
<!-- the commands, with their output and exit codes -->
```

## Rulebook compliance
<!-- One line per rule: HOW it holds, or `N/A — <reason>`. -->
- C0 —
- C1 —
- C2 —
- C3 —
- C4 —
- C5 —
- C6 —
- C7 —
- C8 —
- C9 —
- C10 —
- C11 —
- C12 —

### Plan conformance
<!-- One row per planned change with the DESIGN requirement it satisfies, or one line: `No DESIGN-governed surface — <reason>`. -->

## Change classification
- Change class: <!-- docs | candy/box config | Go | hook/workflow | cross-repo (name the landing order) -->

## Filed issues
<!-- Each issue C1 filed: `<owner>/<repo>#<n> — <one line>`, with its category:, type: and basis: labels. Delete the section when C1 filed nothing. -->

---

All comments on this pull request should use [HOP](https://github.com/opencharly/opencharly/blob/main/HOP.md).

<!-- An agent ends the description with its trailer block (HOP.md section 9) as its footer; `node scripts/gh/cli.ts build PR --body-file <sections>` writes the whole description, and `Confidence:` is the tier its proof earns. -->
