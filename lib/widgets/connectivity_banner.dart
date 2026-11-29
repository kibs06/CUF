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
/// a band over the product they were looking at. After [readTime] it collapses to
/// a small spinner in the same corner: still true, still visible, and no longer
/// in the way. "Back online" keeps its own two seconds and then leaves.
class ConnectivityBanner extends StatefulWidget {
  final Widget child;

  const ConnectivityBanner({super.key, required this.child});

  @override
  State<ConnectivityBanner> createState() => _ConnectivityBannerState();
}

class _ConnectivityBannerState extends State<ConnectivityBanner>
    with SingleTickerProviderStateMixin {
  late AnimationController _controller;
  late Animation<double> _animation;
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

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 250),
    );
    _animation = CurvedAnimation(parent: _controller, curve: Curves.easeOut);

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

  /// Starts (or restarts) the countdown from sentence to spinner.
  void _scheduleCollapse() {
    _collapseTimer?.cancel();
    _collapseTimer = Timer(readTime, () {
      if (mounted) setState(() => _collapsed = true);
    });
  }

  void _onConnectivityChanged(bool isOnline) {
    if (!mounted) return;

    if (!isOnline) {
      // Connection lost — show the sentence, then collapse to the spinner
      _dismissTimer?.cancel();
      setState(() {
        _bannerState = false;
        _collapsed = false;
      });
      _controller.forward();
      _scheduleCollapse();
    } else {
      // Connection restored — briefly show "Back online", then dismiss
      _collapseTimer?.cancel();
      setState(() {
        _bannerState = true;
        _collapsed = false;
      });
      _controller.forward();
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
    super.dispose();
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

  @override
  Widget build(BuildContext context) {
    // Motion is decoration here, so a phone that asks for less of it gets the
    // end state with no tween at all.
    final reduceMotion = MediaQuery.of(context).disableAnimations;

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
              child: AnimatedSwitcher(
                duration: reduceMotion ? Duration.zero : collapseDuration,
                switchInCurve: Curves.easeOutCubic,
                switchOutCurve: Curves.easeInCubic,
                // Top-centre for both children: the band is full width and the
                // spinner is a 40 px circle in the middle of it, so the swap is
                // "this message, smaller" rather than a slide across the page.
                layoutBuilder: (current, previous) => Stack(
                  alignment: Alignment.topCenter,
                  children: [...previous, ?current],
                ),
                // Fade plus a small scale: the eye follows the shrink without
                // the band animating its width and height (a layout animation,
                // and the jank this avoids).
                transitionBuilder: (child, animation) => FadeTransition(
                  opacity: animation,
                  child: ScaleTransition(
                    scale: Tween<double>(
                      begin: 0.92,
                      end: 1,
                    ).animate(animation),
                    child: child,
                  ),
                ),
                child: _buildBanner(),
              ),
            ),
          ),
      ],
    );
  }

  Widget _buildBanner() {
    final isOffline = _bannerState == false;
    if (isOffline && _collapsed) return _buildOfflineSpinner();

    return SafeArea(
      // Keyed by state as well as shape: without a distinct key the switcher
      // cannot tell the band and the circle apart (both are `SafeArea`s), and it
      // would swap them with no transition at all. It also gives "No internet
      // connection" → "Back online" its own crossfade.
      key: ValueKey<String>('connectivity-band-$isOffline'),
      bottom: false,
      child: Container(
        margin: const EdgeInsets.fromLTRB(16, 8, 16, 0),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
        decoration: BoxDecoration(
          color: isOffline
              ? AppConstants.statusPendingColor.withValues(alpha: 0.95)
              : AppConstants.okStockColor.withValues(alpha: 0.95),
          borderRadius: BorderRadius.circular(12),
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
            Icon(
              isOffline ? Icons.wifi_off_rounded : Icons.check_circle_outline,
              size: 18,
              color: Colors.white,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                isOffline ? 'No internet connection' : 'Back online',
                style: AppConstants.bodyStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: Colors.white,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// What the offline state looks like after [readTime]: the same pending
  /// amber, centred where the band's sentence was, as a 40 px circle instead of
  /// a band across the page.
  ///
  /// The spinner is the whole message — "still trying" — so the text is gone
  /// rather than truncated, and the label survives for screen readers.
  Widget _buildOfflineSpinner() {
    return SafeArea(
      key: const ValueKey<String>('connectivity-spinner'),
      bottom: false,
      child: Align(
        alignment: Alignment.topCenter,
        child: Semantics(
          label: 'No internet connection, retrying',
          child: Container(
            margin: const EdgeInsets.only(top: 8),
            width: 40,
            height: 40,
            padding: const EdgeInsets.all(11),
            decoration: BoxDecoration(
              color: AppConstants.statusPendingColor.withValues(alpha: 0.95),
              shape: BoxShape.circle,
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.15),
                  blurRadius: 8,
                  offset: const Offset(0, 2),
                ),
              ],
            ),
            child: const CircularProgressIndicator(
              strokeWidth: 2,
              color: Colors.white,
            ),
          ),
        ),
      ),
    );
  }
}
