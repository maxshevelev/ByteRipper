@source-sha 8ca47cb74c95c81acee177b2e6a2d8ec500eae3d19fd3c8649013757329c15cd
# Nutzungsstatistik

> ByteRipper sendet seinem Autor eine anonyme Statistik darüber, welche Funktionen des Programms verwendet werden. Daten aus Ihren Dateien sind nie Teil davon, und das Senden lässt sich abschalten.

@covers settings.general.usage-statistics

Nach der Installation ist die Statistik eingeschaltet. **Einstellungen ▸ Allgemein ▸ Anonyme Nutzungsstatistik senden** schaltet sie jederzeit ab: Ab dann wird nichts mehr gesendet, und die anonyme Nummer, an der die Berichte dieser Installation zu unterscheiden waren, wird gelöscht.

## Was gesendet wird

- Die aufgerufenen Menübefehle und ob sie über das Menü oder per Tastenkombination kamen. Ein innerhalb von zwei Sekunden wiederholter Befehl, etwa **⌘G** durch die Treffer, zählt einmal.
- Dass eine Datei geöffnet wurde, ihre Größenklasse (bis 1, 4, 8, 16 oder 32 MB oder größer) und ob zwei Dateien verglichen werden.
- Welches Werkzeug für einen Tab gewählt wird und welche seiner Bedienelemente verwendet werden: Suchen, Schaltflächen, Filter, Ansichten und eingeblendete Informationen. Nie, wonach gesucht wurde, und nie, welcher Knoten, Eintrag oder Parameter betroffen war.
- Dass eine Suche gestartet wurde, und ihre Art: Bytes, intelligente Suche oder Text im Code-Bereich.
- Welche Seiten und Glossareinträge der Hilfe geöffnet werden und auf welchem Weg: über die Schaltfläche ?, das Menü „Hilfe“, ein Glossar-Popover, das Inhaltsverzeichnis, die Suche in der Hilfe, einen Verweis oder „Zurück“ und „Vorwärts“.
- Die Version von ByteRipper und von macOS, die Sprache der Oberfläche und das Land, abgeleitet aus der Netzwerkadresse; die Adresse selbst wird nicht gespeichert.
- Bei einem Absturz von ByteRipper der Absturzbericht, gesendet beim nächsten Start. Pfade zu Dateien und Ordnern werden daraus entfernt.

## Was nie gesendet wird

Datei- und Ordnernamen, Dateiinhalte, Adressen, Suchtexte, Notizen, Lesezeichennamen, alles, was in ein Feld eingegeben wird, und alles, was ein Agent liest oder schreibt. Die Berichte enthalten keinen Namen, keine E-Mail-Adresse und kein Konto: Die Installation wird nur durch eine Zufallsnummer unterschieden.
