#include "pocket_external_texture_plugin.h"

#include <dlfcn.h>
#include <flutter_linux/flutter_linux.h>
#include <limits.h>
#include <unistd.h>

#include <algorithm>
#include <chrono>
#include <cstdint>
#include <memory>
#include <mutex>
#include <string>
#include <unordered_map>
#include <vector>

namespace {

constexpr char kChannelName[] = "pocket_flutter/external_texture";
constexpr uint32_t kMaxTextureDim = 4096;
constexpr uint32_t kPixelFormatRgba8 = 0;

struct RustGpuBackendInfo {
  uint32_t backend = 0;
  uint32_t is_paravirtual = 0;
  uint32_t has_wgpu = 0;
  uint32_t reserved = 0;
  void* raw_device_handle = nullptr;
  char device_name[128] = {};
};

struct RustGpuSurfaceDesc {
  uint32_t width = 0;
  uint32_t height = 0;
  uint32_t pixel_format = 0;
  uint32_t buffer_count = 3;
  uint32_t backend = 0;
  uint64_t native_surface_handle = 0;
  void* external_submit = nullptr;
  void* external_user_data = nullptr;
};

struct RustGpuSubmitResult {
  uint32_t active_backend = 0;
  uint32_t used_cpu_fallback = 0;
  uint64_t frame_index = 0;
  uint64_t fence_value = 0;
  uint32_t width = 0;
  uint32_t height = 0;
  uint32_t draw_calls = 0;
  uint32_t skinned_vertices = 0;
  uint32_t triangles_submitted = 0;
  uint32_t triangles_rasterized = 0;
  uint32_t transparent_triangles = 0;
  uint32_t textures_cached = 0;
  uint64_t pixels_written = 0;
};

struct RustGpuApi {
  void* so_handle = nullptr;
  int32_t (*backend_info)(RustGpuBackendInfo*) = nullptr;
  int32_t (*create_surface)(const RustGpuSurfaceDesc*, uint64_t*) = nullptr;
  int32_t (*resize_surface)(uint64_t, uint32_t, uint32_t) = nullptr;
  int32_t (*submit_frame)(uint64_t, const uint8_t*, size_t, uint8_t*, size_t,
                          RustGpuSubmitResult*) = nullptr;
  int32_t (*destroy_surface)(uint64_t) = nullptr;
  bool loaded() const {
    return backend_info && create_surface && resize_surface && submit_frame && destroy_surface;
  }
};

const char* BackendCodeToName(uint32_t code) {
  switch (code) {
    case 1: return "metal";
    case 2: return "vulkan";
    case 3: return "dx12";
    case 4: return "opengl";
    case 5: return "ohos";
    default: return "none";
  }
}

void* LookupSymbol(void* handle, const char* name) {
  void* sym = handle ? dlsym(handle, name) : nullptr;
  if (!sym) sym = dlsym(RTLD_DEFAULT, name);
  return sym;
}

void LoadRustApi(RustGpuApi* api) {
  void* handle = dlopen("libpocket_flutter.so", RTLD_LAZY | RTLD_LOCAL);
  if (!handle) {
    char exe_path[PATH_MAX] = {};
    ssize_t n = readlink("/proc/self/exe", exe_path, sizeof(exe_path) - 1);
    if (n > 0) {
      std::string dir(exe_path, static_cast<size_t>(n));
      auto slash = dir.find_last_of('/');
      if (slash != std::string::npos) {
        std::string candidate = dir.substr(0, slash) + "/lib/libpocket_flutter.so";
        handle = dlopen(candidate.c_str(), RTLD_LAZY | RTLD_LOCAL);
      }
    }
  }
  api->so_handle = handle;
  api->backend_info = reinterpret_cast<decltype(api->backend_info)>(
      LookupSymbol(handle, "pocket_threert_gpu_backend_info"));
  api->create_surface = reinterpret_cast<decltype(api->create_surface)>(
      LookupSymbol(handle, "pocket_threert_gpu_create_surface"));
  api->resize_surface = reinterpret_cast<decltype(api->resize_surface)>(
      LookupSymbol(handle, "pocket_threert_gpu_resize_surface"));
  api->submit_frame = reinterpret_cast<decltype(api->submit_frame)>(
      LookupSymbol(handle, "pocket_threert_gpu_submit_frame"));
  api->destroy_surface = reinterpret_cast<decltype(api->destroy_surface)>(
      LookupSymbol(handle, "pocket_threert_gpu_destroy_surface"));
}

struct SharedPixelSession {
  std::mutex mutex;
  uint64_t rust_surface_id = 0;
  uint32_t width = 0;
  uint32_t height = 0;
  std::vector<uint8_t> front_rgba;
  std::vector<uint8_t> back_rgba;
  bool disposed = false;
};

}  // namespace

