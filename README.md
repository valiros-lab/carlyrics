# CarLyrics 🎤🚗

Eigene iPhone-App, die zum aktuellen **Spotify**-Song die **Lyrics zeilengenau** anzeigt, und zwar als **Widget auf CarPlay** (iOS 26 oder neuer).

**Ohne Mac:** Die App wird kostenlos in der Cloud gebaut (GitHub Actions). Mit **Sideloadly** kommt sie dann von einem **Windows-PC** (oder Mac) aufs iPhone.

---

## Was du brauchst

| | |
|---|---|
| iPhone mit **iOS 26** | für Widgets auf CarPlay |
| **Spotify Premium** | Spotify verlangt das für eigene Apps |
| **Windows-PC** + USB-Kabel | nur zum Installieren |
| kostenloser **GitHub**-Account | baut die App |
| deine **Apple ID** | zum Signieren (kostenlos) |

Dauer beim ersten Mal: ca. 30–45 Minuten.

---

## Schritt 1 – Spotify-App anlegen (5 Min.)

1. Öffne <https://developer.spotify.com/dashboard> und melde dich mit deinem Spotify-Konto an.
2. Klick auf **Create app**:
   - **App name:** `CarLyrics`
   - **App description:** `Lyrics für mein Auto`
   - **Redirect URI:** `carlyrics-login://callback` eintragen und auf **Add** klicken
   - Bei **Which API/SDKs** ein Häkchen bei **Web API** setzen
   - Den Bedingungen zustimmen und auf **Save** klicken
3. Öffne die neue App und geh zu **Settings**. Dort steht die **Client ID**, eine lange Zeichenfolge. Die brauchst du später in der App. Am einfachsten öffnest du das Dashboard dann auf dem iPhone und kopierst die Client ID von dort.

> Der Redirect URI muss **exakt** `carlyrics-login://callback` lauten.

---

## Schritt 2 – App in der Cloud bauen lassen (10 Min.)

1. Leg auf <https://github.com> einen kostenlosen Account an.
2. Oben rechts auf **+** und dann **New repository** klicken:
   - Name: `carlyrics`
   - **Public** auswählen. Im Repo liegt kein Passwort und kein Schlüssel, die Client ID gibst du erst in der App ein.
   - Auf **Create repository** klicken
3. Auf der leeren Repo-Seite auf den Link **„uploading an existing file“** klicken.
4. **Entpacke die ZIP-Datei** und zieh den **Inhalt** des Ordners `CarLyrics` ins Browserfenster, also die Ordner `App`, `Widget`, `Shared`, `.github` und die Dateien `project.yml` und `README.md`. Dann unten auf **Commit changes** klicken.
5. **Prüf kurz, ob der Ordner `.github` mit hochgeladen wurde.** Manche Browser lassen ihn weg. Falls er fehlt:
   - Auf **Add file → Create new file** klicken
   - Als Dateiname `.github/workflows/build.yml` eintippen
   - Den Inhalt der Datei `build.yml` aus der ZIP hineinkopieren und auf **Commit changes** klicken
6. Öffne oben den Reiter **Actions**. Wenn GitHub fragt, bestätige mit **„I understand my workflows, go ahead and enable them“**.
   - Der Build startet automatisch. Falls nicht: links **Build CarLyrics** auswählen, dann **Run workflow** klicken.
7. Warte ca. 5–10 Minuten, bis ein **grüner Haken ✅** erscheint.
8. Klick auf den Durchlauf. Unten bei **Artifacts** lädst du **CarLyrics-ipa** herunter.
9. Entpacke die ZIP. Darin liegt **`CarLyrics.ipa`**, deine App.

**Rotes ❌?** Klick auf den Durchlauf und dann auf den roten Schritt. Kopier die Zeilen mit `error:` (oder mach einen Screenshot) und schick sie Claude. Dann wird der Fehler behoben.

---

## Schritt 3 – App aufs iPhone spielen (10 Min.)

1. Lade **Sideloadly** von <https://sideloadly.io> herunter und installier es.
   Falls Sideloadly nach **iTunes** oder **iCloud** fragt: Nimm die Versionen von der **Apple-Website**, nicht die aus dem Microsoft Store.
