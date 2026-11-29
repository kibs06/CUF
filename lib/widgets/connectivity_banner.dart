import 'dart:async';

import 'package:flutter/material.dart';

import '../constants/app_constants.dart';
import '../services/connectivity_service.dart';

/// Non-blocking banner that appears at the top of the screen when
/// connectivity is lost mid-session. Auto-dismisses with a brief
/// "Back online" confirmation when restored.
///
/// **The sentence is temporary, the fact is not** (2026-11-29, the owner's
/// request). The full-width "No internet connection" band is the right thing for
/// the first few seconds — it is how the customer learns why taps are not
/// landing — but a page that stays covered by it while someone keeps reading is
/// a band over the product they were looking at. After [readTime] it **contracts**
/// into a 40 px spinner in the same place: one object changing shape, not one
/// object leaving and another arriving. "Back online" keeps its own two seconds
/// and then leaves.
class ConnectivityBanner extends StatefulWidget {
  final Widget child;

  const ConnectivityBanner({super.key, required this.child});

  @override
  State<ConnectivityBanner> createState() => _ConnectivityBannerState();
}

class _ConnectivityBannerState extends State<ConnectivityBanner>
    with TickerProviderStateMixin {
  /// The show/hide slide — the banner dropping in from above the edge.
  late AnimationController _controller;
  late Animation<double> _animation;

  /// The band ↔ spinner contraction, driven by [_collapsed].
  late AnimationController _collapse;
  late Animation<double> _collapseValue;

  StreamSubscription? _sub;

  /// Current banner state: null = hidden, false = offline, true = back online
  bool? _bannerState;
  Timer? _dismissTimer;

  /// True once the offline banner has had its say: the band becomes a spinner.
  bool _collapsed = false;
  Timer? _collapseTimer;

  /// How long the sentence stays before it becomes just the spinner. Five
  /// seconds is two glances: enough to read a six-word sentence twice.
  static const Duration readTime = Duration(seconds: 5);

  /// The band's own metrics, and the circle's. A 40 px circle on a 40 px band
  /// means the contraction is almost entirely horizontal — the thing loses width
  /// and its text, rather than shrinking in both directions.
  static const double _circleSize = 40;
  static const double _bandPaddingH = 16;
  static const double _bandPaddingV = 10;
  static const double _bandRadius = 12;
  static const double _glyphSize = 18;
  static const double _glyphGap = 10;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 250),
    );
    _animation = CurvedAnimation(parent: _controller, curve: Curves.easeOut);

    _collapse = AnimationController(vsync: this, duration: collapseDuration);
    _collapseValue = CurvedAnimation(
      parent: _collapse,
      curve: Curves.easeInOutCubic,
    );

    // Start listening to connectivity changes
    final service = ConnectivityService.instance;
    _sub = service.isOnlineStream.listen(_onConnectivityChanged);

    // Set initial state
    if (!service.isOnline) {
      _bannerState = false;
      _controller.value = 1.0;
      _scheduleCollapse();
    }
  }

  /// How long the band takes to become the spinner, and back.
  ///
  /// 240 ms sits inside the range where a change reads as *the same thing
  /// shrinking* rather than a disappearance and a new arrival. It is a transition
  /// and nothing else: [_collapsed] is already the truth when it starts, so the
  /// state the customer sees afterwards is correct even if a rebuild interrupts
  /// it mid-flight (flipping `_collapsed` from an animation's completion would
  /// leave the banner stuck whenever the widget rebuilt inside that window).
  static const Duration collapseDuration = Duration(milliseconds: 240);

  /// Starts (or restarts) the countdown from sentence to spinner.
  void _scheduleCollapse() {
    _collapseTimer?.cancel();
    _collapseTimer = Timer(readTime, () {
      if (!mounted) return;
      setState(() => _collapsed = true);
      _animateCollapse(true);
    });
  }

  /// Runs the contraction towards [collapsed], or jumps straight there when the
  /// device asks for reduced motion. The state ([_collapsed]) is set by the
  /// caller either way; this only moves the shape.
  void _animateCollapse(bool collapsed) {
    if (MediaQuery.of(context).disableAnimations) {
      _collapse.value = collapsed ? 1 : 0;
      return;
    }
    if (collapsed) {
      _collapse.forward();
    } else {
      _collapse.reverse();
    }
  }

  void _onConnectivityChanged(bool isOnline) {
    if (!mounted) return;

    if (!isOnline) {
      // Connection lost — show the sentence, then contract into the spinner
      _dismissTimer?.cancel();
      setState(() {
        _bannerState = false;
        _collapsed = false;
      });
      _controller.forward();
      _animateCollapse(false);
      _scheduleCollapse();
    } else {
      // Connection restored — briefly show "Back online", then dismiss
      _collapseTimer?.cancel();
      setState(() {
        _bannerState = true;
        _collapsed = false;
      });
      _controller.forward();
      // The band grows back to say it, from wherever the contraction had got to.
      _animateCollapse(false);
      _dismissTimer = Timer(const Duration(seconds: 2), () {
        if (mounted) {
          _controller.reverse().then((_) {
            if (mounted) setState(() => _bannerState = null);
          });
        }
      });
    }
  }

  @override
  void dispose() {
    _dismissTimer?.cancel();
    _collapseTimer?.cancel();
    _sub?.cancel();
    _controller.dispose();
    _collapse.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Stack(
      children: [
        widget.child,
        if (_bannerState != null)
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            child: AnimatedBuilder(
              animation: _animation,
              builder: (context, child) {
                return Transform.translate(
                  offset: Offset(0, -60 * (1 - _animation.value)),
                  child: Opacity(opacity: _animation.value, child: child),
                );
              },
              child: AnimatedBuilder(
                animation: _collapseValue,
                builder: (context, _) => _buildBanner(context),
              ),
            ),
          ),
      ],
    );
  }

  /// One pill, two shapes.
  ///
  /// ⚠️ **The contraction is a width, a radius and a padding — not two widgets
  /// swapping.** The earlier version cross-faded a band into a circle, which read
  /// as a new object arriving; this is the same amber box narrowing to 40 px while
  /// its sentence fades and its glyph becomes the spinner. The text is an
  /// `Expanded`, so it ellipsizes instead of overflowing while the box closes on
  /// it, and by the time the box is a circle there is no room left to draw any.
  Widget _buildBanner(BuildContext context) {
    final isOffline = _bannerState == false;
    final t = _collapseValue.value.clamp(0.0, 1.0);

    // The band's own width is the page minus its 16 px gutter either side.
    final fullWidth = MediaQuery.sizeOf(context).width - (_bandPaddingH * 2);
    final width = fullWidth + (_circleSize - fullWidth) * t;
    final radius = _bandRadius + ((_circleSize / 2) - _bandRadius) * t;
    final paddingH = _bandPaddingH + (11 - _bandPaddingH) * t;
    final paddingV = _bandPaddingV + (11 - _bandPaddingV) * t;

    // The sentence goes first (it is what makes the band a band), the glyph hands
    // over to the spinner in the same slot.
    final textOpacity = (1 - t * 1.6).clamp(0.0, 1.0);
    final glyphOpacity = (1 - t * 1.4).clamp(0.0, 1.0);
    final spinnerOpacity = ((t - 0.35) / 0.65).clamp(0.0, 1.0);

    return SafeArea(
      bottom: false,
      child: Align(
        alignment: Alignment.topCenter,
        child: Semantics(
          // Keyed off the state, not the animation: the label should describe
          // what the banner *is*, even if a tween is still in flight.
          label: isOffline && _collapsed
              ? 'No internet connection, retrying'
              : null,
          child: Container(
            margin: const EdgeInsets.only(top: 8),
            width: width,
            height: _circleSize,
            padding: EdgeInsets.symmetric(
              horizontal: paddingH,
              vertical: paddingV,
            ),
            decoration: BoxDecoration(
              color: isOffline
                  ? AppConstants.statusPendingColor.withValues(alpha: 0.95)
                  : AppConstants.okStockColor.withValues(alpha: 0.95),
              borderRadius: BorderRadius.circular(radius),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.15),
                  blurRadius: 8,
                  offset: const Offset(0, 2),
                ),
              ],
            ),
            child: Row(
              children: [
                SizedBox(
                  width: _glyphSize,
                  height: _glyphSize,
                  child: Stack(
                    alignment: Alignment.center,
                    children: [
                      Opacity(
                        opacity: glyphOpacity,
                        child: Icon(
                          isOffline
                              ? Icons.wifi_off_rounded
                              : Icons.check_circle_outline,
                          size: _glyphSize,
                          color: Colors.white,
                        ),
                      ),
                      if (isOffline)
                        Opacity(
                          opacity: spinnerOpacity,
                          child: const SizedBox(
                            width: _glyphSize,
                            height: _glyphSize,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: Colors.white,
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
                SizedBox(width: _glyphGap * (1 - t)),
                Expanded(
                  child: Opacity(
                    opacity: textOpacity,
                    child: Text(
                      isOffline ? 'No internet connection' : 'Back online',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppConstants.bodyStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: Colors.white,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
