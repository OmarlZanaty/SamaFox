import 'package:flutter/material.dart';
import '../../services/socket_service.dart';
import 'room_top_supporters.dart';

/// The row under the room header. Client 17/11 and 21/11 (22:19): the two top
/// supporters sit full size in the empty space under the close button (the
/// left side in Arabic), and the passing game-win bar may cover them.
///
/// The height never changes, so the mics do not move when supporters arrive or
/// a win passes.
class RoomSupportersSlot extends StatelessWidget {
  const RoomSupportersSlot({
    super.key,
    required this.supporters,
    required this.onTapSupporter,
    required this.winStrip,
  });

  static const double height = 54;

  final List<RoomParticipant> supporters;
  final ValueChanged<RoomParticipant> onTapSupporter;
  final Widget winStrip;

  @override
  Widget build(BuildContext context) => SizedBox(
        height: height,
        width: double.infinity,
        child: Stack(
          children: [
            if (supporters.isNotEmpty)
              // "end" is the side the header's close button is on.
              Align(
                key: const ValueKey('room-top-supporters'),
                alignment: AlignmentDirectional.centerEnd,
                child: Padding(
                  padding: const EdgeInsetsDirectional.only(end: 12),
                  child: RoomTopSupporters(
                    items: supporters,
                    onTap: onTapSupporter,
                  ),
                ),
              ),
            Align(key: const ValueKey('room-win-slot'), child: winStrip),
          ],
        ),
      );
}
