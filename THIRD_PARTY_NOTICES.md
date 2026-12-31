# Third-party notices

The MIT license in [LICENSE](LICENSE) covers the code, scripts, documentation
and generated face art in this repository, created by MatrixZockt. The items
below come from other sources and keep their own terms. They are not covered
by the MIT license.

## Mozilla CA certificate bundle

- File: `watch-apps/weather/res/ca-bundle.pem` (also inside the built weather
  `.tpk` files)
- Source: the Mozilla CA certificate store, 121 root certificates
- License: Mozilla Public License 2.0 (https://mozilla.org/MPL/2.0/)
- Use: HTTPS checks for the optional weather app and the Open-Meteo fallback.
  The file contains public CA certificates only.

## Fonts used to generate the art (not included)

`wordclock/theme/gen.py` uses fonts installed on the build computer. The font
files are not in this repository.

- **DejaVu Sans** — Bitstream Vera / DejaVu license (permissive).
- **Noto Serif CJK JP** — SIL Open Font License 1.1.

The PNG files generated into `wordclock/theme/out/` are part of this project
and are covered by the MIT license.

## Legacy Facer face files

- Files: `wordclock/wordclock.face`, `tools/make-face.py`
- These are for the old Facer watch app and are not used by the Tizen 5.5
  installer.
- `wordclock.face` contains small settings files copied from the Facer starter
  face that ships on the watch, and `make-face.py` reads the Lato font from
  that app's package on the watch. Those third-party parts keep Facer's and
  the font's own terms and are not covered by the MIT license.

## Samsung / Tizen watch UI

- Screenshots and photos under `wordclock/design/` show the Samsung watch
  interface, stock watch faces and the Tizen platform. Those elements belong
  to Samsung and keep their own terms. They are included as documentation
  only.
- The optional apps under `watch-apps/` are built from source in this
  repository with the Tizen SDK. Tizen system libraries are not included.
