import base64
import json
import math
import re
import sys
import time
import unicodedata
from typing import Any, Dict, Iterator, List, Optional, Tuple

from . import NAME, PROTOCOL, VERSION
from . import files, imaging, tooldefs, validate
from .errors import ToolError, hint_for

NOT_CONNECTED_CODES = ("not_connected", "transport_error", "plugin_timeout", "protocol_mismatch")
ABORT_CODES = ("not_connected", "protocol_mismatch")

LIST_KEYS = frozenset([
    "results", "remaining_ids", "warnings", "changes", "not_applied", "side_effects", "unexpected_changes",
    "adjusted", "notes", "photos", "errors", "collections", "presets", "snapshots", "ai_edits", "created",
    "existed", "failed", "not_attempted", "skipped", "would_change", "groups", "candidates", "combine",
    "neutralized", "items", "components", "keys", "suggestions", "available",
])

THUMBNAIL_NOTE = "Taken from Lightroom's preview cache; it can lag behind the latest edit."
DETAIL_NOTE = (
    "A detail crop shows at most the resolution of a 4096 px render; very large files are not shown at 100%."
)
SERIES_NOTE = "Images follow in the same order as photos."
SINGLE_QUALITY = 82
SERIES_QUALITY = 80
STATS_QUALITY = 90
DETAIL_MAX_RENDER = 4096
MIN_CROP_PIXELS = 16
CODE_PATTERN = re.compile(r"^[a-z_]{1,64}$")


def text_block(value: Any) -> Dict[str, Any]:
    return {"type": "text", "text": json.dumps(value, ensure_ascii=False, separators=(",", ":"))}


def image_block(data: bytes) -> Dict[str, Any]:
    return {"type": "image", "data": base64.b64encode(data).decode("ascii"), "mimeType": "image/jpeg"}


def normalize_lists(value: Any) -> Any:
    if isinstance(value, dict):
        result = {}
        for key, item in value.items():
            if key in LIST_KEYS and isinstance(item, dict) and not item:
                result[key] = []
            else:
                result[key] = normalize_lists(item)
        return result
    if isinstance(value, list):
        return [normalize_lists(item) for item in value]
    return value


def other_normalization(path: str) -> Optional[str]:
    decomposed = unicodedata.normalize("NFD", path)
    if decomposed != path:
        return decomposed
    composed = unicodedata.normalize("NFC", path)
    if composed != path:
        return composed
    return None


def shrink_ladder(max_edge: int) -> Iterator[Tuple[int, int]]:
    for quality in (80, 70, 60):
        yield (max_edge, quality)
    edge = int(max_edge * 0.75)
    while edge >= 256:
        yield (edge, 60)
        edge = int(edge * 0.75)


def _photo_error(requested_id: Any, exc: ToolError) -> Dict[str, Any]:
    return {"requested_id": requested_id, "code": exc.code, "message": exc.message}


