#!/usr/bin/env python3
"""Writes the synthetic macOS.xcassets / iOS.xcassets fixture catalogs.

Every pixel is generated here, so the catalogs carry no third-party art.
Glyph light variants are red, dark variants blue, each with a per-pixel
gradient: the runtime tests compare loaded images to these sources pixel
by pixel, which catches both the wrong appearance and a wrong row stride. Run from this directory
(requires Pillow); the outputs are committed.
"""
import json
import os
import shutil

from PIL import Image, ImageDraw

INFO = {"author": "xtool", "version": 1}
RED, BLUE, GREEN, ORANGE = (255, 0, 0, 255), (0, 0, 255, 255), (0, 160, 0), (255, 140, 0, 255)


def write_json(path, obj):
    with open(path, "w") as f:
        json.dump(obj, f, indent=2, sort_keys=True)
        f.write("\n")


def asset(root, name, contents):
    path = os.path.join(root, name)
    os.makedirs(path, exist_ok=True)
    write_json(os.path.join(path, "Contents.json"), dict(contents, info=INFO))
    return path


def gradient(path, size, color):
    img = Image.new("RGBA", size)
    img.putdata([tuple(c if c == 255 else (x * 9 + y * 5) % 200 for c in color[:3]) + (255,)
                 for y in range(size[1]) for x in range(size[0])])
    img.save(path)


def icon(path, px, fill):
    img = Image.new("RGBA", (px, px), fill)
    inset = px // 4
    ImageDraw.Draw(img).rectangle([inset, inset, px - inset - 1, px - inset - 1], fill=(255, 255, 255, 255))
    img.save(path)


DARK = [{"appearance": "luminosity", "value": "dark"}]


def catalog(root, platform):
    shutil.rmtree(root, ignore_errors=True)
    os.makedirs(root)
    write_json(os.path.join(root, "Contents.json"), {"info": INFO})

    # 13x9 points: an odd width, so rows are not a multiple of 16 bytes.
    scales = [1, 2] if platform == "macos" else [1, 2, 3]
    images = []
    path = asset(root, "Glyph.imageset", {"images": []})
    for scale in scales:
        for suffix, color, appearances in [("", RED, None), ("-dark", BLUE, DARK)]:
            filename = "glyph%s@%dx.png" % (suffix, scale)
            gradient(os.path.join(path, filename), (13 * scale, 9 * scale), color)
            entry = {"filename": filename, "idiom": "universal", "scale": "%dx" % scale}
            if appearances:
                entry["appearances"] = appearances
            images.append(entry)
    write_json(os.path.join(path, "Contents.json"), {"images": images, "info": INFO})

    path = asset(root, "Photo.imageset", {"images": [{"filename": "photo.jpg", "idiom": "universal", "scale": "1x"}]})
    Image.new("RGB", (20, 10), GREEN).save(os.path.join(path, "photo.jpg"), quality=95)

    path = asset(root, "Vector.imageset", {"images": [{"filename": "vector.svg", "idiom": "universal"}]})
    with open(os.path.join(path, "vector.svg"), "w") as f:
        f.write('<svg xmlns="http://www.w3.org/2000/svg" width="24" height="24" viewBox="0 0 24 24">'
                '<rect width="24" height="24" fill="#00A000"/></svg>\n')

    def rgb(space, r, g, b, a="1.000"):
        return {"color-space": space, "components": {"red": r, "green": g, "blue": b, "alpha": a}}

    asset(root, "Accent.colorset", {"colors": [
        {"idiom": "universal", "color": rgb("srgb", "1.000", "0.000", "0.000")},
        {"idiom": "universal", "appearances": DARK, "color": rgb("srgb", "0.000", "0.000", "1.000")},
    ]})
    asset(root, "Wide.colorset", {"colors": [
        {"idiom": "universal", "color": rgb("display-p3", "0.200", "0.400", "0.600")},
    ]})
    asset(root, "Gray.colorset", {"colors": [
        {"idiom": "universal", "color": {"color-space": "gray-gamma-22",
                                          "components": {"white": "0.500", "alpha": "1.000"}}},
    ]})
    asset(root, "Label.colorset", {"colors": [
        {"idiom": "universal", "color": {"platform": "osx" if platform == "macos" else "ios",
                                          "reference": "labelColor"}},
    ]})

    path = asset(root, "AppIcon.appiconset", {"images": []})
    images = []
    if platform == "macos":
        for points in [16, 32, 128, 256, 512]:
            for scale in [1, 2]:
                filename = "icon_%dx%d@%dx.png" % (points, points, scale)
                icon(os.path.join(path, filename), points * scale, ORANGE)
                images.append({"filename": filename, "idiom": "mac", "scale": "%dx" % scale,
                               "size": "%dx%d" % (points, points)})
    else:
        icon(os.path.join(path, "icon.png"), 1024, ORANGE)
        images.append({"filename": "icon.png", "idiom": "universal", "platform": "ios", "size": "1024x1024"})
    write_json(os.path.join(path, "Contents.json"), {"images": images, "info": INFO})


if __name__ == "__main__":
    here = os.path.dirname(os.path.abspath(__file__))
    catalog(os.path.join(here, "macOS.xcassets"), "macos")
    catalog(os.path.join(here, "iOS.xcassets"), "ios")
