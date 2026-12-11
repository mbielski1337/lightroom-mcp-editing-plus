import math
from typing import Any, Dict, List, Tuple

from .errors import ToolError

COLORS = ("Red", "Orange", "Yellow", "Green", "Aqua", "Blue", "Purple", "Magenta")

WB_VALUES_KELVIN = (
    "As Shot", "Auto", "Daylight", "Cloudy", "Shade", "Tungsten", "Fluorescent", "Flash", "Custom",
)
WB_VALUES_RELATIVE = ("As Shot", "Auto", "Custom")
WB_VALUES = WB_VALUES_KELVIN

SPLIT_KEYS = ("ParametricShadowSplit", "ParametricMidtoneSplit", "ParametricHighlightSplit")

EXPECTED_NAMES = {
    "int": "number",
    "number": "number",
    "ctl": "number",
    "enum": "string",
    "bool": "boolean",
    "switch": "boolean",
    "curve": "curve",
}


def _i(key: str, low: int, high: int) -> Tuple[str, str, Any]:
    return (key, "int", "integer %d..%d" % (low, high))


def _n(key: str, text: str) -> Tuple[str, str, Any]:
    return (key, "number", text)


def _e(key: str, values) -> Tuple[str, str, Any]:
    return (key, "enum", tuple(values))


def _curve(key: str) -> Tuple[str, str, Any]:
    return (key, "curve", None)


def _bool(key: str) -> Tuple[str, str, Any]:
    return (key, "bool", None)


def _switch(key: str) -> Tuple[str, str, Any]:
    return (key, "switch", None)


def _ctl(key: str) -> Tuple[str, str, Any]:
    return (key, "ctl", None)


def _build_table() -> List[Tuple[str, str, Any]]:
    table = [
        _e("WhiteBalance", WB_VALUES),
        _n("Temperature", "raw/DNG: 2000..50000 K; JPEG and other rendered files: -100..100. "
                          "Needs WhiteBalance 'Custom'."),
        _n("Tint", "raw/DNG: -150..150; JPEG and others: -100..100. Needs WhiteBalance 'Custom'."),
        _n("Exposure2012", "-5..5 (stops)"),
        _i("Contrast2012", -100, 100),
        _i("Highlights2012", -100, 100),
        _i("Shadows2012", -100, 100),
        _i("Whites2012", -100, 100),
        _i("Blacks2012", -100, 100),
        _i("Texture", -100, 100),
        _i("Clarity2012", -100, 100),
        _i("Dehaze", -100, 100),
        _i("Vibrance", -100, 100),
        _i("Saturation", -100, 100),
        _i("ParametricShadows", -100, 100),
        _i("ParametricDarks", -100, 100),
        _i("ParametricLights", -100, 100),
        _i("ParametricHighlights", -100, 100),
        _i("ParametricShadowSplit", 0, 100),
        _i("ParametricMidtoneSplit", 0, 100),
        _i("ParametricHighlightSplit", 0, 100),
        _e("ToneCurveName2012", ("Linear", "Medium Contrast", "Strong Contrast", "Custom")),
        _curve("ToneCurvePV2012"),
        _curve("ToneCurvePV2012Red"),
        _curve("ToneCurvePV2012Green"),
        _curve("ToneCurvePV2012Blue"),
    ]
    for prefix in ("HueAdjustment", "SaturationAdjustment", "LuminanceAdjustment", "GrayMixer"):
        for color in COLORS:
            table.append(_i(prefix + color, -100, 100))
    table.extend([
        _i("SplitToningShadowHue", 0, 359),
        _i("SplitToningShadowSaturation", 0, 100),
        _i("ColorGradeShadowLum", -100, 100),
        _i("ColorGradeMidtoneHue", 0, 359),
        _i("ColorGradeMidtoneSat", 0, 100),
        _i("ColorGradeMidtoneLum", -100, 100),
        _i("SplitToningHighlightHue", 0, 359),
        _i("SplitToningHighlightSaturation", 0, 100),
        _i("ColorGradeHighlightLum", -100, 100),
        _i("ColorGradeGlobalHue", 0, 359),
        _i("ColorGradeGlobalSat", 0, 100),
        _i("ColorGradeGlobalLum", -100, 100),
        _i("SplitToningBalance", -100, 100),
        _i("ColorGradeBlending", 0, 100),
        _i("Sharpness", 0, 150),
        _n("SharpenRadius", "0.5..3.0"),
        _i("SharpenDetail", 0, 100),
        _i("SharpenEdgeMasking", 0, 100),
        _i("LuminanceSmoothing", 0, 100),
        _i("LuminanceNoiseReductionDetail", 0, 100),
        _i("LuminanceNoiseReductionContrast", 0, 100),
        _i("ColorNoiseReduction", 0, 100),
        _i("ColorNoiseReductionDetail", 0, 100),
        _i("ColorNoiseReductionSmoothness", 0, 100),
        _switch("LensProfileEnable"),
        _i("LensProfileDistortionScale", 0, 200),
        _i("LensProfileVignettingScale", 0, 200),
        _switch("AutoLateralCA"),
        _i("DefringePurpleAmount", 0, 20),
        _i("DefringeGreenAmount", 0, 20),
        _i("LensManualDistortionAmount", -100, 100),
        _i("VignetteAmount", -100, 100),
        _i("VignetteMidpoint", 0, 100),
        _e("PerspectiveUpright", ("Off", "Auto", "Level", "Vertical", "Full")),
        _i("PerspectiveVertical", -100, 100),
        _i("PerspectiveHorizontal", -100, 100),
        _n("PerspectiveRotate", "-10..10"),
        _i("PerspectiveScale", 50, 150),
        _i("PerspectiveAspect", -100, 100),
        _n("PerspectiveX", "-100..100"),
        _n("PerspectiveY", "-100..100"),
        _n("CropAngle", "-45..45 degrees (straighten)"),
        _i("PostCropVignetteAmount", -100, 100),
        _i("PostCropVignetteMidpoint", 0, 100),
        _i("PostCropVignetteFeather", 0, 100),
        _i("PostCropVignetteRoundness", -100, 100),
        _e("PostCropVignetteStyle", ("Highlight Priority", "Color Priority", "Paint Overlay")),
        _i("PostCropVignetteHighlightContrast", 0, 100),
        _i("GrainAmount", 0, 100),
        _i("GrainSize", 0, 100),
        _i("GrainFrequency", 0, 100),
        _ctl("Glow"),
        _ctl("GlowStyle"),
        _ctl("GlowRange"),
        _ctl("GlowSpread"),
        _ctl("GlowWarmth"),
        _ctl("GlowDirection"),
        _ctl("GlowDirectionalSoftness"),
        _bool("ConvertToGrayscale"),
        _ctl("ProfileAmount"),
        _i("ShadowTint", -100, 100),
        _i("RedHue", -100, 100),
        _i("RedSaturation", -100, 100),
        _i("GreenHue", -100, 100),
        _i("GreenSaturation", -100, 100),
        _i("BlueHue", -100, 100),
        _i("BlueSaturation", -100, 100),
        _i("CurveRefineSaturation", 0, 100),
    ])
    return table


