# Локальный Ubuntu-сервер

Из корня репозитория:

```bash
./tool/test-server.sh start
./tool/test-server.sh status
./tool/test-server.sh stop
./tool/reset-test-server.sh
./tool/run-linux.sh
```

`start` создаёт сервер при первом запуске, затем запускает существующий диск. Повтор при работающем сервере показывает состояние. `reset-test-server.sh` удаляет диск и ключи **только этого тестового сервера**, затем запускает чистую Ubuntu. Образ Ubuntu сохраняется; данные AntiRKN не затрагиваются.

Требуются QEMU (`qemu-system-x86_64`, `qemu-img`), OpenSSH client, Python 3.11+ и пользовательский systemd. Для нормальной скорости нужен доступ к `/dev/kvm`; без KVM используется медленный TCG. Первое создание скачивает около 600 МиБ закреплённого Ubuntu cloud image, проверяет SHA-256 и создаёт диск 8 ГиБ. VM использует 2 CPU и 1536 МиБ RAM. SSH доступен только с этого ПК.

Параметры подключения в приложении:

| Поле | Значение |
| --- | --- |
| Адрес | `127.0.0.1` |
| Порт | `2222` |
| Пользователь для входа ключом | `root` |
| Приватный ключ | `artifacts/local-server/client` |
| Пользователь для входа паролем/sudo | `antirkn` |
| Файл с паролем | `artifacts/local-server/credentials.json` |
| Отпечаток host key | `artifacts/local-server/fingerprint` или вывод `status` |

Пароли/ключи генерируются локально, не включены в Git. Для импорта выбирайте `client`, не `client.pub`. После сброса меняются ключ и пароль; старое сохранённое подключение должно обнаружить смену host key. Создайте новую тестовую карточку или явно замените её доверие штатными средствами приложения.

SSH из терминала:

```bash
ssh -i artifacts/local-server/client -p 2222 root@127.0.0.1
journalctl --user -u antirkn-local-test-server.service
```

`./tool/run-linux.sh --build` пересобирает приложение перед запуском. Оно использует обычную локальную базу AntiRKN. Скрипт сброса сервера её не очищает. Android APK лежит в `apps/manager/build/app/outputs/flutter-apk/app-debug.apk`; автоматической установки на телефон эти команды не выполняют.

## Повторение серверных испытаний

Испытания меняют только одноразовую VM. Перед ними выполните сброс; после — при желании снова сбросьте стенд для ручной установки:

```bash
python3 tool/fetch_component_fixtures.py
export ANTIRKN_VM_DIRECTORY="$PWD/artifacts/local-server"
python3 tool/test_components_vm.py --cache
python3 tool/test_awg_update_vm.py
ANTIRKN_PREDECESSOR=v3 python3 tool/test_runner_upgrade_vm.py
python3 tool/test_component_recovery_vm.py
```

Кэш содержит официальные архивы с закреплёнными hashes. Без `--cache` первый тест загружает текущие архивы с VM; Go modules при сборке проверяются по upstream go.sum. Тестовый TLS-сертификат создаётся только внутри VM. Эти испытания не заменяют проверку персональных Mihomo TCP/UDP-профилей.

## Автоматический VM-регресс раннера (`tool/vm_regression.py`)

Одноразовый регрессионный прогон на изолированных thin-overlay VM (`artifacts/regression-vm`, SSH порт `2232`). Обычный запуск автоматически выполняется внутри `unshare -rn` без доступа VM к внешнему интернету.

### Когда запускать
- Перед каждым повышением версии раннера (`runner version bump`).
- Перед слиянием любых изменений в `server/runner/`, `schemas/`, контракте RPC или компиляторе профилей.

