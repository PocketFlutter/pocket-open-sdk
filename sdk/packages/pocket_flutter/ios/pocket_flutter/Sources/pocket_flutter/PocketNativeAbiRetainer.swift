import Foundation

// Force-retains the 68 production C ABI entry points from `libpocket_flutter.a`
// so `ld -dead_strip` in Release / TestFlight / App Store archives preserves
// every symbol resolved dynamically by `dart:ffi` (`DynamicLibrary.process()`)
// without retaining internal `pocket_worker_*` or legacy JSON test helpers.
//
// In addition, `PocketNativeAbiBridge` exposes a synchronous Objective-C
// lookup table of those 68 link-time addresses so Dart FFI remains immune even
// when a host Runner Release archive uses `STRIP_STYLE = all`.

@_silgen_name("pocket_binding_generation") private func _sym_pocket_binding_generation()
@_silgen_name("pocket_bytecode_runtime_abi") private func _sym_pocket_bytecode_runtime_abi()
@_silgen_name("pocket_complete_worker_http_request") private func _sym_pocket_complete_worker_http_request()
@_silgen_name("pocket_configure_compositor") private func _sym_pocket_configure_compositor()
@_silgen_name("pocket_configure_guest_security") private func _sym_pocket_configure_guest_security()
@_silgen_name("pocket_configure_offload") private func _sym_pocket_configure_offload()
@_silgen_name("pocket_configure_worker") private func _sym_pocket_configure_worker()
@_silgen_name("pocket_create") private func _sym_pocket_create()
@_silgen_name("pocket_create_with_density") private func _sym_pocket_create_with_density()
@_silgen_name("pocket_create_with_density_and_tick_hz") private func _sym_pocket_create_with_density_and_tick_hz()
@_silgen_name("pocket_create_with_memory_limits") private func _sym_pocket_create_with_memory_limits()
@_silgen_name("pocket_destroy") private func _sym_pocket_destroy()
@_silgen_name("pocket_duplex_abi_version") private func _sym_pocket_duplex_abi_version()
@_silgen_name("pocket_duplex_capacity") private func _sym_pocket_duplex_capacity()
@_silgen_name("pocket_duplex_egress_consume") private func _sym_pocket_duplex_egress_consume()
@_silgen_name("pocket_duplex_egress_peek") private func _sym_pocket_duplex_egress_peek()
@_silgen_name("pocket_duplex_endpoint_acquire") private func _sym_pocket_duplex_endpoint_acquire()
@_silgen_name("pocket_duplex_endpoint_release") private func _sym_pocket_duplex_endpoint_release()
@_silgen_name("pocket_duplex_ingress_publish") private func _sym_pocket_duplex_ingress_publish()
@_silgen_name("pocket_duplex_ingress_reserve") private func _sym_pocket_duplex_ingress_reserve()
@_silgen_name("pocket_duplex_message_size") private func _sym_pocket_duplex_message_size()
@_silgen_name("pocket_duplex_step") private func _sym_pocket_duplex_step()
@_silgen_name("pocket_enable_auxiliary") private func _sym_pocket_enable_auxiliary()
@_silgen_name("pocket_eval") private func _sym_pocket_eval()
@_silgen_name("pocket_frame_binary") private func _sym_pocket_frame_binary()
@_silgen_name("pocket_frame_delta_binary_v2") private func _sym_pocket_frame_delta_binary_v2()
@_silgen_name("pocket_frame_ring_summary_json") private func _sym_pocket_frame_ring_summary_json()
@_silgen_name("pocket_is_perf_sampling_enabled") private func _sym_pocket_is_perf_sampling_enabled()
@_silgen_name("pocket_last_error") private func _sym_pocket_last_error()
@_silgen_name("pocket_last_frame_stage_timings_us") private func _sym_pocket_last_frame_stage_timings_us()
@_silgen_name("pocket_load") private func _sym_pocket_load()
@_silgen_name("pocket_load_bytecode") private func _sym_pocket_load_bytecode()
@_silgen_name("pocket_load_bytecode_bundle_files") private func _sym_pocket_load_bytecode_bundle_files()
@_silgen_name("pocket_load_bytecode_files") private func _sym_pocket_load_bytecode_files()
@_silgen_name("pocket_load_files") private func _sym_pocket_load_files()
@_silgen_name("pocket_next_wake_delay_ms") private func _sym_pocket_next_wake_delay_ms()
@_silgen_name("pocket_notify_external_work") private func _sym_pocket_notify_external_work()
@_silgen_name("pocket_offload_complete_binary") private func _sym_pocket_offload_complete_binary()
@_silgen_name("pocket_offload_has_replies") private func _sym_pocket_offload_has_replies()
@_silgen_name("pocket_offload_take_binary") private func _sym_pocket_offload_take_binary()
@_silgen_name("pocket_record_host_decode_us") private func _sym_pocket_record_host_decode_us()
@_silgen_name("pocket_record_live2d_update_ns") private func _sym_pocket_record_live2d_update_ns()
@_silgen_name("pocket_register_worker_http_bridge") private func _sym_pocket_register_worker_http_bridge()
@_silgen_name("pocket_resize_viewport") private func _sym_pocket_resize_viewport()
@_silgen_name("pocket_send_binary") private func _sym_pocket_send_binary()
@_silgen_name("pocket_set_host_font_metrics") private func _sym_pocket_set_host_font_metrics()
@_silgen_name("pocket_set_host_glyph_measure_callback") private func _sym_pocket_set_host_glyph_measure_callback()
@_silgen_name("pocket_set_host_text_measure_callback") private func _sym_pocket_set_host_text_measure_callback()
@_silgen_name("pocket_set_perf_sampling_enabled") private func _sym_pocket_set_perf_sampling_enabled()
@_silgen_name("pocket_set_scheduler_paused") private func _sym_pocket_set_scheduler_paused()
@_silgen_name("pocket_stop_async") private func _sym_pocket_stop_async()
@_silgen_name("pocket_threert_abi_version") private func _sym_pocket_threert_abi_version()
@_silgen_name("pocket_threert_gpu_abi_version") private func _sym_pocket_threert_gpu_abi_version()
@_silgen_name("pocket_threert_gpu_backend_info") private func _sym_pocket_threert_gpu_backend_info()
@_silgen_name("pocket_threert_gpu_bind_surface_handle") private func _sym_pocket_threert_gpu_bind_surface_handle()
@_silgen_name("pocket_threert_gpu_create_surface") private func _sym_pocket_threert_gpu_create_surface()
@_silgen_name("pocket_threert_gpu_destroy_surface") private func _sym_pocket_threert_gpu_destroy_surface()
@_silgen_name("pocket_threert_gpu_get_render_quality") private func _sym_pocket_threert_gpu_get_render_quality()
@_silgen_name("pocket_threert_gpu_resize_surface") private func _sym_pocket_threert_gpu_resize_surface()
@_silgen_name("pocket_threert_gpu_set_render_quality") private func _sym_pocket_threert_gpu_set_render_quality()
@_silgen_name("pocket_threert_gpu_submit_frame") private func _sym_pocket_threert_gpu_submit_frame()
@_silgen_name("pocket_threert_gpu_trim_memory") private func _sym_pocket_threert_gpu_trim_memory()
@_silgen_name("pocket_threert_raster_clear") private func _sym_pocket_threert_raster_clear()
@_silgen_name("pocket_threert_raster_meshes") private func _sym_pocket_threert_raster_meshes()
@_silgen_name("pocket_threert_skin_lbs_4bone") private func _sym_pocket_threert_skin_lbs_4bone()
@_silgen_name("pocket_trace_clock_begin_json") private func _sym_pocket_trace_clock_begin_json()
@_silgen_name("pocket_trace_clock_end_json") private func _sym_pocket_trace_clock_end_json()
@_silgen_name("pocket_trace_clock_mode") private func _sym_pocket_trace_clock_mode()

