@source-sha f0574b9061b10a8a647fac331cd0d59fac369b3c1d857f153f6d63163390806e
# Kurzbefehle

> Einstellungen ▸ Kurzbefehle — auf welche Tasten die Menübefehle reagieren: die des Programms, die von HxD oder ein benutzerdefinierter Satz.

Das Menü **Profil** legt fest, auf welchen Satz von Kurzbefehlen die Menüs reagieren. Die Wahl gilt sofort und in allen Fenstern. Diese Hilfe nennt die Tasten des Profils „Standard“.

## Profile

- **Standard** — die Kurzbefehle des Programms; wo das System eine übliche Belegung hat, gilt diese: **⌘G** sucht den nächsten Treffer, **⌘L** springt zu einer Adresse, **⌘V** setzt Daten über die vorhandenen Bytes ein.
- **HxD** — die Kurzbefehle von HxD für Windows, für alle, die an dieses Programm gewöhnt sind. Der Strg-Taste von HxD entspricht auf dem Mac ⌘.
- **Benutzerdefiniert** — ein eigener Satz auf Grundlage von „Standard“ oder von HxD.

HxD belegt folgende Befehle anders:

- **Nächstes suchen** — **F3** statt ⌘G; **Vorheriges suchen** — **⇧F3** statt ⇧⌘G.
- **Gehe zu Offset…** — **⌘G** statt ⌘L.
- **Einsetzen mit Verschieben…** — **⌘V**; **Einsetzen**, das die vorhandenen Bytes überschreibt, liegt dann auf **⌘B**.
- **Bytes löschen…** — **⌦** (Entf auf einer PC-Tastatur): entfernt die Auswahl oder das Byte am Cursor.
- **Block auswählen…** — **⌘E**. **Auswahl suchen** hat in HxD keinen Kurzbefehl.
- **Wiederholen** — **⌘Y** statt ⇧⌘Z.

Unter HxD ändern ⌘V und ⌦ die Länge der Datei: Die Bytes hinter der Änderung verschieben sich. Wie jede solche Änderung in diesem Programm fragt jede von ihnen zuvor nach, sofern das unter **Allgemein** nicht ausgeschaltet ist ([[topic:editing|Bytes bearbeiten]]). Ist ⌦ keinem Befehl zugewiesen, wie unter „Standard“, füllt die Taste im Überschreibmodus das Byte mit 00, und die Länge bleibt.

Für „Ersetzen“ und „Offset kopieren“ aus HxD gibt es in diesem Programm keine Entsprechung. Auf den meisten Mac-Tastaturen steuern die Funktionstasten Helligkeit und Lautstärke; F3 ist dann zusammen mit Fn zu drücken, sofern in den Tastatureinstellungen von macOS „Die Tasten F1, F2 usw. als Standard-Funktionstasten verwenden“ nicht eingeschaltet ist.

## Einen Kurzbefehl ändern

1. Auf den Kurzbefehl eines Befehls in der Liste doppelklicken oder den Befehl auswählen und Return drücken. An der Stelle des Kurzbefehls erscheint ein Eingabefeld.
2. Die neue Tastenkombination drücken. **⌫** lässt den Befehl ohne Kurzbefehl, **Esc** bricht die Eingabe ab.

Ein Rechtsklick auf einen Befehl öffnet ein Menü mit **Kurzbefehl festlegen…** und **Kurzbefehl entfernen**. **⌫** auf einem ausgewählten Befehl entfernt dessen Kurzbefehl auch ohne Eingabefeld.

„Standard“ und HxD werden nie verändert. Grundlage des benutzerdefinierten Profils ist das mitgelieferte Profil, das vor ihm gewählt war: Wird **Benutzerdefiniert** gewählt oder ein Kurzbefehl geändert, während „Standard“ oder HxD gewählt ist, wird dieses Profil zur Grundlage. Die von Ihnen geänderten Kurzbefehle bleiben erhalten, alle übrigen Befehle haben die Kurzbefehle der Grundlage. Im benutzerdefinierten Profil erscheinen geänderte Kurzbefehle fett. **Kurzbefehl entfernen** lässt den ausgewählten Befehl ohne Kurzbefehl, **Wiederherstellen** gibt ihm den Kurzbefehl der Grundlage zurück. **Benutzerdefiniert neu anlegen aus** verwirft alle Änderungen und macht das benutzerdefinierte Profil zu einer reinen Kopie von „Standard“ oder HxD; das Programm fragt vorher nach.

Das Feld über der Liste zeigt nur die Befehle, deren Name oder Kurzbefehl den eingegebenen Text enthält.

Ein Buchstabe, eine Ziffer oder eine Pfeiltaste braucht ⌘ oder ⌃: Ohne sie wird die Taste in den Dump oder in ein Textfeld eingegeben. Pfeiltasten mit ⌘ und ⇧⌘ bewegen den Cursor im Dump und lassen sich keinem Befehl zuweisen. Funktionstasten und ⌦ sind auch ohne Sondertaste zulässig.

## Konflikte

Ein Kurzbefehl kann zwei Befehlen zugewiesen sein — meist während er von einem Befehl auf einen anderen verlegt wird. Beide Befehle werden rot mit ⚠ markiert, die Zeile unter der Liste weist darauf hin, und **Nächster Konflikt** wählt sie nacheinander aus. Solange der Konflikt besteht, wirkt die Taste nur für den Befehl, der in der Menüleiste zuerst steht; beim anderen zeigt das Menü keinen Kurzbefehl.

## Textfelder und Listen

In der Suchleiste, in Formularen und in Notizen wirken ⌘X, ⌘C, ⌘V, ⌘A, ⌘Z und ⇧⌘Z stets auf den Text, gleich welchem Befehl das Profil sie zuweist: Unter HxD setzt ⌘V in einem Feld Text ein und fügt im Dump Bytes mit Verschieben ein. ⌦ erreicht einen Menübefehl nur aus dem Dump; in einem Textfeld löscht die Taste das nächste Zeichen, in den Listen der Formulare „Gehe zu“ und „Segmente“ entfernt sie die ausgewählte Zeile. Funktionstasten erreichen das Menü von überall: F3 sucht aus der Suchleiste den nächsten Treffer.
