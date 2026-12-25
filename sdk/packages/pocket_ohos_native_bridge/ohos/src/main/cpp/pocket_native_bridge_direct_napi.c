#include <napi/native_api.h>
#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

typedef void (*PocketDirectEventCallback)(const char* domain, const char* payload_json);

typedef struct PocketOhosDirectTask {
  int is_listener_attach;
  char* call_id;
  char* domain;
  char* method;
  char* payload_json;
} PocketOhosDirectTask;

static pthread_mutex_t g_bridge_lock = PTHREAD_MUTEX_INITIALIZER;
static PocketDirectEventCallback g_event_callback = NULL;
static napi_threadsafe_function g_dispatch_tsfn = NULL;
static uint64_t g_next_call_seq = 0;

static char* dup_cstr(const char* src) {
  const char* safe = src != NULL ? src : "";
  size_t len = strlen(safe);
  char* out = (char*)malloc(len + 1);
  if (out != NULL) {
    memcpy(out, safe, len + 1);
  }
  return out;
}

static size_t json_escaped_len(const char* src) {
  size_t len = 0;
  const unsigned char* p = (const unsigned char*)(src != NULL ? src : "");
  while (*p != '\0') {
    unsigned char ch = *p++;
    if (ch == '"' || ch == '\\' || ch == '\n' || ch == '\r' || ch == '\t') {
      len += 2;
    } else if (ch < 0x20) {
      len += 6;
    } else {
      len += 1;
    }
  }
  return len;
}

static char* write_json_escaped(char* dst, const char* src) {
  const unsigned char* p = (const unsigned char*)(src != NULL ? src : "");
  while (*p != '\0') {
    unsigned char ch = *p++;
    switch (ch) {
      case '"':
        *dst++ = '\\';
        *dst++ = '"';
        break;
      case '\\':
        *dst++ = '\\';
        *dst++ = '\\';
        break;
      case '\n':
        *dst++ = '\\';
        *dst++ = 'n';
        break;
      case '\r':
        *dst++ = '\\';
        *dst++ = 'r';
        break;
      case '\t':
        *dst++ = '\\';
        *dst++ = 't';
        break;
      default:
        if (ch < 0x20) {
          snprintf(dst, 7, "\\u%04x", (unsigned int)ch);
          dst += 6;
        } else {
          *dst++ = (char)ch;
        }
        break;
    }
  }
  return dst;
}

static char* dup_error_json(const char* code, const char* message) {
  const char* safe_code = code != NULL ? code : "native_error";
  const char* safe_msg = message != NULL ? message : "OHOS native direct call failed";
  static const char kPrefix[] = "{\"ok\":false,\"error\":{\"code\":\"";
  static const char kMid[] = "\",\"message\":\"";
  static const char kSuffix[] = "\"}}";
  size_t needed =
      sizeof(kPrefix) - 1 + json_escaped_len(safe_code) +
      sizeof(kMid) - 1 + json_escaped_len(safe_msg) +
      sizeof(kSuffix);
  char* buf = (char*)malloc(needed);
  if (buf == NULL) {
    return NULL;
  }
  char* p = buf;
  memcpy(p, kPrefix, sizeof(kPrefix) - 1);
  p += sizeof(kPrefix) - 1;
  p = write_json_escaped(p, safe_code);
  memcpy(p, kMid, sizeof(kMid) - 1);
  p += sizeof(kMid) - 1;
  p = write_json_escaped(p, safe_msg);
  memcpy(p, kSuffix, sizeof(kSuffix));
  return buf;
}

static void free_direct_task(PocketOhosDirectTask* task) {
  if (task == NULL) {
    return;
  }
  if (task->call_id != NULL) free(task->call_id);
  if (task->domain != NULL) free(task->domain);
  if (task->method != NULL) free(task->method);
  if (task->payload_json != NULL) free(task->payload_json);
  free(task);
}

static char* read_napi_utf8_alloc(napi_env env, napi_value val) {
  size_t str_len = 0;
  if (napi_get_value_string_utf8(env, val, NULL, 0, &str_len) != napi_ok) {
    return NULL;
  }
  char* buf = (char*)malloc(str_len + 1);
  if (buf == NULL) {
    return NULL;
  }
  size_t copied = 0;
  if (napi_get_value_string_utf8(env, val, buf, str_len + 1, &copied) != napi_ok) {
    free(buf);
    return NULL;
  }
  buf[copied] = '\0';
  return buf;
}

