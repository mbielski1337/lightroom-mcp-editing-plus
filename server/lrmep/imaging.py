import os
import re
import struct
import subprocess
from typing import Any, Dict, List, Optional, Tuple

from .errors import ToolError

SIPS = "/usr/bin/sips"
SIPS_TIMEOUT = 30
MAX_PIXELS = 40000000
WORK_NAME = re.compile(r"^py_[0-9]+_[0-9]+\.bmp$")

SOF_MARKERS = frozenset([0xC0, 0xC1, 0xC2, 0xC3, 0xC5, 0xC6, 0xC7, 0xC9, 0xCA, 0xCB, 0xCD, 0xCE, 0xCF])
STANDALONE_MARKERS = frozenset([0xD8, 0x01, 0xD0, 0xD1, 0xD2, 0xD3, 0xD4, 0xD5, 0xD6, 0xD7])

HIGHLIGHT_SUM = 2540000
SHADOW_SUM = 10000
NEUTRAL_LOW = 400000
NEUTRAL_HIGH = 2200000

ROW_NAMES = ("top", "middle", "bottom")
COLUMN_NAMES = ("left", "center", "right")

STATS_NOTE = (
    "Measured on an 8-bit sRGB preview rendered by Lightroom, not on raw data. "
    "Luma uses Rec.709 weights on gamma-encoded values."
)
WB_NOT_ENOUGH = "Not enough near-neutral pixels for a white balance hint."
WB_COOL = "Near-neutral areas lean cool (blue); a higher Temperature would warm them."
WB_WARM = "Near-neutral areas lean warm (yellow/red); a lower Temperature would cool them."
WB_NEUTRAL_TEMPERATURE = "Near-neutral areas have a neutral temperature."
WB_GREEN = "They lean green; a higher Tint (toward magenta) would correct it."
WB_MAGENTA = "They lean magenta; a lower Tint (toward green) would correct it."
WB_NEUTRAL = "Near-neutral areas look neutral."


