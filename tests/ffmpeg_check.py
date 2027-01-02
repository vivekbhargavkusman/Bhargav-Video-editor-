#!/usr/bin/env python3
"""Runs the commands the engine produces through a real FFmpeg.

Usage: python3 tests/ffmpeg_check.py path/to/libbve.so
Build the library first:
  g++ -std=c++23 -O2 -shared -fPIC -Isrc src/bve_core.cpp -o libbve.so
"""
import ctypes
import os
import re
import shutil
import struct
import subprocess
import sys
import tempfile
import zlib

FFMPEG = os.environ.get("FFMPEG", "ffmpeg")
FFPROBE = os.environ.get("FFPROBE", "ffprobe")


class Clip(ctypes.Structure):
    _fields_ = [(name, ctypes.c_double) for name in
                ("start", "length", "speed", "volume", "fade_in", "fade_out",
                 "still")] + [("has_audio", ctypes.c_int32),
                              ("reserved", ctypes.c_int32)]


class Render(ctypes.Structure):
    _fields_ = [(name, ctypes.c_int32)
                for name in ("width", "height", "denoise", "reserved")]


class Mix(ctypes.Structure):
    _fields_ = [("total", ctypes.c_double),
                ("music_volume", ctypes.c_double),
                ("has_music", ctypes.c_int32), ("duck", ctypes.c_int32),
                ("normalize", ctypes.c_int32),
                ("faststart", ctypes.c_int32)]


class Mark(ctypes.Structure):
    _fields_ = [("picture", ctypes.c_char_p), ("blur", ctypes.c_double)] + [
        (name, ctypes.c_int32)
        for name in ("first", "last", "x", "y", "width", "height")]


lib = ctypes.CDLL(os.path.abspath(sys.argv[1]))
lib.bve_frame_count.restype = ctypes.c_int64
failures = []


def check(ok, what):
    print(("  ok    " if ok else "  FAIL  ") + what)
    if not ok:
        failures.append(what)


def engine(name, *values):
    """Calls an engine function twice (size, then data)."""
    function = getattr(lib, name)
    values = [v.encode() if isinstance(v, str) else v for v in values]
    size = function(*values, None, 0)
    assert size > 0, f"{name} returned {size}"
    buffer = ctypes.create_string_buffer(size)
    assert function(*values, buffer, size) == size
    return buffer.raw[:size].decode().split("\0")[:-1]


def ffmpeg(args, ok=True):
    done = subprocess.run([FFMPEG, "-nostdin"] + args, capture_output=True,
                          text=True, errors="replace", timeout=300)
    if ok and done.returncode != 0:
        raise AssertionError(f"ffmpeg failed: {args}\n{done.stderr[-1500:]}")
    return done


def make(path, *args):
    ffmpeg(["-v", "error", "-y", *args, path])
    return path


def probe(path, stream, entries):
    done = subprocess.run(
        [FFPROBE, "-v", "error", "-count_frames", "-select_streams", stream,
         "-show_entries", entries, "-of", "default=nw=1:nk=1", path],
        capture_output=True, text=True, timeout=120)
    return done.stdout.split()


def frames(path):
    out = probe(path, "v:0", "stream=nb_read_frames")
    return int(out[0]) if out else 0


def size_of(path):
    return tuple(int(v) for v in probe(path, "v:0", "stream=width,height")[:2])


def samples(path):
    done = subprocess.run(
        [FFMPEG, "-nostdin", "-v", "error", "-i", path, "-map", "0:a:0",
         "-f", "s16le", "-ac", "2", "-ar", "48000", "-"],
        capture_output=True, timeout=120)
    return len(done.stdout) // 4


def duration(path):
    out = subprocess.run(
        [FFPROBE, "-v", "error", "-show_entries", "format=duration", "-of",
         "csv=p=0", path], capture_output=True, text=True, timeout=60)
    try:
        return float(out.stdout.strip())
    except ValueError:
        return 0.0


