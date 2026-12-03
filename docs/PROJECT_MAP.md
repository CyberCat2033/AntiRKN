# Карта проекта TunHub

Навигация по коду для ИИ-агентов и разработчиков. Правила работы — [`AGENTS.md`](../AGENTS.md). Черновик составлен Gemini (`agy`) по коду 2026-11-25, проверен и исправлен вручную: все пути существуют. При структурных изменениях обновляй карту вместе с кодом.

## 1. Назначение проекта
TunHub — кроссплатформенное графическое приложение (Flutter для Linux, Android, Windows) для централизованного развёртывания и администрирования персональной VPN-инфраструктуры на личных VPS. Проект гарантирует полную приватность: нулевая телеметрия, сквозное шифрование (E2EE), отсутствие сторонних серверов и прямое управление инфраструктурой через SSH. Поддерживаются современные протоколы обхода блокировок: VLESS (REALITY/Xray через панель 3x-ui), AmneziaWG (native и Docker) и TrustTunnel (HTTP/2-HTTP/3 QUIC). Архитектура основана на компиляции персональных профилей клиентов (Mihomo/Clash, AWG, VLESS), их синхронизации между устройствами через зашифрованные снимки (Google Drive) и исполнении серверных мутаций через автономный транзакционный Python-runner на VPS.

## 2. Дерево верхнего уровня
- `apps/` — пользовательские приложения (основной графический клиент `apps/manager`).
- `packages/` — модульные независимые Dart/Flutter-пакеты системы.
- `server/` — автономная серверная root-служба (`server/runner`) на чистом Python без сторонних зависимостей.
- `schemas/` — строгие JSON-схемы контрактов протоколов, RPC-запросов runner, журнала изменений и lock-файлы релизов.
- `tool/` — скрипты кодогенерации, проверки архитектуры (`tool/check_workspace.py`), сборки бандлов и тестовые утилиты.
- `tests/` — модульные, интеграционные и стресс-тесты для Python-раннера и CLI-инструментов.
- `docs/` — архитектурная документация, реестр решений (ADR 0001–0023), отчёты по стадиям и журнал прогресса (`docs/progress.md`; отчёты и журнал — локальные, не в репозитории).
- `native/` — нативные модули на Go (`native/mihomo` для валидации конфигураций и прокси-рантайма).

## 3. Приложения и пакеты

### Приложения (`apps/`)
- `apps/manager` — Flutter-клиент администратора инфраструктуры.
  - Ключевые файлы:
    - `apps/manager/lib/main.dart` — точка входа, инициализация SQLite/Vault, глобальная навигация (`NavigationBar` / `NavigationRail`).
    - `apps/manager/lib/settings_hub.dart` — единый хаб настроек приложения.
    - `apps/manager/lib/appearance_settings.dart` — настройки темы Material 3, динамических цветов и анимаций.
    - `apps/manager/lib/language_controller.dart` — переключение языков интерфейса (RU/EN).
    - `apps/manager/lib/ssh/server_catalog.dart` — каталог серверов и карточки управления VPS.
    - `apps/manager/lib/ssh/ssh_panel.dart` — подключение и интерактивное управление SSH-сессией.
    - `apps/manager/lib/vpn/users_page.dart` — реестр пользователей, генерация и экспорт клиентских профилей.
    - `apps/manager/lib/vpn/vpn_plan_view.dart` — подтверждение и пошаговое применение плана изменений VPN.
    - `apps/manager/lib/publication/publication_panel.dart` — публикация подписок в облачные каналы (Google Drive).
    - `apps/manager/lib/sync/google_account_panel.dart` — привязка аккаунта Google и управление автосинхронизацией.
    - `apps/manager/lib/backup/backup_panel.dart` — экспорт и импорт зашифрованных резервных копий.
  - Зависимости: `packages/domain`, `packages/design_system`, `packages/storage`, `packages/ssh_transport`, `packages/network_inventory`, `packages/profile_compiler`, `packages/integrations`, `packages/sync`, `packages/mihomo_runtime`.

