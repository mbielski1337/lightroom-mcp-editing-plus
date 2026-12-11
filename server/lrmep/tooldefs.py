from typing import Any, Dict, List, Optional

from . import whitelist

DATE_PATTERN = "^[0-9]{4}-[0-9]{2}-[0-9]{2}$"

DELETION_LINE = "This server cannot delete or remove photos."

SAFETY = (
    "The first edit of a photo on a given day saves a snapshot named 'editing-plus before <date>' "
    "(later edits that day reuse it, so restoring it undoes all of that day's edits), and the response "
    "lists before -> after for every changed key, plus changes you did not request. Safe copy mode "
    "is off by default: edits go to the photo itself, and the daily snapshot is the only undo point. When "
    "the user turns it on in the Plug-in Manager, edits go to a virtual copy named 'editing-plus' of each "
    "master, created on first use and reused afterwards. The response says which photo was edited."
)

MASK_NOTE = (
    "Masks are never deleted. If a step fails, the photo is put back by restoring a snapshot taken just "
    "before the mask change, and the response names it. Lightroom computes AI masks in the background: "
    "wait about 3 seconds or call lr_get_ai_status before a preview."
)

AI_WAIT = (
    "Lightroom computes this in the background; call lr_get_ai_status with wait_seconds before judging "
    "the result with a preview."
)

COPY_GROUPS = (
    "whiteBalance", "exposure", "contrast", "highlights", "shadows", "whites", "blacks", "texture",
    "clarity", "dehaze", "vibrance", "saturation", "basic", "autoTone", "parametricCurve", "pointCurve",
    "curve", "colorAdjustments", "pointColor", "colorMixer", "grayMixer", "autoGrayMixer", "color",
    "colorGrading", "sharpness", "luminanceNR", "chrominanceNR", "lensProfile", "chromaticAberration",
    "lensDistort", "lensVignette", "lensCorrections", "manualTransform", "upright", "uprightTransform",
    "transform", "grain", "postCropVignette", "effects", "calibration", "look", "crop", "cropAngle",
    "cropAspectRatio", "cropTool", "hdrEdit", "sdrPreview", "hdr",
)

_LOCAL_EDITS = (
    "local edits tied to the source image; masks are made per photo with lr_create_mask or "
    "lr_add_gradient_mask"
)
_OLD_PV = "only for process versions below 6.7"

REFUSED_GROUPS = {
    "masking": _LOCAL_EDITS,
    "removeTool": _LOCAL_EDITS,
    "manualRemove": _LOCAL_EDITS,
    "distractionRemovalReflections": _LOCAL_EDITS,
    "distractionRemovalPeople": _LOCAL_EDITS,
    "distractionRemovalBlemish": _LOCAL_EDITS,
    "distractionRemovalSensorDust": _LOCAL_EDITS,
    "enhance": "includes Enhance results; use sharpness, luminanceNR, chrominanceNR and the Enhance tools",
    "detail": "includes Enhance results; use sharpness, luminanceNR, chrominanceNR and the Enhance tools",
    "lensBlur": "copies the source's depth map",
    "lensBlurSubjectFocus": "copies the source's depth map",
    "processVersion": "the process version is copied implicitly and is never requested; the targets keep theirs",
    "splitToning": _OLD_PV,
    "recovery": _OLD_PV,
    "fillLight": _OLD_PV,
    "brightness": _OLD_PV,
    "anamorphicDesqueeze": "not available on every Lightroom build",
    "all": "copy presets are never used; name the groups",
    "modified": "copy presets are never used; name the groups",
    "default": "copy presets are never used; name the groups",
}

CROP_ASPECTS = (
    "original", "as_shot", "1:1", "4:5", "5:4", "2:3", "3:2", "3:4", "4:3", "5:7", "7:5", "9:16", "16:9",
    "16:10", "10:16", "custom",
)

COMMAND_TIMEOUTS = {
    "ping": 5,
    "status": 15,
    "get_selection": 20,
    "find_photos": 60,
    "list_collections": 30,
    "get_develop_settings": 30,
    "list_presets": 30,
    "list_snapshots": 15,
    "render_preview": 105,
    "show_in_develop": 45,
    "set_develop_settings": 150,
    "apply_preset": 150,
    "copy_settings": 150,
    "auto_tone": 240,
    "auto_white_balance": 240,
    "set_point_color": 240,
    "create_mask": 480,
    "add_gradient_mask": 300,
    "apply_denoise": 330,
    "set_enhance": 330,
    "set_reflection_removal": 330,
    "set_lens_blur": 330,
    "update_process_version": 300,
    "set_crop_aspect": 150,
    "rotate": 150,
    "create_snapshot": 90,
    "restore_snapshot": 75,
    "build_smart_previews": 660,
}


