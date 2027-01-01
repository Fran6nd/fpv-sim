/* A UDP socket connected to one receiver. Winsock on Windows, BSD sockets
 * elsewhere. */
#ifndef GE_UDP_SENDER_H
#define GE_UDP_SENDER_H

#include <stddef.h>
#include <stdint.h>

typedef struct ge_udp_sender ge_udp_sender;

/* Resolves `host` and opens a socket towards host:port. Returns NULL and
 * fills `error` on failure. The caller owns the sender and closes it. */
ge_udp_sender* ge_udp_open(const char* host, uint16_t port, char* error, size_t error_size);

/* Sends one datagram. Returns 1 when the system accepted all of it. */
int ge_udp_send(ge_udp_sender* sender, const uint8_t* data, size_t size);

void ge_udp_close(ge_udp_sender* sender);

#endif
