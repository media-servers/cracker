import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:iconsax_plus/iconsax_plus.dart';

import 'package:fladder/casting/cast_engine_provider.dart';
import 'package:fladder/casting/models/cast_models.dart';

Future<void> showExtendedSourcesSheet(BuildContext context) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (_) => const ExtendedSourcesSheet(),
  );
}

class ExtendedSourcesSheet extends ConsumerStatefulWidget {
  const ExtendedSourcesSheet({super.key});

  @override
  ConsumerState<ExtendedSourcesSheet> createState() => _ExtendedSourcesSheetState();
}

class _ExtendedSourcesSheetState extends ConsumerState<ExtendedSourcesSheet> {
  final _radioNameCtrl = TextEditingController();
  final _radioUrlCtrl = TextEditingController();
  final _magnetCtrl = TextEditingController();

  @override
  void dispose() {
    _radioNameCtrl.dispose();
    _radioUrlCtrl.dispose();
    _magnetCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(castEngineProvider);
    final notifier = ref.read(castEngineProvider.notifier);
    final theme = Theme.of(context);

    return DefaultTabController(
      length: 3,
      child: Padding(
        padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom + 16),
        child: SizedBox(
          height: 440,
          child: Column(
            children: [
              const SizedBox(height: 12),
              Text('Extended Cast Sources', style: theme.textTheme.titleMedium),
              const TabBar(
                tabs: [
                  Tab(icon: Icon(IconsaxPlusLinear.radio, size: 18), text: 'Radio'),
                  Tab(icon: Icon(IconsaxPlusLinear.link, size: 18), text: 'Magnet'),
                  Tab(icon: Icon(IconsaxPlusLinear.video, size: 18), text: 'RTMP / Mirror'),
                ],
              ),
              Expanded(
                child: TabBarView(
                  children: [
                    // 1. Internet Radio
                    ListView(
                      padding: const EdgeInsets.all(16),
                      children: [
                        SwitchListTile(
                          dense: true,
                          contentPadding: EdgeInsets.zero,
                          title: const Text('AAC Relay Transcode'),
                          subtitle: const Text('Re-wrap live radio streams as AAC for strict TVs'),
                          value: state.settings.aacRadioTranscode,
                          onChanged: (v) => notifier.updateSettings((s) => s.copyWith(aacRadioTranscode: v)),
                        ),
                        ...state.radioFavorites.map((st) => ListTile(
                              dense: true,
                              leading: const Icon(IconsaxPlusLinear.radio),
                              title: Text(st.name),
                              subtitle: Text(st.genre ?? st.streamUrl, maxLines: 1, overflow: TextOverflow.ellipsis),
                              trailing: IconButton(
                                icon: const Icon(IconsaxPlusLinear.play),
                                onPressed: () {
                                  Navigator.pop(context);
                                  notifier.playRadioStation(st);
                                },
                              ),
                            )),
                        const Divider(),
                        TextField(controller: _radioNameCtrl, decoration: const InputDecoration(labelText: 'Station name', isDense: true)),
                        const SizedBox(height: 8),
                        TextField(controller: _radioUrlCtrl, decoration: const InputDecoration(labelText: 'Stream URL', isDense: true)),
                        const SizedBox(height: 8),
                        FilledButton.tonal(
                          onPressed: () {
                            if (_radioNameCtrl.text.trim().isEmpty || _radioUrlCtrl.text.trim().isEmpty) return;
                            notifier.addRadioFavorite(RadioStation(
                              name: _radioNameCtrl.text.trim(),
                              streamUrl: _radioUrlCtrl.text.trim(),
                            ));
                            _radioNameCtrl.clear();
                            _radioUrlCtrl.clear();
                          },
                          child: const Text('Save Favorite'),
                        ),
                      ],
                    ),
                    // 2. Torrent / Magnet
                    Padding(
                      padding: const EdgeInsets.all(16),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          TextField(
                            controller: _magnetCtrl,
                            decoration: const InputDecoration(
                              labelText: 'Magnet URI (magnet:?xt=urn:btih:...)',
                              border: OutlineInputBorder(),
                              isDense: true,
                            ),
                          ),
                          const SizedBox(height: 10),
                          Row(
                            children: [
                              Expanded(
                                child: FilledButton.icon(
                                  onPressed: () {
                                    if (_magnetCtrl.text.trim().startsWith('magnet:')) {
                                      notifier.startMagnetStream(_magnetCtrl.text.trim());
                                    }
                                  },
                                  icon: const Icon(IconsaxPlusLinear.play_circle, size: 18),
                                  label: const Text('Start Magnet'),
                                ),
                              ),
                              if (state.torrentState.active) ...[
                                const SizedBox(width: 8),
                                OutlinedButton(
                                  onPressed: notifier.cancelMagnetStream,
                                  child: const Text('Cancel'),
                                ),
                              ],
                            ],
                          ),
                          const SizedBox(height: 16),
                          if (state.torrentState.active) ...[
                            Text(state.torrentState.title ?? 'Torrent Stream', style: theme.textTheme.titleSmall),
                            const SizedBox(height: 6),
                            LinearProgressIndicator(value: state.torrentState.progress),
                            const SizedBox(height: 6),
                            Text(
                              '${state.torrentState.statusText} • ${state.torrentState.peers} peers',
                              style: theme.textTheme.bodySmall,
                            ),
                          ],
                        ],
                      ),
                    ),
                    // 3. RTMP Live Ingest & Screen Mirroring
                    Padding(
                      padding: const EdgeInsets.all(16),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          FilledButton.tonalIcon(
                            onPressed: notifier.prepareRtmpIngest,
                            icon: const Icon(IconsaxPlusLinear.video),
                            label: const Text('Generate RTMP Ingest URL'),
                          ),
                          if (state.rtmpIngestUrl != null) ...[
                            const SizedBox(height: 10),
                            SelectableText(state.rtmpIngestUrl!, style: const TextStyle(fontFamily: 'monospace')),
                          ],
                          const Spacer(),
                          if (Platform.isAndroid)
                            OutlinedButton.icon(
                              onPressed: notifier.openSystemCastSettings,
                              icon: const Icon(IconsaxPlusLinear.screenmirroring),
                              label: const Text('Open Android Screen Mirroring'),
                            ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
