import 'package:material_ui/material_ui.dart';

import '../../../shared/i18n/l10n.dart';
import '../../../entities/user_settings/user_settings.dart';
import '../../../shared/theme/app_tokens.dart';

/// Adaptive navigation shell supporting three responsive layouts:
/// - Compact mobile (< 720px): bottom NavigationBar with 5 destinations
/// - Medium tablet (720–1039px): compact left NavigationRail
/// - Desktop (>= 1040px): extended left sidebar rail with profile & timezone
class AdaptiveWorkspaceScaffold extends StatelessWidget {
  const AdaptiveWorkspaceScaffold({
    super.key,
    required this.selectedIndex,
    required this.onSelectIndex,
    required this.pages,
    required this.pagesKey,
    required this.s,
    required this.login,
    required this.settings,
    required this.waitingCount,
    required this.activeJobsCount,
    required this.deadJobsCount,
    required this.onLogout,
  });

  final int selectedIndex;
  final ValueChanged<int> onSelectIndex;
  final List<Widget> pages;
  final GlobalKey pagesKey;
  final S s;
  final String login;
  final UserSettings settings;
  final int waitingCount;
  final int activeJobsCount;
  final int deadJobsCount;
  final VoidCallback onLogout;

  Widget _badgeIcon(
    BuildContext context,
    IconData icon,
    int count, {
    bool error = false,
  }) {
    if (count <= 0) return Icon(icon);
    final scheme = Theme.of(context).colorScheme;
    return Badge.count(
      count: count,
      backgroundColor: error ? scheme.error : scheme.primary,
      child: Icon(icon),
    );
  }

  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    final scheme = Theme.of(context).colorScheme;
    final jobsCount = deadJobsCount > 0 ? deadJobsCount : activeJobsCount;
    final jobsError = deadJobsCount > 0;
    final displayName = settings.displayName.isNotEmpty
        ? settings.displayName
        : login;
    final initial = displayName.isEmpty
        ? '?'
        : displayName.characters.first.toUpperCase();

