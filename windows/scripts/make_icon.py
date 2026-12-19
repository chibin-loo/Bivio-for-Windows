"""Draws Bivio's icon (the same design as scripts/Icon.swift) as a 1024 px PNG.
Then `npx tauri icon icon-source.png` makes every size Windows and Linux need."""
import sys, cairocffi as cairo

def rounded(ctx, x, y, w, h, r):
    ctx.new_sub_path()
    ctx.arc(x + w - r, y + r, r, -1.5708, 0); ctx.arc(x + w - r, y + h - r, r, 0, 1.5708)
    ctx.arc(x + r, y + h - r, r, 1.5708, 3.1416); ctx.arc(x + r, y + r, r, 3.1416, 4.7124)
    ctx.close_path()

s = 1024.0
surf = cairo.ImageSurface(cairo.FORMAT_ARGB32, int(s), int(s))
ctx = cairo.Context(surf)
# AppKit rects are measured from the bottom; flip y so the numbers match Icon.swift.
def rect(x, y, w, h, r):
    rounded(ctx, s * x, s - s * (y + h), s * w, s * h, s * r)
ctx.set_source_rgba(0.08, 0.32, 0.25, 1); rect(0.035, 0.035, 0.93, 0.93, 0.22); ctx.fill()
ctx.set_source_rgba(0.40, 0.68, 0.51, 0.5); rect(0.27, 0.18, 0.48, 0.64, 0.045); ctx.fill()
ctx.set_source_rgba(0.98, 0.96, 0.88, 1); rect(0.21, 0.22, 0.48, 0.64, 0.045); ctx.fill()
ctx.select_font_face("DejaVu Serif", cairo.FONT_SLANT_ITALIC, cairo.FONT_WEIGHT_NORMAL)
ctx.set_font_size(s * 0.50)
xb, yb, w, h, _, _ = ctx.text_extents("f")
cx, cy = s * (0.21 + 0.24), s - s * (0.22 + 0.32)
ctx.move_to(cx - w / 2 - xb, cy - h / 2 - yb)
ctx.set_source_rgba(0.09, 0.34, 0.26, 1); ctx.show_text("f")
surf.write_to_png(sys.argv[1] if len(sys.argv) > 1 else "icon-source.png")
