import hashlib
import hmac
import io
import json
import logging
import os
import re
import shutil
import stat
import sys
import tempfile
import unittest

REPO = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SERVER_DIR = os.path.join(REPO, "server")
TESTS_DIR = os.path.join(REPO, "tests")
PLUGIN_DIR = os.path.join(REPO, "plugin", "LightroomMcpEditingPlus.lrplugin")
for _path in (SERVER_DIR, TESTS_DIR):
    if _path not in sys.path:
        sys.path.insert(0, _path)

from lrmep import bridge, errors, files, jsonrpc, texts, tooldefs, validate, whitelist
from lrmep.errors import ToolError
import fake_plugin

COLORS = ["Red", "Orange", "Yellow", "Green", "Aqua", "Blue", "Purple", "Magenta"]

EXPECTED_KEYS = (
    ["WhiteBalance", "Temperature", "Tint", "Exposure2012", "Contrast2012", "Highlights2012", "Shadows2012",
     "Whites2012", "Blacks2012", "Texture", "Clarity2012", "Dehaze", "Vibrance", "Saturation",
     "ParametricShadows", "ParametricDarks", "ParametricLights", "ParametricHighlights",
     "ParametricShadowSplit", "ParametricMidtoneSplit", "ParametricHighlightSplit", "ToneCurveName2012",
     "ToneCurvePV2012", "ToneCurvePV2012Red", "ToneCurvePV2012Green", "ToneCurvePV2012Blue"]
    + ["HueAdjustment" + color for color in COLORS]
    + ["SaturationAdjustment" + color for color in COLORS]
    + ["LuminanceAdjustment" + color for color in COLORS]
    + ["GrayMixer" + color for color in COLORS]
    + ["SplitToningShadowHue", "SplitToningShadowSaturation", "ColorGradeShadowLum", "ColorGradeMidtoneHue",
       "ColorGradeMidtoneSat", "ColorGradeMidtoneLum", "SplitToningHighlightHue",
       "SplitToningHighlightSaturation", "ColorGradeHighlightLum", "ColorGradeGlobalHue", "ColorGradeGlobalSat",
       "ColorGradeGlobalLum", "SplitToningBalance", "ColorGradeBlending", "Sharpness", "SharpenRadius",
       "SharpenDetail", "SharpenEdgeMasking", "LuminanceSmoothing", "LuminanceNoiseReductionDetail",
       "LuminanceNoiseReductionContrast", "ColorNoiseReduction", "ColorNoiseReductionDetail",
       "ColorNoiseReductionSmoothness", "LensProfileEnable", "LensProfileDistortionScale",
       "LensProfileVignettingScale", "AutoLateralCA", "DefringePurpleAmount", "DefringeGreenAmount",
       "LensManualDistortionAmount", "VignetteAmount", "VignetteMidpoint", "PerspectiveUpright",
       "PerspectiveVertical", "PerspectiveHorizontal", "PerspectiveRotate", "PerspectiveScale",
       "PerspectiveAspect", "PerspectiveX", "PerspectiveY", "CropAngle", "PostCropVignetteAmount",
       "PostCropVignetteMidpoint", "PostCropVignetteFeather", "PostCropVignetteRoundness",
       "PostCropVignetteStyle", "PostCropVignetteHighlightContrast", "GrainAmount", "GrainSize",
       "GrainFrequency", "Glow", "GlowStyle", "GlowRange", "GlowSpread", "GlowWarmth", "GlowDirection",
       "GlowDirectionalSoftness", "ConvertToGrayscale", "ProfileAmount", "ShadowTint", "RedHue",
       "RedSaturation", "GreenHue", "GreenSaturation", "BlueHue", "BlueSaturation", "CurveRefineSaturation"]
)

