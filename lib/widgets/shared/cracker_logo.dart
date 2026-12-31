import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'package:fladder/providers/branding_provider.dart';

class CrackerLogo extends ConsumerWidget {
  const CrackerLogo({
    super.key,
    this.size = 32,
    this.borderRadius = 8,
  });

  final double size;
  final double borderRadius;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final customPath = ref.watch(brandingProvider.select((s) => s.customLogoPath));
    final hasCustom = !kIsWeb && customPath != null && File(customPath).existsSync();

    return ClipRRect(
      borderRadius: BorderRadius.circular(borderRadius),
      child: hasCustom
          ? Image.file(
              File(customPath),
              width: size,
              height: size,
              fit: BoxFit.cover,
            )
          : Image.asset(
              'icons/cracker_icon.png',
              width: size,
              height: size,
              fit: BoxFit.cover,
            ),
    );
  }
}
