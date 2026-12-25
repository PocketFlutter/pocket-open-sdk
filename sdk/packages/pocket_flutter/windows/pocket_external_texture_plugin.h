#ifndef POCKET_FLUTTER_WINDOWS_EXTERNAL_TEXTURE_PLUGIN_H_
#define POCKET_FLUTTER_WINDOWS_EXTERNAL_TEXTURE_PLUGIN_H_

#include <flutter/method_channel.h>
#include <flutter/plugin_registrar_windows.h>
#include <flutter/standard_method_codec.h>
#include <flutter/texture_registrar.h>

#include <cstddef>
#include <cstdint>
#include <memory>
#include <mutex>
#include <string>
#include <unordered_map>
#include <vector>

namespace pocket_flutter {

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

class PocketExternalTexturePlugin : public flutter::Plugin {
 public:
  static void RegisterWithRegistrar(flutter::PluginRegistrarWindows* registrar);

  explicit PocketExternalTexturePlugin(flutter::TextureRegistrar* texture_registrar);
  ~PocketExternalTexturePlugin() override;

  PocketExternalTexturePlugin(const PocketExternalTexturePlugin&) = delete;
  PocketExternalTexturePlugin& operator=(const PocketExternalTexturePlugin&) = delete;

 private:
  struct RustGpuApi {
    void* dll_handle = nullptr;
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

  struct TextureSession {
    int64_t texture_id = -1;
    uint64_t rust_surface_id = 0;
    uint32_t width = 0;
    uint32_t height = 0;
    std::mutex mutex;
    std::shared_ptr<std::vector<uint8_t>> front_rgba;
    std::shared_ptr<std::vector<uint8_t>> back_rgba;
    bool disposed = false;
    std::unique_ptr<flutter::TextureVariant> texture_variant;
  };

  void LoadRustApi();
  void HandleMethodCall(
      const flutter::MethodCall<flutter::EncodableValue>& method_call,
      std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result);
  void HandleCreateTexture(
      const flutter::EncodableMap& args,
      std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result);
  void HandleResizeTexture(
      const flutter::EncodableMap& args,
      std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result);
  void HandleSubmitFrame(
      const flutter::EncodableMap& args,
      std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result);
  void HandleDisposeTexture(
      const flutter::EncodableMap& args,
      std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result);

  flutter::TextureRegistrar* texture_registrar_;
  RustGpuApi api_;
  uint32_t backend_code_ = 0;
  std::string backend_name_ = "none";
  std::string device_name_ = "unavailable";
  bool is_paravirtual_ = false;
  std::unordered_map<int64_t, std::shared_ptr<TextureSession>> sessions_;
};

}  // namespace pocket_flutter

#endif  // POCKET_FLUTTER_WINDOWS_EXTERNAL_TEXTURE_PLUGIN_H_
