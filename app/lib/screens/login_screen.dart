import 'package:material_ui/material_ui.dart';

import '../api.dart';
import '../ui.dart';

class LoginScreen extends StatefulWidget {
  const LoginScreen({super.key, required this.api, required this.onLoggedIn});

  final ApiClient api;
  final Future<void> Function(String login) onLoggedIn;

  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen> {
  final _login = TextEditingController();
  final _password = TextEditingController();
  final _confirmPassword = TextEditingController();
  final _setupCode = TextEditingController();
  late final _server = TextEditingController(text: widget.api.baseUrl);
  bool _english = false;
  String tr(String ru, String en) => _english ? en : ru;
  bool _loading = false;
  bool _showServer = false;
  bool _hidePassword = true;
  bool _canRegisterOwner = false;
  bool _registerMode = false;
  String? _error;

  Future<void> _toggleRegisterMode() async {
    if (_registerMode) {
      setState(() {
        _registerMode = false;
        _error = null;
      });
      return;
    }
    final server = ApiClient.normalizeUrl(_server.text);
    if (server.isNotEmpty) widget.api.baseUrl = server;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final status = await widget.api.setupStatus();
      if (!mounted) return;
      if (status.initialized) {
        setState(() {
          _error = tr(
            'Владелец уже создан на этом сервере — выполните вход',
            'An owner already exists. Sign in.',
          );
        });
      } else {
        setState(() {
          _canRegisterOwner = true;
          _registerMode = true;
        });
      }
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } catch (_) {
      if (mounted) {
        setState(
          () => _error = "Не удалось открыть защищённое хранилище / Protected storage unavailable",
        );
      }
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  void dispose() {
    _login.dispose();
    _password.dispose();
    _confirmPassword.dispose();
    _setupCode.dispose();
    _server.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_loading) return;
    final loginText = _login.text.trim();
    final passText = _password.text;
    if (loginText.isEmpty || passText.isEmpty) {
      setState(
        () => _error = tr('Введи логин и пароль', 'Enter login and password'),
      );
      return;
    }
    if (_registerMode) {
      if (passText.runes.length < 10) {
        setState(
          () => _error = tr(
            'Пароль должен быть не короче 10 символов',
            'Use at least 10 characters',
          ),
        );
        return;
      }
      if (passText != _confirmPassword.text) {
        setState(
          () => _error = tr('Пароли не совпадают', 'Passwords do not match'),
        );
        return;
      }
    }
    final server = ApiClient.normalizeUrl(_server.text);
    if (server.isNotEmpty) widget.api.baseUrl = server;

    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final login = _registerMode
          ? await widget.api.setupOwner(
              loginText,
              passText,
              _setupCode.text.trim(),
            )
          : await widget.api.login(loginText, passText);
      if (mounted) await widget.onLoggedIn(login);
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } catch (_) {
      if (mounted) {
        setState(
          () => _error = "Не удалось открыть защищённое хранилище / Protected storage unavailable",
        );
      }
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    return Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 400),
              child: Card(
                child: Padding(
                  padding: const EdgeInsets.all(28),
                  child: AutofillGroup(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Container(
                              width: 44,
                              height: 44,
                              decoration: BoxDecoration(
                                color: scheme.primary,
                                borderRadius: BorderRadius.circular(11),
                              ),
                              child: Icon(
                                Icons.auto_awesome,
                                color: scheme.onPrimary,
                                size: 22,
                              ),
                            ),
                          ],
                        ),
                        Align(
                          alignment: Alignment.centerRight,
                          child: TextButton(
                            onPressed: _loading
                                ? null
                                : () => setState(() => _english = !_english),
                            child: Text(_english ? 'Русский' : 'English'),
                          ),
                        ),
                        const SizedBox(height: 18),
                        Text(
                          tr('ИИ-секретарь', 'AI Secretary'),
                          textAlign: TextAlign.center,
                          style: theme.textTheme.headlineSmall?.copyWith(
                            fontWeight: FontWeight.w800,
                            letterSpacing: -0.4,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          _registerMode
                              ? tr(
                                  'Первый запуск: создайте аккаунт владельца',
                                  'First run: create the owner account',
                                )
                              : tr(
                                  'Локальный AI-ассистент для почты, календаря и задач',
                                  'Local AI assistant for email, calendar and jobs',
                                ),
                          textAlign: TextAlign.center,
                          style: theme.textTheme.bodyMedium?.copyWith(
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                        const SizedBox(height: 24),
                        TextField(
                          controller: _login,
                          decoration: InputDecoration(
                            labelText: tr('Логин', 'Login'),
                            prefixIcon: const Icon(
                              Icons.person_outline,
                              size: 20,
                            ),
                          ),
                          autofillHints: const [AutofillHints.username],
                          textInputAction: TextInputAction.next,
                        ),
                        const SizedBox(height: 12),
                        TextField(
                          controller: _password,
                          decoration: InputDecoration(
                            labelText: tr('Пароль', 'Password'),
                            helperText: _registerMode
                                ? tr(
                                    'Минимум 10 символов',
                                    'At least 10 characters',
                                  )
                                : null,
                            prefixIcon: const Icon(
                              Icons.lock_outline,
                              size: 20,
                            ),
                            suffixIcon: IconButton(
                              tooltip: _hidePassword
                                  ? tr('Показать пароль', 'Show password')
                                  : tr('Скрыть пароль', 'Hide password'),
                              icon: Icon(
                                _hidePassword
                                    ? Icons.visibility_outlined
                                    : Icons.visibility_off_outlined,
                                size: 20,
                              ),
                              onPressed: () => setState(
                                () => _hidePassword = !_hidePassword,
                              ),
                            ),
                          ),
                          obscureText: _hidePassword,
                          autofillHints: const [AutofillHints.password],
                          textInputAction: _registerMode
                              ? TextInputAction.next
                              : TextInputAction.done,
                          onSubmitted: _registerMode ? null : (_) => _submit(),
                        ),
                        if (_registerMode) ...[
                          TextField(
                            controller: _setupCode,
                            obscureText: true,
                            decoration: InputDecoration(
                              labelText: "Код настройки / Setup code",
                              helperText: "setup.code (15 min)",
                            ),
                          ),
                          const SizedBox(height: 12),
                          TextField(
                            controller: _confirmPassword,
                            decoration: InputDecoration(
                              labelText: tr(
                                'Повторите пароль',
                                'Repeat password',
                              ),
                              prefixIcon: const Icon(
                                Icons.lock_reset,
                                size: 20,
                              ),
                            ),
                            obscureText: _hidePassword,
                            onSubmitted: (_) => _submit(),
                          ),
                        ],
                        if (_showServer) ...[
                          const SizedBox(height: 12),
                          TextField(
                            controller: _server,
                            decoration: InputDecoration(
                              labelText: tr('Адрес сервера', 'Server address'),
                              helperText: 'Например, http://127.0.0.1:8080',
                              prefixIcon: Icon(Icons.dns_outlined, size: 20),
                            ),
                            keyboardType: TextInputType.url,
                            onSubmitted: (_) => _submit(),
                          ),
                        ],
                        if (_error != null) ...[
                          const SizedBox(height: 14),
                          InlineAlert(message: _error!),
                        ],
                        const SizedBox(height: 20),
                        FilledButton(
                          onPressed: _loading ? null : _submit,
                          style: FilledButton.styleFrom(
                            minimumSize: const Size(0, 48),
                          ),
                          child: _loading
                              ? const SizedBox(
                                  height: 18,
                                  width: 18,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                  ),
                                )
                              : Text(
                                  _registerMode
                                      ? tr('Создать владельца', 'Create owner')
                                      : tr('Войти', 'Sign in'),
                                ),
                        ),
                        const SizedBox(height: 8),
                        TextButton(
                          onPressed: _loading ? null : _toggleRegisterMode,
                          child: Text(
                            _registerMode
                                ? 'У меня уже есть аккаунт'
                                : (_canRegisterOwner
                                      ? tr(
                                          'Создать первого владельца',
                                          'Create first owner',
                                        )
                                      : tr(
                                          'Первый запуск? Создать владельца',
                                          'First run? Create owner',
                                        )),
                          ),
                        ),
                        const SizedBox(height: 6),
                        TextButton.icon(
                          onPressed: () =>
                              setState(() => _showServer = !_showServer),
                          icon: const Icon(Icons.dns_outlined, size: 16),
                          label: Text(
                            _showServer
                                ? tr(
                                    'Скрыть адрес сервера',
                                    'Hide server address',
                                  )
                                : '${tr('Сервер', 'Server')}: ${widget.api.baseUrl}',
                            overflow: TextOverflow.ellipsis,
                          ),
                          style: TextButton.styleFrom(
                            foregroundColor: scheme.onSurfaceVariant,
                          ),
                        ),
                      ],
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
}
