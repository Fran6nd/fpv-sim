// Lua module `udp`: non-blocking IPv4 datagram sockets with broadcast.
//
//   local udp = require 'udp'
//   local socket = udp.open({ port = 47421, broadcast = true, reuse = true })
//   socket:send(data, '255.255.255.255', 47421)   -> true | nil, message
//   local data, host, port = socket:receive()     -> nil when nothing waits
//   socket:close()
//
// open() raises when the socket cannot be created or bound. `port` 0 (the
// default) lets the system pick one. `reuse` lets several processes on one
// machine bind the same port, so each of them hears a broadcast. Addresses are
// dotted IPv4 strings; there is no name resolution. A datagram longer than
// MAX_DATAGRAM bytes is dropped.
//
// Ownership: the socket belongs to the Lua object. close() releases it; so
// does the garbage collector if close() was never called.
//
// Portability: Winsock 2 on Windows, BSD sockets on macOS and Linux.

#ifdef _WIN32
#ifndef _WIN32_WINNT
#define _WIN32_WINNT 0x0600
#endif
#include <winsock2.h>
#include <ws2tcpip.h>
typedef SOCKET socket_handle;
typedef int socket_length;
#define NO_SOCKET INVALID_SOCKET
#define UDP_EXPORT __declspec(dllexport)
#else
#include <arpa/inet.h>
#include <errno.h>
#include <fcntl.h>
#include <netinet/in.h>
#include <sys/socket.h>
#include <sys/types.h>
#include <unistd.h>
typedef int socket_handle;
typedef socklen_t socket_length;
#define NO_SOCKET (-1)
#define UDP_EXPORT __attribute__((visibility("default")))
#endif

#include <stdio.h>
#include <string.h>

#include <lua.h>
#include <lauxlib.h>

#define SOCKET_TYPE "fpv.udp.socket"
#define MAX_DATAGRAM 2048
#define MAX_PORT 65535
#define MESSAGE_SIZE 256

typedef struct {
  socket_handle handle;
} udp_socket;

enum receive_failure { FAILURE_NONE_WAITING, FAILURE_DROPPED, FAILURE_ERROR };

#ifdef _WIN32

static int last_error(void) {
  return WSAGetLastError();
}

static void describe_error(int code, char* out, size_t size) {
  DWORD length = FormatMessageA(FORMAT_MESSAGE_FROM_SYSTEM | FORMAT_MESSAGE_IGNORE_INSERTS, NULL,
    (DWORD) code, 0, out, (DWORD) size, NULL);
  while (length > 0 && (out[length - 1] == '\n' || out[length - 1] == '\r' || out[length - 1] == ' ')) {
    out[--length] = '\0';
  }
  if (length == 0) {
    snprintf(out, size, "socket error %d", code);
  }
}

static void close_handle(socket_handle handle) {
  closesocket(handle);
}

static int set_nonblocking(socket_handle handle) {
  u_long enabled = 1;
  return ioctlsocket(handle, FIONBIO, &enabled) == 0;
}

static int start_sockets(void) {
  WSADATA data;
  return WSAStartup(MAKEWORD(2, 2), &data);
}

// A datagram too long for the buffer is reported as an error on Windows; so
// is the ICMP answer to an earlier send that reached no listener.
static enum receive_failure classify_receive_failure(int code) {
  if (code == WSAEWOULDBLOCK) return FAILURE_NONE_WAITING;
  if (code == WSAEMSGSIZE || code == WSAECONNRESET || code == WSAENETRESET) return FAILURE_DROPPED;
  return FAILURE_ERROR;
}

static int is_interrupted(int code) {
  return code == WSAEINTR;
}

#else

static int last_error(void) {
  return errno;
}

static void describe_error(int code, char* out, size_t size) {
  snprintf(out, size, "%s", strerror(code));
}

static void close_handle(socket_handle handle) {
  close(handle);
}

static int set_nonblocking(socket_handle handle) {
  int flags = fcntl(handle, F_GETFL, 0);
  return flags != -1 && fcntl(handle, F_SETFL, flags | O_NONBLOCK) != -1;
}