### Команды запуска
```bash
# 1. Один раз скачать и проверить SHA-256 всех оффлайн-артефактов (с сетью хоста / через HTTP(S)_PROXY):
python3 tool/vm_regression.py --fetch

# 2. Полный регрессионный прогон (полностью оффлайн):
python3 tool/vm_regression.py

# 3. Выборочный запуск и ускорение разработки:
python3 tool/vm_regression.py --only protocols,reboot
python3 tool/vm_regression.py --only inbound_isolation --reuse-protocols
python3 tool/vm_regression.py --only runner_upgrade --previous <git-commit>

# 4. Проверка мутаций (каждый сценарий обязан упасть ровно на ожидаемом check):
python3 tool/vm_regression.py --mutation
```

### Типичное время выполнения
- `--fetch`: ~1–2 мин (разово; включает предзагрузку и проверку `go.sum` для Go-модулей AmneziaWG).
- Первая сборка `golden.qcow2` (или `--rebuild-golden`): ~1–2 мин.
- `runner_upgrade`: ~95 с (автоматически находит предыдущую версию `runner_bundle.g.dart` в `git log`).
- `protocols`: ~120 с (устанавливает 3x-ui, VLESS RAW/REALITY, XHTTP/REALITY, XHTTP/TLS, TrustTunnel и AmneziaWG из оффлайн-кэша с двумя пользователями, проверяет реальный TCP/UDP-трафик через Mihomo и сохраняет `protocols.qcow2`).
- `inbound_isolation`: ~80 с.
- `tt_certificate_takeover`: ~40 с поверх готового `protocols.qcow2` (служба продления сертификатов TrustTunnel, записанная из каталога старого runner `v82`, перенимается повторным заданием `tt_certificate` без `tt_conflict`; таймер активен, поколение пары то же и полное; мутация `foreign_certificate_unit` — изменённая служба по-прежнему блокирует задание).
- `reality_target`: ~60 с поверх готового `protocols.qcow2` (FR-SNI: временный REALITY inbound `reality_target` — горячее добавление без перезапуска Xray, реальный трафик Mihomo TCP+UDP и 100 КБ через SSH-туннель к временному порту, скрытие из обнаружения, удаление и закрытие порта, неизменность управляемых inbound).
- `vless_hot_clients`: ~45 с поверх готового `protocols.qcow2` (одно задание `vless_apply` отзывает Bob и добавляет Carol во все управляемые VLESS inbound: PID Xray не меняется, старый профиль Bob не пропускает трафик, Alice и Carol пропускают TCP+UDP).
- `tt_component_update`: поверх готового `protocols.qcow2` возвращает прежний закреплённый TrustTunnel 1.1.0 (как его записал runner той версии): runner отзывает Bob на 1.1.0, план предлагает обновление; без проверки с устройства runner его не принимает (`upgrade_checks_required`), с ней `component_install` ставит 1.3.1, а устройство подтверждает окно своими проверками; endpoint подтверждён, Alice пропускает TCP+UDP через Mihomo на обеих версиях, Bob остаётся отозванным, проба видит веб-сервер.
- `tt_update_rollback`: ~85 с поверх готового `protocols.qcow2` выбранный «TrustTunnel 1.3.2» (архив собирается на хосте; его endpoint отвечает на `--version` и сразу завершается) ставится так же, как из приложения: диагностическая аренда TT и исходная проверка через Mihomo, план после аренды, `component_install` с `deviceCheck`. Проверка задания после переключения не проходит, задание откатывает на закреплённую версию: `current` и `--version` прежние, конфигурация не изменилась, оба клиента пропускают TCP+UDP через Mihomo, обновление снова предлагается. Затем то же задание доводится до переключения при остановленном runner и VM перезагружается: runner сам продолжает задание и откатывает. Мутация `break_previous_version` — перед перезагрузкой прежняя версия тоже перестаёт стартовать, откат не удаётся.
- `awg_update_rollback`: ~110 с поверх готового `protocols.qcow2` две выбранные версии AmneziaWG собираются из закреплённых исходников под другим commit (две сборки Go на VM). Обе ставятся с проверкой с устройства (аренда AWG, план, `deviceCheck`). Первая выходит до создания интерфейса: задание откатывает до окна подтверждения, интерфейс активен, оба клиента пропускают TCP+UDP. Вторая рабочая: задание открывает окно, устройство повторяет проверку и подтверждает (`component_upgrade_commit`), ключи клиентов и конфигурация те же, прежняя версия хранится для отката, оба клиента пропускают трафик. Мутация `drop_awg_port_after_update` — UDP-порт закрыт после обновления.
- `upgrade_rollback`: ~150 с.
- `reboot`: ~90 с.
- Полный прогон: ~9 мин; полный `--mutation` прогон (6 мутаций): ~10–12 мин.