### Пакеты (`packages/`)
- `packages/domain` — ядро доменной модели без платформенных зависимостей (`dart:io`, `dart:ui` запрещены).
  - Ключевые файлы: `packages/domain/lib/tunhub_domain.dart`, `packages/domain/lib/src/workspace.dart`, `packages/domain/lib/src/vault.dart`, `packages/domain/lib/src/runner_contract.g.dart`, `packages/domain/lib/src/vless_contract.g.dart`, `packages/domain/lib/src/awg_contract.g.dart`, `packages/domain/lib/src/tt_contract.g.dart`, `packages/domain/lib/src/change_contract.g.dart`.
  - Зависимости: нет (чистый Dart SDK).
- `packages/design_system` — дизайн-система Material 3 / Material You, сетка, анимации и тактильный отклик.
  - Ключевые файлы: `packages/design_system/lib/tunhub_design_system.dart` (`AppLayout`, `AppMotion`, `AppOpenContainer`, `AppPageSwitch`, `AppHaptics`, `AppSelectField`).
  - Зависимости: `flutter`, `animations`.
- `packages/network_inventory` — декодер вывода `iproute2` (`ip -j addr`/`route`) для одного VPS.
  - Ключевые файлы: `packages/network_inventory/lib/tunhub_network_inventory.dart`, `packages/network_inventory/lib/src/ip_inventory_parser.dart`, `packages/network_inventory/lib/src/ip_controls.dart`.
  - Зависимости: `packages/domain`.
- `packages/profile_compiler` — сборщик и валидатор клиентских конфигураций (Mihomo YAML, AWG .conf, VLESS URI).
  - Ключевые файлы: `packages/profile_compiler/lib/tunhub_profile_compiler.dart`, `packages/profile_compiler/lib/src/compiler.dart`, `packages/profile_compiler/lib/src/safe_yaml.dart`, `packages/profile_compiler/lib/src/vless_profile.dart`, `packages/profile_compiler/lib/src/awg_profile.dart`.
  - Зависимости: `packages/domain`.
- `packages/ssh_transport` — SSH-клиент (`dartssh2`), выполнение команд, preflight и RPC-транспорт runner.
  - Ключевые файлы: `packages/ssh_transport/lib/tunhub_ssh_transport.dart`, `packages/ssh_transport/lib/src/linux_agent.dart`, `packages/ssh_transport/lib/src/command_executor.dart`, `packages/ssh_transport/lib/src/runner_bundle.g.dart`.
  - Зависимости: `packages/domain`, `packages/network_inventory`.
- `packages/storage` — постоянное локальное хранилище SQLite и зашифрованный Vault секретов.
  - Ключевые файлы: `packages/storage/lib/tunhub_storage.dart`, `packages/storage/lib/src/workspace_database.dart`, `packages/storage/lib/src/secret_vault.dart`, `packages/storage/lib/src/profile_codec.dart`.
  - Зависимости: `packages/domain`, `packages/sync`, `packages/integrations`.
- `packages/integrations` — внешние интеграции (Google Drive REST API и настольный OAuth2 loopback PKCE).
  - Ключевые файлы: `packages/integrations/lib/tunhub_integrations.dart`, `packages/integrations/lib/src/google_desktop_oauth.dart`, `packages/integrations/lib/src/google_drive_sync_store.dart`, `packages/integrations/lib/src/google_drive_publisher.dart`.
  - Зависимости: `packages/domain`.
- `packages/sync` — кодек шифрованных E2EE-контейнеров и причинный граф синхронизации.
  - Ключевые файлы: `packages/sync/lib/tunhub_sync.dart`, `packages/sync/lib/src/packet_codec.dart`, `packages/sync/lib/src/packet_contract.g.dart`, `packages/sync/lib/src/causal_graph.dart`, `packages/sync/lib/src/publication_coordinator.dart`.
  - Зависимости: `packages/domain`.
- `packages/mihomo_runtime` — изолированный процесс проверки корректности YAML-конфигураций Mihomo.
  - Ключевые файлы: `packages/mihomo_runtime/lib/tunhub_mihomo_runtime.dart`, `packages/mihomo_runtime/lib/src/native_worker.dart`.
  - Зависимости: `packages/domain`.

