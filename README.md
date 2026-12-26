<p align="center"><img src="docs/ikon.png" width="128" alt="A Converter ikonja"></p>

# Converter

Natív macOS videó-, hang- és képkonvertáló. Alapból megőrzi az eredeti minőséget, kérésre kisebb fájlt készít, és előre megmutatja, mekkora lesz az eredmény.

*[English summary below](#english)*

![A Converter főablaka](docs/foablak.png)

## Letöltés és telepítés

1. Töltsd le a `Converter-….dmg` fájlt a [legfrissebb kiadásból](../../releases/latest).
2. Nyisd meg, és húzd a Convertert az Applications (Alkalmazások) mappába.
3. Nyisd meg. A macOS **első alkalommal letiltja**, mert az app nincs az Apple-nél hitelesítve.
4. **Rendszerbeállítások › Adatvédelem és biztonság**, a Converter mellett: **Megnyitás mindenképp**. Ez csak egyszer kell.

**Rendszerigény:** Apple-chipes Mac, macOS 27 vagy újabb. Az ffmpeg az app része, mást nem kell telepíteni.

## Mit tud?

- **Videó:** MP4, MOV, MKV, WebM, AVI, MPEG-TS, GIF és mások; H.264, H.265, AV1, VP9, ProRes, DNxHR és további kodekek, hardveres gyorsítással.
- **Hang:** MP3, M4A, FLAC, WAV, Opus, Ogg és mások; videóból is kinyerhető.
- **Kép:** JPEG, PNG, HEIC, WebP, AVIF, TIFF, PSD, PDF, ICO, ICNS és mások; videóból egy képkocka is menthető.
- **Minőségmegőrzés:** ha a kodek belefér a célformátumba, újrakódolás nélkül másol, különben a forrással egyenértékű minőségre törekszik.
- **Kisebb fájl:** minőség, bitráta, célméret, felbontás, képkockasebesség és vágás; kész gyorsbeállításokkal is.
- **Méretbecslés:** a becslést a háttérben próbakódolás pontosítja.
- **Több fájl egyszerre:** a képek és a hangok párhuzamosan készülnek; szüneteltethető, megszakítható. Meglévő fájlt nem ír felül.
- **Nyelvek:** magyar, angol, német, francia, spanyol, olasz, lengyel, román. Alapból a rendszer nyelve, a Beállításokban (<kbd>⌘</kbd><kbd>,</kbd>) váltható.

## Fordítás forráskódból

Xcode parancssori eszközök, valamint a becsomagolandó programok kellenek: `brew install ffmpeg webp`

| Parancs | Mit csinál |
|---|---|
| `./build.sh` | `build/Converter.app` |
| `./build.sh install` | telepítés az Alkalmazások mappába |
| `./build.sh dmg` | `dist/Converter-<verzió>.dmg` |

Ellenőrzés: `build/Converter.app/Contents/MacOS/Converter --selftest <munkamappa>` minden formátumba átalakít próbafájlokat. A többi diagnosztikai kapcsoló a `build.sh` elején olvasható.

## Licenc

A Converter forráskódja [MIT licencű](LICENSE): szabadon használható, módosítható és terjeszthető.

A letölthető app tartalmazza az [FFmpeg](https://ffmpeg.org), a [libwebp](https://developers.google.com/speed/webp) és a hozzájuk tartozó könyvtárak Homebrew-változatát is. Ezekre nem az MIT, hanem a saját licencük érvényes; a becsomagolt FFmpeg **GPL v3** (x264 és x265 is van benne). A pontos verziók, licencek és forráskódcímek minden kiadás mellett a `THIRD-PARTY.md` fájlban, a teljes licencszövegek az app `Contents/Resources/Licenses` mappájában vannak. Aki a kész appot továbbadja, annak a GPL feltételeit is be kell tartania.

## English

Converter is a native macOS app that converts video, audio and images between practically any formats. It keeps the original quality by default, can shrink files by quality, bitrate, target size or resolution, and shows an estimated output size up front. Requires an Apple silicon Mac with macOS 27 or later; FFmpeg is bundled. The interface is available in 8 languages.

Download the DMG from the [latest release](../../releases/latest), drag Converter to Applications, then allow it once under **System Settings › Privacy & Security › Open Anyway** (the app is not notarized).

To build from source, install the Xcode command line tools and `brew install ffmpeg webp`, then run `./build.sh`.

### License

Converter's source code is released under the [MIT License](LICENSE). The downloadable app also bundles FFmpeg (GPL v3, with x264 and x265), libwebp and their libraries, which remain under their own licenses. Exact versions, licenses and source code addresses are listed in `THIRD-PARTY.md`, attached to every release; the full license texts are inside the app in `Contents/Resources/Licenses`.
