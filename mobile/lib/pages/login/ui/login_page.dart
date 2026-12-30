import 'package:material_ui/material_ui.dart';

import '../../../entities/session/session.dart';
import '../../../shared/i18n/l10n.dart';
import '../../../shared/ui/dialogs.dart';
import '../../../shared/ui/layout_primitives.dart';
import '../model/login_controller.dart';

/// Вход, а при первом запуске сервера — создание владельца.
class LoginPage extends StatefulWidget {
  const LoginPage({
    super.key,
    required this.auth,
    required this.onSignedIn,
    this.onOpenDemo,
  });

  final AuthRepository auth;

  /// Ошибка отсюда означает, что сессию не удалось запомнить на устройстве.
  final Future<void> Function(String login) onSignedIn;

  /// Показ приложения без сервера. `null` — режим недоступен.
  final VoidCallback? onOpenDemo;

  @override
  State<LoginPage> createState() => _LoginPageState();
}

class _LoginPageState extends State<LoginPage> {
  late final _controller = LoginController(
    widget.auth,
    onSignedIn: widget.onSignedIn,
  );
  late final _server = TextEditingController(text: widget.auth.serverAddress);
  final _login = TextEditingController();
  final _password = TextEditingController();
  final _repeatedPassword = TextEditingController();
  final _setupCode = TextEditingController();

  /// До входа настройки пользователя неизвестны, поэтому язык выбирают здесь.
  S _s = const S(false);
  bool _showServer = false;
  bool _hidePassword = true;

  @override
  void dispose() {
    for (final field in [
      _login,
      _password,
      _repeatedPassword,
      _setupCode,
      _server,
    ]) {
      field.dispose();
    }
    _controller.dispose();
    super.dispose();
  }

  void _submit() => _controller.submit(
    login: _login.text,
    password: _password.text,
    server: _server.text,
    repeatedPassword: _repeatedPassword.text,
    setupCode: _setupCode.text,
  );

