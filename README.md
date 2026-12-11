# lightroom-mcp-editing-plus

## 1. What it is

A small MCP server plus a Lightroom Classic plug-in that let Claude Code read and edit photos in your open Lightroom Classic catalog. It works with Lightroom Classic only, and everything stays on your Mac: the two parts talk over localhost sockets protected by a random token, and neither part makes network calls. Before the server sends the token, the plug-in has to prove it knows it, so another program sitting on the same ports gets nothing. One caveat: Lightroom's own AI features (AI masks, Denoise and friends) may download models from Adobe the first time you use them, see [AI tools](#12-ai-tools).

We built it for editing. It cannot delete photos, files, collections, snapshots or masks (see [Deletion policy](#10-deletion-policy)).

## 2. Requirements

- macOS.
- Adobe Lightroom Classic 16.0.1 (Camera Raw 19.0.1). Older versions are not supported; the plug-in is built against SDK 16.0.
- The system `python3` at `/usr/bin/python3`, version 3.9 or newer. On a fresh Mac the first call to it asks to install the Xcode Command Line Tools; accept once. Only the standard library is used, so there is nothing to `pip install`, and no Node, Homebrew or other runtime is needed.
- `/usr/bin/sips`, which ships with macOS. Previews and photo statistics use it.
- An MCP client that can start a local server over stdio. All tests were done with Claude Code; other clients should work too, see [Other MCP clients](#other-mcp-clients).

The plug-in needs nothing beyond Lightroom itself. Some AI features (AI masks, Denoise, Lens Blur) may make Lightroom download its models from Adobe the first time.

## 3. Install the plug-in

1. Copy the folder `plugin/LightroomMcpEditingPlus.lrplugin` to a place where it can stay. Lightroom remembers the path, so do not move it later.
2. In Lightroom open File > Plug-in Manager, click Add, pick the `LightroomMcpEditingPlus.lrplugin` folder and make sure the plug-in is enabled.
3. Restart Lightroom once.
4. The plug-in starts its server when the Lightroom window is activated for the first time after launch. Check it with File > Plug-in Extras > Lightroom MCP Editing Plus: Status.

After an update that adds new files to the plug-in, restart Lightroom. "Reload Plug-in" in the Plug-in Manager does not pick up files that were not there before.

## 4. Connect Claude Code

With the command line:

```
claude mcp add lightroom-editing-plus -- /usr/bin/python3 /ABSOLUTE/PATH/lightroom-mcp-editing-plus/server/lrmep_server.py
```

Or with a `.mcp.json` file in your project:

```json
{
  "mcpServers": {
    "lightroom-editing-plus": {
      "command": "/usr/bin/python3",
      "args": ["/ABSOLUTE/PATH/lightroom-mcp-editing-plus/server/lrmep_server.py"],
      "env": {}
    }
  }
}
```

Replace `/ABSOLUTE/PATH/` with the real location of this repository. Then ask Claude for the Lightroom status: `lr_status` should say `connected: true`. If it does not, it tells you why.

### Other MCP clients

Nothing in the server is tied to Claude Code. It is a plain MCP server over stdio (protocol versions 2024-11-05, 2025-03-26 and 2025-06-18), so any client that can start a local command should work: give it `/usr/bin/python3` as the command and the path to `server/lrmep_server.py` as the only argument. Clients that use the `mcpServers` JSON shape above (for example Claude Desktop or Cursor) take the same block in their own config file. We tested only with Claude Code, so if another client behaves differently, please open an issue.

The tool descriptions and the server's instructions are written for any model, not only Claude, but how well a model uses them depends on that model.

On every new connection the server first sends a random challenge (`hello`) without the token. The plug-in answers with an HMAC-SHA256 of the challenge, keyed with the token. Only when that proof checks out does the server send requests with the token. If something else answers on the ports, or the plug-in is older than the server, `lr_status` says `not_connected` with reason `peer_not_verified`, and nothing from that connection is trusted. Update the plug-in or change the ports on both sides. If the plug-in itself answers that it cannot make the proof because `LrDigest.HMAC` is missing in your Lightroom build, the reason is `capability_missing` (with `LrDigest.HMAC` in `functions`) instead, and the token is not sent either. A plug-in that is just stopping gives reason `shutting_down`.

The server connects to 127.0.0.1 only. Lightroom Classic 16.0.1 listens on IPv4 only (checked with `lsof`), so there is no fallback to ::1. That closes the old gap where another program listening on ::1 with the same ports could sit between the server and the plug-in. The proof still shows only that the real plug-in answered, so treat a `peer_not_verified` you cannot explain as a reason to look at what else runs on the Mac. If a later Lightroom build listens on ::1 only, `lr_status` says `not_connected`; report it.

## 5. Safe copy mode

Safe copy mode is **off by default**. With it off, tools write to the photo you name (the master, or a virtual copy if you name one), and the only way back is the daily snapshot "editing-plus before <date>" (section 9), which also undoes everything else done to that photo that day. Back up your catalog before you work on photos you care about.

To turn it on: File > Plug-in Manager > Lightroom MCP Editing Plus, and tick "Safe copy mode: edit a virtual copy named "editing-plus" instead of the original". That checkbox is the single switch, and the change applies to the next command, no restart needed. If you installed an earlier version, Lightroom keeps your old setting, so check the box once; `lr_status` shows the current value in `safe_copy_mode`.

While it is on, no edit touches your original photo. The first time a tool edits a master, the plug-in creates a virtual copy named `editing-plus` and writes to that copy. Every later edit of the same master goes to the same copy; we do not make a new copy per call. Each write result tells you which photo was actually edited and whether the copy was created just now.

A few details:

- Every photo of a master group maps to one editing copy. If you point a tool at the master, at the `editing-plus` copy or at one of your own virtual copies, the edit lands on the `editing-plus` copy of that master. Your own virtual copies are never edited in this mode.
- If several `editing-plus` copies exist (for example you duplicated one by hand), the oldest one is used and the result says so.
- Read tools follow the copy too: settings, previews, statistics and snapshots come from the `editing-plus` copy when it exists. Pass `use_editing_copy: false` to read the original.
- Masks are made on the `editing-plus` copy as well, never on the master.
- Safe copy mode never removes virtual copies, including the ones it created. It also never renames or edits any other virtual copy.
- Lightroom makes the copy from the current selection. If you click in the grid while a tool is making a copy, Lightroom can make more than one. The tool then stops for that photo with `safe_copy_failed`, and the message (and `plugin.log`) lists the ids of every copy that was made. Nothing is removed for you, so look at those copies and remove the extras by hand if you do not want them.

Untick the same checkbox to go back to editing the originals.

## 6. Settings

### Plug-in preferences

All of them live in File > Plug-in Manager > Lightroom MCP Editing Plus. Behaviour settings apply to the next command. Port changes need "Restart server". If the old server loop is still busy with a command, the status shows "Restart pending" and the server starts again with the new settings as soon as that loop has stopped.

| Preference | Default | What it does |
|---|---|---|
| `safeCopyMode` | off | The safe copy switch (section 5). |
| `developWriteMode` | `catalog` | How `lr_set_develop_settings` writes. "Catalog (default)" writes to the catalog; "Live sliders in Develop" moves the Develop sliders (section 11). |
| `revealEditedPhoto` | on | After an edit of exactly one photo, while you are in Develop, that photo becomes the active one so you see the result. |
| `previewMethod` | `export` | First method for previews: "Export render (default)" or "Cached thumbnail". The other one is the fallback. |
| `maskGeometryWrites` | on | Allows the experimental placement of linear and radial gradient masks (section 13). Off: `lr_add_gradient_mask` refuses. |
| `showBezel` | on | Shows a short message in Lightroom after each edit. |
| `autoStart` | on | Starts the socket server when Lightroom starts. |
| `logLevel` | `info` | `info` or `debug` for `plugin.log`. |
| `requestPort` | `52731` | Port where the plug-in receives requests. |
| `responsePort` | `52732` | Port where the plug-in sends answers. |

### Server environment variables

Set them in the `env` block of your MCP config. You normally need none of them.

| Variable | Default | What it does |
|---|---|---|
| `LRMEP_REQUEST_PORT` | `52731` | Must equal the plug-in's request port. |
| `LRMEP_RESPONSE_PORT` | `52732` | Must equal the plug-in's response port, and must differ from the request port. |
| `LRMEP_DATA_DIR` | `~/.lightroom-mcp-editing-plus` | For tests only. The plug-in always uses the default folder. It must be a real folder (not a symbolic link) owned by you. The server sets permissions 700 only on folders it creates itself; an existing folder with other permissions is refused, so run `chmod 700` on it yourself if it really is meant for this tool. The plug-in sets 700 on `previews/` at start and again whenever it has to recreate that folder. |
| `LRMEP_MAX_IMAGE_BYTES` | `3000000` | Largest JPEG size in one image answer (200000 to 4500000). |
| `LRMEP_LOG_LEVEL` | `info` | `debug`, `info` or `warn` for `server.log`. |

Ports must match on both sides. If you change them in the Plug-in Manager, change them in the MCP config too. An invalid value makes the server print one line to stderr and stop.

One MCP client session at a time: the plug-in serves a single client. If a second Claude Code window (or another client) starts the server while the first one is connected, its tools answer that another MCP client session is connected. Close the first one, or wait until it is idle. The first server also lets go of the connection when its link to the plug-in drops (for example when you quit Lightroom), so the second window can connect after that without closing the first.

## 7. Tools

Twenty-nine tools. Most edit tools take `photo_ids`; leave it out and they use the current selection. Tools that work on one photo take `photo_id` and default to the active photo.

### Read tools

| Tool | What it does |
|---|---|
| `lr_status` | Connection check: Lightroom version, open catalog, safe copy mode, write mode, preview method and the SDK features this build offers. Call it first. |
| `lr_get_selection` | Lists selected photos, active one first, with the id of each photo's `editing-plus` copy when it exists. |
| `lr_find_photos` | Finds photos by file name, collection or folder, and filters by ISO, camera, lens, capture dates, edited or not, file type, colour or B&W, cropped and orientation. |
| `lr_list_collections` | Lists collections with their full path and whether they are smart collections. |
| `lr_get_develop_settings` | Reads develop settings of up to 50 photos, with white balance scale, process version, crop, Lens Blur state, capture info and a mask summary. |
| `lr_list_presets` | Lists develop presets with uuid, name and folder. |
| `lr_get_preview` | Renders a JPEG with the current settings. Also does detail crops and small previews of a series. |
| `lr_get_photo_stats` | Measures rendered previews: histogram, clipping, channel means, a white balance hint and 3 x 3 zones. |
| `lr_get_ai_status` | Tells whether photos are still busy with a background AI job and can wait up to 60 s until they are free. |
| `lr_list_snapshots` | Lists develop snapshots of one photo, including our automatic ones. |

### Edit tools

| Tool | What it does |
|---|---|
| `lr_set_develop_settings` | Sets develop sliders to absolute values on up to 50 photos. Only whitelisted keys, only the keys you pass. |
| `lr_apply_preset` | Applies a develop preset by uuid or exact name, with optional amount, a dry run and the AI update for adaptive presets. |
| `lr_copy_settings` | Copies chosen setting groups from one photo to up to 50 others, with a dry run. |
| `lr_create_snapshot` | Creates a named snapshot as a manual rollback point. Never overwrites an existing one. |
| `lr_restore_snapshot` | Restores a snapshot on one photo by id or exact name. Lightroom 16.0.1 gives snapshot ids as 36-character UUIDs, for example `716771CD-C9E8-4656-95D1-9F9516F1C180`. |

### AI and Develop tools

| Tool | What it does |
|---|---|
| `lr_auto_tone` | Runs Lightroom's Auto Tone and reports which sliders it moved. |
| `lr_auto_white_balance` | Runs Lightroom's computed Auto White Balance and reports the new Temperature and Tint. |
| `lr_apply_denoise` | Applies AI Denoise with an amount from 1 to 100. |
| `lr_set_enhance` | Turns Raw Details and Super Resolution on or off. |
| `lr_set_reflection_removal` | Turns AI Reflection Removal on or off, with amount and quality. |
| `lr_set_lens_blur` | Sets AI Lens Blur: on or off, amount, cat eye, highlights boost, bokeh shape and an experimental focal range. |
| `lr_update_process_version` | Moves photos to the current process version so the other tools can work on them. |
| `lr_set_point_color` | Adds or changes a global Point Color swatch. |

### Mask tools

| Tool | What it does |
|---|---|
| `lr_create_mask` | Creates a new AI mask (subject, sky, background, people, landscape), optionally combined or inverted, and sets its local sliders. |
| `lr_add_gradient_mask` | Experimental: places a linear or radial gradient by coordinates and sets its local sliders. |

### Library tools

| Tool | What it does |
|---|---|
| `lr_set_crop_aspect` | Sets a crop aspect ratio (original, as shot, common ratios or custom) and lets Lightroom fit the crop. |
| `lr_rotate` | Rotates photos 90 degrees left or right. |
| `lr_build_smart_previews` | Builds Smart Previews for up to 200 photos, with a per-photo result. Changes no settings. |

### View tools

| Tool | What it does |
|---|---|
| `lr_show_in_develop` | Shows one photo in Develop as loupe, before/after or before only, optionally with the clipping overlay. Changes no settings. |

## 8. SDK extras and additional editing features

Beyond the basic read and edit tools we added a set of features that the Lightroom SDK supports. All of them are about editing, and none of them deletes anything.

### SDK extras

| Feature | Where | Short description |
|---|---|---|
| AI job status | `lr_get_ai_status` | Says whether a photo is locked by a background AI job, whether its file is online, and shows Lightroom's AI Edit Status list. Can wait up to 60 s until photos are free. |
| Busy photo check | every write tool | Photos locked by a running AI job are skipped with reason `busy` instead of being written half way. |
| AI update flag after presets | `lr_apply_preset` (`ai_needs_update`) | Tells you when a preset left AI-based settings that need an update, so you can press Update in Lightroom. |
| Panel reveal in live mode | `lr_set_develop_settings` | In live mode the Develop panel of the first changed slider scrolls into view. |
| Copy settings | `lr_copy_settings` | Copy and paste of chosen setting groups from one photo to many. It carries settings our whitelist does not cover, such as lens profile details, Point Color and HDR. The process version of the targets is always kept. |
| Crop aspect | `lr_set_crop_aspect` | Quick formats like 4:5 or 16:9 without placing crop coordinates by hand. |
| Smart Previews | `lr_build_smart_previews` | Editing keeps working when the photos' drive is disconnected. |
| Safer preview fallback | `lr_get_preview`, `lr_get_photo_stats` | Photos with outdated AI settings are rendered from the thumbnail first, so Lightroom's blocking AI update dialog does not stall the preview. The cost: such a preview is small (`method: "thumbnail"`), and a `region` crop of it can be only about 200 to 400 px. Update the AI settings first if you need a sharp detail crop. |

### Additional editing features

| Feature | Where | Short description |
|---|---|---|
| Auto Tone | `lr_auto_tone` | Lightroom's own Auto Tone. |
| Raw Details and Super Resolution | `lr_set_enhance` | The two Enhance options, applied in the Develop module (see section 12 about "in place"). |
| AI Reflection Removal | `lr_set_reflection_removal` | On or off, amount and quality. |
| AI Lens Blur | `lr_set_lens_blur` | Amount, cat eye, highlights boost and bokeh shape. |
| Process version update | `lr_update_process_version` | Brings old photos to Version 6. |
| Rotate | `lr_rotate` | 90 degrees left or right. |
| Wider slider whitelist | `lr_set_develop_settings` | Point curves, B&W mix, Color Grading, Lens Corrections, manual Transform with Upright modes, straighten angle, vignette style, Glow, Calibration and profile amount. |

### Extras on top

| Feature | Where | Short description |
|---|---|---|
| Capture data search | `lr_find_photos` | Search by ISO range, camera, lens, capture date range, edited or not, file type, colour or B&W, cropped and orientation. |
| Computed Auto White Balance | `lr_auto_white_balance` | Same as the Auto button in Develop. |
| Bezel message | every write | A short on-screen message in Lightroom after each edit, so you see what Claude just did. Switch it off with `showBezel`. |
| Progress bar with Cancel | batch writes, AI tools, Smart Previews | Lightroom's progress bar shows "Photo i of N". Cancel stops before the next photo, never in the middle of one, and the result lists what was not done. |
| Before/after view | `lr_show_in_develop` | Loupe, before/after side by side or top and bottom, before only, and the clipping overlay. |
| Capture info | `lr_get_develop_settings` (`include_capture`) | ISO, shutter, aperture, focal length, lens, camera, exposure bias, flash, capture time and pixel size. Never GPS or location. |
| Panels open by themselves in live mode | `lr_set_develop_settings` | The panel being changed opens on its own. |
| Per-photo Smart Preview results | `lr_build_smart_previews` | Created, already there, failed or not attempted, per photo, with Cancel. |
| Refine Saturation | `lr_set_develop_settings` | The Tone Curve "Refine Saturation" slider (`CurveRefineSaturation`). |
| Dry runs | `lr_apply_preset`, `lr_copy_settings` | See what a preset or a settings copy would change before writing anything. |
| Detail crop | `lr_get_preview` (`region`) | A close-up from a larger render, to judge noise and sharpening. |
| Series previews | `lr_get_preview` (`photo_ids`) | Small previews of 2 to 6 photos in one answer, to check a series for consistency. |
| Zone statistics | `lr_get_photo_stats` | A 3 x 3 grid of brightness, colourfulness and clipping, so it is clear where a bright sky or a dark corner sits. |
| Point Color | `lr_set_point_color` | Global Point Color swatches from numbers, for example to calm a skin tone. |
| Lens Blur focal range | `lr_set_lens_blur` (`focal_range`) | What stays sharp, on Lightroom's 0 to 100 depth scale. Experimental. |
| Mask summary | `lr_get_develop_settings` (`include_masks`) | How many masks a photo has, which kinds, and whether AI masks are still computing. Read only. |

### Masks and adaptive presets

| Feature | Where | Short description |
|---|---|---|
| AI masks | `lr_create_mask` | Subject, sky, background, people (all) and landscape masks, combined with add, subtract or intersect, optionally inverted, with local sliders. |
| Gradients by coordinates | `lr_add_gradient_mask` | Linear and radial gradients placed by numbers. Experimental. |
| Adaptive and AI presets | `lr_apply_preset` (`update_ai_settings`) | Person parts such as eyes, skin, teeth or hair through Lightroom's adaptive presets, with the AI update. |

## 9. How edits stay safe

**Whitelist.** `lr_set_develop_settings` accepts a fixed list of 126 develop keys. An unknown key rejects the whole call and nothing is written. Only the keys you pass are written; we never write a key you did not ask for and never fill in a zero for a missing value. Out-of-range values are clamped (and integers rounded), and the result lists each adjustment.

**Diff after every write.** Each write reads the settings before and after and returns, per photo:

- `changes`: requested keys, `before -> after`.
- `side_effects`: changes Lightroom makes by design (for example Temperature moving when you change the white balance mode).
- `unexpected_changes`: anything else that changed. If this list is not empty, take a look.
- `not_applied`: requested values that did not land.

Photos that are busy with an AI job, on a very old process version, or offline (for tools that need the original) are skipped with a reason instead of being half written.

**Snapshots.** In plain words:

- The first edit of a photo on a given day saves a develop snapshot named `editing-plus before <date>`, for example `editing-plus before 2026-12-10`. Later edits of that photo on the same day reuse it. So restoring it puts the photo back to how it was before the first edit of that day, which undoes the whole day on that photo, not just the last step.
- If you may want to undo one step on its own, make your own snapshot first with `lr_create_snapshot` (or ask Claude to). Names starting with `editing-plus ` are reserved for the automatic ones.
- The mask tools also save `editing-plus rollback <time>` snapshots right before a mask change. When the daily snapshot was made by the same call, no extra snapshot is made and the daily one is the rollback point (the result names it in `rollback_snapshot`). A failed step goes back to that point only once a mask change has actually started; an error before that leaves the photo alone. `lr_apply_preset` does the same on a photo that already has masks, when the preset carries masks, when its contents cannot be read, or when `update_ai_settings` is on.
- We never delete snapshots. The automatic ones stay in the Snapshots panel; remove them by hand if they bother you.
- Restore with `lr_restore_snapshot`. If today's automatic snapshot already exists, a restore does not make a new one, so call `lr_create_snapshot` first when you want to keep the current state.

There is no undo tool, and we do not promise that Lightroom's Edit > Undo can step back over our edits. Snapshots are the way back.

**Tools that open Develop or change the selection.** Some SDK calls only work on the active photo in the Develop module, so these tools switch there and change the selection while they work:

| Opens Develop | Changes the selection while working |
|---|---|
| `lr_auto_tone`, `lr_auto_white_balance`, `lr_apply_denoise`, `lr_set_enhance`, `lr_set_reflection_removal`, `lr_set_lens_blur`, `lr_update_process_version`, `lr_set_point_color`, `lr_create_mask`, `lr_add_gradient_mask`, `lr_show_in_develop`; `lr_set_develop_settings` only for Glow, ProfileAmount or live mode; `lr_restore_snapshot` only as a fallback when the plain restore did not take | all tools in the left column, plus `lr_copy_settings`, `lr_set_crop_aspect` and `lr_rotate`; `lr_set_develop_settings`, `lr_apply_preset` and `lr_create_snapshot` only when they create an `editing-plus` copy |

The selection and view are put back afterwards. Two exceptions: after an edit of exactly one photo while you are in Develop, that photo stays active (the `revealEditedPhoto` setting), and `lr_show_in_develop` leaves the photo on screen on purpose.

**Our advice:** before you use this on real work, run the checklist in section 17 on a copy of your catalog.

## 10. Deletion policy

1. This server cannot delete photos. It cannot remove photos from the Lightroom catalog and it cannot delete files from disk. If you are asked to do either, say so plainly and do not try a workaround: no exporting over original files, no resetting settings as a stand-in for deleting, no removing virtual copies, nothing else.
2. "Remove from catalog" and "delete from disk" are different things and must never be mixed up. Removing from the catalog takes the photo's entry out of Lightroom and leaves the file on disk. Deleting from disk removes the file itself.
3. Safe copy mode creates virtual copies named "editing-plus" and never removes them, including the ones it created.
4. If deletion is ever added in a future version, it needs: a separate tool for each mode (remove from catalog, delete from disk); a preview list first (file names, count, master or virtual copy, paths); an explicit user confirmation that names the mode; deletion from disk only to the macOS Trash, never permanent; a maximum count per call; and a log entry for every deletion.

Masks, snapshots and virtual copies are never deleted either.

## 11. Develop write mode and seeing changes live

`lr_set_develop_settings` has two ways to write, chosen in the Plug-in Manager:

- **Catalog (default).** Values go straight into the catalog. This is fast and works without opening Develop. If the edited photo is the active one in Develop, Lightroom should refresh the sliders.
- **Live sliders in Develop.** The photo is opened in Develop and the sliders are moved through Lightroom's Develop controls, so you watch them change. The panel being changed opens and scrolls into view. Changing Texture this way can make Lightroom update the photo's process version; the result warns you when that happens.

Glow keys and `ProfileAmount` are always written through Develop, in both modes, because Lightroom only offers them there.

With `revealEditedPhoto` on, an edit of a single photo while you are in Develop makes that photo the active one, so the change is in front of you.

If Develop does not show a change that the write result reports: render it with `lr_get_preview`, which uses the saved settings. If the sliders keep lagging, switch "Develop write mode" to "Live sliders in Develop".

For a quick look at the effect, ask for `lr_show_in_develop`. It shows the photo as before/after side by side (or top and bottom, loupe or before only), and `show_clipping: true` toggles Lightroom's clipping overlay. Lightroom has no way to read whether the overlay is on, so a second call turns it off again; the result says `clipping_toggled` and warns about this. It changes no settings, but it leaves the selection on that photo.

## 12. AI tools

AI Denoise, Raw Details, Super Resolution, Reflection Removal and Lens Blur go through Lightroom's Develop panels, one photo at a time. They work in place: Lightroom stores the result in the photo's develop settings and computes it in the background (you can watch it in the Activity Center). That means a preview right after the call may show the old state. Call `lr_get_ai_status` with `wait_seconds` until the photos are free, then look at a preview.

A word on privacy. The plug-in and the server never go online. Lightroom itself may, though: the first time you use an AI feature (AI masks such as people or landscape, Denoise, Lens Blur and so on), Lightroom can download its models from Adobe, and that can happen before our check for "needs the internet" runs. If you want Lightroom fully offline, use these features once by hand first, or block Lightroom's network access yourself.

Denoise, Enhance, Reflection Removal and Lens Blur need the original file to be online; an offline photo is skipped with reason `file_offline`. Photos on a very old process version are skipped before Develop opens them.

Each result reports how the change was confirmed: `settings_changed` (the saved settings changed), `filter_present` (Lightroom lists the filter) or `panel_only` (the panel shows it but the saved settings did not change yet; check the photo before relying on it).

Notes per tool:

- **Denoise** works on raw files. Where Lightroom does not offer it (for example JPEG), the photo is skipped with Lightroom's reason. Denoise sets Luminance and Color noise reduction to 0 by itself. On a photo with AI masks, Lightroom then wants an AI update: pass `update_ai_settings: true` and the plug-in runs it right after Denoise, with the same mask check as presets (section 14). A fresh rollback point is taken after Denoise, so if the check fails only the AI update is undone and the result says `partial` with `masks_changed`.
- **has_denoise** in `lr_get_develop_settings` and `lr_get_ai_status` is `true` or `false` only when Denoise can be told apart from Raw Details and Reflection Removal, which show up in the same Enhance filter list. Without an Enhance filter it is `false`. If the filter entry does not say, the Enhance panel decides when the photo is active in Develop; otherwise it is `null` and `has_denoise_note` says why.
- **Super Resolution** doubles the width and height of the photo in Lightroom.
- **Reflection Removal** needs the Remove tool, so the plug-in selects it and puts your previous tool back afterwards.
- **Lens Blur** computes depth the first time, which can take a while. Setting any value turns it on. `focal_range` (what stays sharp) is experimental: the value format is not documented, so check it with item 29 of the checklist. Visualize Depth and depth brushing are not offered.

**New DNG files.** Older Lightroom Classic versions wrote Denoise, Raw Details and Super Resolution results to a new DNG file next to the original. On Lightroom Classic 16.0.1 Denoise and Raw Details were checked: they stay in place and no new DNG appears (checklist items 5 and 21). If a new DNG does appear on another build or for Super Resolution, please report it; such a DNG would be a separate master, not the `editing-plus` copy.

## 13. Masks

### AI masks with `lr_create_mask`

What it can do:

- Make one new AI mask per photo: `subject`, `sky`, `background`, `people` (all people, Lightroom decides who) or `landscape`.
- Refine it with up to three combine steps (`add`, `subtract`, `intersect`) using subject, sky or background, for example sky minus subject.
- Invert it once.
- Set its local sliders through `adjustments`. With `neutralize_others` (on by default) every other local slider of the new mask is set to neutral.

The 36 local sliders are `local_Temperature`, `local_Tint`, `local_Exposure`, `local_Contrast`, `local_Highlights`, `local_Shadows`, `local_Whites`, `local_Blacks`, `local_Texture`, `local_Clarity`, `local_Dehaze`, `local_Hue`, `local_Saturation`, `local_Sharpness`, `local_LuminanceNoise`, `local_Moire`, `local_Defringe`, `local_Grain`, `local_RefineSaturation`, `local_ToningHue`, `local_ToningSaturation`, `local_Amount`, the Color Grading group `local_ColorgradeShadowHue`, `local_ColorgradeShadowSat`, `local_ColorgradeShadowLum`, `local_ColorgradeMidtoneHue`, `local_ColorgradeMidtoneSat`, `local_ColorgradeMidtoneLum`, `local_ColorgradeHighlightHue`, `local_ColorgradeHighlightSat`, `local_ColorgradeHighlightLum`, `local_ColorgradeGlobalHue`, `local_ColorgradeGlobalSat`, `local_ColorgradeGlobalLum`, `local_ColorgradeBlending` and `local_ColorgradeBalance`. Values are clamped to the range Lightroom reports.

What it cannot do:

- No brush masks.
- No object masks, and no colour or luminance range masks.
- No person parts (eyes, face skin, teeth, lips, hair). Those come only from Lightroom's adaptive portrait presets, see section 14.
- It never changes or deletes an existing mask. Only the new mask is touched.

`people` and `landscape` may need Lightroom to compute AI data first, and may simply not work on some photos. They may not work at all on Lightroom Classic 16.0.1: in one test both answered `mask_not_created`, even on a photo with a clear person. The SDK call is the documented one, but it has no way to pick a person or a landscape part. The tool still tries, and when no mask appears it answers `mask_not_created` with a hint to use subject, sky or background, or an adaptive preset for people parts. If Lightroom says the AI update needs the internet, we do not start it: the mask stays and computes when you press Update in Lightroom.

If a step fails after the first mask change, the plug-in restores the rollback snapshot (section 9) and the result names it. Whether a restore really removes a mask created after the snapshot is still to be checked (checklist item 24), so look at the photo after such a message.

To decide that only the new mask changed, the plug-in compares the saved mask list of the photo (the stored develop settings), not Lightroom's on-screen mask list, which may carry fields that change on their own. If Lightroom makes a mask without an id, the tool cannot select it safely: it restores the rollback snapshot and says so. Right before a photo is reported `ok`, the saved masks are read once more; if an existing mask changed in the meantime (for example because another mask was clicked in the Masking panel while the sliders were set), or the settings cannot be read, the photo is put back to the rollback snapshot with `mask_not_isolated`.

Time limits. One photo can take a few minutes (AI computing, combine steps, 36 sliders). The plug-in watches its own deadline, which ends before the server gives up waiting:

- A photo is only started when there is enough time left for it. Photos that do not fit get no mask and come back in `remaining_ids`; call the tool again for them. The time check runs once more after the Masking panel opened and the snapshots were made, so a deferred photo may already have a new safety snapshot (and the Masking panel open) that no result mentions.
- If time runs out in the middle of a photo, before a combine step, the invert or the sliders, the photo is put back to the rollback snapshot with reason `out_of_time`.
- If only the neutral sliders (from `neutralize_others`) do not fit, they are skipped with reason `no_time` in `not_applied` and the photo ends `partial`.
- If the server still times out (`plugin_timeout`), the message says so: check the photos with `lr_get_develop_settings` and `include_masks` before you run a mask tool again on them, or you may get a second mask.

Lightroom computes AI masks in the background. Wait about 3 seconds before judging a new AI mask in a preview (previews wait that long by themselves right after a change), or use `lr_get_ai_status`.

### Gradients with `lr_add_gradient_mask` (experimental)

This tool places a linear or radial gradient by coordinates. Lightroom's SDK has no documented call for that, so it writes the photo's mask list directly, in a format that is not documented. That is why it has its own switch and several guards:

- It works only on Lightroom Classic 16.0 and only on photos with the current process version.
- On a straightened photo, preview coordinates are refused. Use `coordinate_space: "full_frame"` there, or remove the straighten angle first. Mirrored photos are refused too.
- It writes back the photo's whole mask list, so it only adds a gradient next to plain linear, radial and brush masks. A photo that already has an AI mask (subject, sky, people and so on) or a range mask is skipped with `mask_geometry_refused`, and so is mask data it does not recognise or a mask list with gaps. Use `lr_create_mask` on such photos, or add the gradient by hand.
- Right before the write, inside Lightroom's write lock, it reads the masks again, runs these checks again and compares every field, ids and digests included. If anything moved since the first read, it writes nothing.
- After the write it checks every existing mask on its stored fields: geometry, local slider values and the rest. Ids, sync ids, reference points and digests that Lightroom fills in or recomputes by itself are left out of this check, so a refreshed id alone does not count as a change. If a stored field of an existing mask changed, or the new gradient does not read back, it restores the rollback snapshot and reports it.
- After the sliders it reads the saved masks once more, like `lr_create_mask`, and rolls back with `mask_not_isolated` if an existing mask changed.
- Like `lr_create_mask`, it only starts a photo when there is time left, and the sliders are skipped with `out_of_time` (the gradient stays, `partial`) when the deadline is close. The last time check runs after the snapshots, so a deferred photo may have a new safety snapshot.

Coordinates are fractions from 0 to 1 of the preview you got from `lr_get_preview`, with x to the right and y down. With `coordinate_space: "full_frame"` they refer to the whole uncropped image as displayed.

- Linear: `start` is the full-strength end, `end` is where the effect fades out. To darken a sky from the top: `start {x: 0.5, y: 0}`, `end {x: 0.5, y: 0.45}`.
- Radial: `center`, `width` and `height` as fractions of the preview, `feather` from 0 to 100 (default 50), and `area` `"inside"` or `"outside"` (outside works like a vignette).

The result shows the converted values in `geometry_full_frame` so you can check them.

To switch it off, untick "Allow placing linear and radial gradient masks (experimental, uses an undocumented settings format)" in the Plug-in Manager (`maskGeometryWrites`). The tool then refuses with `capability_missing`.

## 14. Adaptive presets

Lightroom's adaptive and AI presets (the adaptive portrait presets, for example) are the only way to get masks for eyes, skin, teeth or hair. Use `lr_apply_preset` with `update_ai_settings: true`, and Lightroom computes the AI masks for each photo after applying the preset.

- At most 10 photos per call with `update_ai_settings`.
- If Lightroom says the AI update needs the internet, we do not start it. The result says so, and you can press Update in Lightroom's AI Edit Status panel yourself.
- Lightroom may show a dialog during an AI update, for example "No people detected", an AI update error or a model download. The plug-in cannot click it away. If a tool runs long or says a dialog may be open, look at the Lightroom window, click OK, then check the photo with `lr_get_develop_settings` before trying again.

Without `update_ai_settings`, the result still tells you (`ai_needs_update`) when a preset left AI settings that need an update.

Presets and your own masks. A preset that carries masks can replace or reorder the masks already on a photo. So when a photo has masks and the preset may touch them, the plug-in takes a rollback point first and compares every existing mask after the preset. If one of them changed or is gone, it restores the rollback point and reports the photo as `failed` with `masks_changed`. With `update_ai_settings`, data that the AI update recomputes inside a mask (mask image data, digests and similar derived keys) does not count as a change; a mask that disappears, changes type or count, or has different local sliders still does. If that restore does not confirm, the result says `rollback_failed`, names the snapshot to restore by hand and stops the batch.

## 15. Logs and debugging

Both logs are in `~/.lightroom-mcp-editing-plus/`:

| File | Written by | Content |
|---|---|---|
| `plugin.log` | the Lightroom plug-in | start and stop, settings, connections, one line per command with ids, key names, counts, timings and the result |
| `server.log` | the Python server | one line per tool call with timing and result, connection events, retries |

Each file is capped at 256 KB with one older copy (`plugin.log.1`, `server.log.1`). Warnings and errors of the server also go to stderr. Set "Log level" to Debug in the Plug-in Manager, or `LRMEP_LOG_LEVEL=debug`, for more detail.

The logs never contain the token, image data, slider or local adjustment values, mask data or gradient coordinates, capture details (camera, lens, capture time) or your file names and folder paths. Photos appear only as ids. Error texts from Lightroom can contain paths, so the plug-in replaces anything that looks like a path (including quoted paths, paths with spaces and file names of several words such as `Anna Kowalska 001.jpg`) with `<path>` before it writes a log line. So the files are safe to share: when something goes wrong, send `plugin.log` first, and `server.log` too if the problem is on the connection side.

## 16. Testing

The tests use only the standard library. Run them from the repository root.

The end-to-end smoke test starts a fake plug-in (it does not touch Lightroom) and the real server:

```
python3 tests/smoke_test.py
python3 tests/smoke_test.py --alt-ports
```

One step starts a third server against a fake plug-in that gives a wrong proof, and checks that the server refuses it (`peer_not_verified`) and never sends it the token. Another starts a fourth server against a fake plug-in that answers `capability_missing` for `LrDigest.HMAC`, and checks that `lr_status` shows that reason and that no token is sent. The fake plug-in only accepts a data folder inside the system temp folder, so it can never touch your real token.

Use `--alt-ports` while Lightroom with the plug-in is running, because the default ports are then in use. `--keep-temp` keeps the temporary folder and `--verbose` prints more. Each step prints `[PASS]`, `[FAIL]` or `[SKIP]`, and the last line is the summary. The test needs `/usr/bin/sips`.

The unit tests:

```
python3 -m unittest discover -s tests -p "test_*.py"
```

or one file at a time, for example `python3 tests/test_imaging.py` or `python3 tests/test_validation.py`.

`tests/test_repo_hygiene.py` is a static check of the repository (forbidden calls, stray characters, version numbers). It reads files and writes nothing:

```
python3 tests/test_repo_hygiene.py
```

## 17. Things to check on your machine

Some behaviour is not documented in the Lightroom SDK and could only be planned from reasoning or from older Lightroom versions. Please try these on Lightroom Classic 16.0.1, ideally on a copy of your catalog. "Report it" below means: open an issue in this repository with what you saw and the matching lines from `plugin.log` (the log holds no file names or paths, see section 15).

Confirmed on Lightroom Classic 16.0.1: items 5, 8, 10 (see the note there), 11 (IPv4 only), 12, 13 (partly), 14, 15, 16, 17, 18, 19, 20, 21, 22, 24, 26, 27, 28, 29, 30 (top/bottom), 31, 36, 41, 43 and 44. Item 25 failed once (see the note there). Items 50 and 51 are new in this version.

1. The plug-in loads with `LrSdkVersion = 16.0`. If Lightroom refuses it, lower `LrSdkVersion` and `LrSdkMinimumVersion` in `Info.lua` to `15.3` (feature detection keeps everything else working; `lr_copy_settings` then needs `photo:copySettings`).
2. Catalog writes refresh Develop live when the edited photo is the active one (`developWriteMode = "catalog"`, `revealEditedPhoto = true`). If Develop does not update, switch Develop write mode to "Live sliders in Develop".
3. JPEG white balance in catalog mode (storage keys `IncrementalTemperature`/`IncrementalTint`). If `not_applied` lists Temperature/Tint for JPEGs, use live mode for JPEG white balance.
4. Keys documented only as Develop controller names (Texture, GrayMixer, ColorGrade, Lens Corrections, Perspective) land in catalog mode. If they show in `not_applied`, use live mode.
5. AI Denoise on 16.0.1 stays in place (no new DNG appears) and works on the `editing-plus` virtual copy; `verification` is `settings_changed` or `filter_present`. Confirmed on 16.0.1; Denoise also sets Luminance and Color noise reduction to 0.
6. `lr_restore_snapshot` works without opening Develop. Then compare the whole state, not just one slider: `lr_get_develop_settings` with `include_masks` before the edit and after the restore must match for every whitelisted key and the mask count. If the restore needed Develop, the result says so in `call_mode`.
7. Export previews get the expected file name via `{{custom_token}}`, and `doExportOnCurrentTask()` followed by `renditions()`/`waitForRender()` returns the path.
8. `createVirtualCopies` works while in Develop and the copy name "editing-plus" reads back.
9. `lr_get_ai_status` shows `available_for_editing = false` while Denoise computes.
10. `has_denoise` detection through `FilterList`. Confirmed on 16.0.1 that the field reads, but the filter list also turned true after Raw Details or Reflection Removal alone. This version tells them apart where it can and gives `null` with `has_denoise_note` otherwise; check that Raw Details alone no longer shows `true`.
11. The plug-in binds `address = "localhost"`. Confirmed on 16.0.1: it listens on 127.0.0.1 only (IPv4, no ::1), so the server now connects to 127.0.0.1 only (section 4). If a later build listens on ::1 only, `lr_status` says `not_connected`; report it.
12. Preset amount (0..200) on 16.0.1 behaves as expected on a preset that supports amount.
13. `PerspectiveUpright` values: set Upright to Auto, Level, Vertical and Full in Lightroom and read them with `lr_get_develop_settings`; they must show as those names. If not, the number mapping in the whitelist is wrong.
14. `PostCropVignetteStyle` mapping (1 Highlight Priority, 2 Color Priority, 3 Paint Overlay), checked the same way.
15. Point curves: a curve written with `lr_set_develop_settings` (plus `ToneCurveName2012: "Custom"`) shows in the Tone Curve panel.
16. `LensProfileEnable` and `AutoLateralCA` read back as 1/0 or true/false after a write.
17. `lr_copy_settings` copies from the source photo (not from whatever was selected before); compare a few keys after the call.
18. `lr_set_crop_aspect` and `lr_rotate` act on the target photo only; `call_mode` shows whether the write gate was needed. `no_gate` appears only when the call failed inside the write gate, nothing had changed after 3 s, and the error did not read like a refusal (pending, rejected, busy and similar; those end as `write_rejected` without a second call); a rotate must never turn the photo twice. If `plugin.log` shows `gate_call_failed`, report the text after it. Confirmed on 16.0.1 on the `editing-plus` copy: crop aspect 4:5 and rotate right then left both ran with `call_mode: gate`, one turn per call (orientation BC to CD and back), no unexpected changes, and the master was untouched. The direction of the turn was only checked by orientation codes, not by eye.
19. Reflection Removal and Lens Blur report `settings_changed`; the saved `LensBlur` fields are `Active`, `BlurAmount`, `CatEyeAmount`, `HighlightsBoost`, `FocalRange` and `BokehShape`.
20. Glow keys and ProfileAmount return a range from `getRange` (else they show `no_range`).
21. `lr_set_enhance` keeps Raw Details and Super Resolution in place on 16.0.1: after turning each one on for a raw photo (once on the master with safe copy mode off, once on the "editing-plus" copy), no new DNG appears next to the original in Finder and no new photo appears in the catalog folder; `verification` is `settings_changed` or `filter_present`. If a new file appears, report it: the tool must then be described in this README and in its tool description as creating a new file, and safe copy mode must not be assumed to protect the original for this tool.
22. `WhiteBalance: "Auto"` in catalog mode: after the write, does `lr_get_develop_settings` show new Temperature and Tint values, or only the Auto mode? Either is fine; the warning in the result tells the model to use `lr_auto_white_balance`. Report what you see so the warning can be dropped if Lightroom does recompute.
23. Rotated photos: on a photo rotated 90 degrees (`orientation` not `"AB"`), set `PerspectiveVertical` 20 and `CropAngle` 3 and compare with the same values on an unrotated photo. If the correction runs along the wrong axis or turns the other way, report it; the rotated-photo warning then stays and this README will say to use live mode for these keys on rotated photos.
24. Restore removes a new mask: make a mask with `lr_create_mask`, then restore its `rollback_snapshot` (or the daily snapshot when that was the rollback point) with `lr_restore_snapshot`. The new mask must be gone and every older mask must still be there with its sliders. If the new mask survives a restore, STOP using the mask tools and report it: the automatic mask rollback depends on this. Confirmed on 16.0.1: the new mask is gone, older masks stay and all settings return exactly.
25. People and landscape masks: try `subtype: "people"` on a photo with two people and on one without people, and `"landscape"` on a landscape photo. Expected: a mask appears, or the tool answers `mask_not_created` with a hint. Report if Lightroom waits for a click (a person picker) instead, or shows "No people detected"; click OK in Lightroom if a dialog appears. On 16.0.1 one test gave `mask_not_created` for both (people on a photo with a clear person, landscape only on a portrait), so this needs more photos, especially landscape on a real landscape. If people masks never appear, they are removed from the list in a later version.
26. `lr_copy_settings` with all groups: a Glow change on the source does not reach the target (Glow is in no documented group). If it does arrive, report it so the note can be removed.
27. Local Color Grading keys: `lr_create_mask` with `{"local_ColorgradeGlobalSat": 30}` (and `local_ColorgradeGlobalHue` 40): the mask's Color Grading reads back. If the result lists them in `no_range` or `not_applied`, those keys are removed from the local slider list in a later version.
28. `lr_find_photos` with `captured_from` and `captured_to` set to the same day finds photos taken late on that day. If photos from the evening are missing, the plug-in must add one day to `captured_to`.
29. Lens Blur focal range: `lr_set_lens_blur` with `focal_range {near: 20, far: 60}` on a photo with Lens Blur on: the Focal Range control in Develop moves and the result has no `not_applied` entry for it. If not, report the value `getValue("LensBlurFocalRange")` shows (in `plugin.log` at debug level).
30. `lr_show_in_develop`: `before_after_side_by_side` really shows left/right and `before_after_top_bottom` shows top/bottom. If they are swapped, the view mapping in the plug-in is swapped.
31. Detail crop: `lr_get_preview` with a `region` returns `crop_method: "sips"` and the crop shows the requested part. If it always says `"bmp"`, sips does not accept the `--cropOffset` syntax on your macOS; the fallback is fine, just report it.
32. AI dialogs: apply an adaptive portrait preset with `update_ai_settings: true` on a photo without people. If Lightroom shows a dialog, the tool must return within its time limit with a "dialog may be open" hint, and nothing else must break after you click OK. Report the dialog text and whether the next tool call works without restarting.
33. Gradient placement on Lightroom 16.0.1, on a copy of a photo: a linear gradient with `start {x: 0.5, y: 0}`, `end {x: 0.5, y: 0.4}` and `local_Exposure` -1 darkens the top of the preview. Repeat on (a) a cropped photo, (b) a photo rotated 90 degrees, (c) a photo with an existing linear gradient or brush mask. In each case the gradient must sit where the preview coordinates say and the existing mask must be unchanged (`existing_verified` in the result). Then (d) on a photo with a subject mask: the tool must skip it with `mask_geometry_refused` and write nothing. If a gradient lands in the wrong place, turn `maskGeometryWrites` off and report which case failed; the orientation mapping and the assumption about the crop frame are the suspects.
34. Radial gradient: `kind: "radial"`, `center {x: 0.5, y: 0.5}`, `width 0.4`, `height 0.3`, `area: "outside"`, `local_Exposure` -0.5 gives a vignette-like darkening around the centre (and `"inside"` the opposite). Report if inside and outside are swapped.
35. Mask sliders stick: after `lr_create_mask`, switch to another photo and back; the local sliders of the new mask still show the set values (they are saved with `stopTracking(true)` and a wait). If values are lost, report it.
36. Masks on the editing-plus copy: with safe copy mode on, `lr_create_mask` on a master creates the mask on its "editing-plus" copy only; the master has no new mask.
37. `lr_show_in_develop` with `show_clipping: true` toggles the clipping overlay. Confirmed on 16.0.1: the SDK call is a toggle and its state cannot be read, so the result gives `clipping_toggled: true`, `clipping_shown: null` and a warning. Check that the warning appears and that two calls leave the overlay as it was.
38. Deprecation run: put `sdkDeprecation.action=throw` into Lightroom's `config.lua` (see the SDK manual for its location), restart Lightroom, run `lr_status`, one write, one preview and one mask, then remove the line again. Any error mentioning a deprecated call: report it.
39. Lens Blur turn-on: `lr_set_lens_blur {enabled: true}` turns Lens Blur on (the plug-in tries `true`, then `1`); `plugin.log` at debug level shows which one worked.
40. Export previews: no file is left in `~/.lightroom-mcp-editing-plus/previews/` after previews, and Lightroom does not open Finder or another app after a preview export (`LR_export_postProcessing = "doNothing"`).
41. Daily snapshot: edit a photo twice on the same day; the Snapshots panel shows one "editing-plus before <date>" and the second result says `"created": false`. The next day a new one appears on the first edit.
42. Second session: start a second Claude Code window with the server while the first one is connected; its `lr_status` says another session is connected, and the first session keeps working.
43. Plug-in proof: `lr_status` says `connected: true` (the plug-in answered `hello` with an HMAC made by `LrDigest.HMAC`). If it says `capability_missing` naming `LrDigest.HMAC`, or `peer_not_verified` while the real plug-in runs, report it with the lines from `plugin.log`.
44. Mask isolation on a photo that already has a mask: `lr_create_mask` must succeed and leave the old mask as it was. If it fails with `mask_not_isolated`, report the message; if it says Lightroom gave the new mask no id, report which fields a mask has in `getAllMasks()` (debug log).
45. Restart while busy: start a long mask call, then press "Restart server". The status shows "Restart pending" and the server comes back by itself after the call ends.
46. Preset over masks: on a copy of a photo with a hand-made mask, apply a preset that carries a mask. Either the old mask survives, or the result is `masks_changed` and the photo is back to the rollback snapshot with the old mask intact.
47. Log privacy: make a tool fail on a photo whose path has a space in a folder name and a file name of several words (for example an offline file `Anna Kowalska 001.jpg`), then open `plugin.log`. No folder or file name may appear, only `<path>`.
48. Gradient on a photo with an older mask: before and after `lr_add_gradient_mask` on a copy of a photo with a linear gradient made in an older Lightroom, read the photo with `lr_get_develop_settings` and `include_masks`. Note which keys of the old mask changed (for example `CorrectionSyncID`, `MaskSyncID`, `LocalCurveRefineSaturation`). The tool must not roll back for those alone; if it returns `mask_geometry_rolled_back`, report the field named in the message.
49. Previews folder: while Lightroom runs, move `~/.lightroom-mcp-editing-plus/previews` to the Trash by hand, call `lr_get_preview`, then check that `ls -ld ~/.lightroom-mcp-editing-plus/previews` shows `drwx------` and that a fresh Claude Code session still starts the server.
50. Denoise with the AI update: on a copy of a raw photo that has an AI mask (subject or sky), run `lr_apply_denoise` with `update_ai_settings: true`. Expected: status `ok`, the old masks are still there with their sliders, and Lightroom's AI Edit Status shows nothing left to update. If the result is `partial` with `masks_changed`, report the message: the mask check may still be too strict for data the AI update recomputes.
51. `lr_copy_settings` from a source with `WhiteBalance` Auto and the `whiteBalance` group: Temperature and Tint must not show in `not_applied`, and the result notes suggest `lr_auto_white_balance`. Also copy with only `effects` from a source with a Paint Overlay vignette: `PostCropVignetteStyle` must arrive on the target.

## 18. Uninstall

1. In Lightroom open File > Plug-in Manager, select Lightroom MCP Editing Plus and click Remove.
2. Remove the MCP entry: `claude mcp remove lightroom-editing-plus`, or delete the `lightroom-editing-plus` block from your `.mcp.json`.
3. If you want, delete the folder `~/.lightroom-mcp-editing-plus` yourself. It holds the token, the logs and temporary previews. Nothing in this project deletes it for you.

The `editing-plus` virtual copies and the automatic snapshots stay in your catalog after uninstalling. They are ordinary Lightroom items, so you can keep them or remove them by hand.

## 19. Repository layout

```
.
├── README.md                     this file
├── LICENSE                       MIT licence
├── .gitignore
├── server/                       the MCP server (Python 3.9+, standard library only)
│   ├── lrmep_server.py           entry point that the MCP client starts
│   └── lrmep/
│       ├── __init__.py           package and version number
│       ├── jsonrpc.py            JSON-RPC over stdio, MCP handshake and tool calls
│       ├── tooldefs.py           tool names, descriptions and input schemas
│       ├── texts.py              server instructions and the deletion policy text
│       ├── tools.py              runs each tool: checks input, calls the plug-in, shapes the result
│       ├── validate.py           input validation against the schemas
│       ├── whitelist.py          Develop keys that may be written, with their ranges
│       ├── bridge.py             socket connection to the plug-in, with the hello proof
│       ├── config.py             ports, time limits and other settings from environment variables
│       ├── files.py              the private data folder, the token and preview files
│       ├── imaging.py            reads rendered previews: histogram, clipping, zones, detail crops
│       ├── errors.py             error types and the hints shown with them
│       └── logutil.py            server.log with size cap and path scrubbing
├── plugin/
│   └── LightroomMcpEditingPlus.lrplugin/   the Lightroom Classic plug-in (Lua)
│       ├── Info.lua              plug-in manifest: name, version, menus, start and stop hooks
│       ├── Init.lua              fills in default settings and starts the socket server when the plug-in loads
│       ├── Shutdown.lua, ShutdownPlugin.lua, Disable.lua   stop the server on quit, reload or disable
│       ├── InfoProvider.lua      the settings panel in the Plug-in Manager
│       ├── Settings.lua          reads those settings, with defaults
│       ├── MenuStatus.lua, MenuRestart.lua   the Status and Restart Server menu items
│       ├── Server.lua            the socket server and command dispatch
│       ├── Token.lua             token, hello proof and the private folders
│       ├── Json.lua              JSON encoder and decoder
│       ├── Log.lua               plugin.log with size cap and path scrubbing
│       ├── Errors.lua            error codes and parameter checks
│       ├── Constants.lua         version, ports, limits and time budgets
│       ├── Capabilities.lua      detects which SDK functions this Lightroom build has
│       ├── Photos.lua            finds photos by id and describes them
│       ├── View.lua              remembers and restores the module, view and selection
│       ├── Feedback.lua          progress bar and on-screen messages in Lightroom
│       ├── Safety.lua            write gate, read before and after, diff, daily and rollback snapshots
│       ├── SafeCopy.lua          the "editing-plus" virtual copy in safe copy mode
│       ├── Whitelist.lua         Develop keys that may be written, mapped to Lightroom's names
│       ├── DevelopAction.lua     shared flow for tools that drive the Develop module
│       ├── MaskGeometry.lua      reads masks, places gradients, checks that old masks survive
│       ├── CmdRead.lua           read tools: status, selection, search, settings, presets, snapshots
│       ├── CmdWrite.lua          Develop settings, snapshot create and restore
│       ├── CmdPreset.lua         presets, adaptive presets and the AI update
│       ├── CmdEnhance.lua        Denoise, Raw Details and Super Resolution
│       ├── CmdDevelopTools.lua   auto tone, auto white balance, process version, Reflection Removal, Lens Blur, Point Color
│       ├── CmdMasks.lua          AI masks and gradient masks
│       ├── CmdLibrary.lua        crop aspect, rotate, smart previews
│       ├── CmdPreview.lua        exports previews for the server to read
│       └── CmdView.lua           shows a photo in Develop, before/after and clipping
└── tests/                        standard library only, see section 16
    ├── smoke_test.py             end to end: real server against a fake plug-in
    ├── fake_plugin.py            the fake plug-in used by the smoke test
    ├── test_validation.py        input checks and tool definitions
    ├── test_imaging.py           preview statistics and crops
    └── test_repo_hygiene.py      static checks of the repository
```

## 20. License

MIT, see [LICENSE](LICENSE).
