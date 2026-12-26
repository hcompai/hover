#include <winsock2.h>
#include <ws2tcpip.h>
#include <windows.h>
#include <winhttp.h>

#include <atomic>
#include <deque>
#include <functional>
#include <mutex>
#include <string>
#include <vector>

#include "http.h"

namespace {

void CALLBACK on_status(HINTERNET, DWORD_PTR, DWORD, LPVOID, DWORD);

HINTERNET open_session(bool direct) {
  HINTERNET s = WinHttpOpen(L"Hover", direct ? WINHTTP_ACCESS_TYPE_NO_PROXY : WINHTTP_ACCESS_TYPE_AUTOMATIC_PROXY, WINHTTP_NO_PROXY_NAME,
                            WINHTTP_NO_PROXY_BYPASS, WINHTTP_FLAG_ASYNC);
  if (!s) return nullptr;
  DWORD tls = WINHTTP_FLAG_SECURE_PROTOCOL_TLS1_2 | WINHTTP_FLAG_SECURE_PROTOCOL_TLS1_3;
  if (!WinHttpSetOption(s, WINHTTP_OPTION_SECURE_PROTOCOLS, &tls, sizeof tls)) {
    tls = WINHTTP_FLAG_SECURE_PROTOCOL_TLS1_2;  // Windows 10 has no TLS 1.3
    if (!WinHttpSetOption(s, WINHTTP_OPTION_SECURE_PROTOCOLS, &tls, sizeof tls)) {
      WinHttpCloseHandle(s);
      return nullptr;
    }
  }
  DWORD on = TRUE, h2 = WINHTTP_PROTOCOL_FLAG_HTTP2;
  WinHttpSetOption(s, WINHTTP_OPTION_ENABLE_HTTP_PROTOCOL, &h2, sizeof h2);
  WinHttpSetOption(s, WINHTTP_OPTION_IPV6_FAST_FALLBACK, &on, sizeof on);
  WinHttpSetStatusCallback(s, on_status, WINHTTP_CALLBACK_FLAG_ALL_COMPLETIONS | WINHTTP_CALLBACK_FLAG_HANDLES, 0);
  return s;
}

HINTERNET session(bool direct) {
  static HINTERNET normal = open_session(false), alone = open_session(true);
  return direct ? alone : normal;
}

struct Status {
  HINTERNET handle;
  DWORD what, a, b;
};

}  // namespace

struct HVHttp {
  std::atomic<int> refs{2};  // the caller's, and the exchange's own until HV_HTTP_FREE
  HVHttpCallback callback;
  void *context;
  std::wstring host, path, method, headers;
  std::vector<uint8_t> body, buffer = std::vector<uint8_t>(32 * 1024), outgoing;
  uint16_t port;
  bool secure, websocket, direct;
  int timeout;

  std::mutex handles;  // guards the three handles and `cancelled`
  HINTERNET connection = nullptr, request = nullptr, socket = nullptr;
  bool cancelled = false;
  int open = 0;  // handles whose closing is still to come

  std::mutex queue_lock;
  std::deque<std::function<void()>> queue;
  bool draining = false, done = false, freed = false;

  void release() {
    if (--refs == 0) delete this;
  }

  /// Runs the steps one at a time, on a thread of the pool, however they arrive: WinHTTP may call back from inside a call.
  void post(std::function<void()> step) {
    {
      std::lock_guard<std::mutex> l(queue_lock);
      queue.push_back(std::move(step));
      if (draining) return;
      draining = true;
    }
    ++refs;
    if (!TrySubmitThreadpoolCallback([](PTP_CALLBACK_INSTANCE i, void *p) { CallbackMayRunLong(i); static_cast<HVHttp *>(p)->drain(); }, this, nullptr)) {
      drain();
    }
  }
  void drain() {
    for (;;) {
      std::function<void()> step;
      {
        std::lock_guard<std::mutex> l(queue_lock);
        if (queue.empty()) {
          draining = false;
          break;
        }
        step = std::move(queue.front());
        queue.pop_front();
      }
      step();
    }
    release();
  }

  void tell(int event, const void *data = nullptr, int64_t a = 0, int64_t b = 0) { callback(context, event, data, a, b); }

  void finish(DWORD error) {
    if (!done) {
      done = true;
      tell(HV_HTTP_DONE, nullptr, error);
    }
    close();
    maybe_free();
  }
  void close() {
    HINTERNET all[3];
    {
      std::lock_guard<std::mutex> l(handles);
      all[0] = socket, all[1] = request, all[2] = connection;
      socket = request = connection = nullptr;
    }
    for (HINTERNET h : all)
      if (h) WinHttpCloseHandle(h);
  }
  void maybe_free() {
    if (done && !freed && open == 0) {
      freed = true;
      tell(HV_HTTP_FREE);
      release();
    }
  }

