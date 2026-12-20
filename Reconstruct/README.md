# PDF reconstruction

Bivio's offline PDF import reconstructs editable LaTeX from PDF text, fonts, positions, images
and drawing objects. PDFium performs extraction; CoreGraphics/ImageIO handle metadata and image
encoding, and PDFKit remains the native app preview. PDFium is an approved dependency: integration
with Apple's frameworks is required, but extraction is not restricted to Apple-only APIs.

Build the helper with `./Reconstruct/build.sh --tool-only`. The main app build bundles it,
PDFium and their licenses. The library release and digest are pinned in the build script;
`PDFIUM_DIR` can reuse an existing installation. No PDF is uploaded.

```
build/reconstruct/pdf2tex reconstruct input.pdf -o new-project --engine xelatex --json
build/reconstruct/pdf2tex compare original.pdf reconstructed.pdf --tex new-project/main.tex --json
```

On Windows, `Reconstruct/build-windows.ps1` builds the same tool for Bivio for Windows (see
`windows/README.md`, "Importing a PDF"). There, `PDFObjects.swift` reads metadata and font maps,
`Pixels.swift` writes images with miniz, and scans aren't recognized.

The destination must not exist, and its parent must exist. The app runs reconstruction in a
separate sandbox that can read the input and helper and write only private staging files. It
moves a completed project into place and uses Bivio's normal sandboxed compiler. The CLI does
not compile untrusted reconstructed TeX; open the project in Bivio to compile it.

The output contains ordinary paragraphs, headings, lists, tables, recovered math and TikZ,
plus extracted embedded image files. It does not rasterize pages to imitate source. PDF source
macros, original labels, custom environments and font files are not recoverable in general.
Scans use native Apple Vision OCR. Recognized text and font sizes are approximate; text converted to vector outlines may remain unrecoverable. Gradients, clipping,
transparency groups, rotated/skewed images and complex layouts can differ substantially.

Spacing tells most of how a passage was typed: TeX sets an equation lower after a blank line, a list further down, a float elsewhere. Where it can't (a tall equation after a long line looks the same with or without a blank line before it), a model of TeX's page builder (`PageBreaks.swift`, with the standard classes' glue and penalties) settles it: the reading under which TeX would break the pages where the original did, when only one does.

Package metadata is optional. The preferred convention is an Info dictionary key
`BivioPackages` containing comma-separated package names. Existing `Packages`, file-list,
Keywords/Subject `Packages: ...`, and XMP package fields are also accepted. Simple package options
are retained; executable TeX in metadata is rejected. The importer never executes an embedded
preamble. Inference supplies packages needed by recovered structures when metadata is absent.
Bivio export currently preserves compiler metadata; it does not invent a complete package list
for arbitrary TeX macros.

The registered suites (`pdf-import`, `pdf-import-varied`, `pdf-import-layout` and five more; see
`TESTING.md`) compile with the bundled compiler, keep development and held-out seeds apart, and
record detailed comparison data in `results.json`.
The older standalone corpus runner remains available for broader cross-engine experiments; its
historical pass counts are not a substitute for the bundled-compiler tests.

For pages without a text layer, Bivio tries native Apple Vision recognition before reconstruction.
The strict parser receives bounded text/rectangle data, not permission to call native UI services.
Recognized text becomes ordinary editable LaTeX. Full-page scan images are saved as reference
assets and omitted from the typeset page; no rasterized snippets substitute for editable text.
OCR cannot reliably infer mathematical structure, exact fonts or figures that exist only inside
a scan. These limitations are recorded in the source comments and import report.