static void call_arkts_dispatcher(
    napi_env env,
    napi_value js_cb,
    void* context,
    void* data
) {
  (void)context;
  PocketOhosDirectTask* task = (PocketOhosDirectTask*)data;
  if (task == NULL) {
    return;
  }
  if (env != NULL && js_cb != NULL) {
    napi_value global = NULL;
    napi_get_global(env, &global);
    napi_value argv[5];
    napi_get_boolean(env, task->is_listener_attach != 0, &argv[0]);
    napi_create_string_utf8(env, task->call_id != NULL ? task->call_id : "", NAPI_AUTO_LENGTH, &argv[1]);
    napi_create_string_utf8(env, task->domain != NULL ? task->domain : "", NAPI_AUTO_LENGTH, &argv[2]);
    napi_create_string_utf8(env, task->method != NULL ? task->method : "", NAPI_AUTO_LENGTH, &argv[3]);
    napi_create_string_utf8(env, task->payload_json != NULL ? task->payload_json : "{}", NAPI_AUTO_LENGTH, &argv[4]);
    napi_value ignored = NULL;
    napi_call_function(env, global, js_cb, 5, argv, &ignored);
  }
  free_direct_task(task);
}

/* ==== Exact 5 C-ABI Symbols Required by Dart FFI (`ffi_bindings_io.dart`) ==== */

__attribute__((visibility("default")))
int32_t pocket_native_bridge_direct_version(void) {
  return 1;
}

__attribute__((visibility("default")))
uint8_t* pocket_native_bridge_direct_alloc(int32_t size) {
  size_t byte_count = size > 0 ? (size_t)size : 1;
  return (uint8_t*)malloc(byte_count);
}

__attribute__((visibility("default")))
void pocket_native_bridge_direct_free(uint8_t* ptr) {
  if (ptr != NULL) {
    free(ptr);
  }
}

__attribute__((visibility("default")))
uint8_t* pocket_native_bridge_direct_invoke(
    const uint8_t* domain_utf8,
    const uint8_t* method_utf8,
    const uint8_t* payload_utf8
) {
  pthread_mutex_lock(&g_bridge_lock);
  napi_threadsafe_function tsfn = g_dispatch_tsfn;
  if (tsfn == NULL) {
    pthread_mutex_unlock(&g_bridge_lock);
    return (uint8_t*)dup_error_json(
        "plugin_unavailable",
        "HarmonyOS direct N-API bridge is not attached"
    );
  }

  uint64_t seq = ++g_next_call_seq;
  if (napi_acquire_threadsafe_function(tsfn) != napi_ok) {
    pthread_mutex_unlock(&g_bridge_lock);
    return (uint8_t*)dup_error_json(
        "plugin_unavailable",
        "Failed to acquire HarmonyOS threadsafe dispatcher"
    );
  }
  pthread_mutex_unlock(&g_bridge_lock);

  char call_id_buf[48];
  snprintf(call_id_buf, sizeof(call_id_buf), "ohos-direct-%llu", (unsigned long long)seq);

  PocketOhosDirectTask* task = (PocketOhosDirectTask*)calloc(1, sizeof(PocketOhosDirectTask));
  if (task == NULL) {
    napi_release_threadsafe_function(tsfn, napi_tsfn_release);
    return (uint8_t*)dup_error_json("alloc_failed", "Out of memory allocating direct task");
  }
  task->is_listener_attach = 0;
  task->call_id = dup_cstr(call_id_buf);
  task->domain = dup_cstr(domain_utf8 != NULL ? (const char*)domain_utf8 : "");
  task->method = dup_cstr(method_utf8 != NULL ? (const char*)method_utf8 : "");
  task->payload_json = dup_cstr(payload_utf8 != NULL ? (const char*)payload_utf8 : "{}");

  if (task->call_id == NULL || task->domain == NULL || task->method == NULL || task->payload_json == NULL) {
    free_direct_task(task);
    napi_release_threadsafe_function(tsfn, napi_tsfn_release);
    return (uint8_t*)dup_error_json("alloc_failed", "Out of memory copying direct payload");
  }

  napi_status status = napi_call_threadsafe_function(tsfn, task, napi_tsfn_nonblocking);
  napi_release_threadsafe_function(tsfn, napi_tsfn_release);
  if (status != napi_ok) {
    free_direct_task(task);
    return (uint8_t*)dup_error_json("napi_dispatch_failed", "Failed to schedule ArkTS direct call");
  }

  char pending_json[128];
  snprintf(
      pending_json,
      sizeof(pending_json),
      "{\"ok\":true,\"pending\":true,\"callId\":\"%s\"}",
      call_id_buf
  );
  return (uint8_t*)dup_cstr(pending_json);
}

__attribute__((visibility("default")))
void pocket_native_bridge_direct_set_event_callback(
    PocketDirectEventCallback callback
) {
  pthread_mutex_lock(&g_bridge_lock);
  g_event_callback = callback;
  napi_threadsafe_function tsfn = g_dispatch_tsfn;
  int acquired = 0;
  if (callback != NULL && tsfn != NULL) {
    if (napi_acquire_threadsafe_function(tsfn) == napi_ok) {
      acquired = 1;
    }
  }
  pthread_mutex_unlock(&g_bridge_lock);

  if (acquired) {
    PocketOhosDirectTask* task = (PocketOhosDirectTask*)calloc(1, sizeof(PocketOhosDirectTask));
    if (task != NULL) {
      task->is_listener_attach = 1;
      if (napi_call_threadsafe_function(tsfn, task, napi_tsfn_nonblocking) != napi_ok) {
        free_direct_task(task);
      }
    }
    napi_release_threadsafe_function(tsfn, napi_tsfn_release);
  }
}

