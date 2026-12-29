// The clipboard on Xvfb: Hover's own items given to xclip and to another process, others' read back, counts, formats, INCR.
#define _GNU_SOURCE
#include <assert.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/prctl.h>
#include <sys/wait.h>
#include <unistd.h>

#include "ax.h"
#include "desk.h"

/// What a shell command prints.
static size_t output(const char *command, char *out, size_t room) {
  FILE *p = popen(command, "r");
  size_t n = fread(out, 1, room - 1, p);
  out[n] = 0;
  pclose(p);
  return n;
}

static void put_text(const char *utf8) {
  uint16_t units[256];
  size_t n = 0;
  for (; utf8[n]; n++) units[n] = (unsigned char)utf8[n];  // ASCII and Latin-1 only, enough here
  units[n] = 0;
  assert(hv_clip_put("#13", (uint8_t *)units, (int32_t)(n + 1) * 2));
}

static void expect_text(const char *wanted) {
  uint8_t *data;
  int32_t count;
  assert(hv_clip_get("#13", &data, &count));
  const uint16_t *units = (const uint16_t *)data;
  size_t n = strlen(wanted);
  assert((size_t)count >= (n + 1) * 2);
  for (size_t i = 0; i < n; i++) assert(units[i] == (unsigned char)wanted[i]);
  assert(units[n] == 0);
  hv_free(data);
}

static bool has_format(const char *name) {
  char *names;
  int32_t count;
  assert(hv_clip_formats(&names, &count) && (size_t)count == strlen(names));
  char line[128];
  snprintf(line, sizeof line, "%s\n", name);
  bool found = strncmp(names, line, strlen(line)) == 0;
  for (const char *p = names; !found && (p = strstr(p, line)); p++) found = p[-1] == '\n';
  hv_free(names);
  return found;
}

static void test_own_items_to_xclip(void) {
  uint32_t before = hv_clip_count();
  assert(hv_clip_clear());
  assert(hv_clip_count() != before);
  put_text("caf\xe9\r\nau lait");
  char out[256];
  output("xclip -o -selection clipboard", out, sizeof out);
  assert(strcmp(out, "caf\xc3\xa9\nau lait") == 0);
  expect_text("caf\xe9\r\nau lait");
  const uint8_t png[] = {0x89, 'P', 'N', 'G', 1, 2, 3, 0, 4};
  assert(hv_clip_put("PNG", png, sizeof png));
  assert(output("xclip -o -selection clipboard -t image/png", out, sizeof out) == sizeof png && memcmp(out, png, sizeof png) == 0);
  output("xclip -o -selection clipboard -t TARGETS", out, sizeof out);
  assert(strstr(out, "UTF8_STRING") && strstr(out, "image/png"));
  assert(has_format("#13") && has_format("PNG"));
  const char *head = "Version:0.9\r\nStartHTML:%010d\r\nEndHTML:%010d\r\nStartFragment:%010d\r\nEndFragment:%010d\r\n";
  char html[256];
  int start = snprintf(html, sizeof html, head, 0, 0, 0, 0), end = start + 12;
  snprintf(html, sizeof html, head, start, end, start, end);
  strcat(html, "<b>bold</b>!");
  assert(hv_clip_put("HTML Format", (const uint8_t *)html, (int32_t)strlen(html) + 1));
  output("xclip -o -selection clipboard -t text/html", out, sizeof out);
  assert(strcmp(out, "<b>bold</b>!") == 0);
}

static void test_others_items(void) {
  uint32_t before = hv_clip_count();
  assert(system("printf 'from xclip' | xclip -i -selection clipboard") == 0);
  usleep(200000);
  assert(hv_clip_count() != before);
  expect_text("from xclip");
  assert(has_format("#13") && !has_format("PNG"));
  uint8_t *data;
  int32_t count;
  // 3 MB, which xclip gives in INCR pieces.
  assert(system("head -c 3000000 /dev/zero | tr '\\0' 'x' | xclip -i -selection clipboard -t text/plain") == 0);
  usleep(200000);
  assert(hv_clip_get("#13", &data, &count) && count == 3000001 * 2);
  const uint16_t *units = (const uint16_t *)data;
  assert(units[0] == 'x' && units[2999999] == 'x' && units[3000000] == 0);
  hv_free(data);
}

static void test_between_processes(void) {
  int ready[2];
  assert(pipe(ready) == 0);
  pid_t child = fork();
  if (child == 0) {
    prctl(PR_SET_PDEATHSIG, SIGTERM);
    assert(hv_clip_clear());
    put_text("from another Hover");
    assert(write(ready[1], "!", 1) == 1);
    pause();
    _exit(0);
  }
  char c;
  assert(read(ready[0], &c, 1) == 1);
  usleep(100000);
  expect_text("from another Hover");
  assert(has_format("#13"));
  kill(child, SIGTERM);
  waitpid(child, NULL, 0);
  usleep(200000);
  // Its owner gone, the clipboard is empty.
  uint8_t *data;
  int32_t count;
  assert(!hv_clip_get("#13", &data, &count));
}

int main(void) {
  test_between_processes();  // first: a child forked after the X connections are open would share them
  test_own_items_to_xclip();
  test_others_items();
  uint8_t *data;
  int32_t count;
  assert(!hv_clip_put("#2", (const uint8_t *)"x", 1));
  assert(hv_clip_clear() && !hv_clip_get("#13", &data, &count) && !has_format("#13"));
  return 0;
}