struct _PocketExternalPixelTexture {
  FlPixelBufferTexture parent_instance;
  std::shared_ptr<SharedPixelSession>* state_holder;
};

G_DECLARE_FINAL_TYPE(PocketExternalPixelTexture,
                     pocket_external_pixel_texture,
                     POCKET,
                     EXTERNAL_PIXEL_TEXTURE,
                     FlPixelBufferTexture)

G_DEFINE_TYPE(PocketExternalPixelTexture,
              pocket_external_pixel_texture,
              fl_pixel_buffer_texture_get_type())

static gboolean pocket_external_pixel_texture_copy_pixels(
    FlPixelBufferTexture* texture,
    const uint8_t** out_buffer,
    uint32_t* width,
    uint32_t* height,
    GError** /*error*/) {
  auto* self = POCKET_EXTERNAL_PIXEL_TEXTURE(texture);
  if (!self->state_holder || !(*self->state_holder)) return FALSE;
  auto state = *self->state_holder;
  std::lock_guard<std::mutex> lock(state->mutex);
  if (state->disposed || state->front_rgba.empty()) return FALSE;
  *out_buffer = state->front_rgba.data();
  *width = state->width;
  *height = state->height;
  return TRUE;
}

static void pocket_external_pixel_texture_dispose(GObject* object) {
  auto* self = POCKET_EXTERNAL_PIXEL_TEXTURE(object);
  delete self->state_holder;
  self->state_holder = nullptr;
  G_OBJECT_CLASS(pocket_external_pixel_texture_parent_class)->dispose(object);
}

static void pocket_external_pixel_texture_class_init(PocketExternalPixelTextureClass* klass) {
  G_OBJECT_CLASS(klass)->dispose = pocket_external_pixel_texture_dispose;
  FL_PIXEL_BUFFER_TEXTURE_CLASS(klass)->copy_pixels =
      pocket_external_pixel_texture_copy_pixels;
}

static void pocket_external_pixel_texture_init(PocketExternalPixelTexture* self) {
  self->state_holder = nullptr;
}

static PocketExternalPixelTexture* pocket_external_pixel_texture_new(
    std::shared_ptr<SharedPixelSession> state) {
  auto* tex = POCKET_EXTERNAL_PIXEL_TEXTURE(
      g_object_new(pocket_external_pixel_texture_get_type(), nullptr));
  tex->state_holder = new std::shared_ptr<SharedPixelSession>(std::move(state));
  return tex;
}

struct LinuxSessionEntry {
  int64_t texture_id = -1;
  FlTexture* fl_texture = nullptr;
  std::shared_ptr<SharedPixelSession> state;
};

struct _PocketExternalTexturePlugin {
  GObject parent_instance;
  FlTextureRegistrar* texture_registrar;
  FlMethodChannel* channel;
  RustGpuApi* api;
  uint32_t backend_code;
  std::string* backend_name;
  std::string* device_name;
  bool is_paravirtual;
  std::unordered_map<int64_t, LinuxSessionEntry>* sessions;
};

G_DEFINE_TYPE(PocketExternalTexturePlugin, pocket_external_texture_plugin, G_TYPE_OBJECT)

