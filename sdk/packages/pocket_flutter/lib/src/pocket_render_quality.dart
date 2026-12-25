/// Canonical Dynamic Render Quality API for `package:pocket_flutter`.
///
/// Mirrors `sdk/native/src/threert_gpu/quality.rs` and `@pocket/threert` with
/// zero silent visual degradation:
/// - Default tier is [PocketRenderQualityTier.high] (`1.0x` resolution, `4x`
///   MSAA, `8` lights, `1024px` shadows, `4096px` textures, specular + ACES
///   tonemap, `60` FPS, `128 MiB` VRAM budget).
/// - [PocketAdaptiveQualityController] is **OPT-IN** (`enabled: false` by
///   default) so explicit `high`/`ultra`/`custom` settings never auto-downgrade.
library;

/// Render quality tier shared across Rust C-ABI (`0..4`), JS, and Dart.
enum PocketRenderQualityTier {
  low(0),
  medium(1),
  high(2),
  ultra(3),
  custom(4);

  const PocketRenderQualityTier(this.code);

  final int code;

  static PocketRenderQualityTier fromWire(Object? raw) {
    if (raw is PocketRenderQualityTier) return raw;
    if (raw is num) {
      switch (raw.toInt()) {
        case 0:
          return PocketRenderQualityTier.low;
        case 1:
          return PocketRenderQualityTier.medium;
        case 2:
          return PocketRenderQualityTier.high;
        case 3:
          return PocketRenderQualityTier.ultra;
        case 4:
          return PocketRenderQualityTier.custom;
        default:
          return PocketRenderQualityTier.high;
      }
    }
    if (raw is String) {
      switch (raw.trim().toLowerCase()) {
        case 'low':
          return PocketRenderQualityTier.low;
        case 'medium':
          return PocketRenderQualityTier.medium;
        case 'high':
          return PocketRenderQualityTier.high;
        case 'ultra':
          return PocketRenderQualityTier.ultra;
        case 'custom':
          return PocketRenderQualityTier.custom;
        default:
          return PocketRenderQualityTier.high;
      }
    }
    return PocketRenderQualityTier.high;
  }
}

/// Complete render quality profile hot-swappable on an active external texture
/// surface without recreating its swapchain.
class PocketRenderQualityProfile {
  const PocketRenderQualityProfile({
    this.tier = PocketRenderQualityTier.high,
    this.resolutionScale = 1.0,
    this.msaaSamples = 4,
    this.maxLights = 8,
    this.shadowsEnabled = true,
    this.shadowMapSize = 1024,
    this.maxTextureDim = 4096,
    this.specularEnabled = true,
    this.acesTonemap = true,
    this.targetFps = 60,
    this.vramBudgetMb = 128,
  });

  const PocketRenderQualityProfile.low()
    : tier = PocketRenderQualityTier.low,
      resolutionScale = 0.65,
      msaaSamples = 1,
      maxLights = 2,
      shadowsEnabled = false,
      shadowMapSize = 0,
      maxTextureDim = 1024,
      specularEnabled = false,
      acesTonemap = false,
      targetFps = 30,
      vramBudgetMb = 32;

  const PocketRenderQualityProfile.medium()
    : tier = PocketRenderQualityTier.medium,
      resolutionScale = 0.85,
      msaaSamples = 2,
      maxLights = 4,
      shadowsEnabled = true,
      shadowMapSize = 512,
      maxTextureDim = 2048,
      specularEnabled = true,
      acesTonemap = true,
      targetFps = 60,
      vramBudgetMb = 64;

  const PocketRenderQualityProfile.high()
    : tier = PocketRenderQualityTier.high,
      resolutionScale = 1.0,
      msaaSamples = 4,
      maxLights = 8,
      shadowsEnabled = true,
      shadowMapSize = 1024,
      maxTextureDim = 4096,
      specularEnabled = true,
      acesTonemap = true,
      targetFps = 60,
      vramBudgetMb = 128;

  const PocketRenderQualityProfile.ultra()
    : tier = PocketRenderQualityTier.ultra,
      resolutionScale = 1.25,
      msaaSamples = 4,
      maxLights = 16,
      shadowsEnabled = true,
      shadowMapSize = 2048,
      maxTextureDim = 4096,
      specularEnabled = true,
      acesTonemap = true,
      targetFps = 120,
      vramBudgetMb = 256;

  factory PocketRenderQualityProfile.preset(PocketRenderQualityTier tier) {
    switch (tier) {
      case PocketRenderQualityTier.low:
        return const PocketRenderQualityProfile.low();
      case PocketRenderQualityTier.medium:
        return const PocketRenderQualityProfile.medium();
      case PocketRenderQualityTier.ultra:
        return const PocketRenderQualityProfile.ultra();
      case PocketRenderQualityTier.high:
      case PocketRenderQualityTier.custom:
        return const PocketRenderQualityProfile.high();
    }
  }