  @override
  Widget build(BuildContext context) {
    final compact = MediaQuery.sizeOf(context).width < 380;
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: EdgeInsets.all(compact ? 14 : 24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 400),
              child: Card(
                child: Padding(
                  padding: EdgeInsets.all(compact ? 18 : 28),
                  child: AutofillGroup(
                    child: ListenableBuilder(
                      listenable: _controller,
                      builder: (context, _) => Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          ..._header(context),
                          const SizedBox(height: 24),
                          ..._fields(),
                          if (_controller.error != null) ...[
                            const SizedBox(height: 14),
                            InlineAlert(message: _controller.error!.of(_s)),
                          ],
                          const SizedBox(height: 20),
                          ..._buttons(context),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  List<Widget> _header(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return [
      Center(
        child: Container(
          width: 44,
          height: 44,
          decoration: BoxDecoration(
            color: colors.primary,
            borderRadius: BorderRadius.circular(11),
          ),
          child: Icon(Icons.auto_awesome, color: colors.onPrimary, size: 22),
        ),
      ),
      Align(
        alignment: Alignment.centerRight,
        child: TextButton(
          onPressed: _controller.loading
              ? null
              : () => setState(() => _s = S(!_s.isEn)),
          child: Text(_s.isEn ? 'Русский' : 'English'),
        ),
      ),
      const SizedBox(height: 18),
      Text(
        _s.appTitle,
        textAlign: TextAlign.center,
        style: theme.textTheme.headlineSmall?.copyWith(
          fontWeight: FontWeight.w800,
          letterSpacing: -0.4,
        ),
      ),
      const SizedBox(height: 6),
      Text(
        _controller.registering
            ? _s.t(
                'Первый запуск: создайте аккаунт владельца',
                'First run: create the owner account',
              )
            : _s.t(
                'Локальный AI-ассистент для почты, календаря и задач',
                'Local AI assistant for email, calendar and jobs',
              ),
        textAlign: TextAlign.center,
        style: theme.textTheme.bodyMedium?.copyWith(
          color: colors.onSurfaceVariant,
        ),
      ),
    ];
  }

  List<Widget> _fields() {
    const gap = SizedBox(height: 12);
    final registering = _controller.registering;
    return [
      TextField(
        controller: _login,
        decoration: InputDecoration(
          labelText: _s.t('Логин', 'Login'),
          prefixIcon: const Icon(Icons.person_outline, size: 20),
        ),
        autofillHints: const [AutofillHints.username],
        textInputAction: TextInputAction.next,
      ),
      gap,
      TextField(
        controller: _password,
        decoration: InputDecoration(
          labelText: _s.t('Пароль', 'Password'),
          helperText: registering
              ? _s.t('Минимум 10 символов', 'At least 10 characters')
              : null,
          prefixIcon: const Icon(Icons.lock_outline, size: 20),
          suffixIcon: IconButton(
            tooltip: _hidePassword
                ? _s.t('Показать пароль', 'Show password')
                : _s.t('Скрыть пароль', 'Hide password'),
            icon: Icon(
              _hidePassword
                  ? Icons.visibility_outlined
                  : Icons.visibility_off_outlined,
              size: 20,
            ),
            onPressed: () => setState(() => _hidePassword = !_hidePassword),
          ),
        ),
        obscureText: _hidePassword,
        autofillHints: const [AutofillHints.password],
        textInputAction: registering
            ? TextInputAction.next
            : TextInputAction.done,
        onSubmitted: registering ? null : (_) => _submit(),
      ),
      if (registering) ...[
        gap,
        TextField(
          controller: _setupCode,
          obscureText: true,
          decoration: InputDecoration(
            labelText: _s.t('Код настройки', 'Setup code'),
            helperText: _s.t(
              'Из файла setup.code (действует 15 мин)',
              'From setup.code (valid 15 min)',
            ),
            prefixIcon: const Icon(Icons.vpn_key_outlined, size: 20),
          ),
        ),
        gap,
        TextField(
          controller: _repeatedPassword,
          decoration: InputDecoration(
            labelText: _s.t('Повторите пароль', 'Repeat password'),
            prefixIcon: const Icon(Icons.lock_reset, size: 20),
          ),
          obscureText: _hidePassword,
          onSubmitted: (_) => _submit(),
        ),
      ],
      if (_showServer) ...[
        gap,
        TextField(
          controller: _server,
          decoration: InputDecoration(
            labelText: _s.t('Адрес сервера', 'Server address'),
            helperText: _s.t(
              'Например, http://127.0.0.1:8080',
              'e.g. http://127.0.0.1:8080',
            ),
            prefixIcon: const Icon(Icons.dns_outlined, size: 20),
          ),
          keyboardType: TextInputType.url,
          onSubmitted: (_) => _submit(),
        ),
      ],
    ];
  }

  List<Widget> _buttons(BuildContext context) {
    final c = _controller;
    final muted = TextButton.styleFrom(
      foregroundColor: Theme.of(context).colorScheme.onSurfaceVariant,
    );
    return [
      FilledButton(
        onPressed: c.loading ? null : _submit,
        style: FilledButton.styleFrom(minimumSize: const Size(0, 48)),
        child: c.loading
            ? const ButtonSpinner(size: 18)
            : Text(
                c.registering
                    ? _s.t('Создать владельца', 'Create owner')
                    : _s.t('Войти', 'Sign in'),
              ),
      ),
      const SizedBox(height: 8),
      TextButton(
        onPressed: c.loading
            ? null
            : c.registering
            ? c.cancelRegistration
            : () => c.startRegistration(server: _server.text),
        child: Text(_registrationLabel(), textAlign: TextAlign.center),
      ),
      if (widget.onOpenDemo != null)
        TextButton(
          onPressed: c.loading ? null : widget.onOpenDemo,
          child: Text(
            _s.t('Посмотреть без сервера', 'Try without a server'),
            textAlign: TextAlign.center,
          ),
        ),
      const SizedBox(height: 6),
      TextButton(
        onPressed: () => setState(() => _showServer = !_showServer),
        style: muted,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.dns_outlined, size: 16),
            const SizedBox(width: 6),
            Flexible(
              child: Text(
                _showServer
                    ? _s.t('Скрыть адрес сервера', 'Hide server address')
                    : '${_s.t('Сервер', 'Server')}: ${c.serverAddress}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ],
        ),
      ),
    ];
  }

  String _registrationLabel() {
    if (_controller.registering) {
      return _s.t('У меня уже есть аккаунт', 'I already have an account');
    }
    return _controller.canRegister
        ? _s.t('Создать первого владельца', 'Create first owner')
        : _s.t('Первый запуск? Создать владельца', 'First run? Create owner');
  }
}