namespace {

bool LookupInt64(FlValue* map, const char* key, int64_t* out) {
  if (!map || fl_value_get_type(map) != FL_VALUE_TYPE_MAP) return false;
  FlValue* val = fl_value_lookup_string(map, key);
  if (!val || fl_value_get_type(val) != FL_VALUE_TYPE_INT) return false;
  *out = fl_value_get_int(val);
  return true;
}

FlValue* LookupPacketBytes(FlValue* args) {
  if (!args || fl_value_get_type(args) != FL_VALUE_TYPE_MAP) return nullptr;
  for (const char* key : {"packetBytes", "packet"}) {
    FlValue* v = fl_value_lookup_string(args, key);
    if (v && fl_value_get_type(v) == FL_VALUE_TYPE_UINT8_LIST) return v;
  }
  return nullptr;
}

FlValue* MakeFailedSubmitValue() {
  FlValue* res = fl_value_new_map();
  fl_value_set_string_take(res, "ok", fl_value_new_bool(FALSE));
  fl_value_set_string_take(res, "gpuFrameMs", fl_value_new_float(0.0));
  fl_value_set_string_take(res, "drawCalls", fl_value_new_int(0));
  fl_value_set_string_take(res, "triangles", fl_value_new_int(0));
  fl_value_set_string_take(res, "trianglesSubmitted", fl_value_new_int(0));
  return res;
}

FlMethodResponse* HandleGetBackend(PocketExternalTexturePlugin* self) {
  FlValue* res = fl_value_new_map();
  fl_value_set_string_take(res, "backend", fl_value_new_string(self->backend_name->c_str()));
  fl_value_set_string_take(res, "deviceName", fl_value_new_string(self->device_name->c_str()));
  fl_value_set_string_take(res, "isParavirtual",
                           fl_value_new_bool(self->is_paravirtual ? TRUE : FALSE));
  return FL_METHOD_RESPONSE(fl_method_success_response_new(res));
}

FlMethodResponse* HandleCreateTexture(PocketExternalTexturePlugin* self, FlValue* args) {
  if (!self->api || !self->api->loaded() || self->backend_code == 0 || !self->texture_registrar) {
    return FL_METHOD_RESPONSE(fl_method_error_response_new(
        "gpu_unavailable", "Rust wgpu Linux backend is unavailable", nullptr));
  }
  int64_t raw_w = 0, raw_h = 0, raw_buffers = 3;
  if (!LookupInt64(args, "width", &raw_w) || !LookupInt64(args, "height", &raw_h) ||
      raw_w <= 0 || raw_h <= 0) {
    return FL_METHOD_RESPONSE(fl_method_error_response_new(
        "invalid_argument", "width and height must be positive integers", nullptr));
  }
  LookupInt64(args, "bufferCount", &raw_buffers);

  const uint32_t width = static_cast<uint32_t>(std::min<int64_t>(raw_w, kMaxTextureDim));
  const uint32_t height = static_cast<uint32_t>(std::min<int64_t>(raw_h, kMaxTextureDim));
  const uint32_t buffer_count = static_cast<uint32_t>(std::clamp<int64_t>(raw_buffers, 2, 3));

  RustGpuSurfaceDesc desc{};
  desc.width = width;
  desc.height = height;
  desc.pixel_format = kPixelFormatRgba8;
  desc.buffer_count = buffer_count;
  desc.backend = self->backend_code;
  uint64_t rust_surface_id = 0;
  if (self->api->create_surface(&desc, &rust_surface_id) != 0 || rust_surface_id == 0) {
    return FL_METHOD_RESPONSE(fl_method_error_response_new(
        "surface_create_failed", "Failed to create Rust wgpu surface", nullptr));
  }

  auto state = std::make_shared<SharedPixelSession>();
  state->rust_surface_id = rust_surface_id;
  state->width = width;
  state->height = height;
  const size_t bytes = static_cast<size_t>(width) * height * 4u;
  state->front_rgba.assign(bytes, 0);
  state->back_rgba.assign(bytes, 0);

  PocketExternalPixelTexture* tex = pocket_external_pixel_texture_new(state);
  FlTexture* fl_tex = FL_TEXTURE(tex);
  if (!fl_texture_registrar_register_texture(self->texture_registrar, fl_tex)) {
    g_object_unref(tex);
    self->api->destroy_surface(rust_surface_id);
    return FL_METHOD_RESPONSE(fl_method_error_response_new(
        "register_failed", "Failed to register FlPixelBufferTexture", nullptr));
  }

  const int64_t texture_id = fl_texture_get_id(fl_tex);
  (*self->sessions)[texture_id] = LinuxSessionEntry{texture_id, fl_tex, std::move(state)};

  FlValue* res = fl_value_new_map();
  fl_value_set_string_take(res, "textureId", fl_value_new_int(texture_id));
  fl_value_set_string_take(res, "width", fl_value_new_int(static_cast<int64_t>(width)));
  fl_value_set_string_take(res, "height", fl_value_new_int(static_cast<int64_t>(height)));
  fl_value_set_string_take(res, "backend", fl_value_new_string(self->backend_name->c_str()));
  fl_value_set_string_take(res, "nativeHandle",
                           fl_value_new_int(static_cast<int64_t>(rust_surface_id)));
  fl_value_set_string_take(res, "surfaceId",
                           fl_value_new_int(static_cast<int64_t>(rust_surface_id)));
  return FL_METHOD_RESPONSE(fl_method_success_response_new(res));
}

FlMethodResponse* HandleResizeTexture(PocketExternalTexturePlugin* self, FlValue* args) {
  int64_t texture_id = -1, raw_w = 0, raw_h = 0;
  if (!LookupInt64(args, "textureId", &texture_id) ||
      !LookupInt64(args, "width", &raw_w) || !LookupInt64(args, "height", &raw_h) ||
      raw_w <= 0 || raw_h <= 0) {
    return FL_METHOD_RESPONSE(fl_method_error_response_new(
        "invalid_argument", "Valid textureId, width, and height are required", nullptr));
  }
  auto it = self->sessions->find(texture_id);
  if (it == self->sessions->end()) {
    return FL_METHOD_RESPONSE(fl_method_error_response_new(
        "texture_not_found", "Unknown external textureId", nullptr));
  }
  const uint32_t width = static_cast<uint32_t>(std::min<int64_t>(raw_w, kMaxTextureDim));
  const uint32_t height = static_cast<uint32_t>(std::min<int64_t>(raw_h, kMaxTextureDim));
  auto& state = it->second.state;
  if (self->api->resize_surface(state->rust_surface_id, width, height) != 0) {
    return FL_METHOD_RESPONSE(fl_method_error_response_new(
        "texture_resize_failed", "Failed to resize Rust wgpu surface", nullptr));
  }
  {
    std::lock_guard<std::mutex> lock(state->mutex);
    const size_t bytes = static_cast<size_t>(width) * height * 4u;
    state->width = width;
    state->height = height;
    state->front_rgba.assign(bytes, 0);
    state->back_rgba.assign(bytes, 0);
  }
  FlValue* res = fl_value_new_map();
  fl_value_set_string_take(res, "textureId", fl_value_new_int(texture_id));
  fl_value_set_string_take(res, "width", fl_value_new_int(static_cast<int64_t>(width)));
  fl_value_set_string_take(res, "height", fl_value_new_int(static_cast<int64_t>(height)));
  fl_value_set_string_take(res, "backend", fl_value_new_string(self->backend_name->c_str()));
  fl_value_set_string_take(res, "nativeHandle",
                           fl_value_new_int(static_cast<int64_t>(state->rust_surface_id)));
  fl_value_set_string_take(res, "surfaceId",
                           fl_value_new_int(static_cast<int64_t>(state->rust_surface_id)));
  return FL_METHOD_RESPONSE(fl_method_success_response_new(res));
}

FlMethodResponse* HandleSubmitFrame(PocketExternalTexturePlugin* self, FlValue* args) {
  int64_t texture_id = -1;
  FlValue* bytes_val = LookupPacketBytes(args);
  if (!LookupInt64(args, "textureId", &texture_id) || !bytes_val ||
      !self->api || !self->api->loaded()) {
    return FL_METHOD_RESPONSE(fl_method_success_response_new(MakeFailedSubmitValue()));
  }
  auto it = self->sessions->find(texture_id);
  if (it == self->sessions->end()) {
    return FL_METHOD_RESPONSE(fl_method_success_response_new(MakeFailedSubmitValue()));
  }
  const uint8_t* raw_bytes = fl_value_get_uint8_list(bytes_val);
  const size_t raw_len = fl_value_get_length(bytes_val);
  auto& entry = it->second;

  const auto t0 = std::chrono::steady_clock::now();
  RustGpuSubmitResult out{};
  int32_t rc = -1;
  {
    std::lock_guard<std::mutex> lock(entry.state->mutex);
    if (entry.state->disposed || entry.state->back_rgba.empty()) {
      return FL_METHOD_RESPONSE(fl_method_success_response_new(MakeFailedSubmitValue()));
    }
    rc = self->api->submit_frame(entry.state->rust_surface_id, raw_bytes, raw_len,
                                 entry.state->back_rgba.data(), entry.state->back_rgba.size(),
                                 &out);
    if (rc == 0) {
      entry.state->front_rgba.swap(entry.state->back_rgba);
    }
  }
  const double gpu_ms =
      std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - t0).count();
  if (rc != 0) {
    return FL_METHOD_RESPONSE(fl_method_success_response_new(MakeFailedSubmitValue()));
  }
  if (self->texture_registrar && entry.fl_texture) {
    fl_texture_registrar_mark_texture_frame_available(self->texture_registrar, entry.fl_texture);
  }
  FlValue* res = fl_value_new_map();
  fl_value_set_string_take(res, "ok", fl_value_new_bool(TRUE));
  fl_value_set_string_take(res, "gpuFrameMs", fl_value_new_float(gpu_ms));
  fl_value_set_string_take(res, "drawCalls", fl_value_new_int(static_cast<int64_t>(out.draw_calls)));
  fl_value_set_string_take(res, "triangles",
                           fl_value_new_int(static_cast<int64_t>(out.triangles_submitted)));
  fl_value_set_string_take(res, "trianglesSubmitted",
                           fl_value_new_int(static_cast<int64_t>(out.triangles_submitted)));
  fl_value_set_string_take(res, "activeBackend",
                           fl_value_new_string(BackendCodeToName(out.active_backend)));
  fl_value_set_string_take(res, "usedCpuFallback",
                           fl_value_new_bool(out.used_cpu_fallback != 0 ? TRUE : FALSE));
  fl_value_set_string_take(res, "frameIndex", fl_value_new_int(static_cast<int64_t>(out.frame_index)));
  fl_value_set_string_take(res, "fenceValue", fl_value_new_int(static_cast<int64_t>(out.fence_value)));
  return FL_METHOD_RESPONSE(fl_method_success_response_new(res));
}

