# ID7 Route – Routenplaner & Navigation für den VW ID.7

iPhone-App (SwiftUI + MapKit) mit CarPlay-Navigation. Plant Langstrecken europaweit mit
zeitoptimalen Ladestopps, zeigt Ladesäulen gefiltert nach deinen Ladekarten und navigiert
Turn-by-Turn mit Sprachansagen – auch für Fahrten in der Zukunft.

## Funktionen

| Bereich | Umsetzung |
|---|---|
| Karte | Vollbild-Karte (Apple Karten) mit Verkehr, schwebender Suche, 3D-Kamera beim Navigieren |
| Routing | Wählbar: **TomTom** (Standard), **Google Routes API** oder Apple Karten – direkt im Planer, in den Einstellungen und in CarPlay („Routing“); automatischer Rückfall auf Apple bei Fehlern |
| Ladekarten je Fahrt | Im Planer und in CarPlay einzeln an/aus schaltbar |
| Ladesäulen | Open Charge Map, europaweit; Marker nach Leistung (grün ≥ 150 kW, orange ≥ 50 kW), Cluster |
| Filter | „Ladekarten“ = Gruppen von Betreibern, die du selbst zusammenstellst; Mindestleistung, nur CCS, defekte ausblenden |
| Planung | Zeitoptimal: Fahrzeit + Umweg + Ladezeit (Ladekurve × Säulenleistung) + Pause pro Stopp |
| Zukunft | Abfahrtszeit frei wählbar; Verkehrsprognose des Routing-Anbieters je Teilstrecke; Wetterprognose (bis ~14 Tage), danach Saisonwerte; Fahrten speichern + Erinnerung vor Abfahrt |
| Navigation | Abbiegehinweise, Sprachansagen (de-DE), Neuberechnung bei Abweichung, Ladestopp-Karte mit Ziel-SoC |
| CarPlay | Kartenvorlage, Fahrtvorschau, Manöver-Anzeige, Restzeit, Ladestopp-Hinweis, Listen „Fahrten“ und „Laden“ |
| Übergabe | Jede Teilstrecke auch in Waze oder Apple Karten öffnen |

## Aufbau

```
ID7Route/
├── EVRouteCore/          Swift Package, plattformunabhängig, mit Tests
│   ├── Vehicle.swift         ID.7 Pro / Pro S / GTX, Ladekurven
│   ├── Consumption.swift     Physikalisches Verbrauchsmodell (Tempo, Temperatur, Zuladung)
│   ├── ChargePlanner.swift   Zeitoptimale Ladeplanung + Nachrechnen mit echten Teilstrecken
│   ├── OpenChargeMap.swift   API-Client (Korridor-Suche entlang der Route)
│   ├── Stations.swift        Ladesäulen, Ladekarten, Filter
│   ├── Routing.swift         Anbieterneutrales Routenmodell, TomTom- und Google-Client
│   ├── Weather.swift         Open-Meteo-Prognose / Saisonwerte
│   └── Geo.swift             Projektion auf Route, Korridore
├── App/                  iOS-App
│   ├── Services/             AppModel, Planung, Navigation, Standort, Speicher
│   ├── Views/                Karte, Planer, Filter, Fahrten, Einstellungen, Navigations-HUD
│   └── CarPlay/              CarPlay-Szene und Kartenansicht
└── project.yml           XcodeGen-Projektdefinition
```

## Einrichtung (Mac mit Xcode 15 oder neuer)

