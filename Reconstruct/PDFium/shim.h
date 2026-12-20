// The parts of PDFium's public C API that pdf2tex uses. The headers come from the pinned
// pdfium-binaries release (see Vendor/PDFium/UPSTREAM.md), passed to the compiler with -I.
#if defined(_WIN32)
// fpdfview.h declares a function with an HDC. Swift's modules for Windows' headers want the header
// that defines it named, and windows.h first.
#include <windows.h>
#include <windef.h>
#endif
#include "fpdfview.h"
#include "fpdf_text.h"
#include "fpdf_edit.h"
#include "fpdf_doc.h"
#include "fpdf_annot.h"
#include "fpdf_transformpage.h"
