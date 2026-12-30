/// Bilingual localization helper (Russian / English) driven by server UserSettings.language.
class S {
  const S(this.isEn);

  factory S.fromLanguage(String? lang) =>
      S((lang ?? 'ru').toLowerCase().startsWith('en'));

  final bool isEn;

  String t(String ru, String en) => isEn ? en : ru;

  // Navigation
  String get navInbox => t('Почта', 'Mail');
  String get inboxTitle => t('Входящие', 'Inbox');
  String get navCalendar => t('Календарь', 'Calendar');
  String get navAccounts => t('Аккаунты', 'Accounts');
  String get navJobs => t('Задачи', 'Jobs');
  String get navSettings => t('Настройки', 'Settings');

  // Common actions
  String get save => t('Сохранить', 'Save');
  String get cancel => t('Отмена', 'Cancel');
  String get retry => t('Повторить', 'Retry');
  String get refresh => t('Обновить', 'Refresh');
  String get delete => t('Удалить', 'Delete');
  String get close => t('Закрыть', 'Close');
  String get next => t('Далее', 'Next');
  String get back => t('Назад', 'Back');
  String get skip => t('Пропустить', 'Skip');
  String get finish => t('Завершить', 'Finish');
  String get add => t('Добавить', 'Add');
  String get edit => t('Изменить', 'Edit');
  String get logout => t('Выйти', 'Sign out');

  // App
  String get appTitle => t('ИИ-секретарь', 'AI Secretary');
}

/// Фраза на двух языках. Логика экрана выбирает, что сказать, а язык
/// подставляется при показе.
class Phrase {
  const Phrase(this.ru, this.en);

  /// Текст, который уже пришёл готовым, например ошибка сервера.
  const Phrase.plain(String text) : ru = text, en = text;

  final String ru;
  final String en;

  String of(S s) => s.t(ru, en);
}
