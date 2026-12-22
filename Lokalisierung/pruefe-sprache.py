#!/usr/bin/env python3
"""Prueft uebersetzungen/<sprache>.txt gegen schluessel.txt, OHNE etwas zu schreiben (fuer parallele Uebersetzer):
fehlende/doppelte Nummern, Platzhalter (Anzahl/Typ/Reihenfolge, positional erlaubt), Mehrzahl-Format, Tabs.
Aufruf: pruefe-sprache.py <sprache> [<sprache> ...]   -> Ausgabe OK oder die Befunde
"""
import os, re, sys

HIER = os.path.dirname(os.path.abspath(__file__))
PLATZ = re.compile(r'%(?:(\d+)\$)?(lld|@)')
MEHRZAHL = {'%lld Filme werden übersprungen – %@', '%lld Protokolle ließen sich nicht löschen: %@',
            '„%@“ ist nicht erreichbar – %lld Filme warten'}


def platzhalter(t):
    teile = PLATZ.findall(t)
    if any(p for p, _ in teile):
        return [typ for _, typ in sorted(teile, key=lambda x: int(x[0]))]
    return [typ for _, typ in teile]


schluessel = {}
for z in open(os.path.join(HIER, 'schluessel.txt'), encoding='utf-8'):
    if z.strip():
        n, k = z.rstrip('\n').split('\t', 1)
        schluessel[n] = k
fehler_gesamt = 0
for sprache in sys.argv[1:]:
    befunde, gesehen = [], {}
    for nr, z in enumerate(open(os.path.join(HIER, 'uebersetzungen', sprache + '.txt'), encoding='utf-8'), 1):
        z = z.rstrip('\n')
        if not z.strip() or z.startswith('#'):
            continue
        if '\t' not in z:
            befunde.append('Zeile %d: kein Tab' % nr); continue
        n, t = z.split('\t', 1)
        if n not in schluessel:
            befunde.append('Zeile %d: unbekannte Nummer %s' % (nr, n)); continue
        if n in gesehen:
            befunde.append('Nummer %s doppelt (Zeilen %d und %d)' % (n, gesehen[n], nr))
        gesehen[n] = nr
        k = schluessel[n]
        teile = [x.split('=', 1)[1] if '=' in x and x.split('=', 1)[0] in ('zero', 'one', 'two', 'few', 'many', 'other') else x
                 for x in t.split('|')] if (k in MEHRZAHL or t.startswith(('one=', 'zero=', 'other=', 'few=', 'many=', 'two='))) else [t]
        if k in MEHRZAHL and not any(x.startswith('other=') for x in t.split('|')):
            befunde.append('%s: Mehrzahl-Schluessel braucht one=...|other=... (Kategorien der Sprache)' % n)
        for x in teile:
            mehrzahlform = len(teile) > 1 or t.startswith(('one=', 'zero=', 'other=', 'few=', 'many=', 'two='))
            if mehrzahlform and platzhalter(k) == ['lld'] and platzhalter(x) == []:
                continue   # wie lokalisierung.py: Mehrzahlform ohne Zahl erlaubt, wenn der Schluessel nur %lld hat ("ein Film")
            if platzhalter(x) != platzhalter(k):
                befunde.append('%s: Platzhalter %s statt %s in "%s"' % (n, platzhalter(x), platzhalter(k), x))
        if k.count('\\n') != t.count('\\n') and k not in MEHRZAHL:
            befunde.append('%s: Zeilenumbrueche \\n abweichend' % n)
    fehlt = [n for n in schluessel if n not in gesehen and schluessel[n] not in ('RefineOwl', '–', 'Dolby Vision')]   # bleiben unuebersetzt
    if fehlt:
        befunde.append('fehlt: ' + ' '.join(fehlt))
    print('%s: %s' % (sprache, 'OK' if not befunde else '\n  ' + '\n  '.join(befunde)))
    fehler_gesamt += len(befunde)
sys.exit(1 if fehler_gesamt else 0)
