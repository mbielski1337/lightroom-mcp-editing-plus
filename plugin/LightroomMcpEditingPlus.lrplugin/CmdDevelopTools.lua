local LrDevelopController = import "LrDevelopController"
local LrTasks = import "LrTasks"

local Constants = require "Constants"
local DevelopAction = require "DevelopAction"
local Errors = require "Errors"
local Json = require "Json"
local Log = require "Log"
local Photos = require "Photos"
local Safety = require "Safety"
local Whitelist = require "Whitelist"

local CmdDevelopTools = {}

local function nn(v)
    if v == nil then
        return Json.null
    end
    return v
end

local getValue = DevelopAction.getValue
local getRange = DevelopAction.getRange

local AUTO_TONE_KEYS = { "Exposure2012", "Contrast2012", "Highlights2012", "Shadows2012", "Whites2012", "Blacks2012",
    "Texture", "Clarity2012", "Dehaze", "Vibrance", "Saturation" }

function CmdDevelopTools.autoTone(params, ctx)
    return DevelopAction.run(params, ctx, {
        op = "auto_tone",
        label = "Auto Tone",
        feature = "auto_tone",
        maxPhotos = Constants.LIMITS.auto_tone,
        minSeconds = Constants.MIN_SECONDS.auto_tone,
        needsOriginal = false,
        checkProcessVersion = true,
        readState = function()
            local v = tonumber(getValue("Exposure"))
            if v then
                return { exposure = v }
            end
            return nil
        end,
        apply = function()
            LrDevelopController.setAutoTone()
        end,
        confirmPanel = function() return true end,
        panelSeconds = 0,
        noChangeIsUnchanged = true,
        noChangeMessage = "Auto Tone produced the same values as before.",
        expectedKeys = AUTO_TONE_KEYS,
        extraName = "auto_tone",
        extra = function(ac)
            return { changed_keys = DevelopAction.changedKeys(ac.res) }
        end,
    })
end

function CmdDevelopTools.autoWhiteBalance(params, ctx)
    return DevelopAction.run(params, ctx, {
        op = "auto_white_balance",
        label = "Auto White Balance",
        feature = "auto_white_balance",
        maxPhotos = Constants.LIMITS.auto_white_balance,
        minSeconds = Constants.MIN_SECONDS.auto_white_balance,
        needsOriginal = false,
        checkProcessVersion = true,
        readState = function()
            local v = tonumber(getValue("Temperature"))
            if v then
                return { temperature = v }
            end
            return nil
        end,
        apply = function()
            LrDevelopController.setAutoWhiteBalance()
        end,
        confirmPanel = function() return true end,
        panelSeconds = 0,
        noChangeIsUnchanged = true,
        noChangeMessage = "Auto White Balance produced the same values as before.",
        expectedKeys = { "WhiteBalance", "Temperature", "Tint", "IncrementalTemperature", "IncrementalTint" },
        extraName = "auto_white_balance",
        extra = function(ac)
            local after = ac.after or ac.before or {}
            local scale = Photos.wbScale(ac.photo)
            local tKey = scale == "kelvin" and "Temperature" or "IncrementalTemperature"
            local tintKey = scale == "kelvin" and "Tint" or "IncrementalTint"
            return { white_balance = nn(after.WhiteBalance), temperature = nn(after[tKey]), tint = nn(after[tintKey]),
                wb_scale = scale }
        end,
    })
end

