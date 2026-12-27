#!/usr/bin/env python3
"""Writes torch-addon-lock.txt from torch-addon-packages.txt: for every distribution the file that fits Python 3.14 on
x86_64 Linux with at most glibc 2.38 (the 24.04 AppImage), its SHA-256 and its address. Only asks the indexes, downloads nothing.
Usage: ./torch-addon-lock.py   (rerun after changing torch-addon-packages.txt)"""
import html
import json
import re
import sys
import urllib.parse
import urllib.request
from pathlib import Path

HERE = Path(__file__).resolve().parent
PACKAGES = HERE / "torch-addon-packages.txt"
LOCK = HERE / "torch-addon-lock.txt"
PYTHON = 14          # cp3<PYTHON>
GLIBC = (2, 38)
LEGACY = {"manylinux1": (2, 5), "manylinux2010": (2, 12), "manylinux2014": (2, 17)}
AGENT = {"User-Agent": "pip/26"}


def fetch(url):
    with urllib.request.urlopen(urllib.request.Request(url, headers=AGENT), timeout=60) as reply:
        return reply.read().decode("utf-8", "replace")


def norm(name):
    return re.sub(r"[-_.]+", "-", name).lower()


def rank(filename):
    """0 = unusable; higher = better fit"""
    if not filename.endswith(".whl"):
        return 0
    python, abi, platform = filename[:-4].split("-")[-3:]
    pythons = python.split(".")
    if f"cp3{PYTHON}" in pythons and abi == f"cp3{PYTHON}":
        fit = 4
    elif abi == "abi3" and any(re.fullmatch(r"cp3\d+", p) and int(p[3:]) <= PYTHON for p in pythons):
        fit = 3
    elif abi == "none" and any(p in ("py3", "py2.py3", f"cp3{PYTHON}", f"py3{PYTHON}") or p.startswith("py3") for p in pythons):
        fit = 2
    else:
        return 0
    if platform == "any":
        return fit * 10000
    best = None
    for tag in platform.split("."):
        if not tag.endswith("x86_64"):
            continue
        if tag in ("linux_x86_64",):
            level = (0, 0)
        else:
            m = re.fullmatch(r"manylinux_(\d+)_(\d+)_x86_64", tag)
            level = (int(m.group(1)), int(m.group(2))) if m else LEGACY.get(tag[:-7])
        if level is not None and level <= GLIBC and (best is None or level > best):
            best = level
    if best is None:
        return 0
    return fit * 10000 + best[0] * 100 + best[1]


def from_pypi(name, version, sdist):
    data = json.loads(fetch(f"https://pypi.org/pypi/{name}/{version}/json"))
    return [(f["filename"], f["digests"]["sha256"], f["url"]) for f in data["urls"] if not f.get("yanked")
            and f["filename"].endswith((".tar.gz", ".zip") if sdist else ".whl")]


def from_simple(base, name, version, sdist):
    page = fetch(f"{base}/{name}/")
    files = []
    for href, text in re.findall(r'<a[^>]*href="([^"]+)"[^>]*>([^<]+)</a>', page):
        href = html.unescape(href)
        filename = urllib.parse.unquote(text.strip())
        if not filename.endswith((".tar.gz", ".zip") if sdist else ".whl"):
            continue
        parts = filename[:-7].rsplit("-", 1) if sdist else filename.split("-")
        if parts[1] != version:
            continue
        url, _, fragment = urllib.parse.urljoin(f"{base}/{name}/", href).partition("#")
        sha = fragment.partition("sha256=")[2]
        files.append((filename, sha, url))
    return files


def candidates(name, version, index, sdist):
    if index == "torch":
        return from_simple("https://download.pytorch.org/whl/cu130", name, version, sdist)
    if index == "nvidia":
        return from_simple("https://pypi.nvidia.com", name, version, sdist)
    return from_pypi(name, version, sdist)


def main():
    section, out, failed = None, [], []
    for raw in PACKAGES.read_text().splitlines():
        line = raw.split("#")[0].strip()
        if not line:
            continue
        if line.startswith("["):
            section = line.strip("[]")
            out.append(f"\n[{section}]")
            continue
        requirement, _, index = line.partition(" ")
        name, version = requirement.split("==")
        sdist = section in ("sdist", "build")
        try:
            files = candidates(norm(name), version, index.strip() or "pypi", sdist)
        except Exception as error:  # noqa: BLE001
            failed.append(f"{requirement}: {error}")
            continue
        files = files[:1] if sdist else sorted((f for f in files if rank(f[0])), key=lambda f: rank(f[0]), reverse=True)[:1]
        if not files or not files[0][1]:
            failed.append(f"{requirement}: no fitting file with a checksum")
            continue
        out.append("%s %s %s" % files[0])
        print(f"  {files[0][0]}", file=sys.stderr)
    if failed:
        sys.exit("❌ " + "\n❌ ".join(failed))
    LOCK.write_text("# written by torch-addon-lock.py from torch-addon-packages.txt: file, SHA-256, address\n" + "\n".join(out).lstrip("\n") + "\n")
    print(f"-> {LOCK} ({sum(1 for l in out if l and not l.startswith(chr(10)))} files)")


if __name__ == "__main__":
    main()