  factory PocketRenderQualityProfile.fromMap(Map<Object?, Object?> map) {
    final tier = PocketRenderQualityTier.fromWire(
      map['tier'] ?? map['tierCode'],
    );
    final base = PocketRenderQualityProfile.preset(tier);
    double readDouble(String key, double fallback) {
      final v = map[key];
      return v is num ? v.toDouble() : fallback;
    }

    int readInt(String key, int fallback) {
      final v = map[key];
      return v is num ? v.toInt() : fallback;
    }

    bool readBool(String key, bool fallback) {
      final v = map[key];
      return v is bool ? v : fallback;
    }

    return PocketRenderQualityProfile(
      tier: tier,
      resolutionScale: readDouble('resolutionScale', base.resolutionScale),
      msaaSamples: readInt('msaaSamples', base.msaaSamples),
      maxLights: readInt('maxLights', base.maxLights),
      shadowsEnabled: readBool('shadowsEnabled', base.shadowsEnabled),
      shadowMapSize: readInt('shadowMapSize', base.shadowMapSize),
      maxTextureDim: readInt('maxTextureDim', base.maxTextureDim),
      specularEnabled: readBool('specularEnabled', base.specularEnabled),
      acesTonemap: readBool('acesTonemap', base.acesTonemap),
      targetFps: readInt('targetFps', base.targetFps),
      vramBudgetMb: readInt('vramBudgetMb', base.vramBudgetMb),
    ).sanitized();
  }

  final PocketRenderQualityTier tier;
  final double resolutionScale;
  final int msaaSamples;
  final int maxLights;
  final bool shadowsEnabled;
  final int shadowMapSize;
  final int maxTextureDim;
  final bool specularEnabled;
  final bool acesTonemap;
  final int targetFps;
  final int vramBudgetMb;

  PocketRenderQualityProfile sanitized() {
    final safeScale = resolutionScale.isFinite
        ? resolutionScale.clamp(0.25, 2.0).toDouble()
        : 1.0;
    final int safeMsaa;
    if (msaaSamples <= 1) {
      safeMsaa = 1;
    } else if (msaaSamples <= 3) {
      safeMsaa = 2;
    } else if (msaaSamples <= 7) {
      safeMsaa = 4;
    } else {
      safeMsaa = 8;
    }
    return PocketRenderQualityProfile(
      tier: tier,
      resolutionScale: safeScale,
      msaaSamples: safeMsaa,
      maxLights: maxLights.clamp(1, 64),
      shadowsEnabled: shadowsEnabled,
      shadowMapSize: shadowsEnabled ? shadowMapSize.clamp(256, 4096) : 0,
      maxTextureDim: maxTextureDim.clamp(256, 8192),
      specularEnabled: specularEnabled,
      acesTonemap: acesTonemap,
      targetFps: targetFps.clamp(15, 240),
      vramBudgetMb: vramBudgetMb.clamp(16, 2048),
    );
  }

  PocketRenderQualityProfile copyWith({
    PocketRenderQualityTier? tier,
    double? resolutionScale,
    int? msaaSamples,
    int? maxLights,
    bool? shadowsEnabled,
    int? shadowMapSize,
    int? maxTextureDim,
    bool? specularEnabled,
    bool? acesTonemap,
    int? targetFps,
    int? vramBudgetMb,
  }) {
    return PocketRenderQualityProfile(
      tier: tier ?? PocketRenderQualityTier.custom,
      resolutionScale: resolutionScale ?? this.resolutionScale,
      msaaSamples: msaaSamples ?? this.msaaSamples,
      maxLights: maxLights ?? this.maxLights,
      shadowsEnabled: shadowsEnabled ?? this.shadowsEnabled,
      shadowMapSize: shadowMapSize ?? this.shadowMapSize,
      maxTextureDim: maxTextureDim ?? this.maxTextureDim,
      specularEnabled: specularEnabled ?? this.specularEnabled,
      acesTonemap: acesTonemap ?? this.acesTonemap,
      targetFps: targetFps ?? this.targetFps,
      vramBudgetMb: vramBudgetMb ?? this.vramBudgetMb,
    ).sanitized();
  }

  Map<String, Object> toMap() => <String, Object>{
    'tier': tier.name,
    'tierCode': tier.code,
    'resolutionScale': resolutionScale,
    'msaaSamples': msaaSamples,
    'maxLights': maxLights,
    'shadowsEnabled': shadowsEnabled,
    'shadowMapSize': shadowMapSize,
    'maxTextureDim': maxTextureDim,
    'specularEnabled': specularEnabled,
    'acesTonemap': acesTonemap,
    'targetFps': targetFps,
    'vramBudgetMb': vramBudgetMb,
  };

