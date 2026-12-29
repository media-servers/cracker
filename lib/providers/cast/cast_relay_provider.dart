import 'package:fladder/casting/cast_engine_provider.dart';
import 'package:fladder/casting/models/cast_models.dart';
import 'package:fladder/casting/protocols/dlna_av_transport.dart';

export 'package:fladder/casting/cast_engine_provider.dart';
export 'package:fladder/casting/models/cast_models.dart';
export 'package:fladder/casting/protocols/dlna_av_transport.dart';

final castRelayProvider = castEngineProvider;
typedef CastRelayNotifier = CastEngineNotifier;
typedef CastRelayState = CastEngineState;
typedef CastReceiver = CastDevice;
typedef CastReceiverKind = CastProtocol;
typedef DlnaClient = DlnaAvTransportClient;