1. `brew install xcodegen`
2. `cd ID7Route && xcodegen generate && open ID7Route.xcodeproj`
3. In `project.yml` bzw. Xcode eigene **Bundle-ID** und **Team-ID** eintragen.
4. App auf das iPhone spielen.
5. In der App unter Einstellungen einen kostenlosen **Open-Charge-Map-API-Key** eintragen
   (https://openchargemap.org → Registrieren → „My Apps“).
6. Routing-Anbieter wählen und Key eintragen (Einstellungen → Routing & Verkehr):
   - TomTom: https://developer.tomtom.com → Konto anlegen → API-Key (Freemium-Kontingent, Umfang auf der Preisseite prüfen)
   - Google: Google Cloud Console → „Routes API“ aktivieren → API-Key (Abrechnungskonto nötig)
   - Ohne Key wird Apple Karten verwendet.
7. Unter Filter die eigenen **Ladekarten** anlegen und die Betreiber zuordnen.

Kern testen (Linux oder macOS): `cd EVRouteCore && swift test`

## CarPlay – wichtig

CarPlay-Navigations-Apps brauchen das Entitlement `com.apple.developer.carplay-maps`.
Das vergibt **Apple auf Antrag** (https://developer.apple.com/contact/carplay/), auch für
private Apps. Ohne Freigabe lässt sich die App mit diesem Entitlement nicht signieren:
dann die Zeile in `App/ID7Route.entitlements` entfernen. Die iPhone-App funktioniert
weiter, nur ohne CarPlay. Zum Testen ohne Auto: Xcode → Simulator → I/O → External Displays → CarPlay
(braucht ebenfalls das Entitlement im Profil).

## Routing-Anbieter im Vergleich

| | TomTom | Google Routes API | Apple Karten |
|---|---|---|---|
| Key / Kosten | Key, Freemium-Kontingent | Key + Abrechnungskonto | keiner, kostenlos |
| Verkehr / Zukunft | ja, `departAt` | ja, `TRAFFIC_AWARE_OPTIMAL` + `departureTime` | ja, `departureDate` |
| Manövertypen | ja (Codes) | ja (Codes) | nein (aus Text abgeleitet) |
| Verkehrsverzögerung separat | ja | ja (Differenz zur verkehrsfreien Zeit) | nein |
| Nutzungsbedingungen | prüfen | **EWR-Einschränkung** (siehe unten) | in der App unproblematisch |

**Google im EWR:** Nach Googles Hinweisen für EWR-Kunden (Bedingungen Stand Juli 2025) dürfen
Beschreibungen und Schritte aus der Routes API nicht „With any Map“ verwendet werden, auch nicht mit
einer Google-Karte. Gleichzeitig nennt Google Echtzeitnavigation mit Drittkarten unter
Sicherheitsauflagen als zulässig. Diese App zeigt Schritte auf einer Karte. Ob das für dich zulässig
ist, musst du in deinem Google-Vertrag prüfen. Deshalb ist TomTom der Standard.

Welcher Anbieter in Europa „besser“ routet, ist nicht belegt; es gibt keinen unabhängigen
Vergleich, auf den sich die App stützt. Einfach im Alltag vergleichen: Der Planer zeigt an,
welcher Anbieter verwendet wurde und wie viel Verkehrsverzögerung eingerechnet ist.

## Annahmen und Grenzen

- **Ladekurven sind Näherungen**, kalibriert auf VW-Angaben für 10→80 %
  (Pro ≈ 28 min, Pro S ≈ 26 min). Keine Messkurven. In `Vehicle.swift` anpassbar.
- **Verbrauch ist ein Modell** (Luft- und Rollwiderstand, Heizung, kalte Batterie).
  Kein Höhenprofil, kein Wind. Über „Verbrauchskorrektur“ an den eigenen Bordcomputer angleichen.
- **Keine Live-Belegung**: Open Charge Map liefert gepflegte Stammdaten, keinen Echtzeitstatus.
  Preise im Eintrag können veraltet sein.
- **Ladekarten ↔ Betreiber** pflegst du selbst. Die Vorschläge („IONITY“, „EnBW“ …) wählen nur
  Betreiber mit passendem Namen vor; Roaming-Partner einer Karte sind nicht offen verfügbar.
- **Abbiegesymbole**: Bei TomTom und Google aus den Manövercodes, bei Apple aus dem Anweisungstext
  (Heuristik). Keine Spurempfehlung, keine Blitzer-Warnungen.
- **TomTom- und Google-Client** sind gegen Beispielantworten getestet, nicht live (aus dieser
  Umgebung kein Zugriff, keine Keys). Feldnamen stammen aus der jeweiligen API-Dokumentation.
- **Durchschnittstempo**: Der Planer nimmt pro Teilstrecke ein gleichmäßiges Tempo an und rechnet
  danach mit den echten Teilstrecken nach. Warnungen erscheinen, wenn eine Reserve knapp wird.
- **Fahrten in der Zukunft**: Verkehr = Prognose von Apple; Wetter jenseits von ~14 Tagen =
  grobe Monatsmittel für Mitteleuropa.
- **Waze** kennt keine Zwischenziele; die Übergabe erfolgt pro Teilstrecke.
- Die iOS-App-Schicht wurde ohne iOS-SDK geschrieben (nur Syntax geprüft). Beim ersten Build in
  Xcode sind kleinere Korrekturen möglich. Der Kern ist kompiliert und getestet.

## Datenquellen

- Kartendarstellung, Ortssuche: Apple MapKit
- Routen und Verkehr: TomTom Routing API, Google Routes API oder Apple MapKit (wählbar)
- Ladesäulen: Open Charge Map (Community-Daten, Lizenz und Namensnennung auf openchargemap.org prüfen)
- Wetter: Open-Meteo (ohne Key)
