@source-sha 40da7bbbac14f03a111687c19f99dbc4103c42a5d2c8a6c3bc2ec5eadf3e78e4
# Kurzbefehle

> Einstellungen ▸ Kurzbefehle — auf welche Tasten die Menübefehle reagieren: die des Programms, die von HxD oder ein eigener Satz.

Das Menü **Profil** legt fest, auf welchen Satz von Kurzbefehlen die Menüs reagieren. Die Wahl gilt sofort und in allen Fenstern. Diese Hilfe nennt die Tasten des Profils „Standard“.

## Profile

- **Standard** — die Kurzbefehle des Programms; wo das System eine übliche Belegung hat, gilt diese: **⌘G** sucht den nächsten Treffer, **⌘L** springt zu einer Adresse, **⌘V** setzt Daten über die vorhandenen Bytes ein.
- **HxD** — die Kurzbefehle von HxD für Windows, für alle, die an dieses Programm gewöhnt sind. Der Strg-Taste von HxD entspricht auf dem Mac ⌘.
- **Eigenes** — ein eigener Satz, ausgehend von „Standard“ oder von HxD.

HxD belegt folgende Befehle anders:

- **Nächstes suchen** — **F3** statt ⌘G; **Vorheriges suchen** — **⇧F3** statt ⇧⌘G.
- **Gehe zu Offset…** — **⌘G** statt ⌘L.
- **Einsetzen mit Verschieben…** — **⌘V**; **Einsetzen**, das die vorhandenen Bytes überschreibt, liegt dann auf **⌘B**.
- **Bytes löschen…** — **⌦** (Entf auf einer PC-Tastatur).
- **Block auswählen…** — **⌘E**. **Auswahl suchen** hat in HxD keinen Kurzbefehl.
- **Wiederholen** — **⌘Y** statt ⇧⌘Z.

Für „Ersetzen“ und „Offset kopieren“ aus HxD gibt es in diesem Programm keine Entsprechung. Auf den meisten Mac-Tastaturen steuern die Funktionstasten Helligkeit und Lautstärke; F3 ist dann zusammen mit Fn zu drücken, sofern in den Tastatureinstellungen von macOS „Die Tasten F1, F2 usw. als Standard-Funktionstasten verwenden“ nicht eingeschaltet ist.

## Einen Kurzbefehl ändern

1. Den Kurzbefehl eines Befehls in der Liste anklicken oder den Befehl auswählen und Return drücken.
2. Die neue Tastenkombination drücken. **⌫** lässt den Befehl ohne Kurzbefehl, **Esc** bricht die Eingabe ab.

„Standard“ und HxD selbst ändern sich nie. Ein Kurzbefehl, der bei gewähltem mitgeliefertem Profil geändert wird, geht in eine Kopie dieses Profils, die zum Profil „Eigenes“ wird; enthält „Eigenes“ bereits eigene Änderungen, fragt das Programm, bevor es sie ersetzt. Im Profil „Eigenes“ erscheinen geänderte Kurzbefehle fett. **Kurzbefehl entfernen** lässt den ausgewählten Befehl ohne Kurzbefehl, **Wiederherstellen** gibt ihm den Kurzbefehl des Profils zurück, von dem „Eigenes“ ausging, und **Eigenes zurücksetzen auf** legt das Profil „Eigenes“ neu aus „Standard“ oder HxD an.

Das Feld über der Liste zeigt nur die Befehle, deren Name oder Kurzbefehl den eingegebenen Text enthält.

Ein Buchstabe, eine Ziffer oder eine Pfeiltaste braucht ⌘ oder ⌃: Ohne sie wird die Taste in den Dump oder in ein Textfeld eingegeben. Pfeiltasten mit ⌘ und ⇧⌘ bewegen den Cursor im Dump und lassen sich keinem Befehl zuweisen. Funktionstasten und ⌦ sind auch ohne Sondertaste zulässig.

## Konflikte

Ein Kurzbefehl kann zwei Befehlen zugewiesen sein — meist während er von einem Befehl auf einen anderen verlegt wird. Beide Befehle werden rot mit ⚠ markiert, die Zeile unter der Liste weist darauf hin, und **Nächster Konflikt** wählt sie nacheinander aus. Solange der Konflikt besteht, wirkt die Taste nur für den Befehl, der in der Menüleiste zuerst steht; beim anderen zeigt das Menü keinen Kurzbefehl.

## Textfelder

In der Suchleiste, in Formularen und in Notizen wirken ⌘X, ⌘C, ⌘V, ⌘A, ⌘Z, ⇧⌘Z und ⌦ stets auf den Text, gleich welchem Befehl das Profil sie zuweist. Unter HxD setzt ⌘V in einem Feld Text ein und fügt im Dump Bytes mit Verschieben ein. Funktionstasten erreichen das Menü auch aus einem Textfeld: F3 sucht aus der Suchleiste den nächsten Treffer.
