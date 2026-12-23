import 'package:material_ui/material_ui.dart';

import '../api.dart';
import '../l10n.dart';
import '../models.dart';
import '../ui.dart';

const commonTimezones = [
  'Europe/Moscow',
  'Asia/Almaty',
  'Asia/Yekaterinburg',
  'Asia/Novosibirsk',
  'Europe/Kaliningrad',
  'Europe/Minsk',
  'Europe/London',
  'Europe/Berlin',
  'America/New_York',
  'America/Los_Angeles',
  'Asia/Dubai',
  'Asia/Tokyo',
  'UTC',
];

class MailProviderPreset {
  const MailProviderPreset({
    required this.name,
    required this.imapHost,
    required this.imapPort,
    required this.smtpHost,
    required this.smtpPort,
    required this.hintRu,
    required this.hintEn,
  });

  final String name;
  final String imapHost;
  final int imapPort;
  final String smtpHost;
  final int smtpPort;
  final String hintRu;
  final String hintEn;
}

const mailPresets = [
  MailProviderPreset(
    name: 'Яндекс',
    imapHost: 'imap.yandex.ru',
    imapPort: 993,
    smtpHost: 'smtp.yandex.ru',
    smtpPort: 465,
    hintRu: 'Создайте пароль приложения в Яндекс ID → Безопасность → Пароли приложений.',
    hintEn: 'Create an app password in Yandex ID → Security → App passwords.',
  ),
  MailProviderPreset(
    name: 'Mail.ru',
    imapHost: 'imap.mail.ru',
    imapPort: 993,
    smtpHost: 'smtp.mail.ru',
    smtpPort: 465,
    hintRu: 'Используйте пароль для внешнего приложения из настроек безопасности Mail.ru.',
    hintEn: 'Use an external app password from Mail.ru security settings.',
  ),
  MailProviderPreset(
    name: 'Gmail (IMAP)',
    imapHost: 'imap.gmail.com',
    imapPort: 993,
    smtpHost: 'smtp.gmail.com',
    smtpPort: 465,
    hintRu: 'Включите 2FA в Google Account и создайте 16-значный пароль приложения.',
    hintEn: 'Enable 2FA in Google Account and generate a 16-char app password.',
  ),
  MailProviderPreset(
    name: 'Custom IMAP/SMTP',
    imapHost: '',
    imapPort: 993,
    smtpHost: '',
    smtpPort: 465,
    hintRu: 'Укажите публичный хост почтового сервера (локальные адреса заблокированы SSRF-защитой).',
    hintEn: 'Enter a public mail host (loopback/private hosts are blocked by SSRF guard).',
  ),
];

/// Guided 5-step onboarding wizard:
/// 1. Profile -> 2. Language/Theme/Timezone -> 3. First Mail Account + Connection Test
/// -> 4. Sync & AI preferences -> 5. Trigger initial sync & finish.
class OnboardingScreen extends StatefulWidget {
  const OnboardingScreen({
    super.key,
    required this.api,
    required this.login,
    required this.initialSettings,
    required this.onSettingsUpdated,
    required this.onCompleted,
  });

  final ApiClient api;
  final String login;
  final UserSettings initialSettings;
  final void Function(UserSettings settings) onSettingsUpdated;
  final VoidCallback onCompleted;

  @override
  State<OnboardingScreen> createState() => _OnboardingScreenState();
}

class _OnboardingScreenState extends State<OnboardingScreen> {
  final _scroll = ScrollController();
  int _step = 0;
  bool _busy = false;
  String? _error;

  late UserSettings _settings = widget.initialSettings;
  late final _displayName = TextEditingController(
    text: widget.initialSettings.displayName,
  );
  late String _language = widget.initialSettings.language;
  late String _themeMode = widget.initialSettings.themeMode;
  late String _timezone = widget.initialSettings.timezone;
  late final _customTz = TextEditingController(
    text: widget.initialSettings.timezone,
  );

