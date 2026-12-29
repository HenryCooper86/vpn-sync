#!/usr/bin/env python3
"""The versions belong together: python3 tests/test_version.py"""
import os, re, unittest

ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..")


def read(*p):
    with open(os.path.join(ROOT, *p), encoding="utf-8") as f: return f.read()


class Version(unittest.TestCase):
    def test_they_belong_together(self):
        v = read("server", "lib", "VERSION").strip()
        self.assertRegex(v, r"^\d+(\.\d+){1,3}$")
        self.assertEqual(re.search(r'enum ServerTools \{\s+static let version = "([^"]+)"', read("shared", "ServerTools.swift")).group(1), v)
        mac = re.search(r"CFBundleShortVersionString</key><string>([^<]+)<", read("app", "Info.plist")).group(1)
        phone = set(re.findall(r"MARKETING_VERSION = ([^;]+);", read("ios", "VPNSyncPhone.xcodeproj", "project.pbxproj")))
        self.assertEqual(len(phone), 1)
        # (every target of the project: an app and the extension in it have to have the same build number)
        self.assertEqual(len(set(re.findall(r"CURRENT_PROJECT_VERSION = ([^;]+);", read("ios", "VPNSyncPhone.xcodeproj", "project.pbxproj")))), 1)
        # an app can have a fix (1.2.1) that the server tools (1.2.0) don't need, so nobody is asked to update those
        num = lambda x: [int(n) for n in x.split(".")]
        for app in (mac, *phone):
            self.assertEqual(num(app)[:2], num(v)[:2])
            self.assertGreaterEqual(num(app), num(v))
            self.assertIn("## %s" % app, read("CHANGELOG.md"))
        self.assertIn("## %s" % v, read("CHANGELOG.md"))
        # the command goes with the apps: a release brings all of them, so it is their version, not the server tools'
        self.assertEqual(re.search(r'^VPN_SYNC_VERSION="([^"]+)"$', read("vpn-sync"), re.M).group(1), mac)
        # Homebrew's file names the disk image of this release
        self.assertEqual(re.search(r'^  version "([^"]+)"$', read("packaging", "vpn-sync-cask.rb"), re.M).group(1), mac)


if __name__ == "__main__":
    unittest.main()
