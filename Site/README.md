# The website

https://maxshevelev.github.io/ByteRipper/ — the page and the short films of ByteRipper. Windows, macOS and browser; English is the front page, Russian is at `/ru/`, and every further language gets a folder of its own, so that a search engine sees each as a page in one language. The front page sends a visitor whose browser asks for another language we have to that page; a choice made with the button is kept.

The page is written once, in `site.html`: an element with `data-en` or `data-ru` is kept in that language's page only. `build.mjs` holds the tasks, the questions and the remaining words, and writes `page/index.html`, `page/ru/index.html` and `page/sitemap.xml`, which are never edited by hand.

`main` holds what is written by hand. The films and pictures are made by the scripts here and live only on the `gh-pages` branch, which is always one commit, so replaced films do not pile up in the history.

1. `demo/sanitize_lenovo.py SOURCE demo/Lenovo_BIOS_16MB.bin` — a copy of a dump with a made-up serial number, UUID and Windows key. Never film a real one, never commit either.
   `demo/sanitize_dmi.py asus|acer|hp|huawei|panasonic|apple SOURCE demo/FILE.bin` does the same for the other manufacturers: `ASUS_G614J_32MB`, `Acer_AN517_16MB` (its Windows key is in an LZMA section, which is packed again), `HP_ZBook_32MB`, `Huawei_CREF_32MB`, `Panasonic_FZ55_32MB`, `iMac_27_8MB`. `demo/CSME_15.bin` is a Panasonic dump made the same way.
