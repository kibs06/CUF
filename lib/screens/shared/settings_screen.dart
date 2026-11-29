import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../constants/app_constants.dart';
import '../../providers/auth_provider.dart';
import '../../providers/theme_provider.dart';
import '../../providers/update_provider.dart';
import '../../services/supabase_service.dart';
import '../../utils/customer_profile_fields.dart';
import '../../utils/dev_mode.dart';
import '../../widgets/auth/dev_mode_swipe_detector.dart';
import '../../widgets/auth/dismiss_on_signin.dart';
import '../../widgets/auth/require_sign_in.dart';
import '../auth/account_entry_screen.dart';
import '../customer/address_book_screen.dart';
import '../customer/size_your_foot_screen.dart';
import 'account_security_screen.dart';
import 'account_switcher_screen.dart';
import 'app_logs_screen.dart';
import 'help_menu_screen.dart';
import 'terms_privacy_screen.dart';
import 'whats_new_screen.dart';
import 'about_cufmai_screen.dart';

/// One row in the appearance sheet.
class _AppearanceOption {
  const _AppearanceOption({
    required this.mode,
    required this.icon,
    required this.title,
    required this.description,
  });

  final ThemeMode mode;
  final IconData icon;
  final String title;
  final String description;
}

class SettingsScreen extends StatelessWidget {
  const SettingsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final auth = context.watch<AuthProvider>();
    final updateProvider = context.watch<UpdateProvider>();
    final installedVersion = updateProvider.installedVersion;

