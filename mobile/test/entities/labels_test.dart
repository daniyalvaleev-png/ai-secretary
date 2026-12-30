import 'package:flutter_test/flutter_test.dart';
import 'package:secretary_app/entities/email/email.dart';
import 'package:secretary_app/entities/job/job.dart';
import 'package:secretary_app/entities/mail_account/mail_account.dart';
import 'package:secretary_app/shared/i18n/dates.dart';

void main() {
  /// У каждого известного кода есть подпись на обоих языках, и они разные.
  void hasLabels(
    String name,
    String Function(String code, {bool isEn}) label,
    List<String> codes,
  ) => test(name, () {
    for (final code in codes) {
      final ru = label(code);
      final en = label(code, isEn: true);
      expect(ru, isNot(code), reason: code);
      expect(ru, matches('[А-Яа-я]'), reason: code);
      expect(en, isNot(matches('[А-Яа-я]')), reason: code);
    }
    expect(label('новый_код'), 'новый_код');
  });

  hasLabels('состояния письма', statusLabel, [
    'pending',
    'drafting',
    'draft_ready',
    'sending',
    'send_unknown',
    'sent',
    'spam',
  ]);
  hasLabels('состояния ящика', humanSyncStatus, [
    'idle',
    'syncing',
    'error',
    'disabled',
  ]);
  hasLabels('виды задач', humanJobKind, [
    'sync',
    'analysis',
    'draft',
    'send',
    'calendar_message',
    'calendar_create',
    'calendar_update',
    'calendar_delete',
  ]);
  hasLabels('состояния задач', humanJobStatus, [
    'pending',
    'running',
    'retrying',
    'completed',
    'failed',
    'dead',
  ]);
  hasLabels('состояния доставки', humanDeliveryStatus, [
    'pending',
    'delivered',
    'failed',
    'ok',
    'retrying',
  ]);
  hasLabels('причины ошибок', humanErrorCode, [
    'ai_unavailable',
    'agent_unavailable',
    'calendar_unavailable',
    'calendar_conflict',
    'calendar_outcome_unknown',
    'send_unknown',
    'lease_expired',
    'cancelled',
    'session_revoked',
    'account_changed',
    'resource_changed',
    'draft_invalid',
    'sync_disabled',
    'send_disabled',
  ]);

  test('даты читаются по-человечески', () {
    final now = DateTime(2026, 11, 16, 12);
    final yesterday = DateTime(2026, 11, 15, 9, 5);
    final june = DateTime(2026, 6, 1, 9, 5);
    expect(shortDate(null), '');
    expect(fullDate(null), '');
    expect(shortDate(now, now: now, isEn: true), 'just now');
    expect(shortDate(yesterday, now: now), 'вчера');
    expect(shortDate(june, now: now), '1 июня');
    expect(shortDate(june, now: now, isEn: true), 'Jun 1');
    expect(shortDate(DateTime(2025, 6), now: now), '01.06.2025');
    expect(fullDate(yesterday, now: now), 'вчера в 09:05');
    expect(fullDate(june, now: now), '1 июня в 09:05');
    expect(fullDate(june, now: now, isEn: true), 'June 1 at 09:05');
    expect(dayTitle(yesterday, now: now), 'Вчера, 15 ноября');
    expect(dayTitle(yesterday, now: now, isEn: true), 'Yesterday, November 15');
    expect(dayTitle(june, now: now), 'Понедельник, 1 июня');
    expect(dayTitle(june, now: now, isEn: true), 'Monday, June 1');
    expect(
      dayTitle(DateTime(2026, 11, 17), now: now, isEn: true),
      'Tomorrow, November 17',
    );
    expect(isoDate(june), '2026-06-01');
    expect(formatEpochMs(0), '—');
    expect(formatEpochMs(june.millisecondsSinceEpoch), isNot('—'));
  });
}
