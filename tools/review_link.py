#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 Mark Lucovsky
"""Give someone a review link to a kit, list who has one, take one back.

    python3 tools/review_link.py add "Amara" --kits ny-MW
    python3 tools/review_link.py add "Mark"                 # every kit
    python3 tools/review_link.py list [--links]
    python3 tools/review_link.py revoke "Amara"
    python3 tools/review_link.py check "Amara"              # does the live site know the link?
    python3 tools/review_link.py link "Amara" [--copy]      # check, then the link (or to the clipboard)
    python3 tools/review_link.py link "Amara" --kits-site ny-MW   # the same key, to the kit's own site
    python3 tools/review_link.py import < tokens.json       # once: the links given so far
    python3 tools/review_link.py push                       # send the list again
    python3 tools/review_link.py --self-test

A link is https://review.blasterai.app/<kit>/#t=<token>. The same key opens a
released kit's own site, https://kits.blasterai.app/<kit>/#t=<token> (Talk and
Print): `--kits-site <kit>` on `add` and `link` gives that link instead. The site maps a token
to a person through the Cloudflare Pages secret REVIEW_TOKENS on the project
blasterai-review: {"<token>": "Mark"} opens every kit, {"<token>": {"name":
"Amara", "kits": ["ny-MW"]}} only those kits (review/functions/api/submit.js).

A secret can't be read back, so the list lives here, in a private file on
Mark's Mac: ~/.config/blasterai/review-links.json (mode 600; --store to move
it). Every change rewrites the whole secret from that file and redeploys the
site, because a Pages secret takes effect only on the next deployment.

Run by Mark, on his own logins: wrangler (`npx wrangler@4.131.1 login`, the
Cloudflare account that owns blasterai-review) and gh (the deploy is the kit
repo's main.yml, run by hand). Tokens are printed only by `add` and by
`list --links`; nothing here commits or logs them.

THE FIRST TIME. The links given before this tool are in the secret but not in
the file. Either import them (`import` reads the JSON the secret holds, from
standard input: paste it in the terminal, never into a chat), or start fresh:
`add` everyone again and send the new links. The first push replaces the
secret, so any link not in the file stops working; `push` asks first.
"""

import argparse
import json
import os
import secrets
import subprocess
import sys
import tempfile
from datetime import date
from pathlib import Path

SITE = "https://review.blasterai.app"
KITS_SITE = "https://kits.blasterai.app"
PROJECT = "blasterai-review"
KITS_REPO = "marklucovsky/blasterai-kits"
WRANGLER = ["npx", "--yes", "wrangler@4.131.1"]
STORE = Path.home() / ".config" / "blasterai" / "review-links.json"


# ---- The list ----

def load(store):
    """{token: {"name", "kits"?, "added"?}}"""
    if not store.exists():
        return {}
    return json.loads(store.read_text())


def save(store, links):
    store.parent.mkdir(parents=True, exist_ok=True)
    tmp = store.with_suffix(".tmp")
    tmp.write_text(json.dumps(links, indent=1, sort_keys=True, ensure_ascii=False) + "\n")
    os.chmod(tmp, 0o600)
    tmp.replace(store)


def secret_value(links):
    """The JSON the site reads: a name alone for every kit, {name, kits} for some."""
    out = {}
    for token, v in links.items():
        out[token] = {"name": v["name"], "kits": v["kits"]} if v.get("kits") else v["name"]
    return json.dumps(out, sort_keys=True, ensure_ascii=False, separators=(",", ":"))


def from_secret(text):
    """The secret's JSON → the list's entries (no dates: not known)."""
    raw = json.loads(text)
    out = {}
    for token, v in raw.items():
        if isinstance(v, str):
            out[token] = {"name": v}
        elif isinstance(v, dict) and isinstance(v.get("name"), str):
            out[token] = {"name": v["name"], **({"kits": list(v["kits"])} if v.get("kits") else {})}
        else:
            raise ValueError(f"entry for a token is neither a name nor {{name, kits}}: {v!r}")
    return out


def by_name(links, name):
    return [t for t, v in links.items() if v["name"].casefold() == name.casefold()]


def link(token, kits, kits_site=None):
    """The review link; with `kits_site`, the link to that kit's own site."""
    if kits_site:
        if kits and kits_site not in kits:
            raise SystemExit(f"This link is for {', '.join(kits)}, not {kits_site}.")
        return f"{KITS_SITE}/{kits_site}/#t={token}"
    path = f"/{kits[0]}/" if kits and len(kits) == 1 else "/"
    return f"{SITE}{path}#t={token}"


