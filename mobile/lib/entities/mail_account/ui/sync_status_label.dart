String humanSyncStatus(String status, {bool isEn = false}) => switch (status) {
  'idle' => isEn ? 'Active' : 'Готов',
  'syncing' => isEn ? 'Syncing…' : 'Синхронизация…',
  'error' => isEn ? 'Sync error' : 'Ошибка',
  'disabled' => isEn ? 'Paused' : 'Приостановлен',
  _ => status,
};