2. `demo/shoot.mjs` drives the built web edition (`../../ByteRipperWeb/dist`, or `$BYTERIPPERWEB_DIST`) in headless Chrome and takes the frames into `shots/`.
   The film on the board's data: `MAKER=lenovo NODROP=1 FILM=dmi/lenovo STEPS=$PWD/demo/steps-dmi.mjs node demo/shoot.mjs ru`, the same for `asus`, `acer`, `hp`, `huawei`, `panasonic` and `apple`, and all again with `en`; then `FILM=dmi node video/render.mjs ru`. Its scenes on copying an area: `NODROP=1 FILM=dmi/transfer STEPS=$PWD/demo/steps-transfer.mjs node demo/shoot.mjs ru`; they open `demo/Acer_AN517_16MB.bin` beside a clean BIOS for the same model.
   The film on dragging needs tabs, so it is shot in the desktop edition: `FILM=drag STEPS=./steps-drag.mjs BYTERIPPER_DESKTOP=COPY/desktop BYTERIPPER_ELECTRON=ELECTRON LIMIT=130 node demo/shoot-desktop.mjs ru`, where COPY is a copy of the web edition's sources whose `desktop/main.cjs` takes its profile from `$BYTERIPPER_PROFILE` and opens an invisible window. Its dumps are in `dumps/drag/LANG/`: three from `demo/setup_dumps.py demo/Acer_AN517_16MB.bin dumps/drag`, and the clean BIOS. The folder, the files that hang on the pointer and the counter of menus are drawn by `video/scenes-drag.js`. Where the wheel stops differs from shoot to shoot: after a new one look at the outlines in `reset`.
   The front page's animation: `SCENE=me NODROP=1 FILM=hero/me STEPS=$PWD/demo/steps-hero.mjs node demo/shoot.mjs ru`, the same for `cmp` (its two dumps are `demo/Board_1.bin` and `demo/Board_2.bin`), `ucode` and `pic` (with `NODROP=1`; it opens `demo/GL703GE.318`, the ASUS update file with the ROG logo); `me` opens `demo/CSME_15.bin`. `ucode` is shot without `NODROP`: it opens the Lenovo dump. The Lenovo scene: `MAKER=lenovo NODROP=1 FILM=hero/lenovo` with `demo/steps-dmi.mjs`. Then `FILM=hero node video/render.mjs ru`.
   The microcode film: `NODROP=1 FILM=microcode STEPS=$PWD/demo/steps-microcode.mjs node demo/shoot.mjs ru` (it opens `demo/Board_BIOS_32MB.bin`, a 32 MB Coffee Lake dump whose microcode area is full), then `FILM=microcode node video/render.mjs ru`. The film on two chips: the same with `FILM=segments` and `demo/steps-segments.mjs`; it opens `demo/SPI_C84017_64Mbit.orig.bin` (8 MB, first) and `demo/SPI_207018_128Mbit.orig.bin` (16 MB), joined, sanitized and cut again at 8 MB. Its frames of the search are shot on their own with `SEARCH=1 FILM=segments/search`. The tour of the program: `NODROP=1 FILM=inside` and `demo/steps-inside.mjs`, on `demo/Lenovo_BIOS_16MB.bin`, run three times per language: plain, then with `SCENE=caret`, then with `SCENE=bracket PICK=4`. The film on the EC event log: `NODROP=1 FILM=eclog/d562 SCENE=d562` and `demo/steps-eclog.mjs`, the same for `d711` and `bios`; it opens `demo/NM-D562_EC.bin` and `demo/NM-D711_EC.bin`, reads of the controllers' chips, which hold no identifiers, and `demo/NM-D562_BIOS.bin`, made by `sanitize_lenovo.py`. The film on the ME region: `NODROP=1 FILM=me/serial SCENE=serial` and `demo/steps-me.mjs`, the same for `before` and `after`; it opens `demo/ASUS_G614J_32MB.bin` and one board's image before and after its first boot, `demo/NM-E231_before.bin` and `demo/NM-E231_after.bin`, both made by `sanitize_lenovo.py`. The film on search: `NODROP=1 SCENE=dump FILM=search/dump` and `demo/steps-search.mjs`, the same for `tree`, `lenv` and `library`; every scene opens `demo/Lenovo_BIOS_16MB.bin`. The `library` scene shows the shared folder of the pattern library: a headless browser has no folder picker, so the picker is answered with a folder of the browser's own storage, in which a second machine's library file is written first. The outlines of this film are measured while shooting, in each language, and kept in `clicks.json`; the hex view draws on a canvas, so a found match or a selection is read off the frame by `node demo/marks.mjs search`, run after shooting, which adds one box for each row the match takes. The films share the engine `video/stage-film.html`; the scenes of each are in `video/scenes-FILM.js`. The segment's own menu in the saving scene: the same steps with `ROWMENU=1 FILM=segments/row`.
   The film on a compressed section: `SCENE=guard NODROP=1 FILM=section/guard STEPS=$PWD/demo/steps-section.mjs node demo/shoot.mjs ru`, the same for `module` and `logo`; it opens `demo/Board_V1.17.bin`, `demo/BIOS_V1.18.bin`, `demo/GL703GE.318` and `demo/ByteRipper_logo.bmp` (a 24-bit picture of 328 by 281, like the logo it replaces). It has only the voiced version: `VOICE=1 FILM=section node video/render.mjs ru`.
   The film on Clear ME and Unlock FD: `SCENE=acer NODROP=1 FILM=meclean/acer STEPS=$PWD/demo/steps-meclean.mjs node demo/shoot.mjs ru`, the same for `imac`; it opens `demo/Acer_AN517_16MB.bin` and `demo/iMac_27_8MB.bin`, whose `fitc.cfg` is gone. The app fetches the ME file table from the network while it cleans. It has only the voiced version: `VOICE=1 FILM=meclean node video/render.mjs ru`.
   The agent's film is a recording of one real session for each language, made in the desktop program; its tools are in `demo/agent/`. `$BENCH` is a working folder with a copy of those tools, `@xterm/xterm` in `term/node_modules`, `app/` (a copy of `ByteRipperWeb/desktop` whose `userData` is `$FILM_PROFILE`), `mcp.json` (the relay of that copy, socket `a-ru.sock`), an empty `bench/`, and the two dumps: `Acer_board.bin` (sanitized, its main volume as it was, then `0x800000–0x80FFFF` filled with FF) and `Acer_V1.20_clean.bin` (the manufacturer's file, untouched). `real.py` checks that no real identifier is left, `hash.py` that the clean volume still matches the hash stored in it. `go.sh ru TAG` records the terminal, the Agent window and the program from a fresh profile; `extra.mjs` takes the places the agent wrote about, `before.sh` the same places before the change; `build.py` and `compose.mjs` make the frames in `shots/agent/`. The two requests (`q1`, `q2`) are short and plain, as a person at the bench would write them, with no list of what to check; what the agent then finds and advises decides the scenes. The agent has ByteRipper's tools only, its words are never edited; the terminal's temporary path and its advertising line are hidden. The scene on Settings ▸ Agent is shot apart, in the browser's page, which is given the desktop shell's answers: `NODROP=1 FILM=agent/settings STEPS=$PWD/demo/steps-agentset.mjs node demo/shoot.mjs ru`; it opens `demo/Acer_board.bin` and `demo/Acer_V1.20_clean.bin`, of which only the first bytes show, so any two dumps of that family will do.
3. `FILM=name node video/render.mjs ru` — the film, from `video/stage-film.html`, into `page/`. With times after the language (`12,32`) it takes single frames into `video/`; one of them is the poster, `page/poster-name-ru.jpg`.
`page/google*.html` proves to Google Search Console that the site is ours; it must stay published.

4. `./publish.sh` — runs `build.mjs` and puts `page/` on `gh-pages`.

The download buttons ask GitHub for the newest release and take its `-setup.exe` and `.dmg`; release assets must keep those endings.

Texts are reviewed by the project's translation rules (`Design/LOCALIZATION.md`) before they are published.

## The front page's animation

It has no captions, title cards or menus: one or two callouts to a feature, each
a label beside its outline, joined by a line (`n` in `video/scenes-hero.js`,
the heading first, the text under it typed; drawn by `notes` in `video/stage-film.html`; `Z.callouts` turns this mode on).
A label stands over bytes of no interest, never over the rows it speaks of.

