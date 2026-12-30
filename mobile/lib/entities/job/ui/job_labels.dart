String humanDeliveryStatus(String status, {bool isEn = false}) =>
    switch (status) {
      'pending' => isEn ? 'Pending' : 'Ожидает',
      'delivered' => isEn ? 'Delivered' : 'Доставлено',
      'failed' => isEn ? 'Failed' : 'Ошибка',
      'dead' => isEn ? 'Dead letter' : 'DLQ',
      'ok' => isEn ? 'Success' : 'Успешно',
      'retrying' => isEn ? 'Retrying' : 'Повтор',
      _ => status,
    };

String humanJobKind(String kind, {bool isEn = false}) => switch (kind) {
  'sync' => isEn ? 'Mail sync' : 'Синхронизация почты',
  'analysis' => isEn ? 'AI analysis' : 'ИИ-анализ письма',
  'draft' => isEn ? 'Draft generation' : 'Подготовка черновика',
  'send' => isEn ? 'Send reply' : 'Отправка ответа',
  'calendar_message' =>
    isEn ? 'Add email to calendar' : 'Встреча из письма в календарь',
  'calendar_create' => isEn ? 'Create calendar event' : 'Создание события',
  'calendar_update' => isEn ? 'Update calendar event' : 'Изменение события',
  'calendar_delete' => isEn ? 'Delete calendar event' : 'Удаление события',
  _ => kind,
};

String humanJobStatus(String status, {bool isEn = false}) => switch (status) {
  'pending' => isEn ? 'Queued' : 'Ожидает',
  'running' => isEn ? 'Running' : 'Выполняется',
  'retrying' => isEn ? 'Retrying' : 'Повтор',
  'completed' => isEn ? 'Completed' : 'Завершено',
  'failed' => isEn ? 'Failed' : 'Ошибка',
  'dead' => isEn ? 'Dead letter' : 'DLQ (остановлено)',
  _ => status,
};

String humanErrorCode(String code, {bool isEn = false}) => switch (code) {
  '' => '',
  'ai_unavailable' =>
    isEn
        ? 'Local AI (Ollama) was unreachable. The task retries automatically once Ollama is back.'
        : 'Локальный ИИ (Ollama) недоступен. Задача повторится автоматически после восстановления Ollama.',
  'agent_unavailable' =>
    isEn
        ? 'Draft Agent did not respond in time. Retry or check Agent health in Settings.'
        : 'Сервис агента черновиков не ответил. Повторите попытку или проверьте статус в Настройках.',
  'calendar_unavailable' =>
    isEn
        ? 'Calendar MCP is unavailable. Verify the local calendar service is running.'
        : 'Сервис календаря недоступен. Проверьте, запущен ли локальный Calendar MCP.',
  'calendar_conflict' =>
    isEn
        ? 'Time slot conflicts with another event in your calendar.'
        : 'Выбранное время пересекается с другим событием в вашем календаре.',
  'calendar_outcome_unknown' =>
    isEn
        ? 'Calendar response was lost after sending the request. Check your calendar before retrying.'
        : 'Ответ календаря потерян после отправки запроса. Проверьте календарь перед повтором.',
  'send_unknown' =>
    isEn
        ? 'SMTP dispatch outcome is uncertain. Check your Sent folder before trying again to avoid duplicates.'
        : 'Результат отправки по SMTP неизвестен. Проверьте папку «Отправленные», чтобы не отправить письмо дважды.',
  'lease_expired' =>
    isEn
        ? 'Worker lease expired (e.g. Core restarted mid-task). Safe tasks retry automatically; external writes pause for verification.'
        : 'Истекла аренда воркера (например, при перезапуске Core). Безопасные задачи возобновляются сами; внешние отправки требуют проверки.',
  'cancelled' =>
    isEn
        ? 'Task was cancelled by user or account update.'
        : 'Задача отменена пользователем или обновлением аккаунта.',
  'session_revoked' =>
    isEn
        ? 'Session expired or was revoked during execution.'
        : 'Сессия истекла или была отозвана во время выполнения.',
  'account_changed' =>
    isEn ? 'Mail account configuration changed while the task was queued.' : 'Конфигурация почтового аккаунта изменилась во время выполнения задачи.',
  'resource_changed' =>
    isEn
        ? 'Email was modified or deleted before completion.'
        : 'Письмо было изменено или удалено до завершения задачи.',
  'draft_invalid' =>
    isEn
        ? 'Generated draft failed safety/quality checks. Try redrafting or write manually.'
        : 'Сгенерированный черновик не прошёл проверку безопасности. Попробуйте переписать или отредактируйте вручную.',
  'sync_disabled' =>
    isEn
        ? 'IMAP synchronization is disabled on Core.'
        : 'Синхронизация IMAP выключена в конфигурации Core.',
  'send_disabled' =>
    isEn
        ? 'SMTP sending is disabled on Core.'
        : 'Отправка SMTP выключена в конфигурации Core.',
  _ => code,
};
