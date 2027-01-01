-- Integration with an external goggles link helper.
--
-- DJI Goggles 3 take no video input on their own, so feeding them the
-- simulator's view needs a separate helper program that you supply and run on
-- your own goggles: it prepares the goggles to receive a feed and then accepts
-- that feed. That helper is NOT part of this project; this file only tells the
-- app how to invoke the one you have.
--
-- Until `helper` points at a real program the in-app goggles link stays
-- disabled and the setup screen says so. Nothing here is run automatically;
-- every step is started by the pilot from the setup screen.
--
-- Each command is a list of arguments passed to `helper`. These tokens are
-- substituted before the command runs:
--   {width} {height}   the video format from the setup screen, in pixels
--   {fps}              frames per second (this file's `fps`)
--   {bitrate}          target bitrate in kilobits per second (`bitrate_kbps`)
--   {host} {port}      where the app offers the encoded video (`host`, `port`)

return {
  -- Absolute path to the external goggles link helper. Empty disables the link.
  helper = '',

  -- Check whether connected goggles are ready for a feed. Short-lived.
  detect_args = { 'detect' },

  -- Prepare the goggles to receive a feed ("install the receiver"). Short-lived;
  -- its output is shown to the pilot.
  install_args = { 'install-receiver' },

  -- Start forwarding the app's video to the goggles. Long-running; the app
  -- leaves it running until the pilot stops the link or quits.
  stream_args = {
    'stream',
    '--width', '{width}',
    '--height', '{height}',
    '--fps', '{fps}',
    '--bitrate', '{bitrate}',
    '--source', '{host}:{port}',
  },

  -- Where the app publishes the encoded video for the helper to forward.
  host = '127.0.0.1',
  port = 8554,
  fps = 60,
  bitrate_kbps = 8000,
}
