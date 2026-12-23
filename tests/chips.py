#!/usr/bin/env python3
"""Tests .github/scripts/add-chip.py (valid, known, broken and malicious reports) and checks the published chips.json."""
import json, os, subprocess, sys, tempfile
R = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
start = {"format": 1, "chips": {"Apple M4": {"sections": 2, "fps": {"1": 31.0, "2": 37.0, "3": 38.0, "4": 38.0}, "macos": 27}}}
def b(**k):
    d = {"chip": "Apple M5 Max", "picture": "3840x1600", "macos": 27, "fps": {"1": 50, "2": 98, "3": 101.26, "4": 103}}; d.update(k)
    return "Text\n```json\n" + json.dumps({x: y for x, y in d.items() if y != "WEG"}) + "\n```\n"
F = {"1": 40, "2": 80, "3": 110, "4": 140, "6": 180, "8": 185}
faelle = [("gueltig Max", b(), "added", 2), ("gueltig Ultra 6/8", b(chip="Apple M5 Ultra", fps=F), "added", 6), ("ohne Bildgroesse", b(picture="WEG"), "added", 2),
 ("CRLF wie vom Browser", b().replace("\n", "\r\n"), "added", 2),
 ("schon bekannt", b(chip="Apple M4", fps=F), "known", None), ("leer", "", "invalid", None), ("kein Block", "hallo", "invalid", None),
 ("kaputtes JSON", "```json\n{\n```", "invalid", None), ("Liste statt Objekt", "```json\n[1]\n```", "invalid", None),
 ("Shell im Chip", b(chip="Apple M5$(id)"), "invalid", None), ("Zeilenumbruch im Chip", b(chip="Apple M5\nx"), "invalid", None), ("Chip mit Endzeile", b(chip="Apple M5\n"), "invalid", None),
 ("Virtuelle Maschine", b(chip="Apple M1 (Virtual)"), "invalid", None), ("Intel", b(chip="Intel Core i9"), "invalid", None),
 ("fps negativ", b(fps={"1": -5, "2": 1, "3": 1, "4": 1}), "invalid", None), ("fps riesig", b(fps={"1": 1e9, "2": 1, "3": 1, "4": 1}), "invalid", None),
 ("fps true", b(fps={"1": True, "2": 2, "3": 2, "4": 2}), "invalid", None), ("fps NaN", b().replace("50", "NaN"), "invalid", None), ("fps Text", b(fps={"1": "50", "2": 2, "3": 2, "4": 2}), "invalid", None),
 ("fps fehlt", b(fps={"1": 50}), "invalid", None), ("fps Zusatzschluessel", b(fps={"1": 5, "2": 5, "3": 5, "4": 5, "99": 5}), "invalid", None),
 ("Ausreisser", b(fps={"1": 5, "2": 5, "3": 5, "4": 500}), "invalid", None), ("macOS falsch", b(macos=12), "invalid", None), ("Bildgroesse falsch", b(picture="../../x"), "invalid", None),
 ("zu lang", b() + "x" * 5000, "invalid", None), ("tief verschachtelt", "```json\n" + "[" * 1900 + "]" * 1900 + "\n```", "invalid", None)]
schlecht = 0
for name, body, soll, n in faelle:
    with tempfile.TemporaryDirectory() as t:
        p = t + "/chips.json"; json.dump(start, open(p, "w")); vor = open(p).read()
        r = subprocess.run([sys.executable, "-I", R + "/.github/scripts/add-chip.py", p], env={"BODY": body, "PATH": os.environ["PATH"]}, capture_output=True, text=True)
        ist = (r.stdout.split() or [""])[0]; nach = json.load(open(p))
        ok = r.returncode == 0 and ist == soll and (n is None) == (open(p).read() == vor) and nach["chips"]["Apple M4"] == start["chips"]["Apple M4"]
        if n is not None: neu = [v for k, v in nach["chips"].items() if k != "Apple M4"]; ok = ok and len(neu) == 1 and neu[0]["sections"] == n
        schlecht += not ok; print("ok  " if ok else "FEHLER", name, "->", ist, r.stderr.strip()[-60:])
liste = json.load(open(R + "/chips.json", encoding="utf-8"))
gut = liste["format"] == 1 and all(1 <= c["sections"] <= 8 for c in liste["chips"].values())
schlecht += not gut; print("ok  " if gut else "FEHLER", "chips.json:", ", ".join(liste["chips"]))
print(f"{len(faelle) + 1} Faelle, {schlecht} Fehler"); sys.exit(1 if schlecht else 0)
