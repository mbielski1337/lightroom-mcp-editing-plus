local Json = require "Json"

local Errors = {}

local MAX_MESSAGE = 500

local pending = nil

local function cutUtf8(s, max)
    if #s <= max then
        return s
    end
    local cut = max
    while cut > 0 do
        local b = string.byte(s, cut + 1)
        if b == nil or b < 128 or b >= 192 then
            break
        end
        cut = cut - 1
    end
    return string.sub(s, 1, cut)
end

local function oneLine(s)
    s = string.gsub(tostring(s or ""), "[\r\n]+", " ")
    return cutUtf8(s, MAX_MESSAGE)
end

Errors.oneLine = oneLine
Errors.cutUtf8 = cutUtf8

function Errors.raise(code, message, details)
    pending = details
    error("LRMEP|" .. tostring(code) .. "|" .. oneLine(message), 0)
end

function Errors.parse(err)
    local s = tostring(err)
    s = string.gsub(s, '^%[string "[^"]*%.lua"%]:%d+: ', "")
    local code, msg = string.match(s, "^LRMEP|([%w_]+)|(.*)$")
    if code then
        local details = pending
        pending = nil
        return code, oneLine(msg), details
    end
    pending = nil
    return "internal", oneLine(s), nil
end

local function getParam(params, key)
    if type(params) ~= "table" then
        return nil
    end
    local v = params[key]
    if v == Json.null then
        return nil
    end
    return v
end

Errors.getParam = getParam

function Errors.int(params, key, lo, hi, default, required)
    local v = getParam(params, key)
    if v == nil then
        if required then
            Errors.raise("invalid_params", key .. " is required")
        end
        return default
    end
    if type(v) ~= "number" or v ~= v or v ~= math.floor(v) then
        Errors.raise("invalid_params", key .. " must be an integer")
    end
    if (lo and v < lo) or (hi and v > hi) then
        Errors.raise("invalid_params", key .. " must be between " .. tostring(lo) .. " and " .. tostring(hi))
    end
    return v
end

function Errors.num(params, key, lo, hi, default, required)
    local v = getParam(params, key)
    if v == nil then
        if required then
            Errors.raise("invalid_params", key .. " is required")
        end
        return default
    end
    if type(v) ~= "number" or v ~= v or v == math.huge or v == -math.huge then
        Errors.raise("invalid_params", key .. " must be a finite number")
    end
    if (lo and v < lo) or (hi and v > hi) then
        Errors.raise("invalid_params", key .. " must be between " .. tostring(lo) .. " and " .. tostring(hi))
    end
    return v
end

function Errors.bool(params, key, default, required)
    local v = getParam(params, key)
    if v == nil then
        if required then
            Errors.raise("invalid_params", key .. " is required")
        end
        return default
    end
    if type(v) ~= "boolean" then
        Errors.raise("invalid_params", key .. " must be a boolean")
    end
    return v
end

function Errors.str(params, key, minLen, maxLen, default, required)
    local v = getParam(params, key)
    if v == nil then
        if required then
            Errors.raise("invalid_params", key .. " is required")
        end
        return default
    end
    if type(v) ~= "string" then
        Errors.raise("invalid_params", key .. " must be a string")
    end
    if (minLen and #v < minLen) or (maxLen and #v > maxLen) then
        Errors.raise("invalid_params", key .. " must be " .. tostring(minLen) .. " to " .. tostring(maxLen) .. " characters")
    end
    return v
end

function Errors.enum(params, key, allowed, default, required)
    local v = getParam(params, key)
    if v == nil then
        if required then
            Errors.raise("invalid_params", key .. " is required")
        end
        return default
    end
    if type(v) == "string" then
        for _, a in ipairs(allowed) do
            if a == v then
                return v
            end
        end
    end
    Errors.raise("invalid_params", key .. " must be one of: " .. table.concat(allowed, ", "))
end

return Errors
