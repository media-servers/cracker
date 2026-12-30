import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:fladder/casting/cast_engine_provider.dart';
import 'package:fladder/casting/models/cast_models.dart';
import 'package:fladder/casting/widgets/cast_sheet.dart';
import 'package:fladder/casting/widgets/dark_remote_screen.dart';
import 'package:fladder/models/syncplay/syncplay_models.dart';
import 'package:fladder/providers/jellyfin_websocket_provider.dart';
import 'package:fladder/providers/syncplay/syncplay_provider.dart';

class _MockCastEngineNotifier extends CastEngineNotifier {
  _MockCastEngineNotifier(super.ref, CastEngineState initialState) {
    state = initialState;
  }

  @override
  Future<bool> checkBatteryOptimization() async => true;

  @override
  Future<void> scanDevices({Duration timeout = const Duration(seconds: 5)}) async {}

  @override
  Future<String?> startServer({
    required String upstreamUrl,
    String? title,
    String? subtitleUpstreamUrl,
    String? artUpstreamUrl,
    CastTranscodeMode? overrideMode,
  }) async =>
      state.relayUrl;
}

class _MockSyncPlayNotifier extends SyncPlayNotifier {
  _MockSyncPlayNotifier(super.ref, SyncPlayState initialState) {
    state = initialState;
  }
}

