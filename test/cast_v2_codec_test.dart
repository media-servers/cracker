import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:fladder/providers/cast/cast_v2_client.dart';

void main() {
  test('CastV2 protobuf encoder/decoder round-trips cleanly', () {
    final payload = jsonEncode({'type': 'LOAD', 'requestId': 42, 'autoplay': true});
    final frame = encodeCastMessage(
      sourceId: 'sender-0',
      destinationId: 'receiver-0',
      namespace: 'urn:x-cast:com.google.cast.media',
      payloadUtf8: payload,
    );

    expect(frame.length, greaterThan(4));
    final length = ByteData.sublistView(frame, 0, 4).getUint32(0);
    expect(length, frame.length - 4);

    final decoded = decodeCastMessage(frame.sublist(4));
    expect(decoded, isNotNull);
    expect(decoded!.sourceId, 'sender-0');
    expect(decoded.destinationId, 'receiver-0');
    expect(decoded.namespace, 'urn:x-cast:com.google.cast.media');
    expect(jsonDecode(decoded.payloadUtf8), equals({'type': 'LOAD', 'requestId': 42, 'autoplay': true}));
  });
}
