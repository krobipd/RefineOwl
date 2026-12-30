#!/bin/bash
# Unusual sources (aspect ratios, frame rates, broken files, track selection, quality) through vtk, with generated files (~3 min).
# Run "swift build -c release" first. Needs the tools from Homebrew. Works in a temporary folder and removes it.
R="$(cd "$(dirname "$0")/.." && pwd)/.build/release"
export PATH=/opt/homebrew/bin:$PATH; D=$(mktemp -d ~/refineowl-test.XXXX); mkdir -p $D/{q,z,daten,roh,lang}; cd $D; export VT_TEST_DATEN=$D/daten; K="$R/vtk"
cp ~/Library/Application\ Support/RefineOwl/abschnitte.json daten/ 2>/dev/null; F="nice -n 15 ffmpeg -v error -y -nostdin"; X="-c:v libx264 -preset ultrafast -pix_fmt yuv420p"; O="-c:a ac3 -metadata:s:a language=ger -shortest"; A="-f lavfi -i sine=440:d=14"
V(){ echo "-f lavfi -i testsrc2=s=$1:r=$2:d=14"; }; ok=0; schlecht=0
pruef(){ if [ "$2" = "$3" ]; then ok=$((ok+1)); echo "ok    $1"; else schlecht=$((schlecht+1)); echo "FEHLT $1: '$2' statt '$3'"; fi; }
lauf(){ nice -n 10 $K "$1" --ziel "$2" ${3:---kein-entrauschen} 2>&1 </dev/null | grep -E 'FEHLER|FERTIG' | head -1 | cut -c10-; }
zeit(){ ffprobe -v error -select_streams v:0 -show_entries packet=pts_time -of csv=p=0 "$1" | tr -d , | sort -n | awk -v n=$2 'NR==n{printf "%.2f",$1}'; }
sar(){ ffprobe -v error -select_streams v:0 -show_entries stream=width,height,display_aspect_ratio -of csv=p=0 "$1"; }
$F $(V 640x360 24) $A $X $O roh/n.mkv
$F $(V 720x576 25) $A $X -vf setsar=64/45 $O q/dvd.mkv; lauf $D/q/dvd.mkv $D/z/dvd.mkv >/dev/null; pruef "DVD-Seitenverhaeltnis im Strom" "$(sar z/dvd.mkv)" "720,576,16:9"
$F $(V 720x576 25) $A $X $O roh/a.mkv; mkvmerge -q -o q/dvd2.mkv --display-dimensions 0:1024x576 roh/a.mkv >/dev/null; lauf $D/q/dvd2.mkv $D/z/dvd2.mkv >/dev/null; pruef "DVD-Seitenverhaeltnis im Container" "$(sar z/dvd2.mkv)" "720,576,16:9"
$F -f lavfi -i testsrc2=s=640x360:r=24:d=7 $X roh/v1.mkv; $F -f lavfi -i testsrc2=s=640x360:r=30:d=7 $X roh/v2.mkv; mkvmerge -q -o roh/v.mkv roh/v1.mkv + roh/v2.mkv >/dev/null; $F $A -c:a ac3 roh/a.ac3; mkvmerge -q -o q/vfr.mkv roh/v.mkv --language 0:ger roh/a.ac3 >/dev/null; $F -i q/vfr.mkv -c copy q/vfr.mp4
for e in mkv mp4; do lauf $D/q/vfr.$e $D/z/vfr-$e.mkv --mittel >/dev/null; pruef "schwankende Bildrate $e: Bild 169 und letztes" "$(zeit z/vfr-$e.mkv 169) $(zeit z/vfr-$e.mkv 378)" "7.00 13.97"; done
$F -itsoffset 0.25 -i roh/n.mkv -i roh/n.mkv -map 0:v -map 1:a -c copy q/start.mkv; lauf $D/q/start.mkv $D/z/start.mkv --mittel >/dev/null; pruef "Video beginnt nach dem Ton" "$(zeit z/start.mkv 1) $(zeit z/start.mkv 169)" "0.25 7.25"
# video a few ms after the audio: macOS fills the gap with a picture that is not part of the film
bilder(){ ffprobe -v error -select_streams v:0 -count_packets -show_entries stream=nb_read_packets -of csv=p=0 "$1" | tr -d ,; }
# worst picture compared with the picture of the same number in the original: same film > 30 dB, one picture off < 30 dB
gleich(){ ffmpeg -v error -nostdin -i "$1" -i "$2" -lavfi "[0:v]setpts=N,format=yuv420p[a];[1:v]${3:+trim=start_frame=$3,}setpts=N[b];[a][b]psnr=f=-:shortest=1" -f null - 2>/dev/null | grep -oE 'psnr_avg:[0-9.inf]+' | cut -d: -f2 | sort -g | head -1 | awk '{print ($1>30)?"gleich":"anders " $1}'; }
for m in 1 3; do mkvmerge -q -o q/luecke$m.mkv --sync 0:$m roh/n.mkv >/dev/null; r=$(lauf $D/q/luecke$m.mkv $D/z/luecke$m.mkv)
  pruef "Video $m ms nach dem Ton: jedes Bild einmal, keins dazu" "${r%%:*} $(bilder z/luecke$m.mkv) $(gleich z/luecke$m.mkv roh/n.mkv)" "FERTIG $(bilder roh/n.mkv) gleich"; done
