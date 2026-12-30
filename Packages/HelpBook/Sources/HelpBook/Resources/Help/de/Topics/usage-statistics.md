@source-sha ee9a05dfc4aafd61659cd1fec457fe291f44bd6e4ba3a9167c3916ed9aa38391
# Nutzungsstatistik

> ByteRipper sendet seinem Autor eine anonyme Statistik darüber, welche Funktionen des Programms verwendet werden. Daten aus Ihren Dateien sind nie Teil davon, und das Senden lässt sich abschalten.

@covers settings.general.usage-statistics

Nach der Installation ist die Statistik eingeschaltet. **Einstellungen ▸ Allgemein ▸ Anonyme Nutzungsstatistik senden** schaltet sie jederzeit ab: Ab dann wird nichts mehr gesendet, und die anonyme Nummer, an der die Berichte dieser Installation zu unterscheiden waren, wird gelöscht.

## Was gesendet wird

- Die aufgerufenen Menübefehle und ob sie über das Menü, per Tastenkombination oder über eine Schaltfläche der Symbolleiste kamen. Ein innerhalb von zwei Sekunden wiederholter Befehl, etwa **⌘G** durch die Treffer, zählt einmal.
- Dass eine Datei geöffnet wurde, ihre Größenklasse (bis 1, 4, 8, 16 oder 32 MB oder größer) und ob zwei Dateien verglichen werden.
- Welches Werkzeug für einen Tab gewählt wird und welche seiner Bedienelemente verwendet werden: Suchen, Schaltflächen, Filter, Ansichten und eingeblendete Informationen. Nie, wonach gesucht wurde, und nie, welcher Knoten, Eintrag oder Parameter betroffen war.
- Wie **Clear ME** und **Unlock FD** ausgegangen sind: ausgeführt, abgebrochen, vom Programm abgelehnt oder fehlgeschlagen. Nie der Grund und nie der Inhalt der Datei.
- Dass eine Suche gestartet wurde, und ihre Art: Bytes, intelligente Suche oder Text im Code-Bereich; ob ein Bytemuster Platzhalter enthält; wofür die intelligente Suche den Text hielt und in welcher Kodierung sie ihn fand. Die Schritte durch die Treffer und die Nutzung der Ergebnistabelle.
- Welche Seiten und Glossareinträge der Hilfe geöffnet werden und auf welchem Weg: über die Schaltfläche ?, das Menü „Hilfe“, ein Glossar-Popover, das Inhaltsverzeichnis, die Suche in der Hilfe, einen Verweis oder „Zurück“ und „Vorwärts“.
- Wie Anmerkungen genutzt werden: hinzugefügt, verschoben, gelöscht, ihre Stelle angezeigt, das Fenster „Anmerkungen“ geöffnet; und wie viele es gibt, von Hand und von einem Agenten angelegt.
- Einmal je Start die geltenden Einstellungen: Sprache und Erscheinungsbild, das Wiederherstellen der Arbeitssitzung, die Einstellungen des Agenten, die Anzeige im Code-Bereich, die Anordnung der Bereiche, die Wortgröße, der Verlauf zum Widerrufen, wo die bevorzugten Muster liegen und wie viele es sind.
- Welche Werkzeuge ein Agent aufruft und wie oft, und über welche Art von Client er arbeitet.
- Die Version von ByteRipper und von macOS, die Sprache der Oberfläche und der aus der Netzwerkadresse abgeleitete Standort: das Land und, soweit sie sich bestimmen lassen, Region, Stadt, Postleitzahl und ungefähre Koordinaten. Die Adresse selbst wird nicht gespeichert.
- Bei einem Absturz von ByteRipper der Absturzbericht, gesendet beim nächsten Start. Pfade zu Dateien und Ordnern werden daraus entfernt.

## Was nie gesendet wird

Datei- und Ordnernamen, Dateiinhalte, Adressen in Dateien, Suchtexte, Notizen, Lesezeichennamen, alles, was in ein Feld eingegeben wird, und alles, was ein Agent liest oder schreibt. Die Berichte enthalten keinen Namen, keine E-Mail-Adresse und kein Konto: Die Installation wird nur durch eine Zufallsnummer unterschieden.