EXPECTED_LOCAL_KEYS = [
    "local_Temperature", "local_Tint", "local_Exposure", "local_Contrast", "local_Highlights", "local_Shadows",
    "local_Whites", "local_Blacks", "local_Texture", "local_Clarity", "local_Dehaze", "local_Hue",
    "local_Saturation", "local_Sharpness", "local_LuminanceNoise", "local_Moire", "local_Defringe",
    "local_Grain", "local_RefineSaturation", "local_ToningHue", "local_ToningSaturation", "local_Amount",
    "local_ColorgradeShadowHue", "local_ColorgradeShadowSat", "local_ColorgradeShadowLum",
    "local_ColorgradeMidtoneHue", "local_ColorgradeMidtoneSat", "local_ColorgradeMidtoneLum",
    "local_ColorgradeHighlightHue", "local_ColorgradeHighlightSat", "local_ColorgradeHighlightLum",
    "local_ColorgradeGlobalHue", "local_ColorgradeGlobalSat", "local_ColorgradeGlobalLum",
    "local_ColorgradeBlending", "local_ColorgradeBalance",
]

EXPECTED_TOOLS = [
    "lr_status", "lr_get_selection", "lr_find_photos", "lr_list_collections", "lr_get_develop_settings",
    "lr_list_presets", "lr_get_preview", "lr_get_photo_stats", "lr_get_ai_status", "lr_list_snapshots",
    "lr_set_develop_settings", "lr_apply_preset", "lr_copy_settings", "lr_auto_tone", "lr_apply_denoise",
    "lr_set_enhance", "lr_set_reflection_removal", "lr_set_lens_blur", "lr_update_process_version",
    "lr_set_crop_aspect", "lr_rotate", "lr_create_snapshot", "lr_restore_snapshot", "lr_build_smart_previews",
    "lr_auto_white_balance", "lr_set_point_color", "lr_create_mask", "lr_add_gradient_mask",
    "lr_show_in_develop",
]

DELETION_TOOLS = ["lr_status", "lr_get_selection", "lr_find_photos", "lr_set_develop_settings",
                  "lr_restore_snapshot"]


def full_settings():
    values = {}
    for key, kind, info in whitelist.KEY_TABLE:
        if kind in ("int", "number", "ctl"):
            values[key] = 0
        elif kind == "enum":
            values[key] = info[0]
        elif kind in ("bool", "switch"):
            values[key] = True
        elif kind == "curve":
            values[key] = [[0, 0], [128, 140], [255, 255]]
    values["WhiteBalance"] = "Custom"
    values["Temperature"] = 5000
    values["Tint"] = 10
    values["ParametricShadowSplit"] = 25
    values["ParametricMidtoneSplit"] = 50
    values["ParametricHighlightSplit"] = 75
    values["SharpenRadius"] = 1.0
    values["PerspectiveScale"] = 100
    return values


