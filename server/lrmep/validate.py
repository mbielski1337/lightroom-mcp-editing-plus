import copy
import datetime
import json
import math
import re
from typing import Any, Dict, List

from . import tooldefs, whitelist
from .errors import ToolError

MAX_PROBLEMS = 5
EPSILON = 1e-9
SNAPSHOT_ID_PATTERN = re.compile(
    r"^(?:[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}|[A-Za-z0-9_.:-]{1,32})\Z")

FIND_CRITERIA = ("filename", "collection", "folder")
FIND_FILTERS = (
    "iso_min", "iso_max", "camera", "lens", "captured_from", "captured_to", "has_adjustments",
    "file_format", "treatment", "cropped", "aspect_ratio",
)

SPECIAL_FIELDS = {
    "lr_set_develop_settings": ("settings", whitelist.validate_settings),
    "lr_create_mask": ("adjustments", whitelist.validate_adjustments),
    "lr_add_gradient_mask": ("adjustments", whitelist.validate_adjustments),
}


def _invalid(message: str) -> ToolError:
    return ToolError("invalid_params", message)


def _join(path: str, key: str) -> str:
    return key if not path else "%s.%s" % (path, key)


def _label(path: str) -> str:
    return path or "arguments"


def _is_number(value: Any) -> bool:
    return isinstance(value, (int, float)) and not isinstance(value, bool)


def _check_range(schema: Dict[str, Any], value: Any, path: str, problems: List[str]) -> None:
    if "minimum" in schema and value < schema["minimum"]:
        problems.append("%s: must be at least %s" % (_label(path), schema["minimum"]))
    if "maximum" in schema and value > schema["maximum"]:
        problems.append("%s: must be at most %s" % (_label(path), schema["maximum"]))


def _validate_object(schema: Dict[str, Any], value: Any, path: str, problems: List[str]) -> Any:
    if not isinstance(value, dict):
        problems.append("%s: must be an object" % _label(path))
        return value
    properties = schema.get("properties", {})
    if schema.get("additionalProperties") is False:
        for key in value:
            if key not in properties:
                problems.append("%s: unknown property" % _join(path, str(key)))
    for key in schema.get("required", []):
        if key not in value:
            problems.append("%s: required" % _join(path, key))
    if "minProperties" in schema and len(value) < schema["minProperties"]:
        problems.append("%s: needs at least %d properties" % (_label(path), schema["minProperties"]))
    if "maxProperties" in schema and len(value) > schema["maxProperties"]:
        problems.append("%s: allows at most %d properties" % (_label(path), schema["maxProperties"]))
    result = {}
    for key, sub in properties.items():
        if key in value:
            result[key] = _validate(sub, value[key], _join(path, key), problems)
        elif "default" in sub:
            result[key] = copy.deepcopy(sub["default"])
    if schema.get("additionalProperties") is not False:
        for key in value:
            if key not in properties:
                result[key] = value[key]
    return result


def _validate_array(schema: Dict[str, Any], value: Any, path: str, problems: List[str]) -> Any:
    if not isinstance(value, list):
        problems.append("%s: must be an array" % _label(path))
        return value
    if "minItems" in schema and len(value) < schema["minItems"]:
        problems.append("%s: needs at least %d items" % (_label(path), schema["minItems"]))
    if "maxItems" in schema and len(value) > schema["maxItems"]:
        problems.append("%s: allows at most %d items" % (_label(path), schema["maxItems"]))
    if schema.get("uniqueItems"):
        seen = set()
        for item in value:
            try:
                marker = json.dumps(item, sort_keys=True)
            except (TypeError, ValueError):
                marker = repr(item)
            if marker in seen:
                problems.append("%s: items must be unique" % _label(path))
                break
            seen.add(marker)
    items = schema.get("items")
    if items is None:
        return list(value)
    return [_validate(items, item, "%s[%d]" % (_label(path), index), problems) for index, item in enumerate(value)]


