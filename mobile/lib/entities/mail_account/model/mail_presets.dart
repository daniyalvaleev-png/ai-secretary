/// Готовые адреса серверов популярных почтовых служб.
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