    return Scaffold(
      backgroundColor: AppConstants.surfaceLight,
      appBar: AppBar(
        title: Text(
          'Settings',
          style: AppConstants.bodyStyle(
            fontSize: 18,
            fontWeight: FontWeight.bold,
            color: AppConstants.secondary,
          ),
        ),
        backgroundColor: AppConstants.surfaceLight,
        elevation: 0,
        leading: IconButton(
          icon: const Icon(Icons.arrow_back_ios, size: 20),
          onPressed: () => Navigator.of(context).pop(),
        ),
      ),
      // Swipe 2 up, 2 down, 2 right, 2 left anywhere on this screen to switch
      // developer mode on or off, the same code as the account screen.
      body: DevModeSwipeDetector(
        child: SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const SizedBox(height: 8),

            // ── Account Section ──────────────────────────────────
            // Shown to a guest too (2026-11-29). This screen is where someone
            // goes to find out what settings the app has at all, and dropping a
            // whole section made it look as though there was nothing to manage.
            // Every row in it does belong to an account, so the logic lives in
            // the tap: [_openAccountScreen] asks for an account first and only
            // opens the screen once there is one. Rows that would write
            // something (a foot size, an address) are exactly the rows that must
            // not work silently for a guest — they are the ones gated. Theme,
            // Legal and Support need no session and open straight away.
            _sectionHeader('Account'),
            _buildSection([
              _settingsRow(
                context: context,
                icon: Icons.security_outlined,
                title: 'Account & Security',
                subtitle: auth.isAuthenticated
                    ? null
                    : 'Sign in to manage your account',
                onTap: () => _openAccountScreen(
                  context,
                  const AccountSecurityScreen(),
                  reason:
                      'Account & Security is about your account — sign in and '
                      'this screen opens on it.',
                ),
              ),
              // Customer-only: a seller has no foot profile and no delivery
              // address book, so both rows would only drop them into empty
              // customer screens. Gated on `roleCustomer` rather than "not a
              // seller", so an admin does not inherit them either — the same
              // convention the profile screen's rows use. A guest has no role
              // at all and is browsing as a customer, so the rows are shown and
              // the tap asks for the account.
              //
              // This screen is reachable from the seller profile's settings
              // icon (it is the only way a seller picks Light/Dark), which is
              // why the gate lives here rather than on the entry point.
              if (!auth.isAuthenticated ||
                  auth.userRole == AppConstants.roleCustomer) ...[
                // ONE entry for the foot size. The AR scan (Foot Size 2.0) and
                // manual entry are swipable panels inside, so the two paths
                // cannot drift apart in the menu. The subtitle names the current
                // value and where it came from, so the customer can see what the
                // app believes before changing it; a guest is told what signing
                // in would do with it instead.
                _settingsRow(
                  context: context,
                  icon: Icons.straighten_outlined,
                  title: 'Size Your Foot',
                  subtitle: auth.isAuthenticated
                      ? footProfileSummary(auth.profile)
                      : 'Measure now · sign in to save',
                  // Open to everyone (2026-11-29): measuring a foot needs no
                  // account, and a guest deciding whether to sign up is exactly
                  // who benefits from seeing it work. The saves inside ask for
                  // the account — `_ManualSizePanel._save` and the scan's results
                  // screens — so nothing is stored without a session.
                  onTap: () {
                    Navigator.of(context).push(
                      MaterialPageRoute(
                        builder: (_) => const SizeYourFootScreen(),
                      ),
                    );
                  },
                ),
                _settingsRow(
                  context: context,
                  icon: Icons.location_on_outlined,
                  title: 'My Addresses',
                  subtitle: auth.isAuthenticated
                      ? null
                      : 'Sign in to save addresses',
                  onTap: () => _openAccountScreen(
                    context,
                    const AddressBookScreen(),
                    reason:
                        'Delivery addresses belong to your account — sign in '
                        'and they are ready at checkout.',
                  ),
                ),
              ],
              // Nothing to switch without a session, so this row stays behind
              // sign-in rather than prompting for one: it is not a way to get
              // an account, it is a way to move between two.
              if (auth.isAuthenticated)
                _settingsRow(
                  context: context,
                  icon: Icons.swap_horiz,
                  title: 'Switch Account',
                  onTap: () => _openSwitchAccount(context),
                ),
            ]),
            const SizedBox(height: 16),

            // ── Appearance Section ───────────────────────────────
            _sectionHeader('Appearance'),
            _buildSection([
              _settingsRow(
                context: context,
                icon: Icons.brightness_6_outlined,
                title: 'Theme',
                subtitle: _appearanceSubtitle(context),
                onTap: () => _showAppearanceSheet(context),
              ),
            ]),
            const SizedBox(height: 16),

            // ── Legal Section ────────────────────────────────────
            _sectionHeader('Legal'),
            _buildSection([
              _settingsRow(
                context: context,
                icon: Icons.info_outline,
                title: 'About CUFMAI',
                onTap: () {
                  Navigator.of(context).push(
                    MaterialPageRoute(
                      builder: (_) => const AboutCufmaiScreen(),
                    ),
                  );
                },
              ),
              _settingsRow(
                context: context,
                icon: Icons.description_outlined,
                title: 'Terms & Privacy',
                onTap: () {
                  Navigator.of(context).push(
                    MaterialPageRoute(
                      builder: (_) => TermsPrivacyScreen(
                        policy: auth.userRole == AppConstants.roleSeller
                            ? CUFMAITermsPolicy.seller
                            : (auth.userRole == AppConstants.roleAdmin
                                ? CUFMAITermsPolicy.all
                                : CUFMAITermsPolicy.customer),
                      ),
                    ),
                  );
                },
              ),
              _settingsRow(
                context: context,
                icon: Icons.new_releases_outlined,
                title: "What's New",
                subtitle: installedVersion != null ? 'v$installedVersion' : null,
                showDotBadge: updateProvider.hasUnviewedUpdate,
                onTap: () {
                  Navigator.of(context).push(
                    MaterialPageRoute(
                      builder: (_) => const WhatsNewScreen(),
                    ),
                  );
                },
              ),
            ]),
            const SizedBox(height: 16),

            // ── Support Section ──────────────────────────────────
            _sectionHeader('Support'),
            _buildSection([
              _settingsRow(
                context: context,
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
              // A guest has no account to delete; the call behind this
              // row is scoped to the signed-in user.
              if (auth.isAuthenticated)
                _settingsRow(
                  context: context,
                  icon: Icons.delete_outline,
                  title: 'Request Account Deletion',
                  onTap: () => _confirmAccountDeletion(context, auth),
                ),
            ]),
            const SizedBox(height: 16),

            // ── Developer Section (dev mode only) ────────────────
            // ⚠️ **This row must not exist for a customer.** `DevMode` is the
            // app's UI-only developer scaffolding — unlocked by the swipe code on
            // the "Create your account" screen — and it is already marked for
            // removal before release (`docs/AI/DEV_MODE_ARCHITECTURE.md`, which
            // carries this row on its checklist). The screen behind it shows the
            // app's own `nav_diag.log`: operational words, not customer copy.
            //
            // It is here because the phone this was written for (the owner's P30
            // Pro) will never have adb: a fault has to be readable and handable
            // over from inside the app, and the previous route — a bug icon inside
            // Foot Sizing, with nothing to read it with — was reachable only by
            // someone who already knew it was there.
            ValueListenableBuilder<bool>(
              valueListenable: DevMode.instance.enabledListenable,
              builder: (context, devModeOn, _) {
                if (!devModeOn) return const SizedBox.shrink();
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _sectionHeader('Developer'),
                    _buildSection([
                      _settingsRow(
                        context: context,
                        icon: Icons.receipt_long_outlined,
                        title: 'App logs',
                        subtitle: 'What this app recorded — read it, or send it',
                        onTap: () {
                          Navigator.of(context).push(
                            MaterialPageRoute(
                              builder: (_) => const AppLogsScreen(),
                            ),
                          );
                        },
                      ),
                    ]),
                    const SizedBox(height: 16),
                  ],
                );
              },
            ),
            const SizedBox(height: 16),

            // ── Logout Button ────────────────────────────────────
            if (auth.isAuthenticated) ...[
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 20),
                child: OutlinedButton.icon(
                  icon: const Icon(Icons.logout, color: AppConstants.error),
                  label: Text(
                    'Log Out',
                    style: AppConstants.bodyStyle(color: AppConstants.error),
                  ),
                  style: OutlinedButton.styleFrom(
                    side: BorderSide(color: AppConstants.error.withValues(alpha: 0.4)),
                    minimumSize: const Size.fromHeight(48),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                  ),
                  onPressed: () => _confirmLogout(context, auth),
                ),
              ),
            ],
            const SizedBox(height: 16),
            // Version info
            Center(
              child: Text(
                installedVersion != null ? 'CUFMAI v$installedVersion' : '',
                style: AppConstants.bodyStyle(
                  fontSize: 12,
                  color: Colors.grey.shade400,
                ),
              ),
            ),
            const SizedBox(height: 24),
          ],
        ),
      ),
      ),
    );
  }

  /// Opens a screen that belongs to an account, asking for the account first.
  ///
  /// [requireSignIn] is a no-op when a session already exists, so signed-in and
  /// guest taps take the same path — there is no second, unguarded call site to
  /// forget when a new account row is added. The navigator is captured before
  /// the prompt because the form the gate pushes sits above this route, and the
  /// screen is only pushed once the shopper actually has an account.
  Future<void> _openAccountScreen(
    BuildContext context,
    Widget screen, {
    required String reason,
  }) async {
    final navigator = Navigator.of(context);
    final route = MaterialPageRoute<void>(builder: (_) => screen);

    if (!await requireSignIn(context, reason: reason)) return;
    if (!navigator.mounted) return;
    await navigator.push(route);
  }

  // ── Appearance ───────────────────────────────────────────────
  /// The chosen mode, plus what it resolves to right now. "System · Dark" is
  /// deliberately explicit: it tells the user the app is following the device
  /// *and* what that currently means, which a bare "System" does not.
  String _appearanceSubtitle(BuildContext context) {
    final mode = context.watch<ThemeProvider>().mode;
    if (mode == ThemeMode.system) {
      final isDark = MediaQuery.platformBrightnessOf(context) ==
          Brightness.dark;
      return 'System · ${isDark ? 'Dark' : 'Light'} (device)';
    }
    return ThemeProvider.label(mode);
  }

  /// System / Light / Dark picker. A sheet rather than an inline switch: the
  /// three-way choice is the whole point (an on/off switch would silently
  /// stop following the device), and it matches the home screen's sort sheet.
  Future<void> _showAppearanceSheet(BuildContext context) async {
    final provider = context.read<ThemeProvider>();

    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: AppConstants.surfaceLight,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (sheetContext) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const SizedBox(height: 16),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: Text(
                'Appearance',
                style: AppConstants.bodyStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
            const SizedBox(height: 4),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: Text(
                'Dark mode can follow your device or be pinned.',
                style: AppConstants.bodyStyle(
                  fontSize: 12,
                  color: AppConstants.secondary.withValues(alpha: 0.6),
                ),
              ),
            ),
            const SizedBox(height: 8),
            for (final option in _appearanceOptions)
              _appearanceOption(
                sheetContext,
                option,
                selected: provider.mode == option.mode,
                onTap: () {
                  provider.setMode(option.mode);
                  Navigator.of(sheetContext).pop();
                },
              ),
            const SizedBox(height: 12),
          ],
        ),
      ),
    );
  }

  static const List<_AppearanceOption> _appearanceOptions = [
    _AppearanceOption(
      mode: ThemeMode.system,
      icon: Icons.brightness_auto_outlined,
      title: 'System',
      description: 'Match your device setting',
    ),
    _AppearanceOption(
      mode: ThemeMode.light,
      icon: Icons.light_mode_outlined,
      title: 'Light',
      description: 'Always the light theme',
    ),
    _AppearanceOption(
      mode: ThemeMode.dark,
      icon: Icons.dark_mode_outlined,
      title: 'Dark',
      description: 'Always the dark theme',
    ),
  ];

  Widget _appearanceOption(
    BuildContext context,
    _AppearanceOption option, {
    required bool selected,
    required VoidCallback onTap,
  }) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
          child: Row(
            children: [
              Icon(option.icon, size: 22, color: AppConstants.primary),
              const SizedBox(width: 16),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      option.title,
                      style: AppConstants.bodyStyle(
                        fontSize: 15,
                        fontWeight:
                            selected ? FontWeight.bold : FontWeight.normal,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      option.description,
                      style: AppConstants.bodyStyle(
                        fontSize: 12,
                        color: AppConstants.secondary.withValues(alpha: 0.5),
                      ),
                    ),
                  ],
                ),
              ),
              if (selected)
                const Icon(Icons.check, color: AppConstants.primary, size: 20),
            ],
          ),
        ),
      ),
    );
  }

  // ── Section header with background ───────────────────────────
  Widget _sectionHeader(String title) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(20, 10, 20, 10),
      color: AppConstants.sellerCardBg,
      child: Text(
        title,
        style: AppConstants.bodyStyle(
          fontSize: 13,
          color: Colors.grey.shade500,
        ),
      ),
    );
  }

  // ── Section card (flat, no rounded corners) ──────────────────
  Widget _buildSection(List<Widget> children) {
    return Container(
      color: AppConstants.surfaceLight,
      child: Column(children: children),
    );
  }

  // ── Settings row ─────────────────────────────────────────────
  Widget _settingsRow({
    required BuildContext context,
    required IconData icon,
    required String title,
    required VoidCallback onTap,
    String? subtitle,
    bool showDotBadge = false,
    Widget? trailing,
  }) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
          child: Row(
            children: [
              Icon(icon, color: AppConstants.primary, size: 22),
              const SizedBox(width: 16),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            title,
                            style: AppConstants.bodyStyle(fontSize: 15),
                          ),
                        ),
                        // Unviewed-update indicator dot (e.g. a newer What's
                        // New entry).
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
                    if (subtitle != null) ...[
                      const SizedBox(height: 2),
                      Text(
                        subtitle,
                        style: AppConstants.bodyStyle(
                          fontSize: 12,
                          color: AppConstants.secondary.withValues(alpha: 0.5),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              trailing ??
                  Icon(Icons.chevron_right, color: AppConstants.borderGray, size: 20),
            ],
          ),
        ),
      ),
    );
  }

  // ── Logout confirm ───────────────────────────────────────────
  Future<void> _confirmLogout(BuildContext context, AuthProvider auth) async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Log Out'),
        content: const Text('Are you sure you want to log out?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text(
              'Log Out',
              style: TextStyle(color: AppConstants.error),
            ),
          ),
        ],
      ),
    );

    if (confirm == true) {
      await auth.logout();
      // Pop all routes back to root so AuthGate can show the login screen.
      if (context.mounted) {
        Navigator.of(context).popUntil((route) => route.isFirst);
      }
    }
  }

  // ── Account deletion confirm ──────────────────────────────────
  Future<void> _confirmAccountDeletion(BuildContext context, AuthProvider auth) async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Request Account Deletion'),
        content: const Text(
          'Are you sure you want to request account deletion?\n\n'
          'This will permanently remove all your data including:\n'
          '• Profile information\n'
          '• Orders and purchase history\n'
          '• Saved addresses\n'
          '• Foot sizing data\n\n'
          'This action cannot be undone.\n'
          'Please contact support if you need assistance.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text(
              'Request Deletion',
              style: TextStyle(color: AppConstants.error),
            ),
          ),
        ],
      ),
    );

    if (confirm == true) {
      if (!context.mounted) return;

      // Show loading indicator
      showDialog(
        context: context,
        barrierDismissible: false,
        builder: (_) => const Center(child: CircularProgressIndicator()),
      );

      try {
        final result = await SupabaseService.instance.requestAccountDeletion();
        if (!context.mounted) return;
        Navigator.of(context).pop(); // dismiss loading

        final success = result['success'] == true;
        final message = result['message'] as String? ?? 'Something went wrong';

        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(message),
            backgroundColor: success ? null : AppConstants.error,
            duration: const Duration(seconds: 4),
          ),
        );
      } catch (e) {
        if (!context.mounted) return;
        Navigator.of(context).pop(); // dismiss loading
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Error: $e'),
            backgroundColor: AppConstants.error,
          ),
        );
      }
    }
  }

  // ── Switch Account ───────────────────────────────────────────
  Future<void> _openSwitchAccount(BuildContext context) async {
    final result = await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => const AccountSwitcherScreen(),
      ),
    );

    // If 'add_account' was returned, navigate to login. The screen is wrapped
    // so it dismisses itself on the new sign-in: it is pushed ABOVE AuthGate,
    // so the gate's root swap (which is what routes a fresh login to a shell)
    // happens underneath it — without this the user signs in as the second
    // account and stays on the form. The current account is NOT signed out
    // here: `logout()` drops it from the multi-account store, which is the
    // opposite of what "add account" means.
    //
    // The second hand-off matters here for the same reason: a login that the
    // gate parks behind its new-device OTP (or a recovery session) withdraws
    // its own session, so nothing fires the sign-in dismissal — without the
    // gate-takeover wrapper the code screen would render invisibly below this
    // form and the login would look like it did nothing.
    if (result == 'add_account' && context.mounted) {
      await Navigator.of(context).push(
        MaterialPageRoute(
          builder: (_) => const PopsWhenGateTakesOver(
            child: DismissOnSignIn(child: AccountEntryScreen()),
          ),
        ),
      );
    }
  }
}
