#include "x.h"

#include <pthread.h>
#include <stdbool.h>

enum { MOST_DISPLAYS = 8 };

static pthread_once_t once = PTHREAD_ONCE_INIT;
static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;
static Display *ours[MOST_DISPLAYS];
static XErrorHandler previous;
static _Thread_local int last_error;

static bool is_ours(Display *d) {
  bool found = false;
  pthread_mutex_lock(&lock);
  for (int i = 0; i < MOST_DISPLAYS && !found; i++) found = ours[i] == d;
  pthread_mutex_unlock(&lock);
  return found;
}

/// Xlib calls the handler on the thread that reads the error, which is the one that waits for the request's answer.
static int on_error(Display *d, XErrorEvent *e) {
  if (is_ours(d)) {
    last_error = e->error_code;
    return 0;
  }
  return previous ? previous(d, e) : 0;
}

static void start(void) {
  XInitThreads();
  previous = XSetErrorHandler(on_error);
}

Display *hvx_open(void) {
  pthread_once(&once, start);
  Display *d = XOpenDisplay(NULL);
  if (!d) return NULL;
  pthread_mutex_lock(&lock);
  for (int i = 0; i < MOST_DISPLAYS; i++)
    if (!ours[i]) {
      ours[i] = d;
      break;
    }
  pthread_mutex_unlock(&lock);
  return d;
}

int hvx_errors(void) {
  int e = last_error;
  last_error = 0;
  return e;
}
