#include <jni.h>
#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

typedef void (*PocketDirectEventCallback)(const char* domain, const char* payload_json);

static JavaVM* g_jvm = NULL;
static jclass g_bridge_cls = NULL;
static jmethodID g_invoke_mid = NULL;
static jmethodID g_on_listener_mid = NULL;

static pthread_mutex_t g_callback_lock = PTHREAD_MUTEX_INITIALIZER;
static PocketDirectEventCallback g_event_callback = NULL;

static char* dup_cstr(const char* src) {
  if (src == NULL) {
    src = "";
  }
  size_t len = strlen(src);
  char* out = (char*)malloc(len + 1);
  if (out != NULL) {
    memcpy(out, src, len + 1);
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
  const char* safe_msg = message != NULL ? message : "Native direct call failed";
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

static jbyteArray new_byte_array_from_utf8(JNIEnv* env, const char* utf8) {
  const char* safe = utf8 != NULL ? utf8 : "";
  size_t len = strlen(safe);
  if (len > (size_t)INT32_MAX) {
    return NULL;
  }
  jsize jlen = (jsize)len;
  jbyteArray arr = (*env)->NewByteArray(env, jlen);
  if (arr == NULL) {
    return NULL;
  }
  if (jlen > 0) {
    (*env)->SetByteArrayRegion(env, arr, 0, jlen, (const jbyte*)safe);
  }
  return arr;
}

static char* dup_cstr_from_byte_array(JNIEnv* env, jbyteArray arr) {
  if (arr == NULL) {
    return dup_cstr("");
  }
  jsize len = (*env)->GetArrayLength(env, arr);
  if (len < 0) {
    return NULL;
  }
  char* buf = (char*)malloc((size_t)len + 1);
  if (buf == NULL) {
    return NULL;
  }
  if (len > 0) {
    (*env)->GetByteArrayRegion(env, arr, 0, len, (jbyte*)buf);
  }
  buf[len] = '\0';
  return buf;
}

JNIEXPORT jint JNICALL JNI_OnLoad(JavaVM* vm, void* reserved) {
  (void)reserved;
  g_jvm = vm;

  JNIEnv* env = NULL;
  if ((*vm)->GetEnv(vm, (void**)&env, JNI_VERSION_1_6) != JNI_OK || env == NULL) {
    return JNI_ERR;
  }

  jclass local_cls = (*env)->FindClass(
      env,
      "dev/pocketjs/pocket_native_bridge/PocketNativeBridgeDirectBridge"
  );
  if (local_cls == NULL) {
    if ((*env)->ExceptionCheck(env)) {
      (*env)->ExceptionClear(env);
    }
    return JNI_ERR;
  }

  g_bridge_cls = (jclass)(*env)->NewGlobalRef(env, local_cls);
  (*env)->DeleteLocalRef(env, local_cls);
  if (g_bridge_cls == NULL) {
    return JNI_ERR;
  }

  g_invoke_mid = (*env)->GetStaticMethodID(
      env,
      g_bridge_cls,
      "invokeDirectUtf8",
      "([B[B[B)[B"
  );
  if (g_invoke_mid == NULL) {
    if ((*env)->ExceptionCheck(env)) {
      (*env)->ExceptionClear(env);
    }
    return JNI_ERR;
  }

  g_on_listener_mid = (*env)->GetStaticMethodID(
      env,
      g_bridge_cls,
      "onDirectEventListenerAttached",
      "()V"
  );
  if (g_on_listener_mid == NULL) {
    if ((*env)->ExceptionCheck(env)) {
      (*env)->ExceptionClear(env);
    }
    return JNI_ERR;
  }

  return JNI_VERSION_1_6;
}

JNIEXPORT void JNICALL JNI_OnUnload(JavaVM* vm, void* reserved) {
  (void)reserved;
  JNIEnv* env = NULL;
  if (vm != NULL && (*vm)->GetEnv(vm, (void**)&env, JNI_VERSION_1_6) == JNI_OK && env != NULL) {
    if (g_bridge_cls != NULL) {
      (*env)->DeleteGlobalRef(env, g_bridge_cls);
      g_bridge_cls = NULL;
    }
  }
  g_invoke_mid = NULL;
  g_on_listener_mid = NULL;
  g_jvm = NULL;
}

JNIEXPORT int32_t JNICALL pocket_native_bridge_direct_version(void) {
  return 1;
}

JNIEXPORT uint8_t* JNICALL pocket_native_bridge_direct_alloc(int32_t size) {
  size_t byte_count = size > 0 ? (size_t)size : 1;
  return (uint8_t*)malloc(byte_count);
}

JNIEXPORT void JNICALL pocket_native_bridge_direct_free(uint8_t* ptr) {
  if (ptr != NULL) {
    free(ptr);
  }
}

JNIEXPORT uint8_t* JNICALL pocket_native_bridge_direct_invoke(
    const uint8_t* domain_utf8,
    const uint8_t* method_utf8,
    const uint8_t* payload_utf8
) {
  if (g_jvm == NULL || g_bridge_cls == NULL || g_invoke_mid == NULL) {
    return (uint8_t*)dup_error_json(
        "plugin_unavailable",
        "Android direct JNI bridge is not initialized"
    );
  }

  JNIEnv* env = NULL;
  int attached = 0;
  jint status = (*g_jvm)->GetEnv(g_jvm, (void**)&env, JNI_VERSION_1_6);
  if (status == JNI_EDETACHED) {
    if ((*g_jvm)->AttachCurrentThread(g_jvm, &env, NULL) != JNI_OK || env == NULL) {
      return (uint8_t*)dup_error_json("jni_attach_failed", "Failed to attach thread to JVM");
    }
    attached = 1;
  } else if (status != JNI_OK || env == NULL) {
    return (uint8_t*)dup_error_json("jni_env_unavailable", "JNIEnv unavailable");
  }

  const char* domain_c = domain_utf8 != NULL ? (const char*)domain_utf8 : "";
  const char* method_c = method_utf8 != NULL ? (const char*)method_utf8 : "";
  const char* payload_c = payload_utf8 != NULL ? (const char*)payload_utf8 : "{}";

  jbyteArray j_domain = new_byte_array_from_utf8(env, domain_c);
  jbyteArray j_method = new_byte_array_from_utf8(env, method_c);
  jbyteArray j_payload = new_byte_array_from_utf8(env, payload_c);

  char* out_json = NULL;
  if (j_domain != NULL && j_method != NULL && j_payload != NULL) {
    jbyteArray j_result = (jbyteArray)(*env)->CallStaticObjectMethod(
        env,
        g_bridge_cls,
        g_invoke_mid,
        j_domain,
        j_method,
        j_payload
    );
    if ((*env)->ExceptionCheck(env)) {
      (*env)->ExceptionClear(env);
      out_json = dup_error_json("jni_exception", "Exception raised inside Kotlin direct bridge");
    } else if (j_result != NULL) {
      out_json = dup_cstr_from_byte_array(env, j_result);
      (*env)->DeleteLocalRef(env, j_result);
    } else {
      out_json = dup_cstr("{\"ok\":true,\"result\":{}}");
    }
  } else {
    if ((*env)->ExceptionCheck(env)) {
      (*env)->ExceptionClear(env);
    }
    out_json = dup_error_json("jni_byte_array_alloc_failed", "Failed to allocate JNI byte arrays");
  }

  if (j_domain != NULL) (*env)->DeleteLocalRef(env, j_domain);
  if (j_method != NULL) (*env)->DeleteLocalRef(env, j_method);
  if (j_payload != NULL) (*env)->DeleteLocalRef(env, j_payload);

  if (attached) {
    (*g_jvm)->DetachCurrentThread(g_jvm);
  }
  return (uint8_t*)out_json;
}

JNIEXPORT void JNICALL pocket_native_bridge_direct_set_event_callback(
    PocketDirectEventCallback callback
) {
  pthread_mutex_lock(&g_callback_lock);
  g_event_callback = callback;
  pthread_mutex_unlock(&g_callback_lock);

  if (callback != NULL && g_jvm != NULL && g_bridge_cls != NULL && g_on_listener_mid != NULL) {
    JNIEnv* env = NULL;
    int attached = 0;
    jint status = (*g_jvm)->GetEnv(g_jvm, (void**)&env, JNI_VERSION_1_6);
    if (status == JNI_EDETACHED) {
      if ((*g_jvm)->AttachCurrentThread(g_jvm, &env, NULL) == JNI_OK && env != NULL) {
        attached = 1;
      } else {
        env = NULL;
      }
    } else if (status != JNI_OK) {
      env = NULL;
    }
    if (env != NULL) {
      (*env)->CallStaticVoidMethod(env, g_bridge_cls, g_on_listener_mid);
      if ((*env)->ExceptionCheck(env)) {
        (*env)->ExceptionClear(env);
      }
      if (attached) {
        (*g_jvm)->DetachCurrentThread(g_jvm);
      }
    }
  }
}

JNIEXPORT void JNICALL
Java_dev_pocketjs_pocket_1native_1bridge_PocketNativeBridgeDirectBridge_nativeEmitEventUtf8(
    JNIEnv* env,
    jclass clazz,
    jbyteArray j_domain,
    jbyteArray j_payload_json
) {
  (void)clazz;
  if (j_domain == NULL || j_payload_json == NULL) {
    return;
  }

  char* domain_copy = dup_cstr_from_byte_array(env, j_domain);
  char* payload_copy = dup_cstr_from_byte_array(env, j_payload_json);
  if (domain_copy == NULL || payload_copy == NULL) {
    if (domain_copy != NULL) free(domain_copy);
    if (payload_copy != NULL) free(payload_copy);
    return;
  }

  pthread_mutex_lock(&g_callback_lock);
  PocketDirectEventCallback cb = g_event_callback;
  if (cb != NULL) {
    cb(domain_copy, payload_copy);
  } else {
    free(domain_copy);
    free(payload_copy);
  }
  pthread_mutex_unlock(&g_callback_lock);
}
