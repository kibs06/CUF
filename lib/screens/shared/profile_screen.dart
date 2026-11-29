import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../constants/app_constants.dart';
import '../../providers/auth_provider.dart';
import '../../providers/follow_provider.dart';
import '../../providers/order_provider.dart';
import '../../utils/notification_formatters.dart';
import '../../utils/recently_viewed.dart';
import '../../widgets/active_tab.dart';
import '../../widgets/buy_again_section.dart';
import '../../widgets/recently_viewed_section.dart';
import 'following_list_dialog.dart';
import '../../services/auth_service.dart';
import '../../services/profile_service.dart';
import '../../services/store_service.dart';
import '../../providers/update_provider.dart';
import '../../widgets/seller/seller_header_badges.dart';
import '../../utils/seller_verification.dart';
import '../../widgets/sole_card.dart';
import '../../widgets/sole_status_chip.dart';
import '../../widgets/sole_switch.dart';
import '../customer/my_orders_screen.dart';
import '../customer/my_pickup_reservations_screen.dart';
import '../customer/my_reservations_screen.dart';
import '../seller/create_store_screen.dart';
import '../seller/store_profile_screen.dart';
import '../seller/gcash_payment_settings_screen.dart';
import '../seller/store_reviews_screen.dart';
import '../seller/vouchers_screen.dart';
import 'help_menu_screen.dart';
import 'whats_new_screen.dart';
import 'settings_screen.dart';
import '../auth/seller_application_flow.dart';
import '../seller/seller_business_verification_screen.dart';

class ProfileScreen extends StatefulWidget {
  final bool hideAppBar;

  /// Index of this screen inside the tab host that owns it, when it is hosted
  /// as a tab. Null (the default) means "not a tab" — a pushed route, or a
  /// host that does not publish an `ActiveTab` — and disables the re-entry
  /// rebuild entirely.
  ///
  /// It has to be passed in rather than assumed: this screen is the LAST tab of
  /// three different shells (seller 4, customer 3, admin 5), so there is no
  /// single index it could hard-code.
  final int? tabIndex;

  const ProfileScreen({super.key, this.hideAppBar = false, this.tabIndex});

  @override
  State<ProfileScreen> createState() => _ProfileScreenState();
}

class _ProfileScreenState extends State<ProfileScreen> {
  // ── Edit state ────────────────────────────────────────────────
  bool _isEditing = false;
  bool _isSaving = false;
  bool _isUploadingAvatar = false;
  String? _loadedProfileId;

  late final TextEditingController _nameController;
  late final TextEditingController _phoneController;

  // ── Seller state ──────────────────────────────────────────────
  Future<Map<String, dynamic>?>? _sellerStoreFuture;
  Map<String, dynamic>? _sellerStore;
  bool _isTogglingStore = false;

  /// Tier 2 business-verification status ('none' | 'pending' | 'verified'
  /// | 'rejected'), resolved per profile from seller_business_docs.
  /// Refreshed on tab re-entry (TTL) and when returning from the Tier 2
  /// screen, so the pill never shows a stale pre-submit status.
  Future<String>? _businessVerificationFuture;

  /// Last resolved Tier 2 status ('none' | 'pending' | 'verified' |
  /// 'rejected'). Kept as state, not only inside the FutureBuilder, because
  /// two places read it: the header's Verified Seller badge, and the settings
  /// card, which hides the Business Verification row once verified.
  String _bizStatus = AppConstants.bizStatusNone;
  DateTime? _businessFetchedAt;

  /// The permit's last valid day, for the verified seller's reminder row.
  /// Null means "not recorded" — the badge does not depend on it, but the
  /// seller is asked for it because an unrecorded permit cannot be watched.
  DateTime? _permitValidUntil;

  /// Tracks when the customer's orders were last requested so the
  /// "My Orders" panel and "Buy Again" strip refresh on tab re-entry
  /// without hammering the DB on every build.
  DateTime? _ordersLastRequestedAt;

  // ── Recently viewed (customers) ────────────────────────────────
  List<Map<String, dynamic>> _recentlyViewed = [];
  bool _loadingRecentlyViewed = false;
  DateTime? _recentlyViewedLoadedAt;

  /// Last tab index this screen saw on screen. See [didChangeDependencies].
  int? _lastActiveTab;

  @override
  void initState() {
    super.initState();
    _nameController = TextEditingController();
    _phoneController = TextEditingController();
    _loadRecentlyViewed();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Re-entry rebuild.
    //
    // The TTL blocks in [build] below are written on the assumption that
    // re-entering the Profile tab re-runs build. That assumption does not hold
    // on its own: the shell keeps this page mounted, and the widget instance it
    // passes down is unchanged, so `Element.updateChild` short-circuits and
    // build never runs again — leaving those checks (Tier 2 status pill, the
    // My Orders badges, recently-viewed) dead for the rest of the session.
    //
    // [ActiveTab] changes value on every switch, so this override runs on a
    // genuine re-entry. Marking the element dirty is all that is needed: build
    // then evaluates the TTLs exactly as written, and each one still decides
    // for itself whether it is stale enough to refresh.
    //
    // Only a switch TO this tab counts. Every kept-alive page is a dependent of
    // [ActiveTab], so this runs on switches between the other tabs too — and
    // rebuilding (let alone refreshing) for a page the user is not looking at
    // would turn an unrelated tab tap into background network traffic.
    final active = ActiveTab.of(context);
    if (active == null || active == _lastActiveTab) return;
    _lastActiveTab = active;
    if (widget.tabIndex == null || active != widget.tabIndex) return;
    setState(() {});
  }

  Future<void> _loadRecentlyViewed() async {
    if (_loadingRecentlyViewed) return;
    _loadingRecentlyViewed = true;
    final items = await RecentlyViewedService.instance.load();
    _loadingRecentlyViewed = false;
    _recentlyViewedLoadedAt = DateTime.now();
    if (mounted) {
      setState(() => _recentlyViewed = items);
    }
  }

  Future<void> _loadMyOrders() async {
    await context.read<OrderProvider>().loadMyOrders();
  }

