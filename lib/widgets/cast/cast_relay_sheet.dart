import 'package:material_ui/material_ui.dart';

import 'package:fladder/casting/widgets/cast_sheet.dart';
import 'package:fladder/models/item_base_model.dart';

Future<void> showCastRelaySheet(
  BuildContext context, {
  ItemBaseModel? item,
  String? itemId,
  String? upstreamUrl,
}) {
  return showGo2TvCastSheet(
    context,
    item: item,
    itemId: itemId,
    upstreamUrl: upstreamUrl,
  );
}
