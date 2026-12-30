import '../../entities/app_event/api/http_event_feed.dart';
import '../../entities/app_event/api/prefs_event_cursor_store.dart';
import '../../entities/app_event/app_event.dart';
import '../../entities/calendar_event/api/http_calendar_repository.dart';
import '../../entities/calendar_event/calendar_event.dart';
import '../../entities/email/api/http_email_repository.dart';
import '../../entities/email/api/secure_local_drafts.dart';
import '../../entities/email/email.dart';
import '../../entities/job/api/http_job_repository.dart';
import '../../entities/job/job.dart';
import '../../entities/mail_account/api/http_mail_account_repository.dart';
import '../../entities/mail_account/mail_account.dart';
import '../../entities/session/api/http_auth_repository.dart';
import '../../entities/session/session.dart';
import '../../entities/system/api/http_system_repository.dart';
import '../../entities/system/system.dart';
import '../../entities/telegram/api/http_telegram_repository.dart';
import '../../entities/telegram/telegram.dart';
import '../../entities/user_settings/api/http_settings_repository.dart';
import '../../entities/user_settings/user_settings.dart';
import '../../shared/api/api_client.dart';
import '../../shared/notifications/notifier.dart';
import '../../shared/notifications/system_notifications.dart';

/// Единственное место, где решается, откуда приложение берёт данные.
///
/// Экраны и их логика видят только интерфейсы, поэтому показ без сервера — это
/// просто другой набор реализаций, см. `app/demo`.
class AppDependencies {
  const AppDependencies({
    required this.auth,
    required this.settings,
    required this.accounts,
    required this.emails,
    required this.calendar,
    required this.jobs,
    required this.system,
    required this.telegram,
    required this.events,
    required this.notifier,
    required this.draftsOf,
    required this.cursorsOf,
    this.isDemo = false,
  });

  factory AppDependencies.http(ApiClient api) => AppDependencies(
    auth: HttpAuthRepository(api),
    settings: HttpSettingsRepository(api),
    accounts: HttpMailAccountRepository(api),
    emails: HttpEmailRepository(api),
    calendar: HttpCalendarRepository(api),
    jobs: HttpJobRepository(api),
    system: HttpSystemRepository(api),
    telegram: HttpTelegramRepository(api),
    events: HttpEventFeed(api),
    notifier: SystemNotifications.instance,
    draftsOf: (login) => SecureLocalDrafts(
      scope: api.storageScope,
      serverAddress: api.baseUrl,
      login: login,
    ),
    cursorsOf: (login) =>
        PrefsEventCursorStore(scope: api.storageScope, login: login),
  );

  final AuthRepository auth;
  final SettingsRepository settings;
  final MailAccountRepository accounts;
  final EmailRepository emails;
  final CalendarRepository calendar;
  final JobRepository jobs;
  final SystemRepository system;
  final TelegramRepository telegram;
  final EventFeed events;
  final Notifier notifier;

  /// Данные устройства у каждого владельца свои, поэтому создаются после входа.
  final LocalDrafts Function(String login) draftsOf;
  final EventCursorStore? Function(String login) cursorsOf;

  final bool isDemo;
}
