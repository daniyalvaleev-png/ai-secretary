import 'package:material_ui/material_ui.dart';

import '../../../entities/mail_account/mail_account.dart';
import '../../../entities/user_settings/user_settings.dart';
import '../../../shared/i18n/l10n.dart';
import '../../../shared/theme/app_theme.dart';
import '../../../shared/ui/dialogs.dart';
import '../../../shared/ui/layout_primitives.dart';
import '../model/onboarding_controller.dart';
import 'account_step.dart';

/// Мастер настройки из пяти шагов.
class OnboardingPage extends StatefulWidget {
  const OnboardingPage({
    super.key,
    required this.settingsRepository,
    required this.accounts,
    required this.login,
    required this.initialSettings,
    required this.onSettingsUpdated,
    required this.onCompleted,
    this.onClose,
  });

  final SettingsRepository settingsRepository;
  final MailAccountRepository accounts;
  final String login;
  final UserSettings initialSettings;
  final void Function(UserSettings settings) onSettingsUpdated;
  final VoidCallback onCompleted;

  /// Есть, только если мастер уже проходили: тогда его можно просто закрыть.
  final VoidCallback? onClose;

  @override
  State<OnboardingPage> createState() => _OnboardingPageState();
}

class _OnboardingPageState extends State<OnboardingPage> {
  late final _controller = OnboardingController(
    settingsRepository: widget.settingsRepository,
    accounts: widget.accounts,
    initial: widget.initialSettings,
    onSettingsUpdated: widget.onSettingsUpdated,
    onCompleted: widget.onCompleted,
  )..addListener(_scrollOnNewStep);
  final _scroll = ScrollController();
  OnboardingStep _shown = OnboardingStep.profile;

  late final _name = TextEditingController(
    text: widget.initialSettings.displayName,
  );
  late final _timezone = TextEditingController(
    text: widget.initialSettings.timezone,
  );
  late final _account = AccountFields(
    name: _s.t('Основная почта', 'Primary mail'),
  );
  late String _language = widget.initialSettings.language;
  late String _themeMode = widget.initialSettings.themeMode;
  late int _syncInterval = widget.initialSettings.defaultSyncIntervalSeconds;
  late bool _autoAnalyze = widget.initialSettings.autoAnalyze;
  late String _replyTone = widget.initialSettings.replyTone;
  late bool _extractMeetings = widget.initialSettings.extractMeetings;
  late bool _quietHours = widget.initialSettings.quietHoursEnabled;

  /// Язык меняется сразу, ещё до сохранения.
  S get _s => S.fromLanguage(_language);

  String get _chosenTimezone {
    final text = _timezone.text.trim();
    return text.isEmpty ? widget.initialSettings.timezone : text;
  }

  void _scrollOnNewStep() {
    if (_shown == _controller.step) return;
    _shown = _controller.step;
    if (_scroll.hasClients) _scroll.jumpTo(0);
  }

  @override
  void dispose() {
    _controller.dispose();
    _scroll.dispose();
    _name.dispose();
    _timezone.dispose();
    _account.dispose();
    super.dispose();
  }

  SettingsPatch _answers() => switch (_controller.step) {
    OnboardingStep.profile => SettingsPatch(displayName: _name.text.trim()),
    OnboardingStep.region => SettingsPatch(
      language: _language,
      timezone: _chosenTimezone,
      themeMode: _themeMode,
    ),
    OnboardingStep.sync => SettingsPatch(
      defaultSyncIntervalSeconds: _syncInterval,
      autoAnalyze: _autoAnalyze,
      replyTone: _replyTone,
      extractMeetings: _extractMeetings,
      quietHoursEnabled: _quietHours,
    ),
    OnboardingStep.account || OnboardingStep.finish => const SettingsPatch(),
  };

