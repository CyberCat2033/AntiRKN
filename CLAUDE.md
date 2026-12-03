# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

Общие правила проекта (стадии, коммиты, архитектура, M3-интерфейс, runner, проверки) — в AGENTS.md, он подключён целиком и имеет приоритет над этим файлом:

@AGENTS.md

Ниже — только то, чего нет в AGENTS.md: точные команды, грабли окружения и запреты для Claude.

## Документы: что читать и когда

- Навигация по коду, модулям runner и «какие файлы трогать» — `docs/PROJECT_MAP.md`. Читай нужный раздел, а не весь файл.
- Решения владельца — `AGENT_TASK.md` (новые сверху; раздел «Инварианты» обязателен). `TECHNICAL_PLAN.md` (1000+ строк) и `docs/progress.md` (5000+ строк) читай точечно через `grep`, целиком не открывай.

## Архитектура в двух абзацах

Flutter-клиент `apps/manager` управляет личными VPS по SSH. Доменная модель и контракты — `packages/domain` (чистый Dart). Адаптеры: `ssh_transport` (dartssh2 + доставка runner), `storage` (SQLite + зашифрованный Vault), `integrations` (Google Drive, OAuth PKCE), `sync` (E2EE-пакеты XChaCha20-Poly1305, причинный граф), `profile_compiler` (Mihomo YAML / AWG / VLESS URI), `mihomo_runtime` (валидация конфигов через Go-модуль `native/mihomo`), `design_system` (вся тема, motion, общие виджеты).

На VPS работает `server/runner` — root-служба на Python stdlib. Клиент не выполняет произвольные команды: он шлёт RPC (`runner.py rpc` через SSH stdin/stdout, схема `schemas/runner-v1.json`), а длительные задания исполняет демон из очереди SQLite с checkpoint-шагами (`Store.tick()` → `step()` → `Store.finish()`). Код runner целиком упакован в Dart-файл `packages/ssh_transport/lib/src/runner_bundle.g.dart`, поэтому любая правка runner = новая версия runner.

## Кодогенерация

Контракты Dart ↔ Python генерируются из `schemas/`. Не правь `*.g.dart`, `server/runner/contract.py`, `*_contract.py`, `*_release.py`, `component_releases.py`, `app_localizations*.dart`.

| Что изменил | Что запустить |
|---|---|
| `schemas/vless-v1.json`, `awg-v1.json`, `tt-v1.json` | `python3 tool/generate_vless.py` |
| `schemas/local-change-v*.json` | `python3 tool/generate_changes.py` |
| `schemas/sync-packet-v1.json` | `python3 tool/generate_sync.py` |
| `schemas/runner-v1.json`, релизы компонентов, файлы `server/runner/` | `python3 tool/generate_runner.py` (+ выпуск версии runner, см. ниже) |
| `apps/manager/lib/l10n/app_*.arb` | `(cd apps/manager && flutter gen-l10n)` |

Проверка без записи — тот же скрипт с `--check`.

### Правка `server/runner/*` — обязательный выпуск новой версии

Пошагово — `docs/PROJECT_MAP.md`, раздел 4. Кратко:
1. Скопируй `schemas/runner-release-lock.json` в `schemas/runner-predecessor-v<N>.json`.
2. Подними `v<N>` → `v<N+1>` только в `server/runner/tunhub-runner.service` (`ExecStart`, `ExecStopPost`). Больше номер нигде не пиши.
3. `python3 tool/generate_runner.py`, пересчитай `schemas/runner-release-lock.json` (генератор его не обновляет), снова `python3 tool/generate_runner.py`.
4. `python3 tool/check_workspace.py && python3 tool/generate_runner.py --check`.

Несколько правок runner в одной стадии — одна новая версия, не по версии на правку.
Пиши runner под Python 3.8: без `X | None` в аннотациях без `from __future__ import annotations`, без `removeprefix`, `match`, `zoneinfo` и т. п.

## Тесты: запускай точечно

**Не запускай `tool/verify.sh` и полные сьюты без необходимости.** Сначала — тесты затронутого файла/пакета. Полный прогон — не чаще одного раза на стадию, вывод сразу в файл; при падениях перезапускай только упавшие файлы, а не весь сьют.

### Python (unittest, pytest не установлен)

Runner-тесты требуют root-владельца файлов и loopback — только в user namespace:

```bash
# один файл
unshare -rn sh -c 'ip link set lo up && python3 -m unittest discover -q -s tests/runner -p test_awg.py'
# один тест по подстроке имени
unshare -rn sh -c 'ip link set lo up && python3 -m unittest discover -q -s tests/runner -p test_awg.py -k existing_edit_preserves'
# утилиты tool/ (root не нужен)
python3 -m unittest discover -q -s tests/tools -p test_generate_runner.py
```

