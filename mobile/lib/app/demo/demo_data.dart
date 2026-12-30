import '../../entities/calendar_event/calendar_event.dart';
import '../../entities/email/email.dart';
import '../../entities/job/job.dart';
import '../../entities/mail_account/mail_account.dart';
import '../../entities/user_settings/user_settings.dart';
import '../../shared/i18n/dates.dart';

const demoLogin = 'demo';
const demoReply = 'Добрый день! Да, это время мне подходит.';

UserSettings demoSettings() => UserSettings(
  displayName: 'Гость',
  onboardingCompleted: true,
  accountsTotal: 1,
  accountsEnabled: 1,
);

MailAccount demoAccount() => MailAccount(
  id: 1,
  provider: 'imap',
  displayName: 'Рабочая почта',
  sender: 'me@company.example',
  isDefault: true,
  imapHost: 'imap.company.example',
  imapUsername: 'me@company.example',
  hasImapPassword: true,
  smtpHost: 'smtp.company.example',
  smtpUsername: 'me@company.example',
  hasSmtpPassword: true,
  sync: AccountSyncState(syncedMessages: 6),
);

String _dayAhead(DateTime now, int days, String time) =>
    '${isoDate(now.add(Duration(days: days)))} $time';

List<CalendarEvent> demoCalendar(DateTime now) => [
  CalendarEvent(
    id: 'standup',
    title: 'Планёрка',
    start: _dayAhead(now, 0, '10:00'),
    end: _dayAhead(now, 0, '10:30'),
    weekday: '',
  ),
  CalendarEvent(
    id: 'dentist',
    title: 'Стоматолог',
    start: _dayAhead(now, 1, '18:00'),
    end: _dayAhead(now, 1, '19:00'),
    weekday: '',
  ),
];

Email _email(
  int uid, {
  required DateTime receivedAt,
  required String from,
  required String subject,
  required String body,
  String urgency = 'средняя',
  String advice = '',
  String status = 'pending',
  String draft = '',
  String suspicion = '',
  String meetingTitle = '',
  String meetingStart = '',
  String meetingEnd = '',
  String calendarNote = '',
}) => Email(
  uid: uid,
  accountId: 1,
  from: from,
  subject: subject,
  body: body,
  receivedAt: receivedAt,
  urgency: urgency,
  suggestedAction: advice,
  status: status,
  draft: draft,
  suspicious: suspicion.isNotEmpty,
  suspicionReason: suspicion,
  meetingTitle: meetingTitle,
  meetingStart: meetingStart,
  meetingEnd: meetingEnd,
  calendarNote: calendarNote,
  calendarEventId: '',
);

/// По письму на каждую ситуацию, которую умеет приложение.
List<Email> demoEmails(DateTime now) => [
  _email(
    101,
    receivedAt: now.subtract(const Duration(minutes: 4)),
    from: 'Анна Смирнова <anna@company.example>',
    subject: 'Созвон по проекту',
    body: 'Добрый день!\n\nДавайте созвонимся завтра в 15:00 и обсудим сроки. Удобно ли вам?',
    urgency: 'высокая',
    advice: 'Подтвердить созвон или предложить другое время.',
  ),
  _email(
    102,
    receivedAt: now.subtract(const Duration(minutes: 50)),
    from: 'misha@mail.example',
    subject: 'Кино',
    body: 'Погнали послезавтра в кино в 19:00?',
    advice: 'Ответить другу.',
    status: 'draft_ready',
    draft: 'Привет! Давай, в 19:00 мне удобно.',
    meetingTitle: 'Кино с Мишей',
    meetingStart: _dayAhead(now, 2, '19:00'),
    meetingEnd: _dayAhead(now, 2, '21:00'),
    calendarNote: 'Календарь: послезавтра в 19:00 свободно.',
  ),
  _email(
    103,
    receivedAt: now.subtract(const Duration(hours: 3)),
    from: 'security@bank-verify.example',
    subject: 'Ваш аккаунт будет заблокирован',
    body: 'Чтобы избежать блокировки, срочно введите данные карты по ссылке.',
    suspicion: 'Просят данные карты и давят срочностью',
    advice: 'Ничего не делать.',
  ),
  _email(
    104,
    receivedAt: now.subtract(const Duration(hours: 26)),
    from: 'Кадры <hr@company.example>',
    subject: 'График отпусков',
    body: 'Пришлите, пожалуйста, желаемые даты отпуска до пятницы.',
    status: 'draft_failed',
  ),
  _email(
    105,
    receivedAt: now.subtract(const Duration(hours: 50)),
    from: 'director@firma.example',
    subject: 'Презентация',
    body: 'Когда пришлёте презентацию?',
    status: 'sent',
    draft: 'Здравствуйте! Уточню и сегодня напишу точный срок.',
  ),
  _email(
    106,
    receivedAt: now.subtract(const Duration(hours: 72)),
    from: 'bomber@evil.example',
    subject: 'Письмо №42',
    body: 'купи купи купи',
    urgency: 'низкая',
    status: 'spam',
    suspicion: '42 письма за час с одного адреса',
  ),
];

/// Письмо, которое «приходит», пока приложение открыто.
Email demoIncomingEmail(DateTime now) => _email(
  107,
  receivedAt: now,
  from: 'Олег Иванов <oleg@company.example>',
  subject: 'Можно перенести встречу?',
  body: 'Привет! Не успеваю к десяти, давай в полдень?',
  urgency: 'высокая',
  advice: 'Согласиться или предложить другое время.',
);

List<DurableJob> demoJobs(DateTime now) {
  DurableJob job(int id, String kind, int minutesAgo) {
    final time = now.subtract(Duration(minutes: minutesAgo));
    return DurableJob(
      id: id,
      kind: kind,
      status: 'completed',
      attempts: 1,
      maxAttempts: 3,
      createdAtMs: time.millisecondsSinceEpoch,
      updatedAtMs: time.millisecondsSinceEpoch,
    );
  }

  return [job(3, 'draft', 50), job(2, 'analysis', 51), job(1, 'sync', 52)];
}
