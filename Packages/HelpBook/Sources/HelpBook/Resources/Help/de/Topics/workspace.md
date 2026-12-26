@source-sha 32d7961f410290d48c5753426975d53e717436d455d114d40d1925a83e6154c9
# Der Arbeitsbereich

> Bei eingeschalteter Einstellung öffnet ByteRipper beim Start, was beim Beenden geöffnet war.

Die Einstellung heißt **Arbeitsbereich beim Start wiederherstellen** und befindet sich in den [[topic:settings|Einstellungen ▸ Allgemein]]. Nach der Installation ist sie ausgeschaltet: Am Reparaturplatz ist jeder Auftrag eine andere Platine, und Dumps eines früheren Auftrags, die sich von selbst öffnen, wären hinderlich.

## Was wiederhergestellt wird

- Die Fenster und ihre Tabs in ihrer Reihenfolge, Größe und Lage; vorn liegt derselbe Tab.
- In jedem Tab File A und File B, der aktive Bereich und die Lage der Trennlinie zwischen ihnen.
- In jedem Bereich die Adresse in der obersten Bildschirmzeile, Cursor und Auswahl, die Hex- oder Textspalte und der Einfügemodus.
- Die [[topic:bookmarks|Lesezeichen]] und die [[topic:segments|Segmente]]: Schnitte, Namen und die Verknüpfungen der Segmente mit den Dateien, aus denen sie zusammengefügt wurden.
- Die [[topic:fragments|Fragment-Bereiche]] samt dem, der vorn lag, sowie Teile, die in eigene Tabs verschoben wurden. Ein Teil wird nicht als Bytes gespeichert, sondern erneut aus seiner Datei entnommen; er zeigt daher deren aktuellen Inhalt und lässt sich weiterhin zurückschreiben, gleich in welchem Tab oder Fenster diese Datei liegt.
- **Nie gesicherte Dokumente** — eine neue Datei, ein Zusammenfügen, ein Duplikat, auch wenn es einen Namen erhalten hat — mit ihren Bytes und weiterhin ungesichert, sowie Teile mit Änderungen, die noch nicht in ihre Datei zurückgeschrieben sind, samt diesen Änderungen. Sie werden während der Arbeit neben dem Arbeitsbereich aufbewahrt, gehen daher auch bei einem unplanmäßigen Ende nicht verloren, und beim Beenden fragt das Programm nicht nach ihnen.
- **Ungesicherte Änderungen an Dateien auf dem Datenträger**, die rot und weiterhin ungesichert zurückkehren, wie sie waren. Neben dem Arbeitsbereich werden nur die geänderten Bytes aufbewahrt, keine Kopie der Datei. Wie nie gesicherte Dokumente gehen sie bei einem unplanmäßigen Ende nicht verloren, und beim Beenden fragt das Programm nicht nach ihnen. Die Änderungen werden nur dann wieder auf die Datei gelegt, wenn es dieselbe Datei ist, an der sie vorgenommen wurden (siehe unten).
- **Der Widerrufsverlauf** jedes Dokuments — Dateien auf dem Datenträger, nie gesicherte Dokumente, Teile — mit dem, was sich noch wiederholen lässt. Nach einem Neustart widerruft ⌘Z die Änderungen von davor: Die Schnitte der Segmente kehren mit ihnen zurück, das Widerrufen eines Zusammenfügens verbindet das Dokument wieder mit seiner Datei, und das Widerrufen bis zum auf dem Datenträger gesicherten Stand macht eine Datei wieder ungeändert. Der Verlauf hält sich an die Grenzen, die unter [[topic:editing|Bytes bearbeiten]] festgelegt sind. Der Name eines Schritts im Menü „Bearbeiten“ bleibt in der Sprache, in der das Programm lief, als die Änderung vorgenommen wurde.
- Das [[topic:notes|Anmerkungen-Fenster]] an seinem Platz zwischen den Tabs oder als eigenes Fenster, mit den Karten, die ausgewählt waren.
- Die Tabs [[topic:agent|Agent]], [[topic:cpuid-lookup|Intel-CPUID-Suche]] und [[topic:code-analyses|Analyseserver]], jeder an seinem Platz zwischen den Tabs oder als eigenes Fenster.
- Die [[topic:minimap|Minimap]], die Suchleisten des Tabs und aller Fragment-Bereiche samt Muster und Einstellung zur Groß-/Kleinschreibung sowie der Werkzeugbereich mit dem darin gewählten Knoten oder der gewählten Zeile und den geöffneten Zweigen des UEFI-Baums.
- Im [[topic:code-panel|Code-Bereich]] der Such-Tab, sofern er angezeigt war, mit Muster, den Einstellungen **Groß-/Kleinschreibung beachten** und **Ganzes Wort** sowie dem Suchbereich. Beim Öffnen des Bereichs wird die Suche erneut ausgeführt; das Ergebnis entspricht daher dem Code des Moduls zu diesem Zeitpunkt.

## Was nicht wiederhergestellt wird

- Die Verbindung eines Teils mit seiner Datei, wenn diese Datei fehlt oder sich geändert hat: Der Teil kehrt mit seinen Änderungen als nie gesichertes Dokument zurück.
- Der Verlauf von Zurück / Vorwärts und die Ergebnisse von Search All.
- Einstellungen wie Schrift, Wortbreite und Anordnung der Bereiche. Sie werden getrennt gespeichert und gelten ohnehin.

## Wann der Arbeitsbereich geschrieben wird

