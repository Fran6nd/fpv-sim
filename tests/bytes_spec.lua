local bytes = require 'src.util.bytes'

describe('bytes', function()
  it('round-trips every fixed-width type at its limits', function()
    local data = bytes.writer()
      :u8(0):u8(255)
      :u16(0):u16(65535)
      :u32(0):u32(4294967295)
      :i16(-32768):i16(32767):i16(-1)
      :f32(1.5):f32(-0.25)
      :f64(math.pi):f64(-1e300)
      :finish()
    local r = bytes.reader(data)
    assert.are.equal(0, r:u8()) assert.are.equal(255, r:u8())
    assert.are.equal(0, r:u16()) assert.are.equal(65535, r:u16())
    assert.are.equal(0, r:u32()) assert.are.equal(4294967295, r:u32())
    assert.are.equal(-32768, r:i16()) assert.are.equal(32767, r:i16()) assert.are.equal(-1, r:i16())
    assert.are.equal(1.5, r:f32()) assert.are.equal(-0.25, r:f32())
    assert.are.equal(math.pi, r:f64()) assert.are.equal(-1e300, r:f64())
    assert.is_true(r:at_end())
  end)

  it('writes little-endian', function()
    assert.are.equal('\1\2', bytes.writer():u16(0x0201):finish())
    assert.are.equal('\1\2\3\4', bytes.writer():u32(0x04030201):finish())
  end)

  it('rounds f32 the same way the wire does', function()
    local value = 0.1
    local wire = bytes.reader(bytes.writer():f32(value):finish()):f32()
    assert.are.equal(bytes.to_f32(value), wire)
    assert.are_not.equal(value, wire)
  end)

  it('stays correct once the conversion code is compiled hot', function()
    for index = 1, 20000 do
      local value = index * 0.37 - 1234.5
      local r = bytes.reader(bytes.writer():f64(value):f32(value):f64(1):f64(0):finish())
      assert.are.equal(value, r:f64())
      assert.are.equal(bytes.to_f32(value), r:f32())
      assert.are.equal(1, r:f64())
      assert.are.equal(0, r:f64())
    end
  end)

  it('round-trips strings, including empty and binary', function()
    local data = bytes.writer():str8(''):str8('pilot'):str32('a\0b'):finish()
    local r = bytes.reader(data)
    assert.are.equal('', r:str8())
    assert.are.equal('pilot', r:str8())
    assert.are.equal('a\0b', r:str32())
  end)

  it('rejects values that do not fit', function()
    assert.has_error(function() bytes.writer():u8(256) end)
    assert.has_error(function() bytes.writer():u8(-1) end)
    assert.has_error(function() bytes.writer():u8(1.5) end)
    assert.has_error(function() bytes.writer():u16(65536) end)
    assert.has_error(function() bytes.writer():u32(4294967296) end)
    assert.has_error(function() bytes.writer():i16(32768) end)
    assert.has_error(function() bytes.writer():str8(('x'):rep(256)) end)
  end)

  it('fails loudly on truncated input', function()
    assert.has_error(function() bytes.reader(''):u8() end)
    assert.has_error(function() bytes.reader('\1'):u16() end)
    assert.has_error(function() bytes.reader('\5abc'):str8() end)
    assert.has_error(function() bytes.reader(42) end)
  end)

  describe('self-describing values', function()
    it('round-trips nested tables', function()
      local value = {
        phase = 'racing',
        start_tick = 360,
        done = false,
        pilots = { [1] = { lap = 2, best = 12.5 }, [7] = { lap = 0, best = 0 } },
      }
      assert.are.same(value, bytes.decode_value(bytes.encode_value(value)))
    end)

    it('round-trips scalars', function()
      assert.is_nil(bytes.decode_value(bytes.encode_value(nil)))
      assert.is_true(bytes.decode_value(bytes.encode_value(true)))
      assert.is_false(bytes.decode_value(bytes.encode_value(false)))
      assert.are.equal('x', bytes.decode_value(bytes.encode_value('x')))
      assert.are.equal(-2.5, bytes.decode_value(bytes.encode_value(-2.5)))
    end)

    it('encodes equal tables identically whatever their build order', function()
      local a, b = {}, {}
      for _, key in ipairs({ 'x', 'y', 'z', 3, 1, 2 }) do a[key] = tostring(key) end
      for _, key in ipairs({ 2, 'z', 1, 'y', 3, 'x' }) do b[key] = tostring(key) end
      assert.are.equal(bytes.encode_value(a), bytes.encode_value(b))
    end)

    it('rejects what it cannot carry', function()
      assert.has_error(function() bytes.encode_value(print) end)
      assert.has_error(function() bytes.encode_value({ [true] = 1 }) end)
      assert.has_error(function() bytes.decode_value('\9') end)
    end)
  end)
end)
