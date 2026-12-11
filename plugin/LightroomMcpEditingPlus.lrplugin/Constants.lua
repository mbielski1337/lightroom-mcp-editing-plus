local LrPathUtils = import "LrPathUtils"

local C = {}

C.PLUGIN_NAME = "Lightroom MCP Editing Plus"
C.TOOLKIT_ID = "local.lightroom-mcp-editing-plus"
C.VERSION = { major = 1, minor = 0, revision = 0, display = "1.0.0" }
C.PROTOCOL = 1

C.SAFE_COPY_NAME = "editing-plus"
C.SNAPSHOT_PREFIX = "editing-plus before "
C.ROLLBACK_PREFIX = "editing-plus rollback "
C.RESERVED_PREFIX = "editing-plus "

C.MAX_INBOUND_LINE = 262144
C.MAX_QUEUE = 16
C.LOG_CAP = 262144
C.MAX_MESSAGE = 500

C.DEFAULT_REQUEST_PORT = 52731
C.DEFAULT_RESPONSE_PORT = 52732

C.GATE_TIMEOUT = 20

local home = LrPathUtils.getStandardFilePath("home")
C.DATA_DIR = LrPathUtils.child(home, ".lightroom-mcp-editing-plus")
C.PREVIEW_DIR = LrPathUtils.child(C.DATA_DIR, "previews")
C.TOKEN_PATH = LrPathUtils.child(C.DATA_DIR, "token")
C.LOG_PATH = LrPathUtils.child(C.DATA_DIR, "plugin.log")
C.LOG_ROTATED_PATH = LrPathUtils.child(C.DATA_DIR, "plugin.log.1")

C.LIMITS = {
    get_selection = 500,
    find_photos = 500,
    list_collections = 2000,
    get_develop_settings = 50,
    list_presets = 1000,
    list_snapshots = 1,
    get_ai_status = 20,
    render_preview = 1,
    show_in_develop = 1,
    set_develop_settings = 50,
    apply_preset = 50,
    apply_preset_ai_update = 10,
    copy_settings = 50,
    auto_tone = 10,
    auto_white_balance = 10,
    set_point_color = 5,
    create_mask = 5,
    add_gradient_mask = 5,
    apply_denoise = 10,
    set_enhance = 10,
    set_reflection_removal = 5,
    set_lens_blur = 5,
    update_process_version = 20,
    set_crop_aspect = 20,
    rotate = 20,
    create_snapshot = 50,
    restore_snapshot = 1,
    build_smart_previews = 200,
    get_photo_stats = 10,
    get_preview_series = 6,
}

C.MIN_SECONDS = {
    set_develop_settings = 5,
    apply_preset = 5,
    apply_preset_ai_update = 30,
    copy_settings = 5,
    auto_tone = 15,
    auto_white_balance = 15,
    set_point_color = 20,
    create_mask = 90,
    add_gradient_mask = 90,
    apply_denoise = 40,
    apply_denoise_ai_update = 100,
    set_enhance = 40,
    set_reflection_removal = 100,
    set_lens_blur = 60,
    update_process_version = 15,
    set_crop_aspect = 10,
    rotate = 10,
    create_snapshot = 3,
}

C.BUDGETS = {
    render_preview = 90,
    show_in_develop = 30,
    set_develop_settings = 120,
    apply_preset = 120,
    copy_settings = 120,
    auto_tone = 180,
    auto_white_balance = 180,
    set_point_color = 180,
    create_mask = 400,
    add_gradient_mask = 240,
    apply_denoise = 270,
    set_enhance = 270,
    set_reflection_removal = 270,
    set_lens_blur = 270,
    update_process_version = 240,
    set_crop_aspect = 120,
    rotate = 120,
    create_snapshot = 60,
    restore_snapshot = 45,
    build_smart_previews = 600,
}

C.HARD_MARGIN = {
    create_mask = 50,
    add_gradient_mask = 30,
}

C.MASK_RESERVE = 75
C.MASK_CREATE_NEEDS = 50
C.MASK_KEY_SECONDS = 6
C.MASK_SAVE_SECONDS = 9

C.HELLO_PREFIX = "lrmep-hello|"

C.AI_TOOL_MESSAGE = "Lightroom computes this in the background (see the Activity Center). Use lr_get_ai_status with wait_seconds to wait until the photos are free again, then look at a preview."

return C