## 4. Серверная часть: `server/runner`
- **Роль**: автономная root-служба systemd (`tunhub-runner.service`), работающая на VPS. Предоставляет закрытый SSH RPC API (без права выполнения произвольных шелл-команд), ведёт базу заданий `/var/lib/tunhub-runner/jobs.sqlite`, контрольные точки (checkpoints) и гарантирует завершение операций даже при обрыве SSH-сессии.
- **Точки входа**:
  - `runner.py daemon` — запуск долгоживущего воркера systemd; выполняет очередь заданий из SQLite с heartbeat раз в 3 секунды под защитой `flock`.
  - `runner.py rpc` — обработчик одного вызова через SSH stdin/stdout: валидирует запрос по `schemas/runner-v1.json`, читает/пишет в базу `Store` под блокировкой `LOCK_SH`.
- **Журнал сбоев**: `ExecStopPost` службы runner (с v91) сохраняет до 30 аварийных завершений в `incidents.json` рядом с базой заданий. Действие `incident_report` использует отдельный встроенный SSH-inspector и работает независимо от базы и процесса runner. Отчёт в «О сервере» экспортируется по действию пользователя.
- **Таблица модулей `server/runner/`**:

| Файл | Ответственность |
| :--- | :--- |
| `apt.py` | Безопасное обслуживание пакетов Ubuntu, предпросмотр обновлений с фингерпринтом без разрыва dpkg |
| `awg.py` | Управление интерфейсами AmneziaWG и пирами через долговременные runner-задания |
| `awg_contract.py` | Сгенерированный контракт структур и валидации AmneziaWG (из `tool/generate_vless.py`) |
| `awg_external.py` | Редактирование существующих native/Docker конфигураций AWG без захвата чужих пиров |
| `awg_network.py` | Правила фаервола (iptables/nftables) для AWG, вызываемые из root-хуков `awg-quick` |
| `client_egress.py` | Транзакционная маршрутизация клиентского трафика через выбранный outbound (цепочки VPS) |
| `client_revocations.py` | Реестр отозванных идентификаторов клиентов с сохранением возможности переиспользования логинов |
| `component_releases.py` | Сгенерированные манифесты релизов компонентов TrustTunnel, AmneziaWG, Go (из `tool/generate_runner.py`) |
| `component_upgrade.py` | Транзакционный апгрейдер компонентов (dynamic discovery, canary-проверки, автооткат) |
| `components.py` | Установка закреплённых релизов TrustTunnel/AmneziaWG (сборка AWG из исходников Go), переключение указателя `current` |
| `connectivity_probe.py` | Диагностические проверки сетевой связности с временными учетными записями и очисткой |
| `contract.py` | Сгенерированный валидатор входящих RPC-запросов и ответов (из `tool/generate_runner.py`) |
| `egress_access.py` | Выпуск выделенных межсерверных VLESS-учетных записей для организации egress |
| `relay_inbound.py` | Прямой выход для серверов: VLESS inbound в обход client egress (свой freedom outbound, правило перед egress), служебный клиент и ссылка |
| `egress_config.py` | Формирование ссылок подключения и обратимое редактирование Xray-шаблона выхода |
| `egress_network.py` | Перехват клиентских пакетов AWG через TPROXY без модификации трафика цепочки OUTPUT |
| `egress_probe.py` | Локальные TCP/UDP пробы выхода через изолированный временный инстанс Xray |
| `inbound_remove.py` | Атомарное удаление внешних инбаундов под защитой полных предварительных снимков |
| `install.py` | Доверенный установщик runner: атомарная распаковка бандла в `/usr/local/lib/tunhub-runner/vN/` |
| `managed_awg.py` | Слияние персональных пиров в native/Docker AWG с сохранением приватных ключей сервера |
| `managed_existing.py` | Захват управления найденными ресурсами по фингерпринту согласия без их пересоздания |
| `managed_tt.py` | Управление персональными учетными данными в сторонних установках TrustTunnel |
| `managed_vless.py` | Слияние UUID персональных клиентов в существующие VLESS инбаунды 3x-ui |
| `observed_inbounds.py` | Точечное редактирование инбаундов панели 3x-ui с сохранением внешних настроек и клиентов |
| `panel.py` | Установка и управление закреплённым дистрибутивом панели 3x-ui через контрольные точки |
| `panel_api.py` | Клиент внутреннего HTTP API 3x-ui через сессионные куки в изолированном пространстве |
| `panel_clients.py` | Очистка записей клиентов в БД панели только после удаления последнего связанного инбаунда |
| `panel_discovery.py` | Чтение конфигурации существующей панели 3x-ui (БД SQLite) в режиме read-only |
| `panel_release.py` | Сгенерированный манифест релиза 3x-ui (URL, хэши, размер архива) |
| `panel_update.py` | Обновление дистрибутива панели 3x-ui и ядра Xray с сохранением БД и настроек |
| `panel_update_release.py` | Сгенерированный манифест целевых версий обновления 3x-ui и Xray |
| `protocol_remove.py` | Удаление протокольных служб с карантином удалённых файлов для безопасного повтора |
| `runner.py` | Основной исполняемый файл: диспетчер RPC-команд, цикл демона worker, база `Store` в SQLite |
| `runner_incidents.py` | Ограниченный журнал аварийных завершений и чтение состояния systemd по SSH |
| `runner_inspect.py` | Read-only предпроверка VPS (ОС, архитектура, systemd, порты, предшествующие версии runner) |
| `server_reboot.py` | Безопасная однократная перезагрузка сервера с отслеживанием факта нового boot id |
| `ssh_harden.py` | Усиление безопасности SSH (отключение паролей, смена порта) с защитой от блокировки (watchdog) |
| `traffic.py` | Учёт трафика клиентов: счётчики 3x-ui (`client_traffics`), `awg show transfer`, метрики TrustTunnel по username; помесячные суммы за 12 месяцев и итог в `traffic.json`, RPC `traffic_read` |
| `tt.py` | Управление службами TrustTunnel (`tunhub-tt@<id>`), генерация TOML-конфигураций и учётных записей |
| `tt_certificates.py` | Выпуск/обновление TLS-сертификатов (ACME/manual PEM) для конечных точек TrustTunnel |
| `tt_common.py` | Общие утилиты TrustTunnel: файловые блокировки, запуск команд, работа с TOML |
| `tt_contract.py` | Сгенерированный контракт структур TrustTunnel (из `tool/generate_vless.py`) |
| `tt_external.py` | Обнаружение и инвентаризация сторонних служб TrustTunnel через systemd |
| `tt_tomli_parser.py` | Встроенный zero-dependency парсер TOML спецификации 1.0.0 |
| `tt_tomli_re.py` | Регулярные выражения для разбора синтаксиса TOML |
| `tt_tomli_types.py` | Типы данных для внутреннего парсера TOML |
| `upgrade_probe.py` | Проверка связности до и после обновления компонентов (REALITY, TLS, сокеты AWG) |
| `vless.py` | Управление ресурсами VLESS (REALITY/Xray) через API панели 3x-ui с HMAC-ключами |
| `vless_contract.py` | Сгенерированный контракт структур VLESS/REALITY (из `tool/generate_vless.py`) |
| `upgrade_checks.py` | Проверки с устройства вокруг обновления 3x-ui, TrustTunnel и AmneziaWG: допуск задания по probe-арендам, окно `checked`, `component_upgrade_commit`/`abort` |
| `xray_transaction.py` | Транзакционная замена только бинарного файла Xray с канареечным тестом и откатом |
| `xray_upgrade_release.py` | Сгенерированный манифест целевого бинарного релиза ядра Xray |

