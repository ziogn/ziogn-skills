#!/usr/bin/env python3
"""Check Markdown relative links and in-page anchors (CJK-aware), plus
English/Chinese pair parity for code fences and URLs inside code blocks.

Usage:
    python3 check_docs.py [--root DIR] [--pair EN:ZH ...] [FILE ...]

FILE paths are relative to --root. With no FILE, every *.md under --root is
checked (skipping .git, node_modules, build, dist, vendor, .mnemon, .venv).
Without --pair, Chinese files are paired automatically by the conventions
NAME.zh-CN.md (next to NAME.md) and <dir>/zh-CN/NAME.md (next to
<dir>/NAME.md). Exit status 0 means every check passed.
"""
from __future__ import annotations

import argparse
import os
import re
from urllib.parse import unquote

SKIP_DIRS = {
    ".git",
    "node_modules",
    "build",
    "dist",
    "vendor",
    ".mnemon",
    ".venv",
    "venv",
}

HEADING_RE = re.compile(r"^ {0,3}(#{1,6})\s+(.*?)\s*#*\s*$")
FENCE_RE = re.compile(r"^[ \t]*(`{3,}|~{3,})(.*)$")
LINK_RE = re.compile(r'(!?)\[([^\]]*)\]\(\s*<?([^)\s>]+)>?(?:\s+"[^"]*")?\s*\)')
HTML_ANCHOR_RE = re.compile(r'<a\s+[^>]*?(?:id|name)=["\']([^"\']+)["\']', re.IGNORECASE)
URL_RE = re.compile(r"https?://[^\s<>\"'\)\]`]+")
SCHEME_RE = re.compile(r"^(?:[a-zA-Z][a-zA-Z0-9+.-]*:|//)")
INLINE_CODE_RE = re.compile(r"`[^`]*`")


def slugify(text):
    """GitHub-style anchor: lowercase, keep CJK/word chars, spaces -> '-'."""
    s = text.strip().lower()
    s = re.sub(r"!?\[([^\]]*)\]\([^)]*\)", r"\1", s)
    s = re.sub(r"<[^>]+>", "", s)
    s = s.replace("`", "")
    s = re.sub(r"[^\w\u4e00-\u9fff\s-]", "", s)
    s = re.sub(r"\s+", "-", s)
    return s


def parse_md(text):
    """Return (anchors, links, fence_count, code_block_urls)."""
    anchors = set()
    links = []
    code_urls = set()
    fence_count = 0
    heading_seen = {}
    in_fence = False
    marker = ""
    buf = []

    def close_fence():
        nonlocal fence_count
        fence_count += 1
        for url in URL_RE.findall("\n".join(buf)):
            code_urls.add(url.rstrip(".,;:"))

    for line in text.splitlines():
        fm = FENCE_RE.match(line)
        if in_fence:
            if fm and fm.group(1)[0] == marker and not fm.group(2).strip():
                in_fence = False
                close_fence()
                buf = []
            else:
                buf.append(line)
            continue
        if fm:
            in_fence = True
            marker = fm.group(1)[0]
            buf = []
            continue
        hm = HEADING_RE.match(line)
        if hm:
            base = slugify(hm.group(2))
            count = heading_seen.get(base, 0)
            heading_seen[base] = count + 1
            anchors.add(base if count == 0 else f"{base}-{count}")
        for anchor in HTML_ANCHOR_RE.findall(line):
            anchors.add(anchor.lower())
        plain = INLINE_CODE_RE.sub("", line)
        for _bang, _label, target in LINK_RE.findall(plain):
            links.append(target)
    if in_fence:
        close_fence()
    return anchors, links, fence_count, code_urls


def read_parsed(root, rel):
    with open(os.path.join(root, rel), encoding="utf-8", errors="replace") as fh:
        return parse_md(fh.read())


def norm_rel(path):
    path = path.replace(os.sep, "/")
    if path.startswith("./"):
        path = path[2:]
    return path