class SettingsTests(unittest.TestCase):
    def code(self, settings):
        with self.assertRaises(ToolError) as caught:
            whitelist.validate_settings(settings)
        return caught.exception

    def test_full_set_passes_unchanged(self):
        settings = full_settings()
        reference = dict(settings)
        self.assertEqual(len(settings), 126)
        self.assertEqual(whitelist.validate_settings(settings), reference)

    def test_unknown_keys_sorted(self):
        error = self.code({"Foo": 1, "Bar": 2})
        self.assertEqual(error.code, "unknown_key")
        self.assertEqual(error.details["keys"], ["Bar", "Foo"])

    def test_types(self):
        self.assertEqual(self.code({"Exposure2012": "1"}).code, "invalid_type")
        self.assertEqual(self.code({"Exposure2012": True}).code, "invalid_type")
        self.assertEqual(self.code({"Exposure2012": None}).code, "invalid_type")
        self.assertEqual(self.code({"LensProfileEnable": 1}).code, "invalid_type")

    def test_nan(self):
        self.assertEqual(self.code({"Exposure2012": float("nan")}).code, "invalid_value")

    def test_white_balance_rules(self):
        self.assertEqual(self.code({"Temperature": 5000}).code, "wb_mode_required")
        self.assertEqual(self.code({"Temperature": 5000, "WhiteBalance": "Auto"}).code, "wb_conflict")
        whitelist.validate_settings({"Temperature": 5000, "WhiteBalance": "Custom"})

    def test_split_order(self):
        error = self.code({"ParametricShadowSplit": 60, "ParametricMidtoneSplit": 50})
        self.assertEqual(error.code, "invalid_value")

    def test_enum_value(self):
        self.assertEqual(self.code({"PerspectiveUpright": "Guided"}).code, "invalid_value")

    def test_curves(self):
        whitelist.validate_settings({"ToneCurvePV2012": [[0, 0], [128, 140], [255, 255]]})
        self.assertEqual(self.code({"ToneCurvePV2012": [[0, 0], [255, 255], [128, 140]]}).code, "invalid_value")
        self.assertEqual(self.code({"ToneCurvePV2012": [[10, 0], [255, 255]]}).code, "invalid_value")
        self.assertEqual(self.code({"ToneCurvePV2012": [[0, 0]]}).code, "invalid_type")
        self.assertEqual(self.code({"ToneCurvePV2012": [0, 0, 255, 255]}).code, "invalid_type")

    def test_controller_keys_pass(self):
        whitelist.validate_settings({"Glow": 30})
        whitelist.validate_settings({"CurveRefineSaturation": 50})

    def test_empty_is_invalid_params(self):
        self.assertEqual(self.code({}).code, "invalid_params")

    def test_whitelist_order(self):
        self.assertEqual(len(whitelist.KEYS), 126)
        self.assertEqual(list(whitelist.KEYS), EXPECTED_KEYS)


class LocalAdjustmentTests(unittest.TestCase):
    def code(self, adjustments):
        with self.assertRaises(ToolError) as caught:
            whitelist.validate_adjustments(adjustments)
        return caught.exception

    def test_local_keys(self):
        self.assertEqual(list(whitelist.LOCAL_KEYS), EXPECTED_LOCAL_KEYS)

    def test_valid(self):
        whitelist.validate_adjustments({"local_Exposure": -0.5, "local_Saturation": -20})

    def test_errors(self):
        self.assertEqual(self.code({}).code, "invalid_params")
        error = self.code({"local_Foo": 1, "local_Bar": 2})
        self.assertEqual(error.code, "unknown_key")
        self.assertEqual(error.details["keys"], ["local_Bar", "local_Foo"])
        self.assertEqual(self.code({"local_Exposure": True}).code, "invalid_type")
        self.assertEqual(self.code({"local_Exposure": "1"}).code, "invalid_type")
        self.assertEqual(self.code({"local_Exposure": None}).code, "invalid_type")
        self.assertEqual(self.code({"local_Exposure": float("inf")}).code, "invalid_value")
        self.assertEqual(self.code({"Exposure2012": 1}).code, "unknown_key")


