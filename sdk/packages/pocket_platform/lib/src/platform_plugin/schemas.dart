part of '../platform_plugin.dart';

const PocketPluginSchema _emptyParamsSchema = PocketPluginSchema.object();

const PocketPluginSchema _linkResultSchema = PocketPluginSchema.object(
  properties: <String, PocketPluginSchema>{
    // A missing link is null while a received link is a string. The schema
    // vocabulary has no union node, so unknown is more honest than claiming
    // either one exclusively.
    'uri': PocketPluginSchema.unknown(),
  },
  required: <String>{'uri'},
);

const PocketPluginSchema _linkEventSchema = PocketPluginSchema.object(
  properties: <String, PocketPluginSchema>{'uri': PocketPluginSchema.string()},
  required: <String>{'uri'},
);

const PocketPluginSchema _systemUiStyleSchema = PocketPluginSchema.object(
  properties: <String, PocketPluginSchema>{
    'statusBarColor': PocketPluginSchema.integer(),
    'systemNavigationBarColor': PocketPluginSchema.integer(),
    'navigationBarColor': PocketPluginSchema.integer(),
    'systemNavigationBarDividerColor': PocketPluginSchema.integer(),
    'navigationBarDividerColor': PocketPluginSchema.integer(),
    'statusBarBrightness': PocketPluginSchema.enumValue(<Object?>[
      'light',
      'dark',
    ]),
    'statusBarIconBrightness': PocketPluginSchema.enumValue(<Object?>[
      'light',
      'dark',
    ]),
    'systemNavigationBarIconBrightness': PocketPluginSchema.enumValue(<Object?>[
      'light',
      'dark',
    ]),
    'navigationBarIconBrightness': PocketPluginSchema.enumValue(<Object?>[
      'light',
      'dark',
    ]),
    'systemStatusBarContrastEnforced': PocketPluginSchema.boolean(),
    'statusBarContrastEnforced': PocketPluginSchema.boolean(),
    'systemNavigationBarContrastEnforced': PocketPluginSchema.boolean(),
    'navigationBarContrastEnforced': PocketPluginSchema.boolean(),
    'reset': PocketPluginSchema.boolean(),
  },
);

const PocketPluginSchema _systemUiParamsSchema = PocketPluginSchema.object(
  properties: <String, PocketPluginSchema>{
    'statusBarColor': PocketPluginSchema.integer(),
    'systemNavigationBarColor': PocketPluginSchema.integer(),
    'navigationBarColor': PocketPluginSchema.integer(),
    'systemNavigationBarDividerColor': PocketPluginSchema.integer(),
    'navigationBarDividerColor': PocketPluginSchema.integer(),
    'statusBarBrightness': PocketPluginSchema.enumValue(<Object?>[
      'light',
      'dark',
    ]),
    'statusBarIconBrightness': PocketPluginSchema.enumValue(<Object?>[
      'light',
      'dark',
    ]),
    'systemNavigationBarIconBrightness': PocketPluginSchema.enumValue(<Object?>[
      'light',
      'dark',
    ]),
    'navigationBarIconBrightness': PocketPluginSchema.enumValue(<Object?>[
      'light',
      'dark',
    ]),
    'systemStatusBarContrastEnforced': PocketPluginSchema.boolean(),
    'statusBarContrastEnforced': PocketPluginSchema.boolean(),
    'systemNavigationBarContrastEnforced': PocketPluginSchema.boolean(),
    'navigationBarContrastEnforced': PocketPluginSchema.boolean(),
    'reset': PocketPluginSchema.boolean(),
    // The flat form above is the canonical generated shape. This optional
    // nested form preserves the provider's existing convenience API without
    // pretending that the schema language can express a union.
    'style': _systemUiStyleSchema,
  },
);

const PocketPluginSchema _systemUiResultSchema = PocketPluginSchema.object(
  properties: <String, PocketPluginSchema>{
    'applied': PocketPluginSchema.boolean(),
    'reset': PocketPluginSchema.boolean(),
    'queued': PocketPluginSchema.boolean(),
  },
);

const PocketPluginSchema _systemUiModeEnumSchema = PocketPluginSchema.enumValue(
  <Object?>['immersiveSticky', 'edgeToEdge', 'manual'],
);

const PocketPluginSchema _systemUiOverlayEnumSchema =
    PocketPluginSchema.enumValue(<Object?>[
      'top',
      'bottom',
      'statusBar',
      'navigationBar',
    ]);

const PocketPluginSchema _systemUiModeParamsSchema = PocketPluginSchema.object(
  properties: <String, PocketPluginSchema>{
    'mode': _systemUiModeEnumSchema,
    'overlays': PocketPluginSchema.array(_systemUiOverlayEnumSchema),
    'statusBarVisible': PocketPluginSchema.boolean(),
    'navigationBarVisible': PocketPluginSchema.boolean(),
    'reset': PocketPluginSchema.boolean(),
  },
);

const PocketPluginSchema _systemUiModeResultSchema = PocketPluginSchema.object(
  properties: <String, PocketPluginSchema>{
    'applied': PocketPluginSchema.boolean(),
    'mode': _systemUiModeEnumSchema,
    'overlays': PocketPluginSchema.array(
      PocketPluginSchema.enumValue(<Object?>['top', 'bottom']),
    ),
    'reset': PocketPluginSchema.boolean(),
    'queued': PocketPluginSchema.boolean(),
  },
);

const PocketPluginSchema _orientationEnumSchema = PocketPluginSchema.enumValue(
  <Object?>[
    'portrait',
    'landscape',
    'landscapeLeft',
    'landscapeRight',
    'sensorLandscape',
    'unspecified',
    'auto',
  ],
);