KEY_TABLE = tuple(_build_table())
KEYS = tuple(entry[0] for entry in KEY_TABLE)
KEY_KINDS = dict((entry[0], entry[1]) for entry in KEY_TABLE)
KEY_INFO = dict((entry[0], entry[2]) for entry in KEY_TABLE)

LOCAL_TABLE = (
    ("local_Temperature", "-100..100", 0),
    ("local_Tint", "-100..100", 0),
    ("local_Exposure", "-4..4", 0),
    ("local_Contrast", "-100..100", 0),
    ("local_Highlights", "-100..100", 0),
    ("local_Shadows", "-100..100", 0),
    ("local_Whites", "-100..100", 0),
    ("local_Blacks", "-100..100", 0),
    ("local_Texture", "-100..100", 0),
    ("local_Clarity", "-100..100", 0),
    ("local_Dehaze", "-100..100", 0),
    ("local_Hue", "-180..180", 0),
    ("local_Saturation", "-100..100", 0),
    ("local_Sharpness", "-100..100", 0),
    ("local_LuminanceNoise", "-100..100", 0),
    ("local_Moire", "-100..100", 0),
    ("local_Defringe", "-100..100", 0),
    ("local_Grain", "0..100", 0),
    ("local_RefineSaturation", "0..100", None),
    ("local_ToningHue", "0..359", None),
    ("local_ToningSaturation", "0..100", 0),
    ("local_Amount", "0..100 (mask amount)", None),
    ("local_ColorgradeShadowHue", "0..359", None),
    ("local_ColorgradeShadowSat", "0..100", 0),
    ("local_ColorgradeShadowLum", "-100..100", 0),
    ("local_ColorgradeMidtoneHue", "0..359", None),
    ("local_ColorgradeMidtoneSat", "0..100", 0),
    ("local_ColorgradeMidtoneLum", "-100..100", 0),
    ("local_ColorgradeHighlightHue", "0..359", None),
    ("local_ColorgradeHighlightSat", "0..100", 0),
    ("local_ColorgradeHighlightLum", "-100..100", 0),
    ("local_ColorgradeGlobalHue", "0..359", None),
    ("local_ColorgradeGlobalSat", "0..100", 0),
    ("local_ColorgradeGlobalLum", "-100..100", 0),
    ("local_ColorgradeBlending", "0..100", None),
    ("local_ColorgradeBalance", "-100..100", 0),
)
LOCAL_KEYS = tuple(entry[0] for entry in LOCAL_TABLE)
LOCAL_RANGES = dict((entry[0], entry[1]) for entry in LOCAL_TABLE)
LOCAL_NEUTRAL = dict((entry[0], entry[2]) for entry in LOCAL_TABLE)


def _is_number(value: Any) -> bool:
    return isinstance(value, (int, float)) and not isinstance(value, bool)


