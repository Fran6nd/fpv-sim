# Goggles video encoder

A native plugin of the client engine that turns the FPV video target into a
live H.264 stream for the goggles link (`src/bridge/goggles_link.lua`). It is
compiled with the engine and loaded with `require 'goggles_encoder'`, like
`native/udp`. The headless server never builds or loads it.

```
client frame loop ── RGBA frame ──▶ goggles_encoder ── RTP/H.264 over UDP ──▶ helper ──▶ goggles
 (video target readback)            (this plugin)       host:port              (yours)
```

## Build

```bash
make lovr-client            # builds the engine with the encoder plugin next to it
make goggles-encoder        # builds and runs only the native tests, without the engine
```

`scripts/build-lovr.sh client` lists this directory in `LOVR_PLUGINS`, so
LÖVR's build compiles the `goggles_encoder` module, links it against the
engine's Lua and places `goggles_encoder.{so,dll}` next to the client binary
in `build/client/bin/`. The server target does not list it. An engine without
the plugin (a stock LÖVR) still runs the game; starting a stream then fails
with a message saying the encoder is not built in.

`scripts/build-goggles-encoder.sh` configures this directory on its own into
`build/native/goggles_encoder/` and runs the tests with CTest. It needs no Lua
and installs nothing.

The H.264 encoder is the operating system's own, so there is nothing to
download and no codec is shipped with the project:

| Platform | Encoder | Needs | Source |
|---|---|---|---|
| macOS | VideoToolbox (hardware) | Xcode command line tools | `src/backend_videotoolbox.c` |
| Windows | Media Foundation H.264 encoder | Visual Studio or MinGW-w64; run the script from a bash shell such as Git Bash | `src/backend_media_foundation.c` |
| Linux | VAAPI (hardware) through libva | `libva-dev` and `pkg-config`; a GPU driver with H.264 encoding at run time | `src/backend_vaapi.c` |

On Linux without the libva development files the plugin is still built, with
`src/backend_unavailable.c` in place of an encoder: starting a stream then
fails with a message saying so, and the link reports the failure.

Environment variables for both scripts: `BUILD_TYPE` (default `Release`) and
`GENERATOR` (default Ninja when installed).

## Stream format

What the plugin sends to `host:port` (from `data/input/goggles.lua`):

- **Transport:** RTP over UDP, one stream, packets of at most 1200 bytes.
- **Payload:** H.264 per RFC 6184, packetization-mode 1 — single NAL unit
  packets, and FU-A fragments for units that do not fit. Payload type 96,
  90 kHz timestamps taken from each frame's capture time, marker bit on the
  last packet of each frame.
- **Video:** 4:2:0, BT.709 video range, main profile (constrained baseline on
  VAAPI hardware without main), no B-frames, one keyframe per second. SPS and
  PPS are sent in-band in front of every keyframe, so a receiver can join at
  any time and needs no out-of-band parameter sets.

A receiver that wants an SDP description can use:

```
v=0
o=- 0 0 IN IP4 127.0.0.1
s=FPV Sim
c=IN IP4 127.0.0.1
t=0 0
m=video 8554 RTP/AVP 96
a=rtpmap:96 H264/90000
a=fmtp:96 packetization-mode=1
```

## Interface and ownership

`include/goggles_encoder.h` is the encoder's C interface, which the native
tests call directly. `src/lua_goggles_encoder.c` wraps it as the Lua module
(`start`, then `push`, `stats` and `stop` on the stream it returns), and
`src/bridge/goggles_encoder.lua` is the client's binding to that module.

- `goggles_encoder_start` opens the encoder and the socket and returns a
  session the caller owns; `goggles_encoder_stop` flushes and releases both.
  In Lua the stream object owns the session: `stop()` releases it, and so
  does the garbage collector if `stop()` was never called.
- `goggles_encoder_push_rgba` copies the frame before returning. The caller
  keeps ownership of the pixels; the video target texture itself never crosses
  into native code — the client reads it back and passes the bytes.
- One thread at a time may call into a session.

## Layout

```
include/goggles_encoder.h    the encoder's C interface
src/lua_goggles_encoder.c    the Lua module: the plugin's entry point
src/session.c                the session: validate, convert, encode, send
src/backend.h                the interface every platform encoder implements
src/backend_*.c              one per platform; the build compiles exactly one
src/pixel_convert.c          RGBA to NV12
src/h264_nal.c               splitting encoder output into NAL units
src/h264_headers.c           SPS, PPS and slice headers (VAAPI supplies none)
src/rtp_h264.c               RTP packetization
src/udp_sender.c             the socket (Winsock or BSD sockets)
tests/unit.c                 tests of everything platform-independent
tests/loopback.c             encodes frames and receives the stream locally
```

## Tests

`unit` runs everywhere. `loopback` drives the real encoder and checks the
stream it receives on a local socket; where no encoder can be opened (no
libva, no GPU encoder, a machine without the Media Foundation codecs) it
reports why and is skipped. To look at the stream it produces:

```bash
build/native/goggles_encoder/goggles_encoder_loopback --dump out.h264
```
