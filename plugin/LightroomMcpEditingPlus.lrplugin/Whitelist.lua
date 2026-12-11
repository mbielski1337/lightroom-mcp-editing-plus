local Errors = require "Errors"
local Json = require "Json"

local Whitelist = {}

local KEYS = {}
local BY_KEY = {}

local function add(key, typ, lo, hi, ctl, path, group, extra)
    local e = { key = key, type = typ, lo = lo, hi = hi, ctl = ctl, path = path, group = group }
    if typ ~= "ctl" then
        e.storage = key
    end
    if extra then
        for k, v in pairs(extra) do
            e[k] = v
        end
    end
    KEYS[#KEYS + 1] = e
    BY_KEY[key] = e
    return e
end

local WB_KELVIN = { "As Shot", "Auto", "Daylight", "Cloudy", "Shade", "Tungsten", "Fluorescent", "Flash", "Custom" }
local WB_RELATIVE = { "As Shot", "Auto", "Custom" }

local function nameMap(list)
    local m = {}
    for _, v in ipairs(list) do
        m[v] = v
    end
    return m
end

add("WhiteBalance", "enum", nil, nil, nil, "catalog", "whiteBalance",
    { values = WB_KELVIN, map = nameMap(WB_KELVIN), wb = "mode" })
add("Temperature", "number", nil, nil, "Temperature", "both", "whiteBalance", { wb = "temperature" })
add("Tint", "number", nil, nil, "Tint", "both", "whiteBalance", { wb = "tint" })
add("Exposure2012", "number", -5, 5, "Exposure", "both", "exposure", { tol = 0.005 })
add("Contrast2012", "int", -100, 100, "Contrast", "both", "contrast")
add("Highlights2012", "int", -100, 100, "Highlights", "both", "highlights")
add("Shadows2012", "int", -100, 100, "Shadows", "both", "shadows")
add("Whites2012", "int", -100, 100, "Whites", "both", "whites")
add("Blacks2012", "int", -100, 100, "Blacks", "both", "blacks")
add("Texture", "int", -100, 100, "Texture", "both", "texture")
add("Clarity2012", "int", -100, 100, "Clarity", "both", "clarity")
add("Dehaze", "int", -100, 100, "Dehaze", "both", "dehaze")
add("Vibrance", "int", -100, 100, "Vibrance", "both", "vibrance")
add("Saturation", "int", -100, 100, "Saturation", "both", "saturation")
add("ParametricShadows", "int", -100, 100, "ParametricShadows", "both", "parametricCurve")
add("ParametricDarks", "int", -100, 100, "ParametricDarks", "both", "parametricCurve")
add("ParametricLights", "int", -100, 100, "ParametricLights", "both", "parametricCurve")
add("ParametricHighlights", "int", -100, 100, "ParametricHighlights", "both", "parametricCurve")
add("ParametricShadowSplit", "int", 0, 100, "ParametricShadowSplit", "both", "parametricCurve", { split = 1 })
add("ParametricMidtoneSplit", "int", 0, 100, "ParametricMidtoneSplit", "both", "parametricCurve", { split = 2 })
add("ParametricHighlightSplit", "int", 0, 100, "ParametricHighlightSplit", "both", "parametricCurve", { split = 3 })
local CURVE_NAMES = { "Linear", "Medium Contrast", "Strong Contrast", "Custom" }
add("ToneCurveName2012", "enum", nil, nil, nil, "catalog", "pointCurve",
    { values = CURVE_NAMES, map = nameMap(CURVE_NAMES) })
add("ToneCurvePV2012", "curve", nil, nil, nil, "catalog", "pointCurve")
add("ToneCurvePV2012Red", "curve", nil, nil, nil, "catalog", "pointCurve")
add("ToneCurvePV2012Green", "curve", nil, nil, nil, "catalog", "pointCurve")
add("ToneCurvePV2012Blue", "curve", nil, nil, nil, "catalog", "pointCurve")

local COLORS = { "Red", "Orange", "Yellow", "Green", "Aqua", "Blue", "Purple", "Magenta" }
for _, prefix in ipairs({ "HueAdjustment", "SaturationAdjustment", "LuminanceAdjustment" }) do
    for _, c in ipairs(COLORS) do
        add(prefix .. c, "int", -100, 100, prefix .. c, "both", "colorAdjustments")
    end
end
for _, c in ipairs(COLORS) do
    add("GrayMixer" .. c, "int", -100, 100, "GrayMixer" .. c, "both", "grayMixer")
end

local function cg(key, lo, hi)
    add(key, "int", lo, hi, key, "both", "colorGrading")
end
cg("SplitToningShadowHue", 0, 359)
cg("SplitToningShadowSaturation", 0, 100)
cg("ColorGradeShadowLum", -100, 100)
cg("ColorGradeMidtoneHue", 0, 359)
cg("ColorGradeMidtoneSat", 0, 100)
cg("ColorGradeMidtoneLum", -100, 100)
cg("SplitToningHighlightHue", 0, 359)
cg("SplitToningHighlightSaturation", 0, 100)
cg("ColorGradeHighlightLum", -100, 100)
cg("ColorGradeGlobalHue", 0, 359)
cg("ColorGradeGlobalSat", 0, 100)
cg("ColorGradeGlobalLum", -100, 100)
cg("SplitToningBalance", -100, 100)
cg("ColorGradeBlending", 0, 100)

add("Sharpness", "int", 0, 150, "Sharpness", "both", "sharpness")
add("SharpenRadius", "number", 0.5, 3.0, "SharpenRadius", "both", "sharpness", { tol = 0.005 })
add("SharpenDetail", "int", 0, 100, "SharpenDetail", "both", "sharpness")
add("SharpenEdgeMasking", "int", 0, 100, "SharpenEdgeMasking", "both", "sharpness")
add("LuminanceSmoothing", "int", 0, 100, "LuminanceSmoothing", "both", "luminanceNR")
add("LuminanceNoiseReductionDetail", "int", 0, 100, "LuminanceNoiseReductionDetail", "both", "luminanceNR")
add("LuminanceNoiseReductionContrast", "int", 0, 100, "LuminanceNoiseReductionContrast", "both", "luminanceNR")
add("ColorNoiseReduction", "int", 0, 100, "ColorNoiseReduction", "both", "chrominanceNR")
add("ColorNoiseReductionDetail", "int", 0, 100, "ColorNoiseReductionDetail", "both", "chrominanceNR")
add("ColorNoiseReductionSmoothness", "int", 0, 100, "ColorNoiseReductionSmoothness", "both", "chrominanceNR")
add("LensProfileEnable", "switch", nil, nil, "LensProfileEnable", "both", "lensProfile")
add("LensProfileDistortionScale", "int", 0, 200, "LensProfileDistortionScale", "both", "lensProfile")
add("LensProfileVignettingScale", "int", 0, 200, "LensProfileVignettingScale", "both", "lensProfile")
add("AutoLateralCA", "switch", nil, nil, "AutoLateralCA", "both", "chromaticAberration")
add("DefringePurpleAmount", "int", 0, 20, "DefringePurpleAmount", "both", "chromaticAberration")
add("DefringeGreenAmount", "int", 0, 20, "DefringeGreenAmount", "both", "chromaticAberration")
add("LensManualDistortionAmount", "int", -100, 100, "LensManualDistortionAmount", "both", "lensDistort")
add("VignetteAmount", "int", -100, 100, "VignetteAmount", "both", "lensVignette")
add("VignetteMidpoint", "int", 0, 100, "VignetteMidpoint", "both", "lensVignette")
local UPRIGHT = { "Off", "Auto", "Level", "Vertical", "Full" }
add("PerspectiveUpright", "enum", nil, nil, "PerspectiveUpright", "both", "upright",
    { values = UPRIGHT, map = { Off = 0, Auto = 1, Level = 2, Vertical = 3, Full = 4 }, perspective = true })
add("PerspectiveVertical", "int", -100, 100, "PerspectiveVertical", "both", "manualTransform", { perspective = true })
add("PerspectiveHorizontal", "int", -100, 100, "PerspectiveHorizontal", "both", "manualTransform", { perspective = true })
add("PerspectiveRotate", "number", -10, 10, "PerspectiveRotate", "both", "manualTransform", { tol = 0.005, perspective = true })
add("PerspectiveScale", "int", 50, 150, "PerspectiveScale", "both", "manualTransform", { perspective = true })
add("PerspectiveAspect", "int", -100, 100, "PerspectiveAspect", "both", "manualTransform", { perspective = true })
add("PerspectiveX", "number", -100, 100, "PerspectiveX", "both", "manualTransform", { tol = 0.005, perspective = true })
add("PerspectiveY", "number", -100, 100, "PerspectiveY", "both", "manualTransform", { tol = 0.005, perspective = true })
add("CropAngle", "number", -45, 45, "straightenAngle", "both", "cropAngle", { tol = 0.005 })
add("PostCropVignetteAmount", "int", -100, 100, "PostCropVignetteAmount", "both", "postCropVignette")
add("PostCropVignetteMidpoint", "int", 0, 100, "PostCropVignetteMidpoint", "both", "postCropVignette")
add("PostCropVignetteFeather", "int", 0, 100, "PostCropVignetteFeather", "both", "postCropVignette")
add("PostCropVignetteRoundness", "int", -100, 100, "PostCropVignetteRoundness", "both", "postCropVignette")
local VIG_STYLES = { "Highlight Priority", "Color Priority", "Paint Overlay" }
add("PostCropVignetteStyle", "enum", nil, nil, "PostCropVignetteStyle", "both", "postCropVignette",
    { values = VIG_STYLES, map = { ["Highlight Priority"] = 1, ["Color Priority"] = 2, ["Paint Overlay"] = 3 } })
add("PostCropVignetteHighlightContrast", "int", 0, 100, "PostCropVignetteHighlightContrast", "both", "postCropVignette")
add("GrainAmount", "int", 0, 100, "GrainAmount", "both", "grain")
add("GrainSize", "int", 0, 100, "GrainSize", "both", "grain")
add("GrainFrequency", "int", 0, 100, "GrainFrequency", "both", "grain")
for _, k in ipairs({ "Glow", "GlowStyle", "GlowRange", "GlowSpread", "GlowWarmth", "GlowDirection",
    "GlowDirectionalSoftness" }) do
    add(k, "ctl", nil, nil, k, "controller", "effects")
end
add("ConvertToGrayscale", "bool", nil, nil, nil, "catalog", "look")
add("ProfileAmount", "ctl", nil, nil, "ProfileAmount", "controller", "look")
add("ShadowTint", "int", -100, 100, "ShadowTint", "both", "calibration")
add("RedHue", "int", -100, 100, "RedHue", "both", "calibration")
add("RedSaturation", "int", -100, 100, "RedSaturation", "both", "calibration")
add("GreenHue", "int", -100, 100, "GreenHue", "both", "calibration")
add("GreenSaturation", "int", -100, 100, "GreenSaturation", "both", "calibration")
add("BlueHue", "int", -100, 100, "BlueHue", "both", "calibration")
add("BlueSaturation", "int", -100, 100, "BlueSaturation", "both", "calibration")
add("CurveRefineSaturation", "int", 0, 100, "CurveRefineSaturation", "both", "pointCurve")

Whitelist.KEYS = KEYS
Whitelist.BY_KEY = BY_KEY
Whitelist.COUNT = #KEYS
Whitelist.WB_KELVIN = WB_KELVIN
Whitelist.WB_RELATIVE = WB_RELATIVE

local WB_RANGES = {
    kelvin = { temperature = { 2000, 50000 }, tint = { -150, 150 } },
    relative = { temperature = { -100, 100 }, tint = { -100, 100 } },
}

local STORAGE_TO_ENTRY = {}
for _, e in ipairs(KEYS) do
    if e.storage then
        STORAGE_TO_ENTRY[e.storage] = e
    end
end
STORAGE_TO_ENTRY.IncrementalTemperature = BY_KEY.Temperature
STORAGE_TO_ENTRY.IncrementalTint = BY_KEY.Tint

local LOCAL = {
    { "local_Temperature", 0 }, { "local_Tint", 0 }, { "local_Exposure", 0 }, { "local_Contrast", 0 },
    { "local_Highlights", 0 }, { "local_Shadows", 0 }, { "local_Whites", 0 }, { "local_Blacks", 0 },
    { "local_Texture", 0 }, { "local_Clarity", 0 }, { "local_Dehaze", 0 }, { "local_Hue", 0 },
    { "local_Saturation", 0 }, { "local_Sharpness", 0 }, { "local_LuminanceNoise", 0 }, { "local_Moire", 0 },
    { "local_Defringe", 0 }, { "local_Grain", 0 }, { "local_RefineSaturation", nil },
    { "local_ToningHue", nil }, { "local_ToningSaturation", 0 }, { "local_Amount", nil },
    { "local_ColorgradeShadowHue", nil }, { "local_ColorgradeShadowSat", 0 }, { "local_ColorgradeShadowLum", 0 },
    { "local_ColorgradeMidtoneHue", nil }, { "local_ColorgradeMidtoneSat", 0 }, { "local_ColorgradeMidtoneLum", 0 },
    { "local_ColorgradeHighlightHue", nil }, { "local_ColorgradeHighlightSat", 0 },
    { "local_ColorgradeHighlightLum", 0 }, { "local_ColorgradeGlobalHue", nil }, { "local_ColorgradeGlobalSat", 0 },
    { "local_ColorgradeGlobalLum", 0 }, { "local_ColorgradeBlending", nil }, { "local_ColorgradeBalance", 0 },
}

Whitelist.LOCAL = {}
Whitelist.LOCAL_BY_KEY = {}
for i, pair in ipairs(LOCAL) do
    local e = { key = pair[1], neutral = pair[2], index = i }
    Whitelist.LOCAL[i] = e
    Whitelist.LOCAL_BY_KEY[pair[1]] = e
end

local function isFiniteNumber(v)
    return type(v) == "number" and v == v and v ~= math.huge and v ~= -math.huge
end

Whitelist.isFiniteNumber = isFiniteNumber

local function isObject(t)
    return type(t) == "table" and t ~= Json.null and not Json.isArray(t)
end

Whitelist.isObject = isObject

local function countKeys(t)
    local n = 0
    for _ in pairs(t) do
        n = n + 1
    end
    return n
end

local function allowedText(list)
    return Json.array({ unpack(list) })
end

local function checkCurve(key, v)
    if not Json.isArray(v) then
        Errors.raise("invalid_type", "Wrong type for " .. key .. ": expected curve", { key = key, expected = "curve" })
    end
    local n = #v
    if countKeys(v) ~= n or n < 2 or n > 32 then
        Errors.raise("invalid_type", "Wrong type for " .. key .. ": expected 2 to 32 [input, output] pairs",
            { key = key, expected = "curve" })
    end
    for i = 1, n do
        local pt = v[i]
        if not Json.isArray(pt) or countKeys(pt) ~= 2 or #pt ~= 2 then
            Errors.raise("invalid_type", "Wrong type for " .. key .. ": each point must be [input, output]",
                { key = key, expected = "curve" })
        end
        for j = 1, 2 do
            local c = pt[j]
            if type(c) ~= "number" or not isFiniteNumber(c) or c ~= math.floor(c) then
                Errors.raise("invalid_type", "Wrong type for " .. key .. ": points must be integers",
                    { key = key, expected = "curve" })
            end
        end
    end
    for i = 1, n do
        local pt = v[i]
        if pt[1] < 0 or pt[1] > 255 or pt[2] < 0 or pt[2] > 255 then
            Errors.raise("invalid_value", "Curve values of " .. key .. " must be between 0 and 255", { key = key })
        end
        if i > 1 and pt[1] <= v[i - 1][1] then
            Errors.raise("invalid_value", "Curve inputs of " .. key .. " must be strictly increasing", { key = key })
        end
    end
    if v[1][1] ~= 0 or v[n][1] ~= 255 then
        Errors.raise("invalid_value", "Curve " .. key .. " must start at input 0 and end at input 255", { key = key })
    end
end

function Whitelist.validateSettings(settings)
    if not isObject(settings) then
        Errors.raise("invalid_params", "settings must be an object")
    end
    local n = countKeys(settings)
    if n < 1 or n > #KEYS then
        Errors.raise("invalid_params", "settings must have 1 to " .. #KEYS .. " keys")
    end
    local unknown = {}
    for k in pairs(settings) do
        if type(k) ~= "string" or not BY_KEY[k] then
            unknown[#unknown + 1] = tostring(k)
        end
    end
    if #unknown > 0 then
        table.sort(unknown)
        Errors.raise("unknown_key", "Unknown develop setting: " .. table.concat(unknown, ", "),
            { keys = Json.array(unknown) })
    end
    for _, e in ipairs(KEYS) do
        local v = settings[e.key]
        if v ~= nil then
            local t = e.type
            if v == Json.null then
                local expected = (t == "enum") and "string" or ((t == "bool" or t == "switch") and "boolean")
                    or (t == "curve" and "curve") or "number"
                Errors.raise("invalid_type", "Wrong type for " .. e.key .. ": null is not allowed",
                    { key = e.key, expected = expected })
            end
            if t == "int" or t == "number" or t == "ctl" then
                if type(v) ~= "number" then
                    Errors.raise("invalid_type", "Wrong type for " .. e.key .. ": expected number",
                        { key = e.key, expected = "number" })
                end
                if not isFiniteNumber(v) then
                    Errors.raise("invalid_value", "Value of " .. e.key .. " must be finite", { key = e.key })
                end
            elseif t == "enum" then
                if type(v) ~= "string" then
                    Errors.raise("invalid_type", "Wrong type for " .. e.key .. ": expected string",
                        { key = e.key, expected = "string" })
                end
                if e.map[v] == nil then
                    Errors.raise("invalid_value", "Value not allowed for " .. e.key .. ": " .. v,
                        { key = e.key, allowed = allowedText(e.values) })
                end
            elseif t == "bool" or t == "switch" then
                if type(v) ~= "boolean" then
                    Errors.raise("invalid_type", "Wrong type for " .. e.key .. ": expected boolean",
                        { key = e.key, expected = "boolean" })
                end
            elseif t == "curve" then
                checkCurve(e.key, v)
            end
        end
    end
    if settings.Temperature ~= nil or settings.Tint ~= nil then
        if settings.WhiteBalance == nil then
            Errors.raise("wb_mode_required", "Temperature and Tint need WhiteBalance \"Custom\"")
        end
        if settings.WhiteBalance ~= "Custom" then
            Errors.raise("wb_conflict", "Temperature and Tint need WhiteBalance \"Custom\", not \"" ..
                tostring(settings.WhiteBalance) .. "\"")
        end
    end
    local s1, s2, s3 = settings.ParametricShadowSplit, settings.ParametricMidtoneSplit, settings.ParametricHighlightSplit
    local order = {}
    if s1 ~= nil then order[#order + 1] = s1 end
    if s2 ~= nil then order[#order + 1] = s2 end
    if s3 ~= nil then order[#order + 1] = s3 end
    for i = 2, #order do
        if order[i] <= order[i - 1] then
            Errors.raise("invalid_value", "Split values must increase: Shadow < Midtone < Highlight")
        end
    end
    return settings
end

function Whitelist.validateAdjustments(adj)
    if not isObject(adj) then
        Errors.raise("invalid_params", "adjustments must be an object")
    end
    local n = countKeys(adj)
    if n < 1 or n > #Whitelist.LOCAL then
        Errors.raise("invalid_params", "adjustments must have 1 to " .. #Whitelist.LOCAL .. " keys")
    end
    local unknown = {}
    for k in pairs(adj) do
        if type(k) ~= "string" or not Whitelist.LOCAL_BY_KEY[k] then
            unknown[#unknown + 1] = tostring(k)
        end
    end
    if #unknown > 0 then
        table.sort(unknown)
        Errors.raise("unknown_key", "Unknown local adjustment: " .. table.concat(unknown, ", "),
            { keys = Json.array(unknown) })
    end
    for _, e in ipairs(Whitelist.LOCAL) do
        local v = adj[e.key]
        if v ~= nil then
            if v == Json.null or type(v) ~= "number" then
                Errors.raise("invalid_type", "Wrong type for " .. e.key .. ": expected number",
                    { key = e.key, expected = "number" })
            end
            if not isFiniteNumber(v) then
                Errors.raise("invalid_value", "Value of " .. e.key .. " must be finite", { key = e.key })
            end
        end
    end
    return adj
end

function Whitelist.stripMaskKeys(t)
    local out = {}
    for k, v in pairs(t) do
        if k ~= "MaskGroupBasedCorrections" and k ~= "EnableMaskGroupBasedCorrections" then
            out[k] = v
        end
    end
    return out
end

function Whitelist.wbStorageKey(e, scale)
    if e.wb == "temperature" then
        return scale == "kelvin" and "Temperature" or "IncrementalTemperature"
    elseif e.wb == "tint" then
        return scale == "kelvin" and "Tint" or "IncrementalTint"
    end
    return e.storage
end

function Whitelist.storageKeyFor(e, scale)
    if e.wb == "temperature" or e.wb == "tint" then
        return Whitelist.wbStorageKey(e, scale)
    end
    return e.storage
end

function Whitelist.entryForStorage(storageKey)
    return STORAGE_TO_ENTRY[storageKey]
end

function Whitelist.isWhitelistedStorage(storageKey)
    return STORAGE_TO_ENTRY[storageKey] ~= nil
end

function Whitelist.publicName(storageKey)
    if storageKey == "IncrementalTemperature" then
        return "Temperature"
    elseif storageKey == "IncrementalTint" then
        return "Tint"
    end
    return storageKey
end

function Whitelist.tolerance(e, scale, lo, hi)
    if not e then
        return nil
    end
    if e.type == "ctl" then
        if type(lo) == "number" and type(hi) == "number" then
            return math.max(0.005, (hi - lo) / 1000)
        end
        return 0.005
    end
    if e.wb == "temperature" then
        return scale == "kelvin" and 1 or 0.5
    end
    if e.wb == "tint" then
        return 0.5
    end
    if e.tol then
        return e.tol
    end
    if e.type == "int" or e.type == "enum" or e.type == "switch" then
        return 0.5
    end
    return nil
end

function Whitelist.flattenCurve(pairsList)
    local flat = {}
    for _, pt in ipairs(pairsList) do
        flat[#flat + 1] = pt[1]
        flat[#flat + 1] = pt[2]
    end
    return flat
end

function Whitelist.curvePairs(v)
    if type(v) ~= "table" then
        return v
    end
    if type(v[1]) == "table" then
        local out = Json.array({})
        for i, pt in ipairs(v) do
            out[i] = Json.array({ pt[1], pt[2] })
        end
        return out
    end
    local out = Json.array({})
    local i = 1
    while v[i] ~= nil and v[i + 1] ~= nil do
        out[#out + 1] = Json.array({ v[i], v[i + 1] })
        i = i + 2
    end
    return out
end

function Whitelist.toPublicValue(e, stored)
    if stored == nil then
        return nil
    end
    if e.type == "enum" then
        for name, sv in pairs(e.map) do
            if sv == stored or (type(sv) == "number" and tonumber(stored) == sv) then
                return name
            end
        end
        return stored
    elseif e.type == "switch" then
        if stored == true or stored == 1 then
            return true
        elseif stored == false or stored == 0 then
            return false
        end
        return stored
    elseif e.type == "curve" then
        return Whitelist.curvePairs(stored)
    end
    return stored
end

function Whitelist.publicSettings(dev, scale)
    local out = {}
    if type(dev) ~= "table" then
        return out
    end
    for _, e in ipairs(KEYS) do
        if e.type ~= "ctl" then
            local sk = Whitelist.storageKeyFor(e, scale)
            local v = dev[sk]
            if v ~= nil then
                out[e.key] = Whitelist.toPublicValue(e, v)
            end
        end
    end
    return out
end

function Whitelist.storageKeySet()
    local set = {}
    for k in pairs(STORAGE_TO_ENTRY) do
        set[k] = true
    end
    return set
end

local function clamp(v, lo, hi)
    if v < lo then
        return lo
    end
    if v > hi then
        return hi
    end
    return v
end

Whitelist.clamp = clamp

local KELVIN_ONLY = {}
for _, v in ipairs(WB_KELVIN) do
    KELVIN_ONLY[v] = true
end
for _, v in ipairs(WB_RELATIVE) do
    KELVIN_ONLY[v] = nil
end

function Whitelist.normalize(settings, before, scale, mode)
    local plan = { items = {}, adjusted = Json.array({}), error = nil }
    local function adjust(key, requested, used, reason)
        plan.adjusted[#plan.adjusted + 1] = { key = key, requested = requested, used = used, reason = reason }
    end
    local wbMode = settings.WhiteBalance
    if wbMode ~= nil and scale == "relative" and KELVIN_ONLY[wbMode] then
        plan.error = { reason = "wb_mode_not_available",
            message = "WhiteBalance \"" .. wbMode .. "\" is only available for raw and DNG photos" }
        return plan
    end
    local splitValues = {}
    for _, e in ipairs(KEYS) do
        local v = settings[e.key]
        if v ~= nil then
            local value = v
            local storage = Whitelist.storageKeyFor(e, scale)
            if e.type == "int" then
                local r = math.floor(v + 0.5)
                if r ~= v then
                    adjust(e.key, v, r, "rounded")
                end
                local c = clamp(r, e.lo, e.hi)
                if c ~= r then
                    adjust(e.key, v, c, "clamped")
                end
                value = c
            elseif e.type == "number" and e.wb == "temperature" then
                if scale == "kelvin" then
                    if v < 1000 then
                        plan.error = { reason = "wb_scale_mismatch",
                            message = "Raw and DNG photos use Temperature 2000..50000 K" }
                        return plan
                    end
                    local c = clamp(v, 2000, 50000)
                    if c ~= v then
                        adjust(e.key, v, c, "clamped")
                    end
                    value = c
                else
                    if math.abs(v) > 100 then
                        plan.error = { reason = "wb_scale_mismatch",
                            message = "This photo uses Temperature -100..100 (it is not a raw or DNG file)" }
                        return plan
                    end
                end
            elseif e.type == "number" and e.wb == "tint" then
                local range = WB_RANGES[scale].tint
                local c = clamp(v, range[1], range[2])
                if c ~= v then
                    adjust(e.key, v, c, "clamped")
                end
                value = c
            elseif e.type == "number" then
                local c = clamp(v, e.lo, e.hi)
                if c ~= v then
                    adjust(e.key, v, c, "clamped")
                end
                value = c
            elseif e.type == "enum" then
                value = e.map[v]
            elseif e.type == "switch" then
                value = v and 1 or 0
            elseif e.type == "curve" then
                value = Whitelist.flattenCurve(v)
            end
            local via
            if e.path == "catalog" then
                via = "catalog"
            elseif e.path == "controller" then
                via = "controller"
            elseif mode == "live" then
                via = "controller"
            else
                via = "catalog"
            end
            if e.split then
                splitValues[e.split] = value
            end
            plan.items[#plan.items + 1] = { key = e.key, entry = e, value = value, requested = v,
                storage = storage, ctl = e.ctl, via = via }
        end
    end
    if next(splitValues) then
        local defaults = { 25, 50, 75 }
        local names = { "ParametricShadowSplit", "ParametricMidtoneSplit", "ParametricHighlightSplit" }
        local merged = {}
        for i = 1, 3 do
            local cur = splitValues[i]
            if cur == nil and type(before) == "table" then
                cur = tonumber(before[names[i]])
            end
            merged[i] = cur or defaults[i]
        end
        if not (merged[1] < merged[2] and merged[2] < merged[3]) then
            plan.error = { reason = "invalid_value",
                message = "Split values are not increasing once merged with the current values" }
            return plan
        end
    end
    return plan
end

return Whitelist
