import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../api.dart';
import '../l10n.dart';
import '../models.dart';
import '../ui.dart';
import 'onboarding_screen.dart';

/// Полный раздел настроек AI Secretary v0.5.0 (14 функциональных категорий).
/// Каждый элемент управления связан с реальным серверным API Core.
class SettingsScreen extends StatefulWidget {
  const SettingsScreen({
    super.key,
    required this.api,
    required this.login,
    required this.settings,
    required this.accounts,
    required this.onSettingsChanged,
    required this.onOpenAccounts,
    required this.onOpenOnboarding,
    required this.onLogout,
    required this.onLogoutAll,
    required this.onTokenUpdated,
  });

  final ApiClient api;
  final String login;
  final UserSettings settings;
  final List<MailAccount> accounts;
  final void Function(UserSettings settings) onSettingsChanged;
  final VoidCallback onOpenAccounts;
  final VoidCallback onOpenOnboarding;
  final Future<void> Function() onLogout;
  final Future<void> Function() onLogoutAll;
  final Future<void> Function(String newToken) onTokenUpdated;

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  late final _displayName = TextEditingController(
    text: widget.settings.displayName,
  );
  late final _timezone = TextEditingController(text: widget.settings.timezone);
  late final _syncInterval = TextEditingController(
    text: widget.settings.defaultSyncIntervalSeconds.toString(),
  );
  late final _signature = TextEditingController(
    text: widget.settings.signature,
  );
  late final _quietStart = TextEditingController(
    text: widget.settings.quietHoursStart,
  );
  late final _quietEnd = TextEditingController(
    text: widget.settings.quietHoursEnd,
  );

  final _curPass = TextEditingController();
  final _newPass = TextEditingController();

  bool _saving = false;
  List<SessionInfo> _sessions = const [];
  BackupStatus? _backup;
  Map<String, String> _systemStatus = const {};
  String? _error;
  String? _loadError;

  @override
  void initState() {
    super.initState();
    _loadAux();
  }