class ArgumentTests(unittest.TestCase):
    def check(self, tool, args):
        return validate.validate_tool_args(tool, args)

    def invalid(self, tool, args):
        with self.assertRaises(ToolError) as caught:
            validate.validate_tool_args(tool, args)
        self.assertEqual(caught.exception.code, "invalid_params", caught.exception.message)
        return caught.exception

    def test_create_mask(self):
        good = {"subtype": "sky", "adjustments": {"local_Exposure": -0.5}}
        cleaned = self.check("lr_create_mask", good)
        self.assertEqual(cleaned["combine"], [])
        self.assertTrue(cleaned["neutralize_others"])
        self.invalid("lr_create_mask", {"subtype": "objects", "adjustments": {"local_Exposure": -0.5}})
        self.invalid("lr_create_mask", {"subtype": "sky", "adjustments": {"local_Exposure": -0.5},
                                        "combine": [{"mode": "add", "subtype": "people"}]})
        steps = [{"mode": "add", "subtype": "subject"}] * 4
        self.invalid("lr_create_mask", {"subtype": "sky", "adjustments": {"local_Exposure": -0.5}, "combine": steps})
        self.invalid("lr_create_mask", {"subtype": "sky"})

    def test_create_mask_adjustment_errors(self):
        with self.assertRaises(ToolError) as caught:
            self.check("lr_create_mask", {"subtype": "sky", "adjustments": {"local_Foo": 1}})
        self.assertEqual(caught.exception.code, "unknown_key")

    def test_gradient(self):
        adjust = {"local_Exposure": -1}
        self.check("lr_add_gradient_mask", {"kind": "linear", "adjustments": adjust,
                                            "geometry": {"start": {"x": 0.5, "y": 0}, "end": {"x": 0.5, "y": 0.4}}})
        self.invalid("lr_add_gradient_mask", {"kind": "linear", "adjustments": adjust,
                                              "geometry": {"start": {"x": 0.5, "y": 0}, "end": {"x": 0.5, "y": 0.4},
                                                           "center": {"x": 0.5, "y": 0.5}}})
        self.invalid("lr_add_gradient_mask", {"kind": "linear", "adjustments": adjust,
                                              "geometry": {"start": {"x": 0.5, "y": 0.5}, "end": {"x": 0.5, "y": 0.5}}})
        self.invalid("lr_add_gradient_mask", {"kind": "radial", "adjustments": adjust,
                                              "geometry": {"center": {"x": 0.5, "y": 0.5}, "width": 0.4}})
        self.invalid("lr_add_gradient_mask", {"kind": "linear", "adjustments": adjust,
                                              "geometry": {"start": {"x": 2, "y": 0}, "end": {"x": 0.5, "y": 0.4}}})
        self.invalid("lr_add_gradient_mask", {"kind": "radial", "adjustments": adjust,
                                              "geometry": {"center": {"x": 0.5, "y": 0.5}, "width": 0.4,
                                                           "height": 0.3, "area": "both"}})

    def test_point_color(self):
        swatch = {"src_hue": 1, "src_sat": 0.5, "src_lum": 0.5}
        self.check("lr_set_point_color", {"action": "add", "swatch": swatch})
        self.invalid("lr_set_point_color", {"action": "update", "swatch": {"hue_shift": 0.1}})
        self.invalid("lr_set_point_color", {"action": "add", "index": 1, "swatch": swatch})
        self.invalid("lr_set_point_color", {"action": "add", "swatch": {"src_hue": 7, "src_sat": 0.5, "src_lum": 0.5}})
        bad_range = dict(swatch)
        bad_range["hue_range"] = {"lower_none": 0.1, "lower_full": 0.6, "upper_full": 0.5, "upper_none": 0.9}
        self.invalid("lr_set_point_color", {"action": "add", "swatch": bad_range})

    def test_find_photos(self):
        self.check("lr_find_photos", {"filename": "IMG"})
        self.invalid("lr_find_photos", {})
        self.invalid("lr_find_photos", {"captured_from": "2026/01/01"})
        self.invalid("lr_find_photos", {"captured_from": "2026-02-30"})
        self.invalid("lr_find_photos", {"iso_min": 3200, "iso_max": 100})
        self.invalid("lr_find_photos", {"captured_from": "2026-03-02", "captured_to": "2026-03-01"})

    def test_find_photos_messages_list_filters(self):
        for args in ({}, {"filename": "IMG", "rating_min": 3}):
            error = self.invalid("lr_find_photos", args)
            for key in validate.FIND_CRITERIA + validate.FIND_FILTERS + ("limit", "offset"):
                self.assertIn(key, error.message)
        self.assertIn("rating_min", self.invalid("lr_find_photos", {"filename": "IMG", "rating_min": 3}).message)

    def test_restore_snapshot_ids(self):
        self.check("lr_restore_snapshot", {"snapshot_id": "716771CD-C9E8-4656-95D1-9F9516F1C180"})
        self.check("lr_restore_snapshot", {"snapshot_id": "12345"})
        self.invalid("lr_restore_snapshot", {"snapshot_id": "716771CD C9E8 4656"})
        self.invalid("lr_restore_snapshot", {"snapshot_id": "716771CD-C9E8-4656-95D1-9F9516F1C18G"})

    def test_get_preview(self):
        self.invalid("lr_get_preview", {"photo_ids": [101]})
        self.invalid("lr_get_preview", {"photo_ids": [101, 102], "region": {"x": 0, "y": 0, "width": 0.5, "height": 0.5}})
        self.invalid("lr_get_preview", {"region": {"x": 0.6, "y": 0, "width": 0.5, "height": 0.5}})
        self.invalid("lr_get_preview", {"size": 100})
        self.invalid("lr_get_preview", {"extra": 1})
        self.invalid("lr_get_preview", {"photo_id": True})
        self.assertEqual(self.check("lr_get_preview", {})["size"], 1024)
        self.assertEqual(self.check("lr_get_preview", {"photo_ids": [101, 102]})["size"], 384)

    def test_create_snapshot(self):
        self.check("lr_create_snapshot", {"name": "before sky"})
        self.invalid("lr_create_snapshot", {"name": "editing-plus before 2026-12-10"})
        self.invalid("lr_create_snapshot", {"name": "Editing-Plus mine"})

    def test_apply_preset(self):
        self.invalid("lr_apply_preset", {"preset_name": "Vivid", "update_ai_settings": True,
                                         "photo_ids": list(range(1, 12))})
        self.invalid("lr_apply_preset", {})
        self.invalid("lr_apply_preset", {"preset_name": "Vivid", "update_ai_settings": True, "dry_run": True})

    def test_null_rejected(self):
        self.invalid("lr_get_preview", {"photo_id": None})

    def test_copy_settings(self):
        self.check("lr_copy_settings", {"source_photo_id": 1, "groups": ["basic"]})
        error = self.invalid("lr_copy_settings", {"source_photo_id": 1, "groups": ["masking"]})
        self.assertIn("masking", error.message)
        self.invalid("lr_copy_settings", {"source_photo_id": 1, "groups": ["basic", "basic"]})
        self.invalid("lr_copy_settings", {"source_photo_id": 1, "photo_ids": [1, 2], "groups": ["basic"]})

    def test_crop_aspect(self):
        self.check("lr_set_crop_aspect", {"aspect": "custom", "width": 3, "height": 2})
        self.invalid("lr_set_crop_aspect", {"aspect": "custom", "height": 2})
        self.invalid("lr_set_crop_aspect", {"aspect": "4:5", "width": 4})

    def test_other_cross_field_rules(self):
        self.invalid("lr_restore_snapshot", {})
        self.invalid("lr_restore_snapshot", {"snapshot_id": "1", "snapshot_name": "x"})
        self.invalid("lr_set_enhance", {})
        self.invalid("lr_set_lens_blur", {})
        self.invalid("lr_set_lens_blur", {"focal_range": {"near": 60, "far": 20}})

    def test_set_develop_settings_routing(self):
        with self.assertRaises(ToolError) as caught:
            self.check("lr_set_develop_settings", {"settings": {"Foo": 1}})
        self.assertEqual(caught.exception.code, "unknown_key")
        self.invalid("lr_set_develop_settings", {})


