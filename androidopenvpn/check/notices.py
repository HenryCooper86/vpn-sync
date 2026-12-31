#!/usr/bin/env python3
"""Compares LICENSES.txt with what is really compiled in: androidopenvpn/check/notices.py [FOLDER]

FOLDER is build.sh's (default: androidopenvpn/build), after a build: ninja keeps there which files the compiler read for the
library, and OpenSSL's makefiles the same for theirs. Each has to be of something that LICENSES.txt names, in the version that
fetch.sh has, under a licence that is allowed here, and the texts have to be the ones that came with the sources.
"""
import pathlib
import re
import subprocess
import sys

HERE = pathlib.Path(__file__).resolve().parent.parent
ALLOWED = {
    "MPL-2.0 OR AGPL-3.0-only WITH openvpn3-openssl-exception": "MPL-2.0",          # (the first is the one chosen)
    "BSL-1.0 AND (MPL-2.0 OR AGPL-3.0-only WITH openvpn3-openssl-exception)": "BSL-1.0 and MPL-2.0",
    "LicenseRef-Unicode-CVTUTF": "Unicode",
}
LINE = "-" * 80


def read(path):
    return pathlib.Path(path).read_text(encoding="utf-8", errors="replace")


def words(text):
    return " ".join(text.split())


def main(work):
    bad = []
    notices = read(HERE / "LICENSES.txt")
    fetch = read(HERE / "fetch.sh")
    versions = {k: re.search(rf"^{k}=(\S+)", fetch, re.M)[1] for k in ("OPENVPN3", "OPENSSL", "ASIO")}
    versions["ASIO"] = versions["ASIO"].removeprefix("asio-").replace("-", ".")
    versions["NDK"] = re.search(r"^NDK=(\S+)", read(HERE / "build.sh"), re.M)[1]
    for name, version in versions.items():
        if version not in notices:
            bad.append(f"{name} is {version}, which LICENSES.txt doesn't say")

    src = (work / "src").resolve()
    seen, count = set(), {}
    builds = sorted(b for b in work.glob("build-*") if b.name in ("build-arm64-v8a", "build-armeabi-v7a", "build-x86_64"))
    if not builds:
        sys.exit(f"nothing built in {work}")
    for b in builds:
        ninja = re.search(r"^CMAKE_MAKE_PROGRAM:\w+=(.*)$", read(b / "CMakeCache.txt"), re.M)[1]
        for line in subprocess.run([ninja, "-C", b, "-t", "deps"], check=True, capture_output=True, text=True).stdout.splitlines():
            if line.startswith(" "):
                seen.add((b / line.strip()).resolve())
    for d in work.glob("ssl-build-*"):          # (the parts of OpenSSL: from its own makefiles' .d files)
        for f in d.rglob("*.d"):
            for name in re.sub(r"\\\n", " ", read(f)).split()[1:]:
                seen.add((d / name.rstrip(":")).resolve())
    for f in sorted(f for f in seen if f.suffix != ".o"):
        if f.is_relative_to(HERE / "jni"):
            kind = "our own"
        elif f.is_relative_to(src / "openvpn3"):
            tag = re.search(r"SPDX-License-Identifier:\s*(.*?)\s*(?:\*/)?$", "\n".join(read(f).splitlines()[:30]), re.M)
            kind = tag and ALLOWED.get(tag[1])
            if not kind:
                bad.append(f"{f.relative_to(src)}: under {tag[1] if tag else 'nothing it says'}")
                continue
            kind = "openvpn3, " + kind
        elif f.is_relative_to(src / "asio"):
            kind = "asio"
            if "Boost Software License, Version 1.0" not in read(f):
                bad.append(f"{f.relative_to(src)}: not under Boost's licence")
        elif f.is_relative_to(src / "openssl") or any(f.is_relative_to(p.resolve()) for g in ("ssl", "ssl-build-*") for p in work.glob(g)):
            kind = "OpenSSL"
            head = "\n".join(read(f).splitlines()[:60])
            if re.search(r"general public licen[sc]e", head, re.I):
                bad.append(f"{f}: speaks of the GPL")
        elif "/toolchains/llvm/prebuilt/" in str(f):
            kind = "Android's NDK"          # (its headers; Linux's among them have lost their comments: only constants and structures)
            if re.search(r"general public licen[sc]e", read(f), re.I):
                bad.append(f"{f}: speaks of the GPL")
        else:
            bad.append(f"{f}: not known here")
            continue
        count[kind] = count.get(kind, 0) + 1

    texts = {
        "openvpn3": src / "openvpn3/LICENSES/MPL-2.0.txt",
        "OpenSSL": src / "openssl/LICENSE.txt",
        "asio": src / "openvpn3/LICENSES/BSL-1.0.txt",
        "Unicode": src / "openvpn3/LICENSES/LicenseRef-Unicode-CVTUTF.txt",
    }
    for name, path in texts.items():
        if words(read(path)) not in words(notices):
            bad.append(f"{name}'s licence isn't in LICENSES.txt as {path.relative_to(src)} has it")
    if notices.count("\n" + LINE + "\n") < 2 * len(texts):
        bad.append("LICENSES.txt: a text without its heading")
    for patch in sorted((HERE / "patches").glob("*.patch")):
        if patch.name not in notices:
            bad.append(f"LICENSES.txt doesn't say that {patch.name} changes something")

    for kind, n in sorted(count.items()):
        print(f"{n:5} files: {kind}")
    for b in bad:
        print("FAIL " + b)
    print("notices: " + ("not in order" if bad else "in order"))
    return 1 if bad else 0


sys.exit(main(pathlib.Path(sys.argv[1] if len(sys.argv) > 1 else HERE / "build").resolve()))