static int start_sockets(void) {
  return 0;
}

static enum receive_failure classify_receive_failure(int code) {
  if (code == EAGAIN || code == EWOULDBLOCK) return FAILURE_NONE_WAITING;
  if (code == ECONNREFUSED) return FAILURE_DROPPED;
  return FAILURE_ERROR;
}

static int is_interrupted(int code) {
  return code == EINTR;
}

#endif

static int set_flag(socket_handle handle, int option) {
  int enabled = 1;
  return setsockopt(handle, SOL_SOCKET, option, (const char*) &enabled, sizeof(enabled)) == 0;
}

// Closes the half-made socket and raises a Lua error naming what failed.
static int fail_open(lua_State* L, udp_socket* self, const char* what) {
  char message[MESSAGE_SIZE];
  describe_error(last_error(), message, sizeof(message));
  if (self->handle != NO_SOCKET) {
    close_handle(self->handle);
    self->handle = NO_SOCKET;
  }
  return luaL_error(L, "udp: %s: %s", what, message);
}

static int push_failure(lua_State* L, const char* what, int code) {
  char message[MESSAGE_SIZE];
  describe_error(code, message, sizeof(message));
  lua_pushnil(L);
  lua_pushfstring(L, "udp: %s: %s", what, message);
  return 2;
}

static int read_flag(lua_State* L, int table, const char* field) {
  lua_getfield(L, table, field);
  int value = lua_toboolean(L, -1);
  lua_pop(L, 1);
  return value;
}

static int read_port(lua_State* L, int table) {
  lua_getfield(L, table, "port");
  lua_Integer port = luaL_optinteger(L, -1, 0);
  lua_pop(L, 1);
  if (port < 0 || port > MAX_PORT) {
    return luaL_error(L, "udp: port %d is out of range", (int) port);
  }
  return (int) port;
}

static udp_socket* check_socket(lua_State* L) {
  return (udp_socket*) luaL_checkudata(L, 1, SOCKET_TYPE);
}

static udp_socket* check_open_socket(lua_State* L) {
  udp_socket* self = check_socket(L);
  if (self->handle == NO_SOCKET) {
    luaL_error(L, "udp: the socket is closed");
  }
  return self;
}

static int l_open(lua_State* L) {
  int port = 0, broadcast = 0, reuse = 0;
  if (!lua_isnoneornil(L, 1)) {
    luaL_checktype(L, 1, LUA_TTABLE);
    port = read_port(L, 1);
    broadcast = read_flag(L, 1, "broadcast");
    reuse = read_flag(L, 1, "reuse");
  }

  // The userdata exists before the socket, so the collector releases the
  // socket even if a later step raises.
  udp_socket* self = (udp_socket*) lua_newuserdata(L, sizeof(udp_socket));
  self->handle = NO_SOCKET;
  luaL_getmetatable(L, SOCKET_TYPE);
  lua_setmetatable(L, -2);

  self->handle = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP);
  if (self->handle == NO_SOCKET) {
    return fail_open(L, self, "cannot create a socket");
  }
  if (!set_nonblocking(self->handle)) {
    return fail_open(L, self, "cannot make the socket non-blocking");
  }
  if (broadcast && !set_flag(self->handle, SO_BROADCAST)) {
    return fail_open(L, self, "cannot enable broadcast");
  }
  if (reuse) {
    if (!set_flag(self->handle, SO_REUSEADDR)) {
      return fail_open(L, self, "cannot share the port");
    }
#ifdef SO_REUSEPORT
    if (!set_flag(self->handle, SO_REUSEPORT)) {
      return fail_open(L, self, "cannot share the port");
    }
#endif
  }

  struct sockaddr_in address;
  memset(&address, 0, sizeof(address));
  address.sin_family = AF_INET;
  address.sin_addr.s_addr = htonl(INADDR_ANY);
  address.sin_port = htons((unsigned short) port);
  if (bind(self->handle, (struct sockaddr*) &address, sizeof(address)) != 0) {
    return fail_open(L, self, "cannot bind the port");
  }
  return 1;
}