class BmpImage(object):
    __slots__ = ("width", "height", "bpp", "stride", "top_down", "pixel_offset", "r_off", "g_off", "b_off", "data")

    def __init__(self, width: int, height: int, bpp: int, stride: int, top_down: bool, pixel_offset: int,
                 r_off: int, g_off: int, b_off: int, data: bytes) -> None:
        self.width = width
        self.height = height
        self.bpp = bpp
        self.stride = stride
        self.top_down = top_down
        self.pixel_offset = pixel_offset
        self.r_off = r_off
        self.g_off = g_off
        self.b_off = b_off
        self.data = data

    def row_start(self, y: int) -> int:
        line = y if self.top_down else self.height - 1 - y
        return self.pixel_offset + self.stride * line

    def pixel(self, x: int, y: int) -> Tuple[int, int, int]:
        base = self.row_start(y) + x * (self.bpp // 8)
        return (self.data[base + self.r_off], self.data[base + self.g_off], self.data[base + self.b_off])

    def row_channels(self, y: int) -> Tuple[bytes, bytes, bytes]:
        bpc = self.bpp // 8
        start = self.row_start(y)
        row = self.data[start:start + self.width * bpc]
        return (row[self.r_off::bpc], row[self.g_off::bpc], row[self.b_off::bpc])


def _preview_invalid(reason: str) -> ToolError:
    return ToolError("preview_invalid", "The preview is not a readable JPEG: %s." % reason)


def jpeg_size(data: bytes) -> Tuple[int, int]:
    size = len(data)
    if size < 4 or data[0] != 0xFF or data[1] != 0xD8:
        raise _preview_invalid("it does not start with a JPEG marker")
    index = 2
    while True:
        if index >= size:
            raise _preview_invalid("no frame header was found")
        if data[index] != 0xFF:
            raise _preview_invalid("the segment structure is broken")
        position = index + 1
        while position < size and data[position] == 0xFF:
            position += 1
        if position >= size:
            raise _preview_invalid("the data ends inside a marker")
        marker = data[position]
        if marker in STANDALONE_MARKERS:
            index = position + 1
            continue
        if marker == 0xDA or marker == 0xD9:
            raise _preview_invalid("the image data starts before a frame header")
        if position + 2 >= size:
            raise _preview_invalid("the data ends inside a segment header")
        length = (data[position + 1] << 8) | data[position + 2]
        if length < 2:
            raise _preview_invalid("a segment has an impossible length")
        if marker in SOF_MARKERS:
            if position + 7 >= size:
                raise _preview_invalid("the frame header is truncated")
            height = (data[position + 4] << 8) | data[position + 5]
            width = (data[position + 6] << 8) | data[position + 7]
            if width == 0 or height == 0:
                raise _preview_invalid("the frame header has no size")
            return (width, height)
        index = position + 1 + length


def _run_sips(argv: List[str], dst: str) -> None:
    try:
        completed = subprocess.run(
            argv,
            stdin=subprocess.DEVNULL,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            timeout=SIPS_TIMEOUT,
            check=False,
        )
    except FileNotFoundError:
        raise ToolError("sips_failed", "/usr/bin/sips is missing on this Mac.")
    except subprocess.TimeoutExpired:
        raise ToolError("sips_failed", "/usr/bin/sips did not finish within %d s." % SIPS_TIMEOUT)
    except OSError as exc:
        raise ToolError("sips_failed", "/usr/bin/sips could not start: %s" % (exc.strerror or exc))
    if completed.returncode != 0:
        text = (completed.stderr or b"").decode("utf-8", errors="replace")[:200].strip()
        raise ToolError("sips_failed", "/usr/bin/sips failed with status %d: %s" % (completed.returncode, text))
    if not os.path.isfile(dst):
        text = (completed.stderr or b"").decode("utf-8", errors="replace")[:200].strip()
        raise ToolError("sips_failed", "/usr/bin/sips wrote no output file. %s" % text)


def sips_jpeg(src: str, dst: str, max_edge: int, quality: int) -> None:
    _run_sips(
        [SIPS, "-Z", str(int(max_edge)), "-s", "format", "jpeg", "-s", "formatOptions", str(int(quality)),
         src, "--out", dst],
        dst,
    )


def sips_to_bmp(src: str, dst: str, max_edge: Optional[int]) -> None:
    argv = [SIPS]
    if max_edge:
        argv += ["-Z", str(int(max_edge))]
    argv += ["-s", "format", "bmp", src, "--out", dst]
    _run_sips(argv, dst)


def sips_crop(src: str, dst: str, top: int, left: int, height: int, width: int) -> None:
    _run_sips(
        [SIPS, "-c", str(int(height)), str(int(width)), "--cropOffset", str(int(top)), str(int(left)),
         src, "--out", dst],
        dst,
    )


def _bmp_invalid(reason: str) -> ToolError:
    return ToolError("bmp_invalid", "The converted BMP could not be read: %s." % reason)


def parse_bmp(data: bytes) -> BmpImage:
    if len(data) < 54 or data[0:2] != b"BM":
        raise _bmp_invalid("it is not a BMP file")
    pixel_offset = struct.unpack_from("<I", data, 10)[0]
    dib = struct.unpack_from("<I", data, 14)[0]
    if dib not in (40, 52, 56, 108, 124):
        raise _bmp_invalid("unsupported header size %d" % dib)
    width = struct.unpack_from("<i", data, 18)[0]
    raw_height = struct.unpack_from("<i", data, 22)[0]
    if width <= 0 or raw_height == 0:
        raise _bmp_invalid("the image has no size")
    top_down = raw_height < 0
    height = abs(raw_height)
    planes = struct.unpack_from("<H", data, 26)[0]
    bpp = struct.unpack_from("<H", data, 28)[0]
    compression = struct.unpack_from("<I", data, 30)[0]
    if planes != 1:
        raise _bmp_invalid("the plane count is not 1")
    if bpp not in (24, 32):
        raise _bmp_invalid("%d bits per pixel is not supported" % bpp)
    if compression not in (0, 3) or (compression == 3 and bpp != 32):
        raise _bmp_invalid("compression %d is not supported" % compression)
    if width * height > MAX_PIXELS:
        raise _bmp_invalid("the image is too large")
    if compression == 0:
        b_off, g_off, r_off = 0, 1, 2
    else:
        if len(data) < 66:
            raise _bmp_invalid("the channel masks are missing")
        offsets = []
        for position in (54, 58, 62):
            mask = struct.unpack_from("<I", data, position)[0]
            if mask == 0:
                raise _bmp_invalid("a channel mask is empty")
            shift = (mask & -mask).bit_length() - 1
            if shift % 8 != 0 or (mask >> shift) != 0xFF:
                raise _bmp_invalid("a channel mask is not byte aligned")
            offsets.append(shift // 8)
        r_off, g_off, b_off = offsets
    if pixel_offset < 14 + dib:
        raise _bmp_invalid("the pixel data offset is inside the header")
    stride = ((bpp * width + 31) // 32) * 4
    if pixel_offset + stride * height > len(data):
        raise _bmp_invalid("the pixel data is truncated")
    return BmpImage(width, height, bpp, stride, top_down, pixel_offset, r_off, g_off, b_off, bytes(data))


def _bgr_row(img: BmpImage, y: int, left: int, width: int) -> bytearray:
    bpc = img.bpp // 8
    start = img.row_start(y) + left * bpc
    row = img.data[start:start + width * bpc]
    line = bytearray(width * 3)
    line[0::3] = row[img.b_off::bpc]
    line[1::3] = row[img.g_off::bpc]
    line[2::3] = row[img.r_off::bpc]
    return line


def crop_bmp(img: BmpImage, left: int, top: int, width: int, height: int) -> BmpImage:
    if width <= 0 or height <= 0 or left < 0 or top < 0:
        raise _bmp_invalid("the crop box is empty")
    if left + width > img.width or top + height > img.height:
        raise _bmp_invalid("the crop box is outside the image")
    stride = ((24 * width + 31) // 32) * 4
    padding = bytes(stride - width * 3)
    out = bytearray()
    for y in range(top, top + height):
        out += _bgr_row(img, y, left, width)
        out += padding
    return BmpImage(width, height, 24, stride, True, 0, 2, 1, 0, bytes(out))


def write_bmp(img: BmpImage, path: str, work_dir: str) -> str:
    directory = os.path.realpath(os.path.dirname(os.path.abspath(path)))
    if directory != os.path.realpath(work_dir) or not WORK_NAME.match(os.path.basename(path)):
        raise ToolError("internal", "BMP files are only written as our own work files in the work folder.")
    width = img.width
    height = img.height
    stride = ((24 * width + 31) // 32) * 4
    padding = bytes(stride - width * 3)
    image_size = stride * height
    header = b"BM" + struct.pack("<IHHI", 54 + image_size, 0, 0, 54)
    header += struct.pack("<IiiHHIIiiII", 40, width, height, 1, 24, 0, image_size, 2835, 2835, 0, 0)
    body = bytearray()
    for y in range(height - 1, -1, -1):
        body += _bgr_row(img, y, 0, width)
        body += padding
    target = os.path.join(directory, os.path.basename(path))
    fd = os.open(target, os.O_WRONLY | os.O_CREAT | os.O_TRUNC | os.O_NOFOLLOW, 0o600)
    with os.fdopen(fd, "wb") as handle:
        handle.write(header)
        handle.write(bytes(body))
    return target


def zone_edges(length: int) -> Tuple[int, int, int, int]:
    return (0, length // 3, (2 * length) // 3, length)


def _percentile(histogram: List[int], total: int, percent: int) -> int:
    cumulative = 0
    for level, count in enumerate(histogram):
        cumulative += count
        if cumulative * 100 >= percent * total:
            return level
    return 255


def _white_balance_hint(count: int, total: int, sum_r: int, sum_g: int, sum_b: int) -> Dict[str, Any]:
    hint = {
        "neutral_pixels_pct": round(100.0 * count / total, 3),
        "neutral_mean": None,
        "r_over_g": None,
        "b_over_g": None,
        "temperature": "unknown",
        "tint": "unknown",
        "text": WB_NOT_ENOUGH,
    }
    if count < 200 or count * 200 < total:
        return hint
    mean_r = float(sum_r) / count
    mean_g = float(sum_g) / count
    mean_b = float(sum_b) / count
    if mean_g <= 0 or mean_r + mean_b <= 0:
        return hint
    rg = mean_r / mean_g
    bg = mean_b / mean_g
    gr = mean_g / ((mean_r + mean_b) / 2.0)
    if bg - rg > 0.04:
        temperature = "cool"
    elif rg - bg > 0.04:
        temperature = "warm"
    else:
        temperature = "neutral"
    if gr > 1.03:
        tint = "green"
    elif gr < 0.97:
        tint = "magenta"
    else:
        tint = "neutral"
    parts = []
    if temperature == "cool":
        parts.append(WB_COOL)
    elif temperature == "warm":
        parts.append(WB_WARM)
    elif tint != "neutral":
        parts.append(WB_NEUTRAL_TEMPERATURE)
    if tint == "green":
        parts.append(WB_GREEN)
    elif tint == "magenta":
        parts.append(WB_MAGENTA)
    hint["neutral_mean"] = {"r": round(mean_r, 2), "g": round(mean_g, 2), "b": round(mean_b, 2)}
    hint["r_over_g"] = round(rg, 3)
    hint["b_over_g"] = round(bg, 3)
    hint["temperature"] = temperature
    hint["tint"] = tint
    hint["text"] = " ".join(parts) if parts else WB_NEUTRAL
    return hint


def _zone_name(row: int, column: int) -> str:
    return "%s %s" % (ROW_NAMES[row], COLUMN_NAMES[column])


def compute_stats(img: BmpImage) -> Dict[str, Any]:
    width = img.width
    height = img.height
    total = width * height
    histogram = [0] * 256
    sum_s = 0
    highlights = 0
    shadows = 0
    clip_r = 0
    clip_g = 0
    clip_b = 0
    sum_r = 0
    sum_g = 0
    sum_b = 0
    neutral_count = 0
    neutral_r = 0
    neutral_g = 0
    neutral_b = 0
    zone_count = [[0, 0, 0] for _ in range(3)]
    zone_luma = [[0, 0, 0] for _ in range(3)]
    zone_chroma = [[0, 0, 0] for _ in range(3)]
    zone_high = [[0, 0, 0] for _ in range(3)]
    zone_low = [[0, 0, 0] for _ in range(3)]
    columns = zone_edges(width)
    rows = zone_edges(height)
    for zone_row in range(3):
        for y in range(rows[zone_row], rows[zone_row + 1]):
            reds, greens, blues = img.row_channels(y)
            sum_r += sum(reds)
            sum_g += sum(greens)
            sum_b += sum(blues)
            clip_r += reds.count(255)
            clip_g += greens.count(255)
            clip_b += blues.count(255)
            for zone_column in range(3):
                x0 = columns[zone_column]
                x1 = columns[zone_column + 1]
                if x0 >= x1:
                    continue
                part_s = 0
                part_chroma = 0
                part_high = 0
                part_low = 0
                for red, green, blue in zip(reds[x0:x1], greens[x0:x1], blues[x0:x1]):
                    s = 2126 * red + 7152 * green + 722 * blue
                    histogram[s // 10000] += 1
                    part_s += s
                    if s >= HIGHLIGHT_SUM:
                        part_high += 1
                    elif s <= SHADOW_SUM:
                        part_low += 1
                    if red > green:
                        top = red if red > blue else blue
                        bottom = green if green < blue else blue
                    else:
                        top = green if green > blue else blue
                        bottom = red if red < blue else blue
                    spread = top - bottom
                    part_chroma += spread
                    if NEUTRAL_LOW <= s <= NEUTRAL_HIGH and top > 0 and spread * 4 <= top:
                        neutral_count += 1
                        neutral_r += red
                        neutral_g += green
                        neutral_b += blue
                zone_count[zone_row][zone_column] += x1 - x0
                zone_luma[zone_row][zone_column] += part_s
                zone_chroma[zone_row][zone_column] += part_chroma
                zone_high[zone_row][zone_column] += part_high
                zone_low[zone_row][zone_column] += part_low
                sum_s += part_s
                highlights += part_high
                shadows += part_low
    histogram_64 = [round(float(sum(histogram[index * 4:index * 4 + 4])) / total, 6) for index in range(64)]
    luma_means = []
    chroma_means = []
    high_pcts = []
    low_pcts = []
    brightest = None
    darkest = None
    for zone_row in range(3):
        luma_line = []
        chroma_line = []
        high_line = []
        low_line = []
        for zone_column in range(3):
            count = zone_count[zone_row][zone_column]
            if count == 0:
                luma_line.append(None)
                chroma_line.append(None)
                high_line.append(None)
                low_line.append(None)
                continue
            mean = float(zone_luma[zone_row][zone_column]) / count / 10000.0
            luma_line.append(round(mean, 1))
            chroma_line.append(round(float(zone_chroma[zone_row][zone_column]) / count / 255.0 * 100.0, 1))
            high_line.append(round(100.0 * zone_high[zone_row][zone_column] / count, 3))
            low_line.append(round(100.0 * zone_low[zone_row][zone_column] / count, 3))
            if brightest is None or mean > brightest[0]:
                brightest = (mean, zone_row, zone_column)
            if darkest is None or mean < darkest[0]:
                darkest = (mean, zone_row, zone_column)
        luma_means.append(luma_line)
        chroma_means.append(chroma_line)
        high_pcts.append(high_line)
        low_pcts.append(low_line)
    return {
        "source": {"width": width, "height": height, "pixels": total},
        "luma": {
            "mean": round(float(sum_s) / total / 10000.0, 2),
            "p01": _percentile(histogram, total, 1),
            "p50": _percentile(histogram, total, 50),
            "p99": _percentile(histogram, total, 99),
            "bin_width": 4,
            "histogram_64": histogram_64,
        },
        "clipping": {
            "highlights_pct": round(100.0 * highlights / total, 3),
            "shadows_pct": round(100.0 * shadows / total, 3),
            "highlight_threshold": 254,
            "shadow_threshold": 1,
            "channel_clipped_pct": {
                "r": round(100.0 * clip_r / total, 3),
                "g": round(100.0 * clip_g / total, 3),
                "b": round(100.0 * clip_b / total, 3),
            },
        },
        "channels": {
            "mean_r": round(float(sum_r) / total, 2),
            "mean_g": round(float(sum_g) / total, 2),
            "mean_b": round(float(sum_b) / total, 2),
        },
        "white_balance_hint": _white_balance_hint(neutral_count, total, neutral_r, neutral_g, neutral_b),
        "zones": {
            "layout": "3x3, rows top to bottom, columns left to right",
            "luma_mean": luma_means,
            "chroma_mean": chroma_means,
            "highlights_pct": high_pcts,
            "shadows_pct": low_pcts,
            "brightest": _zone_name(brightest[1], brightest[2]) if brightest else None,
            "darkest": _zone_name(darkest[1], darkest[2]) if darkest else None,
        },
        "note": STATS_NOTE,
    }
