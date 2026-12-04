part of '../capabilities.dart';

const PocketPluginSchema _emptyObjectSchema = PocketPluginSchema.object();
const PocketPluginSchema _anyObjectSchema = PocketPluginSchema.object();

/// Builds the full capability map for [PocketPluginDescriptor.capabilities].
Map<String, PocketPluginCapability> buildPocketNativeBridgeCapabilitiesMap() {
  return Map<String, PocketPluginCapability>.unmodifiable(
    <String, PocketPluginCapability>{
      PocketNativeBridgeCapabilities.systemCapabilities:
          const PocketPluginCapability(
            name: PocketNativeBridgeCapabilities.systemCapabilities,
            kind: PocketCapabilityKind.request,
            description:
                'List registered native bridge capabilities, views, objects, and containers.',
            schema: PocketPluginCapabilitySchema(
              parameters: _emptyObjectSchema,
              result: _anyObjectSchema,
            ),
          ),
      PocketNativeBridgeCapabilities.systemDeviceInfo:
          const PocketPluginCapability(
            name: PocketNativeBridgeCapabilities.systemDeviceInfo,
            kind: PocketCapabilityKind.request,
            description: 'Query host device and OS metadata.',
            schema: PocketPluginCapabilitySchema(
              parameters: _emptyObjectSchema,
              result: _anyObjectSchema,
            ),
          ),
      PocketNativeBridgeCapabilities.systemOpenUrl:
          const PocketPluginCapability(
            name: PocketNativeBridgeCapabilities.systemOpenUrl,
            kind: PocketCapabilityKind.request,
            description: 'Open an external URL via the host OS.',
            schema: PocketPluginCapabilitySchema(
              parameters: PocketPluginSchema.object(
                properties: <String, PocketPluginSchema>{
                  'url': PocketPluginSchema.string(),
                },
                required: <String>{'url'},
              ),
              result: _anyObjectSchema,
            ),
          ),
      PocketNativeBridgeCapabilities.systemShare: const PocketPluginCapability(
        name: PocketNativeBridgeCapabilities.systemShare,
        kind: PocketCapabilityKind.request,
        description: 'Open the native host share sheet.',
        schema: PocketPluginCapabilitySchema(
          parameters: PocketPluginSchema.object(
            properties: <String, PocketPluginSchema>{
              'title': PocketPluginSchema.string(),
              'text': PocketPluginSchema.string(),
              'url': PocketPluginSchema.string(),
            },
          ),
          result: _anyObjectSchema,
        ),
      ),
      PocketNativeBridgeCapabilities.systemAlert: const PocketPluginCapability(
        name: PocketNativeBridgeCapabilities.systemAlert,
        kind: PocketCapabilityKind.request,
        description: 'Show a native host alert dialog.',
        schema: PocketPluginCapabilitySchema(
          parameters: PocketPluginSchema.object(
            properties: <String, PocketPluginSchema>{
              'title': PocketPluginSchema.string(),
              'message': PocketPluginSchema.string(),
              'actions': PocketPluginSchema.array(PocketPluginSchema.string()),
            },
            required: <String>{'title'},
          ),
          result: _anyObjectSchema,
        ),
      ),
      PocketNativeBridgeCapabilities.viewListTypes:
          const PocketPluginCapability(
            name: PocketNativeBridgeCapabilities.viewListTypes,
            kind: PocketCapabilityKind.request,
            description: 'List registered host native/Flutter view types.',
            schema: PocketPluginCapabilitySchema(
              parameters: _emptyObjectSchema,
              result: _anyObjectSchema,
            ),
          ),
      PocketNativeBridgeCapabilities.viewInvoke: const PocketPluginCapability(
        name: PocketNativeBridgeCapabilities.viewInvoke,
        kind: PocketCapabilityKind.request,
        description: 'Invoke a method on a mounted native view controller.',
        schema: PocketPluginCapabilitySchema(
          parameters: PocketPluginSchema.object(
            properties: <String, PocketPluginSchema>{
              'instanceId': PocketPluginSchema.string(),
              'method': PocketPluginSchema.string(),
              'args': _anyObjectSchema,
            },
            required: <String>{'instanceId', 'method'},
          ),
          result: _anyObjectSchema,
        ),
      ),
      PocketNativeBridgeCapabilities.viewEvents: const PocketPluginCapability(
        name: PocketNativeBridgeCapabilities.viewEvents,
        kind: PocketCapabilityKind.stream,
        description: 'Stream events emitted by mounted native views.',
        schema: PocketPluginCapabilitySchema(streamItem: _anyObjectSchema),
      ),
      PocketNativeBridgeCapabilities.objectListTypes:
          const PocketPluginCapability(
            name: PocketNativeBridgeCapabilities.objectListTypes,
            kind: PocketCapabilityKind.request,
            description: 'List registered native object types.',
            schema: PocketPluginCapabilitySchema(
              parameters: _emptyObjectSchema,
              result: _anyObjectSchema,
            ),
          ),
      PocketNativeBridgeCapabilities.objectCreate: const PocketPluginCapability(
        name: PocketNativeBridgeCapabilities.objectCreate,
        kind: PocketCapabilityKind.request,
        description: 'Instantiate a stateful native object handle.',
        schema: PocketPluginCapabilitySchema(
          parameters: PocketPluginSchema.object(
            properties: <String, PocketPluginSchema>{
              'type': PocketPluginSchema.string(),
              'handleId': PocketPluginSchema.string(),
              'args': _anyObjectSchema,
            },
            required: <String>{'type'},
          ),
          result: _anyObjectSchema,
        ),
      ),
      PocketNativeBridgeCapabilities.objectInvoke: const PocketPluginCapability(
        name: PocketNativeBridgeCapabilities.objectInvoke,
        kind: PocketCapabilityKind.request,
        description: 'Invoke a method on a live native object handle.',
        schema: PocketPluginCapabilitySchema(
          parameters: PocketPluginSchema.object(
            properties: <String, PocketPluginSchema>{
              'handleId': PocketPluginSchema.string(),
              'method': PocketPluginSchema.string(),
              'args': _anyObjectSchema,
            },
            required: <String>{'handleId', 'method'},
          ),
          result: _anyObjectSchema,
        ),
      ),
      PocketNativeBridgeCapabilities.objectDispose:
          const PocketPluginCapability(
            name: PocketNativeBridgeCapabilities.objectDispose,
            kind: PocketCapabilityKind.request,
            description: 'Dispose a live native object handle.',
            schema: PocketPluginCapabilitySchema(
              parameters: PocketPluginSchema.object(
                properties: <String, PocketPluginSchema>{
                  'handleId': PocketPluginSchema.string(),
                },
                required: <String>{'handleId'},
              ),
              result: _anyObjectSchema,
            ),
          ),
      PocketNativeBridgeCapabilities.objectEvents: const PocketPluginCapability(
        name: PocketNativeBridgeCapabilities.objectEvents,
        kind: PocketCapabilityKind.stream,
        description: 'Stream events emitted by live native object handles.',
        schema: PocketPluginCapabilitySchema(streamItem: _anyObjectSchema),
      ),
      PocketNativeBridgeCapabilities.containerListTypes:
          const PocketPluginCapability(
            name: PocketNativeBridgeCapabilities.containerListTypes,
            kind: PocketCapabilityKind.request,
            description: 'List registered native container types.',
            schema: PocketPluginCapabilitySchema(
              parameters: _emptyObjectSchema,
              result: _anyObjectSchema,
            ),
          ),
      PocketNativeBridgeCapabilities.containerCreate:
          const PocketPluginCapability(
            name: PocketNativeBridgeCapabilities.containerCreate,
            kind: PocketCapabilityKind.request,
            description: 'Create a native container instance.',
            schema: PocketPluginCapabilitySchema(
              parameters: PocketPluginSchema.object(
                properties: <String, PocketPluginSchema>{
                  'type': PocketPluginSchema.string(),
                  'containerId': PocketPluginSchema.string(),
                  'options': _anyObjectSchema,
                },
                required: <String>{'type'},
              ),
              result: _anyObjectSchema,
            ),
          ),
      PocketNativeBridgeCapabilities.containerInvoke:
          const PocketPluginCapability(
            name: PocketNativeBridgeCapabilities.containerInvoke,
            kind: PocketCapabilityKind.request,
            description: 'Invoke a method on a native container instance.',
            schema: PocketPluginCapabilitySchema(
              parameters: PocketPluginSchema.object(
                properties: <String, PocketPluginSchema>{
                  'containerId': PocketPluginSchema.string(),
                  'method': PocketPluginSchema.string(),
                  'args': _anyObjectSchema,
                },
                required: <String>{'containerId', 'method'},
              ),
              result: _anyObjectSchema,
            ),
          ),
      PocketNativeBridgeCapabilities.containerClose:
          const PocketPluginCapability(
            name: PocketNativeBridgeCapabilities.containerClose,
            kind: PocketCapabilityKind.request,
            description: 'Close a native container instance.',
            schema: PocketPluginCapabilitySchema(
              parameters: PocketPluginSchema.object(
                properties: <String, PocketPluginSchema>{
                  'containerId': PocketPluginSchema.string(),
                },
                required: <String>{'containerId'},
              ),
              result: _anyObjectSchema,
            ),
          ),
      PocketNativeBridgeCapabilities.containerEvents:
          const PocketPluginCapability(
            name: PocketNativeBridgeCapabilities.containerEvents,
            kind: PocketCapabilityKind.stream,
            description: 'Stream events emitted by native containers.',
            schema: PocketPluginCapabilitySchema(streamItem: _anyObjectSchema),
          ),
      PocketNativeBridgeCapabilities.displayStatus:
          const PocketPluginCapability(
            name: PocketNativeBridgeCapabilities.displayStatus,
            kind: PocketCapabilityKind.request,
            description: 'Query current external display status and targets.',
            schema: PocketPluginCapabilitySchema(
              parameters: _emptyObjectSchema,
              result: _anyObjectSchema,
            ),
          ),
      PocketNativeBridgeCapabilities.displaySelectTarget:
          const PocketPluginCapability(
            name: PocketNativeBridgeCapabilities.displaySelectTarget,
            kind: PocketCapabilityKind.request,
            description: 'Select an external display target.',
            schema: PocketPluginCapabilitySchema(
              parameters: PocketPluginSchema.object(
                properties: <String, PocketPluginSchema>{
                  'targetId': PocketPluginSchema.string(),
                },
                required: <String>{'targetId'},
              ),
              result: _anyObjectSchema,
            ),
          ),
      PocketNativeBridgeCapabilities.displayStart: const PocketPluginCapability(
        name: PocketNativeBridgeCapabilities.displayStart,
        kind: PocketCapabilityKind.request,
        description: 'Start presenting on the selected external display.',
        schema: PocketPluginCapabilitySchema(
          parameters: PocketPluginSchema.object(
            properties: <String, PocketPluginSchema>{
              'targetId': PocketPluginSchema.string(),
              'requestId': PocketPluginSchema.string(),
              'title': PocketPluginSchema.string(),
              'route': PocketPluginSchema.string(),
              'params': _anyObjectSchema,
              'controlState': _anyObjectSchema,
            },
          ),
          result: _anyObjectSchema,
        ),
      ),
      PocketNativeBridgeCapabilities.displayStop: const PocketPluginCapability(
        name: PocketNativeBridgeCapabilities.displayStop,
        kind: PocketCapabilityKind.request,
        description: 'Stop presenting on the external display.',
        schema: PocketPluginCapabilitySchema(
          parameters: PocketPluginSchema.object(
            properties: <String, PocketPluginSchema>{
              'requestId': PocketPluginSchema.string(),
            },
          ),
          result: _anyObjectSchema,
        ),
      ),
      PocketNativeBridgeCapabilities.displaySetControlState:
          const PocketPluginCapability(
            name: PocketNativeBridgeCapabilities.displaySetControlState,
            kind: PocketCapabilityKind.request,
            description:
                'Update phone touchpad controller state and dynamic phoneSpec.',
            schema: PocketPluginCapabilitySchema(
              parameters: _anyObjectSchema,
              result: _anyObjectSchema,
            ),
          ),
      PocketNativeBridgeCapabilities.displayEvents:
          const PocketPluginCapability(
            name: PocketNativeBridgeCapabilities.displayEvents,
            kind: PocketCapabilityKind.stream,
            description:
                'Stream external display state, remote touch, and control actions.',
            schema: PocketPluginCapabilitySchema(streamItem: _anyObjectSchema),
          ),
      PocketNativeBridgeCapabilities.guestRegister:
          const PocketPluginCapability(
            name: PocketNativeBridgeCapabilities.guestRegister,
            kind: PocketCapabilityKind.request,
            description: 'Register guest RPC methods callable by the host.',
            schema: PocketPluginCapabilitySchema(
              parameters: PocketPluginSchema.object(
                properties: <String, PocketPluginSchema>{
                  'methods': PocketPluginSchema.array(
                    PocketPluginSchema.string(),
                  ),
                },
                required: <String>{'methods'},
              ),
              result: _anyObjectSchema,
            ),
          ),
      PocketNativeBridgeCapabilities.guestRespond: const PocketPluginCapability(
        name: PocketNativeBridgeCapabilities.guestRespond,
        kind: PocketCapabilityKind.request,
        description: 'Return the result or error for a host-to-guest RPC call.',
        schema: PocketPluginCapabilitySchema(
          parameters: PocketPluginSchema.object(
            properties: <String, PocketPluginSchema>{
              'callId': PocketPluginSchema.string(),
              'ok': PocketPluginSchema.boolean(),
              'result': PocketPluginSchema.unknown(),
              'error': PocketPluginSchema.object(
                properties: <String, PocketPluginSchema>{
                  'code': PocketPluginSchema.string(),
                  'message': PocketPluginSchema.string(),
                },
              ),
            },
            required: <String>{'callId'},
          ),
          result: _anyObjectSchema,
        ),
      ),
      PocketNativeBridgeCapabilities.routerPush: const PocketPluginCapability(
        name: PocketNativeBridgeCapabilities.routerPush,
        kind: PocketCapabilityKind.request,
        description:
            'Push a Pocket, Flutter, or Native route onto the hybrid LIFO stack.',
        schema: PocketPluginCapabilitySchema(
          parameters: PocketPluginSchema.object(
            properties: <String, PocketPluginSchema>{
              'uri': PocketPluginSchema.string(),
              'title': PocketPluginSchema.string(),
              'presentation': PocketPluginSchema.string(),
              'params': _anyObjectSchema,
            },
            required: <String>{'uri'},
          ),
          result: _anyObjectSchema,
        ),
      ),
      PocketNativeBridgeCapabilities.routerPop: const PocketPluginCapability(
        name: PocketNativeBridgeCapabilities.routerPop,
        kind: PocketCapabilityKind.request,
        description: 'Pop a route from the hybrid stack and deliver its result.',
        schema: PocketPluginCapabilitySchema(
          parameters: PocketPluginSchema.object(
            properties: <String, PocketPluginSchema>{
              'entryId': PocketPluginSchema.string(),
              'result': PocketPluginSchema.unknown(),
              'cancelled': PocketPluginSchema.boolean(),
              'reason': PocketPluginSchema.string(),
            },
          ),
          result: _anyObjectSchema,
        ),
      ),
      PocketNativeBridgeCapabilities.routerReplace:
          const PocketPluginCapability(
            name: PocketNativeBridgeCapabilities.routerReplace,
            kind: PocketCapabilityKind.request,
            description:
                'Replace the top route on the hybrid stack with a new URI.',
            schema: PocketPluginCapabilitySchema(
              parameters: PocketPluginSchema.object(
                properties: <String, PocketPluginSchema>{
                  'uri': PocketPluginSchema.string(),
                  'title': PocketPluginSchema.string(),
                  'params': _anyObjectSchema,
                },
                required: <String>{'uri'},
              ),
              result: _anyObjectSchema,
            ),
          ),
      PocketNativeBridgeCapabilities.routerStack: const PocketPluginCapability(
        name: PocketNativeBridgeCapabilities.routerStack,
        kind: PocketCapabilityKind.request,
        description:
            'Return the current hybrid route stack snapshot and back-gesture state.',
        schema: PocketPluginCapabilitySchema(
          parameters: _emptyObjectSchema,
          result: _anyObjectSchema,
        ),
      ),
      PocketNativeBridgeCapabilities.routerSetCanPop:
          const PocketPluginCapability(
            name: PocketNativeBridgeCapabilities.routerSetCanPop,
            kind: PocketCapabilityKind.request,
            description:
                'Coordinate whether Pocket handles back presses or native swipe-back is enabled.',
            schema: PocketPluginCapabilitySchema(
              parameters: PocketPluginSchema.object(
                properties: <String, PocketPluginSchema>{
                  'canPop': PocketPluginSchema.boolean(),
                  'routeId': PocketPluginSchema.string(),
                },
                required: <String>{'canPop'},
              ),
              result: _anyObjectSchema,
            ),
          ),
      PocketNativeBridgeCapabilities.routerEvents: const PocketPluginCapability(
        name: PocketNativeBridgeCapabilities.routerEvents,
        kind: PocketCapabilityKind.stream,
        description:
            'Stream hybrid router stack changes, route results, and native back events.',
        schema: PocketPluginCapabilitySchema(streamItem: _anyObjectSchema),
      ),
    },
  );
}
