#!/usr/bin/env python3
"""Which lint configuration judges each Go module of a merged tree.

Usage: lint_plan.py --tree DIR --base DIR --out FILE

DIR of --tree is the pull request merged into its base; DIR of --base holds the .golangci.* files of
that base. A module is linted by the configuration at the root, or else by the nearest one in its
directory or above. That is asked of both trees:

- The base's always counts. A module that none of them governs, as one the pull request moves, is
  linted by every configuration of the base.
- The pull request's own counts as well where it differs, so a configuration that does not load, or
  that its own code fails, does not reach the base. Where the base has none, it is the only one.

FILE gets three fields per run, each ended by a NUL because a path may hold any other character:
`own` or `base`, the module's directory, the configuration. The own ones of a module come first.
Nothing in either tree is written. Exits 1 when a directory cannot be read.
"""
import argparse
import filecmp
import os
import sys

NAMES = (".golangci.yml", ".golangci.yaml", ".golangci.toml", ".golangci.json")


def refuse(error):
    raise error


def walk(root):
    for directory, dirs, files in os.walk(root, onerror=refuse):
        dirs[:] = sorted(d for d in dirs if d != ".git")
        yield os.path.relpath(directory, root), files


def configs(root):
    """The configuration of each directory that has one, by golangci-lint's order of names."""
    found = {}
    for directory, files in walk(root):
        names = [n for n in NAMES if n in files]
        if names:
            found[directory] = os.path.normpath(os.path.join(root, directory, names[0]))
    return found


def governing(found, module):
    if "." in found:
        return found["."]
    while module and module not in found:
        module = os.path.dirname(module)
    return found.get(module)


def plan(tree, base):
    of_base, of_tree = configs(base), configs(tree)
    for module in [d for d, files in walk(tree) if "go.mod" in files]:
        nearest = governing(of_base, module)
        judges = [nearest] if nearest else list(of_base.values())
        own = governing(of_tree, module)
        if own and not any(filecmp.cmp(own, judge, shallow=False) for judge in judges):
            yield "own", module, own
        for judge in judges:
            yield "base", module, judge


def main():
    parser = argparse.ArgumentParser()
    for name in ("--tree", "--base", "--out"):
        parser.add_argument(name, required=True)
    args = parser.parse_args()
    args.tree, args.base = os.path.abspath(args.tree), os.path.abspath(args.base)
    runs = list(plan(args.tree, args.base))
    with open(args.out, "wb") as out:
        for whose, module, config in runs:
            for field in (whose, os.path.normpath(os.path.join(args.tree, module)), config):
                out.write(os.fsencode(field) + b"\0")
            print(f"{module!r}: {whose} configuration {config!r}")
    if not runs:
        print("no Go module under a declared golangci-lint configuration: the declared lint is skipped")


if __name__ == "__main__":
    sys.exit(main())
