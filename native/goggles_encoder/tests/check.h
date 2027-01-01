/* Minimal checks for the native tests: a failed check prints where it
 * happened and marks the run as failed; the program reports at the end. */
#ifndef GE_TEST_CHECK_H
#define GE_TEST_CHECK_H

#include <stdio.h>

static int check_failures = 0;
static int check_count = 0;

#define CHECK(condition)                                                        \
  do {                                                                          \
    check_count++;                                                              \
    if (!(condition)) {                                                         \
      check_failures++;                                                         \
      fprintf(stderr, "%s:%d: check failed: %s\n", __FILE__, __LINE__, #condition); \
    }                                                                           \
  } while (0)

#define CHECK_EQUAL(expected, actual)                                           \
  do {                                                                          \
    long long check_expected = (long long) (expected);                          \
    long long check_actual = (long long) (actual);                              \
    check_count++;                                                              \
    if (check_expected != check_actual) {                                       \
      check_failures++;                                                         \
      fprintf(stderr, "%s:%d: %s: expected %lld, got %lld\n", __FILE__, __LINE__, #actual, \
              check_expected, check_actual);                                    \
    }                                                                           \
  } while (0)

static int check_report(const char* name) {
  if (check_failures > 0) {
    fprintf(stderr, "%s: %d of %d checks failed\n", name, check_failures, check_count);
    return 1;
  }
  printf("%s: %d checks passed\n", name, check_count);
  return 0;
}

#endif
