# Защищённый транспорт v0.5.2

## Выбор reverse proxy

| Решение | Особенности |
|---|---|
| Go net/http/httputil ReverseProxy | Уже доступен в SDK и образе Core. Rewrite удаляет входные forwarding-заголовки, позволяет задать адрес upstream и канонический Host. TLS и ограничение времени управляются net/http. |
| Caddy | Удобное автоматическое получение и обновление сертификатов и локальный CA. Требует отдельного образа и управления доверием. |
| NGINX | Зрелая настройка заголовков, proxy_read_timeout и TLS. Требует отдельного образа и конфигурации. |

Для закрытого стенда выбран Go ReverseProxy с отдельным контейнером из того же образа. Он принимает сертификаты оператора, не обращается к публичному ACME и не добавляет зависимости. Автоматическая ротация TLS-сертификатов остаётся эксплуатационной задачей.

Документация [Go httputil](https://pkg.go.dev/net/http/httputil), [Caddy automatic HTTPS](https://caddyserver.com/docs/automatic-https), [NGINX proxy module](https://nginx.org/en/docs/http/ngx_http_proxy_module.html).

## Режимы

Обычный нативный запуск и compose.yaml остаются HTTP loopback. Web-сессия в HTTP хранится в памяти.

Нативный HTTPS требует настройки в конфигурации отдельного экземпляра:

```dotenv
WEB_PORT=8443
PUBLIC_HTTPS_ORIGIN=https://127.0.0.1:8443
TLS_CERT_FILE=C:/path/to/server.pem
TLS_KEY_FILE=C:/path/to/server.key
TLS_CA_FILE=C:/path/to/trusted-ca.pem
```

Все пути абсолютные. Сертификат должен соответствовать hostname/IP в origin и быть действующим. TLS_CA_FILE используется Python-диагностикой; браузер и нативный клиент используют системное доверие. CA следует доверять только после проверки его происхождения. Для локального fixture используются одноразовый CA и отдельный SSLContext. TLS 1.2 и выше, диагностический Python использует 1.2 из-за выявленного handshake-сбоя с TLS 1.3 на данном Windows/OpenSSL.

Запуск Compose TLS:

```powershell
docker compose --env-file <config> -f compose.yaml -f compose.tls.yaml config --quiet
docker compose --env-file <config> -f compose.yaml -f compose.tls.yaml up -d --wait
```

В конфигурации задаются PUBLIC_HTTPS_ORIGIN, TLS_PORT, TLS_CERT_FILE, TLS_KEY_FILE и WEB_BUILD_DIR. По умолчанию порт 8443 публикует только proxy на 127.0.0.1. Core не публикует порт при TLS override. Agent, Calendar и Ollama не публикуются. Proxy имеет отдельную сеть публикации и частную сеть tls_ingress с явными IP. TRUSTED_PROXY_IP задаётся Core из TLS_PROXY_IP. При пересечении подсетей измените TLS_INGRESS_SUBNET, TLS_PROXY_IP и TLS_CORE_IP согласованно, оставив адрес шлюза свободным. На Linux ключи монтируются с правами UID 10001; на Windows ограничьте ACL файлов до запуска. Не запускайте одновременно несколько TLS-проектов с одной подсетью.

Core доверяет X-Forwarded-Proto только от настроенного IP внутри контейнерного режима. Proxy заменяет forwarding-заголовки, проверяет точный Host и блокирует регистрацию. Backend TLS-режима отклоняет незащищённые запросы, кроме loopback health probes. HTTP-сервер ограничивает время чтения заголовков, тела и ответа. У прокси timeout upstream-заголовков 40 секунд и write timeout 50 секунд, поэтому 25-секундный long-poll проходит. Ограничение тела на прокси 1 MiB, прикладные лимиты ниже. GET /tls-status показывает срок действия и предупреждение за 30 дней. HSTS, nosniff, Referrer-Policy и DENY frame остаются включены в HTTPS-контуре.

## Браузерные сессии

Same-origin HTTPS Web отправляет X-Secretary-Web. Core возвращает HttpOnly Secure SameSite=Strict cookie с Path=/, без Domain, имя __Host-aisec-* зависит от origin. Токен в ответе отсутствует, клиент получает несекретный session_context, который нельзя использовать как Bearer. При обновлении страницы GET /api/me восстанавливает cookie-сессию и ключ черновика. Остальные запросы привязаны к контексту вкладки через X-Session-Context. Замена cookie другим входом вызывает 401 в старой вкладке, вместо доступа под другим владельцем. Изменяющие запросы, включая вход, требуют точного Origin. Bearer остаётся для нативного клиента. Выход/смена пароля выполняют штатный серверный отзыв.

Для независимых недоверенных экземпляров используйте разные hostname. Cookie разных портов одного hostname не являются отдельной браузерной границей доверия, хеш имени предотвращает случайные коллизии между экземплярами. Независимые приложения на одном hostname должны принадлежать одному доверенному оператору. Никакой Bearer или ключ черновика не записывается в localStorage.

## Права и проверка

Менеджер ограничивает конфигурацию, каталог экземпляра и существующие файлы БД, WAL, журналов, пути TLS и keyring. На Windows DACL защищён от наследования, оставляется текущий SID; на Linux используются 0700 для каталогов и 0600 для файлов, Go-сервисы устанавливают umask 0077 на Linux. Windows требует PowerShell 7 для операции DACL. ACL проверяются после установки. Для ручной настройки отдельного файла примените `py -3 ops/file_security.py <absolute-path>`, для каталога добавьте --directory. Для Docker bind mount ACL Windows должны быть установлены на хосте, Linux UID контейнера должен иметь право чтения ключа. Не передавайте ключи или конфигурацию в командной строке.

Локальная диагностика: GET /livez, /readyz, /tls-status, /api/status, и `docker compose config --quiet`. Не печатайте интерполированный Compose config. Перед сборкой проверяется свободное место, полного verify-durable --full требуется минимум 5 GiB из-за наблюдавшегося роста кеша race/build. При недостатке места выполняются отдельные безопасные проверки без очистки пользовательских данных.