  @override
  void dispose() {
    _nameController.dispose();
    _phoneController.dispose();
    super.dispose();
  }

  // ── Sync controllers when auth profile changes ────────────────
  void _syncControllers(AuthProvider auth) {
    final profileId = auth.profile?['id']?.toString();
    if (_loadedProfileId == profileId) return;

    _loadedProfileId = profileId;
    _nameController.text = auth.displayName;
    _phoneController.text = auth.displayPhone;

    if (auth.userRole == AppConstants.roleSeller) {
      _sellerStoreFuture = StoreService.instance.getMyStore().then((store) {
        if (mounted) {
          setState(() => _sellerStore = store);
        }
        return store;
      });
      // profileId is non-null here: if the profile were missing, the
      // `_loadedProfileId == profileId` guard above would have returned.
      _businessVerificationFuture = _loadBusinessStatus(profileId!);
      _businessFetchedAt = DateTime.now();
    } else {
      _sellerStoreFuture = null;
      _businessVerificationFuture = null;
      _bizStatus = AppConstants.bizStatusNone;
      _businessFetchedAt = null;
      _permitValidUntil = null;
    }
  }

  /// Fetches the seller's Tier 2 row and caches the status in [_bizStatus].
  ///
  /// On failure it keeps the previous status rather than inventing one: a
  /// network blip must never hide the Business Verification row (which would
  /// strand a rejected seller) or claim a badge the admin never granted.
  Future<String> _loadBusinessStatus(String profileId) async {
    try {
      final row = await AuthService.instance.fetchBusinessVerification(
        profileId,
      );
      final status =
          row?['verification_status']?.toString() ?? AppConstants.bizStatusNone;
      final permitUntil = DateTime.tryParse(
        row?['permit_valid_until']?.toString() ?? '',
      );
      if (mounted) {
        setState(() {
          _bizStatus = status;
          _permitValidUntil = permitUntil;
        });
      } else {
        _bizStatus = status;
        _permitValidUntil = permitUntil;
      }
      return status;
    } catch (e) {
      debugPrint('[ProfileScreen] business status failed: $e');
      return _bizStatus;
    }
  }

  /// Re-fetches the Tier 2 status pill. Called post-frame (so setState is
  /// safe) when the tab is re-entered after a TTL, or when the seller
  /// returns from the SellerBusinessVerificationScreen.
  void _refreshBusinessStatus() {
    final profileId = context.read<AuthProvider>().profile?['id']?.toString();
    if (profileId == null) return;
    _businessVerificationFuture = _loadBusinessStatus(profileId);
    _businessFetchedAt = DateTime.now();
    if (mounted) setState(() {});
  }