  String _title(OnboardingStep step) => switch (step) {
    OnboardingStep.profile => _s.t('1. Профиль', '1. Profile'),
    OnboardingStep.region => _s.t(
      '2. Язык и часовой пояс',
      '2. Language & Timezone',
    ),
    OnboardingStep.account => _s.t(
      '3. Первый почтовый аккаунт',
      '3. First Mail Account',
    ),
    OnboardingStep.sync => _s.t('4. Синхронизация и ИИ', '4. Sync & AI'),
    OnboardingStep.finish => _s.t('5. Готово к работе', '5. Ready to Start'),
  };

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _controller,
    builder: (context, _) {
      final step = _controller.step;
      return Scaffold(
        appBar: _appBar(),
        body: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 640),
            child: ListView(
              controller: _scroll,
              padding: const EdgeInsets.fromLTRB(20, 8, 20, 32),
              children: [
                LinearProgressIndicator(
                  value: (step.index + 1) / OnboardingStep.values.length,
                  borderRadius: BorderRadius.circular(4),
                ),
                const SizedBox(height: 12),
                Text(
                  _title(step),
                  style: Theme.of(context).textTheme.titleLarge
                      ?.copyWith(fontWeight: FontWeight.w700),
                ),
                const SizedBox(height: 16),
                if (_controller.error != null) ...[
                  InlineAlert(message: _controller.error!.of(_s)),
                  const SizedBox(height: 12),
                ],
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(20),
                    child: switch (step) {
                      OnboardingStep.profile => _profile(context),
                      OnboardingStep.region => _region(context),
                      OnboardingStep.account => AccountStep(
                        s: _s,
                        controller: _controller,
                        fields: _account,
                        syncInterval: _syncInterval,
                      ),
                      OnboardingStep.sync => _sync(context),
                      OnboardingStep.finish => _finish(context),
                    },
                  ),
                ),
                const SizedBox(height: 20),
                _navigation(step),
              ],
            ),
          ),
        ),
      );
    },
  );

  AppBar _appBar() {
    final busy = _controller.busy;
    final canClose = widget.onClose != null;
    return AppBar(
      leading: canClose
          ? IconButton(
              tooltip: _s.close,
              icon: const Icon(Icons.arrow_back),
              onPressed: busy ? null : widget.onClose,
            )
          : null,
      title: Text(
        _s.t('Настройка AI Secretary', 'AI Secretary Setup'),
        overflow: TextOverflow.ellipsis,
      ),
      actions: [
        if (!canClose)
          TextButton(
            onPressed: busy ? null : _controller.skip,
            child: Text(_s.skip),
          ),
        const SizedBox(width: 8),
      ],
    );
  }

  Widget _navigation(OnboardingStep step) {
    final busy = _controller.busy;
    return Row(
      children: [
        if (step != OnboardingStep.profile)
          OutlinedButton(
            onPressed: busy ? null : _controller.back,
            child: Text(_s.back),
          ),
        const Spacer(),
        FilledButton(
          onPressed: busy ? null : () => _controller.next(_answers()),
          child: busy
              ? const ButtonSpinner(size: 18)
              : Text(step == OnboardingStep.finish ? _s.finish : _s.next),
        ),
      ],
    );
  }

  Widget _label(BuildContext context, String text) => Padding(
    padding: const EdgeInsets.only(bottom: 8),
    child: Text(
      text,
      style: Theme.of(context).textTheme.titleSmall
          ?.copyWith(fontWeight: FontWeight.w600),
    ),
  );

  Widget _profile(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text(
        _s.t(
          'Добро пожаловать, ${widget.login}! Все письма, черновики и события календаря хранятся изолированно в вашем контуре. Отправка писем всегда требует вашего подтверждения.',
          'Welcome, ${widget.login}! Your emails, drafts, and calendar events remain strictly isolated. Sending an email always requires your explicit confirmation.',
        ),
        style: Theme.of(context).textTheme.bodyMedium?.copyWith(
          color: Theme.of(context).colorScheme.onSurfaceVariant,
          height: 1.45,
        ),
      ),
      const SizedBox(height: 18),
      TextField(
        controller: _name,
        decoration: InputDecoration(
          labelText: _s.t('Ваше имя (отображается в профиле)', 'Display name'),
          hintText: _s.t('Например, Даниял', 'e.g. Alex'),
          prefixIcon: const Icon(Icons.badge_outlined, size: 20),
        ),
      ),
    ],
  );

  Widget _region(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      _label(
        context,
        _s.t('Язык интерфейса и ответов ИИ', 'Interface & AI reply language'),
      ),
      SegmentedChoice(
        options: const [
          (value: 'ru', label: 'Русский', icon: null),
          (value: 'en', label: 'English', icon: null),
        ],
        selected: _s.isEn ? 'en' : 'ru',
        onChanged: (v) => setState(() => _language = v),
      ),
      const SizedBox(height: 18),
      _label(context, _s.t('Тема оформления', 'Appearance')),
      ThemeModeChoice(
        s: _s,
        selected: _themeMode,
        onChanged: (v) => setState(() => _themeMode = v),
      ),
      const SizedBox(height: 18),
      _label(context, _s.t('Часовой пояс (IANA)', 'Timezone (IANA)')),
      ListenableBuilder(
        listenable: _timezone,
        builder: (context, _) => ChipChoice(
          options: timezoneOptions(),
          selected: _timezone.text.trim(),
          onChanged: (zone) => _timezone.text = zone,
        ),
      ),
      const SizedBox(height: 10),
      TextField(
        controller: _timezone,
        decoration: InputDecoration(
          labelText: _s.t(
            'Или введите любой IANA-пояс',
            'Or enter any IANA zone',
          ),
          hintText: 'Europe/Moscow',
          prefixIcon: const Icon(Icons.public, size: 20),
        ),
      ),
    ],
  );

  Widget _switch({
    required String title,
    required String subtitle,
    required bool value,
    required ValueChanged<bool> onChanged,
  }) => SwitchListTile(
    contentPadding: EdgeInsets.zero,
    title: Text(title),
    subtitle: Text(subtitle),
    value: value,
    onChanged: onChanged,
  );

  Widget _sync(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      _label(
        context,
        _s.t('Интервал синхронизации по умолчанию', 'Default sync interval'),
      ),
      ChipChoice(
        options: syncIntervalOptions(_s, const [60, 120, 300, 900]),
        selected: _syncInterval,
        onChanged: (v) => setState(() => _syncInterval = v),
      ),
      const SizedBox(height: 16),
      _switch(
        title: _s.t('Автоматический ИИ-анализ писем', 'Automatic AI analysis'),
        subtitle: _s.t(
          'Определять срочность, подозрительность и рекомендации для новых писем',
          'Classify urgency, fraud risk, and suggested actions for incoming mail',
        ),
        value: _autoAnalyze,
        onChanged: (v) => setState(() => _autoAnalyze = v),
      ),
      _switch(
        title: _s.t(
          'Извлечение встреч из писем',
          'Extract meetings from emails',
        ),
        subtitle: _s.t(
          'Находить дату/время и проверять конфликты в локальном календаре',
          'Detect meeting proposals and check conflicts in your calendar',
        ),
        value: _extractMeetings,
        onChanged: (v) => setState(() => _extractMeetings = v),
      ),
      _switch(
        title: _s.t('Тихие часы (22:00–08:00)', 'Quiet hours (22:00–08:00)'),
        subtitle: _s.t(
          'Отключать системные уведомления ночью по вашему часовому поясу',
          'Mute system notifications overnight in your configured timezone',
        ),
        value: _quietHours,
        onChanged: (v) => setState(() => _quietHours = v),
      ),
      const SizedBox(height: 10),
      _label(context, _s.t('Тон черновиков ответов', 'Preferred reply tone')),
      ChipChoice(
        options: replyToneOptions(_s),
        selected: _replyTone,
        onChanged: (v) => setState(() => _replyTone = v),
      ),
    ],
  );

  Widget _finish(BuildContext context) {
    final theme = Theme.of(context);
    final muted = theme.colorScheme.onSurfaceVariant;
    final account = _controller.account;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(
              Icons.check_circle_outline,
              color: statusColors(context, 'ok').$2,
              size: 28,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                _s.t(
                  'Профиль и параметры сохранены',
                  'Profile & preferences saved',
                ),
                style: theme.textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 14),
        Text(
          [
            '${_s.t('Язык', 'Language')}: $_language · ${_s.t('Пояс', 'Timezone')}: $_chosenTimezone',
            if (account != null)
              '${_s.t('Почтовый аккаунт', 'Mail account')}: ${account.sender}',
            '${_s.t('Синхронизация', 'Sync')}: ${_syncInterval}s · AI: ${_autoAnalyze ? 'ON' : 'OFF'}',
          ].join('\n'),
          style: theme.textTheme.bodyMedium?.copyWith(
            color: muted,
            height: 1.5,
          ),
        ),
        if (_controller.syncNote != null) ...[
          const SizedBox(height: 14),
          InlineAlert(isError: false, message: _controller.syncNote!.of(_s)),
        ],
        const SizedBox(height: 14),
        Text(
          _s.t(
            'Дополнительные почтовые ящики, мониторинг Durable Jobs и все 14 разделов настроек всегда доступны в навигации.',
            'Additional mail accounts, Durable Jobs monitoring, and all 14 settings sections are always available in the navigation.',
          ),
          style: theme.textTheme.bodySmall?.copyWith(color: muted),
        ),
      ],
    );
  }
}
