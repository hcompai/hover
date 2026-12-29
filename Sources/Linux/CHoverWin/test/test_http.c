// http.h against http_server.py: streaming chunk timing, headers, bodies, no redirects, cancellation, timeouts, failures.
#define _GNU_SOURCE
#include <assert.h>
#include <pthread.h>
#include <signal.h>
#include <sys/prctl.h>
#include <sys/wait.h>
#include <unistd.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <wchar.h>

#include "http.h"

typedef struct {
  pthread_mutex_t lock;
  pthread_cond_t changed;
  pthread_t caller;
  int events[64], count;
  double data_at[16];
  int data_count;
  char body[4096];
  size_t body_length;
  wchar_t headers[2048];
  int64_t status, done;
  double start;
  bool freed, wrong_thread, after_free;
} Seen;

static double now(void) {
  struct timespec t;
  clock_gettime(CLOCK_MONOTONIC, &t);
  return t.tv_sec + t.tv_nsec / 1e9;
}

static void heard(void *context, int32_t event, const void *data, int64_t a, int64_t b) {
  (void)b;
  Seen *s = context;
  pthread_mutex_lock(&s->lock);
  if (pthread_equal(pthread_self(), s->caller)) s->wrong_thread = true;
  if (s->freed) s->after_free = true;
  if (s->count < 64) s->events[s->count++] = event;
  switch (event) {
    case HV_HTTP_HEAD:
      s->status = a;
      wcsncpy(s->headers, ((const HVHttpHead *)data)->headers, 2047);
      break;
    case HV_HTTP_DATA:
      if (s->data_count < 16) s->data_at[s->data_count++] = now() - s->start;
      if (s->body_length + (size_t)a < sizeof s->body) memcpy(s->body + s->body_length, data, (size_t)a), s->body_length += (size_t)a;
      break;
    case HV_HTTP_DONE:
      s->done = a;
      break;
    case HV_HTTP_FREE:
      s->freed = true;
      break;
  }
  pthread_cond_broadcast(&s->changed);
  pthread_mutex_unlock(&s->lock);
}

static int port;

static HVHttp *start(Seen *s, const wchar_t *method, const wchar_t *path, const wchar_t *headers, const char *body, int timeout_ms, uint16_t to) {
  memset(s, 0, sizeof *s);
  pthread_mutex_init(&s->lock, NULL);
  pthread_cond_init(&s->changed, NULL);
  s->caller = pthread_self();
  s->start = now();
  HVHttpRequest r = {L"127.0.0.1", path, method, headers, to ? to : (uint16_t)port, false, false, true, body, body ? (uint32_t)strlen(body) : 0, timeout_ms};
  return hv_http_start(&r, heard, s);
}

static void wait_freed(Seen *s, HVHttp *x) {
  pthread_mutex_lock(&s->lock);
  while (!s->freed) pthread_cond_wait(&s->changed, &s->lock);
  pthread_mutex_unlock(&s->lock);
  hv_http_release(x);
  assert(!s->wrong_thread && !s->after_free);
  assert(s->events[s->count - 1] == HV_HTTP_FREE && s->events[s->count - 2] == HV_HTTP_DONE);
}

static void test_stream(void) {
  Seen s;
  HVHttp *x = start(&s, L"GET", L"/stream", L"", NULL, 5000, 0);
  wait_freed(&s, x);
  assert(s.done == 0 && s.status == 200);
  assert(s.events[0] == HV_HTTP_SENT && s.events[1] == HV_HTTP_HEAD);
  assert(s.body_length == 5 * 9 && memcmp(s.body, "data: 0\n\n", 9) == 0);
  // The server sends a piece every 200 ms: each one must be told on its own, as it comes.
  assert(s.data_count == 5);
  for (int i = 0; i < 5; i++) {
    printf("  piece %d at %.0f ms\n", i, s.data_at[i] * 1000);
    assert(s.data_at[i] > 0.2 * (i + 1) - 0.05 && s.data_at[i] < 0.2 * (i + 1) + 0.1);
  }
}

static void test_redirect_not_followed(void) {
  Seen s;
  HVHttp *x = start(&s, L"GET", L"/redirect", NULL, NULL, 5000, 0);
  wait_freed(&s, x);
  assert(s.done == 0 && s.status == 302 && s.body_length == 0);
  assert(wcsncmp(s.headers, L"HTTP/1.", 7) == 0 && wcsstr(s.headers, L"\r\nLocation: /stream\r\n"));
}