FlMethodResponse* HandleDisposeTexture(PocketExternalTexturePlugin* self, FlValue* args) {
  int64_t texture_id = -1;
  if (LookupInt64(args, "textureId", &texture_id)) {
    auto it = self->sessions->find(texture_id);
    if (it != self->sessions->end()) {
      {
        std::lock_guard<std::mutex> lock(it->second.state->mutex);
        it->second.state->disposed = true;
        if (self->api && self->api->destroy_surface && it->second.state->rust_surface_id != 0) {
          self->api->destroy_surface(it->second.state->rust_surface_id);
          it->second.state->rust_surface_id = 0;
        }
        it->second.state->front_rgba.clear();
        it->second.state->back_rgba.clear();
      }
      if (self->texture_registrar && it->second.fl_texture) {
        fl_texture_registrar_unregister_texture(self->texture_registrar, it->second.fl_texture);
      }
      if (it->second.fl_texture) g_object_unref(it->second.fl_texture);
      self->sessions->erase(it);
    }
  }
  return FL_METHOD_RESPONSE(fl_method_success_response_new(fl_value_new_null()));
}

}  // namespace

static void method_call_cb(FlMethodChannel* /*channel*/,
                           FlMethodCall* method_call,
                           gpointer user_data) {
  auto* self = static_cast<PocketExternalTexturePlugin*>(user_data);
  const gchar* method = fl_method_call_get_name(method_call);
  FlValue* args = fl_method_call_get_args(method_call);

  g_autoptr(FlMethodResponse) response = nullptr;
  if (g_strcmp0(method, "getBackend") == 0) {
    response = HandleGetBackend(self);
  } else if (g_strcmp0(method, "createTexture") == 0) {
    response = HandleCreateTexture(self, args);
  } else if (g_strcmp0(method, "resizeTexture") == 0) {
    response = HandleResizeTexture(self, args);
  } else if (g_strcmp0(method, "submitFrame") == 0) {
    response = HandleSubmitFrame(self, args);
  } else if (g_strcmp0(method, "disposeTexture") == 0) {
    response = HandleDisposeTexture(self, args);
  } else {
    response = FL_METHOD_RESPONSE(fl_method_not_implemented_response_new());
  }
  fl_method_call_respond(method_call, response, nullptr);
}