# ---- Cloudflare and the deploy ----

def run(cmd, stdin=None):
    return subprocess.run(cmd, input=stdin, text=True, capture_output=True)


def push(links, runner=run, deploy=True):
    """Rewrite the secret from the list, then redeploy so the site reads it.
    Both environments: the site is production, each review PR's preview is
    preview (it picks the list up on that PR's next run)."""
    for env in ("production", "preview"):
        r = runner(WRANGLER + ["pages", "secret", "put", "REVIEW_TOKENS", "--project-name", PROJECT, "--env", env],
                   stdin=secret_value(links))
        if r.returncode:
            raise SystemExit(f"wrangler could not set the {env} secret:\n{r.stderr.strip() or r.stdout.strip()}\n"
                             f"(logged in? npx wrangler@4.131.1 login)")
    print(f"REVIEW_TOKENS set on {PROJECT} (production and preview): {len(links)} link{'s' if len(links) != 1 else ''}.")
    if not deploy:
        print("Not redeployed: the site keeps the old list until the next deploy.")
        return
    r = runner(["gh", "workflow", "run", "main.yml", "-R", KITS_REPO])
    if r.returncode:
        raise SystemExit(f"Could not start the deploy:\n{r.stderr.strip()}\n"
                         f"Run main.yml in {KITS_REPO} by hand (Actions › main › Run workflow).")
    print(f"Deploy started ({KITS_REPO} main.yml): the change is live in a few minutes. "
          f"`check <name>` tells you when.")


def check(token, runner=run):
    """What the live site says about a token: its name, or None when refused.
    curl, for the system's certificates; the token goes on standard input,
    never on a command line."""
    r = runner(["curl", "-sS", "-X", "POST", f"{SITE}/api/me", "-H", "content-type: application/json",
                "--data-binary", "@-", "-w", "\n%{http_code}", "--max-time", "20"],
               stdin=json.dumps({"token": token}))
    body, _, code = (r.stdout or "").rpartition("\n")
    if r.returncode or code not in ("200", "403"):
        raise SystemExit(f"Could not ask the site ({code or r.stderr.strip()}).")
    return json.loads(body).get("name") if code == "200" else None


# ---- Commands ----

def cmd_add(args, links, store, runner):
    if by_name(links, args.name) and not args.another:
        raise SystemExit(f"{args.name} has a link already. `revoke` it first, or --another for a second one.")
    kits = [k.strip() for k in (args.kits or "").split(",") if k.strip()]
    token = secrets.token_urlsafe(16)
    links[token] = {"name": args.name, **({"kits": kits} if kits else {}), "added": str(date.today())}
    save(store, links)
    push(links, runner, deploy=not args.no_deploy)
    print(f"\nThe link for {args.name} ({', '.join(kits) if kits else 'every kit'}), to send once:\n\n"
          f"    {link(token, kits, args.kits_site)}\n")


def cmd_list(args, links):
    if not links:
        print("No links yet.")
        return
    for token, v in sorted(links.items(), key=lambda t: t[1]["name"].casefold()):
        kits = ", ".join(v.get("kits") or []) or "every kit"
        line = f"{v['name']:<20} {kits:<20} {v.get('added', '')}"
        print(line + (f"  {link(token, v.get('kits'))}" if args.links else ""))


def cmd_revoke(args, links, store, runner):
    tokens = by_name(links, args.name)
    if not tokens:
        raise SystemExit(f"No link for {args.name}. `list` shows who has one.")
    for t in tokens:
        del links[t]
    save(store, links)
    push(links, runner, deploy=not args.no_deploy)
    print(f"{args.name}'s link{'s' if len(tokens) > 1 else ''} will stop working once the deploy finishes. "
          f"Their answers already sent stay in the kit repo.")


def cmd_import(args, links, store):
    found = from_secret(sys.stdin.read())
    new = {t: v for t, v in found.items() if t not in links}
    links.update(new)
    save(store, links)
    print(f"Imported {len(new)} link{'s' if len(new) != 1 else ''} ({', '.join(sorted(v['name'] for v in new.values())) or 'none new'}). "
          f"Nothing was sent: `push` when the list is complete.")