class DefinitionTests(unittest.TestCase):
    def test_tool_names(self):
        self.assertEqual([tool["name"] for tool in tooldefs.TOOLS], EXPECTED_TOOLS)

    def closed(self, schema):
        if isinstance(schema, dict):
            if schema.get("type") == "object" and schema.get("additionalProperties") is not False:
                return False
            return all(self.closed(value) for value in schema.values())
        if isinstance(schema, list):
            return all(self.closed(value) for value in schema)
        return True

    def test_schemas_closed(self):
        for tool in tooldefs.TOOLS:
            self.assertEqual(tool["inputSchema"]["type"], "object")
            self.assertTrue(self.closed(tool["inputSchema"]), tool["name"])

    def test_descriptions(self):
        by_name = dict((tool["name"], tool) for tool in tooldefs.TOOLS)
        for tool in tooldefs.TOOLS:
            self.assertLess(len(tool["description"]), 4096, tool["name"])
        for name in ("lr_create_mask", "lr_add_gradient_mask"):
            self.assertIn("Masks are never deleted", by_name[name]["description"])
        for name in DELETION_TOOLS:
            self.assertIn("cannot delete or remove photos", by_name[name]["description"])

    def test_instructions_contain_policy(self):
        for line in texts.DELETION_POLICY.splitlines():
            self.assertIn(line, texts.INSTRUCTIONS)
        self.assertIn("cannot delete photos", texts.INSTRUCTIONS)

    def test_new_behaviour_described(self):
        by_name = dict((tool["name"], tool) for tool in tooldefs.TOOLS)
        self.assertIn("masks_changed", by_name["lr_apply_preset"]["description"])
        self.assertIn("mask_geometry_refused", by_name["lr_add_gradient_mask"]["description"])
        self.assertIn("lr_auto_white_balance", by_name["lr_copy_settings"]["description"])
        self.assertIn("update_ai_settings", by_name["lr_apply_denoise"]["description"])
        self.assertIn("update_ai_settings", by_name["lr_apply_denoise"]["inputSchema"]["properties"])