def _validate_scalar(schema: Dict[str, Any], value: Any, path: str, problems: List[str]) -> Any:
    kind = schema.get("type")
    label = _label(path)
    if kind == "integer":
        if not _is_number(value):
            problems.append("%s: must be an integer" % label)
            return value
        if isinstance(value, float):
            if not math.isfinite(value) or not value.is_integer():
                problems.append("%s: must be an integer" % label)
                return value
            value = int(value)
        _check_range(schema, value, path, problems)
    elif kind == "number":
        if not _is_number(value):
            problems.append("%s: must be a number" % label)
            return value
        if isinstance(value, float) and not math.isfinite(value):
            problems.append("%s: must be a finite number" % label)
            return value
        _check_range(schema, value, path, problems)
    elif kind == "string":
        if not isinstance(value, str):
            problems.append("%s: must be a string" % label)
            return value
        if "minLength" in schema and len(value) < schema["minLength"]:
            problems.append("%s: must have at least %d characters" % (label, schema["minLength"]))
        if "maxLength" in schema and len(value) > schema["maxLength"]:
            problems.append("%s: must have at most %d characters" % (label, schema["maxLength"]))
        if "pattern" in schema and not re.search(schema["pattern"], value):
            problems.append("%s: must look like YYYY-MM-DD" % label)
    elif kind == "boolean":
        if not isinstance(value, bool):
            problems.append("%s: must be true or false" % label)
            return value
    if "enum" in schema and value not in schema["enum"]:
        allowed = [str(item) for item in schema["enum"]]
        if len(allowed) > 20:
            allowed = allowed[:20] + ["..."]
        problems.append("%s: must be one of %s" % (label, ", ".join(allowed)))
    return value


def _validate(schema: Dict[str, Any], value: Any, path: str, problems: List[str]) -> Any:
    if value is None:
        problems.append("%s: null is not allowed" % _label(path))
        return value
    kind = schema.get("type")
    if kind == "object":
        return _validate_object(schema, value, path, problems)
    if kind == "array":
        return _validate_array(schema, value, path, problems)
    return _validate_scalar(schema, value, path, problems)


def validate_args(schema: Dict[str, Any], args: Any) -> Dict[str, Any]:
    if args is None:
        args = {}
    problems = []
    result = _validate(schema, args, "", problems)
    if problems:
        shown = problems[:MAX_PROBLEMS]
        message = "; ".join(shown)
        if len(problems) > MAX_PROBLEMS:
            message += "; and %d more" % (len(problems) - MAX_PROBLEMS)
        raise ToolError("invalid_params", message, {"problems": shown})
    return result


def _real_date(name: str, text: str) -> datetime.date:
    try:
        return datetime.date(int(text[0:4]), int(text[5:7]), int(text[8:10]))
    except ValueError:
        raise _invalid("%s: %s is not a real calendar date" % (name, text))


FIND_ACCEPTED = ("accepted: filename, collection, folder (with include_subfolders), and the filters "
                 + ", ".join(FIND_FILTERS) + "; paging with limit and offset")


def _find_unknown_keys(args: Dict[str, Any]) -> None:
    known = tooldefs.BY_NAME["lr_find_photos"]["schema"]["properties"]
    unknown = sorted(key for key in args if key not in known)
    if unknown:
        raise _invalid("%s: not a filter of lr_find_photos; %s" % (", ".join(str(k) for k in unknown), FIND_ACCEPTED))


def _rule_find_photos(args: Dict[str, Any]) -> None:
    if not any(key in args for key in FIND_CRITERIA + FIND_FILTERS):
        raise _invalid("arguments: give at least one search criterion; " + FIND_ACCEPTED)
    folder = args.get("folder")
    if isinstance(folder, str) and not folder.startswith("/"):
        raise _invalid("folder: must be an absolute path")
    if "iso_min" in args and "iso_max" in args and args["iso_min"] > args["iso_max"]:
        raise _invalid("iso_min: must not be greater than iso_max")
    dates = {}
    for key in ("captured_from", "captured_to"):
        if key in args:
            dates[key] = _real_date(key, args[key])
    if len(dates) == 2 and dates["captured_from"] > dates["captured_to"]:
        raise _invalid("captured_from: must not be after captured_to")


