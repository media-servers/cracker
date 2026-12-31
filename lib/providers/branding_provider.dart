import 'dart:io';
import 'dart:ui' as ui;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/legacy.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'package:fladder/providers/shared_provider.dart';

const String kRelayHostnameKey = 'cracker_relay_hostname';
const String kLauncherIconPresetKey = 'cracker_launcher_icon_preset';
const String kCustomLogoPathKey = 'cracker_custom_logo_path';
const String kUseLogoColorsKey = 'cracker_use_logo_colors';

enum LauncherIconPreset {
  classic('Classic Gradient', 'Amber to coral vertical gradient'),
  amoled('Midnight AMOLED', 'Dark slate with neon amber rim'),
  sunset('Coral Sunset', 'Pink to warm orange gradient'),
  monochrome('Monochrome Minimal', 'High-contrast white & charcoal');

  const LauncherIconPreset(this.label, this.description);
  final String label;
  final String description;
}

/// Sanitizes user input into a valid DNS label (RFC 1123):
/// lowercase, `a-z`, `0-9`, `-`, max 63 chars, no leading/trailing `-`.
String sanitizeRelayHostname(String raw) {
  var s = raw.trim().toLowerCase();
  if (s.endsWith('.local')) {
    s = s.substring(0, s.length - '.local'.length);
  }
  s = s.replaceAll(RegExp(r'[^a-z0-9-]'), '-');
  s = s.replaceAll(RegExp(r'-{2,}'), '-');
  s = s.replaceAll(RegExp(r'^-+|-+$'), '');
  if (s.length > 63) {
    s = s.substring(0, 63).replaceAll(RegExp(r'-+$'), '');
  }
  return s.isEmpty ? 'cracker' : s;
}

class BrandingState {
  final String relayHostname;
  final LauncherIconPreset iconPreset;
  final String? customLogoPath;
  final String? monochromePreviewPath;
  final bool useLogoColors;
  final ColorScheme? logoLightScheme;
  final ColorScheme? logoDarkScheme;
  final bool processingLogo;

  const BrandingState({
    this.relayHostname = 'cracker',
    this.iconPreset = LauncherIconPreset.classic,
    this.customLogoPath,
    this.monochromePreviewPath,
    this.useLogoColors = true,
    this.logoLightScheme,
    this.logoDarkScheme,
    this.processingLogo = false,
  });

  BrandingState copyWith({
    String? relayHostname,
    LauncherIconPreset? iconPreset,
    String? customLogoPath,
    bool clearCustomLogo = false,
    String? monochromePreviewPath,
    bool? useLogoColors,
    ColorScheme? logoLightScheme,
    ColorScheme? logoDarkScheme,
    bool clearSchemes = false,
    bool? processingLogo,
  }) {
    return BrandingState(
      relayHostname: relayHostname ?? this.relayHostname,
      iconPreset: iconPreset ?? this.iconPreset,
      customLogoPath: clearCustomLogo ? null : (customLogoPath ?? this.customLogoPath),
      monochromePreviewPath: clearCustomLogo ? null : (monochromePreviewPath ?? this.monochromePreviewPath),
      useLogoColors: useLogoColors ?? this.useLogoColors,
      logoLightScheme: clearSchemes ? null : (logoLightScheme ?? this.logoLightScheme),
      logoDarkScheme: clearSchemes ? null : (logoDarkScheme ?? this.logoDarkScheme),
      processingLogo: processingLogo ?? this.processingLogo,
    );
  }
}

final brandingProvider = StateNotifierProvider<BrandingNotifier, BrandingState>((ref) {
  return BrandingNotifier(ref);
});

class BrandingNotifier extends StateNotifier<BrandingState> {
  BrandingNotifier(this.ref) : super(const BrandingState()) {
    _load();
  }

  final Ref ref;
  static const MethodChannel _channel = MethodChannel('com.cheesy.cracker/cast_discovery');

  void _load() {
    final prefs = ref.read(sharedPreferencesProvider);
    final rawHost = prefs.getString(kRelayHostnameKey) ?? 'cracker';
    final presetName = prefs.getString(kLauncherIconPresetKey) ?? LauncherIconPreset.classic.name;
    final preset = LauncherIconPreset.values.where((e) => e.name == presetName).firstOrNull ??
        LauncherIconPreset.classic;
    final logoPath = prefs.getString(kCustomLogoPathKey);
    final useLogoColors = prefs.getBool(kUseLogoColorsKey) ?? true;

    String? validLogo;
    String? monoPath;
    if (!kIsWeb && logoPath != null && File(logoPath).existsSync()) {
      validLogo = logoPath;
      final candidateMono = p.join(p.dirname(logoPath), 'custom_logo_mono.png');
      if (File(candidateMono).existsSync()) {
        monoPath = candidateMono;
      }
    }

    state = state.copyWith(
      relayHostname: sanitizeRelayHostname(rawHost),
      iconPreset: preset,
      customLogoPath: validLogo,
      monochromePreviewPath: monoPath,
      useLogoColors: useLogoColors,
    );

    if (validLogo != null) {
      _extractColorSchemes(validLogo);
    }
  }

  Future<void> setRelayHostname(String raw) async {
    final sanitized = sanitizeRelayHostname(raw);
    state = state.copyWith(relayHostname: sanitized);
    await ref.read(sharedPreferencesProvider).setString(kRelayHostnameKey, sanitized);
  }

  Future<void> setLauncherIconPreset(LauncherIconPreset preset) async {
    state = state.copyWith(iconPreset: preset);
    await ref.read(sharedPreferencesProvider).setString(kLauncherIconPresetKey, preset.name);
    if (!kIsWeb && (Platform.isAndroid || Platform.isIOS)) {
      try {
        await _channel.invokeMethod('setLauncherIconPreset', {'preset': preset.name});
      } catch (e) {
        debugPrint('Failed to switch launcher icon preset: $e');
      }
    }
  }

