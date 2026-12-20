# miniz

On Windows, pdf2tex (Reconstruct/) writes PNG files and reads the compressed parts of a PDF with
miniz, a small zlib replacement. On macOS, Apple's ImageIO and CoreGraphics do that.

- Upstream: https://github.com/richgel999/miniz, release 3.1.2 (MIT; see `LICENSE`).
- Pinned SHA-256 of `miniz-3.1.2.zip`: `f0446d863f9c19926ad9483c523fdc42e42b8d4a6a431d27e09d49c79a140d9a`,
  the digest GitHub publishes for it. `Reconstruct/build-windows.ps1` downloads it into
  `build/vendor/`, checks the digest and refuses anything else.