def _rule_get_preview(args: Dict[str, Any]) -> None:
    if "photo_ids" in args:
        if "photo_id" in args or "region" in args:
            raise _invalid("photo_ids: cannot be combined with photo_id or region")
        size = args.get("size", 384)
        if size < 256 or size > 512:
            raise _invalid("size: must be 256..512 with photo_ids")
        args["size"] = size
    elif "size" not in args:
        args["size"] = 1024
    region = args.get("region")
    if isinstance(region, dict):
        if region["x"] + region["width"] > 1 + EPSILON:
            raise _invalid("region: x + width must be at most 1")
        if region["y"] + region["height"] > 1 + EPSILON:
            raise _invalid("region: y + height must be at most 1")
        if region["width"] < 0.02 or region["height"] < 0.02:
            raise _invalid("region: width and height must be at least 0.02")


def _rule_apply_preset(args: Dict[str, Any]) -> None:
    if "preset_uuid" not in args and "preset_name" not in args:
        raise _invalid("arguments: give preset_uuid or preset_name")
    if args.get("update_ai_settings") and args.get("dry_run"):
        raise _invalid("dry_run: cannot be combined with update_ai_settings")
    if args.get("update_ai_settings") and len(args.get("photo_ids") or []) > 10:
        raise _invalid("photo_ids: at most 10 photos with update_ai_settings")


def _rule_set_lens_blur(args: Dict[str, Any]) -> None:
    keys = ("enabled", "amount", "cat_eye", "highlights_boost", "bokeh", "focal_range")
    if not any(key in args for key in keys):
        raise _invalid("arguments: give at least one of enabled, amount, cat_eye, highlights_boost, bokeh, focal_range")
    focal = args.get("focal_range")
    if isinstance(focal, dict) and not focal["near"] < focal["far"]:
        raise _invalid("focal_range: near must be smaller than far")


def _rule_set_point_color(args: Dict[str, Any]) -> None:
    action = args["action"]
    swatch = args["swatch"]
    if action == "update" and "index" not in args:
        raise _invalid("index: required for action 'update'")
    if action == "add" and "index" in args:
        raise _invalid("index: not allowed for action 'add'")
    if action == "add":
        for key in ("src_hue", "src_sat", "src_lum"):
            if key not in swatch:
                raise _invalid("swatch.%s: required for action 'add'" % key)
    for key in ("hue_range", "sat_range", "lum_range"):
        if key in swatch:
            box = swatch[key]
            if not box["lower_none"] <= box["lower_full"] <= box["upper_full"] <= box["upper_none"]:
                raise _invalid("swatch.%s: needs lower_none <= lower_full <= upper_full <= upper_none" % key)


def _rule_create_mask(args: Dict[str, Any]) -> None:
    for index, step in enumerate(args.get("combine") or []):
        if step.get("subtype") in ("people", "landscape"):
            raise _invalid("combine[%d].subtype: people and landscape need a pick in Lightroom" % index)


def _rule_add_gradient_mask(args: Dict[str, Any]) -> None:
    geometry = args["geometry"]
    if args["kind"] == "linear":
        if set(geometry.keys()) != {"start", "end"}:
            raise _invalid("geometry: a linear gradient takes exactly start and end")
        start = geometry["start"]
        end = geometry["end"]
        if math.hypot(end["x"] - start["x"], end["y"] - start["y"]) < 0.01:
            raise _invalid("geometry: start and end must be at least 0.01 apart")
    else:
        for key in ("center", "width", "height"):
            if key not in geometry:
                raise _invalid("geometry.%s: required for a radial gradient" % key)
        extra = sorted(set(geometry.keys()) - {"center", "width", "height", "feather", "area"})
        if extra:
            raise _invalid("geometry.%s: not used by a radial gradient" % extra[0])


