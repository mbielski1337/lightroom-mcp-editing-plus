import os
import shutil
import struct
import sys
import tempfile
import unittest

REPO = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SERVER_DIR = os.path.join(REPO, "server")
if SERVER_DIR not in sys.path:
    sys.path.insert(0, SERVER_DIR)

from lrmep import imaging
from lrmep.errors import ToolError


def make_bmp(pixels, bpp=24, top_down=False, bitfields=False, compression=None):
    height = len(pixels)
    width = len(pixels[0])
    bpc = bpp // 8
    stride = ((bpp * width + 31) // 32) * 4
    rows = []
    for y in range(height):
        line = bytearray()
        for red, green, blue in pixels[y]:
            if bpp == 24:
                line += bytes((blue, green, red))
            elif bitfields:
                line += struct.pack("<I", (red << 16) | (green << 8) | blue)
            else:
                line += bytes((blue, green, red, 0))
        line += bytes(stride - width * bpc)
        rows.append(bytes(line))
    if not top_down:
        rows.reverse()
    body = b"".join(rows)
    masks = struct.pack("<III", 0x00FF0000, 0x0000FF00, 0x000000FF) if bitfields else b""
    offset = 54 + len(masks)
    if compression is None:
        compression = 3 if bitfields else 0
    raw_height = -height if top_down else height
    header = b"BM" + struct.pack("<IHHI", offset + len(body), 0, 0, offset)
    header += struct.pack("<IiiHHIIiiII", 40, width, raw_height, 1, bpp, compression, len(body), 2835, 2835, 0, 0)
    return header + masks + body


def uniform(width, height, color):
    return [[color] * width for _ in range(height)]


class JpegSizeTests(unittest.TestCase):
    def jpeg_header(self):
        app0 = b"\xff\xe0" + struct.pack(">H", 16) + b"JFIF\x00\x01\x01\x00\x00\x01\x00\x01\x00\x00"
        sof = b"\xff\xc0" + struct.pack(">HBHHB", 17, 8, 48, 96, 3) + bytes(9)
        return b"\xff\xd8" + app0 + sof + b"\xff\xda\x00\x08"

    def test_size_from_sof(self):
        self.assertEqual(imaging.jpeg_size(self.jpeg_header()), (96, 48))

    def test_truncated_raises(self):
        data = self.jpeg_header()[:10]
        with self.assertRaises(ToolError) as caught:
            imaging.jpeg_size(data)
        self.assertEqual(caught.exception.code, "preview_invalid")

    def test_not_jpeg_raises(self):
        with self.assertRaises(ToolError) as caught:
            imaging.jpeg_size(b"BM" + bytes(100))
        self.assertEqual(caught.exception.code, "preview_invalid")


class BmpParseTests(unittest.TestCase):
    def sample(self, width, height):
        return [[((x * 40) % 256, (y * 70) % 256, (x * 13 + y * 29) % 256) for x in range(width)]
                for y in range(height)]

    def assert_pixels(self, image, pixels):
        for y, row in enumerate(pixels):
            for x, color in enumerate(row):
                self.assertEqual(image.pixel(x, y), color, "pixel %d,%d" % (x, y))

    def test_24_bit_bottom_up_with_padding(self):
        pixels = self.sample(3, 2)
        image = imaging.parse_bmp(make_bmp(pixels))
        self.assertEqual((image.width, image.height, image.bpp, image.top_down), (3, 2, 24, False))
        self.assertEqual(image.stride, 12)
        self.assert_pixels(image, pixels)

    def test_24_bit_top_down(self):
        pixels = self.sample(4, 3)
        image = imaging.parse_bmp(make_bmp(pixels, top_down=True))
        self.assertTrue(image.top_down)
        self.assert_pixels(image, pixels)

    def test_32_bit_rgb(self):
        pixels = self.sample(5, 2)
        image = imaging.parse_bmp(make_bmp(pixels, bpp=32))
        self.assert_pixels(image, pixels)

    def test_32_bit_bitfields(self):
        pixels = self.sample(3, 3)
        image = imaging.parse_bmp(make_bmp(pixels, bpp=32, bitfields=True))
        self.assertEqual((image.r_off, image.g_off, image.b_off), (2, 1, 0))
        self.assert_pixels(image, pixels)

    def assert_invalid(self, data):
        with self.assertRaises(ToolError) as caught:
            imaging.parse_bmp(data)
        self.assertEqual(caught.exception.code, "bmp_invalid")

    def test_wrong_magic(self):
        data = bytearray(make_bmp(self.sample(2, 2)))
        data[0:2] = b"XX"
        self.assert_invalid(bytes(data))

    def test_16_bit(self):
        data = bytearray(make_bmp(self.sample(2, 2)))
        struct.pack_into("<H", data, 28, 16)
        self.assert_invalid(bytes(data))

    def test_compression_1(self):
        self.assert_invalid(make_bmp(self.sample(2, 2), compression=1))

    def test_truncated_pixels(self):
        data = make_bmp(self.sample(4, 4))
        self.assert_invalid(data[:-5])


class WriteAndCropTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.mkdtemp(prefix="lrmep-")
        self.work = os.path.join(self.temp, "work")
        os.mkdir(self.work)

    def tearDown(self):
        real = os.path.realpath(self.temp)
        base = os.path.realpath(tempfile.gettempdir())
        if real.startswith(base + os.sep) and os.path.basename(real).startswith("lrmep-"):
            shutil.rmtree(real)

    def test_write_round_trip(self):
        pixels = [[(10 * x, 20 * y, 30 + x + y) for x in range(5)] for y in range(3)]
        image = imaging.parse_bmp(make_bmp(pixels))
        path = os.path.join(self.work, "py_1_1.bmp")
        imaging.write_bmp(image, path, self.work)
        with open(path, "rb") as handle:
            again = imaging.parse_bmp(handle.read())
        self.assertEqual((again.width, again.height, again.bpp), (5, 3, 24))
        for y in range(3):
            for x in range(5):
                self.assertEqual(again.pixel(x, y), pixels[y][x])

    def test_write_outside_work_raises(self):
        image = imaging.parse_bmp(make_bmp(uniform(2, 2, (1, 2, 3))))
        with self.assertRaises(ToolError):
            imaging.write_bmp(image, os.path.join(self.temp, "py_1_2.bmp"), self.work)
        with self.assertRaises(ToolError):
            imaging.write_bmp(image, os.path.join(self.work, "other.bmp"), self.work)

    def test_crop(self):
        pixels = [[(x * 40, y * 40, 7) for x in range(6)] for y in range(6)]
        image = imaging.parse_bmp(make_bmp(pixels))
        piece = imaging.crop_bmp(image, 2, 1, 3, 2)
        self.assertEqual((piece.width, piece.height), (3, 2))
        self.assertEqual(piece.pixel(0, 0), pixels[1][2])
        self.assertEqual(piece.pixel(2, 1), pixels[2][4])

    def test_crop_outside_raises(self):
        image = imaging.parse_bmp(make_bmp(uniform(4, 4, (0, 0, 0))))
        with self.assertRaises(ToolError):
            imaging.crop_bmp(image, 2, 2, 3, 3)


class StatsTests(unittest.TestCase):
    def stats_for(self, pixels):
        return imaging.compute_stats(imaging.parse_bmp(make_bmp(pixels)))

    def test_half_black_half_white(self):
        pixels = [[(0, 0, 0)] * 50 + [(255, 255, 255)] * 50 for _ in range(100)]
        stats = self.stats_for(pixels)
        self.assertEqual(stats["clipping"]["shadows_pct"], 50.0)
        self.assertEqual(stats["clipping"]["highlights_pct"], 50.0)
        self.assertEqual(stats["luma"]["mean"], 127.5)
        self.assertEqual(stats["luma"]["histogram_64"][0], 0.5)
        self.assertEqual(stats["luma"]["histogram_64"][63], 0.5)
        self.assertEqual(stats["luma"]["p01"], 0)
        self.assertEqual(stats["luma"]["p99"], 255)
        self.assertEqual(len(stats["luma"]["histogram_64"]), 64)
        self.assertEqual(stats["source"], {"width": 100, "height": 100, "pixels": 10000})

    def test_wb_cool(self):
        hint = self.stats_for(uniform(20, 20, (140, 140, 170)))["white_balance_hint"]
        self.assertEqual(hint["temperature"], "cool")

    def test_wb_warm(self):
        hint = self.stats_for(uniform(20, 20, (170, 150, 130)))["white_balance_hint"]
        self.assertEqual(hint["temperature"], "warm")

    def test_wb_green(self):
        hint = self.stats_for(uniform(20, 20, (120, 140, 120)))["white_balance_hint"]
        self.assertEqual(hint["tint"], "green")

    def test_wb_unknown_on_black(self):
        hint = self.stats_for(uniform(20, 20, (0, 0, 0)))["white_balance_hint"]
        self.assertEqual(hint["temperature"], "unknown")
        self.assertEqual(hint["tint"], "unknown")
        self.assertIsNone(hint["neutral_mean"])

    def test_zones_top_third_white(self):
        pixels = [[(255, 255, 255)] * 90 for _ in range(30)] + [[(0, 0, 0)] * 90 for _ in range(60)]
        zones = self.stats_for(pixels)["zones"]
        self.assertEqual(zones["luma_mean"][0], [255.0, 255.0, 255.0])
        self.assertEqual(zones["luma_mean"][1], [0.0, 0.0, 0.0])
        self.assertEqual(zones["luma_mean"][2], [0.0, 0.0, 0.0])
        self.assertEqual(zones["brightest"], "top left")
        self.assertEqual(zones["darkest"], "middle left")

    def test_zone_counts_cover_odd_sizes(self):
        columns = imaging.zone_edges(7)
        rows = imaging.zone_edges(5)
        total = 0
        for row in range(3):
            for column in range(3):
                total += (columns[column + 1] - columns[column]) * (rows[row + 1] - rows[row])
        self.assertEqual(total, 35)
        stats = self.stats_for(uniform(7, 5, (90, 90, 90)))
        self.assertEqual(len(stats["zones"]["luma_mean"]), 3)
        self.assertEqual(stats["source"]["pixels"], 35)


if __name__ == "__main__":
    unittest.main()
