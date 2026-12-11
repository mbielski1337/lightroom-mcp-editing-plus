local LrTasks = import "LrTasks"

local Capabilities = require "Capabilities"
local Json = require "Json"
local Log = require "Log"
local Photos = require "Photos"
local Safety = require "Safety"
local Whitelist = require "Whitelist"

local MaskGeometry = {}

local DERIVED = {
    CorrectionID = true, CorrectionSyncID = true, CorrectionReferenceX = true, CorrectionReferenceY = true,
    MaskID = true, MaskSyncID = true, LocalCurveRefineSaturation = true, Flipped = true,
    LuminanceDepthSampleInfo = true, MaskDigest = true, InputDigest = true, LocalInputDigest = true,
}
MaskGeometry.DERIVED = DERIVED

local KNOWN_COMPONENTS = {
    ["Mask/Gradient"] = true, ["Mask/CircularGradient"] = true, ["Mask/Image"] = true,
    ["Mask/Aggregate"] = true, ["Mask/Paint"] = true, ["Mask/RangeMask"] = true,
}

local ROTATIONS = { AB = true, BC = true, CD = true, DA = true }

function MaskGeometry.strip(v)
    if type(v) ~= "table" then
        return v
    end
    local out = {}
    for k, x in pairs(v) do
        if not DERIVED[k] then
            out[k] = MaskGeometry.strip(x)
        end
    end
    return out
end

function MaskGeometry.deepCopy(v)
    if type(v) ~= "table" then
        return v
    end
    local out = {}
    for k, x in pairs(v) do
        out[k] = MaskGeometry.deepCopy(x)
    end
    return setmetatable(out, getmetatable(v))
end

function MaskGeometry.entries(dev)
    local list = dev and dev.MaskGroupBasedCorrections
    if type(list) ~= "table" or list == Json.null then
        return {}
    end
    return list
end

function MaskGeometry.entryEqual(a, b)
    return Safety.equal(MaskGeometry.strip(a), MaskGeometry.strip(b), nil)
end

function MaskGeometry.storedSame(devA, devB)
    local a = MaskGeometry.entries(devA)
    local b = MaskGeometry.entries(devB)
    if #a ~= #b then
        return false
    end
    for i = 1, #a do
        if not MaskGeometry.entryEqual(a[i], b[i]) then
            return false
        end
    end
    return true
end

function MaskGeometry.isSequence(t)
    if type(t) ~= "table" or t == Json.null then
        return false
    end
    local count = 0
    for k in pairs(t) do
        if type(k) ~= "number" or k < 1 or k ~= math.floor(k) then
            return false
        end
        count = count + 1
    end
    return count == #t
end

