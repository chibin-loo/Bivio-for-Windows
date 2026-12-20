# Third-party notices

Bivio's own code is under the MIT License (see `LICENSE`). The repository and the app also contain, or download while building, the parts below. Each keeps its own license, and the app carries these license texts in `Contents/Resources/Licenses` (Bivio for Windows: in the `licenses` folder where it is installed).

| Part | Where | License |
|---|---|---|
| **Tectonic 0.17.0**, the bundled TeX engine | Downloaded by `scripts/build.sh` from Tectonic's official release; shipped as `Contents/Resources/tectonic` | MIT (`Vendor/Tectonic/LICENSE`). Tectonic is derived from XeTeX and other TeX software and libraries under a wide range of open-source licenses; see https://github.com/tectonic-typesetting/tectonic. |
| **TeX and LaTeX files in the package cache** | Built from Tectonic's package bundle (TeX Live) by `scripts/build.sh`; shipped in `Contents/Resources/TeXCache`. Packages a user installs come from CTAN's TeX Live archive. | Each file keeps its own license, mostly the LaTeX Project Public License (LPPL), with others such as the GPL and the SIL Open Font License. Each file's header and its package's documentation give its terms. |
| **PDFium**, which reads PDFs for the PDF import | Downloaded by `Reconstruct/build.sh` or `Reconstruct/build-windows.ps1` from pdfium-binaries; in Bivio for Windows, `pdf2tex/pdfium.dll` | BSD-3-Clause; the build scripts and the libraries in it have their own (`Vendor/PDFium/LICENSE`, `Vendor/PDFium/licenses`) |
| **miniz 3.1.2**, in the PDF import of Bivio for Windows | Downloaded by `Reconstruct/build-windows.ps1`; compiled into `pdf2tex.exe` | MIT (`Vendor/miniz/LICENSE`) |
| **Swift runtime**, in the PDF import of Bivio for Windows | Installed with Swift 6.4.4; shipped in `pdf2tex` | Apache-2.0 with the Runtime Library Exception (`Vendor/SwiftRuntime`) |
| **Microsoft Visual C++ runtime**, in the PDF import of Bivio for Windows | From Visual Studio's redistributable files; shipped in `pdf2tex` | Microsoft's Visual Studio license terms, which allow passing these files on with an app |
| **SyncTeX parser** | `Vendor/SyncTeX`; shipped as `Contents/Resources/synctex` | MIT, © Jérôme Laurens (`Vendor/SyncTeX/LICENSE`) |
| **Symbol catalog and previews** | `Vendor/Symbols`, from Detexify by Daniel Kirsch | MIT (`Vendor/Symbols/MIT-LICENSE-catalog.txt`) |
| **Handwriting recognizer reference** | Adapted in `Sources/SymbolLibrary.swift`, from detexify-hs-backend by Daniel Kirsch | MIT (`Vendor/Symbols/MIT-LICENSE-recognizer.txt`) |
| **Handwriting database** | `Vendor/Symbols/source-snapshot.json.gz` and the derived `templates.bin`, from detexify-data | Open Database License 1.0, attributed to the Detexify contributors (`Vendor/Symbols/ODbL-1.0.txt`) |
| **Package catalog** | `Vendor/TeXCatalog/catalog.json`, generated from TeX Live's `texlive.tlpdb` | Package names, files, versions, licenses and checksums come from TeX Live's package database. Summaries and descriptions come from the TeX Catalogue (Graham Williams and the CTAN team) through that database. Older editions of the Catalogue state that it is distributed under the LPPL; its current terms are being confirmed. |
| **Interface packages in Bivio for Windows**, such as CodeMirror and PDF.js | Listed in `windows/package.json`, installed by `npm ci` | Each package's own license, mostly MIT; PDF.js is Apache-2.0. The texts are in `licenses/Interface packages.txt` |
| **Rust crates in Bivio for Windows**, such as Tauri | Listed in `windows/Cargo.lock` | Each crate's own license, mostly MIT or Apache-2.0. The texts are in `licenses/Rust crates.txt` |
| **MCP server packages** | Listed in `MCP/package-lock.json`, installed by `npm ci` and bundled into `Contents/Resources/MCP` | Each package's own license: MIT, ISC, BSD-2-Clause or BSD-3-Clause |

Tectonic's pinned version and checksum are in `scripts/build.sh`. The other parts' upstream sources, pinned versions and regeneration steps are in each `Vendor/*/UPSTREAM.md`.
