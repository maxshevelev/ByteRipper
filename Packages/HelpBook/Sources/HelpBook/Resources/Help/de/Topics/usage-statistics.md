@source-sha 04dd7d83f68715ef537052875b1fc1f17b9c79cb41bf3a4592af31ed6f4f51f1
# Nutzungsstatistik

> Mit Ihrer Zustimmung sendet ByteRipper seinem Autor eine anonyme Statistik darüber, welche Funktionen des Programms verwendet werden. Daten aus Ihren Dateien sind nie Teil davon.

@covers settings.general.usage-statistics
@covers alert.usage-statistics

Beim ersten Start fragt ByteRipper einmal, ob die Statistik gesendet werden darf. **Nicht senden** bedeutet Ablehnung; solange keine Zustimmung vorliegt, wird nichts gesendet. **Einstellungen ▸ Allgemein ▸ Anonyme Nutzungsstatistik senden** ändert die Entscheidung jederzeit. Beim Ausschalten wird auch die anonyme Nummer gelöscht, an der die Berichte dieser Installation zu unterscheiden waren.

## Was gesendet wird

- Die aufgerufenen Menübefehle und ob sie über das Menü oder per Tastenkombination kamen. Ein innerhalb von zwei Sekunden wiederholter Befehl, etwa **⌘G** durch die Treffer, zählt einmal.
- Dass eine Datei geöffnet wurde, ihre Größenklasse (bis 1, 4, 8, 16 oder 32 MB oder größer) und ob zwei Dateien verglichen werden.
- Welches Werkzeug für einen Tab gewählt wird.
- Dass eine Suche gestartet wurde, und ihre Art: Bytes, intelligente Suche oder Text im Code-Bereich.
- Die Version von ByteRipper und von macOS, die Sprache der Oberfläche und das Land, abgeleitet aus der Netzwerkadresse; die Adresse selbst wird nicht gespeichert.
- Bei einem Absturz von ByteRipper der Absturzbericht, gesendet beim nächsten Start.

## Was nie gesendet wird

Datei- und Ordnernamen, Dateiinhalte, Adressen, Suchtexte, Notizen, Lesezeichennamen, alles, was in ein Feld eingegeben wird, und alles, was ein Agent liest oder schreibt. Die Berichte enthalten keinen Namen, keine E-Mail-Adresse und kein Konto: Die Installation wird nur durch eine Zufallsnummer unterschieden.