/// Synchronous Objective-C bridge exposing link-time C ABI addresses for Dart FFI fallback.
@objc(PocketNativeAbiBridge)
public final class PocketNativeAbiBridge: NSObject {
  @objc public static func abiTableAddress() -> Int {
    PocketNativeAbiRetainer.abiTableAddress
  }

  @objc public static func abiTableCount() -> Int {
    PocketNativeAbiRetainer.abiTableCount
  }
}

enum PocketNativeAbiRetainer {
  nonisolated(unsafe) private static var retainedHash: Int = 0

  // Process-lifetime flat table of (cStringNamePtr, functionPtr) Int pairs.
  private static let abiTable: (address: Int, count: Int) = {
    let entries: [(StaticString, UnsafeRawPointer)] = [
      ("pocket_binding_generation", unsafeBitCast(_sym_pocket_binding_generation as @convention(c) () -> Void, to: UnsafeRawPointer.self)),
      ("pocket_bytecode_runtime_abi", unsafeBitCast(_sym_pocket_bytecode_runtime_abi as @convention(c) () -> Void, to: UnsafeRawPointer.self)),
      ("pocket_complete_worker_http_request", unsafeBitCast(_sym_pocket_complete_worker_http_request as @convention(c) () -> Void, to: UnsafeRawPointer.self)),
      ("pocket_configure_compositor", unsafeBitCast(_sym_pocket_configure_compositor as @convention(c) () -> Void, to: UnsafeRawPointer.self)),
      ("pocket_configure_guest_security", unsafeBitCast(_sym_pocket_configure_guest_security as @convention(c) () -> Void, to: UnsafeRawPointer.self)),
      ("pocket_configure_offload", unsafeBitCast(_sym_pocket_configure_offload as @convention(c) () -> Void, to: UnsafeRawPointer.self)),
      ("pocket_configure_worker", unsafeBitCast(_sym_pocket_configure_worker as @convention(c) () -> Void, to: UnsafeRawPointer.self)),
      ("pocket_create", unsafeBitCast(_sym_pocket_create as @convention(c) () -> Void, to: UnsafeRawPointer.self)),
      ("pocket_create_with_density", unsafeBitCast(_sym_pocket_create_with_density as @convention(c) () -> Void, to: UnsafeRawPointer.self)),
      ("pocket_create_with_density_and_tick_hz", unsafeBitCast(_sym_pocket_create_with_density_and_tick_hz as @convention(c) () -> Void, to: UnsafeRawPointer.self)),
      ("pocket_create_with_memory_limits", unsafeBitCast(_sym_pocket_create_with_memory_limits as @convention(c) () -> Void, to: UnsafeRawPointer.self)),
      ("pocket_destroy", unsafeBitCast(_sym_pocket_destroy as @convention(c) () -> Void, to: UnsafeRawPointer.self)),
      ("pocket_duplex_abi_version", unsafeBitCast(_sym_pocket_duplex_abi_version as @convention(c) () -> Void, to: UnsafeRawPointer.self)),
      ("pocket_duplex_capacity", unsafeBitCast(_sym_pocket_duplex_capacity as @convention(c) () -> Void, to: UnsafeRawPointer.self)),
      ("pocket_duplex_egress_consume", unsafeBitCast(_sym_pocket_duplex_egress_consume as @convention(c) () -> Void, to: UnsafeRawPointer.self)),
      ("pocket_duplex_egress_peek", unsafeBitCast(_sym_pocket_duplex_egress_peek as @convention(c) () -> Void, to: UnsafeRawPointer.self)),
      ("pocket_duplex_endpoint_acquire", unsafeBitCast(_sym_pocket_duplex_endpoint_acquire as @convention(c) () -> Void, to: UnsafeRawPointer.self)),
      ("pocket_duplex_endpoint_release", unsafeBitCast(_sym_pocket_duplex_endpoint_release as @convention(c) () -> Void, to: UnsafeRawPointer.self)),
      ("pocket_duplex_ingress_publish", unsafeBitCast(_sym_pocket_duplex_ingress_publish as @convention(c) () -> Void, to: UnsafeRawPointer.self)),
      ("pocket_duplex_ingress_reserve", unsafeBitCast(_sym_pocket_duplex_ingress_reserve as @convention(c) () -> Void, to: UnsafeRawPointer.self)),
      ("pocket_duplex_message_size", unsafeBitCast(_sym_pocket_duplex_message_size as @convention(c) () -> Void, to: UnsafeRawPointer.self)),
      ("pocket_duplex_step", unsafeBitCast(_sym_pocket_duplex_step as @convention(c) () -> Void, to: UnsafeRawPointer.self)),
      ("pocket_enable_auxiliary", unsafeBitCast(_sym_pocket_enable_auxiliary as @convention(c) () -> Void, to: UnsafeRawPointer.self)),
      ("pocket_eval", unsafeBitCast(_sym_pocket_eval as @convention(c) () -> Void, to: UnsafeRawPointer.self)),
      ("pocket_frame_binary", unsafeBitCast(_sym_pocket_frame_binary as @convention(c) () -> Void, to: UnsafeRawPointer.self)),
      ("pocket_frame_delta_binary_v2", unsafeBitCast(_sym_pocket_frame_delta_binary_v2 as @convention(c) () -> Void, to: UnsafeRawPointer.self)),
      ("pocket_frame_ring_summary_json", unsafeBitCast(_sym_pocket_frame_ring_summary_json as @convention(c) () -> Void, to: UnsafeRawPointer.self)),
      ("pocket_is_perf_sampling_enabled", unsafeBitCast(_sym_pocket_is_perf_sampling_enabled as @convention(c) () -> Void, to: UnsafeRawPointer.self)),
      ("pocket_last_error", unsafeBitCast(_sym_pocket_last_error as @convention(c) () -> Void, to: UnsafeRawPointer.self)),
      ("pocket_last_frame_stage_timings_us", unsafeBitCast(_sym_pocket_last_frame_stage_timings_us as @convention(c) () -> Void, to: UnsafeRawPointer.self)),
      ("pocket_load", unsafeBitCast(_sym_pocket_load as @convention(c) () -> Void, to: UnsafeRawPointer.self)),
      ("pocket_load_bytecode", unsafeBitCast(_sym_pocket_load_bytecode as @convention(c) () -> Void, to: UnsafeRawPointer.self)),
      ("pocket_load_bytecode_bundle_files", unsafeBitCast(_sym_pocket_load_bytecode_bundle_files as @convention(c) () -> Void, to: UnsafeRawPointer.self)),
      ("pocket_load_bytecode_files", unsafeBitCast(_sym_pocket_load_bytecode_files as @convention(c) () -> Void, to: UnsafeRawPointer.self)),
      ("pocket_load_files", unsafeBitCast(_sym_pocket_load_files as @convention(c) () -> Void, to: UnsafeRawPointer.self)),
      ("pocket_next_wake_delay_ms", unsafeBitCast(_sym_pocket_next_wake_delay_ms as @convention(c) () -> Void, to: UnsafeRawPointer.self)),
      ("pocket_notify_external_work", unsafeBitCast(_sym_pocket_notify_external_work as @convention(c) () -> Void, to: UnsafeRawPointer.self)),
      ("pocket_offload_complete_binary", unsafeBitCast(_sym_pocket_offload_complete_binary as @convention(c) () -> Void, to: UnsafeRawPointer.self)),
      ("pocket_offload_has_replies", unsafeBitCast(_sym_pocket_offload_has_replies as @convention(c) () -> Void, to: UnsafeRawPointer.self)),
      ("pocket_offload_take_binary", unsafeBitCast(_sym_pocket_offload_take_binary as @convention(c) () -> Void, to: UnsafeRawPointer.self)),
      ("pocket_record_host_decode_us", unsafeBitCast(_sym_pocket_record_host_decode_us as @convention(c) () -> Void, to: UnsafeRawPointer.self)),
      ("pocket_record_live2d_update_ns", unsafeBitCast(_sym_pocket_record_live2d_update_ns as @convention(c) () -> Void, to: UnsafeRawPointer.self)),
      ("pocket_register_worker_http_bridge", unsafeBitCast(_sym_pocket_register_worker_http_bridge as @convention(c) () -> Void, to: UnsafeRawPointer.self)),
      ("pocket_resize_viewport", unsafeBitCast(_sym_pocket_resize_viewport as @convention(c) () -> Void, to: UnsafeRawPointer.self)),
      ("pocket_send_binary", unsafeBitCast(_sym_pocket_send_binary as @convention(c) () -> Void, to: UnsafeRawPointer.self)),
      ("pocket_set_host_font_metrics", unsafeBitCast(_sym_pocket_set_host_font_metrics as @convention(c) () -> Void, to: UnsafeRawPointer.self)),
      ("pocket_set_host_glyph_measure_callback", unsafeBitCast(_sym_pocket_set_host_glyph_measure_callback as @convention(c) () -> Void, to: UnsafeRawPointer.self)),
      ("pocket_set_host_text_measure_callback", unsafeBitCast(_sym_pocket_set_host_text_measure_callback as @convention(c) () -> Void, to: UnsafeRawPointer.self)),
      ("pocket_set_perf_sampling_enabled", unsafeBitCast(_sym_pocket_set_perf_sampling_enabled as @convention(c) () -> Void, to: UnsafeRawPointer.self)),
      ("pocket_set_scheduler_paused", unsafeBitCast(_sym_pocket_set_scheduler_paused as @convention(c) () -> Void, to: UnsafeRawPointer.self)),
      ("pocket_stop_async", unsafeBitCast(_sym_pocket_stop_async as @convention(c) () -> Void, to: UnsafeRawPointer.self)),
      ("pocket_threert_abi_version", unsafeBitCast(_sym_pocket_threert_abi_version as @convention(c) () -> Void, to: UnsafeRawPointer.self)),
      ("pocket_threert_gpu_abi_version", unsafeBitCast(_sym_pocket_threert_gpu_abi_version as @convention(c) () -> Void, to: UnsafeRawPointer.self)),
      ("pocket_threert_gpu_backend_info", unsafeBitCast(_sym_pocket_threert_gpu_backend_info as @convention(c) () -> Void, to: UnsafeRawPointer.self)),
      ("pocket_threert_gpu_bind_surface_handle", unsafeBitCast(_sym_pocket_threert_gpu_bind_surface_handle as @convention(c) () -> Void, to: UnsafeRawPointer.self)),
      ("pocket_threert_gpu_create_surface", unsafeBitCast(_sym_pocket_threert_gpu_create_surface as @convention(c) () -> Void, to: UnsafeRawPointer.self)),
      ("pocket_threert_gpu_destroy_surface", unsafeBitCast(_sym_pocket_threert_gpu_destroy_surface as @convention(c) () -> Void, to: UnsafeRawPointer.self)),
      ("pocket_threert_gpu_get_render_quality", unsafeBitCast(_sym_pocket_threert_gpu_get_render_quality as @convention(c) () -> Void, to: UnsafeRawPointer.self)),
      ("pocket_threert_gpu_resize_surface", unsafeBitCast(_sym_pocket_threert_gpu_resize_surface as @convention(c) () -> Void, to: UnsafeRawPointer.self)),
      ("pocket_threert_gpu_set_render_quality", unsafeBitCast(_sym_pocket_threert_gpu_set_render_quality as @convention(c) () -> Void, to: UnsafeRawPointer.self)),
      ("pocket_threert_gpu_submit_frame", unsafeBitCast(_sym_pocket_threert_gpu_submit_frame as @convention(c) () -> Void, to: UnsafeRawPointer.self)),
      ("pocket_threert_gpu_trim_memory", unsafeBitCast(_sym_pocket_threert_gpu_trim_memory as @convention(c) () -> Void, to: UnsafeRawPointer.self)),
      ("pocket_threert_raster_clear", unsafeBitCast(_sym_pocket_threert_raster_clear as @convention(c) () -> Void, to: UnsafeRawPointer.self)),
      ("pocket_threert_raster_meshes", unsafeBitCast(_sym_pocket_threert_raster_meshes as @convention(c) () -> Void, to: UnsafeRawPointer.self)),
      ("pocket_threert_skin_lbs_4bone", unsafeBitCast(_sym_pocket_threert_skin_lbs_4bone as @convention(c) () -> Void, to: UnsafeRawPointer.self)),
      ("pocket_trace_clock_begin_json", unsafeBitCast(_sym_pocket_trace_clock_begin_json as @convention(c) () -> Void, to: UnsafeRawPointer.self)),
      ("pocket_trace_clock_end_json", unsafeBitCast(_sym_pocket_trace_clock_end_json as @convention(c) () -> Void, to: UnsafeRawPointer.self)),
      ("pocket_trace_clock_mode", unsafeBitCast(_sym_pocket_trace_clock_mode as @convention(c) () -> Void, to: UnsafeRawPointer.self)),
    ]
    let buffer = UnsafeMutablePointer<Int>.allocate(capacity: entries.count * 2)
    for (index, entry) in entries.enumerated() {
      let name = entry.0
      let cName = UnsafePointer<CChar>(OpaquePointer(name.utf8Start))
      buffer[index * 2] = Int(bitPattern: cName)
      buffer[index * 2 + 1] = Int(bitPattern: entry.1)
    }
    return (Int(bitPattern: buffer), entries.count)
  }()

  static var abiTableAddress: Int { abiTable.address }
  static var abiTableCount: Int { abiTable.count }

  @inline(never)
  static func retainCAbiSymbols() {
    let count = PocketNativeAbiBridge.abiTableCount()
    let address = PocketNativeAbiBridge.abiTableAddress()
    var acc = count ^ address
    if address != 0, let words = UnsafePointer<Int>(bitPattern: address) {
      for index in 0..<count {
        acc ^= words[index * 2 + 1]
      }
    }
    retainedHash = acc
  }
}
