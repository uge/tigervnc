#!/usr/bin/env python3
"""Build the macOS app icon SVG from the TigerVNC logo.

usage: make_icon_svg.py media/icons/tigervnc.svg output.svg
No SVG filters are used, so that CoreSVG renders it faithfully.
"""
import sys
import xml.etree.ElementTree as ET

S = "{http://www.w3.org/2000/svg}"
SIZE, BODY, R = 1024, 824, 185.4
ART = (958.65619, 3453.032, 310.01422)   # the logo's own visible square


def body(x, y, s, r):
    """Rounded square with continuous corners."""
    a, b, c, d, e, f, g = [k * r for k in (
        1.52866483, 1.08849296, .86840694, .63149379, .07491139,
        .37282383, .16905956)]
    # corner drawn in local axes: u along the incoming edge, v outgoing
    out = []
    corners = [((x + s, y), (-1, 0), (0, 1)), ((x + s, y + s), (0, -1), (-1, 0)),
               ((x, y + s), (1, 0), (0, -1)), ((x, y), (0, 1), (1, 0))]
    for (cx, cy), u, v in corners:
        def p(i, j):
            return "%.2f %.2f" % (cx + u[0] * i + v[0] * j, cy + u[1] * i + v[1] * j)
        out.append(("M" if not out else "L") + p(a, 0))
        out.append("C%s %s %s" % (p(b, 0), p(c, 0), p(d, e)))
        out.append("C%s %s %s" % (p(f, g), p(g, f), p(e, d)))
        out.append("C%s %s %s" % (p(0, c), p(0, b), p(0, a)))
    return " ".join(out) + "Z"


def main(src, dst):
    group = [g for g in ET.parse(src).iter(S + "g") if g.get("id") == "g4636"][0]
    paths = {p.get("id"): p.get("d") for p in group.iter(S + "path")}
    o = (SIZE - BODY) / 2
    k = BODY / ART[2]
    shape = body(o, o, BODY, R)
    L = ['<?xml version="1.0" encoding="UTF-8"?>',
         '<!-- Made by make_icon_svg.py from media/icons/tigervnc.svg -->',
         '<svg xmlns="http://www.w3.org/2000/svg" width="1024" height="1024" viewBox="0 0 1024 1024">',
         '<defs>',
         '<linearGradient id="fur" gradientUnits="userSpaceOnUse" x1="0" y1="100" x2="0" y2="924">'
         '<stop offset="0" stop-color="#ffa044"/><stop offset="0.55" stop-color="#ff7f2a"/>'
         '<stop offset="1" stop-color="#ea5a10"/></linearGradient>',
         '<linearGradient id="white" gradientUnits="userSpaceOnUse" x1="0" y1="3530" x2="0" y2="3700">'
         '<stop offset="0" stop-color="#ffffff"/><stop offset="1" stop-color="#f3e6da"/></linearGradient>',
         '<radialGradient id="iris" gradientUnits="userSpaceOnUse" cx="1113.4" cy="3593.06" r="40">'
         '<stop offset="0" stop-color="#f4ffb0"/><stop offset="0.45" stop-color="#7fe06a"/>'
         '<stop offset="1" stop-color="#009a3a"/></radialGradient>',
         '<linearGradient id="rim" gradientUnits="userSpaceOnUse" x1="0" y1="100" x2="0" y2="924">'
         '<stop offset="0" stop-color="#ffffff" stop-opacity="0.55"/>'
         '<stop offset="0.35" stop-color="#ffffff" stop-opacity="0.08"/>'
         '<stop offset="1" stop-color="#000000" stop-opacity="0.22"/></linearGradient>',
         '<clipPath id="body"><path d="%s"/></clipPath>' % shape, '</defs>']
    # soft shadow, as stacked translucent shapes
    for i in range(14, 0, -1):
        g = i * 2.0
        L.append('<path d="%s" fill="#000000" fill-opacity="0.013"/>'
                 % body(o - g, o - g + 14, BODY + 2 * g, R + g))
    L.append('<g clip-path="url(#body)">')
    L.append('<rect x="100" y="100" width="824" height="824" fill="url(#fur)"/>')
    L.append('<g transform="translate(%.4f %.4f) scale(%.6f)">' % (o - ART[0] * k, o - ART[1] * k, k))

    def add(pid, fill, extra=""):
        L.append('<path d="%s" fill="%s"%s/>' % (paths[pid], fill, extra))
    add("path4600", "url(#white)")
    add("path4602", "#150d08")
    add("path4604", "#150d08")
    L.append('<circle cx="1113.40828" cy="3593.0559" r="40" fill="url(#iris)"/>')
    L.append('<circle cx="1113.40828" cy="3593.0559" r="10.5" fill="#0b0705"/>')
    L.append('<circle cx="1121.5" cy="3584.5" r="3.6" fill="#ffffff" fill-opacity="0.95"/>')
    for pid in ("path4612", "path4614", "path4616", "path4618", "path4620", "path4634"):
        add(pid, "#150d08")
    L.append('</g>')
    L.append('<path d="%s" fill="none" stroke="url(#rim)" stroke-width="10"/>' % shape)
    L += ['</g>', '</svg>', '']
    with open(dst, "w", newline="\n") as f:
        f.write("\n".join(L))


if __name__ == "__main__":
    main(*sys.argv[1:3])
