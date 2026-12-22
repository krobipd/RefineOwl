#!/usr/bin/env python3
"""Baut Localizable.xcstrings aus schluessel.txt (Nummer TAB deutscher Schluessel) und uebersetzungen/<sprache>.txt.

Zeilenformat einer Uebersetzung:  NNN<TAB>Text            (\\n fuer Zeilenumbruch)
Mehrzahl:                         NNN<TAB>one=...|few=...|many=...|other=...   (Kategorien nach CLDR der Sprache)
Prueft je Zeile, dass die Platzhalter (%@, %lld, auch positional %1$@) zu denen des Schluessels passen, und meldet
fehlende/ueberzaehlige Nummern. Aufruf: lokalisierung.py  (im Ordner vt-app/Lokalisierung)
"""
import json, os, re, sys

HIER = os.path.dirname(os.path.abspath(__file__))
KAT = os.path.join(HIER, 'Localizable.xcstrings')
NICHT = {'RefineOwl', '–', 'Dolby Vision'}              # Marken/Zeichen: nicht uebersetzen
DE_MEHRZAHL = {                                          # deutsche Einzahl zu Mehrzahl-Schluesseln
    '%lld Abschnitte': '%lld Abschnitt', '%lld Filme': '%lld Film',
    '%lld Kanäle': '%lld Kanal', '%lld Probleme': '%lld Problem', '%lld Protokolle': '%lld Protokoll',
    '%lld Protokolle löschen?': '%lld Protokoll löschen?', 'Liste fertig – %lld Filme mit Problem': 'Liste fertig – %lld Film mit Problem',
    'RefineOwl · %lld Filme': 'RefineOwl · %lld Film',
    '„%@“ ist nicht erreichbar – %lld Filme warten': '„%@“ ist nicht erreichbar – %lld Film wartet',
    '%lld Filme werden übersprungen – %@': '%lld Film wird übersprungen – %@',
    '%lld Protokolle ließen sich nicht löschen: %@': '%lld Protokoll ließ sich nicht löschen: %@',
}
DE_MEHRZAHL_AUS_EINZAHL = {'%lld läuft': '%lld laufen', '%lld wartet': '%lld warten'}   # Schluessel in Einzahl -> deutsche Mehrzahl
STANDARD_DE = {'untertitel.bild': 'Bild', 'untertitel.text': 'Text', 'untertitel.keine': 'keine', 'protokolle.keine': 'keine',
               'filme.keine': 'keine',
               'schritt.analyse': 'Analyse', 'schritt.einlesen': 'Einlesen', 'schritt.sichern': 'Daten sichern',
               'schritt.tempo': 'Tempo-Messung', 'schritt.kodieren': 'Kodieren', 'schritt.dvErzeugen': 'Dolby Vision erzeugen',
               'schritt.einsetzen': 'Einsetzen', 'schritt.zusammensetzen': 'Zusammensetzen', 'schritt.pruefen': 'Prüfen',
               'schritt.verschieben': 'Verschieben', 'abbrechen.knopf': 'Abbrechen',
               'ton.alle': 'Alle in meinen Sprachen', 'untertitel.alle': 'Alle in meinen Sprachen', 'untertitel.wahl.keine': 'Keine',
               'preset.bild': 'Bild', 'einstellungen.speicher': 'Speicher'}   # Schluessel mit Kommentar; deutsche Anzeige
KOPIEN = {'no': 'nb', 'zh-HK': 'zh-Hant'}               # macOS-Sprachcode -> gleiche Uebersetzung

PLATZ = re.compile(r'%(?:(\d+)\$)?(lld|@)')


def platzhalter(t):
    """Platzhalter in Reihenfolge der Argumente (positionale umsortiert)"""
    teile = PLATZ.findall(t)
    if any(p for p, _ in teile):
        return [typ for _, typ in sorted(teile, key=lambda x: int(x[0]))]
    return [typ for _, typ in teile]


