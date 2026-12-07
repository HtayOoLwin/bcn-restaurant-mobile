import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Reuse the desktop presentation on sufficiently wide Android tablets.
bool usesWideRestaurantLayout(BuildContext context, {double windowsMinWidth = 900}) {
  final size = MediaQuery.sizeOf(context);
  final platform = Theme.of(context).platform;
  return platform == TargetPlatform.windows
      ? size.width >= windowsMinWidth
      : platform == TargetPlatform.android &&
          size.shortestSide >= 600 && size.width >= 800 &&
          size.width > size.height;
}

/// Smaller tablets retain the desktop navigation but use compact content.
bool usesCompactTabletLayout(BuildContext context) =>
    Theme.of(context).platform == TargetPlatform.android &&
    usesWideRestaurantLayout(context) &&
    MediaQuery.sizeOf(context).width < 1200;

class AdaptiveOrientation extends StatefulWidget {
  const AdaptiveOrientation({super.key, required this.child});

  final Widget child;

  @override
  State<AdaptiveOrientation> createState() => _AdaptiveOrientationState();
}

class _AdaptiveOrientationState extends State<AdaptiveOrientation> {
  bool? _lastWasTablet;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final isTablet = MediaQuery.sizeOf(context).shortestSide >= 600;
    if (_lastWasTablet == isTablet) return;
    _lastWasTablet = isTablet;

    SystemChrome.setPreferredOrientations(
      isTablet
          ? const [
              DeviceOrientation.landscapeLeft,
              DeviceOrientation.landscapeRight,
              DeviceOrientation.portraitUp,
            ]
          : const [DeviceOrientation.portraitUp],
    );
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