  // Step 3: first account
  int _presetIndex = 0;
  final _accName = TextEditingController(text: 'Основная почта');
  final _accSender = TextEditingController();
  final _accImapHost = TextEditingController(text: mailPresets[0].imapHost);
  final _accImapPort = TextEditingController(
    text: mailPresets[0].imapPort.toString(),
  );
  final _accImapUser = TextEditingController();
  final _accImapPass = TextEditingController();
  final _accSmtpHost = TextEditingController(text: mailPresets[0].smtpHost);
  final _accSmtpPort = TextEditingController(
    text: mailPresets[0].smtpPort.toString(),
  );
  final _accSmtpPass = TextEditingController();
  MailAccount? _createdAccount;
  ConnectionTestResult? _testResult;

  // Step 4: sync & AI
  late int _syncInterval = widget.initialSettings.defaultSyncIntervalSeconds;
  late bool _autoAnalyze = widget.initialSettings.autoAnalyze;
  late String _replyTone = widget.initialSettings.replyTone;
  late bool _extractMeetings = widget.initialSettings.extractMeetings;
  late bool _quietHours = widget.initialSettings.quietHoursEnabled;

  // Step 5: initial import
  String? _syncTriggerNote;

  @override
  void dispose() {
    _scroll.dispose();
    _displayName.dispose();
    _customTz.dispose();
    _accName.dispose();
    _accSender.dispose();
    _accImapHost.dispose();
    _accImapPort.dispose();
    _accImapUser.dispose();
    _accImapPass.dispose();
    _accSmtpHost.dispose();
    _accSmtpPort.dispose();
    _accSmtpPass.dispose();
    super.dispose();
  }

  S get _s => S.fromLanguage(_language);

  Future<bool> _savePatch(Map<String, dynamic> patch) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final updated = await widget.api.updateSettings({
        ...patch,
        'expected_version': _settings.version,
      });
      if (!mounted) return false;
      _settings = updated;
      widget.onSettingsUpdated(updated);
      return true;
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
      if (e.statusCode == 409) {
        try {
          final fresh = await widget.api.settings();
          if (mounted) {
            _settings = fresh;
            widget.onSettingsUpdated(fresh);
          }
        } on ApiException {
          // Keep the form and allow retry once Core is reachable.
        }
      }
      return false;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _applyPreset(int idx) {
    final p = mailPresets[idx];
    setState(() {
      _presetIndex = idx;
      if (p.imapHost.isNotEmpty) _accImapHost.text = p.imapHost;
      _accImapPort.text = p.imapPort.toString();
      if (p.smtpHost.isNotEmpty) _accSmtpHost.text = p.smtpHost;
      _accSmtpPort.text = p.smtpPort.toString();
    });
  }