def photo_ids(maximum: int) -> Dict[str, Any]:
    return {
        "type": "array",
        "items": {"type": "integer", "minimum": 1},
        "minItems": 1,
        "maxItems": maximum,
        "description": "Lightroom photo ids (from lr_get_selection or lr_find_photos). Omit to use the current selection.",
    }


def photo_id() -> Dict[str, Any]:
    return {"type": "integer", "minimum": 1, "description": "Lightroom photo id. Omit to use the active photo."}


def use_editing_copy() -> Dict[str, Any]:
    return {
        "type": "boolean",
        "default": True,
        "description": "In safe copy mode, read through the photo's editing-plus copy when it exists. Set false to read the original.",
    }


def _int(low: Optional[int] = None, high: Optional[int] = None, default: Any = None) -> Dict[str, Any]:
    schema = {"type": "integer"}
    if low is not None:
        schema["minimum"] = low
    if high is not None:
        schema["maximum"] = high
    if default is not None:
        schema["default"] = default
    return schema


def _num(low: float, high: float) -> Dict[str, Any]:
    return {"type": "number", "minimum": low, "maximum": high}


def _str(low: int, high: int) -> Dict[str, Any]:
    return {"type": "string", "minLength": low, "maxLength": high}


def _bool(default: Optional[bool] = None) -> Dict[str, Any]:
    schema = {"type": "boolean"}
    if default is not None:
        schema["default"] = default
    return schema


def _enum(values, default: Optional[str] = None) -> Dict[str, Any]:
    schema = {"type": "string", "enum": list(values)}
    if default is not None:
        schema["default"] = default
    return schema


def _object(properties: Dict[str, Any], required: Optional[List[str]] = None) -> Dict[str, Any]:
    schema = {"type": "object", "properties": properties}
    if required:
        schema["required"] = list(required)
    schema["additionalProperties"] = False
    return schema


def _curve_schema() -> Dict[str, Any]:
    return {
        "type": "array",
        "minItems": 2,
        "maxItems": 32,
        "items": {
            "type": "array",
            "minItems": 2,
            "maxItems": 2,
            "items": {"type": "integer", "minimum": 0, "maximum": 255},
        },
    }


def settings_schema() -> Dict[str, Any]:
    properties = {}
    for key, kind, info in whitelist.KEY_TABLE:
        if kind in ("int", "number"):
            properties[key] = {"type": "number", "description": info}
        elif kind == "ctl":
            properties[key] = {"type": "number", "description": "range reported by Lightroom; written in the Develop module"}
        elif kind == "enum":
            properties[key] = {"type": "string", "enum": list(info)}
        elif kind in ("bool", "switch"):
            properties[key] = {"type": "boolean"}
        elif kind == "curve":
            properties[key] = _curve_schema()
    return {"type": "object", "minProperties": 1, "additionalProperties": False, "properties": properties}


def adjustments_schema() -> Dict[str, Any]:
    properties = {}
    for key, range_text, _neutral in whitelist.LOCAL_TABLE:
        properties[key] = {"type": "number", "description": "%s; clamped to Lightroom's range" % range_text}
    return {
        "type": "object",
        "minProperties": 1,
        "maxProperties": 36,
        "additionalProperties": False,
        "properties": properties,
        "description": "Local adjustments for the new mask, Lightroom's local slider names, for example {\"local_Exposure\": -0.7, \"local_Saturation\": -20}.",
    }


def _point() -> Dict[str, Any]:
    return _object({"x": _num(-0.5, 1.5), "y": _num(-0.5, 1.5)}, ["x", "y"])


def _range_object() -> Dict[str, Any]:
    return _object(
        {
            "lower_none": _num(0, 1),
            "lower_full": _num(0, 1),
            "upper_full": _num(0, 1),
            "upper_none": _num(0, 1),
        },
        ["lower_none", "lower_full", "upper_full", "upper_none"],
    )


def _spec(name: str, title: str, kind: str, command: Optional[str], timeout: int,
          description: str, schema: Dict[str, Any]) -> Dict[str, Any]:
    return {
        "name": name,
        "title": title,
        "kind": kind,
        "command": command,
        "timeout": timeout,
        "description": description,
        "schema": schema,
    }