  Future<void> setUseLogoColors(bool value) async {
    state = state.copyWith(useLogoColors: value);
    await ref.read(sharedPreferencesProvider).setBool(kUseLogoColorsKey, value);
  }

  Future<bool> pickAndApplyCustomLogo() async {
    if (kIsWeb) return false;
    final result = await FilePicker.pickFiles(
      type: FileType.image,
    );
    final pickedPath = result.singleOrNull?.path;
    if (pickedPath == null || pickedPath.isEmpty) return false;

    state = state.copyWith(processingLogo: true);
    try {
      final docsDir = await getApplicationDocumentsDirectory();
      final ext = p.extension(pickedPath).toLowerCase();
      final safeExt = const {'.png', '.jpg', '.jpeg', '.webp'}.contains(ext) ? ext : '.png';
      final destPath = p.join(docsDir.path, 'custom_logo$safeExt');

      // Remove any previous custom_logo.* with a different extension
      for (final oldExt in const ['.png', '.jpg', '.jpeg', '.webp']) {
        final f = File(p.join(docsDir.path, 'custom_logo$oldExt'));
        if (f.existsSync() && f.path != destPath) {
          await f.delete();
        }
      }

      final bytes = await File(pickedPath).readAsBytes();
      await File(destPath).writeAsBytes(bytes, flush: true);

      final monoPath = p.join(docsDir.path, 'custom_logo_mono.png');
      await _generateMonochromePreview(bytes, monoPath);

      await ref.read(sharedPreferencesProvider).setString(kCustomLogoPathKey, destPath);
      state = state.copyWith(
        customLogoPath: destPath,
        monochromePreviewPath: File(monoPath).existsSync() ? monoPath : null,
        processingLogo: false,
      );
      await _extractColorSchemes(destPath);
      return true;
    } catch (e) {
      debugPrint('Failed to apply custom logo: $e');
      state = state.copyWith(processingLogo: false);
      return false;
    }
  }

  Future<void> resetCustomLogo() async {
    final oldPath = state.customLogoPath;
    final oldMono = state.monochromePreviewPath;
    await ref.read(sharedPreferencesProvider).remove(kCustomLogoPathKey);
    state = state.copyWith(
      clearCustomLogo: true,
      clearSchemes: true,
      processingLogo: false,
    );
    if (!kIsWeb) {
      for (final path in [oldPath, oldMono]) {
        if (path != null) {
          try {
            final f = File(path);
            if (f.existsSync()) await f.delete();
          } catch (_) {}
        }
      }
    }
  }

  Future<void> _extractColorSchemes(String imagePath) async {
    try {
      final provider = FileImage(File(imagePath));
      await provider.evict();
      final light = await ColorScheme.fromImageProvider(
        provider: provider,
        brightness: Brightness.light,
      );
      final dark = await ColorScheme.fromImageProvider(
        provider: provider,
        brightness: Brightness.dark,
      );
      if (!mounted) return;
      state = state.copyWith(logoLightScheme: light, logoDarkScheme: dark);
    } catch (e) {
      debugPrint('Failed to extract Material You colors from logo: $e');
    }
  }

  /// Generates a clean single-tone white silhouette PNG for Material You monochrome previews.
  Future<void> _generateMonochromePreview(Uint8List sourceBytes, String outPath) async {
    try {
      final codec = await ui.instantiateImageCodec(
        sourceBytes,
        targetWidth: 128,
        targetHeight: 128,
      );
      final frame = await codec.getNextFrame();
      final img = frame.image;
      final raw = await img.toByteData(format: ui.ImageByteFormat.rawRgba);
      if (raw == null) return;

      final pixels = raw.buffer.asUint8List();
      final out = Uint8List(pixels.length);

      // Check if image has meaningful transparency; if opaque, threshold luminance.
      var hasAlphaCutout = false;
      for (var i = 3; i < pixels.length; i += 4) {
        if (pixels[i] < 220) {
          hasAlphaCutout = true;
          break;
        }
      }

      for (var i = 0; i < pixels.length; i += 4) {
        final r = pixels[i];
        final g = pixels[i + 1];
        final b = pixels[i + 2];
        final a = pixels[i + 3];
        final lum = (0.299 * r + 0.587 * g + 0.114 * b).round();
        final outAlpha = hasAlphaCutout ? a : (lum > 40 ? 255 : 0);
        out[i] = 255;
        out[i + 1] = 255;
        out[i + 2] = 255;
        out[i + 3] = outAlpha;
      }

      final recorder = ui.PictureRecorder();
      final canvas = ui.Canvas(recorder);
      final completer = ui.ImmutableBuffer.fromUint8List(out);
      final buffer = await completer;
      final descriptor = ui.ImageDescriptor.raw(
        buffer,
        width: img.width,
        height: img.height,
        pixelFormat: ui.PixelFormat.rgba8888,
      );
      final monoCodec = await descriptor.instantiateCodec();
      final monoFrame = await monoCodec.getNextFrame();
      canvas.drawImage(monoFrame.image, ui.Offset.zero, ui.Paint());
      final picture = recorder.endRecording();
      final rendered = await picture.toImage(img.width, img.height);
      final pngBytes = await rendered.toByteData(format: ui.ImageByteFormat.png);
      if (pngBytes != null) {
        await File(outPath).writeAsBytes(pngBytes.buffer.asUint8List(), flush: true);
      }
    } catch (e) {
      debugPrint('Monochrome preview generation failed: $e');
    }
  }
}
