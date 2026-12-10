# TonieTausch für macOS (Swift)

Native macOS-App (SwiftUI) mit allen Funktionen der Python-Version – ohne Python, Homebrew, ffmpeg oder TonieToolbox.

- Umwandeln ins Tonie-Format mit dem Opus-Encoder von macOS, die TAF-Datei wird direkt in Swift geschrieben
- Abspielen mit Kapitelliste direkt in der App
- Gleicher Datenordner wie die Python-Version: `Dokumente/TonieTausch-Daten/daten` (Bibliothek, Sicherungen und eigene Titel bleiben nutzbar)

## Download

Fertige App unter **Releases**: `TonieTausch-macOS.zip`
Architektur: nur Apple Silicon (M1 und neuer) · macOS 13 oder neuer

1. Zip entpacken, `TonieTausch.app` in den Ordner **Programme** ziehen
2. Beim ersten Start Gatekeeper freigeben (siehe unten)

## Gatekeeper (erster Start)

Die App ist nur ad-hoc signiert (nicht bei Apple notarisiert). Nach dem Download blockiert macOS sie deshalb beim ersten Öffnen mit „kann nicht überprüft werden“.

**Weg A – ohne Terminal**

1. `TonieTausch.app` einmal per Doppelklick öffnen → Meldung mit „Fertig“ schliessen
2. **Systemeinstellungen → Datenschutz & Sicherheit** öffnen, nach unten scrollen
3. Bei „TonieTausch wurde blockiert“ auf **Trotzdem öffnen** klicken und mit dem Mac-Passwort bestätigen

Seit macOS 15 reicht Rechtsklick → „Öffnen“ nicht mehr, Weg A ist nötig.

**Weg B – Terminal**

```zsh
xattr -dr com.apple.quarantine /Applications/TonieTausch.app
```

Danach startet die App normal. Beim ersten Zugriff fragt macOS nach dem Zugriff auf **Dokumente** und **Wechselmedien** (SD-Karte) – beides erlauben.

**Ganz ohne Warnung** ginge es nur mit Developer-ID-Signatur und Notarisierung (Apple-Developer-Account, 99 USD pro Jahr).

Wer selbst baut (siehe unten), bekommt keine Gatekeeper-Warnung.

## Selbst bauen

Voraussetzung: Xcode Command Line Tools (`xcode-select --install`), volles Xcode ist nicht nötig.

```zsh
zsh macos-swift/build.sh
```

Die App landet in `~/Applications/TonieTausch.app`.

## Test (wichtig)

Das TAF-Format wird selbst geschrieben. Darum vor dem Merge nach `main` an der Box prüfen:

1. Figur mit 2–3 MP3s bespielen
2. In der App abspielen, Kapitelsprung prüfen
3. An der Box: läuft die Figur, springt sie richtig zwischen den Kapiteln?

## Hinweise

- Im Code wird bewusst kein `@State`/`@StateObject` verwendet: Diese SwiftUI-Makros brauchen das volle Xcode.
- Inoffizielles Hobbyprojekt, siehe README im Hauptordner.
