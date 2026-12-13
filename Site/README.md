# The website

https://maxshevelev.github.io/ByteRipper/ — the page and the short films of ByteRipper. Windows, macOS and browser; Russian and English.

`main` holds what is written by hand. The films and pictures are made by the scripts here and live only on the `gh-pages` branch, which is always one commit, so replaced films do not pile up in the history.

1. `demo/sanitize_lenovo.py SOURCE demo/Lenovo_BIOS_16MB.bin` — a copy of a dump with a made-up serial number, UUID and Windows key. Never film a real one, never commit either.
2. `STEPS=$PWD/demo/steps-serial.mjs node demo/shoot.mjs ru` (and `en`) — drives the built web edition (`../../ByteRipperWeb/dist`, or `$BYTERIPPERWEB_DIST`) in headless Chrome and takes the frames into `shots/`.
   The front page's animation: `SCENE=me NODROP=1 FILM=hero/me STEPS=$PWD/demo/steps-hero.mjs node demo/shoot.mjs ru`, the same for `cmp` (its two dumps are `demo/Board_1.bin` and `demo/Board_2.bin`), `ucode` and `pic` (with `NODROP=1`; it opens `demo/GL703GE.318`, the ASUS update file with the ROG logo); `me` opens `demo/CSME_15.bin`; then `FILM=hero node video/render.mjs ru`.
   The microcode film: `NODROP=1 FILM=microcode STEPS=$PWD/demo/steps-microcode.mjs node demo/shoot.mjs ru` (it opens `demo/Board_BIOS_32MB.bin`, a 32 MB Coffee Lake dump whose microcode area is full), then `FILM=microcode node video/render.mjs ru`. The film on two chips: the same with `FILM=segments` and `demo/steps-segments.mjs`; it opens `demo/SPI_C84017_64Mbit.orig.bin` (8 MB, first) and `demo/SPI_207018_128Mbit.orig.bin` (16 MB), joined, sanitized and cut again at 8 MB. The tour of the program: `NODROP=1 FILM=inside` and `demo/steps-inside.mjs`, on `demo/Lenovo_BIOS_16MB.bin`, run three times per language: plain, then with `SCENE=caret`, then with `SCENE=bracket PICK=4`. The films share the engine `video/stage-film.html`; the scenes of each are in `video/scenes-FILM.js`.
3. `node video/render.mjs ru` — the film, from `video/stage.html`, into `page/`. With times after the language (`12,32`) it takes single frames into `video/`; the poster is the one at 32 s.
4. `./publish.sh` — puts `page/` on `gh-pages`.

The download buttons ask GitHub for the newest release and take its `-setup.exe` and `.dmg`; release assets must keep those endings.

Texts are reviewed by the project's translation rules (`Design/LOCALIZATION.md`) before they are published.

## Rules for every film

1. **An outline sits exactly on its object.** Its rectangle comes from the page (a menu item's own borders) or is measured from the program's own highlight in the frame, never computed from a grid or a label. It leaves the highlight's colour visible.
2. **The control that is used is in the frame**: a menu is shown together with the button that opened it, and the chosen item is highlighted under the pointer before the click.
3. **The pointer leads the eye.** At each key step it goes to the place the caption speaks of, and stops beside it without covering it.
4. **A pause after each key step**, long enough to read the caption and find the place; and 2.2 s of rest on the last frame of a scene before the next title.
5. **A caption says what the viewer can see.** A comparison ("shorter", "changed") needs a difference visible at a glance; otherwise choose another example.
6. **A value is brought close**: text or bytes to be read are zoomed until they can be read, then the camera goes back.
7. **The film ends on the closing card** (`Z.end`): the logo, one sentence on what the film showed, the platforms and the address. It stays to the last frame.
8. Serial numbers, UUIDs and keys are made up.
9. Before a render, look at a still of every outline in both languages; after it, at a contact sheet of the whole film.
