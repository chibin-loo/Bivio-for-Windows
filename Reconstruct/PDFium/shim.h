// The parts of PDFium's public C API that pdf2tex uses. The headers come from the pinned
// pdfium-binaries release (see Vendor/PDFium/UPSTREAM.md), passed to the compiler with -I.
#if defined(_WIN32)
// fpdfview.h includes windows.h for one type, HDC, in a printing function pdf2tex doesn't call, and
// Swift's modules for Windows' headers don't pass that type on. __WINDOWS__ tells fpdfview.h that
// windows.h isn't needed; this is windows.h's own definition of the type.
#define __WINDOWS__
typedef struct HDC__ *HDC;
#endif
#include "fpdfview.h"
#include "fpdf_text.h"
#include "fpdf_edit.h"
#include "fpdf_doc.h"
#include "fpdf_annot.h"
#include "fpdf_transformpage.h"
