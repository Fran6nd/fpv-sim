local json = require 'src.util.json'

describe('json', function()
  it('decodes scalars', function()
    assert.are.equal(42, json.decode('42'))
    assert.are.equal(-0.5, json.decode(' -0.5 '))
    assert.are.equal(1200, json.decode('1.2e3'))
    assert.are.equal(0.25, json.decode('25E-2'))
    assert.is_true(json.decode('true'))
    assert.is_false(json.decode('false'))
    assert.are.equal(json.null, json.decode('null'))
    assert.are.equal('hi', json.decode('"hi"'))
  end)

  it('decodes arrays and objects, nested', function()
    assert.are.same({}, json.decode('[]'))
    assert.are.same({}, json.decode('{ }'))
    assert.are.same({ 1, 'two', { 3 } }, json.decode('[1, "two", [3]]'))
    assert.are.same(
      { name = 'a', list = { { x = 1 }, { x = 2 } }, on = true },
      json.decode('{\n  "name": "a",\r\n\t"list": [{"x": 1}, {"x": 2}],\n  "on": true\n}'))
  end)

  it('tells arrays from objects, empty ones included', function()
    assert.is_true(json.is_array(json.decode('[]')))
    assert.is_true(json.is_array(json.decode('[1]')))
    assert.is_false(json.is_array(json.decode('{}')))
    assert.is_true(json.is_object(json.decode('{}')))
    assert.is_false(json.is_object(json.decode('[]')))
    assert.is_false(json.is_object(json.decode('null')))
    assert.is_false(json.is_object(json.decode('"text"')))
  end)

  it('keeps null apart from a missing member', function()
    local value = json.decode('{"region": null}')
    assert.are.equal(json.null, value.region)
    assert.is_nil(value.other)
  end)

  it('decodes string escapes', function()
    assert.are.equal('a"b\\c/d\n\t', json.decode([["a\"b\\c\/d\n\t"]]))
    assert.are.equal('\195\169', json.decode([["\u00e9"]]))
    assert.are.equal('\226\130\172', json.decode([["\u20AC"]]))
    assert.are.equal('\240\159\154\128', json.decode([["\ud83d\ude80"]]))
    assert.are.equal('caf\195\169', json.decode('"caf\195\169"'))
  end)

  it('rejects what is not strict JSON, naming the byte', function()
    for _, text in ipairs({
      '', '   ', '{', '[1, 2', '[1,]', '{"a":1,}', "{'a':1}", '{a:1}', '{"a" 1}', '{"a":}', '[1 2]',
      '01', '1.', '.5', '+1', '1e', '-', 'tru', 'nil', 'NaN', 'Infinity', '"open', '"tab\there"',
      [["\x41"]], [["\u12"]], [["\ud83d"]], [["\ude80"]], [["\ud83dx"]], '1 2', '[] []', '{"a":1} x',
      '// comment\n1', '{"a":1,"a":2}',
    }) do
      local ok, problem = pcall(json.decode, text)
      assert.is_false(ok, 'accepted: ' .. text)
      assert.matches('^json: .+ at byte %d+$', problem)
    end
  end)

  it('rejects input that is not text, and nesting deep enough to exhaust the stack', function()
    assert.has_error(function() json.decode(nil) end)
    assert.has_error(function() json.decode({}) end)
    local ok, problem = pcall(json.decode, ('['):rep(100000))
    assert.is_false(ok)
    assert.matches('nested too deeply', problem, 1, true)
    assert.are.same({ { { 1 } } }, json.decode('[[[1]]]'))
  end)
end)
