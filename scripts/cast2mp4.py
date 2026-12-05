#!/usr/bin/env python3
"""
cast2mp4.py — ubah rekaman asciinema (.cast) menjadi video MP4 untuk tim konten.

Hasil: video "raw" 1920x1080 (default), 30 fps, latar gelap, tanpa efek tambahan,
siap dipakai di Premiere / DaVinci / CapCut.

Pemakaian:
  python3 scripts/cast2mp4.py casts/01-start.cast                 # → casts/01-start.mp4
  python3 scripts/cast2mp4.py casts/*.cast --outdir video-raw     # banyak file sekaligus
  python3 scripts/cast2mp4.py casts/02-load-before.cast --size 3840x2160 --fps 60
  python3 scripts/cast2mp4.py casts/*.cast --idle-limit 2 --suffix=-ringkas   # pangkas jeda diam

Butuh: python3, ffmpeg, dan paket pip `pyte` + `pillow`
  (WSL: sudo apt install -y ffmpeg python3-pip && pip install --user pyte pillow)
"""
import argparse
import json
import os
import shutil
import subprocess
import sys

try:
    import pyte
    from PIL import Image, ImageDraw, ImageFont
except ImportError:
    sys.exit("Butuh paket pyte dan pillow: pip install --user pyte pillow")

BG = (13, 17, 23)        # latar (#0d1117)
FG = (230, 237, 243)     # teks default
CURSOR = (88, 166, 255)

# Palet 16 warna dasar (mirip tema terminal gelap modern)
BASE16 = {
    "black": (72, 79, 88), "red": (255, 123, 114), "green": (63, 185, 80), "brown": (210, 153, 34),
    "yellow": (210, 153, 34), "blue": (88, 166, 255), "magenta": (188, 140, 255), "cyan": (57, 197, 207),
    "white": (177, 186, 196),
    "brightblack": (110, 118, 129), "brightred": (255, 161, 152), "brightgreen": (86, 211, 100),
    "brightbrown": (227, 179, 65), "brightyellow": (227, 179, 65), "brightblue": (121, 192, 255),
    "brightmagenta": (210, 168, 255), "brightcyan": (86, 212, 221), "brightwhite": (240, 246, 252),
}

# Warna latar dasar dibuat lebih gelap agar blok berwarna tidak menyilaukan di video
BG16 = {
    "black": (22, 27, 34), "red": (103, 30, 30), "green": (20, 70, 35), "brown": (90, 70, 20),
    "yellow": (90, 70, 20), "blue": (24, 52, 99), "magenta": (70, 40, 110), "cyan": (15, 75, 85),
    "white": (110, 118, 129),
}

FONT_CANDIDATES = [
    "/usr/share/fonts/truetype/dejavu/DejaVuSansMono.ttf",
    "/usr/share/fonts/TTF/DejaVuSansMono.ttf",
    "/Library/Fonts/DejaVuSansMono.ttf",
    "C:/Windows/Fonts/consola.ttf",
]
FONT_BOLD_CANDIDATES = [
    "/usr/share/fonts/truetype/dejavu/DejaVuSansMono-Bold.ttf",
    "/usr/share/fonts/TTF/DejaVuSansMono-Bold.ttf",
    "C:/Windows/Fonts/consolab.ttf",
]


def first_existing(paths):
    for p in paths:
        if os.path.exists(p):
            return p
    return None


def color(value, default, bold=False, background=False):
    if value in (None, "default"):
        return default
    if isinstance(value, str) and len(value) == 6:
        try:
            return tuple(int(value[i:i + 2], 16) for i in (0, 2, 4))
        except ValueError:
            return default
    name = value
    if background and name in BG16:
        return BG16[name]
    if bold and name in BASE16 and not name.startswith("bright"):
        name = "bright" + name
    return BASE16.get(name, default)


def read_cast(path, idle_limit=0.0):
    with open(path, encoding="utf-8") as f:
        header = json.loads(f.readline())
        events, prev, shift = [], 0.0, 0.0
        for line in f:
            line = line.strip()
            if not line:
                continue
            ev = json.loads(line)
            if len(ev) >= 3 and ev[1] == "o":
                t = float(ev[0])
                # pangkas jeda diam yang lebih lama dari idle_limit (seperti asciinema rec -i)
                if idle_limit > 0 and t - prev > idle_limit:
                    shift += (t - prev) - idle_limit
                prev = t
                events.append((t - shift, ev[2]))
    return header, events


