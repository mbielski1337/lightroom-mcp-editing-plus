local Json = {}

local MAX_INPUT = 262144
local MAX_DEPTH = 32
local MAX_ENCODE_DEPTH = 64

local NULL_MT = { __tostring = function() return "null" end }
Json.null = setmetatable({}, NULL_MT)

local ARRAY_MT = { __jsonArray = true }

function Json.array(t)
    t = t or {}
    return setmetatable(t, ARRAY_MT)
end

function Json.isArray(t)
    return type(t) == "table" and getmetatable(t) == ARRAY_MT
end

function Json.isNull(v)
    return v == Json.null
end

function Json.opt(t, key)
    if type(t) ~= "table" then
        return nil
    end
    local v = t[key]
    if v == Json.null then
        return nil
    end
    return v
end

local function fail(msg, pos)
    error("invalid JSON: " .. msg .. " at byte " .. tostring(pos), 0)
end

local function utf8char(cp)
    if cp < 0x80 then
        return string.char(cp)
    elseif cp < 0x800 then
        return string.char(0xC0 + math.floor(cp / 0x40), 0x80 + (cp % 0x40))
    elseif cp < 0x10000 then
        return string.char(0xE0 + math.floor(cp / 0x1000), 0x80 + (math.floor(cp / 0x40) % 0x40), 0x80 + (cp % 0x40))
    end
    return string.char(0xF0 + math.floor(cp / 0x40000), 0x80 + (math.floor(cp / 0x1000) % 0x40),
        0x80 + (math.floor(cp / 0x40) % 0x40), 0x80 + (cp % 0x40))
end

local ESCAPES = {
    ['"'] = '"', ["\\"] = "\\", ["/"] = "/", b = "\b", f = "\f", n = "\n", r = "\r", t = "\t",
}

local Decoder = {}
Decoder.__index = Decoder

function Decoder:skip()
    local s = self.s
    local pos = self.pos
    while true do
        local c = string.byte(s, pos)
        if c == 32 or c == 9 or c == 10 or c == 13 then
            pos = pos + 1
        else
            break
        end
    end
    self.pos = pos
end

function Decoder:peek()
    return string.sub(self.s, self.pos, self.pos)
end

function Decoder:hex4(pos)
    local h = string.sub(self.s, pos, pos + 3)
    if #h ~= 4 or not string.find(h, "^%x%x%x%x$") then
        fail("bad unicode escape", pos)
    end
    return tonumber(h, 16)
end

