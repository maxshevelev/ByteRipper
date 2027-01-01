#!/bin/bash
# Builds the pages and publishes page/ as the one commit of the gh-pages branch.
set -euo pipefail
cd "$(dirname "$0")"
node build.mjs
for f in index.html ru/index.html sitemap.xml film.js stat.js posthog.js icon.png boardripper.png {hero,microcode,segments,inside,agent,eclog,me,search}-{ru,en}.mp4 {dmi,drag,section,meclean}-voice-{ru,en}.mp4 poster-{hero,dmi,drag,microcode,segments,inside,agent,eclog,me,search,section,meclean}-{ru,en}.jpg pic-drag-1-{ru,en}.jpg pic-{dmi,microcode,segments,inside,agent,eclog,me,search,section,meclean}-{1,2}-{ru,en}.jpg; do
  [ -s "page/$f" ] || { echo "missing page/$f" >&2; exit 1; }
done
remote=$(git remote get-url origin); name=$(git config user.name); mail=$(git config user.email)
# The films in page/ are links to the HDD: copy what they point at.
work=$(mktemp -d "$( [ -d media/ ] && cd media/ && pwd -P || echo "${TMPDIR:-/tmp}")/publish.XXXXXX"); cp -RL page/. "$work/"; rm -f "$work"/records-*.jpg "$work"/.DS_Store; touch "$work/.nojekyll"
cd "$work"
git init -q -b gh-pages
git add -A
git -c user.name="$name" -c user.email="$mail" commit -q -m "Publish the website"
git push -f "$remote" gh-pages
cd /; rm -rf "$work"; echo "published"