  Future<void> _saveAndTestAccount() async {
    final sender = _accSender.text.trim();
    if (sender.isEmpty || !sender.contains('@')) {
      setState(
        () => _error = _s.t(
          'Укажите корректный email-адрес отправителя',
          'Enter a valid sender email address',
        ),
      );
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
      _testResult = null;
    });
    try {
      final imapPort = int.tryParse(_accImapPort.text.trim()) ?? 993;
      final smtpPort = int.tryParse(_accSmtpPort.text.trim()) ?? 465;
      final user = _accImapUser.text.trim().isEmpty
          ? sender
          : _accImapUser.text.trim();
      final payload = <String, dynamic>{
        if (_createdAccount == null) 'provider': 'imap',
        'display_name': _accName.text.trim().isEmpty
            ? sender
            : _accName.text.trim(),
        'sender': sender,
        'imap_host': _accImapHost.text.trim(),
        'imap_port': imapPort,
        'imap_username': user,
        if (_accImapPass.text.isNotEmpty) 'imap_password': _accImapPass.text,
        'smtp_host': _accSmtpHost.text.trim(),
        'smtp_port': smtpPort,
        'smtp_username': user,
        if (_accSmtpPass.text.isNotEmpty) 'smtp_password': _accSmtpPass.text,
        'sync_interval_seconds': _syncInterval,
        'is_default': true,
      };
      final acc = _createdAccount == null
          ? await widget.api.createAccount(payload)
          : await widget.api.updateAccount(_createdAccount!.id, payload);
      if (!mounted) return;
      _createdAccount = acc;
      _accImapPass.clear();
      _accSmtpPass.clear();
      try {
        final test = await widget.api.testAccount(acc.id);
        if (mounted) setState(() => _testResult = test);
      } on ApiException catch (e) {
        if (mounted) {
          setState(
            () => _error = _s.t(
              'Аккаунт сохранён, но проверка подключения вернула: ${e.message}',
              'Account saved, but connection check returned: ${e.message}',
            ),
          );
        }
      }
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _triggerInitialSync() async {
    if (_createdAccount == null) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.api.triggerAccountSync(_createdAccount!.id);
      if (mounted) {
        setState(
          () => _syncTriggerNote = _s.t(
            'Синхронизация поставлена в очередь Durable Jobs. Письма и ИИ-анализ появятся во Входящих автоматически.',
            'Initial sync queued in Durable Jobs. Emails and AI analysis will appear in your Inbox automatically.',
          ),
        );
      }
    } on ApiException catch (e) {
      if (mounted) {
        setState(
          () => _syncTriggerNote = _s.t(
            'Синхронизация сейчас отключена на сервере (${e.message}). Вы можете запустить её позже в разделе «Аккаунты».',
            'Sync is currently disabled on Core (${e.message}). You can trigger it later from Accounts.',
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _goToStep(int next) {
    setState(() {
      _error = null;
      _step = next;
    });
    if (_scroll.hasClients) _scroll.jumpTo(0);
  }

  Future<void> _nextStep() async {
    if (_step == 0) {
      final ok = await _savePatch({
        'profile': {'display_name': _displayName.text.trim()},
      });
      if (ok && mounted) _goToStep(1);
    } else if (_step == 1) {
      final tz = _customTz.text.trim().isEmpty
          ? _timezone
          : _customTz.text.trim();
      final ok = await _savePatch({
        'language': _language,
        'timezone': tz,
        'appearance': {'theme_mode': _themeMode},
      });
      if (ok && mounted) {
        _timezone = tz;
        _goToStep(2);
      }
    } else if (_step == 2) {
      _goToStep(3);
    } else if (_step == 3) {
      final ok = await _savePatch({
        'sync': {'default_interval_seconds': _syncInterval},
        'ai': {'auto_analyze': _autoAnalyze, 'reply_tone': _replyTone},
        'automation': {'extract_meetings': _extractMeetings},
        'notifications': {'quiet_hours_enabled': _quietHours},
      });
      if (ok && mounted) {
        _goToStep(4);
        if (_createdAccount != null) {
          await _triggerInitialSync();
        }
      }
    } else {
      final ok = await _savePatch({'onboarding_completed': true});
      if (ok && mounted) widget.onCompleted();
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final s = theme.colorScheme;
    final titles = [
      _s.t('1. Профиль', '1. Profile'),
      _s.t('2. Язык и часовой пояс', '2. Language & Timezone'),
      _s.t('3. Первый почтовый аккаунт', '3. First Mail Account'),
      _s.t('4. Синхронизация и ИИ', '4. Sync & AI'),
      _s.t('5. Готово к работе', '5. Ready to Start'),
    ];

    return Scaffold(
      appBar: AppBar(
        title: Text(_s.t('Настройка AI Secretary', 'AI Secretary Setup')),
        actions: [
          TextButton(
            onPressed: _busy
                ? null
                : () async {
                    await _savePatch({'onboarding_completed': true});
                    if (mounted && _settings.onboardingCompleted) {
                      widget.onCompleted();
                    }
                  },
            child: Text(_s.skip),
          ),
          const SizedBox(width: 8),
        ],
      ),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 640),
          child: ListView(
            controller: _scroll,
            padding: const EdgeInsets.fromLTRB(20, 8, 20, 32),
            children: [
              LinearProgressIndicator(
                value: (_step + 1) / titles.length,
                borderRadius: BorderRadius.circular(4),
              ),
              const SizedBox(height: 12),
              Text(
                titles[_step],
                style: theme.textTheme.titleLarge?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 16),
              if (_error != null) ...[
                InlineAlert(message: _error!),
                const SizedBox(height: 12),
              ],
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(20),
                  child: switch (_step) {
                    0 => _buildProfileStep(theme, s),
                    1 => _buildRegionStep(theme, s),
                    2 => _buildAccountStep(theme, s),
                    3 => _buildSyncAiStep(theme, s),
                    _ => _buildFinishStep(theme, s),
                  },
                ),
              ),
              const SizedBox(height: 20),
              Row(
                children: [
                  if (_step > 0)
                    OutlinedButton(
                      onPressed: _busy ? null : () => _goToStep(_step - 1),
                      child: Text(_s.back),
                    ),
                  const Spacer(),
                  FilledButton(
                    onPressed: _busy ? null : _nextStep,
                    child: _busy
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : Text(_step == 4 ? _s.finish : _s.next),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildProfileStep(ThemeData theme, ColorScheme s) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          _s.t(
            'Добро пожаловать, ${widget.login}! Все письма, черновики и события календаря хранятся изолированно в вашем контуре. Отправка писем всегда требует вашего подтверждения.',
            'Welcome, ${widget.login}! Your emails, drafts, and calendar events remain strictly isolated. Sending an email always requires your explicit confirmation.',
          ),
          style: theme.textTheme.bodyMedium?.copyWith(
            color: s.onSurfaceVariant,
            height: 1.45,
          ),
        ),
        const SizedBox(height: 18),
        TextField(
          controller: _displayName,
          decoration: InputDecoration(
            labelText: _s.t(
              'Ваше имя (отображается в профиле)',
              'Display name',
            ),
            hintText: _s.t('Например, Даниял', 'e.g. Alex'),
            prefixIcon: const Icon(Icons.badge_outlined, size: 20),
          ),
        ),
      ],
    );
  }

  Widget _buildRegionStep(ThemeData theme, ColorScheme s) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          _s.t('Язык интерфейса и ответов ИИ', 'Interface & AI reply language'),
          style: theme.textTheme.titleSmall?.copyWith(
            fontWeight: FontWeight.w600,
          ),
        ),
        const SizedBox(height: 8),
        SegmentedButton<String>(
          segments: const [
            ButtonSegment(value: 'ru', label: Text('Русский')),
            ButtonSegment(value: 'en', label: Text('English')),
          ],
          selected: {_language},
          onSelectionChanged: (v) => setState(() => _language = v.first),
        ),
        const SizedBox(height: 18),
        Text(
          _s.t('Тема оформления', 'Appearance'),
          style: theme.textTheme.titleSmall?.copyWith(
            fontWeight: FontWeight.w600,
          ),
        ),
        const SizedBox(height: 8),
        SegmentedButton<String>(
          segments: [
            ButtonSegment(
              value: 'system',
              label: Text(_s.t('Системная', 'System')),
            ),
            ButtonSegment(
              value: 'light',
              label: Text(_s.t('Светлая', 'Light')),
            ),
            ButtonSegment(value: 'dark', label: Text(_s.t('Тёмная', 'Dark'))),
          ],
          selected: {_themeMode},
          onSelectionChanged: (v) => setState(() => _themeMode = v.first),
        ),
        const SizedBox(height: 18),
        Text(
          _s.t('Часовой пояс (IANA)', 'Timezone (IANA)'),
          style: theme.textTheme.titleSmall?.copyWith(
            fontWeight: FontWeight.w600,
          ),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final tz in commonTimezones.take(8))
              ChoiceChip(
                label: Text(tz),
                selected: _customTz.text.trim() == tz,
                onSelected: (_) => setState(() {
                  _timezone = tz;
                  _customTz.text = tz;
                }),
              ),
          ],
        ),
        const SizedBox(height: 10),
        TextField(
          controller: _customTz,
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
  }

  Widget _buildAccountStep(ThemeData theme, ColorScheme s) {
    final preset = mailPresets[_presetIndex];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          _s.t(
            'Подключите почтовый ящик по IMAP/SMTP. Пароли шифруются AES-256-GCM на сервере и больше никогда не отображаются.',
            'Connect your mailbox via IMAP/SMTP. Passwords are encrypted with AES-256-GCM on Core and never shown again.',
          ),
          style: theme.textTheme.bodySmall?.copyWith(color: s.onSurfaceVariant),
        ),
        const SizedBox(height: 12),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (var i = 0; i < mailPresets.length; i++)
              ChoiceChip(
                label: Text(mailPresets[i].name),
                selected: _presetIndex == i,
                onSelected: (_) => _applyPreset(i),
              ),
          ],
        ),
        const SizedBox(height: 8),
        Text(
          _s.isEn ? preset.hintEn : preset.hintRu,
          style: theme.textTheme.bodySmall?.copyWith(color: s.primary),
        ),
        const SizedBox(height: 14),
        TextField(
          controller: _accName,
          decoration: InputDecoration(
            labelText: _s.t('Название аккаунта', 'Account label'),
          ),
        ),
        const SizedBox(height: 10),
        TextField(
          controller: _accSender,
          decoration: InputDecoration(
            labelText: _s.t('Email отправителя', 'Sender email'),
            hintText: 'you@example.com',
          ),
          keyboardType: TextInputType.emailAddress,
        ),
        const SizedBox(height: 10),
        Row(
          children: [
            Expanded(
              flex: 3,
              child: TextField(
                controller: _accImapHost,
                decoration: const InputDecoration(labelText: 'IMAP host'),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: TextField(
                controller: _accImapPort,
                decoration: const InputDecoration(labelText: 'Port'),
                keyboardType: TextInputType.number,
              ),
            ),
          ],
        ),
        const SizedBox(height: 10),
        Row(
          children: [
            Expanded(
              flex: 3,
              child: TextField(
                controller: _accSmtpHost,
                decoration: const InputDecoration(labelText: 'SMTP host'),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: TextField(
                controller: _accSmtpPort,
                decoration: const InputDecoration(labelText: 'Port'),
                keyboardType: TextInputType.number,
              ),
            ),
          ],
        ),
        const SizedBox(height: 10),
        TextField(
          controller: _accImapUser,
          decoration: InputDecoration(
            labelText: _s.t(
              'Логин IMAP/SMTP (если отличается от email)',
              'IMAP/SMTP username (optional)',
            ),
          ),
        ),
        const SizedBox(height: 10),
        TextField(
          controller: _accImapPass,
          obscureText: true,
          decoration: InputDecoration(
            labelText: _s.t('Пароль приложения IMAP', 'IMAP app password'),
            helperText: _createdAccount?.hasImapPassword == true
                ? _s.t(
                    'Пароль сохранён (не отображается)',
                    'Password saved (hidden)',
                  )
                : null,
          ),
        ),
        TextField(
          controller: _accSmtpPass,
          obscureText: true,
          decoration: InputDecoration(
            labelText: _s.t('Пароль приложения SMTP', 'SMTP app password'),
          ),
        ),
        const SizedBox(height: 14),
        Wrap(
          children: [
            FilledButton.tonalIcon(
              onPressed: _busy ? null : _saveAndTestAccount,
              icon: const Icon(Icons.network_check, size: 18),
              label: Text(
                _s.t(
                  'Сохранить и проверить соединение',
                  'Save & test connection',
                ),
              ),
            ),
            if (_createdAccount != null) ...[
              const SizedBox(width: 10),
              Icon(Icons.check_circle, color: statusColors(context, 'ok').$2),
            ],
          ],
        ),
        if (_testResult != null) ...[
          const SizedBox(height: 12),
          InlineAlert(
            isError: !_testResult!.ok,
            title: _testResult!.ok
                ? _s.t('Подключение успешно', 'Connection verified')
                : _s.t(
                    'Есть проблемы подключения',
                    'Connection issues detected',
                  ),
            message: [
              if (_testResult!.imap.tested)
                'IMAP: ${_testResult!.imap.ok ? "OK" : _testResult!.imap.message}',
              if (_testResult!.smtp.tested)
                'SMTP: ${_testResult!.smtp.ok ? "OK" : _testResult!.smtp.message}',
            ].join('\n'),
          ),
        ],
      ],
    );
  }

