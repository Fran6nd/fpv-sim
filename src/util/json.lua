-- Strict JSON reader (RFC 8259). Decodes a whole document or raises an error
-- naming the byte where it stopped being JSON. There is no writer: the app
-- only reads JSON (the published server list).
--
-- Objects become tables keyed by string, arrays become 1-based tables, and
-- null becomes json.null, so a null member stays distinguishable from a
-- missing one. json.is_array and json.is_object tell the two kinds of table
-- apart, empty ones included. An object that repeats a key is rejected.

local json = {}

json.null = setmetatable({}, { __tostring = function() return 'null' end })

-- Marks the tables that were arrays in the document.
local ARRAY = {}

-- Deepest nesting of arrays and objects accepted, so hostile input cannot
-- overflow the stack.
local MAX_DEPTH = 64

local ESCAPES = {
  ['"'] = '"', ['\\'] = '\\', ['/'] = '/',
  b = '\b', f = '\f', n = '\n', r = '\r', t = '\t',
}

local char, floor = string.char, math.floor

local function fail(position, message)
  error(('json: %s at byte %d'):format(message, position), 0)
end

local function skip_space(text, position)
  return text:find('[^ \t\r\n]', position) or #text + 1
end

local function utf8(code)
  if code < 0x80 then
    return char(code)
  elseif code < 0x800 then
    return char(0xC0 + floor(code / 0x40), 0x80 + code % 0x40)
  elseif code < 0x10000 then
    return char(0xE0 + floor(code / 0x1000), 0x80 + floor(code / 0x40) % 0x40, 0x80 + code % 0x40)
  end
  return char(0xF0 + floor(code / 0x40000), 0x80 + floor(code / 0x1000) % 0x40,
    0x80 + floor(code / 0x40) % 0x40, 0x80 + code % 0x40)
end

local function hex4(text, position)
  local digits = text:match('^%x%x%x%x', position)
  if not digits then
    fail(position, 'expected four hex digits')
  end
  return tonumber(digits, 16)
end

-- Reads the escape after a backslash at `position`. Returns the decoded text
-- and the position after the escape.
local function read_escape(text, position)
  local letter = text:sub(position + 1, position + 1)
  if letter ~= 'u' then
    local plain = ESCAPES[letter]
    if not plain then
      fail(position, 'unknown escape')
    end
    return plain, position + 2
  end
  local code = hex4(text, position + 2)
  local after = position + 6
  if code >= 0xDC00 and code <= 0xDFFF then
    fail(position, 'unpaired low surrogate')
  end
  if code >= 0xD800 and code <= 0xDBFF then
    if text:sub(after, after + 1) ~= '\\u' then
      fail(position, 'unpaired high surrogate')
    end
    local low = hex4(text, after + 2)
    if low < 0xDC00 or low > 0xDFFF then
      fail(after, 'expected a low surrogate')
    end
    code = 0x10000 + (code - 0xD800) * 0x400 + (low - 0xDC00)
    after = after + 6
  end
  return utf8(code), after
end

local function read_string(text, position)
  local parts, count = {}, 0
  local cursor = position + 1
  while true do
    local stop = text:find('["\\%z\1-\31]', cursor)
    if not stop then
      fail(position, 'unterminated string')
    end
    count = count + 1
    parts[count] = text:sub(cursor, stop - 1)
    local found = text:sub(stop, stop)
    if found == '"' then
      return table.concat(parts, '', 1, count), stop + 1
    elseif found == '\\' then
      count = count + 1
      parts[count], cursor = read_escape(text, stop)
    else
      fail(stop, 'control character in a string')
    end
  end
end

local function read_number(text, position)
  local whole = text:match('^%-?%d+', position)
  if not whole then
    fail(position, 'malformed number')
  end
  if whole:match('^%-?0%d') then
    fail(position, 'number with a leading zero')
  end
  local cursor = position + #whole
  local fraction = text:match('^%.%d+', cursor)
  if fraction then
    cursor = cursor + #fraction
  elseif text:sub(cursor, cursor) == '.' then
    fail(cursor, 'malformed number')
  end
  local exponent = text:match('^[eE][+-]?%d+', cursor)
  if exponent then
    cursor = cursor + #exponent
  elseif text:match('^[eE]', cursor) then
    fail(cursor, 'malformed number')
  end
  return tonumber(text:sub(position, cursor - 1)), cursor
end

local LITERALS = { { 'true', true }, { 'false', false }, { 'null', json.null } }

local function read_literal(text, position)
  for _, literal in ipairs(LITERALS) do
    local word = literal[1]
    if text:sub(position, position + #word - 1) == word then
      return literal[2], position + #word
    end
  end
  fail(position, 'unexpected character')
end

local read_value

local function read_array(text, position, depth)
  local array, count = setmetatable({}, ARRAY), 0
  local cursor = skip_space(text, position + 1)
  if text:sub(cursor, cursor) == ']' then
    return array, cursor + 1
  end
  while true do
    count = count + 1
    array[count], cursor = read_value(text, cursor, depth)
    cursor = skip_space(text, cursor)
    local separator = text:sub(cursor, cursor)
    if separator == ']' then
      return array, cursor + 1
    elseif separator ~= ',' then
      fail(cursor, "expected ',' or ']'")
    end
    cursor = skip_space(text, cursor + 1)
  end
end

local function read_object(text, position, depth)
  local object = {}
  local cursor = skip_space(text, position + 1)
  if text:sub(cursor, cursor) == '}' then
    return object, cursor + 1
  end
  while true do
    if text:sub(cursor, cursor) ~= '"' then
      fail(cursor, 'expected a string key')
    end
    local key_position = cursor
    local key
    key, cursor = read_string(text, cursor)
    if object[key] ~= nil then
      fail(key_position, ("duplicate key '%s'"):format(key))
    end
    cursor = skip_space(text, cursor)
    if text:sub(cursor, cursor) ~= ':' then
      fail(cursor, "expected ':'")
    end
    object[key], cursor = read_value(text, skip_space(text, cursor + 1), depth)
    cursor = skip_space(text, cursor)
    local separator = text:sub(cursor, cursor)
    if separator == '}' then
      return object, cursor + 1
    elseif separator ~= ',' then
      fail(cursor, "expected ',' or '}'")
    end
    cursor = skip_space(text, cursor + 1)
  end
end

function read_value(text, position, depth)
  local first = text:sub(position, position)
  if first == '' then
    fail(position, 'unexpected end of input')
  elseif first == '{' or first == '[' then
    if depth >= MAX_DEPTH then
      fail(position, 'nested too deeply')
    end
    local read = first == '{' and read_object or read_array
    return read(text, position, depth + 1)
  elseif first == '"' then
    return read_string(text, position)
  elseif first == '-' or first:match('%d') then
    return read_number(text, position)
  end
  return read_literal(text, position)
end

-- True for a decoded JSON array.
function json.is_array(value)
  return type(value) == 'table' and getmetatable(value) == ARRAY
end

-- True for a decoded JSON object.
function json.is_object(value)
  return type(value) == 'table' and value ~= json.null and getmetatable(value) ~= ARRAY
end

-- Decodes one JSON document. Raises on anything that is not strict JSON,
-- including text after the document.
function json.decode(text)
  if type(text) ~= 'string' then
    error(('json: expected a string, got %s'):format(type(text)), 2)
  end
  local value, cursor = read_value(text, skip_space(text, 1), 0)
  cursor = skip_space(text, cursor)
  if cursor <= #text then
    fail(cursor, 'unexpected text after the document')
  end
  return value
end

return json