/* ==== ArkTS N-API Module Bindings ==== */

static napi_value napi_attach_dispatcher(napi_env env, napi_callback_info info) {
  size_t argc = 1;
  napi_value argv[1];
  napi_get_cb_info(env, info, &argc, argv, NULL, NULL);
  if (argc < 1) {
    napi_value res;
    napi_get_boolean(env, false, &res);
    return res;
  }

  napi_value work_name;
  napi_create_string_utf8(env, "PocketOhosDirectBridge", NAPI_AUTO_LENGTH, &work_name);

  napi_threadsafe_function new_tsfn = NULL;
  napi_status st = napi_create_threadsafe_function(
      env,
      argv[0],
      NULL,
      work_name,
      0,
      1,
      NULL,
      NULL,
      NULL,
      call_arkts_dispatcher,
      &new_tsfn
  );
  if (st != napi_ok || new_tsfn == NULL) {
    napi_value res;
    napi_get_boolean(env, false, &res);
    return res;
  }

  pthread_mutex_lock(&g_bridge_lock);
  napi_threadsafe_function old_tsfn = g_dispatch_tsfn;
  g_dispatch_tsfn = new_tsfn;
  int has_listener = g_event_callback != NULL;
  pthread_mutex_unlock(&g_bridge_lock);

  if (old_tsfn != NULL) {
    napi_release_threadsafe_function(old_tsfn, napi_tsfn_release);
  }

  if (has_listener) {
    PocketOhosDirectTask* task = (PocketOhosDirectTask*)calloc(1, sizeof(PocketOhosDirectTask));
    if (task != NULL) {
      task->is_listener_attach = 1;
      if (napi_call_threadsafe_function(new_tsfn, task, napi_tsfn_nonblocking) != napi_ok) {
        free_direct_task(task);
      }
    }
  }

  napi_value ok_val;
  napi_get_boolean(env, true, &ok_val);
  return ok_val;
}

static napi_value napi_detach_dispatcher(napi_env env, napi_callback_info info) {
  (void)info;
  pthread_mutex_lock(&g_bridge_lock);
  napi_threadsafe_function old_tsfn = g_dispatch_tsfn;
  g_dispatch_tsfn = NULL;
  pthread_mutex_unlock(&g_bridge_lock);

  if (old_tsfn != NULL) {
    napi_release_threadsafe_function(old_tsfn, napi_tsfn_release);
  }
  napi_value undefined_val;
  napi_get_undefined(env, &undefined_val);
  return undefined_val;
}

static napi_value napi_emit_event(napi_env env, napi_callback_info info) {
  size_t argc = 2;
  napi_value argv[2];
  napi_get_cb_info(env, info, &argc, argv, NULL, NULL);
  if (argc < 2) {
    napi_value res;
    napi_get_boolean(env, false, &res);
    return res;
  }

  char* domain_copy = read_napi_utf8_alloc(env, argv[0]);
  char* payload_copy = read_napi_utf8_alloc(env, argv[1]);
  if (domain_copy == NULL || payload_copy == NULL) {
    if (domain_copy != NULL) free(domain_copy);
    if (payload_copy != NULL) free(payload_copy);
    napi_value res;
    napi_get_boolean(env, false, &res);
    return res;
  }

  pthread_mutex_lock(&g_bridge_lock);
  PocketDirectEventCallback cb = g_event_callback;
  if (cb != NULL) {
    /* Ownership of domain_copy and payload_copy transfers to Dart _onNativeEvent,
       which frees both pointers via pocket_native_bridge_direct_free. */
    cb(domain_copy, payload_copy);
  } else {
    free(domain_copy);
    free(payload_copy);
  }
  pthread_mutex_unlock(&g_bridge_lock);

  napi_value ok_val;
  napi_get_boolean(env, cb != NULL, &ok_val);
  return ok_val;
}

static napi_value init_pocket_direct_module(napi_env env, napi_value exports) {
  napi_property_descriptor desc[] = {
    { "attachDispatcher", NULL, napi_attach_dispatcher, NULL, NULL, NULL, napi_default, NULL },
    { "detachDispatcher", NULL, napi_detach_dispatcher, NULL, NULL, NULL, napi_default, NULL },
    { "emitEvent", NULL, napi_emit_event, NULL, NULL, NULL, napi_default, NULL },
  };
  napi_define_properties(env, exports, sizeof(desc) / sizeof(desc[0]), desc);
  return exports;
}

static napi_module g_pocket_direct_napi_module = {
  .nm_version = 1,
  .nm_flags = 0,
  .nm_filename = NULL,
  .nm_register_func = init_pocket_direct_module,
  .nm_modname = "pocket_native_bridge_direct",
  .nm_priv = ((void*)0),
  .reserved = { 0 },
};

__attribute__((constructor))
static void register_pocket_native_bridge_direct_module(void) {
  napi_module_register(&g_pocket_direct_napi_module);
}