  Widget _buildSyncAiStep(ThemeData theme, ColorScheme s) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          _s.t('Интервал синхронизации по умолчанию', 'Default sync interval'),
          style: theme.textTheme.titleSmall?.copyWith(
            fontWeight: FontWeight.w600,
          ),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          children: [
            for (final sec in [60, 120, 300, 900])
              ChoiceChip(
                label: Text(
                  sec < 120
                      ? _s.t('1 мин', '1 min')
                      : _s.t('${sec ~/ 60} мин', '${sec ~/ 60} min'),
                ),
                selected: _syncInterval == sec,
                onSelected: (_) => setState(() => _syncInterval = sec),
              ),
          ],
        ),
        const SizedBox(height: 16),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(
            _s.t('Автоматический ИИ-анализ писем', 'Automatic AI analysis'),
          ),
          subtitle: Text(
            _s.t(
              'Определять срочность, подозрительность и рекомендации для новых писем',
              'Classify urgency, fraud risk, and suggested actions for incoming mail',
            ),
          ),
          value: _autoAnalyze,
          onChanged: (v) => setState(() => _autoAnalyze = v),
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(
            _s.t('Извлечение встреч из писем', 'Extract meetings from emails'),
          ),
          subtitle: Text(
            _s.t(
              'Находить дату/время и проверять конфликты в локальном календаре',
              'Detect meeting proposals and check conflicts in your calendar',
            ),
          ),
          value: _extractMeetings,
          onChanged: (v) => setState(() => _extractMeetings = v),
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(
            _s.t('Тихие часы (22:00–08:00)', 'Quiet hours (22:00–08:00)'),
          ),
          subtitle: Text(
            _s.t(
              'Отключать системные уведомления ночью по вашему часовому поясу',
              'Mute system notifications overnight in your configured timezone',
            ),
          ),
          value: _quietHours,
          onChanged: (v) => setState(() => _quietHours = v),
        ),
        const SizedBox(height: 10),
        Text(
          _s.t('Тон черновиков ответов', 'Preferred reply tone'),
          style: theme.textTheme.titleSmall?.copyWith(
            fontWeight: FontWeight.w600,
          ),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          children: [
            for (final tone in [
              ('neutral', _s.t('Нейтральный', 'Neutral')),
              ('formal', _s.t('Официальный', 'Formal')),
              ('friendly', _s.t('Дружелюбный', 'Friendly')),
              ('concise', _s.t('Краткий', 'Concise')),
            ])
              ChoiceChip(
                label: Text(tone.$2),
                selected: _replyTone == tone.$1,
                onSelected: (_) => setState(() => _replyTone = tone.$1),
              ),
          ],
        ),
      ],
    );
  }

  Widget _buildFinishStep(ThemeData theme, ColorScheme s) {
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
            '${_s.t("Язык", "Language")}: $_language · ${_s.t("Пояс", "Timezone")}: $_timezone',
            if (_createdAccount != null)
              '${_s.t("Почтовый аккаунт", "Mail account")}: ${_createdAccount!.sender}',
            '${_s.t("Синхронизация", "Sync")}: ${_syncInterval}s · AI: ${_autoAnalyze ? "ON" : "OFF"}',
          ].join('\n'),
          style: theme.textTheme.bodyMedium?.copyWith(
            color: s.onSurfaceVariant,
            height: 1.5,
          ),
        ),
        if (_syncTriggerNote != null) ...[
          const SizedBox(height: 14),
          InlineAlert(isError: false, message: _syncTriggerNote!),
        ],
        const SizedBox(height: 14),
        Text(
          _s.t(
            'Дополнительные почтовые ящики, мониторинг Durable Jobs и все 14 разделов настроек всегда доступны в навигации.',
            'Additional mail accounts, Durable Jobs monitoring, and all 14 settings sections are always available in the navigation.',
          ),
          style: theme.textTheme.bodySmall?.copyWith(color: s.onSurfaceVariant),
        ),
      ],
    );
  }
}
