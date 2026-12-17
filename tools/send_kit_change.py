#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 Mark Lucovsky
"""Send a change to the kit repo as a pull request the other side can process.

The kit repo (private, `marklucovsky/blasterai-kits`) receives two kinds of
pull request (docs/design-malawi-launch.md, "Two kinds of pull request"):
reviews, sent by the review page, and **changes, sent by this tool**. A change
is new content for a kit or a look (a spec edit, a drawing round, labels,
sounds) plus a machine-readable manifest, `changes/<slug>.json`, which the
kit repo's workflows read: what kind of change it is, what it affects, which
app commit it came from, and what it cost.

    python3 tools/send_kit_change.py --kits ~/src/blasterai-kits change.json
    python3 tools/send_kit_change.py --kits K change.json --push     # asks first
    python3 tools/send_kit_change.py --kits K --batch backfill.json --local-merge
    python3 tools/send_kit_change.py --self-test

A change spec (one JSON object; a batch is a list of them):

    {"slug": "2026-12-04-probe-round-2",        # branch change/<slug>, file changes/<slug>.json
     "kind": "look-spec|round|labels|sounds|kit|tooling",
     "title": "Probe round 2: varied prints, a frozen reference pack",
     "summary": "...", "date": "2026-12-04T04:10:00Z", "appCommit": "d47cd0c4",
     "copy":   [{"from": "git:<commit>:<path>" | "<path in the app repo>" | "/abs/path",
                 "to": "<path in the kit repo>", "only": ["mom", "dress"],   # only: file stems
                 "merge": true}],                  # add to the folder instead of replacing it
     "write":  [{"to": "looks/MW/look.json", "json": {...}} | {"to": "...", "text": "..."}],
     "remove": ["<path in the kit repo>"],
     # anything else is carried into the manifest as is:
     "prompt": {...}, "model": "...", "cost": 0.86, "tiles": 16,
     "lessons": ["..."], "missing": ["..."], "affects": ["picture:*"]}

`copy` from `git:<commit>:<path>` takes the file or folder as it was at that
commit of the app repo, so a replayed history carries what was true then, not
what is true now. A folder copy replaces the destination folder, unless
`merge` is set.

Commits carry the change's `date` as author and committer date. A push and
`gh pr create` happen only with `--push`, and ask first unless `--yes`.
`--local-merge` merges each change into the base branch locally (no remote),
for dry runs of a batch. `--merge` (with `--push`) merges the pull request
on GitHub after opening it; it is for the backfill, approved as a whole.

Standard library only.
"""
from __future__ import annotations

import argparse
import json
import os
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

APP = Path(__file__).resolve().parent.parent
KINDS = ("look-spec", "round", "labels", "sounds", "kit", "tooling")
MARK = "<!-- kit-change -->"
OPS = ("copy", "write", "remove")


def run(args, cwd=None, env=None, capture=True):
    r = subprocess.run(args, cwd=cwd, env=env, text=True,
                       capture_output=capture)
    if r.returncode:
        raise SystemExit(f"failed: {' '.join(map(str, args))}\n{r.stderr or r.stdout}")
    return (r.stdout or "").strip()


def git(kits, *args, env=None):
    return run(["git", "-C", str(kits), *args], env=env)


def validate(spec):
    errors = []
    for field in ("slug", "kind", "title", "date"):
        if not spec.get(field):
            errors.append(f"missing {field}")
    if spec.get("kind") and spec["kind"] not in KINDS:
        errors.append(f"kind must be one of {', '.join(KINDS)}")
    slug = spec.get("slug", "")
    if slug and (not all(c.isalnum() or c in "-." for c in slug) or slug.startswith(".")):
        errors.append("slug: letters, digits, '-' and '.' only")
    for op in spec.get("copy", []):
        if not op.get("from") or not op.get("to"):
            errors.append(f"copy needs from and to: {op}")
    for op in spec.get("write", []):
        if not op.get("to") or ("json" not in op and "text" not in op):
            errors.append(f"write needs to and json or text: {op}")
    for p in [*(o.get("to", "") for o in spec.get("copy", []) + spec.get("write", [])),
              *spec.get("remove", [])]:
        if p.startswith("/") or ".." in Path(p).parts or Path(p).parts[:1] == (".git",):
            errors.append(f"path outside the kit repo: {p}")
    return errors