  void start() {
    DWORD error = 0;
    {
      std::lock_guard<std::mutex> l(handles);
      if (cancelled) {
        error = ERROR_WINHTTP_OPERATION_CANCELLED;
      } else {
        error = prepare();
      }
    }
    if (error) return finish(error);
    DWORD_PTR self = reinterpret_cast<DWORD_PTR>(this);
    bool sent;
    {
      std::lock_guard<std::mutex> l(handles);
      sent = request && WinHttpSendRequest(request, headers.empty() ? WINHTTP_NO_ADDITIONAL_HEADERS : headers.c_str(), (DWORD)-1L,
                                           body.empty() ? WINHTTP_NO_REQUEST_DATA : body.data(), (DWORD)body.size(), (DWORD)body.size(), self);
      if (!sent) error = GetLastError();
    }
    if (!sent) finish(error ? error : ERROR_WINHTTP_OPERATION_CANCELLED);
  }
  DWORD prepare() {
    HINTERNET s = session(direct);
    if (!s) return ERROR_WINHTTP_CANNOT_CONNECT;
    connection = WinHttpConnect(s, host.c_str(), port, 0);
    if (!connection) return GetLastError();
    request = WinHttpOpenRequest(connection, method.c_str(), path.c_str(), nullptr, WINHTTP_NO_REFERER, WINHTTP_DEFAULT_ACCEPT_TYPES,
                                 WINHTTP_FLAG_ESCAPE_DISABLE | WINHTTP_FLAG_ESCAPE_DISABLE_QUERY | (secure ? WINHTTP_FLAG_SECURE : 0));
    if (!request) return GetLastError();
    DWORD_PTR self = reinterpret_cast<DWORD_PTR>(this);
    if (!WinHttpSetOption(request, WINHTTP_OPTION_CONTEXT_VALUE, &self, sizeof self)) {
      DWORD e = GetLastError();
      return e ? e : ERROR_INVALID_HANDLE;
    }
    open++;
    DWORD off = WINHTTP_DISABLE_REDIRECTS | WINHTTP_DISABLE_COOKIES;
    if (!WinHttpSetOption(request, WINHTTP_OPTION_DISABLE_FEATURE, &off, sizeof off)) return GetLastError();
    // The user's Windows sign-in may open the company's proxy, never a website.
    DWORD logon = WINHTTP_AUTOLOGON_SECURITY_LEVEL_PROXY_ONLY;
    if (!WinHttpSetOption(request, WINHTTP_OPTION_AUTOLOGON_POLICY, &logon, sizeof logon)) {
      logon = WINHTTP_AUTOLOGON_SECURITY_LEVEL_HIGH;
      if (!WinHttpSetOption(request, WINHTTP_OPTION_AUTOLOGON_POLICY, &logon, sizeof logon)) return GetLastError();
    }
    WinHttpSetTimeouts(request, timeout, timeout, timeout, timeout);
    DWORD answer = timeout;  // its own limit, 90 s otherwise
    WinHttpSetOption(request, WINHTTP_OPTION_RECEIVE_RESPONSE_TIMEOUT, &answer, sizeof answer);
    if (websocket) {
      if (!WinHttpSetOption(request, WINHTTP_OPTION_UPGRADE_TO_WEB_SOCKET, nullptr, 0)) return GetLastError();
    } else {
      DWORD unpack = WINHTTP_DECOMPRESSION_FLAG_ALL;
      WinHttpSetOption(request, WINHTTP_OPTION_DECOMPRESSION, &unpack, sizeof unpack);
    }
    return 0;
  }

  /// A call on a handle that is still open; its failure ends the exchange.
  template <class F>
  void on(HINTERNET HVHttp::*which, F call) {
    DWORD error = 0;
    {
      std::lock_guard<std::mutex> l(handles);
      HINTERNET h = this->*which;
      error = h ? call(h) : ERROR_WINHTTP_OPERATION_CANCELLED;
    }
    if (error) finish(error);
  }

  /// Asks what has come first: a read waits for its whole buffer, which would hold back the words of a stream.
  void read() {
    on(&HVHttp::request, [](HINTERNET h) { return WinHttpQueryDataAvailable(h, nullptr) ? 0 : GetLastError(); });
  }
  void take(DWORD available) {
    DWORD n = min(available, (DWORD)buffer.size());
    on(&HVHttp::request, [this, n](HINTERNET h) { return WinHttpReadData(h, buffer.data(), n, nullptr) ? 0 : GetLastError(); });
  }
  void listen() {
    on(&HVHttp::socket, [this](HINTERNET h) {
      DWORD n;
      WINHTTP_WEB_SOCKET_BUFFER_TYPE t;
      return WinHttpWebSocketReceive(h, buffer.data(), (DWORD)buffer.size(), &n, &t);
    });
  }