static void pocket_external_texture_plugin_dispose(GObject* object) {
  auto* self = reinterpret_cast<PocketExternalTexturePlugin*>(object);
  if (self->sessions) {
    for (auto& kv : *self->sessions) {
      {
        std::lock_guard<std::mutex> lock(kv.second.state->mutex);
        kv.second.state->disposed = true;
        if (self->api && self->api->destroy_surface && kv.second.state->rust_surface_id != 0) {
          self->api->destroy_surface(kv.second.state->rust_surface_id);
          kv.second.state->rust_surface_id = 0;
        }
      }
      if (self->texture_registrar && kv.second.fl_texture) {
        fl_texture_registrar_unregister_texture(self->texture_registrar, kv.second.fl_texture);
      }
      if (kv.second.fl_texture) g_object_unref(kv.second.fl_texture);
    }
    delete self->sessions;
    self->sessions = nullptr;
  }
  delete self->api;
  self->api = nullptr;
  delete self->backend_name;
  self->backend_name = nullptr;
  delete self->device_name;
  self->device_name = nullptr;
  g_clear_object(&self->channel);
  self->texture_registrar = nullptr;
  G_OBJECT_CLASS(pocket_external_texture_plugin_parent_class)->dispose(object);
}

static void pocket_external_texture_plugin_class_init(PocketExternalTexturePluginClass* klass) {
  G_OBJECT_CLASS(klass)->dispose = pocket_external_texture_plugin_dispose;
}

