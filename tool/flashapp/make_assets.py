#!/usr/bin/env python3
"""Draws the flash app's screen for the Tama app: the app's icon, English texts.

Writes assets.h in the layout of Paramix Studio's own (flash/src/assets.h): a 128 x 128
background and the status lines of 128 x 16, all RGB565, plus the panel's init table, which is
taken over from the Studio's file unchanged.

    make_assets.py <the Studio's assets.h> <icon.png> <out assets.h>
"""
import re, sys
from PIL import Image, ImageDraw, ImageFont

src, icon_path, out = sys.argv[1:4]
BG, FG, DIM, ACC = (16, 20, 34), (240, 240, 244), (140, 150, 170), (255, 191, 64)
W = H = 128
STATUS_Y, BAR = 62, (16, 112, 84, 92)

def rgb565(c):
    r, g, b = c[:3]
    return ((r >> 3) << 11) | ((g >> 2) << 5) | (b >> 3)

font = ImageFont.load_default()

def text_centre(d, y, s, fill, width=W):
    w = d.textlength(s, font=font)
    d.text(((width - w) // 2, y), s, fill=fill, font=font)

# background: the icon, the name, the empty bar, how to leave
bg = Image.new('RGB', (W, H), BG)
icon = Image.open(icon_path).convert('RGBA').resize((44, 44), Image.NEAREST)
bg.paste(icon, ((W - 44) // 2, 4), icon)
d = ImageDraw.Draw(bg)
text_centre(d, 49, 'Tama', FG)
d.rectangle((BAR[0] - 1, BAR[2] - 1, BAR[1], BAR[3]), outline=DIM)
text_centre(d, 98, 'Hold A 2 s:', DIM)
text_centre(d, 110, 'back to the game', DIM)

def strip(s, colour=FG):
    im = Image.new('RGB', (W, 16), BG)
    text_centre(ImageDraw.Draw(im), 2, s, colour)
    return im

strips = {
    'st_bereit': strip('Ready'),
    'st_lesen': strip('Reading'),
    'st_schreiben': strip('Writing: do not unplug', ACC),
    'st_fertig': strip('Done'),
    'st_neustart': strip('Restarting ...', ACC),
}

def arr(name, im):
    px = [rgb565(p) for p in im.getdata()]
    return 'static const unsigned short %s[%d]={%s};\n' % (name, len(px), ','.join('0x%04x' % v for v in px))

def packed(im):
    """The background in 16 colours, two pixels a byte: it has to fit the rescue area with the program."""
    q = im.quantize(16, dither=Image.NONE)
    pal = q.getpalette()[:48]
    idx = list(q.getdata())
    cols = [rgb565((pal[i * 3], pal[i * 3 + 1], pal[i * 3 + 2])) for i in range(16)]
    by = [idx[i] | idx[i + 1] << 4 for i in range(0, len(idx), 2)]
    return ('static const unsigned short bg_pal[16]={%s};\n' % ','.join('0x%04x' % v for v in cols)
            + 'static const unsigned char bg_px[%d]={%s};\n' % (len(by), ','.join(str(v) for v in by))
            + '#define static_bg_at(i) (bg_pal[(bg_px[(i)>>1]>>(((i)&1)*4))&15])\n'), q.convert('RGB')

old = open(src).read()
# everything after the status lines (the panel's init table) is the Studio's
tail = old[old.index('#endif'):]
with open(out, 'w') as f:
    f.write('#ifndef ASSETS_H\n#define ASSETS_H\n#define SCR_W 128\n#define SCR_H 128\n')
    f.write('#define BAR_X0 %d\n#define BAR_X1 %d\n#define BAR_Y0 %d\n#define BAR_Y1 %d\n' % BAR)
    f.write('#define ACC565 0x%04x\n#define STATUS_Y %d\n' % (rgb565(ACC), STATUS_Y))
    text, shown = packed(bg)
    f.write(text)
    bg = shown
    for n, im in strips.items():
        f.write(arr(n, im))
    f.write(tail)
bg.save(out + '.png')
