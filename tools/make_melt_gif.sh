#!/bin/bash
# Makes the README's melt animation, docs/melt.gif, from the frames of `./build.sh meltdemo`:
# 1 s of the clean made-up desktop, 30 s of melt at 3x speed, a 1 s fade back to clean.
# Needs ffmpeg.
#
#   tools/make_melt_gif.sh [frames folder] [out.gif] [width]
#       (default: build/melt-frames  docs/melt.gif  640)
set -euo pipefail
cd "$(dirname "$0")/.."
dir=${1:-build/melt-frames}; out=${2:-docs/melt.gif}; w=${3:-640}
[ -f "$dir/frames/f0000.png" ] || { echo "no frames in $dir: run ./build.sh meltdemo first" >&2; exit 1; }
n=$(ls "$dir"/frames/f*.png | wc -l | tr -d ' ')
melt=$(( (n + 1) / 2 ))                       # every 2nd frame
off=$(echo "$melt / 15" | bc -l)               # intro 1 s + melt - 1 s fade
ffmpeg -loglevel error -y \
  -framerate 10 -i "$dir/frames/f%04d.png" \
  -loop 1 -framerate 15 -t 1 -i "$dir/frames/f0000.png" \
  -loop 1 -framerate 15 -t 1 -i "$dir/frames/f0000.png" \
  -filter_complex "\
[0:v]select='not(mod(n\,2))',setpts=N/15/TB,fps=15,format=rgb24,settb=1/15[melt];\
[1:v]fps=15,format=rgb24,setpts=PTS-STARTPTS,settb=1/15[intro];\
[2:v]fps=15,format=rgb24,setpts=PTS-STARTPTS,settb=1/15[outro];\
[intro][melt]concat=n=2:v=1:a=0,settb=1/15[a];\
[a][outro]xfade=transition=fade:duration=1:offset=$off,scale=$w:-2:flags=lanczos,split[x][y];\
[x]palettegen=max_colors=200:stats_mode=diff[p];\
[y][p]paletteuse=dither=bayer:bayer_scale=3:diff_mode=rectangle" \
  -loop 0 "$out"
printf "%s: %s frames in, %.1f MB, " "$out" "$n" "$(echo "$(stat -f %z "$out")/1000000" | bc -l)"
ffprobe -v error -count_frames -select_streams v -show_entries stream=nb_read_frames,width,height -of csv=p=0 "$out"
