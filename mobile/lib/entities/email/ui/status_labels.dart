const _statusLabelsRu = {
  'pending': 'Ждёт решения',
  'drafting': 'Пишу черновик…',
  'draft_ready': 'Черновик готов',
  'draft_failed': 'Черновик не вышел',
  'sending': 'Отправляю…',
  'send_unknown': 'Требует проверки',
  'sent': 'Отправлено',
  'rejected': 'Отклонено',
  'skipped': 'Без ответа',
  'spam': 'Спам',
  'confirmed': 'Подтверждено',
  'done': 'Готово',
  'approved': 'Одобрено',
};

const _statusLabelsEn = {
  'pending': 'Needs decision',
  'drafting': 'Drafting…',
  'draft_ready': 'Draft ready',
  'draft_failed': 'Draft failed',
  'sending': 'Sending…',
  'send_unknown': 'Needs verification',
  'sent': 'Sent',
  'rejected': 'Rejected',
  'skipped': 'Skipped',
  'spam': 'Spam',
  'confirmed': 'Confirmed',
  'done': 'Done',
  'approved': 'Approved',
};

String statusLabel(String status, {bool isEn = false}) =>
    (isEn ? _statusLabelsEn : _statusLabelsRu)[status] ?? status;
