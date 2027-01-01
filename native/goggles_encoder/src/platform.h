/* Small portability layer: a mutex and bounded string formatting. */
#ifndef GE_PLATFORM_H
#define GE_PLATFORM_H

#include <stdarg.h>
#include <stddef.h>
#include <stdio.h>

#if defined(_WIN32)
#  include <winsock2.h>
#  include <windows.h>
typedef CRITICAL_SECTION ge_mutex;
static inline void ge_mutex_init(ge_mutex* mutex) { InitializeCriticalSection(mutex); }
static inline void ge_mutex_destroy(ge_mutex* mutex) { DeleteCriticalSection(mutex); }
static inline void ge_mutex_lock(ge_mutex* mutex) { EnterCriticalSection(mutex); }
static inline void ge_mutex_unlock(ge_mutex* mutex) { LeaveCriticalSection(mutex); }
#else
#  include <pthread.h>
typedef pthread_mutex_t ge_mutex;
static inline void ge_mutex_init(ge_mutex* mutex) { pthread_mutex_init(mutex, NULL); }
static inline void ge_mutex_destroy(ge_mutex* mutex) { pthread_mutex_destroy(mutex); }
static inline void ge_mutex_lock(ge_mutex* mutex) { pthread_mutex_lock(mutex); }
static inline void ge_mutex_unlock(ge_mutex* mutex) { pthread_mutex_unlock(mutex); }
#endif

/* Writes a formatted message into a caller's buffer; a NULL or empty buffer
 * is allowed and ignored. */
static inline void ge_set_error(char* buffer, size_t size, const char* format, ...) {
  if (!buffer || size == 0) {
    return;
  }
  va_list arguments;
  va_start(arguments, format);
  vsnprintf(buffer, size, format, arguments);
  va_end(arguments);
}

#endif