- **Упаковка в приложение**:
  `tool/generate_runner.py` кладёт каждый файл из списка `paths` в JSON-бандл (base64 + SHA-256 каждого файла, release = SHA-256 от карты хэшей) и генерирует `packages/ssh_transport/lib/src/runner_bundle.g.dart`: `runnerBundle`, `runnerRelease`, `runnerRpcCommand`, inspector (`runner_inspect.py` со сжатыми манифестами предшественников) и installer (`runner_inspect.py` + `install.py`). Приложение доставляет бандл через `packages/ssh_transport/lib/src/runner_transport.dart`.
- **Выпуск новой версии runner** (обязателен при любой правке файлов runner — иначе `tool/check_workspace.py` падает):
  1. Скопировать текущий `schemas/runner-release-lock.json` в `schemas/runner-predecessor-v<N>.json` (N — текущая версия).
  2. Поднять версию до `v<N+1>` только в путях `server/runner/tunhub-runner.service` (`ExecStart`, `ExecStopPost`) — единственный источник номера (с runner v93; генератор и `check_workspace.py` требуют, чтобы unit называл один каталог). `install.py` и `runner_inspect.py` называют каталог через `RUNNER_VERSION`, а файлы каждого предшественника инспектор берёт из его манифеста; генератор подставляет версию и манифесты `v1..v<N>` и падает, если установщик или инспектор называют каталог сами или набор `runner-predecessor*.json` не равен ровно `v1..v<N>`.
  3. `python3 tool/generate_runner.py`, затем пересчитать `schemas/runner-release-lock.json` (версия, SHA-256 файлов из его списка и release) — генератор lock сам не обновляет — и снова `python3 tool/generate_runner.py`.
  4. Проверить: `python3 tool/check_workspace.py`, `python3 tool/generate_runner.py --check`. `tests/runner/test_runner_compatibility.py` сам проверяет каждый зарегистрированный манифест: отдельный тест на версию не нужен.
  Версия контракта RPC (`version: 1` в `schemas/runner-v1.json`) при этом не меняется.