def _build_specs() -> List[Dict[str, Any]]:
    specs = []

    specs.append(_spec(
        "lr_status", "Lightroom status", "read", "status", 15,
        "Check the connection to Lightroom Classic and report the Lightroom version, the open catalog, "
        "safe copy mode, the develop write mode, the preview method and which SDK features this Lightroom "
        "build offers. Call this first, and whenever another tool reports a connection problem. "
        + DELETION_LINE,
        _object({}),
    ))

    specs.append(_spec(
        "lr_get_selection", "Selected photos", "read", "get_selection", 20,
        "List the photos selected in Lightroom, active photo first. Ids are Lightroom local ids used by "
        "every other tool. Each row shows whether it is a virtual copy and, if the photo already has its "
        "'editing-plus' virtual copy, that copy's id (editing_copy_id). " + DELETION_LINE,
        _object({"limit": _int(1, 500, 200)}),
    ))

    date_string = {"type": "string", "pattern": DATE_PATTERN}
    specs.append(_spec(
        "lr_find_photos", "Find photos", "read", "find_photos", 60,
        "Find photos by file name (case-insensitive part of the name), by collection (exact name or full "
        "path like 'Trips / Rome'), by folder (absolute path), and by capture data: ISO range, exact camera "
        "or lens name as Lightroom shows it, capture date range (YYYY-MM-DD), whether the photo has develop "
        "adjustments, file format, color or black and white, cropped, and orientation (portrait, landscape, "
        "square). Everything combines with AND. At least one criterion is required. Example: unedited raw "
        "photos above ISO 3200 from one week. Returns ids, file names and folders, sorted by file name. "
        + DELETION_LINE,
        _object({
            "filename": _str(1, 200),
            "collection": _str(1, 500),
            "folder": _str(1, 1024),
            "include_subfolders": _bool(False),
            "iso_min": _int(1, 10000000),
            "iso_max": _int(1, 10000000),
            "camera": _str(1, 200),
            "lens": _str(1, 200),
            "captured_from": dict(date_string),
            "captured_to": dict(date_string),
            "has_adjustments": _bool(),
            "file_format": _enum(["RAW", "DNG", "JPG", "TIFF", "PNG", "PSD", "PSB", "AVIF", "JXL"]),
            "treatment": _enum(["color", "grayscale"]),
            "cropped": _bool(),
            "aspect_ratio": _enum(["portrait", "landscape", "square"]),
            "limit": _int(1, 500, 50),
            "offset": _int(0, None, 0),
        }),
    ))

    specs.append(_spec(
        "lr_list_collections", "List collections", "read", "list_collections", 30,
        "List collections in the catalog with their full path (sets joined by ' / ') and whether they are "
        "smart collections. Use a path with lr_find_photos.",
        _object({"query": _str(1, 200), "limit": _int(1, 2000, 500)}),
    ))

    specs.append(_spec(
        "lr_get_develop_settings", "Read develop settings", "read", "get_develop_settings", 30,
        "Read develop settings of photos (default: current selection, up to 50). Returns the values "
        "lr_set_develop_settings accepts, the white balance scale of each photo ('kelvin' for raw and DNG, "
        "'relative' for JPEG, TIFF and other rendered files), the process version, crop and orientation, "
        "Lens Blur state, whether AI Denoise is applied and the snapshot count. include_capture (default "
        "true) adds camera, lens, ISO, shutter, aperture, focal length, exposure bias, flash, capture time "
        "and pixel size (never location). include_masks (default true) adds a short summary of the photo's "
        "masks (names, kinds, whether AI masks are computed). In safe copy mode a photo is read through its "
        "editing-plus copy when one exists; set use_editing_copy=false to read the original. include_all "
        "adds every other simple setting Lightroom reports.",
        _object({
            "photo_ids": photo_ids(50),
            "use_editing_copy": use_editing_copy(),
            "include_all": _bool(False),
            "include_capture": _bool(True),
            "include_masks": _bool(True),
        }),
    ))

    specs.append(_spec(
        "lr_list_presets", "List develop presets", "read", "list_presets", 30,
        "List Lightroom develop presets with uuid, name and folder. Filter with query (part of the name, "
        "case-insensitive) or folder (exact folder name). Use the uuid or the exact name with lr_apply_preset.",
        _object({
            "query": _str(1, 200),
            "folder": _str(1, 200),
            "limit": _int(1, 1000, 200),
            "offset": _int(0, None, 0),
        }),
    ))

    specs.append(_spec(
        "lr_get_preview", "Preview image", "read", "render_preview", 105,
        "Render a JPEG of one photo with its current develop settings so you can look at it. size is the "
        "long edge in pixels (256 to 2048, default 1024; smaller images cost fewer tokens). Default photo: "
        "the active photo. region {x, y, width, height} (fractions 0..1 of the preview) returns a detail "
        "crop rendered from a larger image, for judging noise, sharpening or Denoise up close. photo_ids "
        "(2 to 6 ids, size 256 to 512, default 384) returns small previews of a series one after another, "
        "for checking consistency after lr_copy_settings. In safe copy mode a photo is shown through its "
        "editing-plus copy when one exists. After an AI tool or a mask, wait with lr_get_ai_status first.",
        _object({
            "photo_id": photo_id(),
            "photo_ids": {
                "type": "array",
                "items": {"type": "integer", "minimum": 1},
                "minItems": 2,
                "maxItems": 6,
                "uniqueItems": True,
            },
            "size": _int(256, 2048),
            "region": _object(
                {
                    "x": _num(0, 1),
                    "y": _num(0, 1),
                    "width": _num(0.02, 1),
                    "height": _num(0.02, 1),
                },
                ["x", "y", "width", "height"],
            ),
            "use_editing_copy": use_editing_copy(),
        }),
    ))

    specs.append(_spec(
        "lr_get_photo_stats", "Photo statistics", "read", "render_preview", 105,
        "Measure rendered previews of up to 10 photos (default: current selection): 64-bin luminance "
        "histogram, percent of clipped highlights (luma >= 254) and crushed shadows (luma <= 1), mean "
        "luminance and percentiles, per-channel means, a white balance hint from near-neutral pixels, and "
        "a 3x3 grid of zone brightness, colourfulness and clipping that shows where a bright sky or a dark "
        "corner sits. Values come from an 8-bit sRGB preview, not from raw data.",
        _object({
            "photo_ids": photo_ids(10),
            "size": _int(256, 1024, 512),
            "use_editing_copy": use_editing_copy(),
        }),
    ))

    specs.append(_spec(
        "lr_get_ai_status", "AI edit status", "read", "get_ai_status", 30,
        "Report whether photos are free for editing or still busy with a background AI job (for example AI "
        "Denoise computing), whether the original file is online, and Lightroom's AI edit status list. Set "
        "wait_seconds (up to 60) to wait until all photos are free. Read-only; it never starts an AI update.",
        _object({
            "photo_ids": photo_ids(20),
            "use_editing_copy": use_editing_copy(),
            "wait_seconds": _int(0, 60, 0),
        }),
    ))

    specs.append(_spec(
        "lr_list_snapshots", "List snapshots", "read", "list_snapshots", 15,
        "List develop snapshots of one photo (default: active photo), including the automatic ones: "
        "'editing-plus before <date>' (made before the first edit of each day) and 'editing-plus rollback "
        "<time>' (made before a mask change). In safe copy mode the editing-plus copy is listed when it exists.",
        _object({"photo_id": photo_id(), "use_editing_copy": use_editing_copy()}),
    ))

    specs.append(_spec(
        "lr_set_develop_settings", "Set develop settings", "write", "set_develop_settings", 150,
        "Set develop sliders to absolute values on up to 50 photos (default: current selection). Covers "
        "Basic, Tone Curve (parametric and point curves), HSL, B&W mix, Color Grading, Detail, Lens "
        "Corrections, Transform, Effects (vignette, grain, Glow), Calibration, straighten angle and profile "
        "amount. Only the keys you pass are written; unknown keys are rejected and nothing is written. "
        "Out-of-range values are clamped and reported. Glow keys and ProfileAmount are always written "
        "through the Develop module, which opens the photo there. White balance: to set Temperature or "
        "Tint also pass WhiteBalance 'Custom'. Raw and DNG photos use Temperature 2000..50000 K and Tint "
        "-150..150; JPEG, TIFF and other rendered files use Temperature and Tint -100..100 (see wb_scale in "
        "lr_get_develop_settings). WhiteBalance 'Auto' stores the Auto mode; for a computed automatic white "
        "balance use lr_auto_white_balance. Masks and local adjustments are not set here (use lr_create_mask "
        "or lr_add_gradient_mask). Point curves are lists of [input, output] pairs from 0 to 255 starting at "
        "input 0 and ending at input 255; pass ToneCurveName2012 'Custom' with them. GrayMixer keys only "
        "show on black and white photos (ConvertToGrayscale true). " + SAFETY
        + " This server cannot delete or remove photos, and resetting settings is not a way to delete anything.",
        _object({"photo_ids": photo_ids(50), "settings": settings_schema()}, ["settings"]),
    ))

    specs.append(_spec(
        "lr_apply_preset", "Apply develop preset", "write", "apply_preset", 150,
        "Apply a Lightroom develop preset to up to 50 photos (default: current selection), chosen by "
        "preset_uuid or by exact preset_name (an ambiguous name is an error; use lr_list_presets). Optional "
        "amount 0..200 (100 is meant as the preset at full strength). Presets are also the way to change "
        "the camera profile. For adaptive and AI presets (for example Lightroom's adaptive portrait "
        "presets, the only way to get masks for eyes, skin, teeth or hair) set update_ai_settings true: "
        "Lightroom then computes the AI masks for each photo (up to 10 photos; never when Lightroom says "
        "the update needs the internet; if Lightroom shows a dialog, the user has to click OK there). "
        "dry_run true lists what would change on each photo without writing anything. If the preset "
        "changes or removes a mask that was already on a photo, that photo is restored to its rollback "
        "snapshot and reported as masks_changed. With update_ai_settings, AI mask data that Lightroom "
        "recomputes does not count as a change; a missing mask, a new kind or changed slider values do. "
        + SAFETY,
        _object({
            "photo_ids": photo_ids(50),
            "preset_uuid": _str(1, 100),
            "preset_name": _str(1, 200),
            "amount": _int(0, 200),
            "update_ai_settings": _bool(False),
            "dry_run": _bool(False),
        }),
    ))

    specs.append(_spec(
        "lr_copy_settings", "Copy settings to photos", "write", "copy_settings", 150,
        "Copy chosen groups of develop settings from one photo (source_photo_id) to up to 50 others "
        "(default: current selection without the source), like Lightroom's Copy and Paste Settings. groups "
        "picks what is copied, for example ['basic', 'colorGrading', 'lensCorrections']; for a look without "
        "geometry leave out crop, transform, whiteBalance and lensProfile. Masks, Remove spots, Enhance "
        "results and Lens Blur depth are never copied, and the process version of the targets is kept. Glow "
        "may not be copied by any group. If the source uses Auto white balance, Temperature and Tint are "
        "worked out per photo and not checked; run lr_auto_white_balance on a target whose colours look "
        "off. This replaces Lightroom's Copy Settings clipboard. The source is "
        "read through its editing-plus copy in safe copy mode. dry_run true lists, per photo, which "
        "whitelisted settings would change, without touching anything or the clipboard. " + SAFETY,
        _object(
            {
                "source_photo_id": {"type": "integer", "minimum": 1},
                "photo_ids": photo_ids(50),
                "groups": {
                    "type": "array",
                    "minItems": 1,
                    "maxItems": 48,
                    "uniqueItems": True,
                    "items": {"type": "string", "enum": list(COPY_GROUPS)},
                },
                "use_editing_copy": use_editing_copy(),
                "dry_run": _bool(False),
            },
            ["source_photo_id", "groups"],
        ),
    ))

    specs.append(_spec(
        "lr_auto_tone", "Auto Tone", "write", "auto_tone", 240,
        "Run Lightroom's Auto Tone on up to 10 photos (default: current selection). Lightroom opens each "
        "photo in the Develop module for this. The response lists which sliders Auto Tone changed. " + SAFETY,
        _object({"photo_ids": photo_ids(10)}),
    ))

    specs.append(_spec(
        "lr_apply_denoise", "Apply AI Denoise", "write", "apply_denoise", 330,
        "Apply Lightroom's AI Denoise in place (no new DNG file) with amount 1..100 (default 50) to up to 10 "
        "photos (default: current selection). Lightroom opens each photo in the Develop module for this. "
        "Works on raw files; photos where Lightroom does not offer Denoise (for example JPEG) are reported "
        "as skipped with Lightroom's reason. Denoise can leave AI masks that need an update; set "
        "update_ai_settings true to run Lightroom's AI update right after Denoise (never when Lightroom says "
        "it needs the internet). Recomputed AI mask data is fine, but if a mask that was already there "
        "disappears or changes kind or slider values, the AI update is undone from a rollback snapshot and "
        "the photo is reported as masks_changed, with Denoise kept. " + SAFETY + " " + AI_WAIT,
        _object({"photo_ids": photo_ids(10), "amount": _int(1, 100, 50), "update_ai_settings": _bool(False)}),
    ))

    specs.append(_spec(
        "lr_set_enhance", "Raw Details and Super Resolution", "write", "set_enhance", 330,
        "Turn Lightroom's Enhance options Raw Details and Super Resolution on or off for up to 10 photos "
        "(default: current selection), in place in the Develop module. Super Resolution doubles the width "
        "and height. Photos where Lightroom does not offer an option are reported as skipped with "
        "Lightroom's reason. Use lr_apply_denoise for Denoise. " + SAFETY + " " + AI_WAIT,
        _object({"photo_ids": photo_ids(10), "raw_details": _bool(), "super_resolution": _bool()}),
    ))

    specs.append(_spec(
        "lr_set_reflection_removal", "Reflection Removal", "write", "set_reflection_removal", 330,
        "Turn Lightroom's AI Reflection Removal on or off for up to 5 photos (default: current selection), "
        "with optional amount -100..100 and quality 'preview', 'standard' or 'best'. Lightroom opens each "
        "photo in the Develop module with the Remove tool. Photos where Lightroom does not offer it are "
        "reported as skipped. " + SAFETY + " " + AI_WAIT,
        _object(
            {
                "photo_ids": photo_ids(5),
                "enabled": _bool(),
                "amount": _int(-100, 100),
                "quality": _enum(["preview", "standard", "best"]),
            },
            ["enabled"],
        ),
    ))

    specs.append(_spec(
        "lr_set_lens_blur", "Lens Blur", "write", "set_lens_blur", 330,
        "Set Lightroom's AI Lens Blur on up to 5 photos (default: current selection): enabled, blur amount "
        "0..100, cat eye 0..100, highlights boost 0..100, bokeh shape, and focal_range {near, far} on "
        "Lightroom's 0..100 depth scale (what stays sharp; experimental). Setting any value turns Lens Blur "
        "on. Lightroom opens each photo in the Develop module and computes depth the first time, which can "
        "take a while. Photos on an old process version are skipped before Develop opens them. "
        + SAFETY + " " + AI_WAIT,
        _object({
            "photo_ids": photo_ids(5),
            "enabled": _bool(),
            "amount": _int(0, 100),
            "cat_eye": _int(0, 100),
            "highlights_boost": _int(0, 100),
            "bokeh": _enum(["Circle", "SoapBubble", "Blade", "Ring", "Anamorphic"]),
            "focal_range": _object({"near": _int(0, 100), "far": _int(0, 100)}, ["near", "far"]),
        }),
    ))

    specs.append(_spec(
        "lr_update_process_version", "Update process version", "write", "update_process_version", 300,
        "Update photos to Lightroom's current process version (Version 6) so the other editing tools can "
        "work on them; tools skip photos on very old process versions with reason old_process_version. Up "
        "to 20 photos (default: current selection). The look can change, because Lightroom converts old "
        "slider values. " + SAFETY,
        _object({"photo_ids": photo_ids(20)}),
    ))

    specs.append(_spec(
        "lr_set_crop_aspect", "Set crop aspect ratio", "write", "set_crop_aspect", 150,
        "Set the crop aspect ratio of up to 20 photos (default: current selection) and let Lightroom fit the "
        "largest centred crop: 'original', 'as_shot', a common ratio like '4:5' or '16:9', or 'custom' with "
        "width and height. To straighten, use CropAngle in lr_set_develop_settings. " + SAFETY,
        _object(
            {
                "photo_ids": photo_ids(20),
                "aspect": _enum(CROP_ASPECTS),
                "width": _int(1, 10000),
                "height": _int(1, 10000),
            },
            ["aspect"],
        ),
    ))

    specs.append(_spec(
        "lr_rotate", "Rotate photo", "write", "rotate", 150,
        "Rotate up to 20 photos (default: current selection) 90 degrees to the left or right. A snapshot is "
        "taken first; if it does not bring the orientation back, rotate the other way. In safe copy mode "
        "the editing-plus copy is rotated.",
        _object({"photo_ids": photo_ids(20), "direction": _enum(["left", "right"])}, ["direction"]),
    ))

    specs.append(_spec(
        "lr_create_snapshot", "Create snapshot", "write", "create_snapshot", 90,
        "Create a named develop snapshot on up to 50 photos (default: current selection) as a manual "
        "rollback point, for example before a risky edit later in a day that already has its automatic "
        "snapshot. An existing snapshot with the same name is never overwritten. Names starting with "
        "'editing-plus ' are reserved. In safe copy mode the snapshot goes to the editing-plus copy.",
        _object({"photo_ids": photo_ids(50), "name": _str(1, 64)}, ["name"]),
    ))

    specs.append(_spec(
        "lr_restore_snapshot", "Restore snapshot", "write", "restore_snapshot", 75,
        "Restore a develop snapshot on one photo (default: active photo) by snapshot_id or exact "
        "snapshot_name (from lr_list_snapshots). Restoring 'editing-plus before <date>' undoes every edit of "
        "that day. If today's automatic snapshot already exists, no new one is made, so call "
        "lr_create_snapshot first when the current state must be kept. Restoring also removes masks made "
        "after the snapshot. In safe copy mode this works on the editing-plus copy. Restoring is not a way "
        "to delete anything; this server cannot delete or remove photos.",
        _object({"photo_id": photo_id(), "snapshot_id": _str(1, 36), "snapshot_name": _str(1, 200)}),
    ))

    specs.append(_spec(
        "lr_build_smart_previews", "Build Smart Previews", "write", "build_smart_previews", 660,
        "Build Lightroom Smart Previews for up to 200 photos (default: current selection) so they can still "
        "be edited when their drive is disconnected. Virtual copies use their master's Smart Preview. "
        "Lightroom shows a progress bar and the user can cancel it; the response lists per photo whether a "
        "preview was created, already existed, failed or was not attempted. Develop settings are not changed.",
        _object({"photo_ids": photo_ids(200)}),
    ))

    specs.append(_spec(
        "lr_auto_white_balance", "Auto White Balance", "write", "auto_white_balance", 240,
        "Run Lightroom's Auto White Balance on up to 10 photos (default: current selection). Lightroom opens "
        "each photo in the Develop module and computes Temperature and Tint; the response shows the new "
        "values. This is the computed version; WhiteBalance 'Auto' in lr_set_develop_settings only stores "
        "the mode. " + SAFETY,
        _object({"photo_ids": photo_ids(10)}),
    ))

    specs.append(_spec(
        "lr_set_point_color", "Point Color", "write", "set_point_color", 240,
        "Add or change a global Point Color swatch on up to 5 photos (default: current selection), for "
        "example to calm a skin tone or shift one colour without touching similar ones. A swatch names a "
        "source colour (src_hue 0..6, src_sat 0..1, src_lum 0..1) and shifts (hue_shift, sat_scale, "
        "lum_scale, variance -1..1, range_amount 0..1, optional hue/sat/lum ranges). action 'add' adds a "
        "swatch (Lightroom allows 8); action 'update' changes the swatch at index 1..8. Swatches are never "
        "removed; the daily snapshot undoes them. Lightroom opens each photo in the Develop module for "
        "this. " + SAFETY,
        _object(
            {
                "photo_ids": photo_ids(5),
                "action": _enum(["add", "update"]),
                "index": _int(1, 8),
                "swatch": _object({
                    "src_hue": _num(0, 6),
                    "src_sat": _num(0, 1),
                    "src_lum": _num(0, 1),
                    "hue_shift": _num(-1, 1),
                    "sat_scale": _num(-1, 1),
                    "lum_scale": _num(-1, 1),
                    "variance": _num(-1, 1),
                    "range_amount": _num(0, 1),
                    "hue_range": _range_object(),
                    "sat_range": _range_object(),
                    "lum_range": _range_object(),
                }),
            },
            ["action", "swatch"],
        ),
    ))

    specs.append(_spec(
        "lr_create_mask", "Create AI mask", "write", "create_mask", 480,
        "Create a new AI mask on up to 5 photos (default: current selection) and set its local adjustments: "
        "subtype 'subject', 'sky', 'background', 'people' or 'landscape'. People and landscape may not work "
        "on Lightroom Classic 16.0.1 (the SDK cannot pick a person or landscape part); when no mask appears "
        "the result is mask_not_created with a hint (for eyes, skin, teeth or hair use lr_apply_preset with "
        "update_ai_settings). "
        "Optional combine steps add, subtract or intersect another subject/sky/background selection on the "
        "same new mask (for example sky minus subject), and invert flips it. adjustments sets local sliders "
        "such as local_Exposure or local_Saturation; other sliders of the new mask are set to neutral unless "
        "neutralize_others is false. Only the new mask is touched; existing masks stay as they are. Brush "
        "masks, objects and colour or luminance ranges are not available. Lightroom opens each photo in the "
        "Develop module. " + SAFETY + " " + MASK_NOTE,
        _object(
            {
                "photo_ids": photo_ids(5),
                "subtype": _enum(["subject", "sky", "background", "people", "landscape"]),
                "combine": {
                    "type": "array",
                    "maxItems": 3,
                    "default": [],
                    "items": _object(
                        {
                            "mode": _enum(["add", "subtract", "intersect"]),
                            "subtype": _enum(["subject", "sky", "background"]),
                        },
                        ["mode", "subtype"],
                    ),
                },
                "invert": _bool(False),
                "adjustments": adjustments_schema(),
                "neutralize_others": _bool(True),
            },
            ["subtype", "adjustments"],
        ),
    ))

    specs.append(_spec(
        "lr_add_gradient_mask", "Add gradient mask", "write", "add_gradient_mask", 300,
        "Experimental: add a linear or radial gradient mask with local adjustments to up to 5 photos "
        "(default: current selection). Coordinates are fractions 0..1 of the preview you see from "
        "lr_get_preview (x to the right, y down), unless coordinate_space is 'full_frame' (the uncropped, "
        "unrotated image). Linear: start is the full-strength end, end is where the effect fades out (for "
        "example start {x:0.5, y:0} and end {x:0.5, y:0.45} to darken a sky from the top). Radial: center, "
        "width and height as fractions of the preview, feather 0..100, area 'inside' or 'outside' (outside "
        "= vignette-like). Existing masks are never changed or removed; the tool checks that afterwards. "
        "Photos that already have an AI mask or a range mask are skipped with mask_geometry_refused; a "
        "gradient is only added next to plain linear, radial and brush masks. Works only on Lightroom 16.0 with current process version photos that are not straightened, and "
        "only while the plug-in setting for gradient placement is on. " + SAFETY + " " + MASK_NOTE,
        _object(
            {
                "photo_ids": photo_ids(5),
                "kind": _enum(["linear", "radial"]),
                "geometry": _object({
                    "start": _point(),
                    "end": _point(),
                    "center": _point(),
                    "width": _num(0.01, 2),
                    "height": _num(0.01, 2),
                    "feather": _num(0, 100),
                    "area": _enum(["inside", "outside"]),
                }),
                "coordinate_space": _enum(["preview", "full_frame"], "preview"),
                "adjustments": adjustments_schema(),
                "neutralize_others": _bool(True),
            },
            ["kind", "geometry", "adjustments"],
        ),
    ))

    specs.append(_spec(
        "lr_show_in_develop", "Show in Develop", "read", "show_in_develop", 45,
        "Show one photo (default: active photo) in Lightroom's Develop module for the user to look at: "
        "loupe, before/after side by side, before/after top and bottom, or before only. show_clipping toggles "
        "Lightroom's clipping overlay: Lightroom cannot report its state, so a second call turns it off "
        "again and clipping_shown is always null; ask the user what they see. This changes Lightroom's selection and view and does not put them "
        "back; it changes no settings. In safe copy mode the editing-plus copy is shown when it exists.",
        _object({
            "photo_id": photo_id(),
            "use_editing_copy": use_editing_copy(),
            "view": _enum(
                ["loupe", "before_after_side_by_side", "before_after_top_bottom", "before_only"],
                "before_after_side_by_side",
            ),
            "show_clipping": _bool(False),
        }),
    ))

    return specs


def _annotations(spec: Dict[str, Any]) -> Dict[str, Any]:
    if spec["kind"] == "read":
        return {
            "title": spec["title"],
            "readOnlyHint": True,
            "destructiveHint": False,
            "openWorldHint": False,
        }
    return {
        "title": spec["title"],
        "readOnlyHint": False,
        "destructiveHint": False,
        "idempotentHint": False,
        "openWorldHint": False,
    }


TOOL_SPECS = tuple(_build_specs())
BY_NAME = dict((spec["name"], spec) for spec in TOOL_SPECS)
TOOL_NAMES = tuple(spec["name"] for spec in TOOL_SPECS)

TOOLS = [
    {
        "name": spec["name"],
        "title": spec["title"],
        "description": spec["description"],
        "inputSchema": spec["schema"],
        "annotations": _annotations(spec),
    }
    for spec in TOOL_SPECS
]


def timeout_for(spec: Dict[str, Any], args: Dict[str, Any]) -> float:
    if spec["name"] == "lr_get_ai_status":
        wait = args.get("wait_seconds", 0)
        if not isinstance(wait, int) or isinstance(wait, bool):
            wait = 0
        return float(wait + 30)
    return float(spec["timeout"])
