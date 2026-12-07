import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

// Use the display rather than the current app window to identify tablets.
// Some Android tablets report fewer than 600 logical pixels at default density.
bool isRestaurantTablet(Size displaySize) => displaySize.shortestSide >= 540;

Size _logicalDisplaySize(BuildContext context) {
  final display = View.of(context).display;
  return display.size / display.devicePixelRatio;
}

/// Reuse the desktop presentation on sufficiently wide Android tablets.
bool usesWideRestaurantLayout(BuildContext context, {double windowsMinWidth = 900}) {
  final size = MediaQuery.sizeOf(context);
  final platform = Theme.of(context).platform;
  return platform == TargetPlatform.windows
      ? size.width >= windowsMinWidth
      : platform == TargetPlatform.android &&
          isRestaurantTablet(_logicalDisplaySize(context)) && size.width >= 720 &&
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
    if (Theme.of(context).platform != TargetPlatform.android) return;
    final displaySize = _logicalDisplaySize(context);
    final isTablet = isRestaurantTablet(displaySize);
    if (_lastWasTablet == isTablet) return;
    _lastWasTablet = isTablet;
    if (kDebugMode) {
      debugPrint('RESTAURANT_LAYOUT display=$displaySize tablet=$isTablet window=${MediaQuery.sizeOf(context)}');
    }

    SystemChrome.setPreferredOrientations(
      isTablet
          ? const [
              DeviceOrientation.landscapeLeft,
              DeviceOrientation.landscapeRight,
            ]
          : const [DeviceOrientation.portraitUp],
    );
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
