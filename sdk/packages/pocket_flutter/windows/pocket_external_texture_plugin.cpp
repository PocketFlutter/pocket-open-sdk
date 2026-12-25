#include "pocket_external_texture_plugin.h"

#include "include/pocket_flutter/pocket_external_texture_plugin.h"

#include <windows.h>

#include <algorithm>
#include <chrono>
#include <cstdint>
#include <memory>
#include <utility>
#include <vector>

namespace pocket_flutter {

namespace {

struct PixelBufferSnapshot {
  FlutterDesktopPixelBuffer pixel_buffer{};
  std::shared_ptr<std::vector<uint8_t>> pixels;
};

void ReleasePixelBufferSnapshot(void* context) {
  delete static_cast<PixelBufferSnapshot*>(context);
}

constexpr char kChannelName[] = "pocket_flutter/external_texture";
constexpr uint32_t kMaxTextureDim = 4096;
constexpr uint32_t kPixelFormatRgba8 = 0;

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

bool ReadInt64Arg(const flutter::EncodableMap& args, const char* key, int64_t* out) {
  auto it = args.find(flutter::EncodableValue(key));
  if (it == args.end()) return false;
  if (const auto* i32 = std::get_if<int32_t>(&it->second)) {
    *out = static_cast<int64_t>(*i32);
    return true;
  }
  if (const auto* i64 = std::get_if<int64_t>(&it->second)) {
    *out = *i64;
    return true;
  }
  return false;
}

const std::vector<uint8_t>* ReadPacketArg(const flutter::EncodableMap& args) {
  for (const char* key : {"packetBytes", "packet"}) {
    auto it = args.find(flutter::EncodableValue(key));
    if (it != args.end()) {
      if (const auto* bytes = std::get_if<std::vector<uint8_t>>(&it->second)) {
        return bytes;
      }
    }
  }
  return nullptr;
}

flutter::EncodableMap FailedSubmitMap() {
  return flutter::EncodableMap{
      {flutter::EncodableValue("ok"), flutter::EncodableValue(false)},
      {flutter::EncodableValue("gpuFrameMs"), flutter::EncodableValue(0.0)},
      {flutter::EncodableValue("drawCalls"), flutter::EncodableValue(static_cast<int32_t>(0))},
      {flutter::EncodableValue("triangles"), flutter::EncodableValue(static_cast<int32_t>(0))},
      {flutter::EncodableValue("trianglesSubmitted"), flutter::EncodableValue(static_cast<int32_t>(0))},
  };
}

}  // namespace

void PocketExternalTexturePlugin::RegisterWithRegistrar(
    flutter::PluginRegistrarWindows* registrar) {
  auto channel = std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
      registrar->messenger(), kChannelName,
      &flutter::StandardMethodCodec::GetInstance());

  auto plugin = std::make_unique<PocketExternalTexturePlugin>(
      registrar->texture_registrar());

  channel->SetMethodCallHandler(
      [plugin_ptr = plugin.get()](const auto& call, auto result) {
        plugin_ptr->HandleMethodCall(call, std::move(result));
      });

  registrar->AddPlugin(std::move(plugin));
}

PocketExternalTexturePlugin::PocketExternalTexturePlugin(
    flutter::TextureRegistrar* texture_registrar)
    : texture_registrar_(texture_registrar) {
  LoadRustApi();
}

PocketExternalTexturePlugin::~PocketExternalTexturePlugin() {
  for (auto& kv : sessions_) {
    {
      std::lock_guard<std::mutex> lock(kv.second->mutex);
      kv.second->disposed = true;
      if (api_.destroy_surface && kv.second->rust_surface_id != 0) {
        api_.destroy_surface(kv.second->rust_surface_id);
        kv.second->rust_surface_id = 0;
      }
      kv.second->front_rgba.reset();
      kv.second->back_rgba.reset();
    }
    if (texture_registrar_) {
      texture_registrar_->UnregisterTexture(kv.first);
    }
  }
  sessions_.clear();
}