def discover(root):
    found = []
    for dirpath, dirnames, filenames in os.walk(root):
        dirnames[:] = sorted(d for d in dirnames if d not in SKIP_DIRS)
        for name in sorted(filenames):
            if name.endswith(".md"):
                rel = os.path.relpath(os.path.join(dirpath, name), root).replace(os.sep, "/")
                found.append(rel)
    return found


def check_links(root, rel_files):
    cache = {}

    def info(rel):
        if rel not in cache:
            cache[rel] = read_parsed(root, rel)
        return cache[rel]

    bad = []
    checked = 0
    for rel in rel_files:
        _anchors, links, _fc, _urls = info(rel)
        for target in links:
            if SCHEME_RE.match(target):
                continue
            path_part, _, frag = target.partition("#")
            path_part = unquote(path_part)
            frag = unquote(frag)
            if path_part.startswith("/"):
                continue
            if path_part == "":
                target_rel = rel
            else:
                target_rel = os.path.normpath(
                    os.path.join(os.path.dirname(rel), path_part)
                ).replace(os.sep, "/")
            checked += 1
            target_abs = os.path.join(root, target_rel)
            if path_part and not os.path.exists(target_abs):
                bad.append(f"{rel}: ({target}) -> missing file {target_rel}")
                continue
            if frag and target_rel.endswith(".md") and os.path.isfile(target_abs):
                if frag.lower() not in info(target_rel)[0]:
                    bad.append(
                        f"{rel}: ({target}) -> anchor #{frag} not found in {target_rel}"
                    )
    return bad, checked


def zh_counterpart(rel):
    parts = rel.split("/")
    if "zh-CN" in parts[:-1]:
        i = parts.index("zh-CN")
        return "/".join(parts[:i] + parts[i + 1:])
    if rel.endswith(".zh-CN.md"):
        return rel[: -len(".zh-CN.md")] + ".md"
    return None


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--root", default=".")
    ap.add_argument("--pair", action="append", default=[], metavar="EN:ZH")
    ap.add_argument("files", nargs="*")
    args = ap.parse_args(argv)
    root = os.path.abspath(args.root)

    files = args.files or discover(root)
    files = [norm_rel(f) for f in files]

    failures = 0
    bad, checked = check_links(root, files)
    if bad:
        failures += 1
        print("BAD LINKS:")
        for item in bad:
            print("  " + item)
    else:
        print(f"link/anchor check: OK ({len(files)} files, {checked} links)")

    pairs = []
    if args.pair:
        for spec in args.pair:
            en, sep, zh = spec.partition(":")
            if not sep:
                print(f"PAIR SPEC INVALID: {spec} (expected EN:ZH)")
                failures += 1
                continue
            pairs.append((en, zh))
    else:
        for rel in files:
            cp = zh_counterpart(rel)
            if cp and cp in files:
                pairs.append((cp, rel))

    for en, zh in pairs:
        if not os.path.isfile(os.path.join(root, en)) or not os.path.isfile(
            os.path.join(root, zh)
        ):
            print(f"PAIR MISSING: {en} / {zh}")
            failures += 1
            continue
        info_en = read_parsed(root, en)
        info_zh = read_parsed(root, zh)
        ne, ue = info_en[2], info_en[3]
        nz, uz = info_zh[2], info_zh[3]
        only_en = sorted(ue - uz)
        only_zh = sorted(uz - ue)
        urls_equal = not only_en and not only_zh
        if ne == nz and urls_equal:
            print(f"{zh} vs {en}: fences {ne}/{nz}, urls equal=True [OK]")
        else:
            failures += 1
            print(f"{zh} vs {en}: fences {ne}/{nz}, urls equal={urls_equal} [MISMATCH]")
            if only_en:
                print("  urls only in English: " + ", ".join(only_en))
            if only_zh:
                print("  urls only in Chinese: " + ", ".join(only_zh))

    if failures:
        print(f"FAILED: {failures} check(s) reported problems.")
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
