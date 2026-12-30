/// Минимальная длина пароля владельца. То же правило проверяет сервер.
const minPasswordLength = 10;

/// Длина считается в символах, а не в байтах: эмодзи и кириллица — один символ.
bool isPasswordLongEnough(String password) =>
    password.runes.length >= minPasswordLength;