def manifest(spec):
    m = {k: v for k, v in spec.items() if k not in OPS}
    m["files"] = sorted({*(o["to"] for o in spec.get("copy", []) + spec.get("write", [])),
                         *spec.get("remove", [])})
    return m


def _stem_ok(name, only):
    return only is None or Path(name).stem in only


def copy_in(op, kits, app=APP):
    src, dst, only = op["from"], kits / op["to"], op.get("only")
    if src.startswith("git:"):
        _, commit, path = src.split(":", 2)
        listing = run(["git", "-C", str(app), "ls-tree", "-r", "--name-only", commit, "--", path])
        if not listing:
            raise SystemExit(f"nothing at {src}")
        names = listing.splitlines()
        single = names == [path]
        if not single and dst.exists() and not op.get("merge"):
            shutil.rmtree(dst)
        for name in names:
            rel = Path(name).relative_to(path) if not single else Path()
            if not single and not _stem_ok(name, only):
                continue
            out = dst / rel if not single else dst
            out.parent.mkdir(parents=True, exist_ok=True)
            data = subprocess.run(["git", "-C", str(app), "show", f"{commit}:{name}"],
                                  capture_output=True, check=True).stdout
            out.write_bytes(data)
        return
    p = Path(src)
    p = p if p.is_absolute() else app / p
    if p.is_dir():
        if dst.exists() and not op.get("merge"):
            shutil.rmtree(dst)
        dst.mkdir(parents=True, exist_ok=True)
        for f in sorted(p.rglob("*")):
            if f.is_file() and _stem_ok(f.name, only) and f.name != ".DS_Store":
                out = dst / f.relative_to(p)
                out.parent.mkdir(parents=True, exist_ok=True)
                shutil.copy2(f, out)
    elif p.is_file():
        dst.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(p, dst)
    else:
        raise SystemExit(f"nothing at {src}")


def apply(spec, kits, app=APP):
    for op in spec.get("copy", []):
        copy_in(op, kits, app)
    for op in spec.get("write", []):
        out = kits / op["to"]
        out.parent.mkdir(parents=True, exist_ok=True)
        if "json" in op:
            out.write_text(json.dumps(op["json"], ensure_ascii=False, indent=2) + "\n")
        else:
            out.write_text(op["text"])
    for rel in spec.get("remove", []):
        p = kits / rel
        if p.is_dir():
            shutil.rmtree(p)
        elif p.exists():
            p.unlink()
    out = kits / "changes" / f"{spec['slug']}.json"
    out.parent.mkdir(parents=True, exist_ok=True)
    out.write_text(json.dumps(manifest(spec), ensure_ascii=False, indent=2) + "\n")


def body(spec):
    m = manifest(spec)
    lines = [spec.get("summary", "").strip(), ""]
    if spec.get("appCommit"):
        lines.append(f"From app commit `{spec['appCommit']}`, {spec['date']}.")
    for label, field in (("Lessons", "lessons"), ("Not recovered", "missing")):
        if spec.get(field):
            lines += ["", f"**{label}**", *[f"- {x}" for x in spec[field]]]
    lines += ["", MARK, "```json", json.dumps(m, ensure_ascii=False, indent=2), "```", ""]
    return "\n".join(lines)


def dated_env(date):
    env = dict(os.environ)
    env["GIT_AUTHOR_DATE"] = env["GIT_COMMITTER_DATE"] = date
    return env