## The voice-over

A film with a voice-over has its words in `video/narration-FILM.json`: for each scene its lines, each with the second it starts at (`at`), the second the picture waits at if the line is longer (`hold`), the pause after it and the spoken text (`say`, with spoken forms of abbreviations; `fix` corrects a stress). `narration-FILM.md` and `narration-FILM-en.md` are the same text to read, made from it. The voices are made on a machine with GPUs: `video/voice-gpus.sh` runs `video/voice.py` once per card and joins what they record; Russian with ESpeech and RUAccent, English with Chatterbox in the timbre of `video/voice-ref-echo.py`'s reference; Whisper hears every take and a take that drops or changes words is made again. `ONLY=REGEX` records only the lines whose keys match. The lines and their lengths go to `shots/FILM/voice/LANG/`; `VOICE=1 FILM=name node video/render.mjs ru` then makes `page/FILM-voice-ru.mp4`, the picture waiting or hurrying so that each line is heard over its scene, with mono 64 kbit/s sound. A task card on the site plays the voiced film when there is one. Every line is heard by the user before the film is rendered. The first picture stands 1.2 s before the first word (`LEAD` in `stage-film.html`); `video/lead.sh` puts the same pause into a film rendered before that, without encoding it again. Each card has an address of its own, the page with `#` and the film's name (`#search`; `#compare` for the card without a film): it opens the card's popup.

## Where the video files live

The system disk is small, so everything the films are made of and made into lives on the HDD, in `/Volumes/HDD 10Tb/ByteRipper Video/`, and the site's folders reach it by links: `shots` and `media` are links to its `shots/` and `media/`, each dump in `demo/` and each film, poster and `records-*.jpg` in `page/` is a link to its copy in `dumps/` or `media/`. `render.mjs` writes a film to `media/` and links it from `page/`, its stills to `stills/`, and keeps its Chrome profiles in `media/` too; `shoot.mjs` keeps its profile there; `publish.sh` copies what the links point at. On a machine without the HDD the links are absent and the scripts use `page/`, `video/` and the system's temporary folder as before.

## Rules for every film

1. **An outline sits exactly on its object.** Its rectangle comes from the page (a menu item's own borders) or is measured from the program's own highlight in the frame, never computed from a grid or a label. It leaves the highlight's colour visible.
2. **The control that is used is in the frame**: a menu is shown together with the button that opened it, and the chosen item is highlighted under the pointer before the click.
3. **The pointer leads the eye.** At each key step it goes to the place the caption speaks of, and stops beside it without covering it.
4. **A pause after each key step**, long enough to read the caption and find the place; and 2.2 s of rest on the last frame of a scene before the next title. In a voiced film the last frame stays 1.2 s after the scene's last line, and the next title stands 2.2 s.
5. **A caption says what the viewer can see.** A comparison ("shorter", "changed") needs a difference visible at a glance; otherwise choose another example.
6. **A value is brought close**: text or bytes to be read are zoomed until they can be read, then the camera goes back.
7. **The film ends on the closing card** (`Z.end`): the logo, one sentence on what the film showed, the platforms and the address. It stays to the last frame.
8. Serial numbers, UUIDs and keys are made up.
9. Before a render, look at a still of every outline in both languages; after it, at a contact sheet of the whole film.
10. All texts, the captions, the titles, the closing card and the card on the site, go to the Translator session for review before the render.

## The cards' popups

A card opens a popup with a short description, two pictures and its film.
`cards.mjs` holds the descriptions and the captions, in English and Russian.
`node pictures.mjs [FILM …]` cuts the pictures out of the finished films; after A still taken with `CLEAN=1` has no counter in its corner (`Z.counter`, the film on dragging): its picture and its poster are made that way.
a film is rendered again, check the moments it names.

On a phone or a tablet `film.js` plays a film in full screen from its start, and a
swipe down closes it; the animation on the front page stays in its place.

## Statistics

`stat.js` counts page views, films and downloads in PostHog: `$pageview`,
`$pageleave`, `film_started` and `film_watched` (`film`, `place`: `front`,
`dialog` or `card`, a task card's popup, `percent`: 25, 50, 75, 95 of the film really played) and
`download_clicked` (`to`). They go to the app's
project with `edition: "site"`: the app's dashboard leaves that edition out,
the dashboard "ByteRipper website" shows only it. The film on the front page
starts by itself, so `front` is not a reader's choice. Nothing is stored in the
browser, so a person cannot be followed from page to page: visits are counted by
`entry`, true on a page not opened from another page of the site. The country
and the city come from the IP address, which the project does not keep; PostHog's
"Cookieless tracking" would lose it. With an empty `TOKEN` nothing is loaded or sent.

Not counted: robots that name themselves, browsers driven by a program, any
address but the published one, and a browser that once opened the site with
`?nostat=1` (`?nostat=0` counts it again). The SDK, `posthog.js`, is copied
from the web edition's `node_modules` by the build.
