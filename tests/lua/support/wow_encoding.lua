-- C_EncodingUtil stand-in with real CBOR and base64 sizes, so message and page
-- byte limits can be tested. No compression: that is the largest wire case.
local E = {}

local function Head(out, major, n)
    if n < 24 then
        out[#out + 1] = string.char(major * 32 + n)
        return
    end
    local width, info = 1, 24
    if n >= 4294967296 then width, info = 8, 27
    elseif n >= 65536 then width, info = 4, 26
    elseif n >= 256 then width, info = 2, 25 end
    out[#out + 1] = string.char(major * 32 + info)
    local bytes = {}
    for i = width, 1, -1 do
        bytes[i] = string.char(n % 256)
        n = math.floor(n / 256)
    end
    out[#out + 1] = table.concat(bytes)
end

local function Encode(out, value)
    local kind = type(value)
    if kind == "number" then
        assert(value == math.floor(value), "only integers travel in these tests")
        if value >= 0 then Head(out, 0, value) else Head(out, 1, -value - 1) end
    elseif kind == "string" then
        Head(out, 3, #value)
        out[#out + 1] = value
    elseif kind == "boolean" then
        out[#out + 1] = string.char(value and 245 or 244)
    elseif kind == "table" then
        local n, count = #value, 0
        for _ in pairs(value) do count = count + 1 end
        if count == n then
            Head(out, 4, n)
            for i = 1, n do Encode(out, value[i]) end
        else
            Head(out, 5, count)
            for k, v in pairs(value) do
                Encode(out, k)
                Encode(out, v)
            end
        end
    else
        error("unserializable " .. kind)
    end
end

local function Read(data, pos)
    local first = data:byte(pos)
    pos = pos + 1
    local major, info = math.floor(first / 32), first % 32
    if major == 7 then
        return info == 21, pos
    end
    local n = info
    if info >= 24 then
        local width = 2 ^ (info - 24)
        n = 0
        for _ = 1, width do
            n = n * 256 + data:byte(pos)
            pos = pos + 1
        end
    end
    if major == 0 then return n, pos end
    if major == 1 then return -n - 1, pos end
    if major == 3 then return data:sub(pos, pos + n - 1), pos + n end
    local out = {}
    for i = 1, n do
        if major == 4 then
            out[i], pos = Read(data, pos)
        else
            local k, v
            k, pos = Read(data, pos)
            v, pos = Read(data, pos)
            out[k] = v
        end
    end
    return out, pos
end

function E.SerializeCBOR(value)
    local out = {}
    Encode(out, value)
    return table.concat(out)
end

function E.DeserializeCBOR(data)
    return (Read(data, 1))
end

local ALPHABET = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"

function E.EncodeBase64(data)
    local out = {}
    for i = 1, #data, 3 do
        local a, b, c = data:byte(i, i + 2)
        local n = a * 65536 + (b or 0) * 256 + (c or 0)
        local quad = {}
        for k = 4, 1, -1 do
            local digit = n % 64
            quad[k] = ALPHABET:sub(digit + 1, digit + 1)
            n = math.floor(n / 64)
        end
        if not c then quad[4] = "=" end
        if not b then quad[3] = "=" end
        out[#out + 1] = table.concat(quad)
    end
    return table.concat(out)
end

local VALUES = {}
for i = 1, #ALPHABET do VALUES[ALPHABET:sub(i, i)] = i - 1 end

function E.DecodeBase64(text)
    local out = {}
    for i = 1, #text, 4 do
        local n, pad = 0, 0
        for k = 0, 3 do
            local ch = text:sub(i + k, i + k)
            if ch == "=" then pad = pad + 1 end
            n = n * 64 + (VALUES[ch] or 0)
        end
        local bytes = string.char(math.floor(n / 65536), math.floor(n / 256) % 256, n % 256)
        out[#out + 1] = bytes:sub(1, 3 - pad)
    end
    return table.concat(out)
end

return E
