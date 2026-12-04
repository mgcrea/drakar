#!/bin/sh
# Lays a copy of a Claude Code transcript into a driven Drakar's seed folder, as a session of a
# project of its own (docs/driving.md). The copy's working folder is rewritten to that
# project's, inside the driven home, so the driven copy lists it and never opens the real one.
#
#   scripts/driven-seed.sh <transcript.jsonl> [project]   # project defaults to "seeded"
#   scripts/driven-seed.sh --clear                         # empties the seed folder
#
# Read at the driven copy's next launch. The original is only read.
set -eu

root="$HOME/Library/Caches/io.mgcrea.Drakar.driven"
seed="$root/seed"

if [ "${1:-}" = "--clear" ]; then
  rm -rf "$seed"
  echo "Cleared $seed"
  exit 0
fi
if [ $# -lt 1 ] || [ ! -f "$1" ]; then
  echo "usage: $0 <transcript.jsonl> [project] | --clear" >&2
  exit 64
fi

transcript=$1
name=${2:-seeded}
folder="$root/home/Projects/$name"
# Claude Code's folder name: every character but an ASCII letter or digit becomes a dash.
encoded=$(printf '%s' "$folder" | LC_ALL=C sed 's/[^A-Za-z0-9]/-/g')

mkdir -p "$seed/Projects/$name" "$seed/.claude/projects/$encoded"
target="$seed/.claude/projects/$encoded/$(basename "$transcript")"
FOLDER=$folder perl -pe '
  BEGIN { $to = $ENV{FOLDER}; $to =~ s/(["\\])/\\$1/g }
  s/"cwd":"(?:[^"\\]|\\.)*"/"cwd":"$to"/g
' "$transcript" > "$target"
echo "Seeded $target"
echo "Project: $folder"