def send(spec, kits, base="main", push=False, yes=False, merge=False,
         local_merge=False, app=APP, ask=input):
    errors = validate(spec)
    if errors:
        raise SystemExit(f"{spec.get('slug', '?')}: " + "; ".join(errors))
    if git(kits, "status", "--porcelain"):
        raise SystemExit(f"{kits} has uncommitted changes")
    branch = f"change/{spec['slug']}"
    has_base = bool(run(["git", "-C", str(kits), "branch", "--list", base]))
    if has_base:
        git(kits, "checkout", "-q", base)
        git(kits, "checkout", "-q", "-B", branch)
    else:  # an empty repo: the first change starts the base branch's history
        git(kits, "checkout", "-q", "--orphan", branch)
    apply(spec, kits, app)
    git(kits, "add", "-A")
    if not git(kits, "status", "--porcelain", "--", ".", ":!changes"):  # the manifest alone is no change
        git(kits, "reset", "-q", "--hard")
        git(kits, "clean", "-qfd")
        if has_base:
            git(kits, "checkout", "-q", base)
            git(kits, "branch", "-q", "-D", branch)
        raise SystemExit(f"{spec['slug']}: no changes")
    env = dated_env(spec["date"])
    git(kits, "commit", "-q", "-m", f"{spec['title']}\n\n{spec.get('summary', '').strip()}",
        env=env)
    print(f"{branch}: committed ({spec['kind']}, {spec['date']})")
    if local_merge:
        if has_base:
            git(kits, "checkout", "-q", base)
            git(kits, "merge", "-q", "--no-ff", "-m",
                f"Merge {branch}: {spec['title']}", branch, env=env)
        else:
            git(kits, "checkout", "-q", "-b", base)  # the first change starts the base branch
        print(f"  merged into {base} locally")
    if push:
        if not yes and ask(f"Push {branch} and open a pull request? [y/N] ").strip().lower() != "y":
            print("  not pushed")
            return
        if not has_base:
            git(kits, "push", "-q", "-u", "origin", f"{branch}:{base}")
            git(kits, "checkout", "-q", "-B", base, f"origin/{base}")
            git(kits, "branch", "-q", "-D", branch)
            print(f"  pushed as the first commit of {base} (an empty repo has nothing to open a PR against)")
            return
        git(kits, "push", "-q", "-u", "origin", branch)
        url = run(["gh", "pr", "create", "--repo", origin_repo(kits), "--base", base,
                   "--head", branch, "--title", spec["title"], "--body", body(spec)])
        print(f"  {url}")
        if merge:
            run(["gh", "pr", "merge", url, "--merge", "--subject",
                 f"Merge {branch}: {spec['title']}"])
            git(kits, "checkout", "-q", base)
            git(kits, "pull", "-q", "--ff-only", "origin", base)
            git(kits, "push", "-q", "origin", "--delete", branch)   # merged: its PR keeps the record
            git(kits, "branch", "-q", "-D", branch)
            print("  merged")


def check(kits):
    """Every `changes/*.json` is a valid manifest named for its slug."""
    bad = 0
    for path in sorted((kits / "changes").glob("*.json")):
        try:
            m = json.loads(path.read_text())
        except ValueError as e:
            print(f"{path.name}: not JSON ({e})"); bad += 1; continue
        errors = validate(m) + ([] if m.get("slug") == path.stem else [f"slug is not {path.stem}"])
        for e in errors:
            print(f"{path.name}: {e}")
        bad += bool(errors)
    print(f"changes: {'ok' if not bad else f'{bad} bad'}")
    return 1 if bad else 0


def origin_repo(kits):
    url = git(kits, "remote", "get-url", "origin")
    tail = url.split("github.com")[-1].lstrip(":/")
    return tail[:-4] if tail.endswith(".git") else tail


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("spec", nargs="?", help="a change spec (JSON)")
    ap.add_argument("--kits", type=Path, help="a checkout of the kit repo")
    ap.add_argument("--batch", type=Path, help="a JSON list of change specs, sent in order")
    ap.add_argument("--base", default="main")
    ap.add_argument("--push", action="store_true", help="push and open a pull request (asks first)")
    ap.add_argument("--yes", action="store_true", help="don't ask before pushing")
    ap.add_argument("--merge", action="store_true", help="with --push: merge each pull request")
    ap.add_argument("--local-merge", action="store_true", help="merge into the base branch locally")
    ap.add_argument("--check", type=Path, metavar="KITS",
                    help="check every change manifest in a kit repo checkout (its CI runs this)")
    ap.add_argument("--self-test", action="store_true")
    args = ap.parse_args(argv)
    if args.self_test:
        return self_test()
    if args.check:
        return check(args.check)
    if not args.kits or not (args.spec or args.batch):
        ap.error("--kits and a spec (or --batch) are required")
    specs = json.loads((args.batch or Path(args.spec)).read_text())
    specs = specs if isinstance(specs, list) else [specs]
    for spec in specs:
        send(spec, args.kits, base=args.base, push=args.push, yes=args.yes,
             merge=args.merge, local_merge=args.local_merge)
    return 0