TOKEN = "ab" * 32
NONCE = "0123456789abcdef" * 2


class HelloProofTests(unittest.TestCase):
    def reference(self, token, nonce):
        return hmac.new(token.encode("ascii"), ("lrmep-hello|" + nonce).encode("ascii"), hashlib.sha256).hexdigest()

    def test_prefix_same_on_all_sides(self):
        with open(os.path.join(PLUGIN_DIR, "Constants.lua"), "r", encoding="utf-8") as handle:
            lua = handle.read()
        found = re.search(r'C\.HELLO_PREFIX\s*=\s*"([^"]*)"', lua)
        self.assertIsNotNone(found)
        self.assertEqual(found.group(1), bridge.HELLO_PREFIX)
        self.assertEqual(fake_plugin.HELLO_PREFIX, bridge.HELLO_PREFIX)

    def test_expected_proof(self):
        self.assertEqual(bridge.expected_proof(TOKEN, NONCE), self.reference(TOKEN, NONCE))

    def test_proof_matches(self):
        good = self.reference(TOKEN, NONCE)
        self.assertTrue(bridge.proof_matches(good, TOKEN, NONCE))
        self.assertTrue(bridge.proof_matches(good.upper(), TOKEN, NONCE))
        self.assertFalse(bridge.proof_matches(good, "cd" * 32, NONCE))
        self.assertFalse(bridge.proof_matches(good, TOKEN, "f" * 32))
        self.assertFalse(bridge.proof_matches(good[:-1], TOKEN, NONCE))
        self.assertFalse(bridge.proof_matches(good + "0", TOKEN, NONCE))
        self.assertFalse(bridge.proof_matches(None, TOKEN, NONCE))
        self.assertFalse(bridge.proof_matches(123, TOKEN, NONCE))
        self.assertFalse(bridge.proof_matches("g" * 64, TOKEN, NONCE))

    def test_peer_hint(self):
        self.assertEqual(errors.hint_for("not_connected", {"reason": "peer_not_verified"}), errors.PEER_HINT)
        self.assertNotEqual(errors.hint_for("not_connected", None), errors.PEER_HINT)

    def test_hmac_missing_hint(self):
        self.assertEqual(errors.hint_for("not_connected", {"reason": "capability_missing"}), errors.HMAC_HINT)
        self.assertNotEqual(errors.hint_for("not_connected", {"reason": "peer_not_verified"}), errors.HMAC_HINT)


