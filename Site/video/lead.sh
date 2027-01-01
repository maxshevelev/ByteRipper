#!/bin/bash
# lead.sh FILM-voice-LANG.mp4 OUT.mp4: puts 1.2 s of silence between the first picture and the first word of a film rendered before the
# engine did it itself (LEAD in stage-film.html). Nothing is encoded again: the frame at AT stands longer, the sound gets a silent start.
set -e; AT=${AT:-2.5}; LEAD=1.2; in=$1; out=$2; t=$(mktemp -d); trap 'rm -rf -- "$t"' EXIT
r=$(ffprobe -v error -select_streams a -show_entries stream=sample_rate -of csv=p=0 "$in")
ffmpeg -v error -y -f lavfi -i "anullsrc=r=$r:cl=mono" -t $LEAD -c:a aac -b:a 64k "$t/s.m4a"; ffmpeg -v error -y -i "$in" -vn -c copy "$t/a.m4a"
printf "file '%s'\nfile '%s'\n" "$t/s.m4a" "$t/a.m4a" > "$t/l"; ffmpeg -v error -y -f concat -safe 0 -i "$t/l" -c copy "$t/b.m4a"
ffmpeg -v error -y -i "$in" -i "$t/b.m4a" -map 0:v -map 1:a -c copy -bsf:v "setts=pts='if(gte(PTS*TB,$AT),PTS+$LEAD/TB,PTS)':dts='if(gte(DTS*TB,$AT),DTS+$LEAD/TB,DTS)'" -metadata comment="lead $LEAD" -movflags +faststart "$out"