local function firstDifference(a, b, path)
    if a == Json.null then
        a = nil
    end
    if b == Json.null then
        b = nil
    end
    if type(a) == "table" and type(b) == "table" then
        local keys, seen = {}, {}
        for k in pairs(a) do
            seen[k] = true
            keys[#keys + 1] = k
        end
        for k in pairs(b) do
            if not seen[k] then
                keys[#keys + 1] = k
            end
        end
        table.sort(keys, function(x, y) return tostring(x) < tostring(y) end)
        for _, k in ipairs(keys) do
            local d = firstDifference(a[k], b[k], path .. "." .. tostring(k))
            if d then
                return d
            end
        end
        return nil
    end
    if type(a) == "table" or type(b) == "table" then
        if Safety.equal(a, b, nil) then
            return nil
        end
        return path
    end
    if Safety.equal(a, b, nil) then
        return nil
    end
    return path
end

function MaskGeometry.exactDifference(listA, listB)
    if #listA ~= #listB then
        return "mask count"
    end
    for i = 1, #listA do
        local d = firstDifference(listA[i], listB[i], "mask " .. i)
        if d then
            return d
        end
    end
    return nil
end

function MaskGeometry.exactSame(listA, listB)
    return MaskGeometry.exactDifference(listA, listB) == nil
end

local function storedEntryDifference(a, b, path)
    return firstDifference(MaskGeometry.strip(a), MaskGeometry.strip(b), path)
end

function MaskGeometry.storedDifference(listA, listB)
    if #listA ~= #listB then
        return "mask count"
    end
    for i = 1, #listA do
        local d = storedEntryDifference(listA[i], listB[i], "mask " .. i)
        if d then
            return d
        end
    end
    return nil
end

local AI_IDENTITY = {
    What = true, MaskSubType = true, MaskSubCategoryID = true, MaskInverted = true, MaskValue = true,
    MaskBlendMode = true, MaskActive = true,
}

local function aiIdentity(v, depth)
    if type(v) ~= "table" or v == Json.null or depth > 12 then
        return v
    end
    local out = {}
    local aiPart = v.What == "Mask/Image"
    for k, x in pairs(v) do
        if not aiPart or AI_IDENTITY[k] then
            out[k] = aiIdentity(x, depth + 1)
        end
    end
    return out
end

local function keptEqual(a, b, aiRecomputed)
    if aiRecomputed then
        return MaskGeometry.entryEqual(aiIdentity(a, 0), aiIdentity(b, 0))
    end
    return MaskGeometry.entryEqual(a, b)
end

function MaskGeometry.existingKept(devBefore, devNow, aiRecomputed)
    local old = MaskGeometry.entries(devBefore)
    local now = MaskGeometry.entries(devNow)
    local byId = {}
    for _, e in ipairs(now) do
        if type(e) == "table" and e.CorrectionID ~= nil then
            byId[tostring(e.CorrectionID)] = e
        end
    end
    for i, e in ipairs(old) do
        local other
        if type(e) == "table" and e.CorrectionID ~= nil then
            other = byId[tostring(e.CorrectionID)]
        else
            other = now[i]
        end
        if not other or not keptEqual(e, other, aiRecomputed) then
            return false, MaskGeometry.entryName(e, i)
        end
    end
    return true, nil
end

function MaskGeometry.entryName(entry, index)
    if type(entry) == "table" and type(entry.CorrectionName) == "string" and entry.CorrectionName ~= "" then
        return entry.CorrectionName
    end
    return tostring(index)
end

function MaskGeometry.orientation(photo, dev)
    if dev and type(dev.orientation) == "string" and dev.orientation ~= "" then
        return dev.orientation
    end
    if photo then
        local ok, o = LrTasks.pcall(function() return photo:getRawMetadata("orientation") end)
        if ok and type(o) == "string" and o ~= "" then
            return o
        end
    end
    return nil
end

local function components(entry)
    if type(entry) ~= "table" or type(entry.CorrectionMasks) ~= "table" then
        return {}
    end
    return entry.CorrectionMasks
end

local function pointModelCount(c)
    local rm = type(c) == "table" and c.CorrectionRangeMask
    if type(rm) ~= "table" then
        return 0
    end
    local pm = rm.PointModels
    if type(pm) ~= "table" then
        return 0
    end
    return #pm
end

local PLAIN_COMPONENTS = {
    ["Mask/Gradient"] = true, ["Mask/CircularGradient"] = true, ["Mask/Aggregate"] = true, ["Mask/Paint"] = true,
}

local NOT_PLAIN = "This photo already has an AI mask or a range mask. Gradients are only added next to plain "
    .. "linear, radial and brush masks, because the whole mask list is written back; nothing was written."

local function plainTree(v, depth)
    if type(v) ~= "table" or v == Json.null then
        return true
    end
    if depth > 8 then
        return false
    end
    if type(v.What) == "string" and string.sub(v.What, 1, 5) == "Mask/" and not PLAIN_COMPONENTS[v.What] then
        return false
    end
    if v.CorrectionRangeMask ~= nil and v.CorrectionRangeMask ~= Json.null and pointModelCount(v) > 0 then
        return false
    end
    for _, x in pairs(v) do
        if not plainTree(x, depth + 1) then
            return false
        end
    end
    return true
end

function MaskGeometry.aiPending(dev)
    for _, entry in ipairs(MaskGeometry.entries(dev)) do
        for _, c in ipairs(components(entry)) do
            if type(c) == "table" and c.What == "Mask/Image" and (c.MaskDigest == nil or c.MaskDigest == Json.null) then
                return true
            end
        end
    end
    return false
end

function MaskGeometry.guards(photo, before)
    local vt = Capabilities.versionTable()
    if tonumber(vt.major) ~= 16 or tonumber(vt.minor) ~= 0 then
        return "Gradient placement is only enabled for Lightroom Classic 16.0"
    end
    if tostring(before.ProcessVersion) ~= "15.4" then
        return "Gradients are only placed on photos with process version 15.4 (Version 6); update the process version first."
    end
    if not ROTATIONS[MaskGeometry.orientation(photo, before) or ""] then
        return "Mirrored or unknown orientation."
    end
    if before.EnableMaskGroupBasedCorrections == false then
        return "Masks are switched off on this photo; switch them on in Lightroom first."
    end
    local list = before.MaskGroupBasedCorrections
    if list ~= nil and list ~= Json.null and not MaskGeometry.isSequence(list) then
        return "This photo's mask list has gaps or keys this version does not know; nothing was written."
    end
    for _, entry in ipairs(MaskGeometry.entries(before)) do
        if type(entry) ~= "table" or entry.What ~= "Correction" then
            return "This photo has mask data this version does not know; nothing was written."
        end
        if entry.CorrectionMasks ~= nil and not MaskGeometry.isSequence(entry.CorrectionMasks) then
            return "This photo has a mask whose parts list has gaps; nothing was written."
        end
        for _, c in ipairs(components(entry)) do
            if type(c) ~= "table" or not KNOWN_COMPONENTS[c.What] then
                return "This photo has mask data this version does not know; nothing was written."
            end
            if not plainTree(c, 0) then
                return NOT_PLAIN
            end
        end
        if pointModelCount(entry) > 0 then
            return NOT_PLAIN
        end
    end
    return nil
end

local function toStored(o, xd, yd)
    if o == "AB" then
        return xd, yd
    elseif o == "BC" then
        return yd, 1 - xd
    elseif o == "CD" then
        return 1 - xd, 1 - yd
    end
    return 1 - yd, xd
end

local function toDisplay(o, u, v)
    if o == "AB" then
        return u, v
    elseif o == "BC" then
        return 1 - v, u
    elseif o == "CD" then
        return 1 - u, 1 - v
    end
    return v, 1 - u
end

local function num(v, default)
    local n = tonumber(v)
    if n == nil then
        return default
    end
    return n
end

local function round4(x)
    return math.floor(x * 10000 + 0.5) / 10000
end

function MaskGeometry.frame(photo, before, space)
    local o = MaskGeometry.orientation(photo, before)
    if not ROTATIONS[o or ""] then
        return nil, "Mirrored or unknown orientation."
    end
    local frame = { o = o, L = 0, T = 0, R = 1, B = 1 }
    if space ~= "preview" then
        return frame, nil
    end
    if math.abs(num(before.CropAngle, 0)) > 0.01 then
        return nil, "This photo is straightened; place the gradient with coordinate_space 'full_frame' or remove the straighten angle first."
    end
    local cl, ct = num(before.CropLeft, 0), num(before.CropTop, 0)
    local cr, cb = num(before.CropRight, 1), num(before.CropBottom, 1)
    local hasCrop = before.HasCrop == true or before.HasCrop == 1
    if not hasCrop or (cl == 0 and ct == 0 and cr == 1 and cb == 1) then
        return frame, nil
    end
    local x1, y1 = toDisplay(o, cl, ct)
    local x2, y2 = toDisplay(o, cr, cb)
    frame.L = math.min(x1, x2)
    frame.R = math.max(x1, x2)
    frame.T = math.min(y1, y2)
    frame.B = math.max(y1, y2)
    return frame, nil
end

local function previewToDisplay(frame, x, y)
    return frame.L + x * (frame.R - frame.L), frame.T + y * (frame.B - frame.T)
end

function MaskGeometry.convert(photo, before, kind, geometry, space)
    local frame, err = MaskGeometry.frame(photo, before, space)
    if not frame then
        return nil, err
    end
    local o = frame.o
    if kind == "linear" then
        local sx, sy = previewToDisplay(frame, geometry.start.x, geometry.start.y)
        local ex, ey = previewToDisplay(frame, geometry["end"].x, geometry["end"].y)
        local fx, fy = toStored(o, sx, sy)
        local zx, zy = toStored(o, ex, ey)
        return { kind = "linear", FullX = fx, FullY = fy, ZeroX = zx, ZeroY = zy }, nil
    end
    local cx, cy = previewToDisplay(frame, geometry.center.x, geometry.center.y)
    local hw, hh
    if space == "preview" then
        hw = geometry.width / 2 * (frame.R - frame.L)
        hh = geometry.height / 2 * (frame.B - frame.T)
    else
        hw = geometry.width / 2
        hh = geometry.height / 2
    end
    local us, vs = {}, {}
    local corners = { { cx - hw, cy - hh }, { cx + hw, cy - hh }, { cx - hw, cy + hh }, { cx + hw, cy + hh } }
    for _, p in ipairs(corners) do
        local u, v = toStored(o, p[1], p[2])
        us[#us + 1] = u
        vs[#vs + 1] = v
    end
    return {
        kind = "radial",
        Left = math.min(us[1], us[2], us[3], us[4]),
        Right = math.max(us[1], us[2], us[3], us[4]),
        Top = math.min(vs[1], vs[2], vs[3], vs[4]),
        Bottom = math.max(vs[1], vs[2], vs[3], vs[4]),
        Angle = 0,
        Feather = geometry.feather or 50,
        MaskInverted = geometry.area == "outside",
    }, nil
end

function MaskGeometry.report(conv)
    if conv.kind == "linear" then
        return { FullX = round4(conv.FullX), FullY = round4(conv.FullY), ZeroX = round4(conv.ZeroX),
            ZeroY = round4(conv.ZeroY) }
    end
    return { Left = round4(conv.Left), Top = round4(conv.Top), Right = round4(conv.Right),
        Bottom = round4(conv.Bottom), Angle = 0, Feather = conv.Feather, MaskInverted = conv.MaskInverted }
end

function MaskGeometry.buildEntry(conv)
    local component
    if conv.kind == "linear" then
        component = {
            What = "Mask/Gradient", MaskActive = true, MaskBlendMode = 0, MaskValue = 1, MaskInverted = false,
            MaskName = "Linear Gradient",
            FullX = conv.FullX, FullY = conv.FullY, ZeroX = conv.ZeroX, ZeroY = conv.ZeroY,
        }
    else
        component = {
            What = "Mask/CircularGradient", MaskActive = true, MaskBlendMode = 0, MaskValue = 1,
            MaskInverted = conv.MaskInverted, MaskName = "Radial Gradient",
            Top = conv.Top, Left = conv.Left, Bottom = conv.Bottom, Right = conv.Right, Angle = 0,
            Feather = conv.Feather, Midpoint = 50, Roundness = 0, Version = 2,
        }
    end
    return {
        What = "Correction",
        CorrectionName = conv.kind == "linear" and "Editing Plus gradient" or "Editing Plus radial",
        CorrectionActive = true,
        CorrectionAmount = 1,
        CorrectionMasks = { component },
    }
end

local GEOMETRY_FIELDS = {
    ["Mask/Gradient"] = { "FullX", "FullY", "ZeroX", "ZeroY" },
    ["Mask/CircularGradient"] = { "Top", "Left", "Bottom", "Right" },
}

local function newEntryMatches(stored, written)
    if type(stored) ~= "table" or stored.What ~= "Correction" then
        return false
    end
    local sc = components(stored)[1]
    local wc = written.CorrectionMasks[1]
    if type(sc) ~= "table" or sc.What ~= wc.What then
        return false
    end
    for _, f in ipairs(GEOMETRY_FIELDS[wc.What]) do
        local sv = tonumber(sc[f])
        if not sv or math.abs(sv - wc[f]) > 1e-4 then
            return false
        end
    end
    if wc.What == "Mask/CircularGradient" and Safety.equal(sc.MaskInverted, wc.MaskInverted, nil) == false then
        return false
    end
    return true
end

local function whitelistedSame(a, b)
    local scale = nil
    for _, e in ipairs(Whitelist.KEYS) do
        if e.storage and e.type ~= "ctl" then
            local tol = Whitelist.tolerance(e, scale)
            if not Safety.equal(a[e.storage], b[e.storage], tol) then
                return false
            end
        end
    end
    for _, k in ipairs({ "Temperature", "Tint", "IncrementalTemperature", "IncrementalTint" }) do
        if not Safety.equal(a[k], b[k], 0.5) then
            return false
        end
    end
    return true
end

function MaskGeometry.rollback(photo, snap, baseline, view)
    if not snap or not snap.id then
        return false, "develop"
    end
    local done, callMode = Safety.restoreSnapshot(photo, snap.id, view, function(after)
        return MaskGeometry.storedSame(baseline, after) and whitelistedSame(baseline, after)
    end, 5, 0.25)
    Log.info("rollback photo=" .. tostring(Photos.idOf(photo)) .. " confirmed=" .. tostring(done))
    return done, callMode
end

function MaskGeometry.appendWrite(photo, before, entry, snap, view)
    local out = { ok = false }
    local oldCount = #MaskGeometry.entries(before)
    local abortMessage = nil
    local old = MaskGeometry.entries(before)
    local okGate, code, msg = Safety.gate("Editing Plus: gradient", function()
        local fresh = photo:getDevelopSettings()
        if type(fresh) ~= "table" then
            abortMessage = "Lightroom returned no develop settings inside the write; nothing was written."
            return
        end
        local refusal = MaskGeometry.guards(photo, fresh)
        if refusal then
            abortMessage = refusal
            return
        end
        if not MaskGeometry.exactSame(old, MaskGeometry.entries(fresh)) then
            abortMessage = "The masks changed while we prepared the gradient; try again."
            return
        end
        local list = {}
        for _, e in ipairs(MaskGeometry.entries(fresh)) do
            list[#list + 1] = MaskGeometry.deepCopy(e)
        end
        list[#list + 1] = entry
        photo:applyDevelopSettings({ MaskGroupBasedCorrections = list, EnableMaskGroupBasedCorrections = true },
            "Editing Plus: gradient", false, false)
    end)
    if abortMessage then
        out.status, out.reason = "skipped", "mask_geometry_refused"
        out.message = abortMessage
        return out
    end
    if not okGate then
        out.status, out.reason, out.message = "failed", code == "catalog_busy" and "catalog_busy" or "write_rejected", msg
        local now = Safety.read(photo)
        local d = now and MaskGeometry.storedDifference(old, MaskGeometry.entries(now)) or nil
        if d then
            out.check = "an existing mask changed (" .. d .. ")"
        else
            return out
        end
    end
    local after = nil
    local failedCheck = out.check
    if not failedCheck then
        local clean = Safety.poll(3, 0.1, function()
            after = Safety.read(photo) or after
            if not after then
                return false
            end
            local list = MaskGeometry.entries(after)
            if #list ~= oldCount + 1 or not MaskGeometry.isSequence(list) then
                return false
            end
            for i = 1, oldCount do
                if storedEntryDifference(old[i], list[i], "mask " .. i) then
                    return false
                end
            end
            return newEntryMatches(list[#list], entry)
        end)
        if clean then
            local list = MaskGeometry.entries(after)
            out.ok = true
            out.after = after
            out.correctionId = list[#list].CorrectionID
            out.count = #list
            return out
        end
        failedCheck = "the new gradient did not read back"
        if after then
            local list = MaskGeometry.entries(after)
            for i = 1, math.min(oldCount, #list) do
                local d = storedEntryDifference(old[i], list[i], "mask " .. i)
                if d then
                    failedCheck = "an existing mask changed (" .. d .. ")"
                    break
                end
            end
            if failedCheck == "the new gradient did not read back" and #list < oldCount then
                failedCheck = "an existing mask is missing"
            end
        end
    end
    local restored, callMode = MaskGeometry.rollback(photo, snap, before, view)
    out.call_mode = callMode
    if restored then
        out.status, out.reason = "failed", "mask_geometry_rolled_back"
        out.message = "The gradient write did not verify (" .. failedCheck .. "), so snapshot '" .. tostring(snap.name)
            .. "' was restored. A restore also reverts anything changed on this photo in the same seconds."
        out.rolledBack = true
    else
        out.status, out.reason = "failed", "rollback_failed"
        out.message = "The gradient write did not verify and the automatic restore did not confirm. Restore snapshot '"
            .. tostring(snap and snap.name) .. "' by hand in the Snapshots panel."
        out.stop = true
    end
    return out
end

return MaskGeometry
