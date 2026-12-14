#!/bin/bash
# Publishes page/ as the one commit of the gh-pages branch.
set -euo pipefail
cd "$(dirname "$0")"
for f in index.html icon.png boardripper.png {hero,dmi,microcode,segments,inside,agent,eclog,me}-{ru,en}.mp4 poster-{hero,dmi,microcode,segments,inside,agent,eclog,me}-{ru,en}.jpg; do
  [ -s "page/$f" ] || { echo "missing page/$f" >&2; exit 1; }
done
remote=$(git remote get-url origin); name=$(git config user.name); mail=$(git config user.email)
work=$(mktemp -d); find page -type f ! -name "records-*" -exec cp {} "$work/" \;; touch "$work/.nojekyll"
cd "$work"
git init -q -b gh-pages
git add -A
git -c user.name="$name" -c user.email="$mail" commit -q -m "Publish the website"
git push -f "$remote" gh-pages
cd /; rm -rf "$work"; echo "published"