const PocketPluginSchema _viewportSnapshotSchema = PocketPluginSchema.object(
  properties: <String, PocketPluginSchema>{
    'width': PocketPluginSchema.number(),
    'height': PocketPluginSchema.number(),
    'orientation': PocketPluginSchema.string(),
  },
  required: <String>{'width', 'height', 'orientation'},
);

const PocketPluginSchema _orientationParamsSchema = PocketPluginSchema.object(
  properties: <String, PocketPluginSchema>{
    'orientation': _orientationEnumSchema,
    'orientations': PocketPluginSchema.array(_orientationEnumSchema),
    'waitForViewportSettle': PocketPluginSchema.boolean(),
    'timeoutMs': PocketPluginSchema.integer(),
    'reset': PocketPluginSchema.boolean(),
  },
);

const PocketPluginSchema _orientationResultSchema = PocketPluginSchema.object(
  properties: <String, PocketPluginSchema>{
    'applied': PocketPluginSchema.boolean(),
    'settled': PocketPluginSchema.boolean(),
    'timedOut': PocketPluginSchema.boolean(),
    'superseded': PocketPluginSchema.boolean(),
    'cancelled': PocketPluginSchema.boolean(),
    'reset': PocketPluginSchema.boolean(),
    'queued': PocketPluginSchema.boolean(),
    'generation': PocketPluginSchema.integer(),
    'supersededBy': PocketPluginSchema.integer(),
    'orientations': PocketPluginSchema.array(_orientationEnumSchema),
    'viewport': _viewportSnapshotSchema,
  },
);

const PocketPluginSchema _hapticTypeSchema = PocketPluginSchema.enumValue(
  <Object?>['selection', 'light', 'medium', 'heavy', 'vibrate'],
);

const PocketPluginSchema _hapticParamsSchema = PocketPluginSchema.object(
  properties: <String, PocketPluginSchema>{
    'type': _hapticTypeSchema,
    'kind': _hapticTypeSchema,
  },
);

const PocketPluginSchema _hapticResultSchema = PocketPluginSchema.object(
  properties: <String, PocketPluginSchema>{
    'performed': PocketPluginSchema.boolean(),
    'reason': PocketPluginSchema.enumValue(<Object?>['rate_limited']),
    'type': _hapticTypeSchema,
  },
  required: <String>{'performed', 'type'},
);

Map<String, PocketPluginCapability> _platformPluginCapabilities({
  required bool includeExperience,
  required bool includeLinks,
}) => <String, PocketPluginCapability>{
  if (includeExperience)
    PocketPlatformCapabilities.systemUiSet: const PocketPluginCapability(
      name: PocketPlatformCapabilities.systemUiSet,
      kind: PocketCapabilityKind.request,
      description: 'Apply an explicitly requested Flutter system overlay style',
      schema: PocketPluginCapabilitySchema(
        parameters: _systemUiParamsSchema,
        result: _systemUiResultSchema,
      ),
    ),
  if (includeExperience)
    PocketPlatformCapabilities.systemUiSetMode: const PocketPluginCapability(
      name: PocketPlatformCapabilities.systemUiSetMode,
      kind: PocketCapabilityKind.request,
      description: 'Apply a controlled Flutter system bar visibility mode',
      schema: PocketPluginCapabilitySchema(
        parameters: _systemUiModeParamsSchema,
        result: _systemUiModeResultSchema,
      ),
    ),
  if (includeExperience)
    PocketPlatformCapabilities.orientationSet: const PocketPluginCapability(
      name: PocketPlatformCapabilities.orientationSet,
      kind: PocketCapabilityKind.request,
      description:
          'Request controlled device orientation with viewport settle barrier',
      schema: PocketPluginCapabilitySchema(
        parameters: _orientationParamsSchema,
        result: _orientationResultSchema,
      ),
    ),
  if (includeExperience)
    PocketPlatformCapabilities.hapticsPerform: const PocketPluginCapability(
      name: PocketPlatformCapabilities.hapticsPerform,
      kind: PocketCapabilityKind.request,
      description: 'Perform one bounded Flutter haptic feedback operation',
      schema: PocketPluginCapabilitySchema(
        parameters: _hapticParamsSchema,
        result: _hapticResultSchema,
      ),
    ),
  if (includeLinks)
    PocketPlatformCapabilities.linksInitial: const PocketPluginCapability(
      name: PocketPlatformCapabilities.linksInitial,
      kind: PocketCapabilityKind.request,
      description: 'Read the first URL received since link opt-in',
      schema: PocketPluginCapabilitySchema(
        parameters: _emptyParamsSchema,
        result: _linkResultSchema,
      ),
    ),
  if (includeLinks)
    PocketPlatformCapabilities.linksLatest: const PocketPluginCapability(
      name: PocketPlatformCapabilities.linksLatest,
      kind: PocketCapabilityKind.request,
      description: 'Read the latest URL received',
      schema: PocketPluginCapabilitySchema(
        parameters: _emptyParamsSchema,
        result: _linkResultSchema,
      ),
    ),
  if (includeLinks)
    PocketPlatformCapabilities.linksEvents: const PocketPluginCapability(
      name: PocketPlatformCapabilities.linksEvents,
      kind: PocketCapabilityKind.stream,
      description: 'Receive URL events with short duplicate-callback coalescing',
      schema: PocketPluginCapabilitySchema(
        parameters: _emptyParamsSchema,
        streamItem: _linkEventSchema,
      ),
    ),
};