    if (width >= AppBreakpoints.medium) {
      final extended = width >= AppBreakpoints.expanded;
      return Scaffold(
        body: Row(
          children: [
            Container(
              width: extended ? 232 : 84,
              decoration: BoxDecoration(
                color: scheme.surfaceContainerLow,
                border: Border(right: BorderSide(color: scheme.outlineVariant)),
              ),
              child: SafeArea(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Padding(
                      padding: EdgeInsets.fromLTRB(
                        extended ? 16 : 0,
                        16,
                        extended ? 16 : 0,
                        14,
                      ),
                      child: Row(
                        mainAxisAlignment: extended
                            ? MainAxisAlignment.start
                            : MainAxisAlignment.center,
                        children: [
                          Container(
                            width: 32,
                            height: 32,
                            decoration: BoxDecoration(
                              color: scheme.primary,
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: Icon(
                              Icons.auto_awesome,
                              size: 16,
                              color: scheme.onPrimary,
                            ),
                          ),
                          if (extended) ...[
                            const SizedBox(width: 10),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    s.appTitle,
                                    style: Theme.of(context)
                                        .textTheme
                                        .titleSmall
                                        ?.copyWith(fontWeight: FontWeight.w800),
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                  Text(
                                    'v0.6.1',
                                    style: TextStyle(
                                      fontSize: 11,
                                      color: scheme.onSurfaceVariant,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                    const Divider(height: 1),
                    Expanded(
                      child: NavigationRail(
                        extended: extended,
                        labelType: extended
                            ? NavigationRailLabelType.none
                            : NavigationRailLabelType.all,
                        selectedIndex: selectedIndex,
                        onDestinationSelected: onSelectIndex,
                        destinations: [
                          NavigationRailDestination(
                            icon: _badgeIcon(
                              context,
                              Icons.inbox_outlined,
                              waitingCount,
                            ),
                            selectedIcon: _badgeIcon(
                              context,
                              Icons.inbox,
                              waitingCount,
                            ),
                            label: Text(s.navInbox),
                          ),
                          NavigationRailDestination(
                            icon: const Icon(Icons.calendar_month_outlined),
                            selectedIcon: const Icon(Icons.calendar_month),
                            label: Text(s.navCalendar),
                          ),
                          NavigationRailDestination(
                            icon: const Icon(Icons.alternate_email),
                            selectedIcon: const Icon(Icons.alternate_email),
                            label: Text(s.navAccounts),
                          ),
                          NavigationRailDestination(
                            icon: _badgeIcon(
                              context,
                              Icons.work_history_outlined,
                              jobsCount,
                              error: jobsError,
                            ),
                            selectedIcon: _badgeIcon(
                              context,
                              Icons.work_history,
                              jobsCount,
                              error: jobsError,
                            ),
                            label: Text(s.navJobs),
                          ),
                          NavigationRailDestination(
                            icon: const Icon(Icons.settings_outlined),
                            selectedIcon: const Icon(Icons.settings),
                            label: Text(s.navSettings),
                          ),
                        ],
                      ),
                    ),
                    const Divider(height: 1),
                    Padding(
                      padding: EdgeInsets.all(extended ? 12 : 8),
                      child: extended
                          ? Row(
                              children: [
                                CircleAvatar(
                                  radius: 16,
                                  backgroundColor: scheme.primary.withValues(
                                    alpha: 0.14,
                                  ),
                                  child: Text(
                                    initial,
                                    style: TextStyle(
                                      color: scheme.primary,
                                      fontWeight: FontWeight.w700,
                                      fontSize: 13,
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 10),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        displayName,
                                        style: const TextStyle(
                                          fontWeight: FontWeight.w600,
                                          fontSize: 13,
                                        ),
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                      Text(
                                        settings.timezone,
                                        style: TextStyle(
                                          fontSize: 11,
                                          color: scheme.onSurfaceVariant,
                                        ),
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                    ],
                                  ),
                                ),
                                IconButton(
                                  tooltip: '${s.logout} ($login)',
                                  icon: const Icon(Icons.logout, size: 18),
                                  onPressed: onLogout,
                                ),
                              ],
                            )
                          : Column(
                              children: [
                                CircleAvatar(
                                  radius: 15,
                                  backgroundColor: scheme.primary.withValues(
                                    alpha: 0.14,
                                  ),
                                  child: Text(
                                    initial,
                                    style: TextStyle(
                                      color: scheme.primary,
                                      fontWeight: FontWeight.w700,
                                      fontSize: 12,
                                    ),
                                  ),
                                ),
                                const SizedBox(height: 4),
                                IconButton(
                                  tooltip: '${s.logout} ($login)',
                                  icon: const Icon(Icons.logout, size: 18),
                                  onPressed: onLogout,
                                ),
                              ],
                            ),
                    ),
                  ],
                ),
              ),
            ),
            Expanded(
              child: IndexedStack(
                key: pagesKey,
                index: selectedIndex,
                children: pages,
              ),
            ),
          ],
        ),
      );
    }

    return Scaffold(
      body: IndexedStack(key: pagesKey, index: selectedIndex, children: pages),
      bottomNavigationBar: Container(
        decoration: BoxDecoration(
          border: Border(top: BorderSide(color: scheme.outlineVariant)),
        ),
        child: NavigationBar(
          selectedIndex: selectedIndex,
          onDestinationSelected: onSelectIndex,
          destinations: [
            NavigationDestination(
              icon: _badgeIcon(context, Icons.inbox_outlined, waitingCount),
              selectedIcon: _badgeIcon(context, Icons.inbox, waitingCount),
              label: s.navInbox,
            ),
            NavigationDestination(
              icon: const Icon(Icons.calendar_month_outlined),
              selectedIcon: const Icon(Icons.calendar_month),
              label: s.navCalendar,
            ),
            NavigationDestination(
              icon: const Icon(Icons.alternate_email),
              label: s.navAccounts,
            ),
            NavigationDestination(
              icon: _badgeIcon(
                context,
                Icons.work_history_outlined,
                jobsCount,
                error: jobsError,
              ),
              selectedIcon: _badgeIcon(
                context,
                Icons.work_history,
                jobsCount,
                error: jobsError,
              ),
              label: s.navJobs,
            ),
            NavigationDestination(
              icon: const Icon(Icons.settings_outlined),
              selectedIcon: const Icon(Icons.settings),
              label: s.navSettings,
            ),
          ],
        ),
      ),
    );
  }
}