### Что покрывает и что НЕ покрывает
- **Покрывает:** свежую установку и обновление раннера с сохранением БД задач; установку 3x-ui из кэша; настройку VLESS (RAW/REALITY, XHTTP/REALITY, XHTTP/TLS), TrustTunnel 1.1.0 и AmneziaWG 3.1 (оффлайн-сборка Go-модулей) с двумя пользователями и компиляцией профилей через `tool/compile_vless_fixture.dart`; реальный TCP+UDP-трафик через закреплённый Mihomo `v1.19.30`; изоляцию отказа одного инбаунда (`tt_state`/`awg_state` и изоляцию трафика); транзакцию обновления Xray (`xray_check_*`: откат при canary-регрессии, независимый watchdog при остановленном раннере, успешный коммит); обновление TrustTunnel и AmneziaWG установщиком компонентов: откат версии, которая не стартует (в том числе после перезагрузки посреди задания), и рабочее обновление AWG с трафиком; реальную перезагрузку VM с проверкой БД задач и всех инбаундов.
- **Холодный старт REALITY (`--only xray_cold_start`, только измерение):** после `systemctl restart x-ui` раз в секунду проверяет трафик свежим Mihomo (одна TCP-попытка 4 с, как проверка устройства) через RAW/REALITY, XHTTP/REALITY и контрольный XHTTP/TLS; второй режим — target недоступен первые 6 с (`ANTIRKN_COLD_LATE`). Итог в `runs/<время>/xray-cold-start.json`. 2026-11-28, Xray 26.7.28: REALITY-inbound пропускают трафик через 10,2 с (быстрый target) и 15,3 с (target 6 с недоступен), XHTTP/TLS — сразу; Xray за окно не перезапускается. Причина — REALITY держит каждый handshake (циклом по 5 с), пока не закончил после старта зондировать target (`xtls/reality` `tls.go`, `record_detect.go`).
- **Известная нестабильность:** `upgrade_rollback` падает примерно в половине прогонов: после отката Xray (abort или watchdog) один из inbounds (VLESS RAW, XHTTP/TLS или TrustTunnel) не пропускает трафик дольше 40 с, хотя службы активны и порты слушают. Сама механика отката (abort, watchdog, возврат версии, отказ позднего commit) проверяется стабильно. Причина не установлена; вероятно, это дефект продукта, а не тайминг теста — расследуется отдельной стадией. До исправления падение этого сценария на проверках `all_inbounds_pass_after_*`, `canary_regression_detected` или `probe baseline` перезапускают и сверяют с этим описанием.
- **Не покрывает:** VPS владельца и реальный внешний egress; реальные обновления 3x-ui между upstream-версиями (`panel_update`); adoption сторонних сервисов; SSH hardening; client egress / exit-узлы; ACME/Certbot; клиенты Windows/Android; задание `component_upgrade_apply` (его пробы ходят во внешний интернет, которого у VM нет); откат обновления TrustTunnel/AmneziaWG по отказу устройства (`component_upgrade_abort`), по таймеру окна при остановленном runner и отказ позднего commit (следующая стадия: сценарии как `upgrade_rollback`); автономный `runnerComponentInspector` — сценарий временно вызывает `component_plan` установленного runner, пока не исправлен генератор (см. отчёт стадии). (Ограничение продукта: `vless_state.confirmed` читает БД панели 3x-ui и не видит недоступный по сети порт Xray, поэтому изоляция VLESS проверяется на уровне трафика.)