def scan_used(events, cols, rows):
    """Cari kolom terjauh yang pernah berisi teks, agar font bisa dibuat lebih besar."""
    screen = pyte.Screen(cols, rows)
    stream = pyte.Stream(screen)
    used = 1
    for _, data in events:
        stream.feed(data)
        for y in screen.dirty:
            row = screen.buffer[y]
            for x in range(cols - 1, used - 1, -1):
                if (row[x].data or " ") != " " or (row[x].bg not in (None, "default")):
                    used = x + 1
                    break
        screen.dirty.clear()
    return min(cols, used + 2)


def fit_font(cols, rows, width, height, pad, font_path):
    size = 60
    while size > 8:
        font = ImageFont.truetype(font_path, size)
        cw = font.getlength("M")
        lh = int(size * 1.28)
        if cols * cw <= width - 2 * pad and rows * lh <= height - 2 * pad:
            return size, cw, lh
        size -= 1
    font = ImageFont.truetype(font_path, 8)
    return 8, font.getlength("M"), int(8 * 1.28)


def view_top(screen, view_rows):
    """Baris awal jendela tampilan: ikuti kursor/baris terakhir yang terisi (seperti kamera)."""
    if view_rows >= screen.lines:
        return 0
    last = screen.cursor.y
    for y in range(screen.lines - 1, -1, -1):
        if any((c.data or " ") != " " for c in screen.buffer[y].values()):
            last = max(last, y)
            break
    return max(0, last - view_rows + 1)


def render(screen, fonts, cw, lh, ox, oy, width, height, show_cursor, view_cols=None, view_rows=None):
    """Kembalikan (frame dengan kursor, frame tanpa kursor) sebagai bytes RGB."""
    img = Image.new("RGB", (width, height), BG)
    draw = ImageDraw.Draw(img)
    vcols = view_cols or screen.columns
    vrows = view_rows or screen.lines
    top = view_top(screen, vrows)
    for vy in range(vrows):
        y = top + vy
        if y >= screen.lines:
            break
        row = screen.buffer[y]
        x = 0
        while x < vcols:
            ch = row[x]
            fg = color(ch.fg, FG, ch.bold)
            bg = color(ch.bg, BG, background=True)
            if ch.reverse:
                fg, bg = bg, fg
            bold = ch.bold
            # gabungkan karakter berurutan dengan gaya sama menjadi satu run
            start, text = x, [ch.data or " "]
            x += 1
            while x < vcols:
                c2 = row[x]
                f2, b2 = color(c2.fg, FG, c2.bold), color(c2.bg, BG, background=True)
                if c2.reverse:
                    f2, b2 = b2, f2
                if (f2, b2, c2.bold) != (fg, bg, bold):
                    break
                text.append(c2.data or " ")
                x += 1
            px, py = ox + start * cw, oy + vy * lh
            if bg != BG:
                draw.rectangle([px, py, ox + x * cw, py + lh], fill=bg)
            s = "".join(text)
            if s.strip():
                # gambar per karakter agar tetap rata di grid walau ada glyph lebar
                f = fonts[1] if bold else fonts[0]
                for i, c in enumerate(s):
                    if c != " ":
                        draw.text((px + i * cw, py + (lh - f.size) * 0.45), c, font=f, fill=fg)
    off = img.tobytes()
    on = off
    if show_cursor and not screen.cursor.hidden and top <= screen.cursor.y < top + vrows and screen.cursor.x < vcols:
        cx, cy = ox + screen.cursor.x * cw, oy + (screen.cursor.y - top) * lh
        draw.rectangle([cx, cy + lh * 0.1, cx + cw, cy + lh * 0.92], outline=CURSOR, width=2)
        on = img.tobytes()
    return on, off


