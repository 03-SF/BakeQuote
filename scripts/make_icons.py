"""Draws the app icon and writes every size Android, iOS, the web and the
stores need. Change the drawing or colours here, then run it again:

  pip install pillow && python3 scripts/make_icons.py
"""
import json
import os
from PIL import Image, ImageDraw

ROSE, CREAM, BLUSH, BERRY = '#93465D', '#FFF9F5', '#F0C9D3', '#B65F75'
RES = 'android/app/src/main/res'
DENSITIES = {'mdpi': 1, 'hdpi': 1.5, 'xhdpi': 2, 'xxhdpi': 3, 'xxxhdpi': 4}
BIG = 2048  # Drawn large and made smaller, which gives smooth edges.


def cake(share, one_colour=None):
    """A two-tier cake with a candle on a see-through square; share is its size."""
    image = Image.new('RGBA', (BIG, BIG))
    draw = ImageDraw.Draw(image)

    def at(x, y):  # The drawing itself uses a field of 100 by 100.
        return ((x - 50) * share + 50) * BIG / 100, ((y - 50) * share + 50) * BIG / 100

    def box(x1, y1, x2, y2, colour, radius=0):
        draw.rounded_rectangle([*at(x1, y1), *at(x2, y2)], radius * share * BIG / 100, fill=colour)

    base, icing, flame = (one_colour,) * 3 if one_colour else (CREAM, BLUSH, BLUSH)
    gap = (0, 0, 0, 0)
    draw.ellipse([*at(46, 4), *at(54, 18)], fill=flame)
    box(47.5, 20, 52.5, 34, base, 1)
    box(28, 34, 72, 62, base, 5)
    box(12, 58, 88, 90, base, 6)
    if one_colour:  # Lines instead of a second colour.
        box(12, 55.5, 88, 58.5, gap)
        for x in range(5):
            draw.arc([*at(14.4 + x * 14.2, 60), *at(28.8 + x * 14.2, 76)], 0, 180, fill=gap, width=int(3 * share * BIG / 100))
    else:
        box(28, 34, 72, 44, icing, 5)
        for x in range(4):
            box(28 + x * 11, 38, 39 + x * 11, 49 if x % 2 else 53, icing, 5.5)
        box(12, 58, 88, 68, icing, 6)
        for x in range(6):
            box(12 + x * 12.667, 62, 24.667 + x * 12.667, 74 if x % 2 else 78, icing, 6.3)
    box(6, 90, 94, 95, base, 2.5)
    return image


def save(image, path, size):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    image.resize((size, size), Image.LANCZOS).save(path, optimize=True)


def on_rose(share, corner=0):
    square = Image.new('RGBA', (BIG, BIG))
    ImageDraw.Draw(square).rounded_rectangle([0, 0, BIG - 1, BIG - 1], corner * BIG, fill=ROSE)
    square.alpha_composite(cake(share))
    return square


def main():
    full, rounded = on_rose(.62).convert('RGB'), on_rose(.64, .2)
    # Android cuts a circle or square out of the middle two thirds.
    front, single, status = cake(.44), cake(.44, 'white'), cake(.92, 'white')
    for name, scale in DENSITIES.items():
        save(rounded, f'{RES}/mipmap-{name}/ic_launcher.png', int(48 * scale))
        save(front, f'{RES}/mipmap-{name}/ic_launcher_foreground.png', int(108 * scale))
        save(single, f'{RES}/mipmap-{name}/ic_launcher_monochrome.png', int(108 * scale))
        save(status, f'{RES}/drawable-{name}/ic_notification.png', int(24 * scale))
    folder = 'ios/Runner/Assets.xcassets/AppIcon.appiconset'
    with open(f'{folder}/Contents.json', encoding='utf-8') as file:
        for entry in json.load(file)['images']:
            size = float(entry['size'].split('x')[0]) * int(entry['scale'][0])
            save(full, f'{folder}/{entry["filename"]}', round(size))
    save(rounded, 'web/favicon.png', 32)
    for size in (192, 512):
        save(rounded, f'web/icons/Icon-{size}.png', size)
        save(full, f'web/icons/Icon-maskable-{size}.png', size)
    save(full, 'docs/store/icon-512.png', 512)


if __name__ == '__main__':
    main()