## 5. Сгенерированные файлы (НЕ редактировать вручную!)
- `tool/generate_vless.py` генерирует:
  - `packages/domain/lib/src/vless_contract.g.dart`, `awg_contract.g.dart`, `tt_contract.g.dart`
  - `server/runner/vless_contract.py`, `awg_contract.py`, `tt_contract.py`
- `tool/generate_changes.py` генерирует:
  - `packages/domain/lib/src/change_contract.g.dart`
- `tool/generate_sync.py` генерирует:
  - `packages/sync/lib/src/packet_contract.g.dart`
- `tool/generate_runner.py` генерирует:
  - `server/runner/contract.py`, `panel_release.py`, `panel_update_release.py`, `component_releases.py`, `xray_upgrade_release.py`
  - `packages/domain/lib/src/runner_contract.g.dart`
  - `packages/ssh_transport/lib/src/runner_bundle.g.dart`
- `flutter gen-l10n` (в `apps/manager`) генерирует:
  - `apps/manager/lib/l10n/app_localizations*.dart`
- `pubspec.lock` генерируется Dart/Flutter Pub.

## 6. Назначение групп файлов в `schemas/`
- **Протоколы**: `vless-v1.json`, `awg-v1.json`, `tt-v1.json` — свойства ресурсов (inbounds, peers, certificates, параметры обфускации Jc/Jmin/Jmax/S1/S2/H1..H4).
- **Релизы компонентов**: `component-releases.json`, `component-test-releases.json`, `panel-release.json`, `panel-update-release.json`, `xray-upgrade-release.json` — закреплённые версии, URL, размеры и SHA-256 хэши внешних дистрибутивов.
- **Журнал и синхронизация**: `local-change-v1.json`, `local-change-v2.json` — схемы записей журнала операций и причинных векторов слияния; `sync-packet-v1.json` — бинарный заголовок и спецификация шифрования пакета (XChaCha20-Poly1305).
- **RPC и релизы runner**: `runner-v1.json` — схема RPC-запросов и действий runner; `runner-release-lock.json` — слепок текущего релиза (версия v67, release-хэш, пофайловые SHA-256); `runner-predecessor-v*.json` (v2–v66) — исторические манифесты версий для плавного обновления без потери связи.

## 7. Проверки и запуск тестов
- **Главный проверочный скрипт**: `tool/verify.sh` (выполняет полный цикл аудита репозитория).
- **Расположение тестов**:
  - Python-тесты: `tests/runner/` (370+ тестов ядра runner, SQLite, протоколов, устойчивости к сбоям), `tests/tools/` (тесты утилит настройки Drive), `tool/test_*_vm.py` (интеграционные тесты с реальными или виртуальными серверами).
  - Dart-тесты: `packages/*/test/` (тесты каждого пакета), `apps/manager/test/` (виджет- и UI-тесты).
- **Команды запуска**:
  - Комплексная проверка: `./tool/verify.sh`
  - Быстрая проверка границ архитектуры и локализации: `python3 tool/check_workspace.py`
  - Проверка валидности сгенерированных контрактов:
    ```bash
    python3 tool/generate_changes.py --check
    python3 tool/generate_sync.py --check
    python3 tool/generate_vless.py --check
    python3 tool/generate_runner.py --check
    ```
  - Запуск модульных тестов Python (тесты проверяют владельца файлов root, поэтому без root — в user namespace):
    ```bash
    unshare -rn python3 -m unittest discover -s tests/runner
    python3 -m unittest discover -s tests/tools -v
    ```
  - Анализ и форматирование Dart:
    ```bash
    dart format --output=none --set-exit-if-changed apps packages
    flutter analyze --no-pub
    ```
  - Запуск тестов пакетов Dart/Flutter:
    ```bash
    (cd packages/sync && dart test)
    (cd packages/integrations && dart test)
    (cd packages/storage && flutter test --no-pub)
    (cd packages/ssh_transport && flutter test --no-pub)
    (cd packages/network_inventory && flutter test --no-pub)
    (cd packages/profile_compiler && flutter test --no-pub)
    (cd apps/manager && flutter test --no-pub)
    ```

