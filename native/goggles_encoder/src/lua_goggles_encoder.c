/*
 * Lua module `goggles_encoder`: the goggles video encoder as a plugin of the
 * client engine.
 *
 *   local encoder = require 'goggles_encoder'
 *   encoder.backend()                        -> 'videotoolbox' | 'media-foundation' | 'vaapi' | 'none'
 *   local stream, reason = encoder.start(width, height, fps, bitrate_kbps, host, port)
 *   stream:push(pixels, stride, time)        -> boolean
 *   stream:stats()                           -> table of counters and the last error
 *   stream:stop()
 *
 * start() returns nil and the reason when the encoder or the socket cannot be
 * opened, or when the encoder refuses the format; it raises only for arguments
 * of the wrong type.
 *
 * push() takes one RGBA frame, top row first, rows `stride` bytes apart, and
 * the capture time in seconds. `pixels` is either a light userdata (the
 * pointer of an engine Image or Blob) or a string. A string is checked to
 * hold the whole frame; a pointer cannot be, so the caller vouches that it
 * addresses `stride` times the frame height bytes.
 *
 * Ownership: push() copies what it needs before it returns, so the caller
 * keeps its pixels. The native session belongs to the stream object; stop()
 * releases it, and so does the garbage collector if stop() was never called.
 * A stopped stream refuses frames and reports empty statistics.
 */
#include "goggles_encoder.h"

#include <limits.h>
#include <stdint.h>

#include <lua.h>
#include <lauxlib.h>

#if defined(_WIN32)
#  define GOGGLES_ENCODER_EXPORT __declspec(dllexport)
#else
#  define GOGGLES_ENCODER_EXPORT __attribute__((visibility("default")))
#endif

#define STREAM_TYPE "fpv.goggles_encoder.stream"
#define MAX_PORT 65535

typedef struct {
  goggles_encoder* encoder;  /* NULL once stopped */
  uint32_t height;           /* rows in a frame, to size-check string pixels */
} encoder_stream;

/* Reads a whole number argument in [0, max]; raises otherwise. */
static uint32_t check_unsigned(lua_State* L, int index, double max, const char* what) {
  lua_Number value = luaL_checknumber(L, index);
  if (!(value >= 0 && value <= max) || value != (lua_Number) (uint32_t) value) {
    luaL_error(L, "goggles_encoder: %s must be a whole number between 0 and %d", what, (int) max);
  }
  return (uint32_t) value;
}

static int l_backend(lua_State* L) {
  lua_pushstring(L, goggles_encoder_backend());
  return 1;
}

static int l_start(lua_State* L) {
  goggles_encoder_config config;
  config.width = check_unsigned(L, 1, INT_MAX, "width");
  config.height = check_unsigned(L, 2, INT_MAX, "height");
  config.fps = check_unsigned(L, 3, INT_MAX, "fps");
  config.bitrate_kbps = check_unsigned(L, 4, INT_MAX, "bitrate");
  config.host = luaL_checkstring(L, 5);
  config.port = (uint16_t) check_unsigned(L, 6, MAX_PORT, "port");

  /* The userdata exists before the session does, so a failed allocation
   * cannot leak an open encoder. */
  encoder_stream* stream = lua_newuserdata(L, sizeof(*stream));
  stream->encoder = NULL;
  stream->height = config.height;
  luaL_getmetatable(L, STREAM_TYPE);
  lua_setmetatable(L, -2);

  char reason[GOGGLES_ENCODER_MESSAGE_SIZE] = "";
  stream->encoder = goggles_encoder_start(&config, reason, sizeof(reason));
  if (!stream->encoder) {
    lua_pushnil(L);
    lua_pushstring(L, reason);
    return 2;
  }
  return 1;
}

static int l_push(lua_State* L) {
  encoder_stream* stream = luaL_checkudata(L, 1, STREAM_TYPE);
  lua_Number stride_value = luaL_checknumber(L, 3);
  lua_Number time = luaL_checknumber(L, 4);
  if (!(stride_value >= 0 && stride_value <= INT_MAX)) {
    return luaL_error(L, "goggles_encoder: stride must be between 0 and %d", INT_MAX);
  }
  size_t stride = (size_t) stride_value;

  const uint8_t* pixels;
  if (lua_type(L, 2) == LUA_TSTRING) {
    size_t size;
    pixels = (const uint8_t*) lua_tolstring(L, 2, &size);
    if (size < stride * stream->height) {
      return luaL_error(L, "goggles_encoder: %d bytes of pixels do not hold %d rows of %d bytes",
                        (int) size, (int) stream->height, (int) stride);
    }
  } else {
    luaL_checktype(L, 2, LUA_TLIGHTUSERDATA);
    pixels = lua_touserdata(L, 2);
  }

  lua_pushboolean(L, stream->encoder && goggles_encoder_push_rgba(stream->encoder, pixels, stride, time));
  return 1;
}

static void set_counter(lua_State* L, const char* name, uint64_t value) {
  lua_pushnumber(L, (lua_Number) value);
  lua_setfield(L, -2, name);
}

static int l_stats(lua_State* L) {
  encoder_stream* stream = luaL_checkudata(L, 1, STREAM_TYPE);
  goggles_encoder_stats stats;
  goggles_encoder_get_stats(stream->encoder, &stats);

  lua_createtable(L, 0, 7);
  set_counter(L, "frames_pushed", stats.frames_pushed);
  set_counter(L, "frames_encoded", stats.frames_encoded);
  set_counter(L, "keyframes", stats.keyframes);
  set_counter(L, "packets_sent", stats.packets_sent);
  set_counter(L, "bytes_sent", stats.bytes_sent);
  set_counter(L, "send_errors", stats.send_errors);
  lua_pushstring(L, stats.last_error);
  lua_setfield(L, -2, "last_error");
  return 1;
}

static int l_stop(lua_State* L) {
  encoder_stream* stream = luaL_checkudata(L, 1, STREAM_TYPE);
  goggles_encoder_stop(stream->encoder);
  stream->encoder = NULL;
  return 0;
}

static const luaL_Reg stream_methods[] = {
  { "push", l_push },
  { "stats", l_stats },
  { "stop", l_stop },
  { "__gc", l_stop },
  { NULL, NULL }
};

static const luaL_Reg module_functions[] = {
  { "backend", l_backend },
  { "start", l_start },
  { NULL, NULL }
};

static void register_functions(lua_State* L, const luaL_Reg* functions) {
#if LUA_VERSION_NUM >= 502
  luaL_setfuncs(L, functions, 0);
#else
  luaL_register(L, NULL, functions);
#endif
}

GOGGLES_ENCODER_EXPORT int luaopen_goggles_encoder(lua_State* L) {
  luaL_newmetatable(L, STREAM_TYPE);
  lua_pushvalue(L, -1);
  lua_setfield(L, -2, "__index");
  register_functions(L, stream_methods);
  lua_pop(L, 1);

  lua_newtable(L);
  register_functions(L, module_functions);
  return 1;
}