  void head() {
    DWORD status = 0, size = sizeof status, protocol = 0;
    std::wstring raw;
    char remote[64] = "";
    {
      std::lock_guard<std::mutex> l(handles);
      if (!request) return;
      WinHttpQueryHeaders(request, WINHTTP_QUERY_STATUS_CODE | WINHTTP_QUERY_FLAG_NUMBER, nullptr, &status, &size, nullptr);
      DWORD bytes = 0;
      WinHttpQueryHeaders(request, WINHTTP_QUERY_RAW_HEADERS_CRLF, nullptr, nullptr, &bytes, nullptr);
      if (bytes) {
        raw.resize(bytes / sizeof(wchar_t));
        if (!WinHttpQueryHeaders(request, WINHTTP_QUERY_RAW_HEADERS_CRLF, nullptr, raw.data(), &bytes, nullptr)) raw.clear();
      }
      WINHTTP_CONNECTION_INFO info = {};
      info.cbSize = sizeof info;
      size = sizeof info;
      if (WinHttpQueryOption(request, WINHTTP_OPTION_CONNECTION_INFO, &info, &size)) {
        auto *a = reinterpret_cast<sockaddr *>(&info.RemoteAddress);
        const void *ip = a->sa_family == AF_INET6 ? (void *)&reinterpret_cast<sockaddr_in6 *>(a)->sin6_addr : (void *)&reinterpret_cast<sockaddr_in *>(a)->sin_addr;
        if (a->sa_family == AF_INET || a->sa_family == AF_INET6) inet_ntop(a->sa_family, ip, remote, sizeof remote);
      }
      size = sizeof protocol;
      WinHttpQueryOption(request, WINHTTP_OPTION_HTTP_PROTOCOL_USED, &protocol, &size);
    }
    HVHttpHead h = {raw.c_str(), remote, (protocol & WINHTTP_PROTOCOL_FLAG_HTTP2) != 0};
    tell(HV_HTTP_HEAD, &h, status);
    if (!websocket) return read();
    if (status != 101) return finish(ERROR_WINHTTP_INVALID_SERVER_RESPONSE);
    DWORD error = 0;
    HINTERNET old = nullptr;
    {
      std::lock_guard<std::mutex> l(handles);
      if (!request) {
        error = ERROR_WINHTTP_OPERATION_CANCELLED;
      } else {
        socket = WinHttpWebSocketCompleteUpgrade(request, reinterpret_cast<DWORD_PTR>(this));
        if (socket) {
          open++;
          old = request;
          request = nullptr;
        } else {
          error = GetLastError();
        }
      }
    }
    if (old) WinHttpCloseHandle(old);
    if (error) return finish(error);
    tell(HV_WS_OPEN);
    listen();
  }

  void status(const Status &s) {
    if (s.what == WINHTTP_CALLBACK_STATUS_HANDLE_CLOSING) {
      open--;
      if (open == 0 && !done) return finish(ERROR_WINHTTP_OPERATION_CANCELLED);
      return maybe_free();
    }
    if (done) return;
    switch (s.what) {
      case WINHTTP_CALLBACK_STATUS_SENDREQUEST_COMPLETE:
        tell(HV_HTTP_SENT);
        return on(&HVHttp::request, [](HINTERNET h) { return WinHttpReceiveResponse(h, nullptr) ? 0 : GetLastError(); });
      case WINHTTP_CALLBACK_STATUS_HEADERS_AVAILABLE:
        return head();
      case WINHTTP_CALLBACK_STATUS_DATA_AVAILABLE:
        return s.a == 0 ? finish(0) : take(s.a);
      case WINHTTP_CALLBACK_STATUS_READ_COMPLETE:
        if (websocket) {
          if (s.b == WINHTTP_WEB_SOCKET_CLOSE_BUFFER_TYPE) {
            USHORT code = 1005;
            on(&HVHttp::socket, [&](HINTERNET h) {
              BYTE why[123];
              DWORD n = 0;
              WinHttpWebSocketQueryCloseStatus(h, &code, why, sizeof why, &n);
              return (DWORD)0;
            });
            if (done) return;
            tell(HV_WS_CLOSED, nullptr, code);
            return finish(0);
          }
          bool text = s.b == WINHTTP_WEB_SOCKET_UTF8_MESSAGE_BUFFER_TYPE || s.b == WINHTTP_WEB_SOCKET_UTF8_FRAGMENT_BUFFER_TYPE;
          bool whole = s.b == WINHTTP_WEB_SOCKET_UTF8_MESSAGE_BUFFER_TYPE || s.b == WINHTTP_WEB_SOCKET_BINARY_MESSAGE_BUFFER_TYPE;
          tell(HV_WS_PIECE, buffer.data(), s.a, (text ? 1 : 2) + (whole ? 4 : 0));
          return listen();
        }
        if (s.a == 0) return finish(0);
        tell(HV_HTTP_DATA, buffer.data(), s.a);
        return read();
      case WINHTTP_CALLBACK_STATUS_WRITE_COMPLETE:
        if (websocket) tell(HV_WS_SENT);
        return;
      case WINHTTP_CALLBACK_STATUS_CLOSE_COMPLETE:
        return;
      case WINHTTP_CALLBACK_STATUS_REQUEST_ERROR:
        return finish(s.a ? s.a : ERROR_WINHTTP_CONNECTION_ERROR);
    }
  }
};