pruef "  Gegenprobe: um ein Bild verschoben faellt auf" "$(gleich z/luecke3.mkv roh/n.mkv 1 | cut -d' ' -f1)" anders
# whole file starts late (video, audio, subtitles and chapters together): everything moves to 0, distances stay
printf 'CHAPTER01=00:00:00.000\nCHAPTER01NAME=A\nCHAPTER02=00:00:05.500\nCHAPTER02NAME=B\n' > roh/k.txt; printf '1\n00:00:03,500 --> 00:00:05,000\nHallo\n' > roh/v.srt
los(){ ffprobe -v error -select_streams $2 -read_intervals %+#1 -show_entries packet=pts_time -of csv=p=0 "$1" | head -1 | awk -F, -v m=$3 '{printf "%.3f ",$1-m/1000}'; }   # first packet minus m ms
kap(){ mkvextract "$1" chapters 2>/dev/null | grep -oE '<ChapterTimeStart>[0-9:.]+' | cut -d'>' -f2 | cut -c1-12 | tr '\n' ' '; }
for x in "17 17 00:00:05.483" "500 750 00:00:05.000" "36000000 36000000 -"; do set -- $x
  mkvmerge -q -o q/vor$1.mkv --chapters roh/k.txt --sync 0:$2 --sync 1:$1 roh/n.mkv --language 0:ger --forced-display-flag 0:1 --sync 0:$([ $1 = 36000000 ] && echo $1 || echo 0) roh/v.srt >/dev/null
  r=$(lauf $D/q/vor$1.mkv $D/z/vor$1.mkv --mittel); pruef "Datei beginnt erst bei $1 ms" "${r%%:*}" FERTIG
  pruef "  Bild, Ton, Untertitel wie Quelle" "$(for i in v:0 a:0 s:0; do los z/vor$1.mkv $i 0; done)$(zeit z/vor$1.mkv 169)" "$(for i in v:0 a:0 s:0; do los q/vor$1.mkv $i $1; done)$(awk -v v=$2 -v m=$1 'BEGIN{printf "%.2f",7+(v-m)/1000}')"
  [ $3 = - ] || pruef "  Kapitel" "$(kap z/vor$1.mkv)" "00:00:00.000 $3 "
done
$F $(V 1280x720 24) $A -c:v libx264 -preset ultrafast -pix_fmt yuv420p10le $O q/hi10p.mkv; r=$(lauf $D/q/hi10p.mkv $D/z/hi10p.mkv); pruef "H.264 mit 10 Bit" "${r%%:*}" FERTIG
for s in 320x180 1918x802 4096x2160; do $F $(V $s 24) $A $X $O q/$s.mkv; r=$(lauf $D/q/$s.mkv $D/z/$s.mkv --mittel); pruef "Bildgroesse $s mit Filter" "${r%%:*}" FERTIG; done
for b in 50 60000/1001 120 2997/125; do n=${b/\//_}; $F $(V 640x360 $b) $A $X $O q/f$n.mkv; r=$(lauf $D/q/f$n.mkv $D/z/f$n.mkv); pruef "Bildrate $b" "${r%%:*}" FERTIG; done
n="Ein \"Film\" 'mit' 100% \$HOME & Co. 🎬 [2020] #1"; cp roh/n.mkv "q/$n.mkv"; r=$(lauf "$D/q/$n.mkv" "$D/z/$n.mkv"); pruef "Sonderzeichen im Namen" "${r%%:*}" FERTIG
n=$(printf 'Ü%.0s' $(seq 1 121)); cp roh/n.mkv "lang/$n.mkv"; r=$($K "$D/lang/$n.mkv" --kein-entrauschen 2>&1 | grep -oE 'FERTIG|FEHLER'); pruef "sehr langer Name" "$r" FERTIG
echo hallo > q/text.mkv; : > q/leer.mkv; cp roh/n.mkv q/rechte.mkv; chmod 000 q/rechte.mkv
for f in text leer; do pruef "keine Filmdatei ($f)" "$(lauf $D/q/$f.mkv $D/z/$f.mkv | grep -c 'keine lesbare Filmdatei')" 1; done; pruef "keine Leserechte" "$(lauf $D/q/rechte.mkv $D/z/r.mkv | grep -c 'keine Leserechte')" 1
printf '[Script Info]\nScriptType: v4.00+\n\n[V4+ Styles]\nFormat: Name, Fontname, Fontsize\nStyle: Default,Testschrift,40\n\n[Events]\nFormat: Layer, Start, End, Style, Text\nDialogue: 0,0:00:01.00,0:00:03.00,Default,Hallo\n' > roh/s.ass; cp /System/Library/Fonts/Supplemental/Arial.ttf roh/T.ttf
mkvmerge -q -o q/ass.mkv roh/n.mkv --language 0:ger --forced-display-flag 0:1 roh/s.ass --attachment-mime-type font/ttf --attach-file roh/T.ttf >/dev/null; lauf $D/q/ass.mkv $D/z/ass.mkv >/dev/null; pruef "Schriften bei ASS" "$(mkvmerge -J z/ass.mkv | grep -c '"file_name": "T.ttf"')" 1
r=$(VT_TEST_OHNE_FILTER=1 $K $D/roh/n.mkv --stark --ziel $D/z/of.mkv 2>&1 | grep -c 'Rauschfilter nicht'); pruef "Mac ohne Rauschfilter" "$r" 1
# Presets und Sprachen (1.5.0): Film mit Ton de 5.1 / de Stereo / en 7.1 / en Kommentar / fr und Untertiteln de erzwungen / de / en / ja
for l in de51:6 de2:2 en8:8 enk:2 fr:2; do $F -f lavfi -i "sine=440:d=14" -ac ${l#*:} -c:a $([ ${l#*:} = 8 ] && echo flac || echo ac3) roh/${l%:*}.mka; done; printf '1\n00:00:01,000 --> 00:00:03,000\nHallo\n' > roh/t.srt
mkvmerge -q -o q/spuren.mkv -A roh/n.mkv --language 0:ger roh/de2.mka --language 0:ger roh/de51.mka --language 0:eng roh/en8.mka --language 0:eng --commentary-flag 0:1 roh/enk.mka --language 0:fre --default-track-flag 0:1 roh/fr.mka --language 0:ger --forced-display-flag 0:1 roh/t.srt --language 0:ger roh/t.srt --language 0:eng roh/t.srt --language 0:jpn roh/t.srt >/dev/null
sp(){ mkvmerge -J "$1" | python3 -c 'import json,sys; print(" ".join((t["type"][0]+":"+t["properties"].get("language","?")+(str(t["properties"]["audio_channels"]) if t["type"]=="audio" else "")+("!" if t["properties"].get("forced_track") else "")) for t in json.load(sys.stdin)["tracks"][1:]))'; }
wahl(){ t="$1"; soll="$2"; shift 2; rm -f z/s.mkv; aus=$(nice -n 10 $K $D/q/spuren.mkv --ziel $D/z/s.mkv --kein-entrauschen "$@" 2>&1 </dev/null); [ -f z/s.mkv ] && ist=$(sp z/s.mkv) || ist=$(echo "$aus" | grep -c 'keine Tonspur in den'); pruef "$t" "$ist" "$soll"; }
wahl "Standard: beste + 5.1, erzwungene" "a:ger6 s:ger!" --sprachen de
wahl "Englisch zuerst: 7.1, kein 5.1, keine erzwungenen" "a:eng8" --sprachen en,de
wahl "nur die beste" "a:ger6 s:ger!" --sprachen de --ton-wahl beste
wahl "alle in meinen Sprachen, ohne Kommentar" "a:ger6 a:ger2 a:eng8 s:ger! s:ger s:eng" --sprachen de,en --ton-wahl alle --untertitel-wahl alle
wahl "Untertitel keine" "a:ger6" --sprachen de --untertitel-wahl keine
wahl "Sprache fehlt: ablehnen" 1 --sprachen es
wahl "Sprache fehlt: Standard-Tonspur" "a:fre2" --sprachen es --sonst-standard
$F -f lavfi -i testsrc2=s=1280x720:r=24:d=14,noise=alls=20:allf=t $A $X $O q/rausch.mkv
for qu in 30 60 90; do lauf $D/q/rausch.mkv $D/z/q$qu.mkv "--kein-entrauschen --qualitaet $qu" >/dev/null; done; g(){ stat -f %z z/q$1.mkv; }; pruef "Qualitaet 30 < 60 < 90 (Groesse)" "$([ $(g 30) -lt $(g 60) ] && [ $(g 60) -lt $(g 90) ] && echo ja)" ja
r=$(VT_TEST_DATEN=$D/daten $K $D/roh/n.mkv --staerke 0,35 --ziel $D/z/st.mkv 2>&1 </dev/null | grep -oE 'Apple-Filter [0-9.]+|FERTIG' | tr '\n' ' '); pruef "eigene Staerke" "$r" "Apple-Filter 0.35 FERTIG "
r=$(nice -n 10 $R/vtvorschau --lecktest $D/roh/n.mkv $D/z 2>&1 </dev/null | grep -c "noch im Speicher\|nein"); pruef "fertige und entfernte Filme verlassen den Speicher" "$r" 0
# list of three films: take one out while it is being worked on - only that one stops, its original and the other two are untouched
for i in 1 2 3; do $F -f lavfi -i "testsrc2=s=960x540:r=24:d=5,noise=alls=20:allf=t" -f lavfi -i sine=440:d=5 $X $O roh/l$i.mkv; done; summe=$(cat roh/l?.mkv | md5)
raus(){ rm -rf liste daten/nicht*; mkdir liste; r=$(VT_TEST_HAENGEN=$([ $1 = verschieben ] && echo $1) nice -n 10 $R/vtvorschau --entfernentest $1 $D/liste $D/roh/l1.mkv $D/roh/l2.mkv $D/roh/l3.mkv 2>&1 </dev/null)
  echo "      $(echo "$r" | grep -E '^(nehme|entfernt)' | tr '\n' ' ')"; echo "$r" | grep -q 'Frage nein' && r=ohne-Frage
  pruef "Film herausnehmen: $1" "$(echo "$r" | sed -n 's/^ERGEBNIS //p' | sed 's/l[123].mkv=//g') | Ziel $(ls -A liste | wc -l | tr -d ' ') | behalten $(ls daten/nicht* 2>/dev/null | grep -c mkv) | $([ "$(cat roh/l?.mkv | md5)" = "$summe" ] && echo Quellen gleich)" "$2"; }
for s in einlesen vorbereitet kodieren abschluss; do raus $s "weg 1 | Liste fertig fertig | fertig | Zwischen 0 | Ziel 2 | behalten 0 | Quellen gleich"; done
raus verschieben "weg 1 | Liste fertig fertig | fertig | Zwischen 0 | Ziel 2 | behalten 1 | Quellen gleich"
raus alle "weg 3 | Liste  | bereit | Zwischen 0 | Ziel 0 | behalten 0 | Quellen gleich"
raus abbrechen "weg 1 | Liste bereit bereit | auswahl | Zwischen 0 | Ziel 0 | behalten 0 | Quellen gleich"
echo "== $ok ok, $schlecht fehlen"; cd /; chmod -R u+rw $D; rm -rf $D
