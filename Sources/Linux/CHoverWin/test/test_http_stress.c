// http.h under load: threads that start streams, cancel them at random moments and start the next at once, as Hover does when a
// task is interrupted. Every exchange must end with DONE then FREE, and nothing may crash.
#define _GNU_SOURCE
#include <assert.h>
#include <pthread.h>
#include <signal.h>
#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
#include <sys/prctl.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

#include "http.h"

enum { THREADS = 8, ROUNDS = 150 };

typedef struct {
  atomic_int done, freed;
  atomic_long data;
} Seen;

static int port;
static atomic_int finished, cancelled_seen;

static void heard(void *context, int32_t event, const void *data, int64_t a, int64_t b) {
  (void)data, (void)b;
  Seen *s = context;
  switch (event) {
    case HV_HTTP_DATA: atomic_fetch_add(&s->data, a); break;
    case HV_HTTP_DONE:
      assert(atomic_fetch_add(&s->done, 1) == 0);
      if (a == HV_E_CANCELLED) atomic_fetch_add(&cancelled_seen, 1);
      else assert(a == 0);
      break;
    case HV_HTTP_FREE:
      assert(atomic_load(&s->done) == 1 && atomic_fetch_add(&s->freed, 1) == 0);
      atomic_fetch_add(&finished, 1);
      break;
  }
}

static void *worker(void *arg) {
  unsigned seed = (unsigned)(uintptr_t)arg;
  Seen *all = calloc(ROUNDS, sizeof(Seen));
  HVHttp *previous = NULL;
  for (int i = 0; i < ROUNDS; i++) {
    HVHttpRequest r = {L"127.0.0.1", L"/fast", L"GET", L"", (uint16_t)port, false, false, true, NULL, 0, 5000};
    HVHttp *x = hv_http_start(&r, heard, &all[i]);
    if (previous) hv_http_release(previous);
    int wait = rand_r(&seed) % 150;
    if (wait) usleep((useconds_t)wait * 1000);
    hv_http_cancel(x);
    if (rand_r(&seed) % 2) hv_http_cancel(x);
    previous = x;
  }
  hv_http_release(previous);
  // The `Seen`s are read until every exchange has said FREE.
  while (atomic_load(&finished) < THREADS * ROUNDS) usleep(1000);
  free(all);
  return NULL;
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
  assert(fscanf(fdopen(out[0], "r"), "%d", &port) == 1);
  pthread_t threads[THREADS];
  for (int i = 0; i < THREADS; i++) pthread_create(&threads[i], NULL, worker, (void *)(uintptr_t)(i + 1));
  for (int i = 0; i < THREADS; i++) pthread_join(threads[i], NULL);
  printf("  %d exchanges, %d cancelled\n", THREADS * ROUNDS, atomic_load(&cancelled_seen));
  kill(server, SIGTERM);
  waitpid(server, NULL, 0);
  return 0;
}
