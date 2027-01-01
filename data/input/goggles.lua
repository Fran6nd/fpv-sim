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
--   {host} {port}      where the app sends the encoded video (`host`, `port`)
--
-- The video the app sends while the link is streaming:
--   transport   RTP over UDP, sent to `host`:`port`; the helper listens there
--   payload     H.264 (RFC 6184, packetization-mode 1: single NAL unit packets
--               and FU-A fragments), payload type 96, 90 kHz clock
--   stream      {width} x {height}, 4:2:0, main profile (constrained baseline
--               on hardware without main), no B-frames, a keyframe every
--               second with SPS and PPS sent in-band before it
--   packets     at most 1200 bytes; the marker bit ends each frame
-- As an SDP description, for a helper or player that wants one:
--   m=video {port} RTP/AVP 96
--   c=IN IP4 {host}
--   a=rtpmap:96 H264/90000
--   a=fmtp:96 packetization-mode=1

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

  -- Where the app sends the encoded video for the helper to forward, and the
  -- frame rate and bitrate it is encoded at.
  host = '127.0.0.1',
  port = 8554,
  fps = 60,
  bitrate_kbps = 8000,
}