2. Schließ das iPhone per USB an, entsperr es und tipp auf **„Diesem Computer vertrauen“**.
3. In Sideloadly:
   - Oben dein iPhone auswählen
   - Bei **Apple account** deine Apple ID eintragen
   - `CarLyrics.ipa` ins Fenster ziehen
   - Falls angeboten: die Option für **automatisches Refresh** aktivieren (siehe „Gut zu wissen“)
   - Auf **Start** klicken. Dein Apple-ID-Passwort und den Bestätigungscode gibst du **direkt in Sideloadly** ein.
4. Auf dem iPhone:
   - **Einstellungen → Datenschutz & Sicherheit → Entwicklermodus** einschalten. Das iPhone startet neu, danach bestätigen.
   - **Einstellungen → Allgemein → VPN & Geräteverwaltung →** deine Apple ID antippen **→ Vertrauen**

---

## Schritt 4 – App einrichten

1. Öffne **CarLyrics**.
2. Füg die **Client ID** aus Schritt 1 ein und tipp auf **„Mit Spotify verbinden“**. Melde dich bei Spotify an und tipp auf **Zustimmen**.
3. Spiel auf Spotify einen Song ab. In der App laufen jetzt die Lyrics mit. ✅
4. **Test auf dem iPhone:** Halte den Home-Bildschirm gedrückt, tipp auf **+**, such **CarLyrics** und füg das kleine Widget hinzu.
5. **Auf CarPlay:** Geh zu **Einstellungen → Allgemein → CarPlay → MINI → Widgets → CarLyrics hinzufügen**.
   Im Auto wischst du dann auf dem CarPlay-Startbildschirm nach rechts.

**Die App zeigt „Widget braucht einen Code“?** Dann hat Sideloadly die Verbindung zwischen App und Widget nicht übernommen. So geht's trotzdem:

1. In der App auf **„Widget-Code kopieren“** tippen
2. Das CarLyrics-Widget auf dem Home-Bildschirm gedrückt halten und **„Widget bearbeiten“** antippen
3. Den Code ins Feld einfügen

Danach läuft es auch auf CarPlay.

---

## Gut zu wissen

- **Alle 7 Tage neu signieren:** Mit einer kostenlosen Apple ID läuft die App nach 7 Tagen ab. Die Option *automatic refresh* in Sideloadly erledigt das von selbst, solange PC und iPhone im selben WLAN sind. Sonst ziehst du einfach dieselbe `.ipa` noch einmal in Sideloadly. Deine Einstellungen bleiben dabei erhalten.
- **Spotify-Login alle 6 Monate:** Spotify lässt den Login nach 6 Monaten ablaufen. Die App zeigt dir das Datum an.
- **Skip oder Pause:** Das Widget berechnet die Zeilen für den aktuellen Song und die nächsten Songs in der Warteschlange im Voraus. iOS lässt Widgets nicht beliebig oft neu laden. Nach einem Skip kann der Text deshalb hinterherhängen. Dann tippst du auf **↻** im Widget oder öffnest die App kurz.
- **Lyrics** kommen aus der freien Datenbank **LRCLIB**. Nicht jeder Song hat zeitgenaue Lyrics.
- **Timing:** Unter *Einstellungen* in der App stellst du ein, wie früh eine Zeile erscheint (Standard: 0,4 s).
- **Beim Fahren nur kurz hinschauen.** Mitlesen ist eher was für Beifahrer.

## Wie es funktioniert (Technik)

- `App/`: SwiftUI-App mit dem Spotify-Login (OAuth mit PKCE) und einer Lyrics-Vorschau
- `Widget/`: WidgetKit-Widget (`systemSmall` erscheint seit iOS 26 automatisch in CarPlay)
- `Shared/`: Spotify-API (`/me/player/currently-playing`, `/me/player/queue`), LRCLIB-Abfrage, LRC-Parser, Zeitplanung
- `.github/workflows/build.yml`: baut die App auf einem macOS-Server von GitHub und packt die `.ipa`
