import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

const _connectionNs = 'urn:x-cast:com.google.cast.tp.connection';
const _heartbeatNs = 'urn:x-cast:com.google.cast.tp.heartbeat';
const _receiverNs = 'urn:x-cast:com.google.cast.receiver';
const _mediaNs = 'urn:x-cast:com.google.cast.media';

const _defaultSender = 'sender-0';
const _platformReceiver = 'receiver-0';
const _defaultMediaReceiverAppId = 'CC1AD845';

/// Pure-Dart CastV2 TLS client (port 8009) for one-tap Google Cast playback.
class CastV2Client {
  SecureSocket? _socket;
  StreamSubscription<Uint8List>? _sub;
  Timer? _heartbeatTimer;
  BytesBuilder _buffer = BytesBuilder(copy: false);

  String? _transportId;
  String? _sessionId;
  int? _mediaSessionId;
  int _requestId = 1;

  final _messages = StreamController<({String ns, Map<String, dynamic> json})>.broadcast();
  void Function(String status)? onPlayerStateChanged;
  void Function(double positionSec, double durationSec)? onPositionUpdated;
  void Function()? onDisconnected;

  bool get isConnected => _socket != null;
  String? get transportId => _transportId;
  String? get sessionId => _sessionId;

  Future<void> connect(String host, {int port = 8009, Duration timeout = const Duration(seconds: 8)}) async {
    await disconnect();
    // Cast devices present self-signed device certificates on LAN.
    final socket = await SecureSocket.connect(
      host,
      port,
      timeout: timeout,
      onBadCertificate: (_) => true,
    );
    _socket = socket;
    _buffer = BytesBuilder(copy: false);

    _sub = socket.listen(
      _onBytes,
      onDone: _handleClosed,
      onError: (_) => _handleClosed(),
    );

    _send(_defaultSender, _platformReceiver, _connectionNs, {'type': 'CONNECT'});
    _heartbeatTimer = Timer.periodic(const Duration(seconds: 5), (_) {
      if (_socket != null) {
        _send(_defaultSender, _platformReceiver, _heartbeatNs, {'type': 'PING'});
      }
    });
  }

  /// Launches the Default Media Receiver and loads [mediaUrl] for playback.
  Future<void> loadMedia({
    required String mediaUrl,
    required String contentType,
    String title = 'Cracker Stream',
    String? subtitleVttUrl,
    Duration timeout = const Duration(seconds: 15),
  }) async {
    if (_socket == null) {
      throw StateError('CastV2Client is not connected');
    }

    // 1. Launch Default Media Receiver app
    final launchReqId = _nextReqId();
    final launchFuture = _waitForMessage(
      namespace: _receiverNs,
      timeout: timeout,
      predicate: (json) {
        if (json['type'] != 'RECEIVER_STATUS') return false;
        final apps = (json['status'] as Map?)?['applications'] as List?;
        if (apps == null) return false;
        return apps.any((a) => a is Map && a['appId'] == _defaultMediaReceiverAppId && a['transportId'] != null);
      },
    );
    _send(_defaultSender, _platformReceiver, _receiverNs, {
      'type': 'LAUNCH',
      'appId': _defaultMediaReceiverAppId,
      'requestId': launchReqId,
    });

    final statusMsg = await launchFuture;
    final apps = ((statusMsg.json['status'] as Map)['applications'] as List).cast<Map>();
    final app = apps.firstWhere((a) => a['appId'] == _defaultMediaReceiverAppId && a['transportId'] != null);
    _transportId = app['transportId'] as String;
    _sessionId = app['sessionId'] as String?;

    // 2. Connect to the launched receiver app transport
    _send(_defaultSender, _transportId!, _connectionNs, {'type': 'CONNECT'});

    // 3. Build media payload (with optional WebVTT subtitle track)
    final tracks = <Map<String, dynamic>>[];
    final activeTrackIds = <int>[];
    if (subtitleVttUrl != null && subtitleVttUrl.isNotEmpty) {
      tracks.add({
        'trackId': 1,
        'type': 'TEXT',
        'trackContentId': subtitleVttUrl,
        'trackContentType': 'text/vtt',
        'name': 'Subtitles',
        'language': 'en-US',
        'subtype': 'SUBTITLES',
      });
      activeTrackIds.add(1);
    }

    final loadReqId = _nextReqId();
    final mediaStatusFuture = _waitForMessage(
      namespace: _mediaNs,
      timeout: timeout,
      predicate: (json) => json['type'] == 'MEDIA_STATUS' && (json['status'] as List?)?.isNotEmpty == true,
    );

    _send(_defaultSender, _transportId!, _mediaNs, {
      'type': 'LOAD',
      'requestId': loadReqId,
      'autoplay': true,
      if (activeTrackIds.isNotEmpty) 'activeTrackIds': activeTrackIds,
      'media': {
        'contentId': mediaUrl,
        'streamType': 'BUFFERED',
        'contentType': contentType,
        'metadata': {
          'type': 0,
          'metadataType': 0,
          'title': title,
        },
        if (tracks.isNotEmpty) 'tracks': tracks,
      },
    });

    final mediaMsg = await mediaStatusFuture;
    final list = (mediaMsg.json['status'] as List).cast<Map>();
    if (list.isNotEmpty) {
      _mediaSessionId = list.first['mediaSessionId'] as int?;
      final ps = list.first['playerState']?.toString();
      if (ps != null) onPlayerStateChanged?.call(ps);
    }
  }