static int l_send(lua_State* L) {
  udp_socket* self = check_open_socket(L);
  size_t length;
  const char* data = luaL_checklstring(L, 2, &length);
  const char* host = luaL_checkstring(L, 3);
  lua_Integer port = luaL_checkinteger(L, 4);
  luaL_argcheck(L, length <= MAX_DATAGRAM, 2, "datagram too long");
  luaL_argcheck(L, port >= 1 && port <= MAX_PORT, 4, "port out of range");

  struct sockaddr_in address;
  memset(&address, 0, sizeof(address));
  address.sin_family = AF_INET;
  address.sin_port = htons((unsigned short) port);
  if (inet_pton(AF_INET, host, &address.sin_addr) != 1) {
    return luaL_argerror(L, 3, "not a dotted IPv4 address");
  }

  for (;;) {
    int sent = (int) sendto(self->handle, data, (int) length, 0, (struct sockaddr*) &address, sizeof(address));
    if (sent >= 0) {
      lua_pushboolean(L, 1);
      return 1;
    }
    int code = last_error();
    if (!is_interrupted(code)) {
      return push_failure(L, "cannot send", code);
    }
  }
}

static int l_receive(lua_State* L) {
  udp_socket* self = check_open_socket(L);
  char buffer[MAX_DATAGRAM];
  char host[INET_ADDRSTRLEN];

  for (;;) {
    struct sockaddr_in address;
    socket_length address_size = sizeof(address);
    memset(&address, 0, sizeof(address));
    int received = (int) recvfrom(self->handle, buffer, (int) sizeof(buffer), 0, (struct sockaddr*) &address, &address_size);
    if (received >= 0) {
      if (address.sin_family != AF_INET || !inet_ntop(AF_INET, &address.sin_addr, host, sizeof(host))) {
        continue;
      }
      lua_pushlstring(L, buffer, (size_t) received);
      lua_pushstring(L, host);
      lua_pushinteger(L, ntohs(address.sin_port));
      return 3;
    }
    int code = last_error();
    if (is_interrupted(code)) {
      continue;
    }
    switch (classify_receive_failure(code)) {
      case FAILURE_NONE_WAITING:
        lua_pushnil(L);
        return 1;
      case FAILURE_DROPPED:
        continue;
      case FAILURE_ERROR:
        return push_failure(L, "cannot receive", code);
    }
  }
}

// The local port the socket is bound to; useful after opening with port 0.
static int l_port(lua_State* L) {
  udp_socket* self = check_open_socket(L);
  struct sockaddr_in address;
  socket_length address_size = sizeof(address);
  if (getsockname(self->handle, (struct sockaddr*) &address, &address_size) != 0) {
    return push_failure(L, "cannot read the local port", last_error());
  }
  lua_pushinteger(L, ntohs(address.sin_port));
  return 1;
}

static int l_close(lua_State* L) {
  udp_socket* self = check_socket(L);
  if (self->handle != NO_SOCKET) {
    close_handle(self->handle);
    self->handle = NO_SOCKET;
  }
  return 0;
}

static const luaL_Reg socket_methods[] = {
  { "send", l_send },
  { "receive", l_receive },
  { "port", l_port },
  { "close", l_close },
  { "__gc", l_close },
  { NULL, NULL }
};

static void register_functions(lua_State* L, const luaL_Reg* functions) {
#if LUA_VERSION_NUM >= 502
  luaL_setfuncs(L, functions, 0);
#else
  luaL_register(L, NULL, functions);
#endif
}

UDP_EXPORT int luaopen_udp(lua_State* L) {
  int problem = start_sockets();
  if (problem != 0) {
    char message[MESSAGE_SIZE];
    describe_error(problem, message, sizeof(message));
    return luaL_error(L, "udp: cannot start the socket library: %s", message);
  }

  luaL_newmetatable(L, SOCKET_TYPE);
  lua_pushvalue(L, -1);
  lua_setfield(L, -2, "__index");
  register_functions(L, socket_methods);
  lua_pop(L, 1);

  lua_newtable(L);
  lua_pushcfunction(L, l_open);
  lua_setfield(L, -2, "open");
  return 1;
}
