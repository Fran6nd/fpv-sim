#include "udp_sender.h"

#include "platform.h"

#include <stdlib.h>

#if defined(_WIN32)
#  include <ws2tcpip.h>
typedef SOCKET ge_socket;
typedef int ge_send_size;
#  define GE_INVALID_SOCKET INVALID_SOCKET
#  define ge_close_socket closesocket
#else
#  include <netdb.h>
#  include <sys/socket.h>
#  include <sys/types.h>
#  include <unistd.h>
typedef int ge_socket;
typedef size_t ge_send_size;
#  define GE_INVALID_SOCKET (-1)
#  define ge_close_socket close
#endif

enum {
  PORT_TEXT_SIZE = 8,
  SEND_BUFFER_BYTES = 1 << 20  /* room for a burst of keyframe packets */
};

struct ge_udp_sender {
  ge_socket socket;
};

static int network_startup(char* error, size_t error_size) {
#if defined(_WIN32)
  WSADATA data;
  int result = WSAStartup(MAKEWORD(2, 2), &data);
  if (result != 0) {
    ge_set_error(error, error_size, "WSAStartup failed (%d)", result);
    return 0;
  }
#else
  (void) error;
  (void) error_size;
#endif
  return 1;
}

static void network_cleanup(void) {
#if defined(_WIN32)
  WSACleanup();
#endif
}

static ge_socket connect_first(const struct addrinfo* candidates) {
  for (const struct addrinfo* entry = candidates; entry; entry = entry->ai_next) {
    ge_socket handle = socket(entry->ai_family, entry->ai_socktype, entry->ai_protocol);
    if (handle == GE_INVALID_SOCKET) {
      continue;
    }
    if (connect(handle, entry->ai_addr, (socklen_t) entry->ai_addrlen) == 0) {
      return handle;
    }
    ge_close_socket(handle);
  }
  return GE_INVALID_SOCKET;
}

ge_udp_sender* ge_udp_open(const char* host, uint16_t port, char* error, size_t error_size) {
  struct addrinfo hints = { 0 };
  struct addrinfo* candidates = NULL;
  char port_text[PORT_TEXT_SIZE];

  if (!network_startup(error, error_size)) {
    return NULL;
  }

  hints.ai_family = AF_UNSPEC;
  hints.ai_socktype = SOCK_DGRAM;
  hints.ai_protocol = IPPROTO_UDP;
  snprintf(port_text, sizeof(port_text), "%u", (unsigned) port);

  int status = getaddrinfo(host, port_text, &hints, &candidates);
  if (status != 0 || !candidates) {
    ge_set_error(error, error_size, "cannot resolve '%s': %s", host, gai_strerror(status));
    network_cleanup();
    return NULL;
  }

  ge_socket handle = connect_first(candidates);
  freeaddrinfo(candidates);
  if (handle == GE_INVALID_SOCKET) {
    ge_set_error(error, error_size, "cannot open a UDP socket to %s:%u", host, (unsigned) port);
    network_cleanup();
    return NULL;
  }

  /* A larger send buffer is an optimisation; the default still works. */
  int buffer_bytes = SEND_BUFFER_BYTES;
  setsockopt(handle, SOL_SOCKET, SO_SNDBUF, (const char*) &buffer_bytes, sizeof(buffer_bytes));

  ge_udp_sender* sender = calloc(1, sizeof(*sender));
  if (!sender) {
    ge_set_error(error, error_size, "out of memory");
    ge_close_socket(handle);
    network_cleanup();
    return NULL;
  }
  sender->socket = handle;
  return sender;
}

int ge_udp_send(ge_udp_sender* sender, const uint8_t* data, size_t size) {
  return send(sender->socket, (const char*) data, (ge_send_size) size, 0) == (long) size;
}

void ge_udp_close(ge_udp_sender* sender) {
  if (!sender) {
    return;
  }
  ge_close_socket(sender->socket);
  network_cleanup();
  free(sender);
}
