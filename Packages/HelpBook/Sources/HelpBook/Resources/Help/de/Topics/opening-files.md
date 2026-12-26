@source-sha 46ae03c43b23c882af2f107482dc850514d6ee581212cad890aab9024771c2a7
# Dateien öffnen: ein Bereich oder zwei

> Ein Tab enthält zwei Dateibereiche. Eine Datei ist schlicht ein Editor; eine zweite Datei fügt den Vergleich hinzu. Bearbeiten geht in beiden Bereichen, so oder so.

Wie viele der beiden Bereiche eine Datei enthalten, entscheidet, was das Fenster ist:

- **Eine Datei offen** — Einzeldatei-Modus. Das Fenster ist ein Hex-Editor für diese Datei; Bearbeiten, Suchen und die Werkzeugbereiche arbeiten wie gewohnt.
- **Zwei Dateien offen** — Vergleichsmodus. Die Dumps stehen nebeneinander (oder übereinander, siehe **Darstellung ▸ Fensteraufteilung wechseln**), und jedes abweichende Byte ist gefärbt.

Der zweite Bereich ist optional. Außer dem Vergleich selbst braucht nichts eine zweite Datei.

## Wege, einen Dump zu öffnen

- **Ablage ▸ Öffnen…** (⌘O). Die Datei ersetzt den **aktiven** Bereich; einen zweiten Bereich legt der Befehl nicht von selbst an. Nur wenn beide Bereiche leer sind, füllen die ersten beiden gewählten Dateien sie. Was darüber hinaus gewählt ist, wird nicht geöffnet.
- **Ablage ▸ Vergleichen mit…** (⌥⌘O) öffnet die Datei im anderen Bereich: im freien, sonst im nicht aktiven. So kommt die zweite Datei für den Vergleich hinzu. Bei **Ablage ▸ Benutzte Dokumente** wird die Zeile mit gedrückter ⌥-Taste zum selben Befehl.
- **Ziehen und Ablegen.** Ziehen Sie eine Datei auf das Fenster; die Ablagebänder zeigen, wo sie abgelegt werden kann — diesen Bereich ersetzen, am Anfang oder am Ende anfügen, zum Vergleich öffnen oder in einem neuen Tab öffnen. Solange sich die Datei über dem Fenster befindet, sind alle Bänder halbtransparent sichtbar; das Band unter dem Zeiger ist hervorgehoben, und dort wird die Datei beim Loslassen abgelegt. Zwei Dateien auf einmal: die zweite wird im anderen Bereich geöffnet, sofern dieser frei ist. Über einem Tab ohne Dump — **Agent**, **Anmerkungen**, **Intel-CPUID-Suche**, **Analyseserver** — und über jedem Tab, solange darin ein [[topic:fragments|Fragment-Bereich]] geöffnet ist, gibt es nur eine Ablagefläche: Die Datei wird in einem neuen Tab geöffnet, zwei Dateien in den beiden Bereichen des neuen Tabs zum Vergleich.
- **Ablage ▸ Benutzte Dokumente** — die Dumps, die Sie zuletzt offen hatten. Ist ein Tab ohne Dump aktiv, wird die Datei in einem neuen Tab geöffnet.
- **Aus dem Finder oder dem Dock** — ein Doppelklick oder **Öffnen mit** im Finder, wenn ByteRipper als Programm für die Endung eingetragen ist (siehe [[topic:settings|Einstellungen]]), oder Dateien, die auf das Programmsymbol im Dock gezogen werden. Eine Datei öffnet sich in einem neuen Fenster; ist sie bereits geöffnet, wird stattdessen ihr Fenster nach vorn geholt. Zwei Dateien öffnen sich in einem neuen Fenster nebeneinander, zum Vergleich. Von drei oder mehr Dateien werden die ersten zwei verglichen, die übrigen werden nicht geöffnet. Das neue Fenster ist so breit, wie sein Inhalt es braucht, und reicht weder unter die Menüleiste noch unter das Dock.
- **Ablage ▸ Neue Datei** (⌘N) legt eine leere unbenannte Datei an — ein Ort, in den sich Bytes einsetzen lassen.

## Bereiche, Tabs und Fenster

Jeder Bereichskopf nennt seine Datei und ob es ungesicherte Änderungen gibt; die Größe steht in der Statuszeile darunter. Das ✕ im Kopf schließt diesen Bereich und lässt den anderen offen. Wird die letzte Datei eines Tabs geschlossen, schließt sich auch der Tab, sofern weitere Tabs geöffnet sind und er weder [[topic:bookmarks|Lesezeichen]] noch [[topic:fragments|Fragment-Bereiche]] enthält; der letzte Tab des Programms bleibt leer geöffnet.

Ein Fenster kann mehrere Tabs enthalten (**Ablage ▸ Neuer Tab**, ⌘T), jeder mit einem eigenen Paar Dateibereiche zum Vergleichen. So werden in einem Fenster mehrere voneinander unabhängige Vergleiche geführt: BIOS-Dumps im einen Tab, Dumps des Embedded Controllers im nächsten.

**Ablage ▸ Neues Fenster** (⇧⌘N) öffnet ein Fenster um einen Schritt nach rechts unten versetzt zum vorderen Fenster, wie es bei Mac-Programmen üblich ist. Ein Fenster, das unter das Dock oder über den Bildschirmrand hinaus reichen würde, beginnt wieder am oberen bzw. linken Rand. Das Fenster, das ByteRipper beim Start öffnet, erscheint an der Stelle, an der es beim letzten Beenden des Programms stand.

## Wenn die Datei schon offen ist

Eine Datei ist immer nur an einer Stelle geöffnet, und das Programm setzt das durch:

- **Im anderen Bereich dieses Tabs** — es lehnt ab und nennt den Grund. Dieselbe Datei kann nicht beide Bereiche belegen, eine Datei lässt sich also nicht mit sich selbst vergleichen. Ungesicherte Änderungen sind ohnehin rot gekennzeichnet; werden zwei Kopien nebeneinander gebraucht, erzeugt **Ablage ▸ Duplizieren** eine.
- **In einem anderen Tab oder Fenster** — es bietet die Wahl: die Datei dort zeigen, wo sie geöffnet ist, oder jenen Bereich in diesen Tab holen.
- **Im selben Bereich** — es liest die Datei neu vom Volume. Hält der Bereich ungesicherte Änderungen, fragt es vorher, da das Neulesen sie verwirft.

! Die Datei in einem Bereich mit ungesicherten Änderungen zu ersetzen, verlangt eine Bestätigung. Verworfene Änderungen lassen sich nicht wiederherstellen.

Siehe auch: [[topic:join-duplicate|Zusammenfügen und Duplizieren]], [[topic:large-files|Große Dumps]].