  Future<void> play() async {
    if (_transportId == null || _mediaSessionId == null) return;
    _send(_defaultSender, _transportId!, _mediaNs, {
      'type': 'PLAY',
      'mediaSessionId': _mediaSessionId,
      'requestId': _nextReqId(),
    });
  }

  Future<void> pause() async {
    if (_transportId == null || _mediaSessionId == null) return;
    _send(_defaultSender, _transportId!, _mediaNs, {
      'type': 'PAUSE',
      'mediaSessionId': _mediaSessionId,
      'requestId': _nextReqId(),
    });
  }

  Future<void> stop() async {
    if (_transportId == null || _mediaSessionId == null) return;
    _send(_defaultSender, _transportId!, _mediaNs, {
      'type': 'STOP',
      'mediaSessionId': _mediaSessionId,
      'requestId': _nextReqId(),
    });
  }

  Future<void> seek(double seconds) async {
    if (_transportId == null || _mediaSessionId == null) return;
    _send(_defaultSender, _transportId!, _mediaNs, {
      'type': 'SEEK',
      'mediaSessionId': _mediaSessionId,
      'currentTime': seconds,
      'requestId': _nextReqId(),
    });
  }

  Future<void> getStatus() async {
    if (_transportId == null) return;
    _send(_defaultSender, _transportId!, _mediaNs, {
      'type': 'GET_STATUS',
      'requestId': _nextReqId(),
    });
  }

  Future<void> setVolume(double level) async {
    if (_socket == null) return;
    _send(_defaultSender, _platformReceiver, _receiverNs, {
      'type': 'SET_VOLUME',
      'volume': {'level': level.clamp(0.0, 1.0)},
      'requestId': _nextReqId(),
    });
  }

  Future<void> disconnect() async {
    _heartbeatTimer?.cancel();
    _heartbeatTimer = null;
    if (_transportId != null && _socket != null) {
      try {
        _send(_defaultSender, _transportId!, _connectionNs, {'type': 'CLOSE'});
      } catch (_) {}
    }
    if (_socket != null) {
      try {
        _send(_defaultSender, _platformReceiver, _connectionNs, {'type': 'CLOSE'});
      } catch (_) {}
    }
    _transportId = null;
    _sessionId = null;
    _mediaSessionId = null;
    await _sub?.cancel();
    _sub = null;
    final sock = _socket;
    _socket = null;
    try {
      sock?.destroy();
    } catch (_) {}
  }

  void dispose() {
    unawaited(disconnect());
    _messages.close();
  }

  int _nextReqId() => _requestId++;

  void _handleClosed() {
    _heartbeatTimer?.cancel();
    _heartbeatTimer = null;
    _socket = null;
    _transportId = null;
    _mediaSessionId = null;
    onDisconnected?.call();
  }

  Future<({String ns, Map<String, dynamic> json})> _waitForMessage({
    required String namespace,
    required bool Function(Map<String, dynamic> json) predicate,
    required Duration timeout,
  }) {
    final completer = Completer<({String ns, Map<String, dynamic> json})>();
    late StreamSubscription<({String ns, Map<String, dynamic> json})> sub;
    sub = _messages.stream.listen((msg) {
      if (msg.ns == namespace && predicate(msg.json) && !completer.isCompleted) {
        sub.cancel();
        completer.complete(msg);
      }
    });
    return completer.future.timeout(timeout, onTimeout: () {
      sub.cancel();
      throw TimeoutException('Timed out waiting for Cast response on $namespace');
    });
  }

  void _send(String sourceId, String destinationId, String namespace, Map<String, dynamic> payload) {
    final sock = _socket;
    if (sock == null) return;
    final frame = encodeCastMessage(
      sourceId: sourceId,
      destinationId: destinationId,
      namespace: namespace,
      payloadUtf8: jsonEncode(payload),
    );
    sock.add(frame);
  }

  void _onBytes(Uint8List chunk) {
    _buffer.add(chunk);
    final data = _buffer.takeBytes();
    var offset = 0;
    while (offset + 4 <= data.length) {
      final bd = ByteData.sublistView(data, offset, offset + 4);
      final len = bd.getUint32(0);
      if (offset + 4 + len > data.length) break;
      final body = data.sublist(offset + 4, offset + 4 + len);
      offset += 4 + len;
      _handleFrame(body);
    }
    if (offset < data.length) {
      _buffer.add(data.sublist(offset));
    }
  }

