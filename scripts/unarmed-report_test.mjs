#!/usr/bin/env node
// unarmed-report_test.mjs — the `Report an unarmed head` step runs the shipped github-script
// under a stubbed `github`/`context`/`core` and proves its posting contract (HOP.md rule 1):
//
//   * no report for this head yet  -> one createComment carrying the head's marker, no updateComment
//   * a report for this head exists -> nothing posted and nothing edited
//
// The step's `script:` is extracted from .github/workflows/pr-validator.yml, so the code under
// test is the code the workflow runs.
//
// `--print CLASS` prints the report of that class for run 4242 of o/r instead, and tests nothing
// (scripts/recovery-commands_test.sh runs the command in it).
//
// usage: node scripts/unarmed-report_test.mjs [--workflow FILE] [--print CLASS]
// exit 0 clean · 1 finding

import { mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";

const here = dirname(fileURLToPath(import.meta.url));
const argv = process.argv.slice(2);
const wfArg = argv.indexOf("--workflow");
const workflow = resolve(wfArg !== -1 ? argv[wfArg + 1] : join(here, "..", ".github", "workflows", "pr-validator.yml"));

/** The `script: |` block of the `Report an unarmed head` step, dedented. */
function extractReportScript(text) {
  const lines = text.split("\n");
  const start = lines.findIndex((l) => /^\s*- name: Report an unarmed head\s*$/.test(l));
  if (start === -1) throw new Error("the `Report an unarmed head` step was not found in " + workflow);
  let i = start + 1;
  while (i < lines.length && !/^\s*script: \|\s*$/.test(lines[i])) {
    if (/^\s*- name: /.test(lines[i])) throw new Error("the report step has no script: | block");
    i += 1;
  }
  if (i >= lines.length) throw new Error("the report step has no script: | block");
  const body = [];
  let indent = null;
  for (i += 1; i < lines.length; i += 1) {
    const line = lines[i];
    if (line.trim() === "") {
      body.push("");
      continue;
    }
    const lead = line.length - line.trimStart().length;
    if (indent === null) indent = lead;
    if (lead < indent) break;
    body.push(line.slice(indent));
  }
  return body.join("\n");
}

const HEAD = "0123456789abcdef0123456789abcdef01234567";
const MARKER = `<!-- arm-unarmed-report ${HEAD} -->`;

async function runCase(script, comments, cls = "1") {
  const dir = mkdtempSync(join(tmpdir(), "unarmed-report-"));
  try {
    const created = [];
    const updated = [];
    const logs = [];
    const github = {
      paginate: async () => comments,
      rest: {
        issues: {
          listComments: {},
          createComment: async (args) => {
            created.push(args);
          },
          updateComment: async (args) => {
            updated.push(args);
          },
        },
      },
    };
    const core = { info: (m) => logs.push(String(m)) };
    const context = { repo: { owner: "opencharly", repo: "test-repo" } };
    const env = {
      ...process.env,
      AUTHOR: "some-author",
      REVIEWED_HEAD: HEAD,
      ARM_CLASS: cls,
      ENABLE_OUTCOME: "failure",
      PR_NUMBER: "42",
      RUNNER_TEMP: dir,
      GITHUB_REPOSITORY: "o/r",
      GITHUB_RUN_ID: "4242",
    };
    const stub = join(dir, "hop-cli-stub.mjs");
    writeFileSync(
      stub,
      'import { readFileSync } from "node:fs";\nconst a = process.argv.slice(2);\nconst i = a.indexOf("--body-file");\nprocess.stdout.write(readFileSync(a[i + 1], "utf8"));\n',
    );
    env.HOP_CLI = stub;
    const AsyncFunction = Object.getPrototypeOf(async function () {}).constructor;
    const fn = new AsyncFunction("require", "process", "context", "github", "core", script);
    await fn((await import("node:module")).createRequire(import.meta.url), { env }, context, github, core);
    return { created, updated, logs };
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
}

let bad = 0;
const ok = (m) => console.log("  PASS  " + m);
const fail = (m) => {
  console.error("  FAIL  " + m);
  bad += 1;
};

const script = extractReportScript(readFileSync(workflow, "utf8"));

const printArg = argv.indexOf("--print");
if (printArg !== -1) {
  if (!/^[0-4]$/.test(argv[printArg + 1] ?? "")) {
    console.error("--print needs a class, 0 to 4");
    process.exit(2);
  }
  console.log((await runCase(script, [], argv[printArg + 1])).created[0].body);
  process.exit(0);
}

if (script.includes("updateComment")) fail("the shipped script still calls updateComment (edits a posted HOP message)");
else ok("the shipped script calls no updateComment");

const fresh = await runCase(script, []);
if (fresh.created.length === 1 && fresh.updated.length === 0 && String(fresh.created[0].body).includes(MARKER)) {
  ok("with no report on the thread: one createComment carrying the head's marker");
} else {
  fail(`with no report: created=${fresh.created.length} updated=${fresh.updated.length}, want one createComment and no edit`);
}

const again = await runCase(script, [{ id: 7, body: `an earlier report\n${MARKER}` }]);
if (again.created.length === 0 && again.updated.length === 0) {
  ok("with the head's report already on the thread: nothing posted, nothing edited");
} else {
  fail(`with the head's report present: created=${again.created.length} updated=${again.updated.length}, want none`);
}

process.exit(bad ? 1 : 0);
