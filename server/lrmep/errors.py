from typing import Any, Dict, Optional

MAX_MESSAGE = 500

NOT_CONNECTED_HINT = (
    "Start Lightroom Classic with the plug-in enabled, then check "
    "File > Plug-in Extras > Lightroom MCP Editing Plus: Status."
)
LOCK_HELD_HINT = (
    "Another MCP client session holds the Lightroom connection. "
    "Close that session or wait for it to finish."
)
PEER_HINT = (
    "Another program may be using the plug-in ports, or the plug-in is older than this server. "
    "Do not trust anything that came from that connection. Update the plug-in or change the ports, then try again."
)
HMAC_HINT = (
    "This Lightroom build did not let the plug-in compute its proof with LrDigest.HMAC. "
    "Nothing was sent to it. Report it with the lines from plugin.log."
)

HINTS = {
    "not_connected": NOT_CONNECTED_HINT,
    "result_unknown": "Check the current state with lr_get_develop_settings before repeating a write.",
    "plugin_timeout": (
        "Lightroom may be busy or showing a dialog. Look at the Lightroom window and click OK "
        "if a dialog is open, then check the current state with lr_get_develop_settings "
        "before repeating a write."
    ),
    "write_rejected": (
        "Lightroom rejected the change, often because an AI job is still running on the photo. "
        "Wait with lr_get_ai_status, then try again."
    ),
    "capability_missing": (
        "This Lightroom build or a plug-in setting does not allow this; "
        "see lr_status capabilities and settings."
    ),
}


def _one_line(text: Any) -> str:
    value = str(text).replace("\r\n", " ").replace("\n", " ").replace("\r", " ")
    if len(value) > MAX_MESSAGE:
        value = value[:MAX_MESSAGE]
    return value


class ToolError(Exception):
    def __init__(self, code: str, message: str, details: Optional[Dict[str, Any]] = None) -> None:
        self.code = str(code)
        self.message = _one_line(message)
        self.details = details if isinstance(details, dict) else None
        super().__init__(self.message)

    def as_dict(self) -> Dict[str, Any]:
        return {"code": self.code, "message": self.message, "details": self.details}


def hint_for(code: str, details: Optional[Dict[str, Any]] = None) -> Optional[str]:
    reason = details.get("reason") if isinstance(details, dict) else None
    if code == "not_connected" and reason == "client_lock_held":
        return LOCK_HELD_HINT
    if code == "not_connected" and reason == "peer_not_verified":
        return PEER_HINT
    if code == "not_connected" and reason == "capability_missing":
        return HMAC_HINT
    return HINTS.get(code)