def main():
    schluessel = {}
    for z in open(os.path.join(HIER, 'schluessel.txt'), encoding='utf-8'):
        n, k = z.rstrip('\n').split('\t', 1)
        schluessel[n] = k.replace('\\n', '\n')
    kat = json.load(open(KAT, encoding='utf-8'))
    strings = kat['strings']
    fehler = 0
    sprachen = []
    for datei in sorted(os.listdir(os.path.join(HIER, 'uebersetzungen'))):
        if not datei.endswith('.txt'):
            continue
        sprache = datei[:-4]
        sprachen.append(sprache)
        gesehen = set()
        for nr, z in enumerate(open(os.path.join(HIER, 'uebersetzungen', datei), encoding='utf-8'), 1):
            z = z.rstrip('\n')
            if not z.strip() or z.startswith('#'):
                continue
            n, t = z.split('\t', 1)
            if n not in schluessel:
                print('%s:%d unbekannte Nummer %s' % (datei, nr, n)); fehler += 1; continue
            k = schluessel[n]
            gesehen.add(n)
            soll = platzhalter(k)
            # Mehrzahl auch mit nur einer Form ("other=..." in ja/ko/zh/th/vi/id/ms) - bis 11.12. nur mit "|" erkannt,
            # dann stand "other=" sichtbar im Text (Bildpruefung 1.3.0)
            if '=' in t and t.split('=', 1)[0] in ('zero', 'one', 'two', 'few', 'many', 'other'):
                formen = dict(teil.split('=', 1) for teil in t.split('|'))
                if 'other' not in formen:
                    print('%s:%d %s: Mehrzahl ohne other' % (datei, nr, n)); fehler += 1
                for kat_, wert in formen.items():
                    wert = wert.replace('\\n', '\n')
                    if platzhalter(wert) != soll and not (soll == ['lld'] and platzhalter(wert) == []):
                        print('%s:%d %s/%s: Platzhalter %s statt %s' % (datei, nr, n, kat_, platzhalter(wert), soll)); fehler += 1
                eintrag = {'variations': {'plural': {kat_: {'stringUnit': {'state': 'translated', 'value': w.replace('\\n', '\n')}}
                                                     for kat_, w in formen.items()}}}
            else:
                t = t.replace('\\n', '\n')
                if platzhalter(t) != soll:
                    print('%s:%d %s: Platzhalter %s statt %s  (%r)' % (datei, nr, n, platzhalter(t), soll, t)); fehler += 1
                eintrag = {'stringUnit': {'state': 'translated', 'value': t}}
            strings.setdefault(k, {}).setdefault('localizations', {})[sprache] = eintrag
        fehlt = [n for n, k in schluessel.items() if n not in gesehen and k not in NICHT]
        if fehlt:
            print('%s: fehlt %s' % (datei, ' '.join(fehlt))); fehler += 1
    for k, v in strings.items():
        if k in NICHT:
            v['shouldTranslate'] = False
            v.pop('localizations', None)
            continue
        loc = v.setdefault('localizations', {})
        if k in DE_MEHRZAHL:
            loc['de'] = {'variations': {'plural': {'one': {'stringUnit': {'state': 'translated', 'value': DE_MEHRZAHL[k]}},
                                                   'other': {'stringUnit': {'state': 'translated', 'value': k}}}}}
        elif k in DE_MEHRZAHL_AUS_EINZAHL:
            loc['de'] = {'variations': {'plural': {'one': {'stringUnit': {'state': 'translated', 'value': k}},
                                                   'other': {'stringUnit': {'state': 'translated', 'value': DE_MEHRZAHL_AUS_EINZAHL[k]}}}}}
        elif k in STANDARD_DE:
            loc['de'] = {'stringUnit': {'state': 'translated', 'value': STANDARD_DE[k]}}
        for ziel, quelle in KOPIEN.items():
            if quelle in loc:
                loc[ziel] = json.loads(json.dumps(loc[quelle]))
    json.dump(kat, open(KAT, 'w', encoding='utf-8'), ensure_ascii=False, indent=2, sort_keys=True)
    alle = sorted(set(sprachen) | set(KOPIEN))
    open(os.path.join(HIER, 'sprachen.txt'), 'w').write(' '.join(['de'] + alle) + '\n')
    print('Sprachen: %d (+de) - Fehler: %d' % (len(alle), fehler))
    sys.exit(1 if fehler else 0)


if __name__ == '__main__':
    main()
