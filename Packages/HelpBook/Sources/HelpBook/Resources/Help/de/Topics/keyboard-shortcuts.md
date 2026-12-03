@source-sha 94dde394f0563d74d2b7bb92754587fe53f5c36795d0c900036ebc8667f0e5b4
# Kurzbefehle

> Einstellungen ▸ Kurzbefehle — auf welche Tasten die Menübefehle reagieren: ein mitgeliefertes Profil oder ein eigener Satz.

## Profile

Ein Profil ist ein vollständiger Satz von Kurzbefehlen: Für jeden Menübefehl legt es fest, mit welcher Tastenkombination er ausgeführt wird oder dass er keine hat. Die Menüs reagieren auf genau ein Profil, das im Menü **Profil** gewählte; die Wahl gilt sofort und in allen Fenstern. Diese Hilfe nennt die Tasten des Profils „Standard“.

Das Programm bringt fertige Profile mit: **Standard** mit den eigenen Kurzbefehlen des Programms und **HxD** mit denen von HxD für Windows, für alle, die an dieses Programm gewöhnt sind. Der Strg-Taste eines Windows-Programms entspricht auf dem Mac ⌘. Die mitgelieferten Profile lassen sich nicht ändern.

**Benutzerdefiniert** ist ein eigenes Profil. Seine Grundlage ist stets eines der mitgelieferten Profile — das zuvor gewählte —, und es enthält nur die von Ihnen geänderten Kurzbefehle; alle übrigen Befehle haben die Kurzbefehle der Grundlage. Wird **Benutzerdefiniert** gewählt oder ein Kurzbefehl geändert, während ein mitgeliefertes Profil gewählt ist, wird dieses Profil zur Grundlage, und die geänderten Kurzbefehle bleiben erhalten. **Benutzerdefiniert neu anlegen aus**, nur bei gewähltem benutzerdefiniertem Profil sichtbar, verwirft alle Änderungen und macht das benutzerdefinierte Profil zu einer reinen Kopie eines mitgelieferten; das Programm fragt vorher nach.

In jedem Profil fragt eine Änderung, die die Länge der Datei ändert, zuvor nach, sofern das unter **Allgemein** nicht ausgeschaltet ist ([[topic:editing|Bytes bearbeiten]]).

## Die Befehlsliste

Die Liste zeigt alle Menübefehle, nach Menüs gruppiert, mit ihrem Kurzbefehl im gewählten Profil. Im benutzerdefinierten Profil erscheinen von Ihnen geänderte Kurzbefehle fett. Das Feld über der Liste zeigt nur die Befehle, deren Name oder Kurzbefehl den eingegebenen Text enthält.

So erhält ein Befehl einen neuen Kurzbefehl:

1. Auf seinen Kurzbefehl doppelklicken oder den Befehl auswählen und Return drücken. An der Stelle des Kurzbefehls erscheint ein Eingabefeld.
2. Die neue Tastenkombination drücken. **⌫** lässt den Befehl ohne Kurzbefehl, **Esc** bricht die Eingabe ab.

Ein Rechtsklick auf einen Befehl öffnet ein Menü mit **Kurzbefehl festlegen…** und **Kurzbefehl entfernen**. **⌫** auf einem ausgewählten Befehl entfernt dessen Kurzbefehl, ohne das Eingabefeld zu öffnen. Die Schaltflächen unter der Liste wirken auf den ausgewählten Befehl: **Kurzbefehl entfernen** lässt ihn ohne Kurzbefehl, **Wiederherstellen** gibt ihm den Kurzbefehl der Grundlage zurück.

Ein Buchstabe, eine Ziffer oder eine Pfeiltaste braucht ⌘ oder ⌃: Ohne sie wird die Taste in den Dump oder in ein Textfeld eingegeben. Pfeiltasten mit ⌘ und ⇧⌘ bewegen den Cursor im Dump und lassen sich keinem Befehl zuweisen. Funktionstasten und ⌦ sind auch ohne Sondertaste zulässig. Auf den meisten Mac-Tastaturen steuern die Funktionstasten Helligkeit und Lautstärke und sind dann zusammen mit Fn zu drücken, sofern in den Tastatureinstellungen von macOS „Die Tasten F1, F2 usw. als Standard-Funktionstasten verwenden“ nicht eingeschaltet ist.

## Konflikte

Ein Kurzbefehl kann zwei Befehlen zugewiesen sein — meist während er von einem Befehl auf einen anderen verlegt wird. Beide Befehle werden rot mit ⚠ markiert, die Zeile unter der Liste weist darauf hin, und **Nächster Konflikt** wählt sie nacheinander aus. Solange der Konflikt besteht, wirkt die Taste nur für den Befehl, der in der Menüleiste zuerst steht; beim anderen zeigt das Menü keinen Kurzbefehl.

## Textfelder und Listen

In der Suchleiste, in Formularen und in Notizen wirken ⌘X, ⌘C, ⌘V, ⌘A, ⌘Z und ⇧⌘Z stets auf den Text, gleich welchem Befehl das Profil sie zuweist. ⌦ erreicht einen Menübefehl nur aus dem Dump; in einem Textfeld löscht die Taste das nächste Zeichen, in den Listen der Formulare „Gehe zu“ und „Segmente“ entfernt sie die ausgewählte Zeile. Funktionstasten erreichen das Menü von überall, auch aus der Suchleiste.