  // ── Store Open/Closed toggle ─────────────────────────────────
  Future<void> _toggleStoreOpen() async {
    if (_sellerStore == null || _isTogglingStore) return;
    final storeId = _sellerStore!['id']?.toString();
    if (storeId == null) return;

    final currentOpen = _sellerStore!['is_open'] ?? true;
    final newOpen = !currentOpen;

    setState(() => _isTogglingStore = true);

    try {
      await StoreService.instance.toggleStoreOpen(storeId, newOpen);
      if (mounted) {
        setState(() {
          _sellerStore!['is_open'] = newOpen;
          _isTogglingStore = false;
        });
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              newOpen ? 'Store is now open' : 'Store is now closed',
            ),
            backgroundColor: AppConstants.success,
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        setState(() => _isTogglingStore = false);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'Error: ${e.toString().replaceAll('Exception: ', '')}',
            ),
            backgroundColor: AppConstants.error,
          ),
        );
      }
    }
  }

  // ── Edit toggle ───────────────────────────────────────────────
  void _toggleEdit(AuthProvider auth) {
    setState(() {
      if (_isEditing) {
        // Cancel: revert to current values
        _nameController.text = auth.displayName;
        _phoneController.text = auth.displayPhone;
      }
      _isEditing = !_isEditing;
    });
  }

  // ── Save profile ──────────────────────────────────────────────
  Future<void> _handleSave(AuthProvider auth) async {
    setState(() => _isSaving = true);
    final success = await auth.updateProfile(
      fullName: _nameController.text.trim(),
      phone: _phoneController.text.trim().isEmpty
          ? null
          : _phoneController.text.trim(),
    );

    if (!mounted) return;
    setState(() => _isSaving = false);

    if (_isEditing) {
      setState(() => _isEditing = false);
    }

    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          success
              ? 'Profile updated'
              : auth.errorMessage ?? 'Failed to update profile.',
        ),
        backgroundColor: success ? AppConstants.success : AppConstants.error,
      ),
    );
  }

  // ── Avatar upload ─────────────────────────────────────────────
  Future<void> _uploadAvatar(AuthProvider auth) async {
    final userId = auth.currentUser?['id']?.toString();
    if (userId == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Please log in again before updating your photo.'),
          backgroundColor: AppConstants.error,
        ),
      );
      return;
    }

    try {
      final picked = await ProfileService.instance.pickAvatarImage();
      if (picked == null) return;

      setState(() => _isUploadingAvatar = true);
      final avatarUrl = await ProfileService.instance.uploadAvatar(
        userId: userId,
        filePath: picked.path,
      );
      final success = await auth.updateProfile(
        fullName: _nameController.text.trim().isEmpty
            ? auth.displayName
            : _nameController.text.trim(),
        phone: _phoneController.text.trim().isEmpty
            ? null
            : _phoneController.text.trim(),
        newAvatarUrl: avatarUrl,
      );

      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            success
                ? 'Profile photo updated'
                : auth.errorMessage ?? 'Unable to update profile photo.',
          ),
          backgroundColor: success ? AppConstants.success : AppConstants.error,
        ),
      );
    } catch (e) {
      debugPrint('[ProfileScreen] Avatar upload failed: $e');
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Photo upload failed — please try again.'),
          backgroundColor: AppConstants.error,
        ),
      );
    } finally {
      if (mounted) setState(() => _isUploadingAvatar = false);
    }
  }

  // ════════════════════════════════════════════════════════════════
  // BUILD
  // ════════════════════════════════════════════════════════════════
  @override
  Widget build(BuildContext context) {
    final auth = context.watch<AuthProvider>();
    _syncControllers(auth);

    // Keep the Tier 2 status pill fresh when the seller tab is re-entered
    // (the screen lives in an IndexedStack, so re-entry re-runs build but
    // not _syncControllers).
    if (auth.userRole == AppConstants.roleSeller &&
        sellerTrustIsStale(_businessFetchedAt, DateTime.now())) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _refreshBusinessStatus();
      });
    }

    // Refresh recently viewed when the profile tab is re-entered (same
    // IndexedStack constraint — initState runs once, so re-entry re-runs
    // build; a TTL keeps the strip fresh without reloading every frame).
    if (auth.userRole == AppConstants.roleCustomer &&
        (_recentlyViewedLoadedAt == null ||
            DateTime.now().difference(_recentlyViewedLoadedAt!) >
                const Duration(seconds: 5))) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _loadRecentlyViewed();
      });
    }

    // Refresh the customer's orders on tab re-entry — powers the My Orders
    // badge counts and the Buy Again strip, so a new purchase shows up
    // without visiting the My Orders screen first.
    if (auth.userRole != AppConstants.roleSeller &&
        (_ordersLastRequestedAt == null ||
            DateTime.now().difference(_ordersLastRequestedAt!) >
                const Duration(seconds: 30))) {
      _ordersLastRequestedAt = DateTime.now();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        context.read<OrderProvider>().loadMyOrders();
      });
    }

    return Scaffold(
      backgroundColor: AppConstants.surfaceLight,
      appBar: widget.hideAppBar
          ? null
          : AppBar(
              title: Text(
                'My Profile',
                style: AppConstants.bodyStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.bold,
                  color: AppConstants.secondary,
                ),
              ),
              backgroundColor: AppConstants.surfaceLight,
              elevation: 0,
              automaticallyImplyLeading: false,
              actions: [
                IconButton(
                  // Live for every role: for a seller this is the only way to
                  // pick Light / Dark, since the profile screen itself has no
                  // appearance row. Settings hides the customer-only rows.
                  onPressed: () {
                    Navigator.of(context).push(
                      MaterialPageRoute(builder: (_) => const SettingsScreen()),
                    );
                  },
                  tooltip: 'Settings',
                  icon: Icon(
                    Icons.settings_outlined,
                    color: AppConstants.secondary,
                  ),
                ),
              ],
            ),
      body: Stack(
        children: [
          AppConstants.noiseOverlay(opacity: 0.03),
          SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 16, 20, 24),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _buildHeader(auth),
                const SizedBox(height: 8),
                _buildEditPanel(auth),
                const Divider(height: 32),
                if (auth.userRole == AppConstants.roleSeller) ...[
                  _buildSellerSection(auth),
                  const SizedBox(height: 16),
                ],
                if (auth.userRole != AppConstants.roleSeller) ...[
                  if (auth.sellerStatus == AppConstants.statusRejected) ...[
                    _buildRejectedBanner(auth),
                    const SizedBox(height: 16),
                  ],
                  _buildNotificationsPanel(),
                  const SizedBox(height: 16),
                ],
                if (auth.userRole == AppConstants.roleCustomer) ...[
                  BuyAgainSection(
                    orders: context.watch<OrderProvider>().allMyOrders,
                    onProductOpened: _loadMyOrders,
                  ),
                  const SizedBox(height: 16),
                  RecentlyViewedSection(
                    items: _recentlyViewed,
                    onProductOpened: _loadRecentlyViewed,
                  ),
                  const SizedBox(height: 16),
                ],
                _buildSettingsCard(auth),
                const SizedBox(height: 24),
                // Support and Updates section
                Text(
                  'SUPPORT & UPDATES',
                  style: AppConstants.bodyStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                    color: Colors.grey.shade500,
                    letterSpacing: 0.8,
                  ),
                ),
                const SizedBox(height: 8),
                SoleCard(
                  color: AppConstants.surfaceLight,
                  padding: EdgeInsets.zero,
                  child: Column(
                    children: [
                      _settingsRow(
                        icon: Icons.headset_mic_outlined,
                        title: 'Help & Support',
                        onTap: () {
                          Navigator.of(context).push(
                            MaterialPageRoute(
                              builder: (_) => const HelpMenuScreen(),
                            ),
                          );
                        },
                      ),
                      const Divider(height: 1, color: Color(0xFFE5E7EB)),
                      _settingsRow(
                        icon: Icons.new_releases_outlined,
                        title: "What's New",
                        subtitle:
                            context.watch<UpdateProvider>().installedVersion !=
                                null
                            ? 'v${context.watch<UpdateProvider>().installedVersion}'
                            : null,
                        showDotBadge: context
                            .watch<UpdateProvider>()
                            .hasUnviewedUpdate,
                        onTap: () {
                          Navigator.of(context).push(
                            MaterialPageRoute(
                              builder: (_) => const WhatsNewScreen(),
                            ),
                          );
                        },
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 16),
                // The page's own door into Settings. The app bar's gear stays
                // for a one-tap reach, but every other account surface here is
                // a labelled row, and the icon-only control is the one entry a
                // shopper skims past. Nothing else hangs off this card.
                SoleCard(
                  color: AppConstants.surfaceLight,
                  padding: EdgeInsets.zero,
                  child: _settingsRow(
                    icon: Icons.settings_outlined,
                    title: 'Settings',
                    onTap: () {
                      Navigator.of(context).push(
                        MaterialPageRoute(
                          builder: (_) => const SettingsScreen(),
                        ),
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  // ════════════════════════════════════════════════════════════════
  // HEADER — avatar + name + edit icon + role badge
  // ════════════════════════════════════════════════════════════════
  Widget _buildHeader(AuthProvider auth) {
    final roleColor = _roleColor(auth.userRole);

    return Column(
      children: [
        // ── Avatar with camera overlay ───────────────────────────
        Stack(
          clipBehavior: Clip.none,
          children: [
            CircleAvatar(
              radius: 44,
              backgroundColor: AppConstants.primary.withValues(alpha: 0.12),
              backgroundImage: auth.avatarUrl != null
                  ? NetworkImage(auth.avatarUrl!)
                  : null,
              child: _isUploadingAvatar
                  ? const SizedBox(
                      width: 22,
                      height: 22,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: AppConstants.primary,
                      ),
                    )
                  : auth.avatarUrl == null
                  ? Text(
                      _initials(auth.displayName),
                      style: AppConstants.headlineStyle(
                        fontSize: 28,
                        color: AppConstants.primary,
                      ),
                    )
                  : null,
            ),
            Positioned(
              right: -2,
              bottom: -2,
              child: GestureDetector(
                onTap: _isUploadingAvatar ? null : () => _uploadAvatar(auth),
                child: Container(
                  padding: const EdgeInsets.all(6),
                  decoration: BoxDecoration(
                    color: AppConstants.primary,
                    shape: BoxShape.circle,
                    border: Border.all(
                      color: AppConstants.surfaceLight,
                      width: 2.0,
                    ),
                  ),
                  child: const Icon(
                    Icons.camera_alt,
                    size: 14,
                    color: Colors.white,
                  ),
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),

        // ── Name + edit toggle icon ──────────────────────────────
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              auth.displayName,
              style: AppConstants.headlineStyle(fontSize: 22),
            ),
            const SizedBox(width: 6),
            GestureDetector(
              onTap: () => _toggleEdit(auth),
              child: Container(
                padding: const EdgeInsets.all(5),
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  border: Border.all(color: AppConstants.borderGray),
                ),
                child: Icon(
                  _isEditing ? Icons.close : Icons.edit_outlined,
                  size: 14,
                  color: AppConstants.secondary,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 4),
        Text(
          auth.displayEmail,
          style: AppConstants.bodyStyle(
            fontSize: 13,
            color: Colors.grey.shade500,
          ),
        ),
        const SizedBox(height: 10),
        SellerHeaderBadges(
          role: auth.userRole,
          roleLabel: _roleLabel(auth.userRole),
          roleColor: roleColor,
          businessStatus: _bizStatus,
        ),
        const SizedBox(height: 12),
        if (auth.userRole != AppConstants.roleSeller) _buildFollowingStat(auth),
      ],
    );
  }

  // ════════════════════════════════════════════════════════════════
  // COLLAPSIBLE EDIT PANEL
  // ════════════════════════════════════════════════════════════════
  Widget _buildEditPanel(AuthProvider auth) {
    return AnimatedSize(
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeInOut,
      child: !_isEditing
          ? const SizedBox(width: double.infinity, height: 0)
          : Container(
              width: double.infinity,
              margin: const EdgeInsets.only(top: 12),
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: AppConstants.surfaceLight,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(
                  color: AppConstants.borderGray.withValues(alpha: 0.4),
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // ── Full name ─────────────────────────────────
                  _fieldLabel('Full Name'),
                  const SizedBox(height: 6),
                  TextField(
                    controller: _nameController,
                    textInputAction: TextInputAction.next,
                    style: AppConstants.bodyStyle(fontSize: 14),
                    decoration: _inputDecoration('Enter your full name'),
                  ),
                  const SizedBox(height: 14),

                  // ── Email (locked) ────────────────────────────
                  _fieldLabel('Email'),
                  const SizedBox(height: 6),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 13,
                    ),
                    decoration: BoxDecoration(
                      color: AppConstants.borderGray.withValues(alpha: 0.25),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            auth.displayEmail,
                            style: AppConstants.bodyStyle(fontSize: 14),
                          ),
                        ),
                        Icon(
                          Icons.lock_outline,
                          size: 16,
                          color: Colors.grey.shade500,
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 14),

                  // ── Phone ─────────────────────────────────────
                  _fieldLabel('Phone Number'),
                  const SizedBox(height: 6),
                  TextField(
                    controller: _phoneController,
                    keyboardType: TextInputType.phone,
                    textInputAction: TextInputAction.done,
                    style: AppConstants.bodyStyle(fontSize: 14),
                    decoration: _inputDecoration('e.g. 09XX-XXX-XXXX'),
                  ),
                  const SizedBox(height: 16),

                  // ── Save button ───────────────────────────────
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton(
                      style: FilledButton.styleFrom(
                        backgroundColor: AppConstants.primary,
                        minimumSize: const Size.fromHeight(48),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                      onPressed: _isSaving ? null : () => _handleSave(auth),
                      child: _isSaving
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: Colors.white,
                              ),
                            )
                          : Text(
                              'Save Changes',
                              style: AppConstants.bodyStyle(
                                color: Colors.white,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                    ),
                  ),
                ],
              ),
            ),
    );
  }

  // ════════════════════════════════════════════════════════════════
  // REJECTED SELLER BANNER — surface the reason + let them re-apply
  // ════════════════════════════════════════════════════════════════
  Widget _buildRejectedBanner(AuthProvider auth) {
    final reason = auth.profile?['rejection_reason']?.toString() ?? '';

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: AppConstants.error.withValues(alpha: 0.07),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AppConstants.error.withValues(alpha: 0.3)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(
                Icons.error_outline_rounded,
                size: 20,
                color: AppConstants.error,
              ),
              const SizedBox(width: 8),
              Text(
                'Seller application not approved',
                style: AppConstants.bodyStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.bold,
                  color: AppConstants.error,
                ),
              ),
            ],
          ),
          if (reason.isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(
              reason,
              style: AppConstants.bodyStyle(
                fontSize: 12,
                color: AppConstants.secondary.withValues(alpha: 0.75),
                height: 1.4,
              ),
            ),
          ],
          const SizedBox(height: 10),
          SizedBox(
            width: double.infinity,
            height: 44,
            child: FilledButton.icon(
              onPressed: () {
                Navigator.of(context).push(
                  MaterialPageRoute(
                    builder: (_) =>
                        SellerApplicationFlow(prefillProfile: auth.profile),
                  ),
                );
              },
              icon: const Icon(Icons.refresh_rounded, size: 18),
              label: const Text('Re-apply as a seller'),
              style: FilledButton.styleFrom(
                backgroundColor: AppConstants.primary,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(10),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  // ════════════════════════════════════════════════════════════════
  // TIER 2 BUSINESS VERIFICATION STATUS PILL (async, resolved once)
  // ════════════════════════════════════════════════════════════════
  Widget _buildBusinessStatusChip() {
    return FutureBuilder<String>(
      future: _businessVerificationFuture,
      builder: (context, snapshot) {
        if (snapshot.connectionState != ConnectionState.done) {
          return const Padding(
            padding: EdgeInsets.only(right: 6),
            child: SizedBox(
              width: 16,
              height: 16,
              child: CircularProgressIndicator(
                strokeWidth: 2,
                color: AppConstants.primary,
              ),
            ),
          );
        }
        final status = snapshot.data ?? AppConstants.bizStatusNone;
        final (bg, fg, label) = switch (status) {
          AppConstants.bizStatusVerified => (
            AppConstants.success.withValues(alpha: 0.15),
            AppConstants.success,
            'Verified',
          ),
          AppConstants.bizStatusPending => (
            Colors.amber.withValues(alpha: 0.2),
            const Color(0xFFB45309),
            'Pending',
          ),
          AppConstants.bizStatusRejected => (
            AppConstants.error.withValues(alpha: 0.15),
            AppConstants.error,
            'Rejected',
          ),
          _ => (
            AppConstants.secondary.withValues(alpha: 0.08),
            AppConstants.secondary.withValues(alpha: 0.6),
            'Optional',
          ),
        };
        return Padding(
          padding: const EdgeInsets.only(right: 4),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
            decoration: BoxDecoration(
              color: bg,
              borderRadius: BorderRadius.circular(12),
            ),
            child: Text(
              label,
              style: AppConstants.monoStyle(
                fontSize: 10,
                fontWeight: FontWeight.bold,
                color: fg,
              ),
            ),
          ),
        );
      },
    );
  }

  // ════════════════════════════════════════════════════════════════
  // NOTIFICATIONS PANEL
  // ════════════════════════════════════════════════════════════════
  Widget _buildNotificationsPanel() {
    // Badge counts come from the customer's REAL orders — computed with the
    // same predicates as the My Orders tabs — so they always match the tabs
    // (previously they were unread-notification counts and drifted).
    final orderProvider = context.watch<OrderProvider>();

    // Orders are loaded once per screen lifetime by the build-level TTL
    // refresh below (keeps My Orders badge counts + the Buy Again strip
    // fresh), so this panel has no load of its own.

    final counts = orderProvider.myOrdersCounts;

    final items = <_NotifItem>[
      _NotifItem(Icons.credit_card_outlined, 'Unpaid', 'unpaid'),
      _NotifItem(Icons.inventory_2_outlined, 'Processing', 'processing'),
      _NotifItem(Icons.local_shipping_outlined, 'Shipped', 'shipped'),
      _NotifItem(Icons.chat_bubble_outline, 'Review', 'review'),
      _NotifItem(Icons.assignment_return_outlined, 'Returns', 'returns'),
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(
              'My Orders',
              style: AppConstants.bodyStyle(
                fontSize: 16,
                fontWeight: FontWeight.bold,
              ),
            ),
            TextButton(
              onPressed: () {
                Navigator.of(context).push(
                  MaterialPageRoute(builder: (_) => const MyOrdersScreen()),
                );
              },
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    'View all',
                    style: AppConstants.bodyStyle(
                      fontSize: 13,
                      color: AppConstants.primary,
                    ),
                  ),
                  const Icon(
                    Icons.chevron_right,
                    size: 16,
                    color: AppConstants.primary,
                  ),
                ],
              ),
            ),
          ],
        ),
        SoleCard(
          color: AppConstants.surfaceLight,
          padding: EdgeInsets.zero,
          margin: EdgeInsets.zero,
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: items.map((item) {
              final count = counts[item.filter] ?? 0;
              return Expanded(
                child: GestureDetector(
                  onTap: () {
                    Navigator.of(context).push(
                      MaterialPageRoute(
                        builder: (_) =>
                            MyOrdersScreen(initialFilter: item.filter),
                      ),
                    );
                  },
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 12),
                    child: Column(
                      children: [
                        Stack(
                          clipBehavior: Clip.none,
                          children: [
                            Icon(
                              item.icon,
                              size: 24,
                              color: AppConstants.primary,
                            ),
                            if (count > 0)
                              Positioned(
                                top: -8,
                                right: -10,
                                child: Container(
                                  padding: const EdgeInsets.all(4),
                                  constraints: const BoxConstraints(
                                    minWidth: 20,
                                    minHeight: 20,
                                  ),
                                  decoration: const BoxDecoration(
                                    color: AppConstants.error,
                                    shape: BoxShape.circle,
                                  ),
                                  child: Text(
                                    formatBadgeCount(count),
                                    textAlign: TextAlign.center,
                                    style: const TextStyle(
                                      color: Colors.white,
                                      fontSize: 11,
                                      height: 1.2,
                                    ),
                                  ),
                                ),
                              ),
                          ],
                        ),
                        const SizedBox(height: 6),
                        Text(
                          item.label,
                          style: AppConstants.bodyStyle(
                            fontSize: 11,
                            color: AppConstants.secondary,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              );
            }).toList(),
          ),
        ),
      ],
    );
  }

  // ════════════════════════════════════════════════════════════════
  // SETTINGS CARD
  // ════════════════════════════════════════════════════════════════
  Widget _buildSettingsCard(AuthProvider auth) {
    return SoleCard(
      color: AppConstants.surfaceLight,
      padding: EdgeInsets.zero,
      child: Column(
        children: [
          // Both reservation rows are the CUSTOMER's own record of holds THEY
          // placed: the free 24-hour pickup hold, and the bulk (reseller) hold
          // requested from a seller. A seller has no such holds — the holds on
          // a seller's own products belong to the store and are worked in the
          // seller shell's reservation queue and pickup tiles — so showing
          // these here only led a seller into an empty customer screen.
          // Gated on `roleCustomer` rather than "not a seller" so an admin does
          // not get them either; this matches how the other customer-only
          // surfaces on this screen are gated.
          if (auth.userRole == AppConstants.roleCustomer) ...[
            // Pickup holds — the free 24-hour hold a customer makes on a
            // product page. Separate row from the bulk (reseller) holds below,
            // because the two are different flows (no deposit, no approval).
            // Hidden for now with the rest of the flow (see
            // AppConstants.pickupReservationsEnabled).
            if (AppConstants.pickupReservationsEnabled) ...[
              _settingsRow(
                icon: Icons.storefront_outlined,
                title: 'My Pickup Reservations',
                subtitle: 'Free 24-hour holds waiting for you',
                onTap: () {
                  Navigator.of(context).push(
                    MaterialPageRoute(
                      builder: (_) => const MyPickupReservationsScreen(),
                    ),
                  );
                },
              ),
              const Divider(height: 1, color: Color(0xFFE5E7EB)),
            ],
            // Bulk (reseller) reservations — holds requested from product
            // pages; any customer can resell, which is why this is not gated on
            // a separate "reseller" role.
            _settingsRow(
              icon: Icons.inventory_2_outlined,
              title: 'My Reservations',
              subtitle: 'Bulk holds you requested from sellers',
              onTap: () {
                Navigator.of(context).push(
                  MaterialPageRoute(
                    builder: (_) => const MyReservationsScreen(),
                  ),
                );
              },
            ),
            const Divider(height: 1, color: Color(0xFFE5E7EB)),
          ],
          // Sellers set up their GCash static QR here (shown at POS checkout).
          if (auth.userRole == AppConstants.roleSeller) ...[
            _settingsRow(
              icon: Icons.qr_code_2,
              title: 'Payment Methods',
              subtitle: 'For in-store (POS) payments',
              onTap: () {
                Navigator.of(context).push(
                  MaterialPageRoute(
                    builder: (_) => const GcashPaymentSettingsScreen(),
                  ),
                );
              },
            ),
            const Divider(height: 1, color: Color(0xFFE5E7EB)),
            // Discount codes customers can enter at checkout.
            _settingsRow(
              icon: Icons.local_offer_outlined,
              title: 'Vouchers',
              subtitle: 'Create discount codes and see who used them',
              onTap: () {
                Navigator.of(context).push(
                  MaterialPageRoute(builder: (_) => const VouchersScreen()),
                );
              },
            ),
            // Tier 2 — business verification. Hidden once an admin has
            // verified the documents: the Verified Seller badge in the header
            // is the state, and there is nothing left to submit. `none`,
            // `pending` and `rejected` keep the row so an unverified or
            // rejected seller can still act on it.
            if (showsBusinessVerificationRow(_bizStatus)) ...[
              const Divider(height: 1, color: Color(0xFFE5E7EB)),
              _settingsRow(
                icon: Icons.business_center_outlined,
                title: 'Business Verification',
                subtitle: 'Optional: DTI, BIR COR & permits',
                trailing: _buildBusinessStatusChip(),
                onTap: () async {
                  await Navigator.of(context).push(
                    MaterialPageRoute(
                      builder: (_) => const SellerBusinessVerificationScreen(),
                    ),
                  );
                  if (mounted) _refreshBusinessStatus();
                },
              ),
            ],
            // A verified seller's badge depends on the permit behind it
            // staying current, so the expiry lives here (the verification
            // row above is hidden once verified) and its subtitle IS the
            // reminder: amber inside 30 days, red once lapsed.
            if (_bizStatus == AppConstants.bizStatusVerified) ...[
              const Divider(height: 1, color: Color(0xFFE5E7EB)),
              _settingsRow(
                icon: Icons.event_available_outlined,
                title: 'Business Permit',
                subtitle: _permitSubtitle(),
                subtitleColor: _permitSubtitleColor(),
                trailing: Icon(
                  Icons.edit_outlined,
                  size: 18,
                  color: AppConstants.borderGray,
                ),
                onTap: _editPermitExpiry,
              ),
            ],
          ],
        ],
      ),
    );
  }

  // ════════════════════════════════════════════════════════════════
  // SELLER SECTION
  // ════════════════════════════════════════════════════════════════
  Widget _buildSellerSection(AuthProvider auth) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _fieldLabel('Seller Info'),
        const SizedBox(height: 8),
        SoleCard(
          color: AppConstants.surfaceLight,
          padding: EdgeInsets.zero,
          child: FutureBuilder<Map<String, dynamic>?>(
            future: _sellerStoreFuture,
            builder: (context, snapshot) {
              final store = snapshot.data;
              final storeName = _storeName(store);
              return Column(
                children: [
                  Material(
                    color: Colors.transparent,
                    child: ListTile(
                      dense: true,
                      title: Text(
                        'Store',
                        style: AppConstants.bodyStyle(fontSize: 14),
                      ),
                      trailing: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (storeName != null) ...[
                            // Open/Closed pill
                            Builder(
                              builder: (context) {
                                final isOpen =
                                    _sellerStore?['is_open'] ??
                                    store?['is_open'] ??
                                    true;
                                return AnimatedContainer(
                                  duration: const Duration(milliseconds: 300),
                                  curve: Curves.easeInOut,
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 8,
                                    vertical: 3,
                                  ),
                                  decoration: BoxDecoration(
                                    color: isOpen
                                        ? AppConstants.success.withValues(
                                            alpha: 0.12,
                                          )
                                        : AppConstants.error.withValues(
                                            alpha: 0.12,
                                          ),
                                    borderRadius: BorderRadius.circular(12),
                                  ),
                                  child: AnimatedDefaultTextStyle(
                                    duration: const Duration(milliseconds: 300),
                                    style: AppConstants.bodyStyle(
                                      fontSize: 11,
                                      fontWeight: FontWeight.w600,
                                      color: isOpen
                                          ? AppConstants.success
                                          : AppConstants.error,
                                    ),
                                    child: Text(isOpen ? 'Open' : 'Closed'),
                                  ),
                                );
                              },
                            ),
                            const SizedBox(width: 8),
                            // Open/Closed toggle
                            SizedBox(
                              height: 24,
                              child: Switch(
                                value:
                                    _sellerStore?['is_open'] ??
                                    store?['is_open'] ??
                                    true,
                                onChanged: _isTogglingStore
                                    ? null
                                    : (_) => _toggleStoreOpen(),
                                activeThumbColor: SoleSwitch.thumbColor,
                                inactiveTrackColor: SoleSwitch.offColor,
                                inactiveThumbColor: SoleSwitch.thumbColor,
                                materialTapTargetSize:
                                    MaterialTapTargetSize.shrinkWrap,
                              ),
                            ),
                            const SizedBox(width: 4),
                          ],
                          if (storeName == null)
                            Text(
                              'No store linked',
                              style: AppConstants.bodyStyle(
                                fontSize: 13,
                                color: AppConstants.error,
                              ),
                            ),
                        ],
                      ),
                      onTap: () {
                        if (store != null) {
                          Navigator.of(context).push(
                            MaterialPageRoute(
                              builder: (_) => StoreProfileScreen(store: store),
                            ),
                          );
                        } else {
                          Navigator.of(context).push(
                            MaterialPageRoute(
                              builder: (_) => const CreateStoreScreen(),
                            ),
                          );
                        }
                      },
                    ),
                  ),
                  const Divider(height: 1, color: Color(0xFFE5E7EB)),
                  Material(
                    color: Colors.transparent,
                    child: ListTile(
                      dense: true,
                      title: Text(
                        'Seller Status',
                        style: AppConstants.bodyStyle(fontSize: 14),
                      ),
                      trailing: SoleStatusChip(status: auth.sellerStatus),
                    ),
                  ),
                  const Divider(height: 1, color: Color(0xFFE5E7EB)),
                  Material(
                    color: Colors.transparent,
                    child: ListTile(
                      dense: true,
                      title: Text(
                        'Member Since',
                        style: AppConstants.bodyStyle(fontSize: 14),
                      ),
                      trailing: Text(
                        _formatMemberSince(auth.profile?['created_at']),
                        style: AppConstants.bodyStyle(
                          fontSize: 13,
                          color: Colors.grey.shade600,
                        ),
                      ),
                    ),
                  ),
                  if (store != null) ...[
                    const Divider(height: 1, color: Color(0xFFE5E7EB)),
                    Material(
                      color: Colors.transparent,
                      child: ListTile(
                        dense: true,
                        title: Text(
                          'Customer Reviews',
                          style: AppConstants.bodyStyle(fontSize: 14),
                        ),
                        trailing: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Builder(
                              builder: (context) {
                                final rating = (store['rating'] as num?)
                                    ?.toDouble();
                                final count =
                                    (store['review_count'] as num?)?.toInt() ??
                                    0;
                                final label = rating != null && count > 0
                                    ? '${rating.toStringAsFixed(1)} ★ ($count)'
                                    : count > 0
                                    ? '($count)'
                                    : 'View';
                                return Text(
                                  label,
                                  style: AppConstants.bodyStyle(
                                    fontSize: 13,
                                    fontWeight: FontWeight.w600,
                                    color: AppConstants.primary,
                                  ),
                                );
                              },
                            ),
                            const SizedBox(width: 2),
                            Icon(
                              Icons.chevron_right,
                              size: 18,
                              color: AppConstants.secondary.withValues(
                                alpha: 0.4,
                              ),
                            ),
                          ],
                        ),
                        onTap: () {
                          final storeId = store['id']?.toString();
                          if (storeId == null || storeId.isEmpty) return;
                          Navigator.of(context).push(
                            MaterialPageRoute(
                              builder: (_) =>
                                  SellerReviewsScreen(storeId: storeId),
                            ),
                          );
                        },
                      ),
                    ),
                  ],
                ],
              );
            },
          ),
        ),
      ],
    );
  }

  // ════════════════════════════════════════════════════════════════
  // HELPERS
  // ════════════════════════════════════════════════════════════════
  // ════════════════════════════════════════════════════════════════
  // FOLLOWING STAT (lightweight inline style)
  // ════════════════════════════════════════════════════════════════
  Widget _buildFollowingStat(AuthProvider auth) {
    final followProvider = context.watch<FollowProvider>();
    final count = followProvider.followingCount;
    final isLoaded = followProvider.isLoaded;

    return Semantics(
      label: isLoaded
          ? 'Following, $count, opens list of followed stores'
          : 'Loading following count',
      button: true,
      child: GestureDetector(
        onTap: () {
          showDialog(
            context: context,
            builder: (_) => const FollowingListDialog(),
          );
        },
        behavior: HitTestBehavior.opaque,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
          child: isLoaded
              ? Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    // Shop/storefront icon
                    Icon(
                      Icons.storefront_outlined,
                      size: 18,
                      color: AppConstants.primary,
                    ),
                    const SizedBox(width: 6),
                    // Count (bold) + label (regular)
                    Text(
                      '$count ',
                      style: AppConstants.bodyStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.bold,
                        color: AppConstants.secondary,
                      ),
                    ),
                    Text(
                      'Following',
                      style: AppConstants.bodyStyle(
                        fontSize: 15,
                        color: AppConstants.secondary,
                      ),
                    ),
                    const SizedBox(width: 4),
                    // Chevron
                    Icon(
                      Icons.chevron_right,
                      size: 18,
                      color: AppConstants.secondary.withValues(alpha: 0.4),
                    ),
                  ],
                )
              : const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: AppConstants.primary,
                  ),
                ),
        ),
      ),
    );
  }

  String _initials(String fullName) {
    final parts = fullName
        .trim()
        .split(RegExp(r'\s+'))
        .where((part) => part.isNotEmpty)
        .toList();
    if (parts.isEmpty) return '?';
    if (parts.length == 1) return parts.first[0].toUpperCase();
    return '${parts.first[0]}${parts.last[0]}'.toUpperCase();
  }

  String _roleLabel(String role) {
    switch (role) {
      case AppConstants.roleSeller:
        return 'Seller';
      case AppConstants.roleAdmin:
        return 'Admin';
      default:
        return 'Customer';
    }
  }

  Color _roleColor(String role) {
    switch (role) {
      case AppConstants.roleSeller:
        return AppConstants.accent;
      case AppConstants.roleAdmin:
        return AppConstants.error;
      default:
        return AppConstants.statusPendingColor;
    }
  }

  String? _storeName(Map<String, dynamic>? store) {
    if (store == null) return null;
    return store['name']?.toString();
  }

  String _formatMemberSince(dynamic value) {
    final date = value is DateTime
        ? value
        : DateTime.tryParse(value?.toString() ?? '');
    if (date == null) return 'Unknown';
    const months = [
      'Jan',
      'Feb',
      'Mar',
      'Apr',
      'May',
      'Jun',
      'Jul',
      'Aug',
      'Sep',
      'Oct',
      'Nov',
      'Dec',
    ];
    return '${months[date.month - 1]} ${date.year}';
  }

  // ── Business-permit expiry (verified sellers) ──────────────────

  static const List<String> _monthsShort = [
    'Jan',
    'Feb',
    'Mar',
    'Apr',
    'May',
    'Jun',
    'Jul',
    'Aug',
    'Sep',
    'Oct',
    'Nov',
    'Dec',
  ];

  String _permitDateLabel(DateTime date) =>
      '${date.day} ${_monthsShort[date.month - 1]} ${date.year}';

  /// Whole days from today to [until], negative once it has passed.
  int _daysUntil(DateTime until) {
    final today = DateTime.now();
    return DateTime(
      until.year,
      until.month,
      until.day,
    ).difference(DateTime(today.year, today.month, today.day)).inDays;
  }

  /// The reminder in words. A missing date is an ask, not an error: the
  /// badge is live either way, but a permit nobody dates cannot be watched.
  String _permitSubtitle() {
    final until = _permitValidUntil;
    if (until == null) return "Not recorded — add the permit's expiry date";
    final days = _daysUntil(until);
    final label = _permitDateLabel(until);
    if (days < 0) {
      final lapsed = -days;
      return 'Expired $label ($lapsed day${lapsed == 1 ? '' : 's'} ago) — renew it';
    }
    if (days == 0) return 'Expires today ($label) — renew it';
    return 'Expires $label — in $days day${days == 1 ? '' : 's'}';
  }

  Color? _permitSubtitleColor() {
    final until = _permitValidUntil;
    if (until == null) return null;
    final days = _daysUntil(until);
    if (days < 0) return AppConstants.error;
    if (days <= 30) return const Color(0xFFB45309); // amber-700
    return null;
  }

  /// Records when the permit lapses. A date inside the window posts the
  /// bell notice immediately rather than waiting for the next launch.
  Future<void> _editPermitExpiry() async {
    final today = DateTime.now();
    final picked = await showDatePicker(
      context: context,
      initialDate:
          _permitValidUntil ?? DateTime(today.year + 1, today.month, today.day),
      firstDate: DateTime(today.year - 5),
      lastDate: DateTime(today.year + 10, 12, 31),
      helpText: 'Business permit valid until',
    );
    if (picked == null || !mounted) return;

    try {
      await AuthService.instance.setPermitValidUntil(picked);
      if (!mounted) return;
      setState(() => _permitValidUntil = picked);
      await AuthService.instance.remindPermitExpiry();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Permit expiry set to ${_permitDateLabel(picked)}'),
          backgroundColor: AppConstants.success,
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Could not save the permit date: $e'),
          backgroundColor: AppConstants.error,
        ),
      );
    }
  }

  Widget _settingsRow({
    required IconData icon,
    required String title,
    required VoidCallback onTap,
    String? subtitle,
    Color? subtitleColor,
    bool showDotBadge = false,
    Widget? trailing,
  }) {
    return Material(
      color: Colors.transparent,
      child: ListTile(
        dense: subtitle == null,
        leading: Icon(icon, color: AppConstants.primary, size: 22),
        title: Row(
          children: [
            Flexible(
              child: Text(title, style: AppConstants.bodyStyle(fontSize: 14)),
            ),
            // Unviewed-update indicator dot (e.g. a newer What's New entry).
            if (showDotBadge) ...[
              const SizedBox(width: 6),
              Container(
                width: 8,
                height: 8,
                decoration: const BoxDecoration(
                  color: AppConstants.error,
                  shape: BoxShape.circle,
                ),
              ),
            ],
          ],
        ),
        subtitle: subtitle == null
            ? null
            : Text(
                subtitle,
                style: AppConstants.bodyStyle(
                  fontSize: 12,
                  color:
                      subtitleColor ??
                      AppConstants.secondary.withValues(alpha: 0.5),
                ),
              ),
        trailing:
            trailing ??
            Icon(Icons.chevron_right, color: AppConstants.borderGray),
        onTap: onTap,
      ),
    );
  }

  Widget _fieldLabel(String label) {
    return Text(
      label.toUpperCase(),
      style: AppConstants.bodyStyle(
        fontSize: 11,
        fontWeight: FontWeight.w600,
        color: Colors.grey.shade500,
        letterSpacing: 0.8,
      ),
    );
  }

  InputDecoration _inputDecoration(String hint) {
    return InputDecoration(
      hintText: hint,
      hintStyle: AppConstants.bodyStyle(
        fontSize: 14,
        color: Colors.grey.shade400,
      ),
      filled: true,
      fillColor: AppConstants.surfaceLight,
      contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide(color: Colors.grey.shade200),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide(color: Colors.grey.shade200),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: const BorderSide(color: AppConstants.primary),
      ),
    );
  }
}

// ══════════════════════════════════════════════════════════════════
// Private helpers
// ══════════════════════════════════════════════════════════════════
class _NotifItem {
  final IconData icon;
  final String label;
  final String filter;
  const _NotifItem(this.icon, this.label, this.filter);
}