  @override
  bool operator ==(Object other) {
    return other is PocketRenderQualityProfile &&
        other.tier == tier &&
        other.resolutionScale == resolutionScale &&
        other.msaaSamples == msaaSamples &&
        other.maxLights == maxLights &&
        other.shadowsEnabled == shadowsEnabled &&
        other.shadowMapSize == shadowMapSize &&
        other.maxTextureDim == maxTextureDim &&
        other.specularEnabled == specularEnabled &&
        other.acesTonemap == acesTonemap &&
        other.targetFps == targetFps &&
        other.vramBudgetMb == vramBudgetMb;
  }

  @override
  int get hashCode => Object.hash(
    tier,
    resolutionScale,
    msaaSamples,
    maxLights,
    shadowsEnabled,
    shadowMapSize,
    maxTextureDim,
    specularEnabled,
    acesTonemap,
    targetFps,
    vramBudgetMb,
  );
}

/// Built-in quality presets (`low`, `medium`, `high`, `ultra`).
List<PocketRenderQualityProfile> listPocketRenderQualityPresets() =>
    const <PocketRenderQualityProfile>[
      PocketRenderQualityProfile.low(),
      PocketRenderQualityProfile.medium(),
      PocketRenderQualityProfile.high(),
      PocketRenderQualityProfile.ultra(),
    ];

/// Opt-in adaptive quality controller. Disabled by default so explicit `high`,
/// `ultra`, or `custom` profiles never silently auto-downgrade.
class PocketAdaptiveQualityController {
  PocketAdaptiveQualityController({
    bool enabled = false,
    this.minTier = PocketRenderQualityTier.low,
    this.maxTier = PocketRenderQualityTier.high,
    this.downgradeBudgetRatio = 1.25,
    this.upgradeBudgetRatio = 0.70,
    this.downgradeConsecutiveFrames = 15,
    this.upgradeConsecutiveFrames = 90,
    this.cooldownFrames = 60,
  }) : _enabled = enabled;

  static const List<PocketRenderQualityTier> _orderedTiers =
      <PocketRenderQualityTier>[
        PocketRenderQualityTier.low,
        PocketRenderQualityTier.medium,
        PocketRenderQualityTier.high,
        PocketRenderQualityTier.ultra,
      ];

  bool _enabled;
  final PocketRenderQualityTier minTier;
  final PocketRenderQualityTier maxTier;
  final double downgradeBudgetRatio;
  final double upgradeBudgetRatio;
  final int downgradeConsecutiveFrames;
  final int upgradeConsecutiveFrames;
  final int cooldownFrames;

  int _slowStreak = 0;
  int _fastStreak = 0;
  int _cooldownRemaining = 0;

  bool get isEnabled => _enabled;

  void setEnabled(bool enabled) {
    _enabled = enabled;
    reset();
  }

  void reset() {
    _slowStreak = 0;
    _fastStreak = 0;
    _cooldownRemaining = 0;
  }

  PocketRenderQualityProfile? observeFrame(
    PocketRenderQualityProfile current,
    double frameTimeMs,
  ) {
    if (!_enabled ||
        current.tier == PocketRenderQualityTier.custom ||
        !frameTimeMs.isFinite ||
        frameTimeMs < 0) {
      return null;
    }
    if (_cooldownRemaining > 0) {
      _cooldownRemaining -= 1;
      return null;
    }
    final idx = _orderedTiers.indexOf(current.tier);
    if (idx < 0) return null;
    final minIdx = minTier == PocketRenderQualityTier.custom
        ? 0
        : _orderedTiers.indexOf(minTier);
    final maxIdx = maxTier == PocketRenderQualityTier.custom
        ? _orderedTiers.length - 1
        : _orderedTiers.indexOf(maxTier);

    final targetMs = 1000.0 / (current.targetFps > 0 ? current.targetFps : 60);
    final slowThreshold = targetMs * (downgradeBudgetRatio < 1.0 ? 1.0 : downgradeBudgetRatio);
    final fastThreshold = targetMs * upgradeBudgetRatio.clamp(0.1, 0.99);

    if (frameTimeMs > slowThreshold) {
      _slowStreak += 1;
      _fastStreak = 0;
      if (_slowStreak >= (downgradeConsecutiveFrames < 1 ? 1 : downgradeConsecutiveFrames) &&
          idx > minIdx) {
        _slowStreak = 0;
        _cooldownRemaining = cooldownFrames < 0 ? 0 : cooldownFrames;
        return PocketRenderQualityProfile.preset(_orderedTiers[idx - 1]);
      }
    } else if (frameTimeMs < fastThreshold) {
      _fastStreak += 1;
      _slowStreak = 0;
      if (_fastStreak >= (upgradeConsecutiveFrames < 1 ? 1 : upgradeConsecutiveFrames) &&
          idx < maxIdx) {
        _fastStreak = 0;
        _cooldownRemaining = cooldownFrames < 0 ? 0 : cooldownFrames;
        return PocketRenderQualityProfile.preset(_orderedTiers[idx + 1]);
      }
    } else {
      _slowStreak = 0;
      _fastStreak = 0;
    }
    return null;
  }
}