function CmdDevelopTools.updateProcessVersion(params, ctx)
    local TARGET = "Version 6"
    return DevelopAction.run(params, ctx, {
        op = "update_process_version",
        label = "process version update",
        feature = "process_version",
        maxPhotos = Constants.LIMITS.update_process_version,
        minSeconds = Constants.MIN_SECONDS.update_process_version,
        needsOriginal = false,
        checkProcessVersion = false,
        readState = function()
            local ok, v = LrTasks.pcall(LrDevelopController.getProcessVersion)
            if ok and v ~= nil then
                return tostring(v)
            end
            return nil
        end,
        isUnchanged = function(s) return s == TARGET end,
        unchangedMessage = "The photo already uses the current process version",
        apply = function()
            LrDevelopController.setProcessVersion(TARGET)
        end,
        confirmPanel = function(s) return s == TARGET end,
        panelSeconds = 5,
        allChanges = true,
        expectedKeys = {},
        extraName = "process_version",
        extra = function(ac)
            if ac.res.status == "ok" or ac.res.status == "partial" then
                ac.res.notes[#ac.res.notes + 1] = "The look can change; Lightroom converts old Recovery and Fill Light values."
            end
            local before = ac.before or {}
            local after = ac.after or before
            return { before = nn(ac.stateBefore), after = nn(ac.stateAfter), stored_before = nn(before.ProcessVersion),
                stored_after = nn(after.ProcessVersion) }
        end,
    })
end

local function selectedTool()
    local ok, t = LrTasks.pcall(LrDevelopController.getSelectedTool)
    if ok then
        return t
    end
    return nil
end

local function waitTool(name, seconds)
    return Safety.poll(seconds, 0.1, function() return selectedTool() == name end) and true or false
end

function CmdDevelopTools.setReflectionRemoval(params, ctx)
    local enabled = Errors.bool(params, "enabled", nil, true)
    local amount = Errors.int(params, "amount", -100, 100, nil)
    local quality = Errors.enum(params, "quality", { "preview", "standard", "best" }, nil)
    return DevelopAction.run(params, ctx, {
        op = "set_reflection_removal",
        label = "Reflection Removal",
        feature = "reflection_removal",
        maxPhotos = Constants.LIMITS.set_reflection_removal,
        minSeconds = Constants.MIN_SECONDS.set_reflection_removal,
        needsOriginal = true,
        checkProcessVersion = true,
        aiTool = true,
        prepare = function(photo, ac)
            local prev = selectedTool()
            ac.data.prevTool = prev
            if prev ~= "dust" then
                LrTasks.pcall(LrDevelopController.selectTool, "dust")
                ac.data.toolChanged = true
                LrTasks.sleep(0.2)
                if not waitTool("dust", 5) then
                    return "panel_unavailable", "The Remove tool did not open"
                end
            end
            return nil
        end,
        cleanup = function(ac)
            if ac.data.toolChanged and ac.data.prevTool then
                LrTasks.pcall(LrDevelopController.selectTool, ac.data.prevTool)
                LrTasks.sleep(0.2)
                if not waitTool(ac.data.prevTool, 5) then
                    ac.res.warnings[#ac.res.warnings + 1] = "Could not switch back to the previous Develop tool"
                end
            end
        end,
        readState = function()
            local ok, s = LrTasks.pcall(LrDevelopController.getReflectionRemovalPanelState)
            if ok and type(s) == "table" then
                return s
            end
            return nil
        end,
        unavailable = function(s)
            if enabled and (s.isSupported == false or s.enabled == false) then
                return "Lightroom does not offer Reflection Removal for this photo"
            end
            return nil
        end,
        isUnchanged = function(s)
            local box = s.checkboxState == true
            if enabled == false and not box then
                return true
            end
            return box == enabled and (amount == nil or tonumber(s.amount) == amount)
                and (quality == nil or s.quality == quality)
        end,
        unchangedMessage = "Reflection Removal already has the requested state",
        apply = function(s, ac)
            local done = false
            local cb = function() done = true end
            local usedCallback = false
            local box = s.checkboxState == true
            if box ~= enabled then
                LrDevelopController.toggleReflectionRemoval(amount or tonumber(s.amount) or 100,
                    quality or s.quality or "standard", cb)
                usedCallback = true
            elseif enabled then
                if amount ~= nil and tonumber(s.amount) ~= amount then
                    LrDevelopController.changeReflectionRemovalAmount(amount)
                end
                if quality ~= nil and s.quality ~= quality then
                    LrDevelopController.changeReflectionRemovalQuality(quality, cb)
                    usedCallback = true
                end
            end
            if usedCallback then
                local waited = 0
                while not done and waited < 90 do
                    LrTasks.sleep(0.25)
                    waited = waited + 0.25
                end
                ac.data.callback = done and "fired" or "timeout"
            else
                ac.data.callback = "none"
            end
        end,
        confirmPanel = function(s)
            if (s.checkboxState == true) ~= enabled then
                return false
            end
            if not enabled then
                return true
            end
            return (amount == nil or tonumber(s.amount) == amount) and (quality == nil or s.quality == quality)
        end,
        panelSeconds = 5,
        filterName = enabled and "dereflect" or nil,
        expectedKeys = {},
        extraName = "reflection_removal",
        extra = function(ac)
            local s = ac.stateAfter or ac.stateBefore or {}
            return { enabled = enabled, amount = nn(tonumber(s.amount)), quality = nn(s.quality),
                callback = ac.data.callback or "none", verification = nn(ac.verification) }
        end,
    })
end

local function isOn(v)
    return v == true or v == 1
end

local function parseNumbers(v)
    local out = {}
    if type(v) == "string" then
        for n in string.gmatch(v, "[-+]?%d+%.?%d*[eE]?[-+]?%d*") do
            local x = tonumber(n)
            if x then
                out[#out + 1] = x
            end
        end
    elseif type(v) == "table" then
        for _, x in ipairs(v) do
            if tonumber(x) then
                out[#out + 1] = tonumber(x)
            end
        end
    end
    return out
end

local function focalMatches(v, want)
    local got = parseNumbers(v)
    if #got ~= 4 then
        return false
    end
    for i = 1, 4 do
        if math.abs(got[i] - want[i]) > 0.5 then
            return false
        end
    end
    return true
end

local function lensBlurState()
    local s = {
        active = getValue("LensBlurActive"),
        amount = getValue("LensBlurAmount"),
        cat_eye = getValue("LensBlurCatEye"),
        highlights_boost = getValue("LensBlurHighlightsBoost"),
        focal_range = getValue("LensBlurFocalRange"),
    }
    local ok, b = LrTasks.pcall(LrDevelopController.getSelectedLensBlurBokeh)
    s.bokeh = ok and b or nil
    if s.active == nil then
        s.active = false
    end
    return s
end

local function stateForJson(s)
    if type(s) ~= "table" then
        return Json.null
    end
    local fr = s.focal_range
    if type(fr) == "table" then
        fr = Json.array(parseNumbers(fr))
    end
    return { active = isOn(s.active), amount = nn(tonumber(s.amount)), cat_eye = nn(tonumber(s.cat_eye)),
        highlights_boost = nn(tonumber(s.highlights_boost)), focal_range = nn(fr), bokeh = nn(s.bokeh) }
end

function CmdDevelopTools.setLensBlur(params, ctx)
    local enabled = Errors.bool(params, "enabled", nil)
    local amount = Errors.int(params, "amount", 0, 100, nil)
    local catEye = Errors.int(params, "cat_eye", 0, 100, nil)
    local boost = Errors.int(params, "highlights_boost", 0, 100, nil)
    local bokeh = Errors.enum(params, "bokeh", { "Circle", "SoapBubble", "Blade", "Ring", "Anamorphic" }, nil)
    local focal = Errors.getParam(params, "focal_range")
    local near, far
    if focal ~= nil then
        if type(focal) ~= "table" or Json.isArray(focal) then
            Errors.raise("invalid_params", "focal_range must be an object with near and far")
        end
        near = Errors.int(focal, "near", 0, 100, nil, true)
        far = Errors.int(focal, "far", 0, 100, nil, true)
        if near >= far then
            Errors.raise("invalid_params", "focal_range.near must be below focal_range.far")
        end
    end
    if enabled == nil and amount == nil and catEye == nil and boost == nil and bokeh == nil and focal == nil then
        Errors.raise("invalid_params", "Give at least one of enabled, amount, cat_eye, highlights_boost, bokeh, focal_range")
    end
    local focalWant = near and { near - 80, near, far, far + 80 } or nil
    local sliders = {
        { param = "LensBlurAmount", value = amount, field = "BlurAmount", key = "amount" },
        { param = "LensBlurCatEye", value = catEye, field = "CatEyeAmount", key = "cat_eye" },
        { param = "LensBlurHighlightsBoost", value = boost, field = "HighlightsBoost", key = "highlights_boost" },
    }
    local anyValue = amount ~= nil or catEye ~= nil or boost ~= nil or bokeh ~= nil or focal ~= nil
    return DevelopAction.run(params, ctx, {
        op = "set_lens_blur",
        label = "Lens Blur",
        feature = "lens_blur",
        maxPhotos = Constants.LIMITS.set_lens_blur,
        minSeconds = Constants.MIN_SECONDS.set_lens_blur,
        needsOriginal = true,
        checkProcessVersion = true,
        aiTool = true,
        readState = lensBlurState,
        isUnchanged = function(s)
            local on = isOn(s.active)
            if enabled == false and not anyValue then
                return not on
            end
            if not on then
                return false
            end
            if enabled == false then
                return false
            end
            for _, sl in ipairs(sliders) do
                if sl.value ~= nil and tonumber(s[sl.key]) ~= sl.value then
                    return false
                end
            end
            if bokeh and s.bokeh ~= bokeh then
                return false
            end
            if focalWant and not focalMatches(s.focal_range, focalWant) then
                return false
            end
            return true
        end,
        unchangedMessage = "Lens Blur already has the requested values",
        apply = function(s, ac)
            local photo = ac.photo
            local function waitActive(want, seconds)
                return Safety.poll(seconds, 0.25, function() return isOn(getValue("LensBlurActive")) == want end)
                    and true or false
            end
            local function savedField(field)
                local dev = Safety.read(photo)
                local lb = dev and dev.LensBlur
                if type(lb) ~= "table" then
                    return nil, false
                end
                return lb[field], lb[field] ~= nil
            end
            if (anyValue or enabled == true) and not isOn(s.active) then
                LrDevelopController.setValue("LensBlurActive", true)
                if waitActive(true, 2) then
                    ac.data.activation = "boolean"
                else
                    LrTasks.pcall(LrDevelopController.setValue, "LensBlurActive", 1)
                    ac.data.activation = "number"
                end
                Log.debug("lens blur activation=" .. ac.data.activation)
                if not waitActive(true, 20) then
                    Errors.raise("not_saved", "Lightroom did not turn Lens Blur on; earlier changes may remain")
                end
                LrTasks.pcall(LrDevelopController.stopTracking, false)
            end
            for _, sl in ipairs(sliders) do
                if sl.value ~= nil then
                    local v = sl.value
                    local lo, hi = getRange(sl.param)
                    if lo then
                        local c = Whitelist.clamp(v, lo, hi)
                        if c ~= v then
                            ac.res.adjusted[#ac.res.adjusted + 1] = { key = sl.key, requested = v, used = c,
                                reason = "controller_range" }
                            v = c
                        end
                    end
                    LrDevelopController.setValue(sl.param, v)
                    LrTasks.pcall(LrDevelopController.stopTracking, false)
                    LrTasks.sleep(5)
                    local ok = Safety.poll(10, 0.25, function()
                        local cur = tonumber(getValue(sl.param))
                        if not cur or math.abs(cur - v) > 0.5 then
                            return false
                        end
                        local saved, exists = savedField(sl.field)
                        if exists and tonumber(saved) then
                            return math.abs(tonumber(saved) - v) <= 0.001
                        end
                        return true
                    end)
                    if not ok then
                        Errors.raise("not_saved", "Lightroom did not save " .. sl.param .. "; earlier changes may remain")
                    end
                end
            end
            if focalWant then
                local text = string.format("%.10g %.10g %.10g %.10g", focalWant[1], focalWant[2], focalWant[3],
                    focalWant[4])
                LrTasks.pcall(LrDevelopController.setValue, "LensBlurFocalRange", text)
                LrTasks.pcall(LrDevelopController.stopTracking, false)
                LrTasks.sleep(5)
                local ok = Safety.poll(10, 0.25, function()
                    if focalMatches(getValue("LensBlurFocalRange"), focalWant) then
                        return true
                    end
                    local saved = savedField("FocalRange")
                    return saved ~= nil and focalMatches(saved, focalWant)
                end)
                ac.data.focalApplied = ok and true or false
                if not ok then
                    Log.debug("lens blur focal range not confirmed")
                    ac.res.not_applied[#ac.res.not_applied + 1] = { key = "focal_range", requested = text,
                        after = Json.null, reason = "not_saved" }
                end
            end
            if bokeh then
                LrDevelopController.setLensBlurBokeh(bokeh)
                LrTasks.pcall(LrDevelopController.stopTracking, false)
                local ok = Safety.poll(10, 0.25, function()
                    local okB, b = LrTasks.pcall(LrDevelopController.getSelectedLensBlurBokeh)
                    return okB and b == bokeh
                end)
                if not ok then
                    Errors.raise("not_saved", "Lightroom did not save the bokeh shape; earlier changes may remain")
                end
            end
            if enabled == false then
                LrDevelopController.setValue("LensBlurActive", false)
                if not waitActive(false, 2) then
                    LrTasks.pcall(LrDevelopController.setValue, "LensBlurActive", 0)
                end
                if not waitActive(false, 20) then
                    Errors.raise("not_saved", "Lightroom did not turn Lens Blur off; earlier changes may remain")
                end
                LrTasks.pcall(LrDevelopController.stopTracking, false)
            end
        end,
        confirmPanel = function() return true end,
        panelSeconds = 0,
        partialReason = "not_saved",
        expectedKeys = {},
        extraName = "lens_blur",
        extra = function(ac)
            local focalApplied = Json.null
            if focalWant then
                focalApplied = ac.data.focalApplied == true
            end
            return { before = stateForJson(ac.stateBefore), after = stateForJson(ac.stateAfter or ac.stateBefore),
                focal_range_applied = focalApplied }
        end,
    })
end

local SWATCH_FIELDS = {
    { "src_hue", "SrcHue", 0, 6 }, { "src_sat", "SrcSat", 0, 1 }, { "src_lum", "SrcLum", 0, 1 },
    { "hue_shift", "HueShift", -1, 1 }, { "sat_scale", "SatScale", -1, 1 }, { "lum_scale", "LumScale", -1, 1 },
    { "variance", "Variance", -1, 1 }, { "range_amount", "RangeAmount", 0, 1 },
}
local RANGE_FIELDS = { { "hue_range", "HueRange" }, { "sat_range", "SatRange" }, { "lum_range", "LumRange" } }
local RANGE_PARTS = { { "lower_none", "LowerNone" }, { "lower_full", "LowerFull" }, { "upper_full", "UpperFull" },
    { "upper_none", "UpperNone" } }

local function swatchNumber(sw, key, lo, hi)
    local v = sw[key]
    if v == nil then
        return nil
    end
    if v == Json.null then
        Errors.raise("invalid_type", "swatch." .. key .. " must not be null", { key = key, expected = "number" })
    end
    if type(v) ~= "number" or not Whitelist.isFiniteNumber(v) then
        Errors.raise("invalid_type", "swatch." .. key .. " must be a number", { key = key, expected = "number" })
    end
    if v < lo or v > hi then
        Errors.raise("invalid_params", "swatch." .. key .. " must be between " .. lo .. " and " .. hi)
    end
    return v
end

local function parseSwatch(sw, action)
    if not Whitelist.isObject(sw) then
        Errors.raise("invalid_params", "swatch must be an object")
    end
    local known = {}
    for _, f in ipairs(SWATCH_FIELDS) do
        known[f[1]] = true
    end
    for _, f in ipairs(RANGE_FIELDS) do
        known[f[1]] = true
    end
    for k in pairs(sw) do
        if not known[k] then
            Errors.raise("invalid_params", "Unknown swatch field: " .. tostring(k))
        end
    end
    local given = {}
    for _, f in ipairs(SWATCH_FIELDS) do
        local v = swatchNumber(sw, f[1], f[3], f[4])
        if v ~= nil then
            given[#given + 1] = { pub = f[1], sdk = f[2], value = v }
        end
    end
    for _, rf in ipairs(RANGE_FIELDS) do
        local r = sw[rf[1]]
        if r ~= nil then
            if not Whitelist.isObject(r) then
                Errors.raise("invalid_type", "swatch." .. rf[1] .. " must be an object", { key = rf[1], expected = "object" })
            end
            local vals = {}
            local sdk = {}
            for _, part in ipairs(RANGE_PARTS) do
                local v = swatchNumber(r, part[1], 0, 1)
                if v == nil then
                    Errors.raise("invalid_params", "swatch." .. rf[1] .. "." .. part[1] .. " is required")
                end
                vals[#vals + 1] = v
                sdk[part[2]] = v
            end
            for i = 2, 4 do
                if vals[i] < vals[i - 1] then
                    Errors.raise("invalid_params", "swatch." .. rf[1] .. " must be ordered lower_none <= lower_full <= upper_full <= upper_none")
                end
            end
            given[#given + 1] = { pub = rf[1], sdk = rf[2], value = sdk, range = true }
        end
    end
    if action == "add" then
        for _, req in ipairs({ "src_hue", "src_sat", "src_lum" }) do
            if sw[req] == nil then
                Errors.raise("invalid_params", "swatch." .. req .. " is required for add")
            end
        end
    end
    if #given == 0 then
        Errors.raise("invalid_params", "swatch has no fields")
    end
    return given
end

local function fieldMatches(current, g)
    if type(current) ~= "table" then
        return false
    end
    local cur = current[g.sdk]
    if g.range then
        if type(cur) ~= "table" then
            return false
        end
        for k, v in pairs(g.value) do
            if type(tonumber(cur[k])) ~= "number" or math.abs(tonumber(cur[k]) - v) > 0.001 then
                return false
            end
        end
        return true
    end
    return type(tonumber(cur)) == "number" and math.abs(tonumber(cur) - g.value) <= 0.001
end

local function copySwatch(sw)
    local out = {}
    if type(sw) ~= "table" then
        return out
    end
    for _, f in ipairs(SWATCH_FIELDS) do
        if sw[f[2]] ~= nil then
            out[f[2]] = sw[f[2]]
        end
    end
    for _, rf in ipairs(RANGE_FIELDS) do
        if type(sw[rf[2]]) == "table" then
            local r = {}
            for _, part in ipairs(RANGE_PARTS) do
                r[part[2]] = sw[rf[2]][part[2]]
            end
            out[rf[2]] = r
        end
    end
    return out
end

local function pointColors()
    local v = getValue("PointColors")
    if type(v) == "table" then
        return v
    end
    return {}
end

function CmdDevelopTools.setPointColor(params, ctx)
    local action = Errors.enum(params, "action", { "add", "update" }, nil, true)
    local index = Errors.int(params, "index", 1, 8, nil)
    if action == "update" and index == nil then
        Errors.raise("invalid_params", "index is required for update")
    end
    if action == "add" and index ~= nil then
        Errors.raise("invalid_params", "index is not allowed for add")
    end
    local sw = Errors.getParam(params, "swatch")
    if sw == nil then
        Errors.raise("invalid_params", "swatch is required")
    end
    local given = parseSwatch(sw, action)
    local function swatchTable()
        local t = {}
        for _, g in ipairs(given) do
            t[g.sdk] = g.value
        end
        return t
    end
    local function appliedSnake(current)
        local out = {}
        if type(current) ~= "table" then
            return out
        end
        for _, f in ipairs(SWATCH_FIELDS) do
            if tonumber(current[f[2]]) then
                out[f[1]] = tonumber(current[f[2]])
            end
        end
        for _, rf in ipairs(RANGE_FIELDS) do
            if type(current[rf[2]]) == "table" then
                local r = {}
                for _, part in ipairs(RANGE_PARTS) do
                    r[part[1]] = nn(tonumber(current[rf[2]][part[2]]))
                end
                out[rf[1]] = r
            end
        end
        return out
    end
    ctx.logInfo = "action=" .. action
    return DevelopAction.run(params, ctx, {
        op = "set_point_color",
        label = "Point Color",
        feature = "point_color",
        maxPhotos = Constants.LIMITS.set_point_color,
        minSeconds = Constants.MIN_SECONDS.set_point_color,
        needsOriginal = false,
        checkProcessVersion = true,
        readState = function()
            local okS, sel = LrTasks.pcall(LrDevelopController.getSelectedPointColorSwatchIndex, false)
            return { list = pointColors(), selected = okS and sel or nil }
        end,
        unavailable = function(s)
            if action == "add" and #s.list >= 8 then
                return "Point Color already has 8 swatches (Lightroom's maximum)"
            end
            if action == "update" and index > #s.list then
                return "There is no swatch at index " .. index
            end
            return nil
        end,
        isUnchanged = function(s)
            if action ~= "update" then
                return false
            end
            local cur = s.list[index]
            for _, g in ipairs(given) do
                if not fieldMatches(cur, g) then
                    return false
                end
            end
            return true
        end,
        unchangedMessage = "The swatch already has these values",
        apply = function(s, ac)
            ac.data.countBefore = #s.list
            if action == "add" then
                local ok, msg = LrDevelopController.addPointColorSwatch(swatchTable(), false)
                if ok ~= true then
                    Errors.raise("sdk_error", "Lightroom did not add the swatch: " .. tostring(msg))
                end
                local grew = Safety.poll(3, 0.25, function() return #pointColors() == #s.list + 1 end)
                if not grew then
                    Errors.raise("sdk_error",
                        "Lightroom selected an existing swatch with the same source color instead of adding one; nothing new was added")
                end
                ac.data.index = #s.list + 1
            else
                LrDevelopController.selectPointColorSwatch(index, false)
                local selected = Safety.poll(4, 0.25, function()
                    local okS, sel = LrTasks.pcall(LrDevelopController.getSelectedPointColorSwatchIndex, false)
                    return okS and tonumber(sel) == index
                end)
                if not selected then
                    Errors.raise("sdk_error", "Lightroom did not select swatch " .. index)
                end
                local merged = copySwatch(s.list[index])
                for _, g in ipairs(given) do
                    merged[g.sdk] = g.value
                end
                LrDevelopController.updateSelectedPointColorSwatch(merged, false)
                ac.data.index = index
                for _ = 1, 2 do
                    local cur = pointColors()[index]
                    local all = true
                    for _, g in ipairs(given) do
                        if not fieldMatches(cur, g) then
                            all = false
                        end
                    end
                    if all then
                        break
                    end
                    LrTasks.sleep(0.5)
                end
            end
            LrTasks.pcall(LrDevelopController.stopTracking, false)
            LrTasks.sleep(0.5)
        end,
        confirmPanel = function(s, ac)
            local idx = ac.data.index
            if not idx then
                return false
            end
            local cur = s.list[idx]
            for _, g in ipairs(given) do
                if not fieldMatches(cur, g) then
                    return false
                end
            end
            return true
        end,
        panelSeconds = 3,
        expectedKeys = {},
        extraName = "point_color",
        extra = function(ac)
            local after = ac.stateAfter or ac.stateBefore or { list = {} }
            local idx = ac.data.index or index
            return {
                action = action,
                index = nn(idx),
                swatch_count_before = nn(ac.data.countBefore or (ac.stateBefore and #ac.stateBefore.list)),
                swatch_count_after = #after.list,
                swatch = idx and appliedSnake(after.list[idx]) or Json.null,
            }
        end,
    })
end

return CmdDevelopTools
