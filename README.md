<p align="center"><img src="docs/ikon.png" width="128" alt="A Launchpad ikonja"></p>

# Launchpad

A macOS 26 megszüntette a klasszikus Launchpadet. Ez az app visszahozza: teljes képernyős ikonrács, lapozható oldalak, mappák és azonnali keresés, natív Swift/AppKit kódban.

*[English summary below](#english)*

![Főoldal](docs/fooldal.jpg)

![Megnyitott mappa](docs/mappa.jpg)

## Letöltés és telepítés

A forráskódra nincs szükséged, elég a kész app.

1. Töltsd le a `Launchpad-….dmg` fájlt a [legfrissebb kiadásból](../../releases/latest).
2. Nyisd meg, és húzd a Launchpad ikonját az Applications (Alkalmazások) mappába.
3. Nyisd meg az Alkalmazások mappából. A macOS **első alkalommal letiltja**, mert az app nincs az Apple-nél hitelesítve. Zárd be az üzenetet.
4. Nyisd meg: **Rendszerbeállítások › Adatvédelem és biztonság**, görgess le a Biztonság részhez, és a Launchpad mellett kattints a **Megnyitás mindenképp** gombra.

A 3–4. lépés csak egyszer kell.

**Rendszerigény:** macOS 14 vagy újabb, Apple-chipes vagy inteles Mac.

## Használat

| Művelet | Hogyan |
|---|---|
| Megnyitás | <kbd>⌃</kbd><kbd>⌥</kbd><kbd>⌘</kbd><kbd>L</kbd>, vagy az app ikonja (érdemes a Dockra tenni) |
| Lapozás | két ujjal oldalra, vagy a pöttyökre kattintva |
| Keresés | kezdj el gépelni |
| Mappa | húzz egy ikont egy másikra |
| Elrejtés, Kukába helyezés | jobb kattintás az ikonon |
| Beállítások | <kbd>⌘</kbd><kbd>,</kbd> vagy jobb kattintás az üres területen |

A felület magyar, angol, német, francia és spanyol. Alapból a rendszer nyelvét követi, a beállításokban átváltható.

Ugyanitt módosítható a rács és az ikonok mérete, a háttér, a gyorsbillentyű és az aktív sarok. Itt kapcsolható be a hüvelykujjas-háromujjas összecsippentés és az indítás bejelentkezéskor is.

## Jó tudni

- Az újonnan telepített és a törölt alkalmazásokat magától követi.
- Ha a gépen megmaradt a régi Launchpad adatbázisa, a korábbi oldalaidat és mappáidat veszi át. Az adatbázist csak olvassa.
- A háttérben alig fogyaszt, mert eseményekre vár, nem ismétlődően ellenőriz.
- Nem használ hálózatot, és nem gyűjt adatot. Az elrendezést itt tárolja: `~/Library/Application Support/Launchpad/layout.json`.
- Az összecsippentés a macOS egy nem dokumentált keretrendszerére épül. Ha egy későbbi rendszerből hiányozna, csak ez a mozdulat nem működne.

**Eltávolítás:** a beállításokban kapcsold ki az indítást bejelentkezéskor, lépj ki az appból (jobb kattintás › Kilépés a Launchpadből), és húzd a Kukába.

## Fordítás forrásból

Xcode vagy a parancssori fejlesztőeszközök kellenek hozzá.

```bash
./build.sh            # build/Launchpad.app
./build.sh install    # telepíti az Alkalmazások mappába, és elindítja
./build.sh dmg        # letölthető csomag a dist mappába (ehhez teljes Xcode kell)
```

Új nyelv hozzáadása: egy `Resources/<nyelv>.lproj` mappa, egy sor a `Language.swift` listájában és az `Info.plist` nyelvei között.

Önteszt: `build/Launchpad.app/Contents/MacOS/Launchpad --selftest`, a többi kapcsoló: `--help`.

## English

macOS 26 removed the classic Launchpad. This native Swift/AppKit app brings it back: a full-screen icon grid with pages, folders and instant search. Available in English, Hungarian, German, French and Spanish: it follows the system language, and you can change it in the settings.

![Main screen in English](docs/english.jpg)

1. Download the `.dmg` from the [latest release](../../releases/latest) and drag Launchpad to Applications.
2. Open it. macOS blocks it the first time because it is not notarized by Apple.
3. Go to **System Settings › Privacy & Security**, scroll down to Security and choose **Open Anyway**.

Open it with <kbd>⌃</kbd><kbd>⌥</kbd><kbd>⌘</kbd><kbd>L</kbd> or by clicking its icon. Requires macOS 14 or later, Apple silicon or Intel. No network access, no data collection.

---

Licenc: [MIT](LICENSE), az 1.2-es kiadásra is érvényes. · License: [MIT](LICENSE), also covers release 1.2.

Független projekt, nem az Apple terméke. A Launchpad, a macOS és a Mac az Apple Inc. védjegyei. · Independent project, not affiliated with Apple Inc.
