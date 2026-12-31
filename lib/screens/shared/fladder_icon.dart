import 'package:material_ui/material_ui.dart';

import 'package:fladder/widgets/shared/cracker_logo.dart';

class FladderIcon extends StatelessWidget {
  final double size;
  const FladderIcon({this.size = 100, super.key});

  @override
  Widget build(BuildContext context) {
    return CrackerLogo(
      size: size,
      borderRadius: size * 0.18,
    );
  }
}

class FladderIconOutlined extends StatelessWidget {
  final double size;
  final Color? color;
  const FladderIconOutlined({this.size = 100, this.color, super.key});

  @override
  Widget build(BuildContext context) {
    return CrackerLogo(
      size: size,
      borderRadius: size * 0.18,
    );
  }
}
