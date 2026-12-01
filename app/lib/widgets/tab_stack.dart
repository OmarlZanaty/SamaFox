import 'package:flutter/widgets.dart';

/// An [IndexedStack] whose hidden tabs really stand still.
///
/// IndexedStack keeps the tabs it hides animating (`maintainAnimation`), so the
/// profile tab's video background, page frame and avatar frame played and
/// decoded under the home page for as long as the app was open. With tickers
/// off, everything that listens to [TickerMode] pauses until its tab is back.
class TabStack extends StatelessWidget {
  const TabStack({super.key, required this.index, required this.children});

  final int index;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => IndexedStack(
        index: index,
        children: [
          for (var i = 0; i < children.length; i++)
            TickerMode(enabled: i == index, child: children[i]),
        ],
      );
}
