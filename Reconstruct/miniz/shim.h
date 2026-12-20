// miniz (see Vendor/miniz/UPSTREAM.md), for systems without ImageIO and CoreGraphics: PNG files,
// and the compressed parts of a PDF that PDFSource reads itself. Its header is passed with -I.
#define MINIZ_NO_STDIO
#define MINIZ_NO_TIME
#define MINIZ_NO_ARCHIVE_APIS
#define MINIZ_NO_ZLIB_COMPATIBLE_NAMES
#include "miniz.h"
