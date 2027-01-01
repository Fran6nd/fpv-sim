local args = require 'src.util.args'

describe('args', function()
  it('parses flags, strings and numbers', function()
    local parsed = args.parse({ '--server', '--port', '5000', '--mode', 'delivery', '--ticks', '10' })
    assert.are.same({ server = true, port = 5000, mode = 'delivery', ticks = 10 }, parsed)
  end)

  it('takes the name of a map to fly', function()
    assert.are.same({ mode = 'race', map = 'hills' }, args.parse({ '--mode', 'race', '--map', 'hills' }))
    assert.has_error(function() args.parse({ '--map' }) end)
    assert.matches('--map NAME', args.usage(), 1, true)
  end)

  it('returns an empty table for no arguments', function()
    assert.are.same({}, args.parse({}))
    assert.are.same({}, args.parse(nil))
  end)

  it('rejects unknown options and shows the usage', function()
    local ok, problem = pcall(args.parse, { '--bogus' })
    assert.is_false(ok)
    assert.matches('--bogus', problem, 1, true)
    assert.matches('--server', problem, 1, true)
  end)

  it('rejects a missing or non-numeric value', function()
    assert.has_error(function() args.parse({ '--port' }) end)
    assert.has_error(function() args.parse({ '--port', 'abc' }) end)
  end)

  it('finds a flag anywhere in the list', function()
    assert.is_true(args.has({ '--mode', 'race', '--vr' }, '--vr'))
    assert.is_false(args.has({ '--mode', 'race' }, '--vr'))
    assert.is_false(args.has(nil, '--vr'))
  end)

  it('selects the server profile from the flag', function()
    assert.is_true(args.is_server({ '--server' }))
    if os.getenv('FPV_PROFILE') ~= 'server' then
      assert.is_false(args.is_server({ '--mode', 'race' }))
    end
  end)
end)