def _rule_restore_snapshot(args: Dict[str, Any]) -> None:
    given = [key for key in ("snapshot_id", "snapshot_name") if key in args]
    if len(given) != 1:
        raise _invalid("arguments: give exactly one of snapshot_id or snapshot_name")
    if "snapshot_id" in args and not SNAPSHOT_ID_PATTERN.match(args["snapshot_id"]):
        raise _invalid("snapshot_id: must be a Lightroom snapshot id from lr_list_snapshots, for example "
                       "716771CD-C9E8-4656-95D1-9F9516F1C180")


def _rule_create_snapshot(args: Dict[str, Any]) -> None:
    name = args["name"].strip()
    if len(name) < 1 or len(name) > 64:
        raise _invalid("name: must have 1 to 64 characters after trimming")
    if name.lower().startswith("editing-plus "):
        raise _invalid("name: names starting with 'editing-plus ' are reserved for automatic snapshots")


def _rule_copy_settings(args: Dict[str, Any]) -> None:
    if "photo_ids" in args and args["source_photo_id"] in args["photo_ids"]:
        raise _invalid("photo_ids: must not contain source_photo_id")


def _rule_set_enhance(args: Dict[str, Any]) -> None:
    if "raw_details" not in args and "super_resolution" not in args:
        raise _invalid("arguments: give raw_details or super_resolution")


def _rule_set_crop_aspect(args: Dict[str, Any]) -> None:
    has_width = "width" in args
    has_height = "height" in args
    if args["aspect"] == "custom":
        if not (has_width and has_height):
            raise _invalid("width: width and height are both required for aspect 'custom'")
    elif has_width or has_height:
        raise _invalid("width: width and height are only allowed with aspect 'custom'")


EXTRA_RULES = {
    "lr_find_photos": _rule_find_photos,
    "lr_get_preview": _rule_get_preview,
    "lr_apply_preset": _rule_apply_preset,
    "lr_set_lens_blur": _rule_set_lens_blur,
    "lr_set_point_color": _rule_set_point_color,
    "lr_create_mask": _rule_create_mask,
    "lr_add_gradient_mask": _rule_add_gradient_mask,
    "lr_restore_snapshot": _rule_restore_snapshot,
    "lr_create_snapshot": _rule_create_snapshot,
    "lr_copy_settings": _rule_copy_settings,
    "lr_set_enhance": _rule_set_enhance,
    "lr_set_crop_aspect": _rule_set_crop_aspect,
}


def _refused_groups(args: Dict[str, Any]) -> None:
    groups = args.get("groups")
    if not isinstance(groups, list):
        return
    refused = []
    for group in groups:
        if isinstance(group, str) and group in tooldefs.REFUSED_GROUPS and group not in refused:
            refused.append(group)
    if refused:
        parts = ["%s is not copied (%s)" % (group, tooldefs.REFUSED_GROUPS[group]) for group in refused]
        raise ToolError("invalid_params", "groups: " + "; ".join(parts), {"refused": refused})


def validate_tool_args(name: str, args: Any) -> Dict[str, Any]:
    spec = tooldefs.BY_NAME.get(name)
    if spec is None:
        raise _invalid("Unknown tool: %s" % name)
    if args is None:
        args = {}
    if not isinstance(args, dict):
        raise _invalid("arguments: must be an object")
    if name == "lr_copy_settings":
        _refused_groups(args)
    if name == "lr_find_photos":
        _find_unknown_keys(args)
    schema = spec["schema"]
    special = SPECIAL_FIELDS.get(name)
    if special is not None:
        field = special[0]
        properties = dict(schema["properties"])
        properties[field] = {"type": "object"}
        schema = dict(schema)
        schema["properties"] = properties
    clean = validate_args(schema, args)
    if special is not None and special[0] in clean:
        validator = special[1]
        clean[special[0]] = validator(args[special[0]])
    rule = EXTRA_RULES.get(name)
    if rule is not None:
        rule(clean)
    return clean
