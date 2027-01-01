local version = require 'src.util.version'

local STAMP = 'src.util.version_stamp'

describe('version', function()
  it('formats the parts as YYYY.MM.DD.n', function()
    assert.are.equal('2027.03.14.2', version.format({ year = 2027, month = 3, day = 14, build = 2 }))
    assert.are.equal('2027.12.01.0', version.format({ year = 2027, month = 12, day = 1, build = 0 }))
    assert.are.equal('2027.03.14.117', version.format({ year = 2027, month = 3, day = 14, build = 117 }))
  end)

  it('round-trips through parse and format', function()
    for _, text in ipairs({ '2027.03.14.2', '2027.01.01.0', '2028.02.29.31', '2027.11.30.5-dev' }) do
      assert.are.equal(text, version.format(assert(version.parse(text))))
    end
    assert.are.same({ year = 2027, month = 3, day = 14, build = 2, dev = false }, version.parse('2027.03.14.2'))
  end)

  it('rejects anything that is not of the shape', function()
    for _, text in ipairs({
      '', '2027.3.14.2', '2027.03.14', '2027.03.14.2.1', 'v2027.03.14.2', '2027.13.01.0', '2027.00.10.0',
      '2027.04.31.0', '2027.03.00.1', '2027.03.14.-1', '2027.03.14.x', '2027-03-14.2', '2027.03.14.2-beta',
      ' 2027.03.14.2', 'nightly-20270314-abc1234',
    }) do
      local parts, problem = version.parse(text)
      assert.is_nil(parts, text)
      assert.is_string(problem)
    end
    assert.is_nil(version.parse(20270314))
    assert.has_error(function() version.format({ year = 2027, month = 13, day = 1, build = 0 }) end)
    assert.has_error(function() version.format({ year = 2027, month = 3, day = 1, build = 1.5 }) end)
  end)

  it('orders by date first and by build within a day', function()
    assert.are.equal(0, version.compare('2027.03.14.2', '2027.03.14.2'))
    assert.are.equal(1, version.compare('2027.03.14.3', '2027.03.14.2'))
    assert.are.equal(-1, version.compare('2027.03.14.2', '2027.03.14.10'))
    assert.are.equal(1, version.compare('2027.03.15.0', '2027.03.14.9'))
    assert.are.equal(1, version.compare('2027.04.01.0', '2027.03.31.9'))
    assert.are.equal(-1, version.compare('2026.12.31.9', '2027.01.01.0'))
    assert.are.equal(0, version.compare('2027.03.14.0-dev', '2027.03.14.0'))
    assert.are.equal(1, version.compare(version.parse('2027.03.14.1'), '2027.03.14.0'))
    assert.has_error(function() version.compare('2027.03.14.2', 'latest') end)
  end)

  it('tells builds of one day from builds of different days', function()
    assert.is_true(version.same_day('2027.03.14.0', '2027.03.14.7'))
    assert.is_false(version.same_day('2027.03.14.0', '2027.03.15.0'))
  end)

  describe('current', function()
    local saved

    before_each(function()
      saved = package.loaded[STAMP]
    end)

    after_each(function()
      package.loaded[STAMP] = saved
      package.preload[STAMP] = nil
    end)

    it('is the stamped version when the build was stamped', function()
      package.loaded[STAMP] = '2027.03.14.2'
      assert.are.equal('2027.03.14.2', version.current())
    end)

    it("falls back to today's date, build 0, marked as a development build", function()
      package.loaded[STAMP] = nil
      package.preload[STAMP] = function() error(("module '%s' not found: no stamp"):format(STAMP), 0) end
      local today = os.date('*t')
      local current = version.current()
      assert.are.equal(('%04d.%02d.%02d.0-dev'):format(today.year, today.month, today.day), current)
      assert.is_true(version.parse(current).dev)
    end)

    it('builds the development version from any date', function()
      assert.are.equal('2027.01.09.0-dev', version.development({ year = 2027, month = 1, day = 9 }))
    end)

    it('refuses a stamp that is not a version, and a stamp that fails to load', function()
      package.loaded[STAMP] = 'nightly'
      assert.has_error(function() version.current() end)
      package.loaded[STAMP] = nil
      package.preload[STAMP] = function() error('syntax error in the stamp', 0) end
      assert.has_error(function() version.current() end)
    end)
  end)
end)
