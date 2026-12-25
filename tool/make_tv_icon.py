# The Apple TV's icon and top shelf pictures from the app icon's own files (assets/icon): the sky
# at the back, the sparkles in the middle, the drawing in front, so it moves in layers on the TV.
#   python3 tool/make_tv_icon.py      writes tvos/Tama/Assets.xcassets
import json, os
from PIL import Image, ImageDraw

OUT = 'tvos/Tama/Assets.xcassets'
SET = f'{OUT}/App Icon & Top Shelf Image.brandassets'
INFO = {'info': {'author': 'xcode', 'version': 1}}
art = Image.open('assets/icon/icon-transparent-1024.png').convert('RGBA')
art = art.crop(art.getbbox())

def sky(w, h):
    im = Image.new('RGB', (w, h))
    d = ImageDraw.Draw(im)
    for y in range(h):  # the gradient of tool/make_icon.py
        t = y / h
        d.line([(0, y), (w, y)], fill=(int(120 + 80 * t), int(190 - 20 * t), int(250 - 10 * t)))
    return im

def sparkles(w, h):
    k = 4  # drawn large, so the edges come out smooth
    im = Image.new('RGBA', (w * k, h * k), (255, 255, 255, 0))
    d = ImageDraw.Draw(im)
    for (x, y, r) in [(.13, .24, .03), (.86, .2, .024), (.9, .74, .028), (.09, .78, .021), (.24, .55, .014), (.77, .48, .014)]:
        x, y, r = x * w * k, y * h * k, r * h * k
        d.polygon([(x, y - r * 2), (x + r / 2, y - r / 2), (x + r * 2, y), (x + r / 2, y + r / 2), (x, y + r * 2), (x - r / 2, y + r / 2), (x - r * 2, y), (x - r / 2, y - r / 2)], fill=(255, 255, 255, 230))
    return im.resize((w, h), Image.LANCZOS)

def drawing(w, h, part):
    s = h * part / art.height
    a = art.resize((round(art.width * s), round(art.height * s)), Image.LANCZOS)
    im = Image.new('RGBA', (w, h), (255, 255, 255, 0))
    im.alpha_composite(a, ((w - a.width) // 2, (h - a.height) // 2))
    return im

def put(folder, contents, pictures={}):
    os.makedirs(folder, exist_ok=True)
    with open(f'{folder}/Contents.json', 'w') as f:
        json.dump({**contents, **INFO}, f, indent=2)
        f.write('\n')
    for name, im in pictures.items():
        im.save(f'{folder}/{name}', optimize=True)

def stack(name, w, h, scales):
    put(f'{SET}/{name}.imagestack', {'layers': [{'filename': f'{l}.imagestacklayer'} for l in ('Front', 'Middle', 'Back')]})
    make = {'Front': lambda w, h: drawing(w, h, .8), 'Middle': sparkles, 'Back': sky}
    for layer, f in make.items():
        put(f'{SET}/{name}.imagestack/{layer}.imagestacklayer', {})
        images, pictures = [], {}
        for s in scales:
            n = layer.lower() + ('' if s == 1 else f'@{s}x') + '.png'
            images.append({'idiom': 'tv', 'filename': n, **({'scale': f'{s}x'} if len(scales) > 1 else {})})
            pictures[n] = f(w * s, h * s)
        put(f'{SET}/{name}.imagestack/{layer}.imagestacklayer/Content.imageset', {'images': images}, pictures)

def shelf(name, w, h):
    images, pictures = [], {}
    for s in (1, 2):
        n = 'topshelf' + ('' if s == 1 else '@2x') + '.png'
        im = sky(w * s, h * s).convert('RGBA')
        im.alpha_composite(sparkles(w * s, h * s))
        im.alpha_composite(drawing(w * s, h * s, .72))
        images.append({'idiom': 'tv', 'filename': n, 'scale': f'{s}x'})
        pictures[n] = im.convert('RGB')
    put(f'{SET}/{name}.imageset', {'images': images}, pictures)

put(OUT, {})
put(SET, {'assets': [
    {'filename': 'App Icon - App Store.imagestack', 'idiom': 'tv', 'role': 'primary-app-icon', 'size': '1280x768'},
    {'filename': 'App Icon.imagestack', 'idiom': 'tv', 'role': 'primary-app-icon', 'size': '400x240'},
    {'filename': 'Top Shelf Image Wide.imageset', 'idiom': 'tv', 'role': 'top-shelf-image-wide', 'size': '2320x720'},
    {'filename': 'Top Shelf Image.imageset', 'idiom': 'tv', 'role': 'top-shelf-image', 'size': '1920x720'},
]})
stack('App Icon - App Store', 1280, 768, (1,))
stack('App Icon', 400, 240, (1, 2))
shelf('Top Shelf Image Wide', 2320, 720)
shelf('Top Shelf Image', 1920, 720)
print('Apple TV pictures written')