class ToolRunner(object):
    def __init__(self, config, bridge, logger) -> None:
        self.config = config
        self.bridge = bridge
        self.logger = logger
        self._handlers = {
            "lr_status": self._status,
            "lr_find_photos": self._find_photos,
            "lr_get_preview": self._get_preview,
            "lr_get_photo_stats": self._get_photo_stats,
        }

    def close(self) -> None:
        self.bridge.close()

    def call_tool(self, name: str, arguments: Any) -> List[Dict[str, Any]]:
        spec = tooldefs.BY_NAME.get(name)
        if spec is None:
            raise ToolError("invalid_params", "Unknown tool: %s" % name)
        started = time.monotonic()
        outcome = "ok"
        try:
            args = validate.validate_tool_args(name, arguments)
            handler = self._handlers.get(name, self._pass_through)
            return handler(spec, args)
        except ToolError as exc:
            outcome = exc.code if CODE_PATTERN.match(exc.code) else "error"
            raise
        except Exception:
            outcome = "internal"
            raise
        finally:
            elapsed = int((time.monotonic() - started) * 1000)
            self.logger.info("tool=%s ms=%d result=%s", name, elapsed, outcome)

    def _pass_through(self, spec: Dict[str, Any], args: Dict[str, Any]) -> List[Dict[str, Any]]:
        timeout = tooldefs.timeout_for(spec, args)
        result = self.bridge.call(spec["command"], args, timeout, spec["kind"] == "read")
        return [text_block(normalize_lists(result))]

    def _server_info(self) -> Dict[str, Any]:
        return {
            "name": NAME,
            "version": VERSION,
            "protocol": PROTOCOL,
            "python": "%d.%d.%d" % (sys.version_info[0], sys.version_info[1], sys.version_info[2]),
            "request_port": self.config.request_port,
            "response_port": self.config.response_port,
            "data_dir": self.config.data_dir,
        }

    def _status(self, spec: Dict[str, Any], args: Dict[str, Any]) -> List[Dict[str, Any]]:
        server = self._server_info()
        try:
            result = self.bridge.call(spec["command"], {}, tooldefs.timeout_for(spec, args), True)
        except ToolError as exc:
            if exc.code not in NOT_CONNECTED_CODES:
                raise
            error = {"code": exc.code, "message": exc.message}
            if exc.details:
                error["details"] = exc.details
            return [text_block({
                "connected": False,
                "server": server,
                "error": error,
                "hint": hint_for(exc.code, exc.details),
            })]
        payload = {"connected": True, "server": server}
        for key, value in normalize_lists(result).items():
            if key not in payload:
                payload[key] = value
        return [text_block(payload)]

    def _find_photos(self, spec: Dict[str, Any], args: Dict[str, Any]) -> List[Dict[str, Any]]:
        timeout = tooldefs.timeout_for(spec, args)
        try:
            result = self.bridge.call(spec["command"], args, timeout, True)
        except ToolError as exc:
            folder = args.get("folder")
            details = exc.details or {}
            if exc.code != "not_found" or not isinstance(folder, str) or details.get("what") != "folder":
                raise
            alternative = other_normalization(folder)
            if alternative is None:
                raise
            self.logger.debug("find_photos folder retry with the other unicode normalisation")
            retry_args = dict(args)
            retry_args["folder"] = alternative
            result = self.bridge.call(spec["command"], retry_args, timeout, True)
        return [text_block(normalize_lists(result))]

    def _render(self, photo_id: Any, use_editing_copy: bool, size: int, quality: int) -> Dict[str, Any]:
        params = {"size": int(size), "quality": int(quality), "use_editing_copy": bool(use_editing_copy)}
        if photo_id is not None:
            params["photo_id"] = photo_id
        result = self.bridge.call("render_preview", params, tooldefs.COMMAND_TIMEOUTS["render_preview"], True)
        return normalize_lists(result)

    def _take_preview(self, result: Dict[str, Any], cleanup: List[Tuple[str, str]]) -> Tuple[str, bytes, int, int]:
        path = result.get("path")
        if isinstance(path, str) and path:
            cleanup.append((path, "preview"))
        real = files.validate_preview_path(self.config, path)
        data = files.read_preview(real)
        width, height = imaging.jpeg_size(data)
        return real, data, width, height

    def _cleanup(self, cleanup: List[Tuple[str, str]]) -> None:
        for path, kind in cleanup:
            try:
                files.safe_remove(self.config, path, kind)
            except Exception:
                self.logger.warning("cleanup of a temporary file failed kind=%s", kind)
        del cleanup[:]

    def _fit(self, src: str, data: bytes, width: int, height: int, max_edge: int, cap: int,
             cleanup: List[Tuple[str, str]]) -> Tuple[bytes, int, int]:
        if max(width, height) <= max_edge and len(data) <= cap:
            return data, width, height
        for edge, quality in shrink_ladder(max_edge):
            out = files.new_work_path(self.config, "jpg")
            cleanup.append((out, "work"))
            imaging.sips_jpeg(src, out, edge, quality)
            candidate = files.read_work_file(out)
            if len(candidate) <= cap:
                new_width, new_height = imaging.jpeg_size(candidate)
                return candidate, new_width, new_height
        raise ToolError("image_too_large",
                        "The image is still larger than %d bytes at 256 px." % cap,
                        {"max_image_bytes": cap})

    def _get_preview(self, spec: Dict[str, Any], args: Dict[str, Any]) -> List[Dict[str, Any]]:
        files.maybe_sweep(self.config)
        if "photo_ids" in args:
            return self._preview_series(args)
        if "region" in args:
            return self._preview_detail(args)
        return self._preview_single(args)

    def _preview_single(self, args: Dict[str, Any]) -> List[Dict[str, Any]]:
        size = args["size"]
        cleanup = []
        try:
            result = self._render(args.get("photo_id"), args["use_editing_copy"], size, SINGLE_QUALITY)
            path, data, width, height = self._take_preview(result, cleanup)
            data, width, height = self._fit(path, data, width, height, size, self.config.max_image_bytes, cleanup)
            info = self._preview_info(result, width, height, len(data))
            return [text_block(info), image_block(data)]
        finally:
            self._cleanup(cleanup)

    def _preview_info(self, result: Dict[str, Any], width: int, height: int, size_bytes: int) -> Dict[str, Any]:
        method = result.get("method")
        info = {
            "requested_id": result.get("requested_id"),
            "read_from": result.get("read_from"),
            "photo": result.get("photo"),
            "width": width,
            "height": height,
            "bytes": size_bytes,
            "method": method,
            "fallback_reason": result.get("fallback_reason"),
            "settings_changed_during_render": bool(result.get("settings_changed_during_render")),
            "crop": result.get("crop"),
            "region": None,
            "note": THUMBNAIL_NOTE if method == "thumbnail" else None,
        }
        warnings = result.get("warnings")
        if isinstance(warnings, list) and warnings:
            info["warnings"] = warnings
        return info

    def _preview_detail(self, args: Dict[str, Any]) -> List[Dict[str, Any]]:
        size = args["size"]
        region = args["region"]
        largest = max(region["width"], region["height"])
        render_size = max(size, min(DETAIL_MAX_RENDER, int(math.ceil(size / largest))))
        cleanup = []
        try:
            result = self._render(args.get("photo_id"), args["use_editing_copy"], render_size, SINGLE_QUALITY)
            path, data, full_width, full_height = self._take_preview(result, cleanup)
            box = self._crop_box(region, full_width, full_height)
            left, top, crop_width, crop_height = box
            cropped, method = self._crop_jpeg(path, box, full_width, full_height, cleanup)
            src = cropped
            crop_data = files.read_work_file(src)
            final_width, final_height = imaging.jpeg_size(crop_data)
            final, final_width, final_height = self._fit(src, crop_data, final_width, final_height, size,
                                                         self.config.max_image_bytes, cleanup)
            info = self._preview_info(result, final_width, final_height, len(final))
            info["region"] = dict(region)
            info["render_size"] = render_size
            info["crop_method"] = method
            info["source_pixels"] = {"left": left, "top": top, "width": crop_width, "height": crop_height}
            scale = self._detail_scale(result, args, full_width, full_height)
            if scale is not None:
                info["scale"] = scale
            notes = [part for part in (info.get("note"), DETAIL_NOTE) if part]
            info["note"] = " ".join(notes)
            return [text_block(info), image_block(final)]
        finally:
            self._cleanup(cleanup)

    def _crop_box(self, region: Dict[str, Any], width: int, height: int) -> Tuple[int, int, int, int]:
        left = int(math.floor(region["x"] * width))
        top = int(math.floor(region["y"] * height))
        crop_width = max(MIN_CROP_PIXELS, int(round(region["width"] * width)))
        crop_height = max(MIN_CROP_PIXELS, int(round(region["height"] * height)))
        crop_width = min(crop_width, width)
        crop_height = min(crop_height, height)
        left = min(max(0, left), width - crop_width)
        top = min(max(0, top), height - crop_height)
        return left, top, crop_width, crop_height

    def _crop_jpeg(self, path: str, box: Tuple[int, int, int, int], full_width: int, full_height: int,
                   cleanup: List[Tuple[str, str]]) -> Tuple[str, str]:
        left, top, crop_width, crop_height = box
        out = files.new_work_path(self.config, "jpg")
        cleanup.append((out, "work"))
        try:
            imaging.sips_crop(path, out, top, left, crop_height, crop_width)
            got_width, got_height = imaging.jpeg_size(files.read_work_file(out))
            if abs(got_width - crop_width) <= 1 and abs(got_height - crop_height) <= 1:
                return out, "sips"
            self.logger.debug("sips crop gave another size; using the bmp fallback")
        except ToolError as exc:
            self.logger.debug("sips crop failed code=%s; using the bmp fallback", exc.code)
        full_bmp = files.new_work_path(self.config, "bmp")
        cleanup.append((full_bmp, "work"))
        imaging.sips_to_bmp(path, full_bmp, None)
        image = imaging.parse_bmp(files.read_work_file(full_bmp))
        if image.width != full_width or image.height != full_height:
            left, top, crop_width, crop_height = self._scale_box(box, full_width, full_height, image.width, image.height)
        piece = imaging.crop_bmp(image, left, top, crop_width, crop_height)
        crop_bmp_path = files.new_work_path(self.config, "bmp")
        cleanup.append((crop_bmp_path, "work"))
        imaging.write_bmp(piece, crop_bmp_path, self.config.work_dir)
        crop_jpg = files.new_work_path(self.config, "jpg")
        cleanup.append((crop_jpg, "work"))
        imaging.sips_jpeg(crop_bmp_path, crop_jpg, max(crop_width, crop_height), 90)
        return crop_jpg, "bmp"

    def _scale_box(self, box: Tuple[int, int, int, int], width: int, height: int, new_width: int,
                   new_height: int) -> Tuple[int, int, int, int]:
        left, top, crop_width, crop_height = box
        scale_x = float(new_width) / width
        scale_y = float(new_height) / height
        crop_width = max(1, min(new_width, int(round(crop_width * scale_x))))
        crop_height = max(1, min(new_height, int(round(crop_height * scale_y))))
        left = min(max(0, int(math.floor(left * scale_x))), new_width - crop_width)
        top = min(max(0, int(math.floor(top * scale_y))), new_height - crop_height)
        return left, top, crop_width, crop_height

    def _detail_scale(self, result: Dict[str, Any], args: Dict[str, Any], width: int, height: int) -> Optional[str]:
        photo = result.get("photo")
        photo_key = photo.get("id") if isinstance(photo, dict) else None
        if not isinstance(photo_key, int) or isinstance(photo_key, bool):
            return None
        params = {
            "photo_ids": [photo_key],
            "use_editing_copy": False,
            "include_all": False,
            "include_capture": True,
            "include_masks": False,
        }
        try:
            settings = self.bridge.call("get_develop_settings", params,
                                        tooldefs.COMMAND_TIMEOUTS["get_develop_settings"], True)
        except ToolError as exc:
            self.logger.debug("detail crop scale skipped code=%s", exc.code)
            return None
        photos = settings.get("photos")
        if not isinstance(photos, list) or not photos or not isinstance(photos[0], dict):
            return None
        capture = photos[0].get("capture")
        if not isinstance(capture, dict):
            return None
        dims = capture.get("cropped_dimensions")
        if not isinstance(dims, dict):
            dims = capture.get("dimensions")
        if not isinstance(dims, dict):
            return None
        full_long = max(dims.get("width") or 0, dims.get("height") or 0)
        if not isinstance(full_long, (int, float)) or full_long <= 0:
            return None
        percent = int(round(100.0 * max(width, height) / full_long))
        return "about %d%% of the full-resolution file" % percent

    def _preview_series(self, args: Dict[str, Any]) -> List[Dict[str, Any]]:
        ids = args["photo_ids"]
        size = args["size"]
        cap = self.config.max_image_bytes // len(ids)
        photos = []
        errors = []
        images = []
        for photo_key in ids:
            cleanup = []
            try:
                result = self._render(photo_key, args["use_editing_copy"], size, SERIES_QUALITY)
                path, data, width, height = self._take_preview(result, cleanup)
                data, width, height = self._fit(path, data, width, height, size, cap, cleanup)
                photos.append({
                    "requested_id": result.get("requested_id", photo_key),
                    "read_from": result.get("read_from"),
                    "photo": result.get("photo"),
                    "width": width,
                    "height": height,
                    "method": result.get("method"),
                    "settings_changed_during_render": bool(result.get("settings_changed_during_render")),
                })
                images.append(image_block(data))
            except ToolError as exc:
                if exc.code in ABORT_CODES:
                    raise
                errors.append(_photo_error(photo_key, exc))
            except Exception:
                self.logger.exception("series preview failed")
                errors.append({"requested_id": photo_key, "code": "internal",
                               "message": "Unexpected server error; see server.log."})
            finally:
                self._cleanup(cleanup)
        return [text_block({"photos": photos, "errors": errors, "note": SERIES_NOTE})] + images

    def _stats_ids(self, args: Dict[str, Any]) -> List[Any]:
        if "photo_ids" in args:
            return list(args["photo_ids"])
        selection = normalize_lists(self.bridge.call("get_selection", {"limit": 11},
                                                     tooldefs.COMMAND_TIMEOUTS["get_selection"], True))
        count = selection.get("count")
        rows = selection.get("photos") or []
        if not isinstance(count, int) or isinstance(count, bool):
            count = len(rows)
        if count == 0 or not rows:
            raise ToolError("no_selection", "Nothing is selected in Lightroom.")
        if count > 10:
            raise ToolError("too_many_photos", "lr_get_photo_stats takes at most 10 photos; %d are selected." % count,
                            {"max": 10, "count": count})
        ids = []
        for row in rows:
            if isinstance(row, dict) and isinstance(row.get("id"), int) and not isinstance(row.get("id"), bool):
                ids.append(row["id"])
        if not ids:
            raise ToolError("no_selection", "Nothing is selected in Lightroom.")
        return ids

    def _get_photo_stats(self, spec: Dict[str, Any], args: Dict[str, Any]) -> List[Dict[str, Any]]:
        size = args["size"]
        ids = self._stats_ids(args)
        files.maybe_sweep(self.config)
        photos = []
        errors = []
        for photo_key in ids:
            cleanup = []
            try:
                result = self._render(photo_key, args["use_editing_copy"], size, STATS_QUALITY)
                path, _data, width, height = self._take_preview(result, cleanup)
                bmp = files.new_work_path(self.config, "bmp")
                cleanup.append((bmp, "work"))
                imaging.sips_to_bmp(path, bmp, size if max(width, height) > size else None)
                image = imaging.parse_bmp(files.read_work_file(bmp))
                stats = imaging.compute_stats(image)
                photos.append({
                    "requested_id": result.get("requested_id", photo_key),
                    "read_from": result.get("read_from"),
                    "photo": result.get("photo"),
                    "method": result.get("method"),
                    "stats": stats,
                })
            except ToolError as exc:
                if exc.code in ABORT_CODES:
                    raise
                errors.append(_photo_error(photo_key, exc))
            except Exception:
                self.logger.exception("photo stats failed")
                errors.append({"requested_id": photo_key, "code": "internal",
                               "message": "Unexpected server error; see server.log."})
            finally:
                self._cleanup(cleanup)
        return [text_block({"photos": photos, "errors": errors})]