namespace {

void CALLBACK on_status(HINTERNET handle, DWORD_PTR context, DWORD what, LPVOID info, DWORD length) {
  auto *x = reinterpret_cast<HVHttp *>(context);
  if (!x) return;  // a connection or a session
  Status s = {handle, what, 0, 0};
  switch (what) {
    case WINHTTP_CALLBACK_STATUS_HANDLE_CLOSING:
    case WINHTTP_CALLBACK_STATUS_SENDREQUEST_COMPLETE:
    case WINHTTP_CALLBACK_STATUS_HEADERS_AVAILABLE:
    case WINHTTP_CALLBACK_STATUS_WRITE_COMPLETE:
    case WINHTTP_CALLBACK_STATUS_CLOSE_COMPLETE:
      break;
    case WINHTTP_CALLBACK_STATUS_DATA_AVAILABLE:
      s.a = *static_cast<DWORD *>(info);
      break;
    case WINHTTP_CALLBACK_STATUS_READ_COMPLETE:
      if (x->websocket) {
        auto *w = static_cast<WINHTTP_WEB_SOCKET_STATUS *>(info);
        s.a = w->dwBytesTransferred, s.b = w->eBufferType;
      } else {
        s.a = length;
      }
      break;
    case WINHTTP_CALLBACK_STATUS_REQUEST_ERROR:
      s.a = static_cast<WINHTTP_ASYNC_RESULT *>(info)->dwError;
      break;
    default:
      return;
  }
  x->post([x, s] { x->status(s); });
}

}  // namespace

HVHttp *hv_http_start(const HVHttpRequest *r, HVHttpCallback callback, void *context) {
  auto *x = new HVHttp;
  x->callback = callback, x->context = context;
  x->host = r->host, x->path = r->path, x->method = r->method, x->headers = r->headers ? r->headers : L"";
  x->port = r->port, x->secure = r->secure, x->websocket = r->websocket, x->direct = r->direct, x->timeout = r->timeout_ms;
  if (r->body_length) x->body.assign((const uint8_t *)r->body, (const uint8_t *)r->body + r->body_length);
  x->post([x] { x->start(); });
  return x;
}

void hv_http_cancel(HVHttp *x) {
  {
    std::lock_guard<std::mutex> l(x->handles);
    x->cancelled = true;
  }
  x->post([x] {
    if (!x->done) x->finish(ERROR_WINHTTP_OPERATION_CANCELLED);
  });
}

void hv_http_release(HVHttp *x) { x->release(); }

void hv_ws_send(HVHttp *x, const void *data, uint32_t length, bool text) {
  std::vector<uint8_t> copy((const uint8_t *)data, (const uint8_t *)data + length);
  x->post([x, text, copy = std::move(copy)]() mutable {
    if (x->done) return;
    x->outgoing = std::move(copy);
    x->on(&HVHttp::socket, [&](HINTERNET h) {
      return WinHttpWebSocketSend(h, text ? WINHTTP_WEB_SOCKET_UTF8_MESSAGE_BUFFER_TYPE : WINHTTP_WEB_SOCKET_BINARY_MESSAGE_BUFFER_TYPE,
                                  x->outgoing.empty() ? nullptr : x->outgoing.data(), (DWORD)x->outgoing.size());
    });
  });
}

void hv_ws_close(HVHttp *x, uint16_t code) {
  x->post([x, code] {
    if (x->done) return;
    {
      std::lock_guard<std::mutex> l(x->handles);
      // Shutdown sends the close frame without waiting for the server's.
      if (x->socket) WinHttpWebSocketShutdown(x->socket, code, nullptr, 0);
    }
    x->finish(ERROR_WINHTTP_OPERATION_CANCELLED);
  });
}