static void test_post(void) {
  Seen s;
  HVHttp *x = start(&s, L"POST", L"/echo", L"X-Custom: héllo\r\nContent-Type: application/json", "{\"a\":1}", 5000, 0);
  wait_freed(&s, x);
  assert(s.done == 0 && s.status == 201 && s.body_length == 7 && memcmp(s.body, "{\"a\":1}", 7) == 0);
  assert(wcsstr(s.headers, L"X-Method: POST") && wcsstr(s.headers, L"X-Content-Type: application/json"));
  assert(wcsstr(s.headers, L"X-Accept: none") && wcsstr(s.headers, L"X-Agent: Hover"));
  // Header bytes go out as UTF-8 and come back the same, read as UTF-8.
  assert(wcsstr(s.headers, L"X-Custom: h\u00e9llo"));
  x = start(&s, L"PUT", L"/echo", NULL, NULL, 5000, 0);
  wait_freed(&s, x);
  assert(s.done == 0 && s.status == 201 && wcsstr(s.headers, L"X-Method: PUT") && wcsstr(s.headers, L"X-Content-Type: none"));
}

static void test_cancel(void) {
  Seen s;
  HVHttp *x = start(&s, L"GET", L"/stream", NULL, NULL, 5000, 0);
  pthread_mutex_lock(&s.lock);
  while (s.data_count < 1) pthread_cond_wait(&s.changed, &s.lock);
  pthread_mutex_unlock(&s.lock);
  double asked = now();
  hv_http_cancel(x);
  wait_freed(&s, x);
  printf("  cancelled in %.1f ms\n", (now() - asked) * 1000);
  assert(s.done == HV_E_CANCELLED && now() - asked < 0.1 && s.data_count < 5);
}

static void test_timeout(void) {
  Seen s;
  HVHttp *x = start(&s, L"GET", L"/stall", NULL, NULL, 500, 0);
  wait_freed(&s, x);
  double took = now() - s.start;
  printf("  timed out after %.0f ms\n", took * 1000);
  assert(s.done == HV_E_TIMEOUT && took > 0.45 && took < 1.0 && s.status == 200);
}

static void test_refused(void) {
  Seen s;
  HVHttp *x = start(&s, L"GET", L"/", NULL, NULL, 5000, 1);
  wait_freed(&s, x);
  assert(s.done == HV_E_CONNECT && s.status == 0);
}

static void test_websocket_unsupported(void) {
  Seen s;
  memset(&s, 0, sizeof s);
  pthread_mutex_init(&s.lock, NULL);
  pthread_cond_init(&s.changed, NULL);
  s.caller = pthread_self();
  HVHttpRequest r = {L"127.0.0.1", L"/", L"GET", NULL, (uint16_t)port, false, true, true, NULL, 0, 1000};
  HVHttp *x = hv_http_start(&r, heard, &s);
  wait_freed(&s, x);
  assert(s.done != 0 && s.count == 2);
}

/// Eight streams at once share the connection cache: each gets all of its pieces.
static void test_parallel(void) {
  Seen s[8];
  HVHttp *x[8];
  for (int i = 0; i < 8; i++) x[i] = start(&s[i], L"GET", L"/stream", NULL, NULL, 5000, 0);
  for (int i = 0; i < 8; i++) {
    wait_freed(&s[i], x[i]);
    assert(s[i].done == 0 && s[i].body_length == 45);
  }
}

int main(void) {
  int out[2];
  assert(pipe(out) == 0);
  pid_t server = fork();
  if (server == 0) {
    prctl(PR_SET_PDEATHSIG, SIGTERM);
    dup2(out[1], 1);
    execlp("python3", "python3", "http_server.py", (char *)NULL);
    _exit(127);
  }
  close(out[1]);
  FILE *lines = fdopen(out[0], "r");
  assert(fscanf(lines, "%d", &port) == 1);
  test_stream();
  test_redirect_not_followed();
  test_post();
  test_cancel();
  test_timeout();
  test_refused();
  test_websocket_unsupported();
  test_parallel();
  kill(server, SIGTERM);
  waitpid(server, NULL, 0);
  return 0;
}