void PocketExternalTexturePlugin::LoadRustApi() {
  HMODULE mod = GetModuleHandleW(L"pocket_flutter.dll");
  if (!mod) {
    mod = LoadLibraryW(L"pocket_flutter.dll");
  }
  if (!mod) return;

  api_.dll_handle = mod;
  api_.backend_info = reinterpret_cast<decltype(api_.backend_info)>(
      GetProcAddress(mod, "pocket_threert_gpu_backend_info"));
  api_.create_surface = reinterpret_cast<decltype(api_.create_surface)>(
      GetProcAddress(mod, "pocket_threert_gpu_create_surface"));
  api_.resize_surface = reinterpret_cast<decltype(api_.resize_surface)>(
      GetProcAddress(mod, "pocket_threert_gpu_resize_surface"));
  api_.submit_frame = reinterpret_cast<decltype(api_.submit_frame)>(
      GetProcAddress(mod, "pocket_threert_gpu_submit_frame"));
  api_.destroy_surface = reinterpret_cast<decltype(api_.destroy_surface)>(
      GetProcAddress(mod, "pocket_threert_gpu_destroy_surface"));

  if (!api_.loaded()) return;
  RustGpuBackendInfo info{};
  if (api_.backend_info(&info) == 0 && info.has_wgpu != 0 && info.backend != 0) {
    backend_code_ = info.backend;
    backend_name_ = BackendCodeToName(info.backend);
    device_name_ = info.device_name[0] ? std::string(info.device_name) : backend_name_;
    is_paravirtual_ = info.is_paravirtual != 0;
  }
}

void PocketExternalTexturePlugin::HandleMethodCall(
    const flutter::MethodCall<flutter::EncodableValue>& method_call,
    std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
  const std::string& method = method_call.method_name();
  if (method == "getBackend") {
    result->Success(flutter::EncodableValue(flutter::EncodableMap{
        {flutter::EncodableValue("backend"), flutter::EncodableValue(backend_name_)},
        {flutter::EncodableValue("deviceName"), flutter::EncodableValue(device_name_)},
        {flutter::EncodableValue("isParavirtual"), flutter::EncodableValue(is_paravirtual_)},
    }));
    return;
  }

  flutter::EncodableMap empty_args;
  const flutter::EncodableMap* args = &empty_args;
  if (const auto* map_arg = std::get_if<flutter::EncodableMap>(method_call.arguments())) {
    args = map_arg;
  }

  if (method == "createTexture") {
    HandleCreateTexture(*args, std::move(result));
  } else if (method == "resizeTexture") {
    HandleResizeTexture(*args, std::move(result));
  } else if (method == "submitFrame") {
    HandleSubmitFrame(*args, std::move(result));
  } else if (method == "disposeTexture") {
    HandleDisposeTexture(*args, std::move(result));
  } else {
    result->NotImplemented();
  }
}