def picture(path, index, out):
    ffmpeg(["-v", "error", "-y", "-i", path, "-vf", f"select=eq(n\\,{index})",
            "-frames:v", "1", out])
    return out


def psnr(a, b):
    done = ffmpeg(["-i", a, "-i", b, "-lavfi", "psnr", "-f", "null", "-"])
    found = re.search(r"average:([0-9.]+|inf)", done.stderr)
    return float(found.group(1)) if found else 0.0


def left_edge_is_black(png):
    done = subprocess.run(
        [FFMPEG, "-nostdin", "-v", "error", "-i", png, "-vf",
         "crop=8:ih:0:0", "-f", "rawvideo", "-pix_fmt", "gray", "-"],
        capture_output=True, timeout=60)
    return sum(done.stdout) / max(1, len(done.stdout)) < 20


def index_before_data(path):
    """True if the MP4 index (moov) comes before the media data (mdat)."""
    order = []
    with open(path, "rb") as f:
        while header := f.read(8):
            length, kind = struct.unpack(">I4s", header)
            read = 8
            if length == 1:
                length = struct.unpack(">Q", f.read(8))[0]
                read = 16
            order.append(kind)
            if length < read:
                break
            f.seek(length - read, 1)
    return (b"moov" in order and b"mdat" in order
            and order.index(b"moov") < order.index(b"mdat"))


def render(work, name, source, clip, width=1280, height=720, denoise=False):
    out = os.path.join(work, name)
    settings = Render(width, height, int(denoise), 0)
    ffmpeg(engine("bve_segment_args", ctypes.byref(clip),
                  ctypes.byref(settings), source, out))
    return out


def box_png(path, width, height, box, rgba):
    """A see-through PNG with one box (x, y, w, h) of one colour."""
    x, y, w, h = box
    empty = bytes(width * 4)
    row = bytearray(empty)
    row[x * 4:(x + w) * 4] = bytes(rgba) * w
    data = b"".join(b"\0" + (bytes(row) if y <= j < y + h else empty)
                    for j in range(height))

    def chunk(kind, body):
        return (struct.pack(">I", len(body)) + kind + body
                + struct.pack(">I", zlib.crc32(kind + body)))

    header = struct.pack(">IIBBBBB", width, height, 8, 6, 0, 0, 0)
    with open(path, "wb") as f:
        f.write(b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", header)
                + chunk(b"IDAT", zlib.compress(data)) + chunk(b"IEND", b""))
    return path


def render_marked(work, name, source, clip, marks, width=1280, height=720):
    out = os.path.join(work, name)
    settings = Render(width, height, 0, 0)
    ffmpeg(engine("bve_marked_segment_args", ctypes.byref(clip),
                  ctypes.byref(settings), (Mark * len(marks))(*marks),
                  len(marks), source, out))
    return out


def picture_mark(file, first, last):
    return Mark(file.encode(), 0, first, last, 0, 0, 0, 0)


def blur_mark(first, last, x, y, width, height):
    return Mark(None, 20, first, last, x, y, width, height)


def regions(path, box, channels="rgb24"):
    """The pixels of the box (x, y, w, h) in every frame."""
    x, y, w, h = box
    done = subprocess.run(
        [FFMPEG, "-nostdin", "-v", "error", "-i", path, "-vf",
         f"crop={w}:{h}:{x}:{y},format={channels}", "-f", "rawvideo", "-"],
        capture_output=True, timeout=120)
    size = w * h * (3 if channels == "rgb24" else 1)
    return [done.stdout[at:at + size]
            for at in range(0, len(done.stdout), size)]


def mean(values):
    return sum(values) / max(1, len(values))


def red_frames(path, box):
    return [n for n, f in enumerate(regions(path, box))
            if mean(f[0::3]) > 180 and mean(f[1::3]) < 70
            and mean(f[2::3]) < 70]


def flat_frames(path, box):
    """Frames in which the detail inside the box is gone."""
    out = []
    for n, f in enumerate(regions(path, box, "gray")):
        middle = mean(f)
        if mean([abs(v - middle) for v in f]) < 15:
            out.append(n)
    return out


