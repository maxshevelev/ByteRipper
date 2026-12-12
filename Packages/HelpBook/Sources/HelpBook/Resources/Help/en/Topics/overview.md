# What ByteRipper Is For

> A hex editor for firmware images, built around the comparison of two dumps at equal addresses.

@covers window.empty-state
@covers window.empty-state.release-notes
@covers app.update-offer
@covers menu.app.check-for-update
@covers window.empty-state.recent-files
@covers menu.help.book
@covers toolbar.help
@covers menu.view.full-screen

ByteRipper opens one or two binary files, displays every byte of them and allows every byte to be edited. When two files are open it compares them **byte by byte at the same address** and marks every address at which they disagree.

The files it is designed for are firmware dumps: the contents of a BIOS chip, an embedded controller or an ME region, read from a board with a programmer or obtained as a file.

## What the program does

- Compares two images and reports every address at which they differ.
- Reports the proportion of an image that differs, and moves between the differing areas.
- Edits individual bytes and writes the result back to a file.
- Decodes the structure of a firmware image — its regions, its volumes, its Intel ME partitions — and reports what it contains and whether the structures are internally consistent.
- Extracts a part of an image — a region, a module, a decompressed section — as a separate document, and writes it back.

## What the program does not do

ByteRipper compares by absolute address only. It does not search for the same block of bytes at a different address, and it does not shift one file against the other to reduce the number of differences reported.

This is a deliberate property. A flash dump has a fixed layout in which an address is a position on the chip: a byte that has moved is at the wrong address, and the presence of an identical byte nearby does not alter that. A comparison that aligned two dumps against each other would conceal exactly the discrepancies the comparison is performed to find.

! ByteRipper does not communicate with a programmer and does not write to hardware. It edits files. Reading a chip and writing it back are performed by the programmer.

## What the landing screen shows

On a window with no file open, below the version, the landing screen shows the opening paragraph of the notes of the newest published release: of the build running, or of a newer release when one has been published. To the left of the release notes stand the recent files — the same list as **File ▸ Open Recent**, one click on a row opens the file. When the window has bookmarks, they take that place instead. The complete notes are on the release's page on github.com.

## New versions

At launch, and once a day while it runs, ByteRipper asks github.com whether a newer version has been published. When one has, a dialog names it as soon as ByteRipper is the active application, together with the version installed and the opening paragraph of its release notes — the same paragraph the landing screen shows. **Install and Relaunch** downloads the new version, checks that it is signed by the developer of ByteRipper and accepted by macOS, and starts it in place of the installed one, which is moved to the Trash. Unsaved changes are asked about first, as on any quit. A copy that cannot replace itself — one started from the disk image, or in a folder the user may not change — offers **Open Release Page** instead. Each version is offered once: after either answer the same version is not offered again, the next one is. Without a connection to the internet nothing is shown.

**Check for Update…** in the ByteRipper menu asks at once and always answers: it offers a newer version, even one offered before, or says that the version installed is the latest, or why the check failed.

## Reaching this book

The **?** in the toolbar opens the same short list as the **Help** menu: this page, the first comparison, the editing constraints and the glossaries. ⌘? opens the book at this page from anywhere in the application.

## Where to go next

- [[topic:first-comparison|Your First Comparison]] — the comparison of two files, step by step.
- [[topic:hex-view|Reading the Hex View]] and [[topic:colors|What the Colours Mean]].
- [[topic:tools-overview|The Tool Panels]] — decoding the structure of an image rather than only its differences.
- [[topic:bench-safety|Constraints on Editing an Image]] — the properties of a firmware image that limit what may be changed in it.
