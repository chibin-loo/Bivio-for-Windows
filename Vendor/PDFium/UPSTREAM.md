# PDFium

pdf2tex (Reconstruct/) reads PDFs with PDFium, the PDF engine of Chromium: text with per-glyph
fonts, sizes and positions, vector paths, images, links, bookmarks and page rendering.

- Upstream: https://pdfium.googlesource.com/pdfium/ (BSD-3-Clause; see `licenses/pdfium.txt`).
- Prebuilt binary: https://github.com/bblanchon/pdfium-binaries, release `chromium/8193`
  (published 2026-11-30), asset `pdfium-mac-arm64.tgz` (MIT for the build scripts; see `LICENSE`).
- Pinned SHA-256 of the asset: `c300f2e27aa33b08d68ca0170491a0d99197eea932f63b817d57745d0ab22ca0`,
  the digest GitHub publishes for it. `Reconstruct/build.sh` downloads it into `build/vendor/`,
  checks the digest and refuses anything else; `PDFIUM_DIR` points it at another build instead.
- On Windows: asset `pdfium-win-x64.tgz` of the same release, pinned SHA-256
  `7af887b8d1644395b5b2f536c67e58c8901e6cd5d3ae78b6d1aa94e6cb92017f`, downloaded and checked by
  `Reconstruct/build-windows.ps1`.
- Build flags of that release (`args.gn`): no V8, no XFA, release build, `target_cpu = "arm64"`.
- The library links only system frameworks (AppKit, CoreGraphics, CoreFoundation, Foundation).

`licenses/` holds the licences of the libraries compiled into `libpdfium.dylib` (FreeType,
libjpeg-turbo, libpng, zlib, Little CMS, OpenJPEG, HarfBuzz, ICU, Abseil, Highway, simdutf,
fast_float, dragonbox, AGG 2.3, LLVM libc), copied from the release archive.

To update: pick a newer release, put its tag and the asset's SHA-256 (from the release page) into
`PDFIUM_RELEASE` and `PDFIUM_SHA256` in `Reconstruct/build.sh`, rebuild, and run
`build/reconstruct/pdf2tex-tests` (see `Reconstruct/README.md`).