class _Runner(object):
    def close(self):
        pass


class JsonLimitTests(unittest.TestCase):
    def server(self, data=b""):
        logger = logging.getLogger("lrmep-test")
        logger.addHandler(logging.NullHandler())
        logger.propagate = False
        out = io.BytesIO()
        return jsonrpc.StdioServer(_Runner(), logger, stdin=io.BytesIO(data), stdout=out), out

    def replies(self, out):
        return [json.loads(line) for line in out.getvalue().decode("utf-8").splitlines() if line.strip()]

    def test_reject_constant(self):
        for raw in ("NaN", "Infinity", "-Infinity", '{"a": NaN}'):
            with self.assertRaises(ValueError):
                json.loads(raw, parse_constant=jsonrpc._reject_constant)
            with self.assertRaises(ValueError):
                json.loads(raw, parse_constant=bridge._reject_constant)

    def test_nan_is_parse_error(self):
        server, out = self.server()
        server._handle_line(b'{"jsonrpc":"2.0","id":1,"method":"ping","params":{"x":NaN}}\n')
        replies = self.replies(out)
        self.assertEqual(len(replies), 1)
        self.assertEqual(replies[0]["error"]["code"], -32700)

    def test_deep_nesting_is_parse_error(self):
        server, out = self.server()
        server._handle_line(b"[" * 200000 + b"\n")
        replies = self.replies(out)
        self.assertEqual(len(replies), 1)
        self.assertEqual(replies[0]["error"]["code"], -32700)

    def test_line_cap(self):
        self.assertEqual(jsonrpc.MAX_STDIN_LINE, 16777216)


class PrivateDirTests(unittest.TestCase):
    def setUp(self):
        self.base = tempfile.mkdtemp(prefix="lrmep-test-")

    def tearDown(self):
        real = os.path.realpath(self.base)
        base = os.path.realpath(tempfile.gettempdir())
        if real.startswith(base + os.sep) and os.path.basename(real).startswith("lrmep-"):
            shutil.rmtree(real)

    def test_creates_private_dir(self):
        path = os.path.join(self.base, "data")
        files._ensure_private_dir(path)
        self.assertEqual(stat.S_IMODE(os.lstat(path).st_mode), 0o700)

    def test_refuses_symlink(self):
        target = os.path.join(self.base, "target")
        os.mkdir(target, 0o700)
        link = os.path.join(self.base, "link")
        os.symlink(target, link)
        with self.assertRaises(files.DataDirError):
            files._ensure_private_dir(link)

    def test_does_not_chmod_existing_dir(self):
        path = os.path.join(self.base, "shared")
        os.mkdir(path)
        os.chmod(path, 0o755)
        with self.assertRaises(files.DataDirError):
            files._ensure_private_dir(path)
        self.assertEqual(stat.S_IMODE(os.lstat(path).st_mode), 0o755)

    def test_accepts_existing_private_dir(self):
        path = os.path.join(self.base, "mine")
        os.mkdir(path)
        os.chmod(path, 0o700)
        files._ensure_private_dir(path)


class FakeDataDirTests(unittest.TestCase):
    def test_refuses_real_data_dir(self):
        with self.assertRaises(ValueError):
            fake_plugin._checked_data_dir(os.path.expanduser(fake_plugin.DEFAULT_DATA_DIR))

    def test_refuses_dir_outside_temp(self):
        with self.assertRaises(ValueError):
            fake_plugin._checked_data_dir(REPO)

    def test_accepts_temp_dir(self):
        path = os.path.join(tempfile.gettempdir(), "lrmep-fake-check")
        self.assertEqual(fake_plugin._checked_data_dir(path), os.path.abspath(path))


if __name__ == "__main__":
    unittest.main()
