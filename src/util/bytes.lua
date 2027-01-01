-- Binary writer/reader for the wire format. Little-endian regardless of host.
-- The reader fails loudly on truncated input; callers at the network boundary
-- catch that and drop the offending packet.

local ffi = require 'ffi'
local bit = require 'bit'

local bytes = {}

local char, byte, concat = string.char, string.byte, table.concat
local band, rshift, lshift, bor = bit.band, bit.rshift, bit.lshift, bit.bor
local floor = math.floor

-- Floats are converted through unions: reading one member after writing another
-- is the one form of type punning the JIT compiler is guaranteed to respect.
local f32_union = ffi.new('union { float value; uint32_t bits; }')
local f64_union = ffi.new('union { double value; uint32_t words[2]; }')
local LOW_WORD = ffi.abi('le') and 0 or 1
local HIGH_WORD = 1 - LOW_WORD

local U32_RANGE = 4294967296

local TAG_NIL, TAG_FALSE, TAG_TRUE, TAG_NUMBER, TAG_STRING, TAG_TABLE = 0, 1, 2, 3, 4, 5

---------------------------------------------------------------------------------
-- Writer
---------------------------------------------------------------------------------

local Writer = {}
Writer.__index = Writer

function bytes.writer()
  return setmetatable({ parts = {}, count = 0 }, Writer)
end

function Writer:raw(s)
  self.count = self.count + 1
  self.parts[self.count] = s
  return self
end

function Writer:u8(n)
  if n < 0 or n > 255 or n ~= floor(n) then
    error(('bytes: %s does not fit in u8'):format(tostring(n)), 2)
  end
  return self:raw(char(n))
end

function Writer:u16(n)
  if n < 0 or n > 65535 or n ~= floor(n) then
    error(('bytes: %s does not fit in u16'):format(tostring(n)), 2)
  end
  return self:raw(char(n % 256, floor(n / 256)))
end

function Writer:u32(n)
  if n < 0 or n >= U32_RANGE or n ~= floor(n) then
    error(('bytes: %s does not fit in u32'):format(tostring(n)), 2)
  end
  return self:raw(char(n % 256, floor(n / 256) % 256, floor(n / 65536) % 256, floor(n / 16777216)))
end

-- Signed 16-bit, stored as two's complement.
function Writer:i16(n)
  if n < -32768 or n > 32767 or n ~= floor(n) then
    error(('bytes: %s does not fit in i16'):format(tostring(n)), 2)
  end
  return self:u16(n < 0 and n + 65536 or n)
end

local function raw_bits(self, word)
  return self:raw(char(
    band(word, 0xff),
    band(rshift(word, 8), 0xff),
    band(rshift(word, 16), 0xff),
    band(rshift(word, 24), 0xff)))
end

function Writer:f32(x)
  f32_union.value = x
  return raw_bits(self, f32_union.bits)
end

function Writer:f64(x)
  f64_union.value = x
  raw_bits(self, f64_union.words[LOW_WORD])
  return raw_bits(self, f64_union.words[HIGH_WORD])
end