def cmd_push(args, links, runner):
    if not args.yes:
        names = ", ".join(sorted(v["name"] for v in links.values())) or "nobody"
        if input(f"Replace REVIEW_TOKENS with these {len(links)} links ({names})? Any other link stops working. [y/N] ").lower() != "y":
            raise SystemExit("Not sent.")
    push(links, runner, deploy=not args.no_deploy)


def cmd_link(args, links, runner):
    """Check the link is live, then print it, or with --copy put it on the
    clipboard so it stays out of the terminal's scrollback."""
    tokens = by_name(links, args.name)
    if not tokens:
        raise SystemExit(f"No link for {args.name} in the list.")
    for t in tokens:
        kits = links[t].get("kits")
        who = check(t, runner)
        state = "live" if who else "NOT live yet (wait a minute after a deploy, or it was revoked)"
        if args.copy:
            runner(["pbcopy"], stdin=link(t, kits, args.kits_site))
            print(f"{args.name} ({', '.join(kits or []) or 'every kit'}): {state}. The link is on the clipboard.")
        else:
            print(f"{args.name} ({', '.join(kits or []) or 'every kit'}): {state}\n    {link(t, kits, args.kits_site)}")


def cmd_check(args, links, runner):
    tokens = by_name(links, args.name)
    if not tokens:
        raise SystemExit(f"No link for {args.name} in the list.")
    for t in tokens:
        who = check(t, runner)
        print(f"{args.name}: " + (f"live (the site says {who})" if who else "not live yet (or revoked): the site refuses it"))


def main(argv=None, runner=run):
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--store", type=Path, default=STORE, help=f"the list (default {STORE})")
    ap.add_argument("--self-test", action="store_true")
    sub = ap.add_subparsers(dest="cmd")
    a = sub.add_parser("add", help="make a link and send the list")
    a.add_argument("name")
    a.add_argument("--kits", help="comma-separated kit ids; default every kit")
    a.add_argument("--another", action="store_true", help="a second link for someone who has one")
    a.add_argument("--no-deploy", action="store_true")
    a.add_argument("--kits-site", metavar="KIT", help="print the link to this kit's own site (kits.blasterai.app)")
    l = sub.add_parser("list", help="who has a link")
    l.add_argument("--links", action="store_true", help="print the links too (they are the keys)")
    r = sub.add_parser("revoke", help="take someone's link back")
    r.add_argument("name")
    r.add_argument("--no-deploy", action="store_true")
    sub.add_parser("import", help="add the secret's JSON, read from standard input, to the list")
    p = sub.add_parser("push", help="send the whole list again")
    p.add_argument("--yes", action="store_true")
    p.add_argument("--no-deploy", action="store_true")
    c = sub.add_parser("check", help="does the live site accept this person's link?")
    c.add_argument("name")
    k = sub.add_parser("link", help="check, then show the person's link")
    k.add_argument("name")
    k.add_argument("--copy", action="store_true", help="to the clipboard instead of the screen")
    k.add_argument("--kits-site", metavar="KIT", help="the link to this kit's own site (kits.blasterai.app)")
    args = ap.parse_args(argv)
    if args.self_test:
        return self_test()
    if not args.cmd:
        ap.error("say what to do: add, list, revoke, check, import or push")
    links = load(args.store)
    if args.cmd == "add":
        cmd_add(args, links, args.store, runner)
    elif args.cmd == "list":
        cmd_list(args, links)
    elif args.cmd == "revoke":
        cmd_revoke(args, links, args.store, runner)
    elif args.cmd == "import":
        cmd_import(args, links, args.store)
    elif args.cmd == "push":
        cmd_push(args, links, runner)
    elif args.cmd == "check":
        cmd_check(args, links, runner)
    elif args.cmd == "link":
        cmd_link(args, links, runner)
    return 0


