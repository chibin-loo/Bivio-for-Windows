#!/bin/bash
# Builds pdf2tex (the PDF → LaTeX reconstruction tool) and pdf2tex-tests (its corpus and comparison
# suite) into build/reconstruct/, next to the PDFium library they load. PDFium is the pinned
# prebuilt release from bblanchon/pdfium-binaries, checked against the SHA-256 GitHub publishes for
# it and cached in build/vendor (see Vendor/PDFium/UPSTREAM.md). PDFIUM_DIR overrides it.
set -euo pipefail
cd "$(dirname "$0")/.."
PDFIUM_RELEASE=8193
PDFIUM_SHA256=c300f2e27aa33b08d68ca0170491a0d99197eea932f63b817d57745d0ab22ca0
PDFIUM="${PDFIUM_DIR:-$PWD/build/vendor/pdfium-$PDFIUM_RELEASE}"
if [ ! -f "$PDFIUM/lib/libpdfium.dylib" ]; then
    [ -z "${PDFIUM_DIR:-}" ] || { echo "No lib/libpdfium.dylib in PDFIUM_DIR=$PDFIUM." >&2; exit 1; }
    mkdir -p "$PDFIUM"
    ARCHIVE="$PDFIUM/pdfium.tgz"
    curl --proto '=https' --proto-redir '=https' --tlsv1.2 -fsSL -o "$ARCHIVE" \
        "https://github.com/bblanchon/pdfium-binaries/releases/download/chromium/$PDFIUM_RELEASE/pdfium-mac-arm64.tgz"
    echo "$PDFIUM_SHA256  $ARCHIVE" | shasum -a 256 -c - >/dev/null || { rm -f "$ARCHIVE"; echo "The PDFium download doesn't match its pinned SHA-256; not using it." >&2; exit 1; }
    tar -xzf "$ARCHIVE" -C "$PDFIUM" --no-same-owner include lib LICENSE licenses VERSION
    rm -f "$ARCHIVE"
fi
OUT="${RECONSTRUCT_OUT:-$PWD/build/reconstruct}"
mkdir -p "$OUT"
export CLANG_MODULE_CACHE_PATH="$PWD/build/clang-cache-reconstruct"
mkdir -p "$CLANG_MODULE_CACHE_PATH"
FLAGS=(-swift-version 5 "${BIVIO_SWIFT_OPTIMIZATION:--O}" -target arm64-apple-macosx14.0 -I Reconstruct/PDFium -Xcc "-I$PDFIUM/include"
       -L "$PDFIUM/lib" -Xlinker -rpath -Xlinker @executable_path)
SHARED=(Reconstruct/Sources/Core/*.swift Reconstruct/Sources/Engine/*.swift Reconstruct/Sources/Compare/*.swift)
cp "$PDFIUM/lib/libpdfium.dylib" "$OUT/libpdfium.dylib"
swiftc "${FLAGS[@]}" "${SHARED[@]}" Reconstruct/Sources/Tool/*.swift -o "$OUT/pdf2tex"
if [ "${1:-}" != "--tool-only" ]; then
    swiftc "${FLAGS[@]}" "${SHARED[@]}" Reconstruct/Sources/Tests/*.swift -o "$OUT/pdf2tex-tests"
fi
printf 'Built %s\n' "$OUT"
