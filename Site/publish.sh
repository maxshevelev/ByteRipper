#!/bin/bash
# Builds the pages and publishes page/ as the one commit of the gh-pages branch.
set -euo pipefail
cd "$(dirname "$0")"
node build.mjs
for f in index.html ru/index.html {,ru/}{serial-number-windows-key,intel-me-region}/index.html sitemap.xml stat.js posthog.js icon.png boardripper.png {hero,dmi,microcode,segments,inside,agent,eclog,me}-{ru,en}.mp4 poster-{hero,dmi,microcode,segments,inside,agent,eclog,me}-{ru,en}.jpg; do
  [ -s "page/$f" ] || { echo "missing page/$f" >&2; exit 1; }
done
remote=$(git remote get-url origin); name=$(git config user.name); mail=$(git config user.email)
work=$(mktemp -d); cp -R page/. "$work/"; rm -f "$work"/records-*.jpg "$work"/.DS_Store; touch "$work/.nojekyll"
cd "$work"
git init -q -b gh-pages
git add -A
git -c user.name="$name" -c user.email="$mail" commit -q -m "Publish the website"
git push -f "$remote" gh-pages
cd /; rm -rf "$work"; echo "published"
