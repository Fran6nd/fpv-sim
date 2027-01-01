local address = require 'src.net.address'

describe('address', function()
  it('takes a host alone and uses the default port', function()
    assert.are.same({ 'play.example.org', 47420 }, { address.parse('play.example.org', 47420) })
    assert.are.same({ '192.168.1.20', 47420 }, { address.parse('192.168.1.20', 47420) })
  end)

  it('takes a host with a port', function()
    assert.are.same({ 'my-box', 5000 }, { address.parse('my-box:5000', 47420) })
    assert.are.same({ '10.0.0.2', 65535 }, { address.parse('10.0.0.2:65535', 47420) })
  end)

  it('explains what is wrong with anything else', function()
    for _, text in ipairs({ '', ':5000', 'a b', 'host:', 'host:port', 'host:0', 'host:65536', 'host:1:2', 'h/ost', 'host:-1' }) do
      local host, problem = address.parse(text, 47420)
      assert.is_nil(host, text)
      assert.is_string(problem)
    end
    assert.is_nil(address.parse(nil, 47420))
  end)

  it('formats what the transport connects to', function()
    assert.are.equal('10.0.0.2:47420', address.format('10.0.0.2', 47420))
  end)
end)