void PocketExternalTexturePlugin::HandleCreateTexture(
    const flutter::EncodableMap& args,
    std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
  if (!api_.loaded() || backend_code_ == 0 || !texture_registrar_) {
    result->Error("gpu_unavailable", "Rust wgpu Windows backend is unavailable");
    return;
  }
  int64_t raw_w = 0, raw_h = 0, raw_buffers = 3;
  if (!ReadInt64Arg(args, "width", &raw_w) || !ReadInt64Arg(args, "height", &raw_h) ||
      raw_w <= 0 || raw_h <= 0) {
    result->Error("invalid_argument", "width and height must be positive integers");
    return;
  }
  ReadInt64Arg(args, "bufferCount", &raw_buffers);

  const uint32_t width = static_cast<uint32_t>(std::min<int64_t>(raw_w, kMaxTextureDim));
  const uint32_t height = static_cast<uint32_t>(std::min<int64_t>(raw_h, kMaxTextureDim));
  const uint32_t buffer_count = static_cast<uint32_t>(std::clamp<int64_t>(raw_buffers, 2, 3));

  RustGpuSurfaceDesc desc{};
  desc.width = width;
  desc.height = height;
  desc.pixel_format = kPixelFormatRgba8;
  desc.buffer_count = buffer_count;
  desc.backend = backend_code_;
  uint64_t rust_surface_id = 0;
  if (api_.create_surface(&desc, &rust_surface_id) != 0 || rust_surface_id == 0) {
    result->Error("surface_create_failed", "Failed to create Rust wgpu surface");
    return;
  }

  auto session = std::make_shared<TextureSession>();
  session->rust_surface_id = rust_surface_id;
  session->width = width;
  session->height = height;
  const size_t bytes = static_cast<size_t>(width) * height * 4u;
  session->front_rgba = std::make_shared<std::vector<uint8_t>>(bytes, uint8_t{0});
  session->back_rgba = std::make_shared<std::vector<uint8_t>>(bytes, uint8_t{0});

  std::weak_ptr<TextureSession> weak = session;
  session->texture_variant = std::make_unique<flutter::TextureVariant>(
      flutter::PixelBufferTexture(
          [weak](size_t /*req_w*/, size_t /*req_h*/) -> const FlutterDesktopPixelBuffer* {
            auto locked = weak.lock();
            if (!locked) return nullptr;
            std::shared_ptr<std::vector<uint8_t>> snapshot_pixels;
            size_t snap_width = 0;
            size_t snap_height = 0;
            {
              std::lock_guard<std::mutex> guard(locked->mutex);
              if (locked->disposed || !locked->front_rgba || locked->front_rgba->empty()) {
                return nullptr;
              }
              snapshot_pixels = locked->front_rgba;
              snap_width = static_cast<size_t>(locked->width);
              snap_height = static_cast<size_t>(locked->height);
            }
            if (snap_width == 0 || snap_height == 0 ||
                snapshot_pixels->size() < snap_width * snap_height * 4u) {
              return nullptr;
            }
            auto snapshot = std::make_unique<PixelBufferSnapshot>();
            snapshot->pixels = std::move(snapshot_pixels);
            snapshot->pixel_buffer.buffer = snapshot->pixels->data();
            snapshot->pixel_buffer.width = snap_width;
            snapshot->pixel_buffer.height = snap_height;
            snapshot->pixel_buffer.release_callback = &ReleasePixelBufferSnapshot;
            PixelBufferSnapshot* raw_snapshot = snapshot.release();
            raw_snapshot->pixel_buffer.release_context = raw_snapshot;
            return &raw_snapshot->pixel_buffer;
          }));

  const int64_t texture_id = texture_registrar_->RegisterTexture(session->texture_variant.get());
  session->texture_id = texture_id;
  sessions_[texture_id] = std::move(session);

  result->Success(flutter::EncodableValue(flutter::EncodableMap{
      {flutter::EncodableValue("textureId"), flutter::EncodableValue(texture_id)},
      {flutter::EncodableValue("width"), flutter::EncodableValue(static_cast<int64_t>(width))},
      {flutter::EncodableValue("height"), flutter::EncodableValue(static_cast<int64_t>(height))},
      {flutter::EncodableValue("backend"), flutter::EncodableValue(backend_name_)},
      {flutter::EncodableValue("nativeHandle"), flutter::EncodableValue(static_cast<int64_t>(rust_surface_id))},
      {flutter::EncodableValue("surfaceId"), flutter::EncodableValue(static_cast<int64_t>(rust_surface_id))},
  }));
}

void PocketExternalTexturePlugin::HandleResizeTexture(
    const flutter::EncodableMap& args,
    std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
  int64_t texture_id = -1, raw_w = 0, raw_h = 0;
  if (!ReadInt64Arg(args, "textureId", &texture_id) ||
      !ReadInt64Arg(args, "width", &raw_w) || !ReadInt64Arg(args, "height", &raw_h) ||
      raw_w <= 0 || raw_h <= 0) {
    result->Error("invalid_argument", "Valid textureId, width, and height are required");
    return;
  }
  auto it = sessions_.find(texture_id);
  if (it == sessions_.end()) {
    result->Error("texture_not_found", "Unknown external textureId");
    return;
  }
  const uint32_t width = static_cast<uint32_t>(std::min<int64_t>(raw_w, kMaxTextureDim));
  const uint32_t height = static_cast<uint32_t>(std::min<int64_t>(raw_h, kMaxTextureDim));
  auto& session = it->second;
  if (api_.resize_surface(session->rust_surface_id, width, height) != 0) {
    result->Error("texture_resize_failed", "Failed to resize Rust wgpu surface");
    return;
  }
  {
    std::lock_guard<std::mutex> guard(session->mutex);
    if (session->disposed) {
      result->Error("texture_not_found", "External texture already disposed");
      return;
    }
    const size_t bytes = static_cast<size_t>(width) * height * 4u;
    session->width = width;
    session->height = height;
    session->front_rgba = std::make_shared<std::vector<uint8_t>>(bytes, uint8_t{0});
    session->back_rgba = std::make_shared<std::vector<uint8_t>>(bytes, uint8_t{0});
  }
  result->Success(flutter::EncodableValue(flutter::EncodableMap{
      {flutter::EncodableValue("textureId"), flutter::EncodableValue(texture_id)},
      {flutter::EncodableValue("width"), flutter::EncodableValue(static_cast<int64_t>(width))},
      {flutter::EncodableValue("height"), flutter::EncodableValue(static_cast<int64_t>(height))},
      {flutter::EncodableValue("backend"), flutter::EncodableValue(backend_name_)},
      {flutter::EncodableValue("nativeHandle"), flutter::EncodableValue(static_cast<int64_t>(session->rust_surface_id))},
      {flutter::EncodableValue("surfaceId"), flutter::EncodableValue(static_cast<int64_t>(session->rust_surface_id))},
  }));
}

