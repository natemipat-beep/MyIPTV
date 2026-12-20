#!/usr/bin/env python3
"""Generates the Apple TV app icon and Top Shelf banners (design: play symbol + "MyIPTV").

Run by the GitHub build:  python3 tools/make_icons.py MyIPTV/Resources/Assets.xcassets
The icon has two layers (background + front) so tvOS gives it the 3D tilt when highlighted.
"""
import json
import os
import sys
from PIL import Image, ImageDraw, ImageFont

BACKGROUND_TOP = (40, 40, 44)
BACKGROUND_BOTTOM = (20, 20, 22)
FOREGROUND = (255, 255, 255)
TEXT = "MyIPTV"
INFO = {"author": "xcode", "version": 1}


def load_font(size):
    candidates = [
        ("/System/Library/Fonts/SFNS.ttf", 0, 640),           # San Francisco (macOS), semibold
        ("/System/Library/Fonts/Helvetica.ttc", 1, None),      # Helvetica Bold
        ("/usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf", 0, None),
    ]
    for path, index, weight in candidates:
        if not os.path.exists(path):
            continue
        try:
            font = ImageFont.truetype(path, size, index=index)
            if weight is not None:
                try:
                    axes = font.get_variation_axes()
                    values = [weight if a.get("name", b"") in (b"Weight", "Weight") else a["default"] for a in axes]
                    font.set_variation_by_axes(values)
                except Exception:
                    pass
            return font
        except Exception:
            continue
    return ImageFont.load_default()


def background(w, h):
    img = Image.new("RGB", (w, h))
    draw = ImageDraw.Draw(img)
    for y in range(h):
        t = y / max(h - 1, 1)
        color = tuple(round(a + (b - a) * t) for a, b in zip(BACKGROUND_TOP, BACKGROUND_BOTTOM))
        draw.line([(0, y), (w, y)], fill=color)
    return img


def front(w, h, scale=1.0, opaque=False):
    """Play triangle + name, centred. scale shrinks the group for the wide banners."""
    img = background(w, h).convert("RGBA") if opaque else Image.new("RGBA", (w, h), (0, 0, 0, 0))
    draw = ImageDraw.Draw(img)
    text_size = round(h * 0.27 * scale)
    max_width = w * 0.64          # tvOS crops the edges a little while the icon tilts
    while True:
        font = load_font(text_size)
        left, top, right, bottom = draw.textbbox((0, 0), TEXT, font=font)
        text_w, text_h = right - left, bottom - top
        tri_h = round(text_h * 0.95)
        tri_w = round(tri_h * 0.88)
        gap = round(text_h * 0.4)
        total = tri_w + gap + text_w
        if total <= max_width or text_size < 8:
            break
        text_size = round(text_size * 0.95)
    x0 = (w - total) / 2
    cy = h / 2
    # Supersample the triangle for smooth edges.
    ss = 4
    tri = Image.new("L", (tri_w * ss, tri_h * ss), 0)
    ImageDraw.Draw(tri).polygon([(0, 0), (tri_w * ss, tri_h * ss / 2), (0, tri_h * ss)], fill=255)
    tri = tri.resize((tri_w, tri_h), Image.LANCZOS)
    img.paste(Image.new("RGBA", (tri_w, tri_h), FOREGROUND + (255,)), (round(x0), round(cy - tri_h / 2)), tri)
    draw.text((x0 + tri_w + gap - left, cy - text_h / 2 - top), TEXT, font=font, fill=FOREGROUND + (255,))
    return img


def write_json(path, data):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w") as f:
        json.dump(data, f, indent=2)


def image_stack(root, name, sizes):
    """sizes: list of (scale, w, h)."""
    stack = os.path.join(root, name + ".imagestack")
    write_json(os.path.join(stack, "Contents.json"),
               {"info": INFO, "layers": [{"filename": "Front.imagestacklayer"},
                                         {"filename": "Back.imagestacklayer"}]})
    for layer, maker in (("Front", lambda w, h: front(w, h)), ("Back", lambda w, h: background(w, h))):
        layer_dir = os.path.join(stack, layer + ".imagestacklayer")
        write_json(os.path.join(layer_dir, "Contents.json"), {"info": INFO})
        imageset = os.path.join(layer_dir, "Content.imageset")
        images = []
        for scale, w, h in sizes:
            filename = f"{layer.lower()}{'' if scale == '1x' else '@' + scale}.png"
            os.makedirs(imageset, exist_ok=True)
            maker(w, h).save(os.path.join(imageset, filename))
            images.append({"filename": filename, "idiom": "tv", "scale": scale})
        write_json(os.path.join(imageset, "Contents.json"), {"images": images, "info": INFO})


def flat_image(root, name, sizes):
    imageset = os.path.join(root, name + ".imageset")
    os.makedirs(imageset, exist_ok=True)
    images = []
    for scale, w, h in sizes:
        filename = f"{name.replace(' ', '')}{'' if scale == '1x' else '@' + scale}.png"
        front(w, h, scale=0.75, opaque=True).convert("RGB").save(os.path.join(imageset, filename))
        images.append({"filename": filename, "idiom": "tv", "scale": scale})
    write_json(os.path.join(imageset, "Contents.json"), {"images": images, "info": INFO})


def main(out):
    write_json(os.path.join(out, "Contents.json"), {"info": INFO})
    brand = os.path.join(out, "App Icon & Top Shelf Image.brandassets")
    write_json(os.path.join(brand, "Contents.json"), {"assets": [
        {"filename": "App Icon - App Store.imagestack", "idiom": "tv", "role": "primary-app-icon", "size": "1280x768"},
        {"filename": "App Icon.imagestack", "idiom": "tv", "role": "primary-app-icon", "size": "400x240"},
        {"filename": "Top Shelf Image Wide.imageset", "idiom": "tv", "role": "top-shelf-image-wide", "size": "2320x720"},
        {"filename": "Top Shelf Image.imageset", "idiom": "tv", "role": "top-shelf-image", "size": "1920x720"},
    ], "info": INFO})
    image_stack(brand, "App Icon", [("1x", 400, 240), ("2x", 800, 480)])
    image_stack(brand, "App Icon - App Store", [("1x", 1280, 768)])
    flat_image(brand, "Top Shelf Image", [("1x", 1920, 720), ("2x", 3840, 1440)])
    flat_image(brand, "Top Shelf Image Wide", [("1x", 2320, 720), ("2x", 4640, 1440)])
    print("Icons written to", out)


if __name__ == "__main__":
    main(sys.argv[1] if len(sys.argv) > 1 else "MyIPTV/Resources/Assets.xcassets")
