part of '../hybrid_router.dart';

/// Default Material host page rendered when a hybrid route pushes onto a
/// Flutter [Navigator] without a custom [PocketHybridRouteWidgetBuilder].
class _PocketHybridNativePage extends StatelessWidget {
  const _PocketHybridNativePage({
    required this.entry,
    required this.router,
  });

  final PocketHybridRouteEntry entry;
  final PocketHybridRouterController router;

  @override
  Widget build(BuildContext context) {
    final titleText = entry.title;
    return Scaffold(
      appBar: AppBar(title: Text(titleText ?? entry.uri)),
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
                  Align(
                    alignment: Alignment.centerLeft,
                    child: Chip(
                      label: Text(entry.targetKind.name.toUpperCase()),
                    ),
                  ),
                  const SizedBox(height: 12),
                  Text(
                    entry.uri,
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                  if (titleText != null) ...<Widget>[
                    const SizedBox(height: 6),
                    Text(
                      titleText,
                      style: Theme.of(context).textTheme.bodyLarge,
                    ),
                  ],
                  const SizedBox(height: 16),
                  Text(
                    'Stack (${router.stack.length}): $breadcrumb',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                  const SizedBox(height: 24),
                  ElevatedButton(
                    onPressed: () {
                      final nestedUri =
                          (entry.params['nestedPocketUri'] as String?)
                              ?.trim();
                      final nestedTitle =
                          (entry.params['nestedPocketTitle'] as String?)
                              ?.trim();
                      router.push(
                        uri: (nestedUri != null && nestedUri.isNotEmpty)
                            ? nestedUri
                            : 'pocket://home',
                        title: (nestedTitle != null && nestedTitle.isNotEmpty)
                            ? nestedTitle
                            : 'Nested Pocket Page',
                        params: const <String, dynamic>{'nested': true},
                      );
                    },
                    child: const Text('Push Nested Pocket Page'),
                  ),
                  const SizedBox(height: 12),
                  OutlinedButton(
                    onPressed: () {
                      router.push(
                        uri: 'native://inspector',
                        title: 'Native Inspector',
                        params: <String, dynamic>{'from': entry.entryId},
                      );
                    },
                    child: const Text('Push Native Inspector'),
                  ),
                  const SizedBox(height: 12),
                  FilledButton(
                    onPressed: () {
                      router.pop(
                        entryId: entry.entryId,
                        result: <String, dynamic>{
                          'returnedFrom': entry.uri,
                          'ok': true,
                        },
                      );
                    },
                    child: const Text('Return Result & Pop'),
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
