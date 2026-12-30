import '../di/app_dependencies.dart';
import 'demo_repositories.dart';
import 'demo_server.dart';

/// Те же экраны и та же логика, но данные — из памяти.
AppDependencies demoDependencies() {
  final server = DemoServer();
  final drafts = DemoLocalDrafts();
  return AppDependencies(
    auth: DemoAuthRepository(server),
    settings: DemoSettingsRepository(server),
    accounts: DemoMailAccountRepository(server),
    emails: DemoEmailRepository(server),
    calendar: DemoCalendarRepository(server),
    jobs: DemoJobRepository(),
    system: DemoSystemRepository(server),
    telegram: const DemoTelegramRepository(),
    events: DemoEventFeed(server),
    notifier: const SilentNotifier(),
    draftsOf: (_) => drafts,
    cursorsOf: (_) => null,
    isDemo: true,
  );
}
