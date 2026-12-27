# OpenCode Mobile — iPhone

Нативный OpenCode-агент для iPhone: SwiftUI, Liquid Glass на iOS 26, локальный workspace, терминал, Git и Python. Без компьютера и без proot.

## Возможности

- **Нативный интерфейс** — SwiftUI + Liquid Glass на iOS 26, material-fallback на iOS 17–18. Чаты, сессии, модели, файлы, редактор, терминал и настройки.
- **Рабочая папка** — `Файлы → На iPhone → OpenCode`. Туда кладутся проекты; агент читает и меняет файлы на устройстве.
- **AI-агент** — потоковые ответы, размышления, tool-cards, diff, todo, история сессий.
- **Unix-терминал** — `ls`, `cat`, `grep`, `sed`, `awk`, `find`, `sort`, `uniq`, `wc`, `diff`, `cp`, `mv`, `rm`, `mkdir`, `tar`, `gunzip` и другие команды через [ios_system](https://github.com/holzschu/ios_system), а также `curl` и сетевые инструменты BSD: `nc`, `dig`, `host`, `nslookup`, `ping`, `whois`, `ifconfig`, `telnet`. Кроме них в приложение вшиты GNU-утилиты в виде WASM-модулей (собраны в `tools/wasi`, исполняет их wasm3 из ios_system): `printf`, `seq`, `yes`, `cmp`, `test`/`[` (условия), `bzip2`, `patch`, `zip`, `unzip`, `xz`/`xzdec`, `gzip` (GNU; `gunzip` и `zcat` остались нативными), контрольные суммы (`sha256sum`, `sha1sum`, `md5sum`, `b2sum`, `cksum`), `base64`/`base32`/`basenc`, `cut`, `od`, `nl`, `numfmt`, `expr`, `factor`, `fmt`, `fold`, `join`, `comm`, `paste`, `pr`, `split`, `csplit`, `tac`, `tsort` и другие — полный список показывает `which`. `grep -r --include='*.c'` работает нативно (BSD grep ходит по дереву сам, без порождения процессов). Архивы: `tar` — встроенный bsdtar, он умеет gzip и bzip2 сам — `tar -czf a.tgz папка` и `tar -xzf a.tgz`; архив, сделанный на Mac, распаковывайте как `tar -xzf a.tgz --exclude='._*'` (иначе файлы `._*` останутся в дереве). Терминал исполняет собственный интерпретатор **BashCore** — настоящий bash: `if`/`for`/`while`/`until`/`case`/`select`, функции с `local`, массивы, `[[ … ]]`, `(( … ))`, here-doc, подстановки `$(…)`, обратные кавычки и арифметика `$((…))`, конвейеры (`pipefail`, `PIPESTATUS`), перенаправления любой формы, `trap`, фоновые задания (`&`, `wait`, `jobs`), `set -euo pipefail`, `shopt`, алиасы, а встроенные команды (`printf`, `read`, `declare`, `test`/`[`, `cd`, …) отвечают словами bash. `bash -c "…"`, `bash script.sh` и `sh script.sh` выполняются на нём же как отдельный процесс: их `cd` и переменные не влияют на терминал; интерактивная оболочка без скрипта не поддерживается. `git`, `python3`/`pip`, `nc`, `sleep`, `which` и `tail -f`/`-F` — команды приложения, поэтому конвейеры и перенаправления работают вокруг них как вокруг любой другой программы (`git log | wc -l`, `python3 -c "…" > out.txt`, `cat данные.txt | python3 script.py`); `tail -f`/`-F` ведёт сама оболочка — так «Стоп» и таймаут останавливают его сразу; команду, которую остановить не удалось, терминал честно помечает и больше не показывает её вывод. Подстановка процессов `<(…)` и `>(…)` работает через временные файлы и именованные каналы.
- **Git** — libgit2: `init`, `status`, `add`, `reset`, `commit` (`-m`, `-a`, `--amend`), `log`, `diff`, `branch`, `checkout`/`switch`, `rev-parse`, `remote`, `config` (в том числе `--global`), `clone`, `fetch`, `pull` (только fast-forward) и `push` (с `-u`). Для приватных репозиториев по HTTPS — токен в «Настройки → Git» (GitHub: классический токен со scope `repo` или fine-grained с Contents: Read and write; GitLab и Gitea тоже поддерживаются). Неподдерживаемые флаги возвращают ошибку, а не игнорируются. `git show`, `git diff --stat` и `git log --stat` печатают статистику и патч; `git -c user.name=… -c user.email=… commit` задаёт автора; команды работают из любой папки репозитория.
- **Python 3.13** — `python3 script.py`, `python3 -c "..."`. Все бинарные модули стандартной библиотеки (`ssl`, `sqlite3`, `zlib`, `ctypes`, `decimal`, `lzma`, `bz2`, `hashlib`, …) вкомпилированы прямо в `Python.framework` (статическая сборка CPython 3.13.18, 81 встроенный модуль, без `lib-dynload`). Есть `pip` для чистых Python-пакетов с PyPI; нативные пакеты вшиты и ставятся из бандла: numpy, pillow, lxml, cffi, msgpack, regex, ujson, pyyaml (их бинарные модули лежат в подписанных `PyExt_*.framework`).
- **OpenCode Zen** — вход в аккаунт OpenCode по device-flow (Google/GitHub в Safari) или личный API-ключ. С ключом доступны платные модели и модели Go; бесплатные модели выдаются только самому OpenCode, поэтому приложение отправляет их запрос ровно в его виде (см. ниже).
- **`config.json`** — редактируется в «Файлах» или в Настройках: `model`, `agents`, `permissions`, `instructions`, `providers` и остальная структура OpenCode.

## Установка

Скачай `OpenCode-iOS-*.ipa` из [Releases](https://github.com/SanekYo-tech/ocm-ios/releases/latest).

IPA **без подписи**. Подпиши своим Apple ID через **Sideloadly**, **AltStore** или **SideStore**:

1. Включи Developer Mode и доверь профиль разработчика.
2. Бесплатный Apple ID: приложение живёт 7 дней, затем переподписать.
3. TrollStore — только iOS 17.0 (приложение требует iOS 17+, поэтому iOS 14–16 не подойдут).

Требования: **iOS 17+**, arm64. Liquid Glass — на iOS 26; на iOS 17–18 используется material-fallback.

## OpenCode Zen и лимиты

Приложение не делает запрос к модели, пока ты не отправишь сообщение. Ответ `429`/`403` — это ответ Console, а не локальный счётчик.

Бесплатные модели выдаются только запросу, который неотличим от запроса официального OpenCode. Что именно требует шлюз — проверено 26.12.2026 на OpenCode 2.6.7 (`scripts/zen_probe/` снимает запрос официального клиента с провода): всё вместе.

- TLS ClientHello как у Bun (BoringSSL): 17 cipher suites, 12 extensions, OCSP/SCT, ALPN `http/1.1`. Тот же запрос из Python или из Bun без расширений OCSP/SCT отклоняется.
- User-Agent официального клиента (`opencode/latest/<версия>/cli`) и сессионные заголовки `x-opencode-session: ses_…`; `x-opencode-client`, `x-opencode-project`, `b3`/`traceparent` необязательны.
- `stream: true`.
- Системный промпт официального агента и его инструменты. Строки про окружение (пути, платформа, дата, папка, модель, навыки, `AGENTS.md`) могут быть своими; секцию Code Mode и инструменты, которых в приложении нет, можно убрать; без промпта или без инструментов запрос отклоняется.

Отклонённый запрос получает `HTTP 429 FreeUsageLimitError` — тот же ответ, что и при исчерпанном лимите бесплатных сообщений. Приложение воспроизводит всё перечисленное: `BoringSSL`-транспорт с тем же ClientHello, промпт и схемы инструментов 2.6.7 (без Code Mode), и не повторяет такой ответ, а объясняет его. URLSession для запросов к моделям не используется.

- ключ **Go** работает через `/inference/go`, pay-as-you-go — через `/inference`; приложение автоматически пробует оба шлюза и запоминает рабочий;
- API-ключ имеет приоритет над старой Google-сессией;
- при нулевом балансе Console вернёт реальный лимит — его нужно пополнить.

«Проверка» в Настройках → Диагностика показывает ответ обоих шлюзов и помогает понять, какой ключ/план используется.

## config.json

Файл лежит в `OpenCode/config.json` и виден в приложении «Файлы».

- `model`, `small_model`, `default_agent`;
- `max_steps` — сколько шагов «модель → инструмент» агент может сделать за один запрос (по умолчанию 40). Когда лимит достигнут, в чате появляется кнопка «Продолжить»;
- `agents` / `agent` — свои агенты, `system`/`prompt`, `model`, `mode`;
- `permissions` — правила подтверждений в формате OpenCode: упорядоченный список `{ "action", "resource", "effect" }` или старый словарь `permission` (`"bash": {"*": "ask", "git push": "allow"}`). `effect` — `allow`, `deny` или `ask`. При `ask` агент не выполняет вызов, а показывает в чате карточку «Разрешить / Всегда / Отклонить» и ждёт до 10 минут; «Стоп» и удаление сессии тоже отклоняют запрос. Побеждает последнее подходящее правило, поэтому частные правила пишите после общих. `action` — `bash` (или `shell`), `edit` (также `write`, `delete`, `move`, `mkdir`), `read` (также `list`, `grep`, `glob`), `webfetch`, `todowrite`; правила отдельного агента — в `agents.<id>.permissions`, они применяются после общих. `resource` сравнивается целиком с командой (без `NAME=value`), путём внутри рабочей папки, URL или шаблоном поиска; `*` и `?` — шаблонные символы, регистр учитывается. «Всегда» запоминает префикс команды, папку или сайт; очистить эти ответы можно запросом `DELETE /permission/remembered`. `tools: {"bash": false}` по-прежнему отключает инструмент целиком.
- `permissions_default` — что делать, когда ни одно правило не подошло: `opencode` (по умолчанию: всё разрешено, чтение `*.env` и `*.env.*` спрашивает), `allow` (всё разрешено) или `ask` (спрашивать всё, кроме чтения и списка задач). В поставляемом `config.json` всё разрешено явно, поэтому «из коробки» агент ничего не спрашивает. В режиме `plan` чтение не спрашивает подтверждения;
- `instructions` + `AGENTS.md` — правила проекта;
- `providers.opencode.options.apiKey` — ключ OpenCode Console;
- `mcp`, `plugins`, `compaction`, `watcher`, `snapshots` — структура сохраняется; приложение читает то, что умеет;
- JSONC-комментарии поддерживаются.

## Что где хранится

- **Рабочая папка** — `OpenCode/` в «Файлах» (On My iPhone → OpenCode): проекты, `config.json`, `AGENTS.md`. Агент не выходит за её пределы.
- **Сессии** — `Library/Application Support/OpenCodeAgent/sessions/` внутри контейнера приложения: `index.json` со списком сессий и по одному файлу `<id>.json` на сессию (сообщения, задачи, diff'ы). При изменении перезаписывается только файл этой сессии. Предыдущий индекс лежит рядом как `index.json.bak`; файл, который не удалось разобрать, переименовывается в `*.corrupt-<дата>` и остаётся — остальные сессии загружаются как ни в чём не бывало. Прежний единый `sessions.json` при первом запуске преобразуется в новый формат и сохраняется рядом как `sessions.json.migrated-v1`.

## Автоматизация

Приложение открывается по ссылкам `ocm://` (полная схема — `opencodemobile://`), например из «Быстрых команд» (Shortcuts) или другого приложения:

- `ocm://run?text=…` — новая сессия, текст отправляется сразу: `ocm://run?text=Сделай%20git%20status%20и%20объясни%20изменения`;
- `ocm://prompt?text=…` — новая сессия, текст ждёт в поле ввода: `ocm://prompt?text=Посмотри%20проект%20и%20предложи%20улучшения`;
- `ocm://session?id=…` — открыть существующую сессию; `ocm://new` — новую.

Любой файл из «Почты», Safari или другого приложения можно передать в приложение через «Открыть в OpenCode». Он копируется в `Inbox/` рабочей папки, и начинается новая сессия с путём к файлу в поле ввода — останется дописать, что с ним сделать.

## Ограничения

- Нет Node.js/npm и компиляторов.
- Python 3.13 с pip: `pip install <пакет>` ставит чистые Python-пакеты в папку пользователя внутри приложения (бандл на устройстве только для чтения); нативные пакеты из wheelhouse поставляются как подписанные фреймворки `PyExt_*.framework` (`Resources/python/pip.conf` задаёт `only-binary = :all:`). `ssl` и `sqlite3` вкомпилированы в фреймворк; для HTTPS-запросов из Python используется встроенный набор корневых сертификатов Mozilla (`Resources/cacert.pem`).
- Git: нет `merge`/`rebase`/`stash`; `pull` — только fast-forward, расхождение веток нужно разрешить на другом компьютере; `clone` — только публичные репозитории по HTTPS (авторизация при клонировании, SSH и `--depth` не поддерживаются).
- iOS не разрешает фоновый сервер и произвольные бинарники.

## Сборка

GitHub Actions, macOS-раннер, Xcode 26, [XcodeGen](https://github.com/yonaskolb/XcodeGen). Полный процесс описан в `.github/workflows/ios.yml`. Локально на Mac:

1. `scripts/build_boringssl_ios.sh` — собирает BoringSSL (фиксированный коммит) и создаёт `Vendor/BoringSSL.xcframework` и `Vendor/BoringSSL/include`. Нужны `cmake`, `ninja`, `git`.
2. `xcodegen generate` — создаёт `OpenCodeMobile.xcodeproj`.
3. Архив без подписи:

   ```bash
   xcodebuild archive -project OpenCodeMobile.xcodeproj -scheme OpenCodeMobile \
     -configuration Release -destination 'generic/platform=iOS' \
     ARCHS=arm64 CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY=""
   ```

4. Статический `Python.xcframework` уже не содержит `lib-dynload`: бинарные модули стандартной библиотеки вкомпилированы в `Python.framework`. Если есть нативные пакеты из wheelhouse (`Vendor/wheelhouse-ios/Frameworks/PyExt_*.framework`), они копируются в `Frameworks/` перед `codesign --force --deep --sign -`.
5. Упаковать `Payload/OpenCodeMobile.app` в `.ipa`: `ditto -c -k --keepParent Payload app.ipa`.

Релиз публикуется только при push в `main` — отдельной джобой, которая одна получает право на запись; сама сборка работает с токеном только на чтение. Сборки веток и pull request — тестовые. Тесты: `swift test` в `Packages/ShellCore` (джоба «ShellCore tests» на Linux) и джоба «Simulator tests» — на симуляторе iPhone выполняются шеймы git и Python, внешние команды терминала, хранилище сессий и транспорт.

## Лицензии

Полные тексты уведомлений — в `THIRD_PARTY.md` (файл входит в сборку приложения).

- Код приложения — MIT (`LICENSE`).
- [ios_system](https://github.com/holzschu/ios_system) и command frameworks — BSD-3-Clause, © Nicolas Holzschuch.
- libgit2 — GPL-2.0 с linking exception.
- BoringSSL — Apache 2.0 (Google).
- OpenSSL — OpenSSL License; libssh2 — BSD-3-Clause.
- CPython — Python Software Foundation License 2.
- OpenCode — MIT, © Anomaly / opencode contributors. Проект не связан с командой OpenCode.