def convert(path, out, width, height, fps, speed, pad, cursor, idle_limit=0.0, max_rows=34, autofit=True):
    header, events = read_cast(path, idle_limit)
    cols, rows = int(header.get("width", 100)), int(header.get("height", 30))
    view_cols = scan_used(events, cols, rows) if autofit else cols
    view_rows = min(rows, max_rows) if autofit else rows
    font_path = first_existing(FONT_CANDIDATES)
    if not font_path:
        sys.exit("Font monospace tidak ditemukan (pasang fonts-dejavu-core).")
    bold_path = first_existing(FONT_BOLD_CANDIDATES) or font_path
    size, cw, lh = fit_font(view_cols, view_rows, width, height, pad, font_path)
    fonts = (ImageFont.truetype(font_path, size), ImageFont.truetype(bold_path, size))
    ox = int((width - view_cols * cw) / 2)
    oy = int((height - view_rows * lh) / 2)

    screen = pyte.Screen(cols, rows)
    stream = pyte.Stream(screen)
    duration = (events[-1][0] if events else 0) / speed + 1.5  # tahan frame terakhir 1,5 detik
    total = int(duration * fps) + 1

    cmd = ["ffmpeg", "-y", "-loglevel", "error", "-f", "rawvideo", "-pix_fmt", "rgb24",
           "-s", f"{width}x{height}", "-r", str(fps), "-i", "-",
           "-c:v", "libx264", "-preset", "veryfast", "-crf", "18", "-pix_fmt", "yuv420p",
           "-movflags", "+faststart", out]
    ff = subprocess.Popen(cmd, stdin=subprocess.PIPE)
    idx, frames, dirty = 0, None, True
    for n in range(total):
        t = n / fps * speed
        while idx < len(events) and events[idx][0] <= t:
            stream.feed(events[idx][1])
            idx += 1
            dirty = True
        if dirty or frames is None:  # gambar ulang hanya bila isi layar berubah
            frames = render(screen, fonts, cw, lh, ox, oy, width, height, cursor, view_cols, view_rows)
            dirty = False
        blink_on = (n // max(1, fps // 2)) % 2 == 0
        ff.stdin.write(frames[0] if blink_on else frames[1])
        if n % (fps * 10) == 0:
            print(f"\r  {os.path.basename(path)}: {n / fps:5.0f}/{duration:.0f} detik", end="", flush=True)
    ff.stdin.close()
    if ff.wait() != 0:
        sys.exit(f"ffmpeg gagal untuk {path}")
    print(f"\r  {os.path.basename(path)} → {out} ({duration:.0f} detik, {width}x{height}, font {size}px)")


def main():
    ap = argparse.ArgumentParser(description="Ubah .cast asciinema menjadi MP4 raw untuk tim konten")
    ap.add_argument("casts", nargs="+", help="file .cast")
    ap.add_argument("--outdir", help="folder hasil (default: di sebelah file .cast)")
    ap.add_argument("--size", default="1920x1080", help="resolusi, mis. 1920x1080 atau 3840x2160")
    ap.add_argument("--fps", type=int, default=30)
    ap.add_argument("--speed", type=float, default=1.0, help="kecepatan putar (1 = asli)")
    ap.add_argument("--pad", type=int, default=60, help="jarak tepi dalam piksel")
    ap.add_argument("--no-cursor", action="store_true", help="sembunyikan kursor berkedip")
    ap.add_argument("--idle-limit", type=float, default=0, help="pangkas jeda diam lebih dari N detik (0 = tidak)")
    ap.add_argument("--rows", type=int, default=34, help="maksimal baris yang ditampilkan (bingkai otomatis)")
    ap.add_argument("--no-autofit", action="store_true", help="tampilkan seluruh ukuran terminal apa adanya")
    ap.add_argument("--suffix", default="", help="akhiran nama file hasil, mis. -ringkas")
    a = ap.parse_args()
    if not shutil.which("ffmpeg"):
        sys.exit("ffmpeg belum terpasang (WSL: sudo apt install -y ffmpeg)")
    width, height = (int(v) for v in a.size.lower().split("x"))
    for c in a.casts:
        outdir = a.outdir or os.path.dirname(os.path.abspath(c))
        os.makedirs(outdir, exist_ok=True)
        out = os.path.join(outdir, os.path.splitext(os.path.basename(c))[0] + a.suffix + ".mp4")
        convert(c, out, width, height, a.fps, a.speed, a.pad, not a.no_cursor,
                a.idle_limit, a.rows, not a.no_autofit)


if __name__ == "__main__":
    main()