def expect_segment(path, clip, width, height, what):
    count = lib.bve_frame_count(ctypes.byref(clip))
    got = (frames(path), samples(path), size_of(path))
    check(got == (count, count * 1600, (width, height)),
          f"{what}: {got[0]} frames, {got[1]} samples, {got[2][0]}x{got[2][1]}")


def clip_of(start=0.0, length=2.0, speed=1.0, volume=1.0, fade_in=0.0,
            fade_out=0.0, still=-1.0, has_audio=1):
    return Clip(start, length, speed, volume, fade_in, fade_out, still,
                has_audio, 0)


def main():
    work = tempfile.mkdtemp(prefix="bve-check-")
    os.chmod(work, 0o755)

    def p(name):
        return os.path.join(work, name)

    test = ["-f", "lavfi", "-i", "testsrc2=s=640x360:r=30:d=6"]
    tone = ["-f", "lavfi", "-i", "sine=f=440:r=48000:d=6"]
    h264 = ["-c:v", "libx264", "-preset", "veryfast", "-pix_fmt", "yuv420p"]
    normal = make(p("normal.mp4"), *test, *tone, *h264, "-c:a", "aac")
    silent = make(p("silent.mp4"), *test, *h264)
    # A screen recording: nothing changes between second 1 and second 5.
    recording = make(p("recording.mp4"), *test, *tone, "-vf",
                     "select='lt(t,1)+gte(t,5)'", "-fps_mode", "vfr", *h264,
                     "-g", "300", "-c:a", "aac")
    # A phone video stored sideways with a rotation flag.
    portrait = make(p("portrait.mp4"), "-display_rotation", "90", "-i", normal,
                    "-c", "copy")
    odd = make(p("odd.mp4"), "-f", "lavfi", "-i",
               "testsrc2=s=427x241:r=25:d=2", "-c:v", "libx264", "-pix_fmt",
               "yuv444p")
    offset = make(p("offset.mp4"), *test, *tone, *h264, "-c:a", "aac",
                  "-output_ts_offset", "20")

    print("Clips")
    clip = clip_of(1.0, 2.0)
    out = render(work, "plain.mov", normal, clip)
    expect_segment(out, clip, 1280, 720, "normal speed")

    clip = clip_of(0.5, 4.0, speed=4.0, fade_in=0.3, fade_out=0.3)
    out = render(work, "fast.mov", normal, clip, denoise=True)
    expect_segment(out, clip, 1280, 720, "4x with fades and noise reduction")

    clip = clip_of(2.0, 1.0, speed=0.25, volume=0.5)
    out = render(work, "slow.mov", normal, clip, 1920, 1080)
    expect_segment(out, clip, 1920, 1080, "quarter speed in 1080p")

    clip = clip_of(1.0, 2.0, has_audio=0)
    out = render(work, "quiet.mov", silent, clip)
    expect_segment(out, clip, 1280, 720, "video without sound")

    clip = clip_of(5.9, 1.0)
    out = render(work, "end.mov", normal, clip)
    expect_segment(out, clip, 1280, 720, "range running past the end")

    clip = clip_of(2.0, 2.0)
    out = render(work, "screen.mov", recording, clip)
    expect_segment(out, clip, 1280, 720, "screen recording, static part")
    truth = make(p("truth.png"), "-i", recording, "-vf",
                 "select=eq(n\\,29),scale=1280:720", "-frames:v", "1")
    quality = psnr(picture(out, 0, p("got.png")), truth)
    check(quality > 30, f"screen recording shows the right picture "
                        f"(PSNR {quality:.1f} dB)")

    clip = clip_of(3.0, 1.0)
    out = render(work, "offset.mov", offset, clip)
    expect_segment(out, clip, 1280, 720, "file whose clock starts at 20 s")

    clip = clip_of(0.0, 1.0)
    out = render(work, "tall.mov", portrait, clip, 720, 1280)
    expect_segment(out, clip, 720, 1280, "sideways phone video, 9:16")
    check(not left_edge_is_black(picture(out, 0, p("tall.png"))),
          "it is turned upright and fills the 9:16 frame")
    out = render(work, "boxed.mov", portrait, clip)
    check(left_edge_is_black(picture(out, 0, p("boxed.png"))),
          "it gets black bars in a 16:9 frame")

    clip = clip_of(0.0, 1.0, has_audio=0)
    out = render(work, "odd.mov", odd, clip)
    expect_segment(out, clip, 1280, 720, "odd picture size, 25 fps")

    print("Freeze frame")
    clip = clip_of(0.0, 1.5, still=2.0)
    out = render(work, "freeze.mov", normal, clip)
    expect_segment(out, clip, 1280, 720, "freeze frame held 1.5 s")
    truth = make(p("still.png"), "-ss", "2", "-i", normal, "-vf",
                 "scale=1280:720", "-frames:v", "1")
    first = psnr(picture(out, 0, p("a.png")), truth)
    last = psnr(picture(out, 44, p("b.png")), truth)
    check(first > 30 and last > 30,
          f"it shows the chosen picture (PSNR {first:.1f} / {last:.1f} dB)")

    print("Marks")
    red = (255, 0, 0, 255)
    arrow_at = (800, 100, 200, 120)  # where the box is drawn
    arrow = box_png(p("arrow.png"), 1280, 720, arrow_at, red)
    checks = make(p("checks.mp4"), "-f", "lavfi", "-i",
                  "nullsrc=s=640x360:r=30:d=6,geq=lum='if(mod(floor(X/8)"
                  "+floor(Y/8),2),235,16)':cb=128:cr=128", *tone, *h264,
                  "-c:a", "aac")
    hidden = (200, 400, 320, 160)  # the blurred area
    inside = (240, 440, 240, 80)  # well inside it
    elsewhere = (800, 400, 240, 80)
    clip = clip_of(1.0, 2.0)
    plain = render(work, "checks.mov", checks, clip)
    out = render_marked(work, "marked.mov", checks, clip,
                        [picture_mark(arrow, 15, 44),
                         blur_mark(30, 59, *hidden)])
    expect_segment(out, clip, 1280, 720, "picture and blur")
    got = red_frames(out, arrow_at)
    check(got == list(range(15, 45)),
          f"the picture is there from frame 15 to 44: {got[:1]}..{got[-1:]}")
    got = flat_frames(out, inside)
    check(got == list(range(30, 60)),
          f"the area is blurred from frame 30 to 59: {got[:1]}..{got[-1:]}")
    check(not flat_frames(out, elsewhere) and not flat_frames(plain, inside),
          "nothing else is blurred")
    first = psnr(picture(out, 0, p("m0.png")), picture(plain, 0, p("p0.png")))
    check(first > 35, f"a frame without marks is untouched ({first:.1f} dB)")

    # A half black layer (the spotlight) halves the brightness.
    shade = box_png(p("shade.png"), 1280, 720, (0, 0, 1280, 360),
                    (0, 0, 0, 128))
    out = render_marked(work, "shade.mov", normal, clip,
                        [picture_mark(shade, 0, 59)])
    top, bottom = (0, 0, 1280, 300), (0, 420, 1280, 300)
    clear = render(work, "clear.mov", normal, clip)
    dark = mean(regions(out, top, "gray")[5])
    light = mean(regions(clear, top, "gray")[5])
    same = mean(regions(out, bottom, "gray")[5])
    was = mean(regions(clear, bottom, "gray")[5])
    check(0.4 < dark / light < 0.6 and abs(same - was) < 3,
          f"see-through layers darken ({light:.0f} -> {dark:.0f}), the rest "
          f"stays ({was:.0f} -> {same:.0f})")

    # Many marks at once, on a freeze frame, a sound clip and in 9:16.
    freeze = clip_of(0.0, 1.5, still=2.0)
    many = [picture_mark(arrow, n, n + 2) for n in range(0, 45, 3)]
    many += [blur_mark(0, 44, *hidden), blur_mark(0, 44, 0, 0, 2, 2),
             blur_mark(0, 44, 1270, 710, 10, 10)]
    out = render_marked(work, "marked_freeze.mov", checks, freeze, many)
    expect_segment(out, freeze, 1280, 720, "18 marks on a freeze frame")
    check(len(red_frames(out, arrow_at)) == 45
          and len(flat_frames(out, inside)) == 45, "all of them show")
    voice = make(p("voice.wav"), *tone)
    sound = clip_of(0.0, 1.0)
    sound.reserved = 1  # no picture
    out = render_marked(work, "marked_sound.mov", voice, sound,
                        [picture_mark(arrow, 0, 9)])
    expect_segment(out, sound, 1280, 720, "mark over a sound clip")
    check(red_frames(out, arrow_at) == list(range(10)), "it shows there too")
    tall = box_png(p("tall_mark.png"), 720, 1280, (100, 100, 200, 120), red)
    os.makedirs(p("100%d folder"), exist_ok=True)
    shutil.copy(tall, p("100%d folder/mark.png"))
    short_clip = clip_of(0.0, 1.0)
    out = render_marked(work, "marked_tall.mov", portrait, short_clip,
                        [picture_mark(p("100%d folder/mark.png"), 0, 29)],
                        720, 1280)
    expect_segment(out, short_clip, 720, 1280, "mark in 9:16, % in the path")
    check(len(red_frames(out, (100, 100, 200, 120))) == 30, "it is drawn")

    print("Joining")
    parts = ["plain.mov", "fast.mov", "quiet.mov", "freeze.mov",
             "marked.mov"]
    listing = p("list.txt")
    with open(listing, "w") as f:
        f.writelines(f"file '{name}'\n" for name in parts)
    total = sum(frames(p(name)) for name in parts) / 30

    def finish(name, music="", volume=0.3, duck=False, normalize=False,
               faststart=True):
        out = p(name)
        mix = Mix(total, volume, int(bool(music)), int(duck), int(normalize),
                  int(faststart))
        ffmpeg(engine("bve_finish_args", ctypes.byref(mix), listing,
                      music or None, out))
        return out

    def expect_video(out, what):
        d, n = duration(out), frames(out)
        check(abs(d - total) < 0.1 and n == round(total * 30),
              f"{what}: {d:.3f} s of {total:.3f} s, {n} frames")

    out = finish("joined.mp4")
    expect_video(out, "plain join")
    check(index_before_data(out), "index is at the front (+faststart)")

    make(p("cover.png"), "-f", "lavfi", "-i", "color=red:s=64x64",
         "-frames:v", "1")
    short = make(p("short.m4a"), "-f", "lavfi", "-i", "sine=f=220:d=1.5",
                 "-i", p("cover.png"), "-map", "0", "-map", "1", "-c:a", "aac",
                 "-c:v", "png", "-disposition:v", "attached_pic")
    long = make(p("long.wav"), "-f", "lavfi", "-i", "sine=f=330:d=60")
    expect_video(finish("music.mp4", short, duck=True),
                 "short music with cover art, repeated and ducked")
    expect_video(finish("music2.mp4", long, normalize=True),
                 "long music, loudness normalised")
    out = finish("loud.mp4", normalize=True)
    expect_video(out, "loudness normalised")
    log = ffmpeg(["-i", out, "-af", "ebur128", "-f", "null", "-"]).stderr
    levels = re.findall(r"I:\s+(-?[0-9.]+) LUFS", log)
    level = float(levels[-1]) if levels else 0.0
    check(-18.5 < level < -13.5, f"loudness is {level} LUFS (target -16)")

    print("Saving to the chosen place")
    rendered = p("joined.mp4")
    target = p("saved.mp4")
    copy = engine("bve_copy_args", rendered, target)
    check("+faststart" not in copy, "no +faststart on the copy")
    # Android shared storage can be written but not read back while writing.
    # A write-only file behaves the same way.
    locked = [copy, copy[:-1] + ["-movflags", "+faststart", copy[-1]]]
    drop = []
    if os.geteuid() == 0:
        drop = ["setpriv", "--reuid=65534", "--regid=65534", "--clear-groups"]
    results = []
    for args in locked:
        if os.path.exists(target):
            os.chmod(target, 0o644)
            os.remove(target)
        open(target, "wb").close()
        if drop:
            os.chown(target, 65534, 65534)
        os.chmod(target, 0o222)
        done = subprocess.run(drop + [FFMPEG, "-nostdin"] + args,
                              capture_output=True, text=True, timeout=120)
        os.chmod(target, 0o644)
        results.append((done.returncode == 0, duration(target)))
    check(results[0][0] and abs(results[0][1] - total) < 0.1,
          f"write-only target: saved video plays ({results[0][1]:.3f} s)")
    check(not results[1][0] and results[1][1] == 0.0,
          "the old +faststart way leaves an unplayable file there")

    print("Silence")
    gaps = make(p("gaps.m4a"), "-f", "lavfi", "-i",
                "aevalsrc='if(between(t,0,1)+between(t,2.5,3.5),"
                "0.3*sin(2*PI*440*t),0)':d=4.5:s=48000", "-c:a", "aac")
    log = ffmpeg(engine("bve_silence_args", gaps, ctypes.c_double(0),
                        ctypes.c_double(4.5), ctypes.c_double(-35),
                        ctypes.c_double(0.6))).stderr

    def keep(log_text, start, length):
        pairs = (ctypes.c_double * 32)()
        count = lib.bve_keep_ranges(
            log_text.encode(), ctypes.c_double(start), ctypes.c_double(length),
            ctypes.c_double(0.15), ctypes.c_double(0.1), pairs, 16)
        return [(round(pairs[2 * i], 2), round(pairs[2 * i + 1], 2))
                for i in range(count)]

    def close(got, want):
        return len(got) == len(want) and all(
            abs(a - c) < 0.08 and abs(b - d) < 0.08
            for (a, b), (c, d) in zip(got, want))

    got = keep(log, 0, 4.5)
    check(close(got, [(0, 1.15), (2.35, 3.65)]), f"pauses found: keep {got}")
    log = ffmpeg(engine("bve_silence_args", gaps, ctypes.c_double(0.5),
                        ctypes.c_double(2.5), ctypes.c_double(-35),
                        ctypes.c_double(0.6))).stderr
    got = keep(log, 0.5, 2.5)
    check(close(got, [(0.5, 1.15), (2.35, 3.0)]),
          f"inside a trimmed clip: keep {got}")

    print("Preview copy and thumbnails")
    for name, source, want in (("proxy.mp4", normal, (640, 360)),
                               ("proxy_tall.mp4", portrait, (360, 640)),
                               ("proxy_odd.mp4", odd, (426, 240))):
        out = p(name)
        ffmpeg(engine("bve_proxy_args", source, out))
        check(size_of(out) == want and abs(duration(out) - duration(source))
              < 0.15, f"{name}: {size_of(out)}")
    big = make(p("big.mp4"), "-f", "lavfi", "-i", "testsrc2=s=1920x1080:d=1",
               *h264)
    ffmpeg(engine("bve_proxy_args", big, p("proxy_big.mp4")))
    check(size_of(p("proxy_big.mp4")) == (960, 540), "1080p becomes 960x540")

    for at in (0.0, 3.0, 5.99):
        out = p(f"thumb{int(at)}.jpg")
        ffmpeg(engine("bve_thumbnail_args", normal, ctypes.c_double(at),
                      ctypes.c_int32(96), out))
        check(os.path.exists(out) and size_of(out)[1] == 96,
              f"thumbnail at {at} s")

    shutil.rmtree(work, ignore_errors=True)
    print(f"\n{len(failures)} check(s) failed" if failures
          else "\nAll FFmpeg checks passed")
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
    
