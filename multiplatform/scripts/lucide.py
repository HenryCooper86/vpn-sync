#!/usr/bin/env python3
"""Lucide icons (https://lucide.dev, ISC licence) as vector drawables for the Android/desktop app.

    scripts/lucide.py <lucide-static/icons folder>

Writes shared/src/commonMain/composeResources/drawable/lucide_<name>.xml for every name in scripts/icons.txt
(one Lucide name per line; # comments). Lucide icons are 24x24 strokes 2 wide with round ends and joins; the
circles, rectangles, lines and polylines become paths, since a vector drawable only has paths.
"""
import os, re, sys, xml.etree.ElementTree as ET

HERE = os.path.dirname(os.path.abspath(__file__))
OUT = os.path.join(HERE, "..", "shared", "src", "commonMain", "composeResources", "drawable")

def num(v, d=0.0):
    return float(v) if v not in (None, "") else d

def f(x):
    s = ("%.3f" % x).rstrip("0").rstrip(".")
    return s if s not in ("-0", "") else "0"

def circle(cx, cy, r):
    return f"M{f(cx - r)},{f(cy)}a{f(r)},{f(r)} 0 1,0 {f(2 * r)},0a{f(r)},{f(r)} 0 1,0 {f(-2 * r)},0"

def ellipse(cx, cy, rx, ry):
    return f"M{f(cx - rx)},{f(cy)}a{f(rx)},{f(ry)} 0 1,0 {f(2 * rx)},0a{f(rx)},{f(ry)} 0 1,0 {f(-2 * rx)},0"

def rect(x, y, w, h, rx, ry):
    if rx == 0 and ry == 0:
        return f"M{f(x)},{f(y)}h{f(w)}v{f(h)}h{f(-w)}z"
    rx = min(rx or ry, w / 2); ry = min(ry or rx, h / 2)
    return (f"M{f(x + rx)},{f(y)}h{f(w - 2 * rx)}a{f(rx)},{f(ry)} 0 0,1 {f(rx)},{f(ry)}v{f(h - 2 * ry)}"
            f"a{f(rx)},{f(ry)} 0 0,1 {f(-rx)},{f(ry)}h{f(-(w - 2 * rx))}a{f(rx)},{f(ry)} 0 0,1 {f(-rx)},{f(-ry)}"
            f"v{f(-(h - 2 * ry))}a{f(rx)},{f(ry)} 0 0,1 {f(rx)},{f(-ry)}z")

def points(p, close):
    nums = [float(n) for n in re.findall(r"-?[\d.]+(?:e-?\d+)?", p)]
    pts = list(zip(nums[0::2], nums[1::2]))
    d = "M" + " L".join(f"{f(x)},{f(y)}" for x, y in pts)
    return d + ("z" if close else "")

def paths(el):
    tag = el.tag.split("}")[-1]
    a = el.attrib
    if tag == "path": yield a["d"]
    elif tag == "circle": yield circle(num(a.get("cx")), num(a.get("cy")), num(a.get("r")))
    elif tag == "ellipse": yield ellipse(num(a.get("cx")), num(a.get("cy")), num(a.get("rx")), num(a.get("ry")))
    elif tag == "rect":
        yield rect(num(a.get("x")), num(a.get("y")), num(a.get("width")), num(a.get("height")), num(a.get("rx")), num(a.get("ry")))
    elif tag == "line": yield f"M{f(num(a.get('x1')))},{f(num(a.get('y1')))}L{f(num(a.get('x2')))},{f(num(a.get('y2')))}"
    elif tag == "polyline": yield points(a["points"], False)
    elif tag == "polygon": yield points(a["points"], True)
    elif tag == "g":
        for c in el: yield from paths(c)

def convert(svg):
    root = ET.parse(svg).getroot()
    out = ['<vector xmlns:android="http://schemas.android.com/apk/res/android"',
           '    android:width="24dp" android:height="24dp" android:viewportWidth="24" android:viewportHeight="24">']
    for el in root:
        for d in paths(el):
            out.append(f'  <path android:pathData="{d}" android:fillColor="#00000000" android:strokeColor="#FF000000"'
                       ' android:strokeWidth="2" android:strokeLineCap="round" android:strokeLineJoin="round"/>')
    out.append("</vector>")
    return "\n".join(out) + "\n"

def main():
    src = sys.argv[1]
    names = [l.split("#")[0].strip() for l in open(os.path.join(HERE, "icons.txt"))]
    names = [n for n in names if n]
    os.makedirs(OUT, exist_ok=True)
    for old in os.listdir(OUT):
        if old.startswith("lucide_"): os.remove(os.path.join(OUT, old))
    missing = []
    for n in names:
        p = os.path.join(src, n + ".svg")
        if not os.path.exists(p): missing.append(n); continue
        open(os.path.join(OUT, "lucide_" + n.replace("-", "_") + ".xml"), "w").write(convert(p))
    if missing: sys.exit("not in Lucide: " + " ".join(missing))
    print(f"{len(names)} icons")

main()
