# Usage Statistics

> With your agreement, ByteRipper sends its author anonymous statistics on which of its functions are used. Nothing from your files is ever part of them.

@covers settings.general.usage-statistics
@covers alert.usage-statistics

At the first launch ByteRipper asks once whether it may send them. Closing the question with **Don't Send** means no; nothing is sent until you agree. **Settings ▸ General ▸ Send anonymous usage statistics** changes the answer at any time, and switching it off also discards the anonymous number that told this installation's reports apart.

## What is sent

- The menu commands given, and whether from the menu or by their key. A command repeated within two seconds, such as **⌘G** through the matches, counts once.
- That a file was opened, its size class (up to 1, 4, 8, 16 or 32 MB, or larger), and whether two files are being compared.
- Which tool is chosen for a tab.
- That a search was started, and its kind: bytes, Smart Search or text in the code panel.
- The version of ByteRipper and of macOS, the language of the interface, and the country, derived from the network address; the address itself is not kept.
- When ByteRipper crashes, the report of the crash, sent at the next launch.

## What is never sent

File names and folders, the contents of files, addresses, search texts, notes, bookmark names, what is typed into any field, and anything an agent reads or writes. The reports carry no name, e-mail or account: the installation is told apart only by a random number.
