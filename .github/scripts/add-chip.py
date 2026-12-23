#!/usr/bin/env python3
"""Checks a chip report from an issue (env BODY) and adds it to chips.json (argument 1).
Prints the result and the chip: "added Apple M5 Max" | "known Apple M4" | "invalid". The text of the issue is only ever parsed as data."""
import json, os, re, sys
CHIP = re.compile(r"Apple M[1-9][0-9]?(?: (?:Pro|Max|Ultra))?")
BILD = re.compile(r"[1-9][0-9]{2,3}x[1-9][0-9]{2,3}")

def pruefe(text):
    if len(text) > 4000: raise ValueError("too long")
    m = re.search(r"```json\s*\n(.*?)\n\s*```", text, re.S)
    if not m: raise ValueError("no data block")
    d = json.loads(m.group(1))
    if not isinstance(d, dict): raise ValueError("no object")
    chip, bild, macos, roh = d.get("chip"), d.get("picture"), d.get("macos"), d.get("fps")
    if not isinstance(chip, str) or not CHIP.fullmatch(chip): raise ValueError("chip")
    if bild is not None and (not isinstance(bild, str) or not BILD.fullmatch(bild)): raise ValueError("picture")
    if type(macos) is not int or not 26 <= macos <= 99: raise ValueError("macos")
    if not isinstance(roh, dict) or set(roh) not in ({"1", "2", "3", "4"}, {"1", "2", "3", "4", "6", "8"}): raise ValueError("fps keys")
    fps = {}
    for k in sorted(roh, key=int):
        v = roh[k]
        if type(v) not in (int, float) or not 1 <= v <= 2000: raise ValueError("fps value")
        fps[k] = round(float(v), 1)
    if max(fps.values()) > 8 * min(fps.values()): raise ValueError("fps spread")
    best = max(fps.values())   # same rule as Tempo.swift: smallest number within 10 % of the fastest
    e = {"sections": next(int(k) for k in fps if fps[k] >= 0.9 * best), "fps": fps, "macos": macos}
    if bild: e["picture"] = bild
    return chip, e

def main():
    datei = sys.argv[1]
    try: chip, e = pruefe(os.environ.get("BODY", ""))
    except (ValueError, RecursionError) as f: print("invalid"); print(f"rejected: {type(f).__name__}", file=sys.stderr); return
    with open(datei, encoding="utf-8") as h: alle = json.load(h)
    if chip in alle["chips"]: print("known", chip); return
    alle["chips"][chip] = e
    alle["chips"] = dict(sorted(alle["chips"].items()))
    with open(datei, "w", encoding="utf-8") as h: json.dump(alle, h, indent=2, ensure_ascii=False); h.write("\n")
    print("added", chip)
if __name__ == "__main__": main()
