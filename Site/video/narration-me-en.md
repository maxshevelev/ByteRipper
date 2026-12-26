# The film on the ME region: the voice-over

Made from `narration-me.json`, which holds it with its timing in the scenes; edit it there. Reviewed by ByteRipper Translator.


## Scene 0

The M-E region is the part of Intel firmware that decides whether the board starts at all. Byte Ripper shows what matters in it in one summary.
We open a BIOS dump with an M-E region. It comes from an ASUS laptop.
The analyzer is in the Tools menu: M-E Analyzer.
The program reads every generation: M-E two to ten, C-S-M-E eleven to twenty-one, T-X-E and S-P-S.
The first row is the firmware family and version. Here it is C-S-M-E sixteen point one.
The state Initialized means the region was read from a board that has already run.
The E-O-M row shows that manufacturing mode will close at the first boot, as the descriptor's access rights decide.
Next is the Boot Guard profile the image is built for. Here it is profile five, F-V-M-E.
And the last row: R-P-M-C is enabled, so the platform binds the flash chip to the chipset.

## Scene 1

Now we compare one board before and after its first boot. The state Configured is a clean M-E region.
The manufacturer's settings are in place, and the M-E has not yet run in this region.
The configuration tab has one column, F-I-T-C, with the manufacturer's settings.
And this is a dump of the same board after it was powered on. The state is now Initialized.
An M-F-S column has appeared: the M-E has run and written its own data.
Such a region belongs to its board. Another board, even of the same model, needs a clean region.

## Scene 2

A closer look at the configuration. The F-I-T-C column holds the manufacturer's settings, as set when the image was built.
The M-F-S column holds the same settings in the M-E file system.
A difference is shown in bold. Here E-O-M is off in F-I-T-C and on in M-F-S.
The icon beside a setting opens its description.
The program reads the configuration for C-S-M-E eleven to sixteen, and eighteen.

## Closing card

Byte Ripper.
It shows the version, state, E-O-M, Boot Guard, R-P-M-C and configuration of the M-E region. For Windows, macOS and the browser.
