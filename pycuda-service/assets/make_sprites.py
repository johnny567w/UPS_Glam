"""Genera (una sola vez) los recursos gráficos RGBA del HUD del filtro batalla.

Uso:  .venv\\Scripts\\python assets\\make_sprites.py
Solo dibuja los recursos; la composición sobre la foto se hace en GPU (kernel blit_rgba).
"""
import os

from PIL import Image, ImageDraw, ImageFont

OUT = os.path.dirname(os.path.abspath(__file__))
S = 4  # se dibuja a 4x y se reduce: bordes suaves (antialias)


def font(size, bold=True):
    for name in (("arialbd.ttf" if bold else "arial.ttf"), "DejaVuSans-Bold.ttf"):
        try:
            return ImageFont.truetype(name, size)
        except OSError:
            continue
    return ImageFont.load_default(size)


def save(img, name):
    w, h = img.size
    img.resize((w // S, h // S), Image.LANCZOS).save(os.path.join(OUT, name))
    print("ok", name, (w // S, h // S))


# ---------------- batalla (HUD estilo battle royale, diseño propio) ----------------
def panel(w, h):
    im = Image.new("RGBA", (w * S, h * S), (0, 0, 0, 0))
    ImageDraw.Draw(im).rounded_rectangle([0, 0, w * S - 1, h * S - 1], radius=14 * S, fill=(10, 14, 20, 150),
                                          outline=(255, 200, 40, 220), width=3 * S)
    return im


def hud_health():
    im = panel(420, 120)
    d = ImageDraw.Draw(im)
    d.text((20 * S, 12 * S), "VIDA", font=font(26 * S), fill=(255, 255, 255, 255))
    d.rounded_rectangle([20 * S, 48 * S, 400 * S, 70 * S], radius=8 * S, fill=(60, 60, 60, 255))
    d.rounded_rectangle([20 * S, 48 * S, 330 * S, 70 * S], radius=8 * S, fill=(80, 220, 90, 255))
    d.text((20 * S, 78 * S), "ESCUDO", font=font(20 * S), fill=(255, 255, 255, 255))
    d.rounded_rectangle([130 * S, 82 * S, 400 * S, 100 * S], radius=7 * S, fill=(60, 60, 60, 255))
    d.rounded_rectangle([130 * S, 82 * S, 300 * S, 100 * S], radius=7 * S, fill=(70, 160, 255, 255))
    return im


def hud_map():
    w = 260
    im = Image.new("RGBA", (w * S, w * S), (0, 0, 0, 0))
    d = ImageDraw.Draw(im)
    d.ellipse([0, 0, w * S - 1, w * S - 1], fill=(30, 70, 40, 170), outline=(255, 200, 40, 230), width=4 * S)
    d.ellipse([60 * S, 50 * S, 200 * S, 190 * S], outline=(255, 255, 255, 200), width=3 * S)  # zona segura
    for x, y in ((90, 80), (170, 150), (70, 170)):
        d.rectangle([x * S, y * S, (x + 16) * S, (y + 12) * S], fill=(200, 180, 140, 220))
    d.polygon([(130 * S, 115 * S), (118 * S, 145 * S), (130 * S, 138 * S), (142 * S, 145 * S)], fill=(255, 220, 0, 255))
    d.text((112 * S, 6 * S), "N", font=font(26 * S), fill=(255, 255, 255, 255))
    return im


def hud_ammo():
    im = panel(300, 110)
    d = ImageDraw.Draw(im)
    d.text((22 * S, 18 * S), "30", font=font(64 * S), fill=(255, 255, 255, 255))
    d.text((120 * S, 46 * S), "/ 120", font=font(30 * S), fill=(200, 200, 200, 255))
    d.text((210 * S, 20 * S), "AR", font=font(26 * S), fill=(255, 200, 40, 255))
    return im


def crosshair():
    w = 300
    im = Image.new("RGBA", (w * S, w * S), (0, 0, 0, 0))
    d = ImageDraw.Draw(im)
    red = (255, 40, 40, 235)
    d.ellipse([30 * S, 30 * S, 270 * S, 270 * S], outline=red, width=7 * S)
    d.ellipse([140 * S, 140 * S, 160 * S, 160 * S], fill=red)
    for a, b in (((150, 0), (150, 95)), ((150, 205), (150, 300)), ((0, 150), (95, 150)), ((205, 150), (300, 150))):
        d.line([a[0] * S, a[1] * S, b[0] * S, b[1] * S], fill=red, width=7 * S)
    return im


def banner():
    w, h = 640, 130
    im = Image.new("RGBA", (w * S, h * S), (0, 0, 0, 0))
    d = ImageDraw.Draw(im)
    d.polygon([(30 * S, 10 * S), (w * S, 10 * S), ((w - 30) * S, (h - 10) * S), (0, (h - 10) * S)], fill=(200, 20, 20, 210))
    f = font(78 * S)
    txt = "¡HEADSHOT!"
    tw = d.textlength(txt, font=f)
    x = (w * S - tw) / 2
    d.text((x + 4 * S, 18 * S), txt, font=f, fill=(0, 0, 0, 200))
    d.text((x, 14 * S), txt, font=f, fill=(255, 225, 50, 255))
    return im


if __name__ == "__main__":
    save(hud_health(), "hud_health.png")
    save(hud_map(), "hud_map.png")
    save(hud_ammo(), "hud_ammo.png")
    save(crosshair(), "hud_crosshair.png")
    save(banner(), "hud_banner.png")