Future<void> _captureToFile(
  WidgetTester tester,
  GlobalKey key,
  String filename,
) async {
  await tester.pumpAndSettle();
  await tester.binding.runAsync(() async {
    final boundary = key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    final image = await boundary.toImage(pixelRatio: 2.0);
    final byteData = await image.toByteData(format: ui.ImageByteFormat.png);
    final outDir = Directory('docs/screenshots');
    if (!outDir.existsSync()) outDir.createSync(recursive: true);
    File('${outDir.path}/$filename').writeAsBytesSync(byteData!.buffer.asUint8List());
  });
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() {
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      const MethodChannel('com.cheesy.cracker/cast_discovery'),
      (call) async => null,
    );
    messenger.setMockMethodCallHandler(
      const MethodChannel('dev.fluttercommunity.plus/connectivity'),
      (call) async => ['wifi'],
    );
    messenger.setMockMethodCallHandler(
      const MethodChannel('dev.fluttercommunity.plus/connectivity_status'),
      (call) async => null,
    );
  });

  final theme = ThemeData(
    useMaterial3: true,
    brightness: Brightness.dark,
    colorSchemeSeed: const Color(0xFFF59E0B),
  );

  const sampleQueueItem = CastQueueItem(
    id: 'bbb-2008',
    title: 'Big Buck Bunny (2008)',
    upstreamUrl: 'http://cracker.local/stream',
    audioTracks: const [
      CastTrackOption(index: 1, label: 'English (AAC 5.1)'),
      CastTrackOption(index: 2, label: 'Director Commentary (Stereo)'),
    ],
    subtitles: const [
      CastTrackOption(index: 3, label: 'English (WebVTT)', url: 'http://cracker.local/subtitle.vtt'),
      CastTrackOption(index: 4, label: 'Spanish (WebVTT)', url: 'http://cracker.local/subtitle.vtt'),
    ],
    selectedAudioIndex: 1,
    selectedSubtitleIndex: 3,
  );

  final sampleDevices = const [
    CastDevice(name: 'Living Room TV', host: '192.168.1.42', port: 8009, protocol: CastProtocol.googleCast),
    CastDevice(
      name: 'Fire TV Stick 4K',
      host: '192.168.1.58',
      port: 8060,
      protocol: CastProtocol.dlna,
      locationUrl: 'http://192.168.1.58:8060/dd.xml',
    ),
    CastDevice(name: 'Apple TV 4K', host: '192.168.1.73', port: 7000, protocol: CastProtocol.airPlay),
  ];

  testWidgets('Generate home.png', (tester) async {
    await tester.binding.setSurfaceSize(const Size(430, 860));
    final key = GlobalKey();
    await tester.pumpWidget(
      RepaintBoundary(
        key: key,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: theme,
          home: Scaffold(
            appBar: AppBar(
              title: const Text('Cracker'),
              actions: const [
                Padding(
                  padding: EdgeInsets.only(right: 12),
                  child: Chip(label: Text('SyncPlay')),
                ),
              ],
            ),
            body: ListView(
              padding: const EdgeInsets.all(16),
              children: [
                Text('Continue Watching', style: theme.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.bold)),
                const SizedBox(height: 12),
                SizedBox(
                  height: 170,
                  child: ListView(
                    scrollDirection: Axis.horizontal,
                    children: const [
                      _PosterCard(title: 'Big Buck Bunny', subtitle: '05:42 / 09:56', progress: 0.57, color: Color(0xFF92400E)),
                      SizedBox(width: 12),
                      _PosterCard(title: 'Sintel', subtitle: '11:10 / 14:48', progress: 0.75, color: Color(0xFF1E3A8A)),
                      SizedBox(width: 12),
                      _PosterCard(title: 'Tears of Steel', subtitle: '03:18 / 12:14', progress: 0.27, color: Color(0xFF065F46)),
                    ],
                  ),
                ),
                const SizedBox(height: 24),
                Text('Latest Movies', style: theme.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.bold)),
                const SizedBox(height: 12),
                const Row(
                  children: [
                    Expanded(child: _PosterCard(title: 'Elephants Dream', subtitle: '2006 • Blender Open Movie', progress: 0, color: Color(0xFF581C87))),
                    SizedBox(width: 12),
                    Expanded(child: _PosterCard(title: 'Cosmos Laundromat', subtitle: '2015 • Blender Open Movie', progress: 0, color: Color(0xFF831843))),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await _captureToFile(tester, key, 'home.png');
    expect(File('docs/screenshots/home.png').existsSync(), isTrue);
  });

  testWidgets('Generate cast_sheet.png', (tester) async {
    await tester.binding.setSurfaceSize(const Size(430, 960));
    final key = GlobalKey();
    final sheetState = CastEngineState(
      isRunning: true,
      casting: false,
      browserConnected: true,
      browserUrl: 'http://192.168.1.20',
      mdnsUrl: 'http://cracker.local',
      relayUrl: 'http://cracker.local/stream',
      positionSec: 342,
      durationSec: 596,
      devices: sampleDevices,
      queue: [sampleQueueItem],
      currentQueueIndex: 0,
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          jellyfinWebSocketProvider.overrideWith((ref) => const Stream.empty()),
          castEngineProvider.overrideWith((ref) => _MockCastEngineNotifier(ref, sheetState)),
          syncPlayProvider.overrideWith((ref) => _MockSyncPlayNotifier(ref, SyncPlayState(isInGroup: true, groupName: 'Movie Night'))),
        ],
        child: RepaintBoundary(
          key: key,
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: theme,
            home: const Scaffold(
              backgroundColor: Colors.black54,
              body: Align(
                alignment: Alignment.bottomCenter,
                child: Go2TvCastSheet(
                  initialUpstreamUrl: 'http://cracker.local/stream',
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await _captureToFile(tester, key, 'cast_sheet.png');
    expect(File('docs/screenshots/cast_sheet.png').existsSync(), isTrue);
  });

  testWidgets('Generate dark_remote.png', (tester) async {
    await tester.binding.setSurfaceSize(const Size(430, 760));
    final key = GlobalKey();
    final remoteState = CastEngineState(
      isRunning: true,
      casting: true,
      castingToBrowser: false,
      browserUrl: 'http://192.168.1.20',
      mdnsUrl: 'http://cracker.local',
      relayUrl: 'http://cracker.local/stream',
      positionSec: 342,
      durationSec: 596,
      selectedDevice: sampleDevices.first,
      playerState: 'PLAYING',
      devices: sampleDevices,
      queue: [sampleQueueItem],
      currentQueueIndex: 0,
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          jellyfinWebSocketProvider.overrideWith((ref) => const Stream.empty()),
          castEngineProvider.overrideWith((ref) => _MockCastEngineNotifier(ref, remoteState)),
        ],
        child: RepaintBoundary(
          key: key,
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: theme,
            home: Consumer(
              builder: (context, ref, _) {
                return Scaffold(
                  backgroundColor: Colors.black,
                  body: Align(
                    alignment: Alignment.bottomCenter,
                    child: DarkRemoteView(
                      state: ref.watch(castEngineProvider),
                      notifier: ref.read(castEngineProvider.notifier),
                      title: 'Big Buck Bunny (2008)',
                    ),
                  ),
                );
              },
            ),
          ),
        ),
      ),
    );
    await _captureToFile(tester, key, 'dark_remote.png');
    expect(File('docs/screenshots/dark_remote.png').existsSync(), isTrue);
  });

  testWidgets('Generate web_player.png', (tester) async {
    await tester.binding.setSurfaceSize(const Size(960, 540));
    final key = GlobalKey();
    await tester.pumpWidget(
      RepaintBoundary(
        key: key,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: theme,
          home: Scaffold(
            backgroundColor: Colors.black,
            body: Column(
              children: [
                Container(
                  color: const Color(0xFF0B0B0B),
                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                  child: const Row(
                    children: [
                      Expanded(
                        child: Text(
                          'Big Buck Bunny (2008)',
                          style: TextStyle(color: Colors.white, fontWeight: FontWeight.w600, fontSize: 14),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      Text('Connected to phone', style: TextStyle(color: Color(0xFF4ADE80), fontSize: 12)),
                      SizedBox(width: 12),
                      OutlinedButton(onPressed: null, child: Text('Fullscreen')),
                    ],
                  ),
                ),
                Expanded(
                  child: Container(
                    color: Colors.black,
                    alignment: Alignment.center,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(Icons.play_circle_outline, color: Colors.white54, size: 72),
                        const SizedBox(height: 12),
                        const Text(
                          'http://cracker.local',
                          style: TextStyle(color: Colors.white70, fontFamily: 'monospace', fontSize: 15),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          'Hands-off TV Web Relay • Audio & Subtitles controlled from phone',
                          style: TextStyle(color: Colors.white.withValues(alpha: 0.45), fontSize: 12),
                        ),
                      ],
                    ),
                  ),
                ),
                Container(
                  color: const Color(0xFF0B0B0B),
                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                  child: const Row(
                    children: [
                      Icon(Icons.pause, color: Colors.white, size: 20),
                      SizedBox(width: 12),
                      Text('05:42 / 09:56', style: TextStyle(color: Colors.white70, fontSize: 12)),
                      SizedBox(width: 12),
                      Expanded(child: LinearProgressIndicator(value: 0.57, color: Color(0xFF4ADE80))),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await _captureToFile(tester, key, 'web_player.png');
    expect(File('docs/screenshots/web_player.png').existsSync(), isTrue);
  });
}

class _PosterCard extends StatelessWidget {
  const _PosterCard({
    required this.title,
    required this.subtitle,
    required this.progress,
    required this.color,
  });

  final String title;
  final String subtitle;
  final double progress;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 160,
      decoration: BoxDecoration(
        color: const Color(0xFF1A1A1A),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: Colors.white12),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            height: 98,
            color: color,
            alignment: Alignment.center,
            child: const Icon(Icons.movie_outlined, color: Colors.white70, size: 36),
          ),
          if (progress > 0) LinearProgressIndicator(value: progress, minHeight: 3),
          Padding(
            padding: const EdgeInsets.all(10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600)),
                const SizedBox(height: 2),
                Text(subtitle, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 11, color: Colors.white60)),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
