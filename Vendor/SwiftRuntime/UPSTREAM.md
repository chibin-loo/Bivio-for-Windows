# Swift runtime

pdf2tex (Reconstruct/) is written in Swift. macOS has Swift's runtime; Windows doesn't, so Bivio for
Windows ships the runtime's libraries next to `pdf2tex.exe`.

- Upstream: https://www.swift.org, release 6.4.4: the Swift standard library, Foundation
  (swift-corelibs-foundation, swift-foundation, swift-foundation-icu) and libdispatch.
- License: Apache 2.0 with the Runtime Library Exception (`LICENSE.txt`, the same text in each of
  those repositories); `NOTICE-swift-foundation.txt` names the parts of others in Foundation. The
  ICU inside it is under the Unicode license (`Vendor/PDFium/licenses/icu.txt`).
- `Reconstruct/build-windows.ps1` downloads Swift's installer from swift.org when no `swiftc` is on
  PATH, runs it only if its Authenticode signature is valid, and copies just the libraries
  `pdf2tex.exe` loads.
