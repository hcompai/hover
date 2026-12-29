#pragma once
#include <stdbool.h>
#include <stdint.h>
#ifdef __linux__
#include <stddef.h>  // wchar_t, which C does not define by itself
#endif
#ifdef __cplusplus
extern "C" {
#endif

// One HTTP exchange, or one WebSocket, over WinHTTP. Events come one at a time, never on the thread of a call made here.
// Redirects are not followed: the caller decides. No cookie is kept and the user's Windows sign-in is given to no website.

typedef struct HVHttp HVHttp;

typedef enum {
  HV_HTTP_HEAD = 1,     // a: status, data: HVHttpHead
  HV_HTTP_DATA = 2,     // data, a: its length
  HV_HTTP_DONE = 3,     // a: Windows error, 0 for a whole answer; sent once
  HV_HTTP_FREE = 4,     // the last event: nothing else will use the context
  HV_WS_OPEN = 5,
  HV_WS_PIECE = 6,      // data, a: its length, b: 1 text, 2 binary; +4 when the message is complete
  HV_WS_SENT = 7,
  HV_WS_CLOSED = 8,     // a: the close code
  HV_HTTP_SENT = 9,     // the whole request has left
} HVHttpEvent;

typedef struct {
  const wchar_t *headers;  // raw, one per line
  const char *remote;      // the address reached, "" when Windows does not say
  bool http2;
} HVHttpHead;

/// WinHTTP's errors, which Swift does not see.
enum {
  HV_E_TIMEOUT = 12002,
  HV_E_NAME = 12007,
  HV_E_CANCELLED = 12017,
  HV_E_CONNECT = 12029,
  HV_E_LOST = 12030,
  HV_E_CLIENT_CERT = 12044,
  HV_E_ANSWER = 12152,
  HV_E_CHANNEL = 12157,
  HV_E_CERT = 12169,
  HV_E_TLS = 12175,
};

typedef void (*HVHttpCallback)(void *context, int32_t event, const void *data, int64_t a, int64_t b);

typedef struct {
  const wchar_t *host, *path, *method, *headers;
  uint16_t port;
  bool secure, websocket, direct;  // direct: never through a proxy
  const void *body;                // copied
  uint32_t body_length;
  int32_t timeout_ms;              // without any progress
} HVHttpRequest;

HVHttp *hv_http_start(const HVHttpRequest *request, HVHttpCallback callback, void *context);
void hv_http_cancel(HVHttp *exchange);
void hv_http_release(HVHttp *exchange);
/// One message at a time: wait for HV_WS_SENT.
void hv_ws_send(HVHttp *socket, const void *data, uint32_t length, bool text);
void hv_ws_close(HVHttp *socket, uint16_t code);

#ifdef __cplusplus
}
#endif