  @override
  void didUpdateWidget(covariant SettingsScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.settings.version != widget.settings.version) {
      final prev = oldWidget.settings;
      final next = widget.settings;
      void sync(TextEditingController field, String before, String after) {
        if (field.text == before) field.text = after;
      }

      sync(_displayName, prev.displayName, next.displayName);
      sync(_timezone, prev.timezone, next.timezone);
      sync(
        _syncInterval,
        prev.defaultSyncIntervalSeconds.toString(),
        next.defaultSyncIntervalSeconds.toString(),
      );
      sync(_signature, prev.signature, next.signature);
      sync(_quietStart, prev.quietHoursStart, next.quietHoursStart);
      sync(_quietEnd, prev.quietHoursEnd, next.quietHoursEnd);
    }
  }

  @override
  void dispose() {
    _displayName.dispose();
    _timezone.dispose();
    _syncInterval.dispose();
    _signature.dispose();
    _quietStart.dispose();
    _quietEnd.dispose();
    _curPass.dispose();
    _newPass.dispose();
    super.dispose();
  }

  S get _s => S.fromLanguage(widget.settings.language);

  Future<void> _loadAux() async {
    final failed = <String>[];
    Future<void> fetch<T>(
      String label,
      Future<T> Function() load,
      void Function(T) apply,
    ) async {
      if (!mounted) return;
      try {
        final value = await load();
        if (mounted) apply(value);
      } catch (_) {
        failed.add(label);
      }
    }

    await fetch(
      _s.t('настройки', 'settings'),
      widget.api.settings,
      widget.onSettingsChanged,
    );
    await fetch(
      _s.t('сессии', 'sessions'),
      widget.api.sessions,
      (v) => setState(() => _sessions = v),
    );
    await fetch(
      _s.t('резервное копирование', 'backup'),
      widget.api.backupStatus,
      (v) => setState(() => _backup = v),
    );
    await fetch(
      _s.t('состояние системы', 'status'),
      widget.api.systemStatus,
      (v) => setState(() => _systemStatus = v),
    );
    if (mounted) {
      setState(
        () => _loadError = failed.isEmpty
            ? null
            : "${_s.t('Не удалось обновить', 'Failed to refresh')} — ${failed.join(', ')}",
      );
    }
  }

  void _toast(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(msg)));
  }

  Future<void> _patch(Map<String, dynamic> body, {String? okMessage}) async {
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final updated = await widget.api.updateSettings({
        ...body,
        'expected_version': widget.settings.version,
      });
      if (!mounted) return;
      widget.onSettingsChanged(updated);
      if (okMessage != null) _toast(okMessage);
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
      if (e.statusCode == 409) await _loadAux();
      _toast(e.message);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _changePassword() async {
    if (_curPass.text.isEmpty || _newPass.text.runes.length < 10) {
      _toast(
        _s.t(
          'Введите текущий пароль и новый пароль (минимум 10 символов)',
          'Enter current password and a new password (min 10 characters)',
        ),
      );
      return;
    }
    setState(() => _saving = true);
    try {
      final newToken = await widget.api.changePassword(
        _curPass.text,
        _newPass.text,
      );
      await widget.onTokenUpdated(newToken);
      if (!mounted) return;
      _curPass.clear();
      _newPass.clear();
      _toast(
        _s.t(
          'Пароль обновлён. Остальные сессии отозваны.',
          'Password updated. Other sessions revoked.',
        ),
      );
      await _loadAux();
    } on ApiException catch (e) {
      _toast(e.message);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _revokeSession(SessionInfo session) async {
    if (session.current) {
      await widget.onLogout();
      return;
    }
    try {
      await widget.api.revokeSession(session.id);
      _toast(_s.t('Сессия отозвана', 'Session revoked'));
      if (mounted) await _loadAux();
    } on ApiException catch (e) {
      _toast(e.message);
    }
  }

  Future<void> _exportBackupMetadata() async {
    try {
      final data = await widget.api.backupExport();
      final pretty = const JsonEncoder.withIndent('  ').convert(data);
      if (!mounted) return;
      await showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(
            _s.t(
              'Экспорт конфигурации (без секретов)',
              'Configuration Export (No Secrets)',
            ),
          ),
          content: SizedBox(
            width: 500,
            child: SingleChildScrollView(
              child: SelectableText(
                pretty,
                style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
              ),
            ),
          ),
          actions: [
            TextButton.icon(
              onPressed: () async {
                await Clipboard.setData(ClipboardData(text: pretty));
                if (ctx.mounted) {
                  Navigator.pop(ctx);
                  _toast(
                    _s.t(
                      'JSON скопирован в буфер обмена',
                      'JSON copied to clipboard',
                    ),
                  );
                }
              },
              icon: const Icon(Icons.copy, size: 16),
              label: Text(_s.t('Копировать JSON', 'Copy JSON')),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx),
              child: Text(_s.close),
            ),
          ],
        ),
      );
    } on ApiException catch (e) {
      _toast(e.message);
    }
  }

  @override
  Widget build(BuildContext context) {
    final st = widget.settings;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final activeAccounts = widget.accounts.where((a) => !a.archived).toList();

    return Scaffold(
      appBar: AppBar(
        title: Text(_s.navSettings),
        actions: [
          IconButton(
            tooltip: _s.refresh,
            icon: const Icon(Icons.refresh),
            onPressed: _loadAux,
          ),
          const SizedBox(width: 4),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: _loadAux,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 40),
          children: [
            if (_loadError != null) InlineAlert(message: _loadError!),
            if (_error != null) ...[
              InlineAlert(message: _error!),
              const SizedBox(height: 12),
            ],

            // 1. Профиль пользователя
            SectionCard(
              icon: Icons.person_outline,
              title: _s.t('Профиль пользователя', 'User Profile'),
              trailing: TextButton.icon(
                onPressed: widget.onOpenOnboarding,
                icon: const Icon(Icons.auto_fix_high, size: 16),
                label: Text(_s.t('Мастер настройки', 'Setup Wizard')),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '${_s.t("Логин", "Login")}: ${widget.login}',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _displayName,
                          decoration: InputDecoration(
                            labelText: _s.t('Отображаемое имя', 'Display name'),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      FilledButton(
                        onPressed: _saving
                            ? null
                            : () => _patch(
                                {
                                  'profile': {
                                    'display_name': _displayName.text.trim(),
                                  },
                                },
                                okMessage: _s.t(
                                  'Профиль обновлён',
                                  'Profile updated',
                                ),
                              ),
                        child: Text(_s.save),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),

            // 2. Внешний вид
            SectionCard(
              icon: Icons.palette_outlined,
              title: _s.t('Внешний вид', 'Appearance'),
              child: SegmentedButton<String>(
                segments: [
                  ButtonSegment(
                    value: 'system',
                    icon: const Icon(Icons.brightness_auto, size: 16),
                    label: Text(_s.t('Системная', 'System')),
                  ),
                  ButtonSegment(
                    value: 'light',
                    icon: const Icon(Icons.light_mode_outlined, size: 16),
                    label: Text(_s.t('Светлая', 'Light')),
                  ),
                  ButtonSegment(
                    value: 'dark',
                    icon: const Icon(Icons.dark_mode_outlined, size: 16),
                    label: Text(_s.t('Тёмная', 'Dark')),
                  ),
                ],
                selected: {st.themeMode},
                onSelectionChanged: _saving
                    ? null
                    : (v) => _patch({
                        'appearance': {'theme_mode': v.first},
                      }),
              ),
            ),
            const SizedBox(height: 12),

            // 3. Язык и регион
            SectionCard(
              icon: Icons.translate,
              title: _s.t('Язык и регион', 'Language & Region'),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SegmentedButton<String>(
                    segments: const [
                      ButtonSegment(value: 'ru', label: Text('Русский (ru)')),
                      ButtonSegment(value: 'en', label: Text('English (en)')),
                    ],
                    selected: {
                      st.language.toLowerCase().startsWith('en') ? 'en' : 'ru',
                    },
                    onSelectionChanged: _saving
                        ? null
                        : (v) => _patch(
                            {'language': v.first},
                            okMessage: v.first == 'en'
                                ? 'Language switched to English'
                                : 'Язык переключён на русский',
                          ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    _s.t(
                      'Применяется в интерфейсе, ответах ИИ-агента, событиях Outbox и ошибках календаря.',
                      'Applied across UI, AI Agent drafts, Outbox events, and Calendar MCP responses.',
                    ),
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),

            // 4. Часовой пояс
            SectionCard(
              icon: Icons.public,
              title: _s.t('Часовой пояс', 'Timezone'),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (final tz in commonTimezones.take(8))
                        ChoiceChip(
                          label: Text(tz),
                          selected: st.timezone == tz,
                          onSelected: _saving
                              ? null
                              : (_) {
                                  _timezone.text = tz;
                                  _patch(
                                    {'timezone': tz},
                                    okMessage: _s.t(
                                      'Часовой пояс: $tz',
                                      'Timezone updated: $tz',
                                    ),
                                  );
                                },
                        ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _timezone,
                          decoration: InputDecoration(
                            labelText: _s.t('IANA-пояс', 'IANA timezone'),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      FilledButton(
                        onPressed: _saving
                            ? null
                            : () => _patch(
                                {'timezone': _timezone.text.trim()},
                                okMessage: _s.t(
                                  'Часовой пояс сохранён',
                                  'Timezone saved',
                                ),
                              ),
                        child: Text(_s.save),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),

            // 5. Почтовые аккаунты
            SectionCard(
              icon: Icons.alternate_email,
              title: _s.t('Почтовые аккаунты', 'Mail Accounts'),
              trailing: FilledButton.tonal(
                onPressed: widget.onOpenAccounts,
                child: Text(_s.t('Управлять', 'Manage')),
              ),
              child: Text(
                _s.t(
                  'Подключено: ${activeAccounts.isNotEmpty ? activeAccounts.length : st.accountsTotal} · Активных: ${activeAccounts.isNotEmpty ? activeAccounts.where((a) => a.enabled).length : st.accountsEnabled}',
                  'Connected: ${activeAccounts.isNotEmpty ? activeAccounts.length : st.accountsTotal} · Enabled: ${activeAccounts.isNotEmpty ? activeAccounts.where((a) => a.enabled).length : st.accountsEnabled}',
                ),
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ),
            const SizedBox(height: 12),

            // 6. Синхронизация
            SectionCard(
              icon: Icons.sync,
              title: _s.t('Синхронизация', 'Synchronization'),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (final sec in [60, 120, 300, 900, 3600])
                        ChoiceChip(
                          label: Text(
                            sec >= 3600
                                ? _s.t('1 ч', '1h')
                                : _s.t('${sec ~/ 60} мин', '${sec ~/ 60}m'),
                          ),
                          selected: st.defaultSyncIntervalSeconds == sec,
                          onSelected: _saving
                              ? null
                              : (_) {
                                  _syncInterval.text = sec.toString();
                                  _patch({
                                    'sync': {'default_interval_seconds': sec},
                                  });
                                },
                        ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _syncInterval,
                          keyboardType: TextInputType.number,
                          decoration: InputDecoration(
                            labelText: _s.t(
                              'Интервал по умолчанию (30–86400 сек)',
                              'Default interval (30–86400 sec)',
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      FilledButton(
                        onPressed: _saving
                            ? null
                            : () {
                                final sec = int.tryParse(
                                  _syncInterval.text.trim(),
                                );
                                if (sec == null) return;
                                _patch(
                                  {
                                    'sync': {'default_interval_seconds': sec},
                                  },
                                  okMessage: _s.t(
                                    'Интервал сохранён',
                                    'Sync interval saved',
                                  ),
                                );
                              },
                        child: Text(_s.save),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),

            // 7. AI-параметры
            SectionCard(
              icon: Icons.auto_awesome,
              title: _s.t('AI-параметры', 'AI Preferences'),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text(
                      _s.t(
                        'Автоматический ИИ-анализ новых писем',
                        'Auto-analyze incoming mail',
                      ),
                    ),
                    value: st.autoAnalyze,
                    onChanged: _saving
                        ? null
                        : (v) => _patch({
                            'ai': {'auto_analyze': v},
                          }),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    _s.t('Тон черновиков ответов', 'Reply draft tone'),
                    style: theme.textTheme.bodySmall?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (final tone in [
                        ('neutral', _s.t('Нейтральный', 'Neutral')),
                        ('formal', _s.t('Официальный', 'Formal')),
                        ('friendly', _s.t('Дружелюбный', 'Friendly')),
                        ('concise', _s.t('Краткий', 'Concise')),
                      ])
                        ChoiceChip(
                          label: Text(tone.$2),
                          selected: st.replyTone == tone.$1,
                          onSelected: _saving
                              ? null
                              : (_) => _patch({
                                  'ai': {'reply_tone': tone.$1},
                                }),
                        ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _signature,
                          minLines: 1,
                          maxLines: 3,
                          decoration: InputDecoration(
                            labelText: _s.t(
                              'Подпись к черновикам',
                              'Reply signature',
                            ),
                            hintText: _s.t('С уважением, …', 'Best regards, …'),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      FilledButton(
                        onPressed: _saving
                            ? null
                            : () => _patch(
                                {
                                  'ai': {'signature': _signature.text.trim()},
                                },
                                okMessage: _s.t(
                                  'Подпись сохранена',
                                  'Signature saved',
                                ),
                              ),
                        child: Text(_s.save),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),

            // 8. Автоматизация
            SectionCard(
              icon: Icons.bolt_outlined,
              title: _s.t('Автоматизация', 'Automation'),
              child: Column(
                children: [
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text(
                      _s.t(
                        'Фоновая автосинхронизация почты',
                        'Background auto-sync',
                      ),
                    ),
                    subtitle: Text(
                      _s.t(
                        'Управляет постановкой задач sync планировщиком Core',
                        'Controls whether Core scheduler enqueues periodic mail sync jobs',
                      ),
                    ),
                    value: st.autoSyncEnabled,
                    onChanged: _saving
                        ? null
                        : (v) => _patch({
                            'automation': {'auto_sync_enabled': v},
                          }),
                  ),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text(
                      _s.t(
                        'Извлечение встреч при генерации черновика',
                        'Extract meetings during drafting',
                      ),
                    ),
                    value: st.extractMeetings,
                    onChanged: _saving
                        ? null
                        : (v) => _patch({
                            'automation': {'extract_meetings': v},
                          }),
                  ),
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    dense: true,
                    leading: Icon(
                      Icons.verified_user_outlined,
                      color: statusColors(context, 'ok').$2,
                    ),
                    title: Text(
                      _s.t(
                        'Подтверждение перед отправкой: всегда включено',
                        'Send confirmation: always enforced',
                      ),
                    ),
                    subtitle: Text(
                      _s.t(
                        'ИИ никогда не отправляет письма без вашего подтверждения signed preview_token.',
                        'AI never sends mail without your explicit signed preview_token confirmation.',
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),

            // 9. Уведомления
            SectionCard(
              icon: Icons.notifications_outlined,
              title: _s.t('Уведомления', 'Notifications'),
              child: Column(
                children: [
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text(
                      _s.t('Уведомления включены', 'Notifications enabled'),
                    ),
                    value: st.notificationsEnabled,
                    onChanged: _saving
                        ? null
                        : (v) => _patch({
                            'notifications': {'enabled': v},
                          }),
                  ),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text(
                      _s.t('Только срочные письма', 'Urgent emails only'),
                    ),
                    subtitle: Text(
                      _s.t(
                        'Применяется сервером при формировании Outbox-уведомлений',
                        'Enforced server-side on Outbox event importance',
                      ),
                    ),
                    value: st.urgentOnly,
                    onChanged: (_saving || !st.notificationsEnabled)
                        ? null
                        : (v) => _patch({
                            'notifications': {'urgent_only': v},
                          }),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),

            // 10. Тихие часы
            SectionCard(
              icon: Icons.bedtime_outlined,
              title: _s.t('Тихие часы', 'Quiet Hours'),
              child: Column(
                children: [
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text(
                      _s.t('Включить тихие часы', 'Enable quiet hours'),
                    ),
                    subtitle: Text(
                      _s.t(
                        'По часовому поясу ${st.timezone} (поддерживается переход через полночь)',
                        'Evaluated in ${st.timezone} (supports overnight ranges)',
                      ),
                    ),
                    value: st.quietHoursEnabled,
                    onChanged: _saving
                        ? null
                        : (v) => _patch({
                            'notifications': {'quiet_hours_enabled': v},
                          }),
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _quietStart,
                          decoration: InputDecoration(
                            labelText: _s.t('Начало (ЧЧ:ММ)', 'Start (HH:MM)'),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: TextField(
                          controller: _quietEnd,
                          decoration: InputDecoration(
                            labelText: _s.t('Конец (ЧЧ:ММ)', 'End (HH:MM)'),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      FilledButton(
                        onPressed: _saving
                            ? null
                            : () => _patch(
                                {
                                  'notifications': {
                                    'quiet_hours_start': _quietStart.text
                                        .trim(),
                                    'quiet_hours_end': _quietEnd.text.trim(),
                                  },
                                },
                                okMessage: _s.t(
                                  'Тихие часы сохранены',
                                  'Quiet hours saved',
                                ),
                              ),
                        child: Text(_s.save),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),

            // 11. Безопасность
            SectionCard(
              icon: Icons.shield_outlined,
              title: _s.t('Безопасность', 'Security'),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    _s.t(
                      'Смена пароля немедленно отзывает все остальные сессии через auth_version.',
                      'Changing your password immediately revokes all other sessions via auth_version.',
                    ),
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: _curPass,
                    obscureText: true,
                    decoration: InputDecoration(
                      labelText: _s.t('Текущий пароль', 'Current password'),
                    ),
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: _newPass,
                    obscureText: true,
                    decoration: InputDecoration(
                      labelText: _s.t(
                        'Новый пароль (мин. 10 символов)',
                        'New password (min 10 chars)',
                      ),
                    ),
                  ),
                  const SizedBox(height: 10),
                  FilledButton.tonal(
                    onPressed: _saving ? null : _changePassword,
                    child: Text(_s.t('Обновить пароль', 'Update password')),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),

            // 12. Сессии и устройства
            SectionCard(
              icon: Icons.devices_outlined,
              title: _s.t('Сессии и устройства', 'Sessions & Devices'),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (_sessions.isEmpty)
                    Text(
                      _s.t('Текущая сессия активна', 'Current session active'),
                      style: theme.textTheme.bodySmall,
                    )
                  else
                    for (final sess in _sessions)
                      ListTile(
                        contentPadding: EdgeInsets.zero,
                        dense: true,
                        leading: Icon(
                          sess.current ? Icons.verified : Icons.laptop_mac,
                          size: 20,
                        ),
                        title: Row(
                          children: [
                            Flexible(
                              child: Text(
                                sess.deviceLabel,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                            if (sess.current) ...[
                              const SizedBox(width: 8),
                              Pill(
                                label: _s.t('Текущая', 'Current'),
                                bg: statusColors(context, 'ok').$1,
                                fg: statusColors(context, 'ok').$2,
                              ),
                            ],
                          ],
                        ),
                        subtitle: Text(
                          '${_s.t("Создана", "Created")}: ${fullDate(sess.createdAt)}\n${_s.t("Истекает", "Expires")}: ${fullDate(sess.expiresAt)}',
                        ),
                        trailing: TextButton(
                          onPressed: () => _revokeSession(sess),
                          child: Text(_s.t('Отозвать', 'Revoke')),
                        ),
                      ),
                  const Divider(),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      OutlinedButton.icon(
                        onPressed: widget.onLogout,
                        icon: const Icon(Icons.logout, size: 16),
                        label: Text(
                          _s.t('Выйти на этом устройстве', 'Sign out here'),
                        ),
                      ),
                      OutlinedButton.icon(
                        onPressed: widget.onLogoutAll,
                        icon: const Icon(Icons.phonelink_erase, size: 16),
                        label: Text(
                          _s.t(
                            'Выйти на всех устройствах',
                            'Sign out everywhere',
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),

            // 13. Резервное копирование
            SectionCard(
              icon: Icons.backup_outlined,
              title: _s.t('Резервное копирование', 'Backup & Restore'),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (_backup != null) ...[
                    Text(
                      '${_s.t("Схема SQLite Core", "Core SQLite schema")}: v${_backup!.schemaVersion} · '
                      '${_s.t("Писем", "Emails")}: ${_backup!.messagesCount} · '
                      '${_s.t("Событий Outbox", "Outbox events")}: ${_backup!.outboxEvents} · '
                      'DLQ: ${_backup!.deadJobs}',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(height: 8),
                    SelectableText(
                      'CLI: ${_backup!.backupCommand}  |  ${_backup!.restoreCommand}',
                      style: const TextStyle(
                        fontFamily: 'monospace',
                        fontSize: 12,
                      ),
                    ),
                    const SizedBox(height: 10),
                  ],
                  OutlinedButton.icon(
                    onPressed: _exportBackupMetadata,
                    icon: const Icon(Icons.download_outlined, size: 16),
                    label: Text(
                      _s.t(
                        'Экспорт настроек и метаданных (без секретов)',
                        'Export settings & metadata (no secrets)',
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),

            // 14. Информация о приложении
            SectionCard(
              icon: Icons.info_outline,
              title: _s.t('Информация о приложении', 'About & System Health'),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'AI Secretary v0.5.0 · ${_s.t("Сервер", "Server")}: ${widget.api.baseUrl}',
                    style: theme.textTheme.bodyMedium?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    _s.t(
                      'Каналы: Web/Desktop/Android активны · Telegram отключён до отдельного адаптера.',
                      'Channels: Web/Desktop/Android active · Telegram disabled until dedicated adapter.',
                    ),
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                  if (_systemStatus.isNotEmpty) ...[
                    const SizedBox(height: 10),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        for (final entry in _systemStatus.entries)
                          Pill(
                            label: '${entry.key}: ${entry.value}',
                            bg: statusColors(
                              context,
                              entry.value == 'ok' ||
                                      entry.value == 'durable' ||
                                      entry.value == 'enabled'
                                  ? 'ok'
                                  : (entry.value == 'unavailable'
                                        ? 'error'
                                        : 'neutral'),
                            ).$1,
                            fg: statusColors(
                              context,
                              entry.value == 'ok' ||
                                      entry.value == 'durable' ||
                                      entry.value == 'enabled'
                                  ? 'ok'
                                  : (entry.value == 'unavailable'
                                        ? 'error'
                                        : 'neutral'),
                            ).$2,
                          ),
                      ],
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
