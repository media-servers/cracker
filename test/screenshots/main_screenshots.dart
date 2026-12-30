import 'package:auto_route/auto_route.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fladder/casting/cast_engine_provider.dart';
import 'package:fladder/casting/models/cast_models.dart';
import 'package:fladder/casting/widgets/cast_sheet.dart';
import 'package:fladder/casting/widgets/dark_remote_screen.dart';
import 'package:fladder/jellyfin/jellyfin_open_api.enums.swagger.dart' as enums;
import 'package:fladder/jellyfin/jellyfin_open_api.swagger.dart' as dto;
import 'package:fladder/l10n/generated/app_localizations.dart';
import 'package:fladder/localization_delegates.dart';
import 'package:fladder/models/account_model.dart';
import 'package:fladder/models/credentials_model.dart';
import 'package:fladder/models/home_model.dart';
import 'package:fladder/models/items/images_models.dart';
import 'package:fladder/models/items/item_shared_models.dart';
import 'package:fladder/models/items/media_streams_model.dart';
import 'package:fladder/models/items/movie_model.dart';
import 'package:fladder/models/items/overview_model.dart';
import 'package:fladder/models/settings/arguments_model.dart';
import 'package:fladder/models/settings/home_settings_model.dart';
import 'package:fladder/models/syncplay/syncplay_models.dart';
import 'package:fladder/models/view_model.dart';
import 'package:fladder/models/views_model.dart';
import 'package:fladder/providers/arguments_provider.dart';
import 'package:fladder/providers/control_panel/control_active_tasks_provider.dart';
import 'package:fladder/providers/control_panel/control_activity_provider.dart';
import 'package:fladder/providers/control_panel/control_dashboard_provider.dart';
import 'package:fladder/providers/dashboard_provider.dart';
import 'package:fladder/providers/jellyfin_websocket_provider.dart';
import 'package:fladder/providers/shared_provider.dart';
import 'package:fladder/providers/syncplay/syncplay_provider.dart';
import 'package:fladder/providers/user_provider.dart';
import 'package:fladder/providers/views_provider.dart';
import 'package:fladder/screens/control_panel/control_dashboard_page.dart';
import 'package:fladder/screens/dashboard/dashboard_screen.dart';
import 'package:fladder/util/adaptive_layout/adaptive_layout.dart';
import 'package:fladder/util/application_info.dart';
import 'package:fladder/util/themes_data.dart';
import 'package:fladder/widgets/shared/adaptive_color.dart';

ImagesData _fixtureImages(String file) {
  final url = '${Uri.base.origin}/fixtures/$file';
  return ImagesData(
    primary: ImageData(path: url, key: file),
    thumb: ImageData(path: url, key: file),
    backDrop: [ImageData(path: url, key: file)],
  );
}

MovieModel _demoMovie({
  required String id,
  required String title,
  required String file,
  required int year,
  required Duration runtime,
  double progress = 0,
}) {
  final ticks = (runtime.inMicroseconds * 10 * progress).round();
  return MovieModel(
    id: id,
    name: title,
    originalTitle: title,
    sortName: title,
    status: 'Released',
    premiereDate: DateTime(year),
    overview: OverviewModel(
      runTime: runtime,
      productionYear: year,
      yearAired: year,
      summary: '$title ($year) — Blender Foundation Open Movie.',
      communityRating: 8.4,
    ),
    parentId: 'movies-view',
    playlistId: null,
    images: _fixtureImages(file),
    childCount: null,
    primaryRatio: 16 / 9,
    userData: UserData(
      playbackPositionTicks: ticks,
      progress: progress * 100,
    ),
    parentImages: null,
    mediaStreams: MediaStreamsModel(versionStreams: const []),
    canDownload: true,
    canDelete: false,
    jellyType: dto.BaseItemKind.movie,
  );
}

class _DemoDashboardNotifier extends DashboardNotifier {
  _DemoDashboardNotifier(super.ref, HomeModel initial) {
    state = initial;
  }

  @override
  Future<void> refreshDashboard() async {}

  @override
  Future<void> fetchDashboardFilters() async {}

  @override
  Future<void> refreshLiveTV() async {}
}

class _DemoViewsNotifier extends ViewsNotifier {
  _DemoViewsNotifier(super.ref, ViewsModel initial) {
    state = initial;
  }

  @override
  Future<ViewsModel?> fetchViews() async => state;
}

class _DemoUser extends User {
  _DemoUser(this._initial);

  final AccountModel _initial;

  @override
  AccountModel? build() => _initial;
}

