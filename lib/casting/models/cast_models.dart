enum CastProtocol { googleCast, dlna, airPlay, dial }

enum CastTranscodeMode {
  auto,
  direct,
  remuxHls,
  transcodeH264,
}

enum ExtendedSourceKind {
  internetRadio,
  torrentMagnet,
  rtmpIngest,
}

class CastDevice {
  const CastDevice({
    required this.name,
    required this.host,
    this.port = 8009,
    this.model,
    this.manufacturer,
    this.protocol = CastProtocol.googleCast,
    this.locationUrl,
    this.searchTarget,
    this.requiresPairing = false,
  });

  final String name;
  final String host;
  final int port;
  final String? model;
  final String? manufacturer;
  final CastProtocol protocol;
  final String? locationUrl;
  final String? searchTarget;
  final bool requiresPairing;

  bool get supportsOneTapCast =>
      protocol == CastProtocol.googleCast ||
      protocol == CastProtocol.dlna ||
      protocol == CastProtocol.airPlay;

  String get protocolLabel => switch (protocol) {
        CastProtocol.googleCast => 'Google Cast',
        CastProtocol.dlna => 'DLNA / Fire TV',
        CastProtocol.airPlay => 'AirPlay 2',
        CastProtocol.dial => 'Mirror Only',
      };

  String get id => '${protocol.name}:$host:$port';

  CastDevice copyWith({
    String? name,
    String? model,
    String? manufacturer,
    CastProtocol? protocol,
    String? locationUrl,
    String? searchTarget,
    bool? requiresPairing,
  }) {
    return CastDevice(
      name: name ?? this.name,
      host: host,
      port: port,
      model: model ?? this.model,
      manufacturer: manufacturer ?? this.manufacturer,
      protocol: protocol ?? this.protocol,
      locationUrl: locationUrl ?? this.locationUrl,
      searchTarget: searchTarget ?? this.searchTarget,
      requiresPairing: requiresPairing ?? this.requiresPairing,
    );
  }
}

class CastTrackOption {
  const CastTrackOption({
    required this.index,
    required this.label,
    this.language,
    this.url,
    this.isBitmap = false,
    this.isExternal = false,
    this.codec,
  });

  final int index;
  final String label;
  final String? language;
  final String? url;
  final bool isBitmap;
  final bool isExternal;
  final String? codec;
}

class CastQueueItem {
  const CastQueueItem({
    required this.id,
    required this.title,
    required this.upstreamUrl,
    this.subtitleUrl,
    this.artUrl,
    this.resumePositionSec = 0,
    this.durationSec = 0,
    this.subtitles = const [],
    this.audioTracks = const [],
    this.selectedSubtitleIndex,
    this.selectedAudioIndex,
  });

  final String id;
  final String title;
  final String upstreamUrl;
  final String? subtitleUrl;
  final String? artUrl;
  final double resumePositionSec;
  final double durationSec;
  final List<CastTrackOption> subtitles;
  final List<CastTrackOption> audioTracks;
  final int? selectedSubtitleIndex;
  final int? selectedAudioIndex;

  CastQueueItem copyWith({
    String? title,
    String? upstreamUrl,
    String? subtitleUrl,
    String? artUrl,
    double? resumePositionSec,
    double? durationSec,
    int? selectedSubtitleIndex,
    int? selectedAudioIndex,
  }) {
    return CastQueueItem(
      id: id,
      title: title ?? this.title,
      upstreamUrl: upstreamUrl ?? this.upstreamUrl,
      subtitleUrl: subtitleUrl ?? this.subtitleUrl,
      artUrl: artUrl ?? this.artUrl,
      resumePositionSec: resumePositionSec ?? this.resumePositionSec,
      durationSec: durationSec ?? this.durationSec,
      subtitles: subtitles,
      audioTracks: audioTracks,
      selectedSubtitleIndex: selectedSubtitleIndex ?? this.selectedSubtitleIndex,
      selectedAudioIndex: selectedAudioIndex ?? this.selectedAudioIndex,
    );
  }
}

class CastSettings {
  const CastSettings({
    this.relaxedDiscovery = false,
    this.tailscalePeerCasting = false,
    this.gaplessPlayback = true,
    this.autoRetryTranscode = true,
    this.burnInSubtitles = false,
    this.airPlayEnabled = true,
    this.transcodeMode = CastTranscodeMode.auto,
    this.loopQueue = false,
    this.autoPlayNext = true,
    this.aacRadioTranscode = true,
  });

  final bool relaxedDiscovery;
  final bool tailscalePeerCasting;
  final bool gaplessPlayback;
  final bool autoRetryTranscode;
  final bool burnInSubtitles;
  final bool airPlayEnabled;
  final CastTranscodeMode transcodeMode;
  final bool loopQueue;
  final bool autoPlayNext;
  final bool aacRadioTranscode;

  CastSettings copyWith({
    bool? relaxedDiscovery,
    bool? tailscalePeerCasting,
    bool? gaplessPlayback,
    bool? autoRetryTranscode,
    bool? burnInSubtitles,
    bool? airPlayEnabled,
    CastTranscodeMode? transcodeMode,
    bool? loopQueue,
    bool? autoPlayNext,
    bool? aacRadioTranscode,
  }) {
    return CastSettings(
      relaxedDiscovery: relaxedDiscovery ?? this.relaxedDiscovery,
      tailscalePeerCasting: tailscalePeerCasting ?? this.tailscalePeerCasting,
      gaplessPlayback: gaplessPlayback ?? this.gaplessPlayback,
      autoRetryTranscode: autoRetryTranscode ?? this.autoRetryTranscode,
      burnInSubtitles: burnInSubtitles ?? this.burnInSubtitles,
      airPlayEnabled: airPlayEnabled ?? this.airPlayEnabled,
      transcodeMode: transcodeMode ?? this.transcodeMode,
      loopQueue: loopQueue ?? this.loopQueue,
      autoPlayNext: autoPlayNext ?? this.autoPlayNext,
      aacRadioTranscode: aacRadioTranscode ?? this.aacRadioTranscode,
    );
  }
}

class RadioStation {
  const RadioStation({
    required this.name,
    required this.streamUrl,
    this.genre,
  });

  final String name;
  final String streamUrl;
  final String? genre;
}

class TorrentStreamState {
  const TorrentStreamState({
    this.active = false,
    this.magnetUri,
    this.title,
    this.progress = 0,
    this.peers = 0,
    this.downloadSpeedKbps = 0,
    this.statusText = 'Idle',
  });

  final bool active;
  final String? magnetUri;
  final String? title;
  final double progress;
  final int peers;
  final int downloadSpeedKbps;
  final String statusText;

  TorrentStreamState copyWith({
    bool? active,
    String? magnetUri,
    String? title,
    double? progress,
    int? peers,
    int? downloadSpeedKbps,
    String? statusText,
  }) {
    return TorrentStreamState(
      active: active ?? this.active,
      magnetUri: magnetUri ?? this.magnetUri,
      title: title ?? this.title,
      progress: progress ?? this.progress,
      peers: peers ?? this.peers,
      downloadSpeedKbps: downloadSpeedKbps ?? this.downloadSpeedKbps,
      statusText: statusText ?? this.statusText,
    );
  }
}