static void pocket_external_texture_plugin_init(PocketExternalTexturePlugin* self) {
  self->texture_registrar = nullptr;
  self->channel = nullptr;
  self->api = new RustGpuApi();
  self->backend_code = 0;
  self->backend_name = new std::string("none");
  self->device_name = new std::string("unavailable");
  self->is_paravirtual = false;
  self->sessions = new std::unordered_map<int64_t, LinuxSessionEntry>();

  LoadRustApi(self->api);
  if (self->api->loaded()) {
    RustGpuBackendInfo info{};
    if (self->api->backend_info(&info) == 0 && info.has_wgpu != 0 && info.backend != 0) {
      self->backend_code = info.backend;
      *self->backend_name = BackendCodeToName(info.backend);
      *self->device_name =
          info.device_name[0] ? std::string(info.device_name) : *self->backend_name;
      self->is_paravirtual = info.is_paravirtual != 0;
    }
  }
}

void pocket_external_texture_plugin_register_with_registrar(FlPluginRegistrar* registrar) {
  auto* plugin = reinterpret_cast<PocketExternalTexturePlugin*>(
      g_object_new(pocket_external_texture_plugin_get_type(), nullptr));
  plugin->texture_registrar = fl_plugin_registrar_get_texture_registrar(registrar);

  g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();
  plugin->channel = fl_method_channel_new(
      fl_plugin_registrar_get_messenger(registrar), kChannelName, FL_METHOD_CODEC(codec));
  fl_method_channel_set_method_call_handler(
      plugin->channel, method_call_cb, g_object_ref(plugin), g_object_unref);

  g_object_unref(plugin);
}