def self_test():
    import contextlib
    import io

    calls = []

    def fake(cmd, stdin=None):
        calls.append((cmd, stdin))
        return subprocess.CompletedProcess(cmd, 0, "", "")

    with tempfile.TemporaryDirectory() as d:
        store = Path(d) / "sub" / "links.json"
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            main(["--store", str(store), "add", "Amara", "--kits", "ny-MW"], runner=fake)
            main(["--store", str(store), "add", "Mark"], runner=fake)
        links = load(store)
        assert oct(store.stat().st_mode & 0o777) == "0o600", "the list is private"
        amara = by_name(links, "amara")[0]
        assert links[amara]["kits"] == ["ny-MW"] and "added" in links[amara]
        assert f"{SITE}/ny-MW/#t={amara}" in out.getvalue(), "a one-kit link opens that kit"
        put, stdin = calls[-2]
        assert put[len(WRANGLER):] == ["pages", "secret", "put", "REVIEW_TOKENS", "--project-name", PROJECT, "--env", "preview"], put
        assert calls[-3][0][-1] == "production" and calls[-3][1] == stdin, "the site and the previews get the same list"
        sent = json.loads(stdin)
        mark = by_name(links, "Mark")[0]
        assert sent == {amara: {"name": "Amara", "kits": ["ny-MW"]}, mark: "Mark"}, sent
        assert "added" not in stdin, "the site gets only what it reads"
        assert calls[-1][0][:3] == ["gh", "workflow", "run"], "a push redeploys"
        # One link per person unless asked.
        try:
            main(["--store", str(store), "add", "amara"], runner=fake)
            raise AssertionError("a second link without --another")
        except SystemExit as e:
            assert "has a link already" in str(e)
        # Import the secret as it stood: names and {name, kits}; nothing sent.
        n = len(calls)
        sys_stdin = sys.stdin
        sys.stdin = io.StringIO(json.dumps({"old1": "Brandi", "old2": {"name": "Nika", "kits": ["ny-MW"]}, mark: "Mark"}))
        try:
            with contextlib.redirect_stdout(io.StringIO()):
                main(["--store", str(store), "import"], runner=fake)
        finally:
            sys.stdin = sys_stdin
        links = load(store)
        assert len(calls) == n, "import sends nothing"
        assert links["old1"] == {"name": "Brandi"} and links["old2"]["kits"] == ["ny-MW"] and len(links) == 4
        # Revoke takes the person out of what is sent.
        with contextlib.redirect_stdout(io.StringIO()):
            main(["--store", str(store), "revoke", "Amara", "--no-deploy"], runner=fake)
        assert amara not in json.loads(calls[-1][1]) and calls[-1][0][0] == "npx", "no deploy asked, none run"
        # A failed wrangler stops before the deploy.
        bad = lambda cmd, stdin=None: subprocess.CompletedProcess(cmd, 1, "", "not logged in")
        try:
            push(links, bad)
            raise AssertionError("a failed put must stop")
        except SystemExit as e:
            assert "not logged in" in str(e)
        # check: the site's answer, a refusal as None.
        seen = []
        def site(code, body):
            def r(cmd, stdin=None):
                seen.append((cmd, stdin))
                return subprocess.CompletedProcess(cmd, 0, f"{body}\n{code}", "")
            return r
        assert check("tok", site("200", '{"name": "Nika"}')) == "Nika"
        assert "tok" not in " ".join(seen[-1][0]) and json.loads(seen[-1][1]) == {"token": "tok"}, "the token stays off the command line"
        assert check("tok", site("403", '{"error": "no"}')) is None
        # link: checked, then shown, or copied and not shown.
        nika = by_name(links, "Nika")[0]
        def site_and_clip(cmd, stdin=None):
            seen.append((cmd, stdin))
            return subprocess.CompletedProcess(cmd, 0, '{"name": "Nika"}\n200' if cmd[0] == "curl" else "", "")
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            main(["--store", str(store), "link", "Nika"], runner=site_and_clip)
        assert "live" in out.getvalue() and f"{SITE}/ny-MW/#t={nika}" in out.getvalue(), out.getvalue()
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            main(["--store", str(store), "link", "Nika", "--copy"], runner=site_and_clip)
        assert nika not in out.getvalue() and seen[-1] == (["pbcopy"], f"{SITE}/ny-MW/#t={nika}"), "copied, not shown"
        # --kits-site: the same key, to the kit's own site; never to a kit the link isn't for.
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            main(["--store", str(store), "link", "Nika", "--kits-site", "ny-MW"], runner=site_and_clip)
        assert f"{KITS_SITE}/ny-MW/#t={nika}" in out.getvalue(), out.getvalue()
        try:
            main(["--store", str(store), "link", "Nika", "--kits-site", "ja-JP"], runner=site_and_clip)
            raise AssertionError("a ny-MW link is not a ja-JP one")
        except SystemExit as e:
            assert "not ja-JP" in str(e)
        assert link("t", None, "ja-JP") == f"{KITS_SITE}/ja-JP/#t=t", "an every-kit link opens any kit's site"
    print("review_link self-test: ok")
    return 0


if __name__ == "__main__":
    sys.exit(main())
