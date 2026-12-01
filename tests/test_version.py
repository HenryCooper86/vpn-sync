#!/usr/bin/env python3
"""The version is the same wherever it's written: python3 tests/test_version.py"""
import os, re, unittest

ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..")


def read(*p):
    with open(os.path.join(ROOT, *p), encoding="utf-8") as f: return f.read()


class Version(unittest.TestCase):
    def test_the_same_everywhere(self):
        v = read("server", "lib", "VERSION").strip()
        self.assertRegex(v, r"^\d+(\.\d+){1,3}$")
        self.assertEqual(re.search(r'enum ServerTools \{\s+static let version = "([^"]+)"', read("shared", "ServerTools.swift")).group(1), v)
        self.assertEqual(re.search(r"CFBundleShortVersionString</key><string>([^<]+)<", read("app", "Info.plist")).group(1), v)
        self.assertEqual(set(re.findall(r"MARKETING_VERSION = ([^;]+);", read("ios", "VPNSyncPhone.xcodeproj", "project.pbxproj"))), {v})
        self.assertIn("## %s" % v, read("CHANGELOG.md"))
        # the build number is one for both apps
        self.assertEqual(set(re.findall(r"CURRENT_PROJECT_VERSION = ([^;]+);", read("ios", "VPNSyncPhone.xcodeproj", "project.pbxproj"))),
                         {re.search(r"CFBundleVersion</key><string>([^<]+)<", read("app", "Info.plist")).group(1)})


if __name__ == "__main__":
    unittest.main()