-- Short string, up to 255 bytes.
function Writer:str8(s)
  if #s > 255 then
    error(('bytes: string of %d bytes does not fit in str8'):format(#s), 2)
  end
  self:u8(#s)
  return self:raw(s)
end

-- Long string or blob, up to 4 GiB.
function Writer:str32(s)
  self:u32(#s)
  return self:raw(s)
end

local function key_order(a, b)
  local ta, tb = type(a), type(b)
  if ta ~= tb then
    return ta == 'number'
  end
  return a < b
end

-- Self-describing value: nil, boolean, number, string, or a table of those.
-- Table keys are written in sorted order so equal tables encode identically.
function Writer:value(v)
  local kind = type(v)
  if v == nil then
    return self:u8(TAG_NIL)
  elseif kind == 'boolean' then
    return self:u8(v and TAG_TRUE or TAG_FALSE)
  elseif kind == 'number' then
    self:u8(TAG_NUMBER)
    return self:f64(v)
  elseif kind == 'string' then
    self:u8(TAG_STRING)
    return self:str32(v)
  elseif kind == 'table' then
    local keys, n = {}, 0
    for key in pairs(v) do
      local key_kind = type(key)
      if key_kind ~= 'number' and key_kind ~= 'string' then
        error(('bytes: unsupported table key type %s'):format(key_kind), 2)
      end
      n = n + 1
      keys[n] = key
    end
    table.sort(keys, key_order)
    self:u8(TAG_TABLE)
    self:u32(n)
    for i = 1, n do
      self:value(keys[i])
      self:value(v[keys[i]])
    end
    return self
  end
  error(('bytes: unsupported value type %s'):format(kind), 2)
end

function Writer:finish()
  return concat(self.parts, '', 1, self.count)
end

---------------------------------------------------------------------------------
-- Reader
---------------------------------------------------------------------------------

local Reader = {}
Reader.__index = Reader

function bytes.reader(data)
  if type(data) ~= 'string' then
    error(('bytes: reader expects a string, got %s'):format(type(data)), 2)
  end
  return setmetatable({ data = data, pos = 1, size = #data }, Reader)
end

local function need(self, n)
  if self.pos + n - 1 > self.size then
    error(('bytes: truncated input (need %d bytes at offset %d of %d)'):format(n, self.pos, self.size), 0)
  end
end

function Reader:u8()
  need(self, 1)
  local a = byte(self.data, self.pos)
  self.pos = self.pos + 1
  return a
end

function Reader:u16()
  need(self, 2)
  local a, b = byte(self.data, self.pos, self.pos + 1)
  self.pos = self.pos + 2
  return a + b * 256
end

function Reader:u32()
  need(self, 4)
  local a, b, c, d = byte(self.data, self.pos, self.pos + 3)
  self.pos = self.pos + 4
  return a + b * 256 + c * 65536 + d * 16777216
end

function Reader:i16()
  local n = self:u16()
  return n >= 32768 and n - 65536 or n
end

local function read_bits(self)
  need(self, 4)
  local a, b, c, d = byte(self.data, self.pos, self.pos + 3)
  self.pos = self.pos + 4
  return bor(a, lshift(b, 8), lshift(c, 16), lshift(d, 24))
end

function Reader:f32()
  f32_union.bits = read_bits(self)
  return tonumber(f32_union.value)
end

function Reader:f64()
  f64_union.words[LOW_WORD] = read_bits(self)
  f64_union.words[HIGH_WORD] = read_bits(self)
  return tonumber(f64_union.value)
end

function Reader:bytes(n)
  need(self, n)
  local s = self.data:sub(self.pos, self.pos + n - 1)
  self.pos = self.pos + n
  return s
end

function Reader:str8()
  return self:bytes(self:u8())
end

function Reader:str32()
  return self:bytes(self:u32())
end

function Reader:value()
  local tag = self:u8()
  if tag == TAG_NIL then
    return nil
  elseif tag == TAG_FALSE then
    return false
  elseif tag == TAG_TRUE then
    return true
  elseif tag == TAG_NUMBER then
    return self:f64()
  elseif tag == TAG_STRING then
    return self:str32()
  elseif tag == TAG_TABLE then
    local result = {}
    for _ = 1, self:u32() do
      local key = self:value()
      if key == nil then
        error('bytes: nil table key in encoded value', 0)
      end
      result[key] = self:value()
    end
    return result
  end
  error(('bytes: unknown value tag %d'):format(tag), 0)
end

function Reader:at_end()
  return self.pos > self.size
end

-- Rounds a number to the nearest value representable as a 32-bit float.
function bytes.to_f32(x)
  f32_union.value = x
  return tonumber(f32_union.value)
end

function bytes.encode_value(v)
  return bytes.writer():value(v):finish()
end

function bytes.decode_value(data)
  return bytes.reader(data):value()
end

return bytes
