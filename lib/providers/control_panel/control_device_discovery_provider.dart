import 'dart:developer';

import 'package:freezed_annotation/freezed_annotation.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';

import 'package:fladder/jellyfin/jellyfin_open_api.swagger.dart';

part 'control_device_discovery_provider.freezed.dart';
part 'control_device_discovery_provider.g.dart';

@Freezed(copyWith: true)
abstract class ControlDeviceDiscoveryModel with _$ControlDeviceDiscoveryModel {
  const factory ControlDeviceDiscoveryModel({
    @Default(true) bool isLoading,
    @Default([]) List<TunerHostInfo> devices,
  }) = _ControlDeviceDiscoveryModel;
}

/// Discovers Jellyfin Live TV tuner devices (`TunerHostInfo`, e.g. HDHomeRun)
/// via the Jellyfin server API. Separate from `cast_relay_provider.dart`,
/// which discovers LAN Cast/DIAL/DLNA playback receivers on the phone's Wi-Fi.
@riverpod
class ControlDeviceDiscovery extends _$ControlDeviceDiscovery {
  @override
  ControlDeviceDiscoveryModel build() => const ControlDeviceDiscoveryModel();

  Future<void> discoverDevices(Future<List<TunerHostInfo>> Function() onDiscover) async {
    state = state.copyWith(isLoading: true);

    try {
      final result = await onDiscover();
      if (!ref.mounted) return;
      state = state.copyWith(
        isLoading: false,
        devices: result,
      );
    } catch (e, stackTrace) {
      log('Failed to discover tuner devices', error: e, stackTrace: stackTrace);
      if (!ref.mounted) return;
      state = state.copyWith(
        isLoading: false,
        devices: [],
      );
    }
  }
}
