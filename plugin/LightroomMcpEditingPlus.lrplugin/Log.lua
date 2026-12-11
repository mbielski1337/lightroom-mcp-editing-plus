local LrDate = import "LrDate"

local Constants = require "Constants"
local Errors = require "Errors"
local Settings = require "Settings"

local Log = {}

local FILE_EXTS = {
    jpg = true, jpeg = true, tif = true, tiff = true, dng = true, cr2 = true, cr3 = true, crw = true, nef = true,
    nrw = true, arw = true, srf = true, sr2 = true, raf = true, orf = true, rw2 = true, pef = true, srw = true,
    x3f = true, iiq = true, ["3fr"] = true, xmp = true, psd = true, psb = true, png = true, heic = true, heif = true,
    hif = true, avif = true, gif = true, bmp = true, webp = true, jxl = true, mov = true, mp4 = true,
}
local MAX_NAME_WORDS = 8

local function foldNameWords(s)
    local out, pos, count = {}, 1, 0
    while true do
        local a, b = string.find(s, "<path>", pos, true)
        if not a then
            out[#out + 1] = string.sub(s, pos)
            break
        end
        out[#out + 1] = string.sub(s, pos, b)
        local scan, endAt = b + 1, nil
        for _ = 1, MAX_NAME_WORDS do
            local _, te, word = string.find(s, "^ ([^%s'\"%)%]]+)", scan)
            if not te then
                break
            end
            local core, punct = string.match(word, "^(.-)([,;:%.]*)$")
            local ext = string.match(core, "%.(%w+)$")
            if ext and FILE_EXTS[string.lower(ext)] then
                endAt = te - #punct
                break
            end
            scan = te + 1
        end
        if endAt and endAt > b then
            count = count + 1
            pos = endAt + 1
        else
            pos = b + 1
        end
    end
    return table.concat(out), count
end

local function hidePaths(s)
    s = " " .. s .. " "
    s = string.gsub(s, "\"~?/[^\"]*\"", "\"<path>\"")
    s = string.gsub(s, "'~?/[^']*'", "'<path>'")
    s = string.gsub(s, "([%s'\"=:%(%[])~?/[^%s'\"%)%]]+", "%1<path>")
    for _ = 1, 20 do
        local n1, n2, n3
        s, n1 = string.gsub(s, "<path> [^%s'\"]*/[^%s'\"%)%]]*", "<path>")
        s, n2 = string.gsub(s, "<path> [^%s'\"/]+%.%a%w?%w?%w?([%s'\"%),;:%]])", "<path>%1")
        s, n3 = foldNameWords(s)
        if n1 + n2 + n3 == 0 then
            break
        end
    end
    return string.sub(s, 2, -2)
end

local function clean(msg)
    local s = tostring(msg)
    s = string.gsub(s, "[\r\n\t]", " ")
    s = hidePaths(s)
    return Errors.cutUtf8(s, Constants.MAX_MESSAGE)
end

Log.hidePaths = hidePaths

local function rotate()
    local rf = io.open(Constants.LOG_PATH, "r")
    if not rf then
        return
    end
    local content = rf:read("*a") or ""
    rf:close()
    local wf = io.open(Constants.LOG_ROTATED_PATH, "w")
    if wf then
        wf:write(content)
        wf:close()
    end
    local tf = io.open(Constants.LOG_PATH, "w")
    if tf then
        tf:close()
    end
end

local function write(level, msg)
    pcall(function()
        local stamp = LrDate.timeToUserFormat(LrDate.currentTime(), "%Y-%m-%d %H:%M:%S")
        local fh = io.open(Constants.LOG_PATH, "a")
        if not fh then
            return
        end
        fh:write(stamp .. " " .. level .. " " .. clean(msg) .. "\n")
        local size = fh:seek("end")
        fh:close()
        if size and size > Constants.LOG_CAP then
            pcall(rotate)
        end
    end)
end

function Log.isDebug()
    local ok, level = pcall(Settings.logLevel)
    return ok and level == "debug"
end

function Log.debug(msg)
    if Log.isDebug() then
        write("DEBUG", msg)
    end
end

function Log.info(msg)
    write("INFO", msg)
end

function Log.warn(msg)
    write("WARN", msg)
end

function Log.error(msg)
    write("ERROR", msg)
end

function Log.path()
    return Constants.LOG_PATH
end

return Log
