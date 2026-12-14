#!/usr/bin/env python3
"""The checks one repository's pull request runs, from ci/classes.yml and its tree.

Usage: plan.py --classes ci/classes.yml --tree DIR --repo NAME [--fork]

Prints GitHub step outputs: go=<JSON list of module directories>, config=<true|false>,
task=<true|false> (charly.yml declares a `ci` task), submodules=<paths> (the submodules
charly.yml imports by local path, which the config check fetches), class=<name>. Exits 1
when the repository matches no class.
"""
import argparse
import json
import os
import sys

import yaml


def class_of(classes, repo, fork):
    if fork:
        return "fork", classes["fork"]["checks"]
    for named in classes["named"]:
        if repo in named["repositories"]:
            return named["name"], named["checks"]
    matches = [c for c in classes["classes"] if any(repo.startswith(p) for p in c["prefixes"])]
    if len(matches) != 1:
        sys.exit(f"{repo} matches {len(matches)} classes of ci/classes.yml; name it by its class prefix")
    return matches[0]["name"], matches[0]["checks"]


def modules(tree):
    found = []
    for root, dirs, files in os.walk(tree):
        dirs[:] = [d for d in dirs if d not in (".git", "testdata")]
        if "go.mod" in files:
            found.append(os.path.relpath(root, tree))
    return sorted(found)


def has_ci_task(manifest):
    with open(manifest, encoding="utf-8") as handle:
        for document in yaml.safe_load_all(handle):
            node = (document or {}).get("ci")
            if isinstance(node, dict) and "task" in node:
                return True
    return False


def imported_submodules(tree, manifest):
    declared = []
    gitmodules = os.path.join(tree, ".gitmodules")
    if os.path.isfile(gitmodules):
        with open(gitmodules, encoding="utf-8") as handle:
            declared = [line.split("=", 1)[1].strip() for line in handle if line.split("=", 1)[0].strip() == "path"]
    with open(manifest, encoding="utf-8") as handle:
        imports = [entry for document in yaml.safe_load_all(handle) for entry in (document or {}).get("import") or []]
    wanted = set()
    for entry in imports:
        for target in entry.values() if isinstance(entry, dict) else [entry]:
            if isinstance(target, str) and target.startswith("./"):
                path = os.path.normpath(target)
                wanted.update(d for d in declared if path == d or path.startswith(d + "/"))
    return sorted(wanted)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--classes", required=True)
    parser.add_argument("--tree", required=True)
    parser.add_argument("--repo", required=True)
    parser.add_argument("--fork", action="store_true")
    args = parser.parse_args()
    with open(args.classes, encoding="utf-8") as handle:
        classes = yaml.safe_load(handle)
    name, checks = class_of(classes, args.repo, args.fork)
    manifest = os.path.join(args.tree, "charly.yml")
    config = "config" in checks and os.path.isfile(manifest)
    print(f"class={name}")
    print("go=" + json.dumps(modules(args.tree) if "go" in checks else []))
    print(f"config={'true' if config else 'false'}")
    print(f"task={'true' if config and has_ci_task(manifest) else 'false'}")
    print("submodules=" + " ".join(imported_submodules(args.tree, manifest) if config else []))


if __name__ == "__main__":
    main()