Флаг `-q` обязателен: без него unittest печатает строку на каждый тест. `--tb=short` здесь нет — это флаг pytest.

### Flutter / Dart

В этой песочнице обычный `flutter test` зависает на «loading»: прокси в `HTTP(S)_PROXY` и блок 127.0.0.1. Запускай из каталога пакета так:

```bash
cd apps/manager   # или packages/<pkg>
unshare -rn sh -c 'ip link set lo up && export NO_PROXY=127.0.0.1,localhost,::1 no_proxy=127.0.0.1,localhost,::1 && flutter test --no-pub -r failures-only test/vpn/clients_search_test.dart'
# один тест: добавь --plain-name 'часть имени теста'
```

- Используй `-r failures-only` (или `-r compact`), не `expanded`.
- Чистые Dart-пакеты (`app_update`, `integrations`, `sync`): `dart test` лезет в pub.dev и падает офлайн. Запускай раннер напрямую из каталога пакета: `unshare -rn sh -c 'ip link set lo up && dart --packages=../../.dart_tool/package_config.json ~/.pub-cache/hosted/pub.dev/test-<ver>/bin/test.dart -r failures-only'` (версию `test` возьми из `.dart_tool/package_config.json`).
- Полный `apps/manager` идёт около 3 минут. Запускай как `... flutter test --no-pub -r failures-only > <scratchpad>/manager.log 2>&1` (scratchpad сессии, не репозиторий), упавшие ищи `grep '\[E\]'` в логе.
- Известные флейки: perf-тесты UI-27/UI-28 в `ui_audit_stage2_test.dart`. Перезапусти только этот файл.

### Линт и формат (после правок Dart — всегда)

```bash
dart format <изменённые .dart файлы>
flutter analyze --no-pub          # из корня, анализирует весь workspace
python3 tool/check_workspace.py   # границы пакетов, ключи l10n RU/EN, версия runner
```

### Известные «падения окружения» (не баги кода)

- `test_panel_api`: `*_specific_listen_address` и `*_discovered_certificate` падают по таймауту — песочница блокирует `127.0.0.2`. В отчёте помечай как окружение.
- Тесты, которым нужна внешняя сеть, в `unshare -rn` падают — так и отмечай.
- Android/Kotlin локально не собирается (Gradle не подключается к daemon). Kotlin проверяет только CI (`.github/workflows/build.yml`); оставшиеся процессы убивай: `pgrep -af GradleDaemon`.

## Сборка и запуск

```bash
flutter pub get --enforce-lockfile   # из корня (pub workspace)
tool/run-linux.sh [--build]          # debug-сборка и запуск Linux-клиента
bash tool/build_linux.sh             # release-сборка Linux
```

VM для runner: `tool/test-server.sh start|status|stop`, сброс — `tool/reset-test-server.sh`, регресс — `python3 tool/vm_regression.py --only <сценарии>` (`docs/local-test-server.md`). Запускай VM-регресс только когда стадия правда меняет поведение runner на сервере.

## Жёсткие запреты

- Не делай `git push`, релиз (`tool/release.py`), ADB-действия, правки на VPS владельца и выключение ПК без явного разрешения в текущей сессии.
- Не коммить без завершённой стадии. Добавляй в коммит файлы стадии поимённо, не `git add -A`/`git add .`.
- Не добавляй `Color(...)`, `Colors.*` (кроме `transparent`), `fontSize:`, свои `ThemeData`/кривые анимаций в экранах — бери из `design_system`. Нет нужного элемента — сначала добавь его в `design_system`.
- Не добавляй строку UI без ключа в обоих `app_en.arb` и `app_ru.arb` с одинаковыми плейсхолдерами.
- Не импортируй `dart:io`, `dart:ui`, `package:flutter` в `packages/domain`.
- Не тащи в runner сторонние Python-пакеты. Не вызывай subprocess/сеть без таймаута. Не пиши файлы неатомарно.
- Не выводи текст upstream-ответов, секреты и токены в логи, stderr, аргументы команд и тестовые снимки.
- Не пиши миграции и обратную совместимость для клиентов 0.1.x: это пре-релизы. Совместимость обновления runner на реальных серверах (v83+) обязательна.
- Название продукта в интерфейсе — только через l10n `appName`, не хардкодь его в строках и виджетах.

## Отчёт после стадии

Коротко и по-русски: что сделано, что проверено (какие именно тесты/файлы и результат), что не проверено, hash коммита, следующий шаг. Без перечня команд. Заметные пользователю изменения — в `## [Unreleased]` в `CHANGELOG.md` и `CHANGELOG.ru.md`.
