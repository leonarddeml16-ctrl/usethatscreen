# iPad als Monitor für Windows 11 (Anleitung zu diesem Fork)

Ergänzungen gegenüber dem Original:

- **iPad per USB-Kabel**: der Windows-Host spricht über den Apple-USB-Dienst direkt mit der iPad-App.
- **Automatisch verbinden**: `usethatscreen-auto.exe` läuft ohne Fenster beim Windows-Start, sucht ein
  bereits gekoppeltes iPad (USB zuerst, dann WLAN) und verbindet sich. Nach einem Abbruch sucht es neu.
- **Tastatur** am iPad (Bluetooth oder Smart Keyboard) wird am PC als Tastatur eingegeben, inklusive Tastenwiederholung.
- **Finger als Maus**: Schalter „Finger as Mouse“ im Stream. Aus = echtes Touch, an = ein Finger ist die linke Maustaste.
- **iPad bleibt wach** und wird im Wartezustand so dunkel wie möglich (abschaltbar), bei Verbindung wieder normal hell.
- Apple Pencil (Druck, Neigung) und Touch gab es schon im Original.

## 1. Einmalig einrichten

1. **Virtueller Monitor**: Virtual-Display-Driver installieren (siehe `windows/README.md`), Auflösung des iPad
   (iPad 9: 2160×1620 und 1620×2160) eintragen. Ohne Treiber wird nur gespiegelt.
2. **USB-Dienst**: iTunes oder die Microsoft-Store-App „Apple Geräte“ installieren (liefert „Apple Mobile Device Service“).
3. **Windows-Programm**: auf GitHub unter *Actions → CI → letzter Lauf → Artifacts* die Datei
   `UseThatScreen-windows-setup` laden und installieren. Haken bei
   „Connect to my paired iPad … automatically when Windows starts“ setzen.
4. **iPad-App**: unter *Actions → iPad app (unsigned IPA) → Run workflow* bauen lassen, Artifact
   `UseThatScreen-ipa` laden und per **AltStore** (altstore.io, mit AltServer auf dem PC) oder **Sideloadly**
   mit deiner Apple-ID auf dem iPad installieren. Die kostenlose Signatur gilt 7 Tage; AltStore erneuert sie im WLAN selbst.

## 2. Einmal koppeln (Sicherheitscode)

Die automatische Verbindung koppelt nie ein neues Gerät. Einmalig von Hand:

1. iPad-App öffnen, iPad per USB anstecken und „Vertrauen“ tippen.
2. Auf dem PC in der Eingabeaufforderung: `usethatscreen-win ios`
   (WLAN statt USB: `usethatscreen-win connect <iPad-IP>`).
3. Sechsstelligen Code auf PC und iPad vergleichen, auf dem iPad „Codes Match“, am PC `y`.

Ab dann verbindet sich `usethatscreen-auto.exe` allein.

## 3. Alltag

- iPad-App muss im Vordergrund geöffnet sein (iPadOS erlaubt keinen Start im Hintergrund). Empfehlung:
  Kurzbefehle → Automation → „Wenn iPad an Strom angeschlossen wird → App öffnen: Use That Screen“.
- Tippt man auf dem iPad „Disconnect“, wartet der PC 30 Sekunden, bevor er sich wieder verbindet.
- Protokoll des Hintergrundprogramms: `%APPDATA%\UseThatScreen\auto.log`.
- Nicht gleichzeitig `usethatscreen-gui.exe` und `usethatscreen-auto.exe` laufen lassen.

## Teststatus (ehrlich)

Getestet (automatisch, Linux): Protokoll, USB-Tunnel gegen simulierten Apple-USB-Dienst, Auto-Verbindung
inklusive Stream. **Nicht getestet**, weil hier weder Windows noch ein iPad verfügbar ist: Windows-Capture/Eingabe
in Kombination mit dem iPad, die iPad-App (Tastatur, Maus-Modus, Dimmen), der Installer, die Swift-Builds.
Die GitHub-Workflows bauen und testen das beim ersten Lauf. Fehler bitte mit `auto.log` melden.