void PocketExternalTexturePlugin::HandleSubmitFrame(
    const flutter::EncodableMap& args,
    std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
  int64_t texture_id = -1;
  const auto* packet_vec = ReadPacketArg(args);
  if (!ReadInt64Arg(args, "textureId", &texture_id) || !packet_vec || packet_vec->empty() ||
      !api_.loaded()) {
    result->Success(flutter::EncodableValue(FailedSubmitMap()));
    return;
  }
  auto it = sessions_.find(texture_id);
  if (it == sessions_.end()) {
    result->Success(flutter::EncodableValue(FailedSubmitMap()));
    return;
  }
  auto& session = it->second;
  const auto t0 = std::chrono::steady_clock::now();
  RustGpuSubmitResult out{};
  int32_t rc = -1;
  {
    std::lock_guard<std::mutex> guard(session->mutex);
    const size_t expected_bytes =
        static_cast<size_t>(session->width) * session->height * 4u;
    if (session->disposed || expected_bytes == 0) {
      result->Success(flutter::EncodableValue(FailedSubmitMap()));
      return;
    }
    if (!session->back_rgba || session->back_rgba->size() != expected_bytes ||
        session->back_rgba.use_count() > 1L) {
      session->back_rgba = std::make_shared<std::vector<uint8_t>>(expected_bytes, uint8_t{0});
    }
    rc = api_.submit_frame(session->rust_surface_id, packet_vec->data(), packet_vec->size(),
                           session->back_rgba->data(), session->back_rgba->size(), &out);
    if (rc == 0) {
      session->front_rgba.swap(session->back_rgba);
    }
  }
  const double gpu_ms =
      std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - t0).count();
  if (rc != 0) {
    result->Success(flutter::EncodableValue(FailedSubmitMap()));
    return;
  }
  if (texture_registrar_) {
    texture_registrar_->MarkTextureFrameAvailable(texture_id);
  }
  result->Success(flutter::EncodableValue(flutter::EncodableMap{
      {flutter::EncodableValue("ok"), flutter::EncodableValue(true)},
      {flutter::EncodableValue("gpuFrameMs"), flutter::EncodableValue(gpu_ms)},
      {flutter::EncodableValue("drawCalls"), flutter::EncodableValue(static_cast<int32_t>(out.draw_calls))},
      {flutter::EncodableValue("triangles"), flutter::EncodableValue(static_cast<int32_t>(out.triangles_submitted))},
      {flutter::EncodableValue("trianglesSubmitted"), flutter::EncodableValue(static_cast<int32_t>(out.triangles_submitted))},
      {flutter::EncodableValue("activeBackend"), flutter::EncodableValue(BackendCodeToName(out.active_backend))},
      {flutter::EncodableValue("usedCpuFallback"), flutter::EncodableValue(out.used_cpu_fallback != 0)},
      {flutter::EncodableValue("frameIndex"), flutter::EncodableValue(static_cast<int64_t>(out.frame_index))},
      {flutter::EncodableValue("fenceValue"), flutter::EncodableValue(static_cast<int64_t>(out.fence_value))},
  }));
}

void PocketExternalTexturePlugin::HandleDisposeTexture(
    const flutter::EncodableMap& args,
    std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
  int64_t texture_id = -1;
  if (ReadInt64Arg(args, "textureId", &texture_id)) {
    auto it = sessions_.find(texture_id);
    if (it != sessions_.end()) {
      {
        std::lock_guard<std::mutex> guard(it->second->mutex);
        it->second->disposed = true;
        if (api_.destroy_surface && it->second->rust_surface_id != 0) {
          api_.destroy_surface(it->second->rust_surface_id);
          it->second->rust_surface_id = 0;
        }
        it->second->front_rgba.reset();
        it->second->back_rgba.reset();
      }
      if (texture_registrar_) {
        texture_registrar_->UnregisterTexture(texture_id);
      }
      sessions_.erase(it);
    }
  }
  result->Success();
}

}  // namespace pocket_flutter

void PocketExternalTexturePluginRegisterWithRegistrar(
    FlutterDesktopPluginRegistrarRef registrar) {
  pocket_flutter::PocketExternalTexturePlugin::RegisterWithRegistrar(
      flutter::PluginRegistrarManager::GetInstance()
          ->GetRegistrar<flutter::PluginRegistrarWindows>(registrar));
}
