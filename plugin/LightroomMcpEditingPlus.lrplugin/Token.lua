local LrDigest = import "LrDigest"
local LrFileUtils = import "LrFileUtils"
local LrPathUtils = import "LrPathUtils"
local LrTasks = import "LrTasks"

local Constants = require "Constants"
local Log = require "Log"

local Token = {}

Token.DATA_DIR = Constants.DATA_DIR
Token.PREVIEW_DIR = Constants.PREVIEW_DIR
Token.TOKEN_PATH = Constants.TOKEN_PATH

local ALLOWED_PATHS = {
    [Constants.DATA_DIR] = true,
    [Constants.PREVIEW_DIR] = true,
    [Constants.TOKEN_PATH] = true,
}

local function chmod(mode, path)
    if mode ~= "700" and mode ~= "600" then
        error("chmod mode not allowed", 0)
    end
    if not ALLOWED_PATHS[path] then
        error("chmod path not allowed", 0)
    end
    local status = LrTasks.execute("/bin/chmod " .. mode .. " '" .. path .. "'")
    if status ~= 0 then
        error("chmod " .. mode .. " failed with status " .. tostring(status), 0)
    end
    return status
end

function Token.prepareDirs()
    local dir = Constants.DATA_DIR
    if string.find(dir, "'", 1, true) or string.find(dir, "\n", 1, true)
        or string.find(dir, "\r", 1, true) or string.find(dir, "\0", 1, true) then
        error("data directory path contains characters that are not allowed", 0)
    end
    LrFileUtils.createAllDirectories(dir)
    if LrFileUtils.exists(dir) ~= "directory" then
        error("could not create the data directory", 0)
    end
    local s1 = chmod("700", dir)
    LrFileUtils.createAllDirectories(Constants.PREVIEW_DIR)
    if LrFileUtils.exists(Constants.PREVIEW_DIR) ~= "directory" then
        error("could not create the previews directory", 0)
    end
    local s2 = chmod("700", Constants.PREVIEW_DIR)
    return s1, s2
end

function Token.securePreviewDir()
    if string.find(Constants.PREVIEW_DIR, "'", 1, true) then
        return false
    end
    local ok = LrTasks.pcall(chmod, "700", Constants.PREVIEW_DIR)
    return ok
end

function Token.generate()
    local fh = io.open("/dev/urandom", "rb")
    if not fh then
        error("could not open /dev/urandom", 0)
    end
    local bytes = fh:read(32)
    fh:close()
    if type(bytes) ~= "string" or #bytes ~= 32 then
        error("could not read 32 random bytes", 0)
    end
    local hex = {}
    for i = 1, 32 do
        hex[i] = string.format("%02x", string.byte(bytes, i))
    end
    return table.concat(hex)
end

function Token.randomHex(byteCount)
    local fh = io.open("/dev/urandom", "rb")
    if not fh then
        error("could not open /dev/urandom", 0)
    end
    local bytes = fh:read(byteCount)
    fh:close()
    if type(bytes) ~= "string" or #bytes ~= byteCount then
        error("could not read random bytes", 0)
    end
    local hex = {}
    for i = 1, byteCount do
        hex[i] = string.format("%02x", string.byte(bytes, i))
    end
    return table.concat(hex)
end

function Token.write(token)
    if type(token) ~= "string" or #token ~= 64 then
        error("token has the wrong shape", 0)
    end
    Token.refuseLinkedPath()
    local exists = LrFileUtils.exists(Constants.TOKEN_PATH)
    if exists and exists ~= "file" then
        error("the token path is not a regular file", 0)
    end
    local empty = io.open(Constants.TOKEN_PATH, "w")
    if not empty then
        error("could not open the token file for writing", 0)
    end
    empty:close()
    local s3 = chmod("600", Constants.TOKEN_PATH)
    Token.refuseLinkedPath()
    local fh = io.open(Constants.TOKEN_PATH, "w")
    if not fh then
        error("could not open the token file for writing", 0)
    end
    local ok = fh:write(token)
    fh:close()
    if not ok then
        error("could not write the token file", 0)
    end
    return s3
end

function Token.refuseLinkedPath()
    local dir = LrPathUtils.standardizePath(Constants.DATA_DIR)
    local resolved = LrPathUtils.standardizePath(Constants.TOKEN_PATH)
    if type(dir) ~= "string" or type(resolved) ~= "string" or resolved ~= LrPathUtils.child(dir, "token") then
        error("the token path points somewhere else (a link?); remove the link by hand", 0)
    end
end

function Token.matches(given, expected)
    if type(given) ~= "string" or type(expected) ~= "string" then
        return false
    end
    if #given ~= 64 or #expected ~= 64 then
        return false
    end
    local diff = 0
    for i = 1, 64 do
        if string.byte(given, i) ~= string.byte(expected, i) then
            diff = diff + 1
        end
    end
    return diff == 0
end

function Token.validNonce(nonce)
    return type(nonce) == "string" and #nonce >= 32 and #nonce <= 64 and string.find(nonce, "^[0-9a-f]+$") ~= nil
end

function Token.proof(token, nonce)
    if type(token) ~= "string" or #token ~= 64 or not Token.validNonce(nonce) then
        return nil
    end
    local message = Constants.HELLO_PREFIX .. nonce
    local hmac = LrDigest.HMAC
    if type(hmac) ~= "table" then
        return nil
    end
    local hex = nil
    if type(hmac.init) == "function" then
        local ok, digester = LrTasks.pcall(hmac.init, "SHA256", token)
        if ok and digester then
            local okU = LrTasks.pcall(function() digester:update(message) end)
            if okU then
                local okD, h = LrTasks.pcall(function() return digester:digest() end)
                if okD then
                    hex = h
                end
            end
        end
    end
    if type(hex) ~= "string" and type(hmac.digest) == "function" then
        local ok, h = LrTasks.pcall(hmac.digest, message, "SHA256", token)
        if ok then
            hex = h
        end
    end
    if type(hex) ~= "string" or not string.find(hex, "^[0-9a-fA-F]+$") or #hex ~= 64 then
        return nil
    end
    return string.lower(hex)
end

function Token.readCurrent()
    local fh = io.open(Constants.TOKEN_PATH, "r")
    if not fh then
        return nil
    end
    local content = fh:read("*a")
    fh:close()
    if type(content) ~= "string" then
        return nil
    end
    content = string.gsub(content, "^%s+", "")
    content = string.gsub(content, "%s+$", "")
    return content
end

function Token.setup()
    local s1, s2 = Token.prepareDirs()
    local token = Token.generate()
    local s3 = Token.write(token)
    Log.info("dirs ok chmod=" .. tostring(s1) .. "/" .. tostring(s2) .. "/" .. tostring(s3))
    return token
end

return Token