## 8. Где искать подсистемы
- **Экраны и навигация**:
  - Корневой роутер и вкладки: `apps/manager/lib/main.dart` (разделы: серверы, VPN-клиенты, настройки).
  - Карточки серверов и SSH-операции: `apps/manager/lib/ssh/` (`server_catalog.dart`, `client_egress_card.dart`, `ssh_harden_wizard.dart`).
  - Управление пользователями и профилями: `apps/manager/lib/vpn/` (`users_page.dart`, `vpn_plan_view.dart`, `observed_inbound_dialog.dart`).
  - Установка компонентов runner: `apps/manager/lib/runner/` (`panel_installation_view.dart`, `component_installation_view.dart`, `panel_update_view.dart`).
  - Публикация и QR-коды: `apps/manager/lib/publication/` (`publication_panel.dart`, `profile_link_qr.dart`).
  - Резервное копирование: `apps/manager/lib/backup/` (`backup_panel.dart`).
- **Локализация (ARB)**:
  - Исходные каталоги сообщений: `apps/manager/lib/l10n/app_en.arb` и `apps/manager/lib/l10n/app_ru.arb`.
  - Генератор: команда `(cd apps/manager && flutter gen-l10n)` формирует `apps/manager/lib/l10n/app_localizations.dart`.
- **Дизайн-система Material 3 / Material You** (правила — раздел 4 `AGENTS.md`):
  - Токены, константы и виджеты: `packages/design_system/lib/tunhub_design_system.dart`.
  - Управление темами и цветами: `apps/manager/lib/appearance_settings.dart` и `DynamicColorBuilder` в `apps/manager/lib/main.dart`.
- **Хранилище и шифрование**:
  - База данных SQLite: `packages/storage/lib/src/workspace_database.dart`.
  - Защищённый Vault для ключей и паролей: `packages/storage/lib/src/secret_vault.dart`.
  - Кодирование и сериализация снимков рабочего пространства v4: `packages/storage/lib/src/profile_codec.dart`.
- **SSH-транспорт**:
  - Оркестратор взаимодействия с runner: `packages/ssh_transport/lib/src/linux_agent.dart`.
  - Выполнение команд и sudo: `packages/ssh_transport/lib/src/command_executor.dart`.
- **Синхронизация**:
  - Реактивный контроллер снимков: `apps/manager/lib/sync/auto_sync_controller.dart`.
  - Google Drive транспорт: `packages/integrations/lib/src/google_drive_sync_store.dart`.
  - E2EE-кодек пакетов: `packages/sync/lib/src/packet_codec.dart`.
