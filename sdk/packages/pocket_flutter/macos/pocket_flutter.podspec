Pod::Spec.new do |s|
  s.name             = 'pocket_flutter'
  s.version          = '0.1.0'
  s.summary          = 'PocketJS QuickJS FFI renderer and Metal external GPU texture host'
  s.description      = 'Minimal retained Canvas and zero-copy Metal external texture host for PocketJS guests.'
  s.homepage         = 'https://github.com/PocketFlutter/pocket-open-sdk'
  s.license          = { :type => 'MIT', :file => '../LICENSE' }
  s.author           = { 'PocketJS' => 'dev@pocketjs.invalid' }
  s.source           = { :path => '.' }
  s.source_files     = 'Classes/**/*.swift'
  s.dependency 'FlutterMacOS'
  s.frameworks       = 'Metal', 'QuartzCore', 'CoreVideo', 'IOSurface'
  s.vendored_libraries = 'Frameworks/libpocket_flutter.a'
  s.osx.deployment_target = '12.0'
  s.swift_version    = '5.0'
  # Retain the 68 production Dart FFI C ABI entry points across Release dead_strip and non-global strip.
  ffi_roots = %w[
    _pocket_binding_generation
    _pocket_bytecode_runtime_abi
    _pocket_complete_worker_http_request
    _pocket_configure_compositor
    _pocket_configure_guest_security
    _pocket_configure_offload
    _pocket_configure_worker
    _pocket_create
    _pocket_create_with_density
    _pocket_create_with_density_and_tick_hz
    _pocket_create_with_memory_limits
    _pocket_destroy
    _pocket_duplex_abi_version
    _pocket_duplex_capacity
    _pocket_duplex_egress_consume
    _pocket_duplex_egress_peek
    _pocket_duplex_endpoint_acquire
    _pocket_duplex_endpoint_release
    _pocket_duplex_ingress_publish
    _pocket_duplex_ingress_reserve
    _pocket_duplex_message_size
    _pocket_duplex_step
    _pocket_enable_auxiliary
    _pocket_eval
    _pocket_frame_binary
    _pocket_frame_delta_binary_v2
    _pocket_frame_ring_summary_json
    _pocket_is_perf_sampling_enabled
    _pocket_last_error
    _pocket_last_frame_stage_timings_us
    _pocket_load
    _pocket_load_bytecode
    _pocket_load_bytecode_bundle_files
    _pocket_load_bytecode_files
    _pocket_load_files
    _pocket_next_wake_delay_ms
    _pocket_notify_external_work
    _pocket_offload_complete_binary
    _pocket_offload_has_replies
    _pocket_offload_take_binary
    _pocket_record_host_decode_us
    _pocket_record_live2d_update_ns
    _pocket_register_worker_http_bridge
    _pocket_resize_viewport
    _pocket_send_binary
    _pocket_set_host_font_metrics
    _pocket_set_host_glyph_measure_callback
    _pocket_set_host_text_measure_callback
    _pocket_set_perf_sampling_enabled
    _pocket_set_scheduler_paused
    _pocket_stop_async
    _pocket_threert_abi_version
    _pocket_threert_gpu_abi_version
    _pocket_threert_gpu_backend_info
    _pocket_threert_gpu_bind_surface_handle
    _pocket_threert_gpu_create_surface
    _pocket_threert_gpu_destroy_surface
    _pocket_threert_gpu_get_render_quality
    _pocket_threert_gpu_resize_surface
    _pocket_threert_gpu_set_render_quality
    _pocket_threert_gpu_submit_frame
    _pocket_threert_gpu_trim_memory
    _pocket_threert_raster_clear
    _pocket_threert_raster_meshes
    _pocket_threert_skin_lbs_4bone
    _pocket_trace_clock_begin_json
    _pocket_trace_clock_end_json
    _pocket_trace_clock_mode
  ].map { |sym| "-Wl,-u,#{sym}" }.join(' ')
  s.user_target_xcconfig = {
    'STRIP_STYLE' => 'non-global',
    'OTHER_LDFLAGS' => "$(inherited) #{ffi_roots} -lc -lm -liconv -Wl,-export_dynamic"
  }
  s.requires_arc = true
  s.pod_target_xcconfig = {
    'DEFINES_MODULE' => 'YES',
    'OTHER_LDFLAGS' => '$(inherited) -lc++'
  }
end