def _type_error(key: str, kind: str, problem: str) -> ToolError:
    return ToolError("invalid_type", "%s %s." % (key, problem), {"key": key, "expected": EXPECTED_NAMES[kind]})


def _check_curve(key: str, value: Any) -> None:
    shape = "must be a list of 2 to 32 [input, output] pairs of integers 0..255"
    if not isinstance(value, list) or len(value) < 2 or len(value) > 32:
        raise _type_error(key, "curve", shape)
    pairs = []
    for point in value:
        if not isinstance(point, list) or len(point) != 2:
            raise _type_error(key, "curve", shape)
        for number in point:
            if not _is_number(number):
                raise _type_error(key, "curve", shape)
            if isinstance(number, float):
                if not math.isfinite(number):
                    raise ToolError("invalid_value", "%s contains a value that is not finite." % key, {"key": key})
                if not number.is_integer():
                    raise _type_error(key, "curve", shape)
        pairs.append((point[0], point[1]))
    for first, second in pairs:
        if first < 0 or first > 255 or second < 0 or second > 255:
            raise ToolError("invalid_value", "%s: every input and output must be between 0 and 255." % key,
                            {"key": key})
    inputs = [pair[0] for pair in pairs]
    if inputs[0] != 0 or inputs[-1] != 255:
        raise ToolError("invalid_value", "%s: the first input must be 0 and the last input 255." % key,
                        {"key": key})
    for index in range(len(inputs) - 1):
        if inputs[index] >= inputs[index + 1]:
            raise ToolError("invalid_value", "%s: inputs must be strictly increasing." % key, {"key": key})


def _check_setting(key: str, value: Any) -> None:
    kind = KEY_KINDS[key]
    if value is None:
        raise _type_error(key, kind, "must not be null")
    if kind in ("int", "number", "ctl"):
        if not _is_number(value):
            raise _type_error(key, kind, "must be a number")
        if isinstance(value, float) and not math.isfinite(value):
            raise ToolError("invalid_value", "%s must be a finite number." % key, {"key": key})
    elif kind == "enum":
        if not isinstance(value, str):
            raise _type_error(key, kind, "must be a string")
        allowed = list(KEY_INFO[key])
        if value not in allowed:
            raise ToolError("invalid_value", "%s must be one of: %s." % (key, ", ".join(allowed)),
                            {"key": key, "allowed": allowed})
    elif kind in ("bool", "switch"):
        if not isinstance(value, bool):
            raise _type_error(key, kind, "must be true or false")
    elif kind == "curve":
        _check_curve(key, value)


def validate_settings(settings: Any) -> Dict[str, Any]:
    if not isinstance(settings, dict) or len(settings) < 1 or len(settings) > len(KEYS):
        raise ToolError("invalid_params", "settings must be an object with 1 to %d keys." % len(KEYS))
    unknown = sorted(key for key in settings if key not in KEY_KINDS)
    if unknown:
        label = "setting" if len(unknown) == 1 else "settings"
        raise ToolError("unknown_key", "Unknown develop %s: %s" % (label, ", ".join(unknown)), {"keys": unknown})
    for key in KEYS:
        if key in settings:
            _check_setting(key, settings[key])
    if "Temperature" in settings or "Tint" in settings:
        given = [key for key in ("Temperature", "Tint") if key in settings]
        if "WhiteBalance" not in settings:
            raise ToolError("wb_mode_required",
                            "Temperature and Tint need WhiteBalance 'Custom' in the same call.",
                            {"keys": given})
        if settings["WhiteBalance"] != "Custom":
            raise ToolError("wb_conflict",
                            "Temperature and Tint can only be set together with WhiteBalance 'Custom'.",
                            {"keys": given, "white_balance": settings["WhiteBalance"]})
    present = [(key, settings[key]) for key in SPLIT_KEYS if key in settings]
    for index in range(len(present) - 1):
        first_key, first_value = present[index]
        second_key, second_value = present[index + 1]
        if not first_value < second_value:
            raise ToolError("invalid_value", "%s must be smaller than %s." % (first_key, second_key),
                            {"keys": [first_key, second_key]})
    return settings


def validate_adjustments(adjustments: Any) -> Dict[str, Any]:
    if not isinstance(adjustments, dict) or len(adjustments) < 1 or len(adjustments) > len(LOCAL_KEYS):
        raise ToolError("invalid_params", "adjustments must be an object with 1 to %d keys." % len(LOCAL_KEYS))
    unknown = sorted(key for key in adjustments if key not in LOCAL_RANGES)
    if unknown:
        label = "adjustment" if len(unknown) == 1 else "adjustments"
        raise ToolError("unknown_key", "Unknown local %s: %s" % (label, ", ".join(unknown)), {"keys": unknown})
    for key in LOCAL_KEYS:
        if key not in adjustments:
            continue
        value = adjustments[key]
        if value is None or not _is_number(value):
            raise ToolError("invalid_type", "%s must be a number." % key, {"key": key, "expected": "number"})
        if isinstance(value, float) and not math.isfinite(value):
            raise ToolError("invalid_value", "%s must be a finite number." % key, {"key": key})
    return adjustments