Fortlaufend: alle paar Sekunden, solange das Programm im Vordergrund ist, beim Wechsel in den Hintergrund, beim Schließen eines Fensters und beim Beenden. Das Schließen des letzten Fensters beendet ByteRipper genau wie **⌘Q**, und der Arbeitsbereich behält dieses Fenster. Das Ausschalten der Einstellung löscht den gespeicherten Arbeitsbereich. Das Schreiben geschieht im Hintergrund und hält das Programm nie auf; Beenden sowie das Schließen und Sichern eines Projekts erfolgen, sobald der Arbeitsbereich geschrieben ist. Dauert das länger als einen Augenblick, zeigt das Fenster im Vordergrund es währenddessen an.

Der Arbeitsbereich liegt in `~/Library/Application Support/ByteRipper/Workspace` und verlässt diesen Mac nicht.

## Geänderte und fehlende Dateien

Beim Start wird jede Datei mit der Größe und dem Änderungsdatum verglichen, die sie hatte, als der Arbeitsbereich geschrieben wurde. Eine Datei, über der ungesicherte Änderungen aufbewahrt werden, wird zusätzlich nach ihrem Inhalt verglichen (SHA-256): Ein Kopieren oder eine Datensicherung ändert das Datum einer Datei, ohne ein Byte zu ändern. Eine Datei, bei der sich nur das Datum geändert hat, behält daher ihre Änderungen, und eine Datei mit anderen Bytes gilt als geändert, auch wenn ihr Datum gleich geblieben ist. Das Lesen einer Datei von mehreren Gigabyte dauert einige Sekunden, ebenso das Zurücklesen eines langen Verlaufs, der für sie aufbewahrt wird.

Bis alles wiederhergestellt ist, zeigt ein Fenster über dem Programm den aktuellen Schritt, das gerade geöffnete Dokument und den Fortschritt. Das Programm lässt sich so lange nicht bedienen. Das Fenster schließt sich von selbst.

- Eine Datei, die nicht mehr unter ihrem Pfad liegt, wird nicht geöffnet.
- Eine geänderte Datei wird geöffnet. Ist sie kürzer geworden, gehen Cursor und Bildschirm auf ihre letzte Adresse, und Lesezeichen hinter ihrem Ende werden entfernt. Ihre ungesicherten Änderungen, ihre Segmente, ihre Teile und der Zustand ihres Werkzeugbereichs werden nicht wiederhergestellt: Sie beziehen sich auf andere Bytes und würden auf falsche Stellen zeigen.

In beiden Fällen nennt eine Meldung nach der Wiederherstellung die betroffenen Dateien.

Was sich nicht öffnen ließ – eine Datei, die nicht mehr unter ihrem Pfad liegt, und ein Teil, aus dem nichts zu entnehmen war –, bleibt im gespeicherten Arbeitsbereich, und beim nächsten Start wird es erneut versucht: Eine Datei, die wieder an ihrem Pfad liegt, öffnet sich dann. **Nicht Geöffnetes vergessen** in der Meldung entfernt es. Vor jeder Wiederherstellung wird die Datei des Arbeitsbereichs in den Ordner `Before restore` daneben kopiert; die Kopie einer Wiederherstellung, bei der sich nicht alles öffnen ließ, bleibt erhalten, bis eine Wiederherstellung alles öffnet.

Ebenso werden die Änderungen geprüft, die ByteRipper neben dem Arbeitsbereich aufbewahrt. Änderungen, die sich nicht genau so zurücklesen lassen, wie sie geschrieben wurden – die Dateien neben dem Arbeitsbereich sind beschädigt –, werden nicht angewendet: Die Datei öffnet sich so, wie sie auf dem Datenträger liegt, ein Teil so, wie seine Datei ihn enthält, und ein Dokument ohne Datei wird nicht geöffnet. Die Meldung nach der Wiederherstellung nennt sie. Führt der aufbewahrte Verlauf nicht mehr bis zu seinem Anfang zurück, kehrt der Inhalt so zurück, wie er war, jedoch ohne die Schritte, ihn zu widerrufen, und auch darauf weist die Meldung hin.

Ein Code-Bereich, dessen Analyse sich nicht lesen lässt, öffnet sich als die Bytes seines Moduls, und die Warnung nennt den Grund. Der Bereich bleibt im Arbeitsbereich oder im Projekt gespeichert, und beim nächsten Start wird es erneut versucht. Ist die Analyse endgültig entfernt, erscheint die Warnung bei jedem Start, bis der Tab oder der Bereich geschlossen wird.

## Andere Versionen von ByteRipper

Eine Version von ByteRipper stellt den Arbeitsbereich wieder her, den eine frühere Version geschrieben hat; was in ihr neu hinzugekommen ist, beginnt einfach leer.

Einen Arbeitsbereich, den eine neuere Version geschrieben hat, lässt das Programm unberührt: Lesen kann es ihn nicht, und ihn zu überschreiben würde diese Arbeit vernichten. Beim Start weist eine Meldung darauf hin, und bis zum Beenden wird kein Arbeitsbereich gespeichert: Das Programm öffnet sich mit einem leeren Fenster und fragt beim Beenden nach ungesicherten Änderungen wie bei ausgeschalteter Einstellung. Beim nächsten Start findet die neuere Version ihren Arbeitsbereich unverändert vor.

## Eine Datei aus dem Finder öffnen

Wird ByteRipper durch das Öffnen einer Datei im Finder gestartet, wird zuerst der Arbeitsbereich wiederhergestellt, und die Datei öffnet sich in einem neuen Fenster. Eine Datei, die im Arbeitsbereich bereits geöffnet ist, wird nicht ein zweites Mal geöffnet: Ihr Fenster wird nach vorn geholt.
