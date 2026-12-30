import 'package:material_ui/material_ui.dart';

import '../../../entities/mail_account/mail_account.dart';
import '../../../entities/session/session.dart';
import '../../../entities/system/system.dart';
import '../../../entities/telegram/telegram.dart';
import '../../../entities/user_settings/user_settings.dart';
import '../../../features/link_telegram/link_telegram.dart';
import '../../../shared/i18n/l10n.dart';
import '../../../shared/theme/app_tokens.dart';
import '../../../shared/ui/dialogs.dart';
import '../../../shared/ui/layout_primitives.dart';
import '../model/settings_controller.dart';
import 'automation_sections.dart';
import 'general_sections.dart';
import 'security_sections.dart';
import 'settings_fields.dart';
import 'system_sections.dart';

/// Настройки. Каждая правка сразу уходит на сервер.
class SettingsPage extends StatefulWidget {
  const SettingsPage({
    super.key,
    required this.settingsRepository,
    required this.auth,
    required this.system,
    required this.telegram,
    required this.login,
    required this.settings,
    required this.accounts,
    required this.isActive,
    required this.onSettingsChanged,
    required this.onOpenAccounts,
    required this.onOpenOnboarding,
    required this.onSignOut,
    required this.onSignOutEverywhere,
  });

  final SettingsRepository settingsRepository;
  final AuthRepository auth;
  final SystemRepository system;
  final TelegramRepository telegram;
  final String login;
  final UserSettings settings;
  final List<MailAccount> accounts;
  final bool isActive;
  final void Function(UserSettings settings) onSettingsChanged;
  final VoidCallback onOpenAccounts;
  final VoidCallback onOpenOnboarding;
  final VoidCallback onSignOut;
  final VoidCallback onSignOutEverywhere;

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  late final _controller = SettingsController(
    settings: widget.settingsRepository,
    auth: widget.auth,
    system: widget.system,
    current: () => widget.settings,
    onSettingsChanged: (settings) => widget.onSettingsChanged(settings),
    onNotice: _notify,
  );
  late final _telegram = TelegramLinkController(
    widget.telegram,
    onNotice: _notify,
  );
  late final _fields = SettingsFields(widget.settings);

  final _telegramKey = GlobalKey();
  final _aiKey = GlobalKey();
  final _notificationsKey = GlobalKey();
  final _securityKey = GlobalKey();

  S get _s => S.fromLanguage(widget.settings.language);

  void _notify(Phrase notice) {
    if (mounted) showToast(context, notice.of(_s));
  }

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() => Future.wait([_controller.load(), _telegram.load()]);

  @override
  void didUpdateWidget(covariant SettingsPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!oldWidget.isActive && widget.isActive) _load();
    if (oldWidget.settings.version != widget.settings.version) {
      _fields.follow(oldWidget.settings, widget.settings);
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    _telegram.dispose();
    _fields.dispose();
    super.dispose();
  }

  void _scrollTo(GlobalKey section) {
    final target = section.currentContext;
    if (target == null) return;
    Scrollable.ensureVisible(
      target,
      duration: const Duration(milliseconds: 250),
      curve: Curves.easeOutCubic,
    );
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: Text(_s.navSettings),
      actions: [
        IconButton(
          tooltip: _s.refresh,
          icon: const Icon(Icons.refresh),
          onPressed: _load,
        ),
        const SizedBox(width: 4),
      ],
    ),
    body: CenteredContent(
      child: RefreshIndicator(
        onRefresh: _load,
        child: ListenableBuilder(
          listenable: _controller,
          builder: (context, _) => ListView(
            padding: AppSpacing.pagePadding(context, bottom: 40),
            children: [
              _shortcuts(),
              if (_controller.loadError != null)
                InlineAlert(
                  message: _controller.loadError!.of(_s),
                  actionLabel: _s.retry,
                  onAction: _load,
                ),
              if (_controller.error != null)
                InlineAlert(message: _controller.error!),
              ..._sections(),
            ].expand((w) => [w, const SizedBox(height: 12)]).toList(),
          ),
        ),
      ),
    ),
  );

  Widget _shortcuts() {
    Widget chip(IconData icon, String label, GlobalKey section) => ActionChip(
      avatar: Icon(icon, size: 15),
      label: Text(label),
      onPressed: () => _scrollTo(section),
    );
    return Wrap(
      spacing: 6,
      runSpacing: 6,
      children: [
        chip(Icons.send_outlined, 'Telegram', _telegramKey),
        chip(Icons.auto_awesome, _s.t('ИИ', 'AI'), _aiKey),
        chip(
          Icons.notifications_outlined,
          _s.t('Уведомления', 'Notifications'),
          _notificationsKey,
        ),
        chip(
          Icons.shield_outlined,
          _s.t('Безопасность', 'Security'),
          _securityKey,
        ),
      ],
    );
  }

  List<Widget> _sections() {
    final s = _s;
    final controller = _controller;
    final settings = widget.settings;
    return [
      ProfileSection(
        s: s,
        controller: controller,
        settings: settings,
        login: widget.login,
        field: _fields.displayName,
        onOpenOnboarding: widget.onOpenOnboarding,
      ),
      AppearanceSection(s: s, controller: controller, settings: settings),
      LanguageSection(s: s, controller: controller, settings: settings),
      TimezoneSection(
        s: s,
        controller: controller,
        settings: settings,
        field: _fields.timezone,
      ),
      AccountsSection(
        s: s,
        controller: controller,
        settings: settings,
        accounts: widget.accounts,
        onOpenAccounts: widget.onOpenAccounts,
      ),
      SyncSection(
        s: s,
        controller: controller,
        settings: settings,
        field: _fields.syncInterval,
      ),
      AiSection(
        key: _aiKey,
        s: s,
        controller: controller,
        settings: settings,
        field: _fields.signature,
      ),
      AutomationSection(s: s, controller: controller, settings: settings),
      NotificationsSection(
        key: _notificationsKey,
        s: s,
        controller: controller,
        settings: settings,
      ),
      QuietHoursSection(
        s: s,
        controller: controller,
        settings: settings,
        start: _fields.quietStart,
        end: _fields.quietEnd,
      ),
      TelegramSection(
        key: _telegramKey,
        s: s,
        controller: _telegram,
        fallbackServiceStatus: controller.systemStatus['telegram'],
        onRefresh: _load,
      ),
      PasswordSection(
        key: _securityKey,
        s: s,
        controller: controller,
        settings: settings,
        fields: _fields,
      ),
      SessionsSection(
        s: s,
        controller: controller,
        settings: settings,
        onSignOut: widget.onSignOut,
        onSignOutEverywhere: widget.onSignOutEverywhere,
      ),
      BackupSection(s: s, controller: controller, settings: settings),
      AboutSection(
        s: s,
        controller: controller,
        settings: settings,
        serverAddress: widget.auth.serverAddress,
      ),
    ];
  }
}