- **ADR (`docs/adr/`)**:
  - `0001-p0-workspace.md` — ограниченный начальный MVP P0 без внешних сервисов.
  - `0002-localization.md` — двуязычная локализация RU/EN через ARB и кодогенерацию.
  - `0003-template-import.md` — изолированный импорт базового YAML в память.
  - `0004-single-server-address-inventory.md` — инвентаризация IP-адресов одного VPS.
  - `0005-ssh-and-persistent-vault.md` — SSH одного хоста и защищённое хранилище ключей.
  - `0006-server-software-inventory.md` — инвентаризация установленного ПО и классификация IP.
  - `0007-local-database-and-server-list.md` — список серверов и локальная SQLite БД.
  - `0008-sudo-and-container-versions.md` — проверка прав sudo и версий AmneziaWG в контейнерах.
  - `0009-durable-runner-and-automatic-sudo.md` — долговременный runner для независимых серверных заданий.
  - `0010-panel-installation.md` — транзакционная установка 3x-ui/Xray по подтверждённому плану.
  - `0011-clients-vless-inbounds.md` — управление клиентами VLESS, инбаундами и профилями.
  - `0012-component-installation-updates.md` — установка и версионирование TrustTunnel/AmneziaWG.
  - `0013-trusttunnel-certificates.md` — TLS-сертификаты и конечные точки TrustTunnel.
  - `0014-local-change-journal.md` — локальный журнал изменений и очередь отправки.
  - `0015-workspace-backup.md` — переносимая зашифрованная резервная копия рабочего пространства.
  - `0016-e2ee-change-packets.md` — сквозное шифрование пакетов синхронизации (XChaCha20-Poly1305).
  - `0017-causal-merge-and-conflicts.md` — причинное слияние распределённых событий.
  - `0018-drive-transport.md` — передача E2EE-пакетов через Google Drive без раскрытия метаданных.
  - `0019-desktop-google-account.md` — настольный вход в Google через OAuth2 PKCE loopback.
  - `0020-server-operation-ownership.md` — закрепление владельца серверной операции.
  - `0021-drive-publication-coordination.md` — условная запись и координация публикаций в Drive.
  - `0022-existing-drive-file-binding.md` — привязка существующих файлов Drive к подпискам.
  - `0023-account-sync.md` — синхронизация устройств через Google-аккаунт с монолитным снимком v4.
- **Журнал прогресса**:
  - `docs/progress.md` — история стадий, проведённых рефакторингов, исправлений и перечень непроверенных сценариев.

## 9. Типовые изменения: какие файлы модифицировать

### Добавление нового RPC-действия в runner
1. `schemas/runner-v1.json` — действие в `request.properties.action.enum` и набор полей в `request.actions` (для нового вида задания — `kind`, `request.submissions` и при необходимости `kindConstants`); новые коды ответов и событий — в `codes`/`events`.
2. `server/runner/runner.py` — синхронное действие обрабатывается в `Store._request`; новое длительное задание — ветка в `Store.tick()` с шагами `step(checkpoint)` и завершением через `Store.finish()`. Функции модулей подключаются лениво через `_Lazy`, исключения — в `_load_errors()`.
3. Новый модуль: `server/runner/<module>.py`, добавить в `paths` в `tool/generate_runner.py` и в `PROGRAMS` в `server/runner/runner_inspect.py` (наборы файлов старых версий берутся из их манифестов).
4. Выпустить новую версию runner (раздел 4).
5. Dart: построить запрос в `packages/domain/lib/src/runner.dart` (`RunnerRequest`, разбор ответа); транспорт — `RunnerTransport` → `packages/ssh_transport/lib/src/runner_transport.dart` (`SshRunnerTransport`), в приложении через `apps/manager/lib/sync/guarded_runner_transport.dart`.
6. Тесты: `tests/runner/test_<module>.py` (запуск под root в user namespace: `unshare -rn python3 -m unittest discover -s tests/runner`).

### Добавление новой строки перевода
1. `apps/manager/lib/l10n/app_en.arb` — добавить JSON-ключ с английским текстом.
2. `apps/manager/lib/l10n/app_ru.arb` — добавить тот же JSON-ключ с русским текстом (с точно такими же `{placeholder}`).
3. Выполнить `(cd apps/manager && flutter gen-l10n)` для сборки Dart-класса локализации.
4. Использовать в UI через `AppLocalizations.of(context)!.<key>`.
5. Запустить `python3 tool/check_workspace.py` для подтверждения идентичности ключей в обоих языках.

### Добавление нового экрана в приложение
1. Создать виджет экрана в `apps/manager/lib/<feature>/<name>_view.dart` с компонентами из `packages/design_system`.
2. Создать контроллер состояния в `apps/manager/lib/<feature>/<name>_controller.dart`.
3. Добавить строки экрана в `apps/manager/lib/l10n/app_en.arb` и `app_ru.arb`, вызвать `flutter gen-l10n`.
4. Встроить экран в навигацию:
   - Как основной раздел — в `apps/manager/lib/main.dart` (`NavigationBar`, `NavigationRail`, `AppPageSwitch`).
   - Как подраздел настроек — в `apps/manager/lib/settings_hub.dart` через `SettingsDestination`.
   - Как модальный переход — через `AppOpenContainer` или `Navigator.push`.
5. Добавить виджет-тест в `apps/manager/test/<feature>/<name>_test.dart`.