def self_test():
    with tempfile.TemporaryDirectory() as tmp:
        tmp = Path(tmp)
        app, kits = tmp / "app", tmp / "kits"
        for d in (app, kits):
            d.mkdir()
            run(["git", "init", "-q", "-b", "main", str(d)])
            git(d, "config", "user.email", "t@example.com")
            git(d, "config", "user.name", "T")
        # The app repo at two commits: art that changed between them.
        (app / "art").mkdir()
        (app / "art" / "mom.heic").write_bytes(b"mom-1")
        (app / "art" / "dress.heic").write_bytes(b"dress-1")
        git(app, "add", "-A"); git(app, "commit", "-q", "-m", "one")
        first = git(app, "rev-parse", "--short", "HEAD")
        (app / "art" / "mom.heic").write_bytes(b"mom-2")
        git(app, "add", "-A"); git(app, "commit", "-q", "-m", "two")

        assert validate({"slug": "x y", "kind": "nope", "title": "t", "date": "d",
                         "copy": [{"from": "a", "to": "../out"}]}) == [
            "kind must be one of look-spec, round, labels, sounds, kit, tooling",
            "slug: letters, digits, '-' and '.' only",
            "path outside the kit repo: ../out"]

        spec1 = {"slug": "2026-12-03-spec-v1", "kind": "look-spec", "title": "Spec v1",
                 "summary": "The outsider's guess.", "date": "2026-12-03T22:00:00Z",
                 "appCommit": first,
                 "write": [{"to": "looks/MW/look.json", "json": {"version": 1}}],
                 "copy": [{"from": f"git:{first}:art", "to": "looks/MW/probes/round-1",
                           "only": ["mom"]}],
                 "missing": ["round 1 single tiles"]}
        spec2 = {"slug": "2026-12-04-round-2", "kind": "round", "title": "Round 2",
                 "date": "2026-12-04T04:00:00Z", "cost": 0.86,
                 "copy": [{"from": "art", "to": "kits/ny-MW/art"}],
                 "remove": ["looks/MW/probes/round-1/mom.heic"]}
        send(spec1, kits, local_merge=True, app=app)
        send(spec2, kits, local_merge=True, app=app)
        merge_spec = {"slug": "2026-12-04-merge", "kind": "round", "title": "Merge", "date": "2026-12-04T05:00:00Z",
                      "copy": [{"from": f"git:{first}:art", "to": "kits/ny-MW/art", "only": ["mom"], "merge": True}]}
        send(merge_spec, kits, local_merge=True, app=app)
        assert (kits / "kits/ny-MW/art/mom.heic").read_bytes() == b"mom-1"
        assert (kits / "kits/ny-MW/art/dress.heic").exists(), "merge keeps what is there"
        assert git(kits, "rev-parse", "--abbrev-ref", "HEAD") == "main"
        assert not (kits / "looks/MW/probes/round-1/mom.heic").exists()
        assert git(kits, "show", f"change/{spec1['slug']}:looks/MW/probes/round-1/mom.heic") == "mom-1"
        assert git(kits, "ls-tree", "--name-only", f"change/{spec1['slug']}",
                   "looks/MW/probes/round-1/") == "looks/MW/probes/round-1/mom.heic"  # only:
        m = json.loads((kits / "changes" / f"{spec1['slug']}.json").read_text())
        assert m["kind"] == "look-spec" and "copy" not in m and m["missing"]
        assert m["files"] == ["looks/MW/look.json", "looks/MW/probes/round-1"]
        dates = git(kits, "log", "--format=%aI %cI %s", "main").splitlines()
        assert dates[0].startswith("2026-12-04T05:00:00") and "Merge change/2026-12-04-merge" in dates[0]
        assert dates[-1].split()[:2] == ["2026-12-03T22:00:00Z", "2026-12-03T22:00:00Z"] or \
            dates[-1].startswith("2026-12-03T22:00:00"), dates
        b = body(spec1)
        assert MARK in b and json.loads(b.split("```json", 1)[1].split("```", 1)[0])["slug"] == spec1["slug"]
        try:
            send(merge_spec | {"slug": "again"}, kits, local_merge=True, app=app)
            raise AssertionError("an empty change should be refused")
        except SystemExit as e:
            assert "no changes" in str(e)
        assert git(kits, "rev-parse", "--abbrev-ref", "HEAD") == "main"   # left clean
        assert not git(kits, "branch", "--list", "change/again")
        (kits / "stray").write_text("x")
        try:
            send(spec2 | {"slug": "dirty"}, kits, app=app)
            raise AssertionError("a dirty checkout should be refused")
        except SystemExit as e:
            assert "uncommitted" in str(e)
        assert check(kits) == 0
        (kits / "changes" / "bad.json").write_text('{"slug": "other", "kind": "round"}')
        assert check(kits) == 1
    print("send_kit_change self-test: ok")
    return 0


if __name__ == "__main__":
    sys.exit(main())