  void _handleFrame(Uint8List body) {
    final msg = decodeCastMessage(body);
    if (msg == null || msg.payloadUtf8.isEmpty) return;
    try {
      final json = jsonDecode(msg.payloadUtf8);
      if (json is! Map<String, dynamic>) return;
      if (msg.namespace == _heartbeatNs && json['type'] == 'PING') {
        _send(_defaultSender, _platformReceiver, _heartbeatNs, {'type': 'PONG'});
        return;
      }
      if (msg.namespace == _mediaNs && json['type'] == 'MEDIA_STATUS') {
        final list = json['status'];
        if (list is List && list.isNotEmpty && list.first is Map) {
          final first = list.first as Map;
          _mediaSessionId = first['mediaSessionId'] as int? ?? _mediaSessionId;
          final ps = first['playerState']?.toString();
          if (ps != null) onPlayerStateChanged?.call(ps);
          final pos = (first['currentTime'] as num?)?.toDouble() ?? 0;
          final media = first['media'];
          final dur = media is Map ? ((media['duration'] as num?)?.toDouble() ?? 0) : 0.0;
          onPositionUpdated?.call(pos, dur);
        }
      }
      if (!_messages.isClosed) {
        _messages.add((ns: msg.namespace, json: json));
      }
    } catch (_) {}
  }
}

/// Encodes a length-prefixed CastMessage protobuf frame.
Uint8List encodeCastMessage({
  required String sourceId,
  required String destinationId,
  required String namespace,
  required String payloadUtf8,
}) {
  final body = BytesBuilder();
  _writeVarint(body, (1 << 3) | 0); // field 1: protocol_version = 0 (CASTV2_1_0)
  _writeVarint(body, 0);
  _writeString(body, 2, sourceId);
  _writeString(body, 3, destinationId);
  _writeString(body, 4, namespace);
  _writeVarint(body, (5 << 3) | 0); // field 5: payload_type = 0 (STRING)
  _writeVarint(body, 0);
  _writeString(body, 6, payloadUtf8);

  final payload = body.toBytes();
  final header = ByteData(4)..setUint32(0, payload.length);
  final out = BytesBuilder(copy: false)
    ..add(header.buffer.asUint8List())
    ..add(payload);
  return out.toBytes();
}

/// Decodes a CastMessage protobuf payload (excluding the 4-byte length prefix).
({String sourceId, String destinationId, String namespace, String payloadUtf8})? decodeCastMessage(Uint8List data) {
  var offset = 0;
  String sourceId = '';
  String destinationId = '';
  String namespace = '';
  String payloadUtf8 = '';

  while (offset < data.length) {
    final keyRes = _readVarint(data, offset);
    if (keyRes == null) return null;
    final key = keyRes.$1;
    offset = keyRes.$2;
    final field = key >> 3;
    final wireType = key & 0x7;

    if (wireType == 0) {
      final v = _readVarint(data, offset);
      if (v == null) return null;
      offset = v.$2;
    } else if (wireType == 2) {
      final lenRes = _readVarint(data, offset);
      if (lenRes == null) return null;
      final len = lenRes.$1;
      offset = lenRes.$2;
      if (offset + len > data.length) return null;
      final slice = data.sublist(offset, offset + len);
      offset += len;
      if (field == 2) sourceId = utf8.decode(slice, allowMalformed: true);
      if (field == 3) destinationId = utf8.decode(slice, allowMalformed: true);
      if (field == 4) namespace = utf8.decode(slice, allowMalformed: true);
      if (field == 6) payloadUtf8 = utf8.decode(slice, allowMalformed: true);
    } else {
      return null;
    }
  }
  return (sourceId: sourceId, destinationId: destinationId, namespace: namespace, payloadUtf8: payloadUtf8);
}

void _writeVarint(BytesBuilder out, int value) {
  var v = value;
  while (v >= 0x80) {
    out.addByte((v & 0x7F) | 0x80);
    v >>= 7;
  }
  out.addByte(v);
}

void _writeString(BytesBuilder out, int field, String value) {
  final bytes = utf8.encode(value);
  _writeVarint(out, (field << 3) | 2);
  _writeVarint(out, bytes.length);
  out.add(bytes);
}

(int, int)? _readVarint(Uint8List data, int offset) {
  var result = 0;
  var shift = 0;
  while (offset < data.length) {
    final byte = data[offset++];
    result |= (byte & 0x7F) << shift;
    if ((byte & 0x80) == 0) return (result, offset);
    shift += 7;
    if (shift >= 64) return null;
  }
  return null;
}
