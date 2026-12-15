#!/usr/bin/env python3
"""The README and the guides read as written: python3 tests/test_docs.py
Links and pictures lead somewhere, and every **bold** comes out bold on GitHub (in Chinese text, ** next to
punctuation often doesn't)."""
import os, re, unicodedata, unittest

ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..")
DOCS = ["README.md", "README.zh-CN.md", "CHANGELOG.md", "docs/guide.md", "docs/guide.zh-CN.md", "docs/ios-app.md", "docs/architecture.md", "docs/architecture.zh-CN.md", "SECURITY.md", "CONTRIBUTING.md", "docs/apple-release.md", "docs/apple-release.zh-CN.md"]


def read(p):
    with open(os.path.join(ROOT, p), encoding="utf-8") as f: return f.read()


def prose(text):
    """Without code: blocks go, and `spans` become a letter, which is what they are to the ** next to them."""
    return re.sub(r"`[^`\n]*`", "x", re.sub(r"(?ms)^```.*?^```$", "", text))


def anchors(text):
    """GitHub's: lower case, punctuation gone, spaces to hyphens."""
    heads = re.findall(r"(?m)^#+\s+(.*)$", re.sub(r"(?ms)^```.*?^```$", "", text))
    return {re.sub(r"[^\w\- ]", "", h.strip().lower()).replace(" ", "-") for h in heads}


def broken_bold(text, symbols):
    """The ** that CommonMark wouldn't take for what they're meant as: in a paragraph, a list item or a table's cell,
    the 1st, 3rd… open and the others close."""
    punct = lambda c: unicodedata.category(c).startswith(("P", "S") if symbols else "P") or c in "$+<=>^`|~"
    pieces = []
    for para in re.split(r"\n[ \t]*\n", prose(text)):
        for i, line in enumerate(para.split("\n")):
            if line.lstrip().startswith("|"): pieces += line.split("|")
            elif i == 0 or re.match(r"\s*(?:[-*]|\d+\.)\s", line): pieces.append(line)
            else: pieces[-1] += "\n" + line                                     # a wrapped line goes on
    bad = []
    for piece in pieces:
        for n, m in enumerate(re.finditer(r"\*\*", piece)):
            before, after = piece[:m.start()][-1:] or " ", piece[m.end():][:1] or " "
            if n % 2 == 0: fine = not after.isspace() and (not punct(after) or before.isspace() or punct(before))
            else: fine = not before.isspace() and (not punct(before) or after.isspace() or punct(after))
            if not fine: bad.append(piece[max(0, m.start() - 12):m.end() + 12].replace("\n", " "))
    return bad


class Docs(unittest.TestCase):
    def test_links_and_pictures_lead_somewhere(self):
        for doc in DOCS:
            for to in re.findall(r'(?:\]\(|(?:href|src)=")([^)"\s]+)', prose(read(doc))):
                if re.match(r"[a-z]+:", to): continue
                path, _, part = to.partition("#")
                there = os.path.normpath(os.path.join(os.path.dirname(doc), path)) if path else doc
                self.assertTrue(os.path.exists(os.path.join(ROOT, there)), "%s: %s" % (doc, to))
                if part and there.endswith(".md"): self.assertIn(part, anchors(read(there)), "%s: %s" % (doc, to))

    def test_bold_comes_out_bold(self):
        for doc in DOCS:
            for symbols in (False, True):       # GitHub's rule, and the newer one that counts → and + as punctuation
                self.assertEqual(broken_bold(read(doc), symbols), [], doc)

    def test_the_check_finds_what_it_should(self):
        for wrong in ("见**[指南](x)**。", "**IKEv2（IPsec）**已不再支持", "补上。**恢复…**也在那里", "通过**导出…**完成。请勾选**密钥**。"):
            self.assertTrue(broken_bold(wrong, False), wrong)
        for right in ("见[**指南**](x)。", "**IKEv2（IPsec）** 已不再支持", "- **检查**会对比", "**新地址…**（旧地址随即失效）", "- **Files:** `.ovpn` and", "a **b**\n- **c:** d"):
            self.assertEqual(broken_bold(right, False), [], right)

    def test_both_languages_show_the_same_pictures(self):
        pics = lambda doc: sorted(os.path.basename(p) for p in re.findall(r'src="(docs/images/[^"]+)"', read(doc)))
        self.assertEqual(pics("README.md"), pics("README.zh-CN.md"))


if __name__ == "__main__":
    unittest.main()