class _DemoCastEngineNotifier extends CastEngineNotifier {
  _DemoCastEngineNotifier(super.ref, CastEngineState initial) {
    state = initial;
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

class _DemoSyncPlayNotifier extends SyncPlayNotifier {
  _DemoSyncPlayNotifier(super.ref, SyncPlayState initial) {
    state = initial;
  }
}

class _DemoControlDashboard extends ControlDashboard {
  @override
  ControlDashboardModel build() => ControlDashboardModel(
        serverName: 'Cracker Media Server',
        serverVersion: '10.10.6',
        webVersion: '10.10.6',
        isShuttingDown: false,
        itemCounts: const dto.ItemCounts(
          movieCount: 42,
          seriesCount: 14,
          episodeCount: 318,
          albumCount: 28,
          songCount: 364,
          bookCount: 12,
          boxSetCount: 6,
        ),
        storagePaths: const dto.SystemStorageDto(),
      );

  @override
  Future<void> refreshDashboard() async {}
}

class _DemoControlActivity extends ControlActivity {
  @override
  List<ControlActivityModel> build() => [
        ControlActivityModel(
          sessionId: 'session-1',
          deviceName: 'Living Room TV',
          client: 'Cracker Cast Relay',
          nowPlayingItem: _demoMovie(
            id: 'bbb',
            title: 'Big Buck Bunny',
            file: 'big_buck_bunny.jpg',
            year: 2008,
            runtime: const Duration(minutes: 9, seconds: 56),
            progress: 0.42,
          ),
          playState: ActivityPlayState(
            currentPosition: const Duration(minutes: 4, seconds: 12),
            playMethod: 'DirectPlay',
            isPaused: false,
          ),
        ),
      ];

  @override
  Future<void> fetchActivity() async {}
}

class _DemoControlActiveTasks extends ControlActiveTasks {
  @override
  List<dto.TaskInfo> build() => const [];

  @override
  Future<void> fetchActiveTasks() async {}
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // ignore: invalid_use_of_visible_for_testing_member
  SharedPreferences.setMockInitialValues({});
  final prefs = await SharedPreferences.getInstance();

  final bbb = _demoMovie(
    id: 'bbb',
    title: 'Big Buck Bunny',
    file: 'big_buck_bunny.jpg',
    year: 2008,
    runtime: const Duration(minutes: 9, seconds: 56),
    progress: 0.42,
  );
  final sintel = _demoMovie(
    id: 'sintel',
    title: 'Sintel',
    file: 'sintel.jpg',
    year: 2010,
    runtime: const Duration(minutes: 14, seconds: 48),
    progress: 0.75,
  );
  final tos = _demoMovie(
    id: 'tos',
    title: 'Tears of Steel',
    file: 'tears_of_steel.jpg',
    year: 2012,
    runtime: const Duration(minutes: 12, seconds: 14),
    progress: 0.27,
  );
  final ed = _demoMovie(
    id: 'ed',
    title: 'Elephants Dream',
    file: 'elephants_dream.jpg',
    year: 2006,
    runtime: const Duration(minutes: 10, seconds: 54),
    progress: 0,
  );

  final demoUser = AccountModel(
    id: 'demo-user',
    name: 'Demo User',
    avatar: '',
    lastUsed: DateTime(2026, 12, 30),
    credentials: CredentialsModel(
      token: 'demo-token',
      url: 'http://127.0.0.1',
      serverName: 'Cracker Media Server',
      serverId: 'demo-server',
      deviceId: 'demo-device',
    ),
    policy: const dto.UserPolicy(
      isAdministrator: true,
      authenticationProviderId: 'default',
      passwordResetProviderId: 'default',
    ),
  );

  final demoViews = ViewsModel(
    loading: false,
    views: [
      ViewModel(
        id: 'movies-view',
        name: 'Movies',
        serverId: 'demo-server',
        dateCreated: DateTime(2026),
        canDelete: false,
        canDownload: true,
        parentId: 'root',
        collectionType: enums.CollectionType.movies,
        playAccess: dto.PlayAccess.full,
        recentlyAdded: [bbb, sintel, tos, ed],
        imageData: _fixtureImages('big_buck_bunny.jpg'),
        childCount: 4,
        path: '/movies',
      ),
    ],
  );

  final demoHome = HomeModel(
    loading: false,
    resumeVideo: [bbb, sintel, tos],
    nextUp: [sintel, tos, ed],
    loadedSections: DashboardSorting.values.toSet(),
  );

  const sampleQueueItem = CastQueueItem(
    id: 'bbb-2008',
    title: 'Big Buck Bunny (2008)',
    upstreamUrl: 'http://cracker.local/stream',
    audioTracks: [
      CastTrackOption(index: 1, label: 'English (AAC 5.1)'),
      CastTrackOption(index: 2, label: 'Director Commentary (Stereo)'),
    ],
    subtitles: [
      CastTrackOption(index: 3, label: 'English (WebVTT)', url: 'http://cracker.local/subtitle.vtt'),
      CastTrackOption(index: 4, label: 'Spanish (WebVTT)', url: 'http://cracker.local/subtitle.vtt'),
    ],
    selectedAudioIndex: 1,
    selectedSubtitleIndex: 3,
  );

  const sampleDevices = [
    CastDevice(
      name: 'Living Room TV',
      host: '192.168.1.42',
      port: 8060,
      protocol: CastProtocol.dlna,
      locationUrl: 'http://192.168.1.42:8060/dd.xml',
    ),
    CastDevice(name: 'Bedroom Cast', host: '192.168.1.58', port: 8009, protocol: CastProtocol.googleCast),
    CastDevice(name: 'Apple TV 4K', host: '192.168.1.73', port: 7000, protocol: CastProtocol.airPlay),
  ];

  final castSheetState = CastEngineState(
    isRunning: true,
    casting: false,
    browserConnected: true,
    browserUrl: 'http://192.168.1.20',
    mdnsUrl: 'http://cracker.local',
    relayUrl: 'http://cracker.local/stream',
    positionSec: 252,
    durationSec: 596,
    devices: sampleDevices,
    queue: const [sampleQueueItem],
    currentQueueIndex: 0,
  );

  final darkRemoteState = CastEngineState(
    isRunning: true,
    casting: true,
    castingToBrowser: false,
    browserUrl: 'http://192.168.1.20',
    mdnsUrl: 'http://cracker.local',
    relayUrl: 'http://cracker.local/stream',
    positionSec: 252,
    durationSec: 596,
    selectedDevice: sampleDevices.first,
    playerState: 'PLAYING',
    devices: sampleDevices,
    queue: const [sampleQueueItem],
    currentQueueIndex: 0,
  );

  final screen = Uri.base.queryParameters['screen'] ?? 'home';

  runApp(
    ProviderScope(
      overrides: [
        sharedPreferencesProvider.overrideWith((ref) => prefs),
        applicationInfoProvider.overrideWith(
          (ref) => ApplicationInfo(
            name: 'Cracker',
            version: '1.1.0',
            buildNumber: '1',
            platform: TargetPlatform.android,
          ),
        ),
        argumentsStateProvider.overrideWith((ref) => ArgumentsModel()),
        userProvider.overrideWith(() => _DemoUser(demoUser)),
        viewsProvider.overrideWith((ref) => _DemoViewsNotifier(ref, demoViews)),
        dashboardProvider.overrideWith((ref) => _DemoDashboardNotifier(ref, demoHome)),
        jellyfinWebSocketProvider.overrideWith((ref) => const Stream.empty()),
        syncPlayProvider.overrideWith(
          (ref) => _DemoSyncPlayNotifier(ref, SyncPlayState(isInGroup: true, groupName: 'Movie Night')),
        ),
        castEngineProvider.overrideWith(
          (ref) => _DemoCastEngineNotifier(
            ref,
            screen == 'dark_remote' ? darkRemoteState : castSheetState,
          ),
        ),
        controlDashboardProvider.overrideWith(() => _DemoControlDashboard()),
        controlActivityProvider.overrideWith(() => _DemoControlActivity()),
        controlActiveTasksProvider.overrideWith(() => _DemoControlActiveTasks()),
      ],
      child: AdaptiveLayoutBuilder(
        child: (context) => _ScreenshotApp(screen: screen),
      ),
    ),
  );
}

class _ScreenshotApp extends ConsumerStatefulWidget {
  const _ScreenshotApp({required this.screen});

  final String screen;

  @override
  ConsumerState<_ScreenshotApp> createState() => _ScreenshotAppState();
}

class _ScreenshotAppState extends ConsumerState<_ScreenshotApp> {
  late final RootStackRouter _router = RootStackRouter.build(
    routes: [
      NamedRouteDef(
        name: 'ScreenshotRoot',
        path: '/',
        initial: true,
        builder: (context, data) => switch (widget.screen) {
          'cast_sheet' => const Scaffold(
              backgroundColor: Colors.black54,
              body: Align(
                alignment: Alignment.bottomCenter,
                child: Go2TvCastSheet(
                  initialUpstreamUrl: 'http://cracker.local/stream',
                ),
              ),
            ),
          'dark_remote' => Consumer(
              builder: (context, ref, _) => Scaffold(
                backgroundColor: Colors.black,
                body: Align(
                  alignment: Alignment.bottomCenter,
                  child: DarkRemoteView(
                    state: ref.watch(castEngineProvider),
                    notifier: ref.read(castEngineProvider.notifier),
                    title: 'Big Buck Bunny (2008)',
                  ),
                ),
              ),
            ),
          'admin_panel' => const ControlDashboardPage(),
          _ => const Scaffold(body: DashboardScreen()),
        },
      ),
    ],
  );

  @override
  void dispose() {
    _router.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AdaptiveColor(
      child: (darkTheme, lightTheme) => ThemesData(
        light: lightTheme,
        dark: darkTheme,
        child: MaterialApp.router(
          debugShowCheckedModeBanner: false,
          theme: darkTheme,
          darkTheme: darkTheme,
          themeMode: ThemeMode.dark,
          localizationsDelegates: FladderLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          locale: const Locale('en'),
          routerConfig: _router.config(),
        ),
      ),
    );
  }
}
