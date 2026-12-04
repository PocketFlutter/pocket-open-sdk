part of '../vr_showcase_views.dart';

Map<String, PocketHybridRouteWidgetBuilder> _buildDefaultVrHybridRouteBuilders() =>
    <String, PocketHybridRouteWidgetBuilder>{
      'flutter://vr-settings': (context, entry, router) =>
          _VrSettingsHybridPage(entry: entry, router: router),
      'native://vr-controller': (context, entry, router) =>
          _VrNativeControllerHybridPage(entry: entry, router: router),
    };

class _VrSettingsHybridPage extends StatefulWidget {
  const _VrSettingsHybridPage({required this.entry, required this.router});

  final PocketHybridRouteEntry entry;
  final PocketHybridRouterController router;

  @override
  State<_VrSettingsHybridPage> createState() => _VrSettingsHybridPageState();
}

class _VrSettingsHybridPageState extends State<_VrSettingsHybridPage> {
  static const List<String> _programs = <String>[
    'Cinema 4K',
    'Spatial Game',
    'Browser Deck',
  ];
  static const List<({String label, int hex})> _accents =
      <({String label, int hex})>[
        (label: 'Azure', hex: 0xFF3B82F6),
        (label: 'Violet', hex: 0xFF8B5CF6),
        (label: 'Emerald', hex: 0xFF10B981),
        (label: 'Rose', hex: 0xFFF43F5E),
      ];
  static const List<String> _resolutions = <String>[
    '4K 90Hz',
    '2.5K 120Hz',
    '1080p 60Hz',
  ];

  late String _program;
  late int _accentIndex;
  late String _resolution;

  @override
  void initState() {
    super.initState();
    final initialProgram = widget.entry.params['program'];
    _program = initialProgram is String && _programs.contains(initialProgram)
        ? initialProgram
        : _programs.first;
    final initialAccent = widget.entry.params['accentIndex'];
    _accentIndex = initialAccent is int && initialAccent >= 0 && initialAccent < _accents.length
        ? initialAccent
        : 0;
    final initialResolution = widget.entry.params['resolution'];
    _resolution =
        initialResolution is String && _resolutions.contains(initialResolution)
        ? initialResolution
        : _resolutions.first;
  }

  @override
  Widget build(BuildContext context) {
    final accent = _accents[_accentIndex];
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.entry.title ?? 'Flutter VR Settings'),
      ),
      body: SafeArea(
        child: StreamBuilder<Map<String, dynamic>>(
          stream: widget.router.events,
          builder: (context, _) {
            final breadcrumb = widget.router.stack.map((e) => e.uri).join(' > ');
            return SingleChildScrollView(
              padding: const EdgeInsets.all(20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: <Widget>[
                      const Chip(label: Text('FLUTTER ROUTE')),
                      Chip(
                        avatar: CircleAvatar(backgroundColor: Color(accent.hex)),
                        label: Text('${accent.label} · $_resolution'),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  Text(
                    'Stack (${widget.router.stack.length}): $breadcrumb',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                  const SizedBox(height: 16),
                  Text('VR Program', style: Theme.of(context).textTheme.titleSmall),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: _programs.map((item) {
                      return ChoiceChip(
                        label: Text(item),
                        selected: _program == item,
                        onSelected: (_) => setState(() => _program = item),
                      );
                    }).toList(),
                  ),
                  const SizedBox(height: 16),
                  Text('Accent Color', style: Theme.of(context).textTheme.titleSmall),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: <Widget>[
                      for (var i = 0; i < _accents.length; i++)
                        ChoiceChip(
                          label: Text(_accents[i].label),
                          selected: _accentIndex == i,
                          onSelected: (_) => setState(() => _accentIndex = i),
                        ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  Text('Optics Resolution', style: Theme.of(context).textTheme.titleSmall),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: _resolutions.map((item) {
                      return ChoiceChip(
                        label: Text(item),
                        selected: _resolution == item,
                        onSelected: (_) => setState(() => _resolution = item),
                      );
                    }).toList(),
                  ),
                  const SizedBox(height: 24),
                  OutlinedButton(
                    onPressed: () {
                      widget.router.push(
                        uri: 'native://vr-controller',
                        title: 'Native VR Controller',
                        params: <String, dynamic>{
                          'program': _program,
                          'accentIndex': _accentIndex,
                          'resolution': _resolution,
                        },
                      );
                    },
                    child: const Text('Push Native Controller'),
                  ),
                  const SizedBox(height: 10),
                  OutlinedButton(
                    onPressed: () {
                      widget.router.push(
                        uri: 'pocket://vr-native',
                        title: 'Nested Pocket VR',
                        params: const <String, dynamic>{'nested': true},
                      );
                    },
                    child: const Text('Push Nested Pocket Page'),
                  ),
                  const SizedBox(height: 12),
                  FilledButton(
                    onPressed: () {
                      widget.router.pop(
                        entryId: widget.entry.entryId,
                        result: <String, dynamic>{
                          'applied': true,
                          'program': _program,
                          'accentIndex': _accentIndex,
                          'resolution': _resolution,
                        },
                      );
                    },
                    child: const Text('Apply & Return to Pocket'),
                  ),
                ],
              ),
            );
          },
        ),
      ),
    );
  }
}

class _VrNativeControllerHybridPage extends StatelessWidget {
  const _VrNativeControllerHybridPage({
    required this.entry,
    required this.router,
  });

  final PocketHybridRouteEntry entry;
  final PocketHybridRouterController router;

  @override
  Widget build(BuildContext context) {
    final program = '${entry.params['program'] ?? 'Cinema 4K'}';
    final resolution = '${entry.params['resolution'] ?? '4K 90Hz'}';
    return Scaffold(
      appBar: AppBar(title: Text(entry.title ?? 'Native VR Controller')),
      body: SafeArea(
        child: StreamBuilder<Map<String, dynamic>>(
          stream: router.events,
          builder: (context, _) {
            final breadcrumb = router.stack.map((e) => e.uri).join(' > ');
            return SingleChildScrollView(
              padding: const EdgeInsets.all(20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: <Widget>[
                      const Chip(label: Text('NATIVE CONTROLLER')),
                      Chip(label: Text('$program · $resolution')),
                    ],
                  ),
                  const SizedBox(height: 12),
                  Text(
                    entry.uri,
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                  const SizedBox(height: 8),
                  Text(
                    'Stack (${router.stack.length}): $breadcrumb',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                  const SizedBox(height: 24),
                  OutlinedButton(
                    onPressed: () {
                      router.push(
                        uri: 'flutter://vr-settings',
                        title: 'Flutter VR Settings',
                        params: Map<String, dynamic>.from(entry.params),
                      );
                    },
                    child: const Text('Push Flutter Settings'),
                  ),
                  const SizedBox(height: 10),
                  OutlinedButton(
                    onPressed: () {
                      router.push(
                        uri: 'pocket://vr-native',
                        title: 'Nested Pocket VR',
                        params: const <String, dynamic>{'nested': true},
                      );
                    },
                    child: const Text('Push Nested Pocket Page'),
                  ),
                  const SizedBox(height: 12),
                  FilledButton(
                    onPressed: () {
                      router.pop(
                        entryId: entry.entryId,
                        result: <String, dynamic>{
                          'returnedFrom': entry.uri,
                          'action': 'recenter',
                          'ok': true,
                        },
                      );
                    },
                    child: const Text('Recenter & Return'),
                  ),
                ],
              ),
            );
          },
        ),
      ),
    );
  }
}