function Decoder:string()
    local s = self.s
    local pos = self.pos + 1
    local parts = {}
    while true do
        local i = string.find(s, '[%z\1-\31\\"]', pos)
        if not i then
            fail("unterminated string", self.pos)
        end
        if i > pos then
            parts[#parts + 1] = string.sub(s, pos, i - 1)
        end
        local c = string.sub(s, i, i)
        if c == '"' then
            self.pos = i + 1
            return table.concat(parts)
        elseif c == "\\" then
            local e = string.sub(s, i + 1, i + 1)
            if e == "u" then
                local cp = self:hex4(i + 2)
                local nextPos = i + 6
                if cp >= 0xD800 and cp <= 0xDBFF then
                    if string.sub(s, nextPos, nextPos + 1) ~= "\\u" then
                        fail("lone surrogate", i)
                    end
                    local lo = self:hex4(nextPos + 2)
                    if lo < 0xDC00 or lo > 0xDFFF then
                        fail("lone surrogate", i)
                    end
                    cp = 0x10000 + (cp - 0xD800) * 0x400 + (lo - 0xDC00)
                    nextPos = nextPos + 6
                elseif cp >= 0xDC00 and cp <= 0xDFFF then
                    fail("lone surrogate", i)
                end
                parts[#parts + 1] = utf8char(cp)
                pos = nextPos
            else
                local mapped = ESCAPES[e]
                if not mapped then
                    fail("unknown escape", i)
                end
                parts[#parts + 1] = mapped
                pos = i + 2
            end
        else
            fail("control character in string", i)
        end
    end
end

function Decoder:number()
    local s = self.s
    local start = self.pos
    local pos = start
    if string.sub(s, pos, pos) == "-" then
        pos = pos + 1
    end
    local c = string.sub(s, pos, pos)
    if c == "0" then
        pos = pos + 1
        if string.find(string.sub(s, pos, pos), "^%d$") then
            fail("leading zero", pos)
        end
    elseif string.find(c, "^[1-9]$") then
        local _, e = string.find(s, "^%d+", pos)
        pos = e + 1
    else
        fail("bad number", start)
    end
    if string.sub(s, pos, pos) == "." then
        local _, e = string.find(s, "^%d+", pos + 1)
        if not e then
            fail("bad fraction", pos)
        end
        pos = e + 1
    end
    local ex = string.sub(s, pos, pos)
    if ex == "e" or ex == "E" then
        pos = pos + 1
        local sign = string.sub(s, pos, pos)
        if sign == "+" or sign == "-" then
            pos = pos + 1
        end
        local _, e = string.find(s, "^%d+", pos)
        if not e then
            fail("bad exponent", pos)
        end
        pos = e + 1
    end
    local n = tonumber(string.sub(s, start, pos - 1))
    if n == nil or n ~= n or n == math.huge or n == -math.huge then
        fail("number out of range", start)
    end
    self.pos = pos
    return n
end

function Decoder:literal(word, value)
    if string.sub(self.s, self.pos, self.pos + #word - 1) ~= word then
        fail("unexpected token", self.pos)
    end
    self.pos = self.pos + #word
    return value
end

function Decoder:value(depth)
    if depth > MAX_DEPTH then
        fail("nesting too deep", self.pos)
    end
    self:skip()
    local c = self:peek()
    if c == "{" then
        return self:object(depth + 1)
    elseif c == "[" then
        return self:array(depth + 1)
    elseif c == '"' then
        return self:string()
    elseif c == "t" then
        return self:literal("true", true)
    elseif c == "f" then
        return self:literal("false", false)
    elseif c == "n" then
        return self:literal("null", Json.null)
    elseif c == "-" or string.find(c, "^%d$") then
        return self:number()
    elseif c == "" then
        fail("unexpected end", self.pos)
    end
    fail("unexpected character", self.pos)
end

function Decoder:object(depth)
    if depth > MAX_DEPTH then
        fail("nesting too deep", self.pos)
    end
    local result = {}
    self.pos = self.pos + 1
    self:skip()
    if self:peek() == "}" then
        self.pos = self.pos + 1
        return result
    end
    while true do
        self:skip()
        if self:peek() ~= '"' then
            fail("expected string key", self.pos)
        end
        local key = self:string()
        self:skip()
        if self:peek() ~= ":" then
            fail("expected colon", self.pos)
        end
        self.pos = self.pos + 1
        result[key] = self:value(depth)
        self:skip()
        local c = self:peek()
        if c == "," then
            self.pos = self.pos + 1
        elseif c == "}" then
            self.pos = self.pos + 1
            return result
        else
            fail("expected comma or closing brace", self.pos)
        end
    end
end

function Decoder:array(depth)
    if depth > MAX_DEPTH then
        fail("nesting too deep", self.pos)
    end
    local result = Json.array({})
    self.pos = self.pos + 1
    self:skip()
    if self:peek() == "]" then
        self.pos = self.pos + 1
        return result
    end
    local n = 0
    while true do
        n = n + 1
        result[n] = self:value(depth)
        self:skip()
        local c = self:peek()
        if c == "," then
            self.pos = self.pos + 1
        elseif c == "]" then
            self.pos = self.pos + 1
            return result
        else
            fail("expected comma or closing bracket", self.pos)
        end
    end
end

function Json.decode(text)
    if type(text) ~= "string" then
        fail("input is not a string", 0)
    end
    if #text == 0 then
        fail("empty input", 0)
    end
    if #text > MAX_INPUT then
        fail("input too large", 0)
    end
    local d = setmetatable({ s = text, pos = 1 }, Decoder)
    local v = d:value(0)
    d:skip()
    if d.pos <= #text then
        fail("trailing data", d.pos)
    end
    return v
end

local function escapeChar(c)
    if c == '"' then
        return '\\"'
    elseif c == "\\" then
        return "\\\\"
    elseif c == "\n" then
        return "\\n"
    elseif c == "\r" then
        return "\\r"
    elseif c == "\t" then
        return "\\t"
    end
    return string.format("\\u%04x", string.byte(c))
end

local function encodeString(s)
    return '"' .. string.gsub(s, '[%c"\\]', escapeChar) .. '"'
end

local function encodeNumber(n)
    if n ~= n or n == math.huge or n == -math.huge then
        return "null"
    end
    if n == math.floor(n) and math.abs(n) < 9007199254740992 then
        if n == 0 then
            return "0"
        end
        return string.format("%.0f", n)
    end
    return string.format("%.10g", n)
end

local function isPlainArray(t)
    local n = #t
    if n == 0 then
        return false
    end
    local count = 0
    for k in pairs(t) do
        if type(k) ~= "number" or k < 1 or k > n or k ~= math.floor(k) then
            return false
        end
        count = count + 1
    end
    return count == n
end

local encodeValue

local function encodeTable(t, depth)
    if depth > MAX_ENCODE_DEPTH then
        error("value nested too deeply to encode", 0)
    end
    if t == Json.null then
        return "null"
    end
    local parts = {}
    if Json.isArray(t) or isPlainArray(t) then
        for i = 1, #t do
            parts[i] = encodeValue(t[i], depth + 1)
        end
        return "[" .. table.concat(parts, ",") .. "]"
    end
    local keys = {}
    local map = {}
    for k, v in pairs(t) do
        local ks = tostring(k)
        keys[#keys + 1] = ks
        map[ks] = v
    end
    table.sort(keys)
    for i, ks in ipairs(keys) do
        parts[i] = encodeString(ks) .. ":" .. encodeValue(map[ks], depth + 1)
    end
    return "{" .. table.concat(parts, ",") .. "}"
end

encodeValue = function(v, depth)
    local tv = type(v)
    if v == nil then
        return "null"
    elseif tv == "boolean" then
        return v and "true" or "false"
    elseif tv == "number" then
        return encodeNumber(v)
    elseif tv == "string" then
        return encodeString(v)
    elseif tv == "table" then
        return encodeTable(v, depth)
    end
    return encodeString("<unsupported>")
end

function Json.encode(value)
    return encodeValue(value, 0)
end

return Json
