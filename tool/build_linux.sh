#!/usr/bin/env bash
# ==============================================================================
# TunHub: Автоматизированный скрипт сборки и упаковки для Linux (x64)
# ==============================================================================
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd -- "$SCRIPT_DIR/.." && pwd)"
MANAGER_DIR="$ROOT_DIR/apps/manager"

BUILD_MODE="release"
DO_CLEAN=false
DO_ARCHIVE=true
DEFINES_FILE=""
VERSION_ARG=""

# Цвета для терминала
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
BOLD='\033[1m'
NC='\033[0m' # No Color

print_step() {
  echo -e "\n${BLUE}${BOLD}==>${NC} ${BOLD}$1${NC}"
}

print_success() {
  echo -e "${GREEN}✓ $1${NC}"
}

print_warning() {
  echo -e "${YELLOW}⚠️  $1${NC}"
}

print_error() {
  echo -e "${RED}✗ $1${NC}"
}

show_help() {
  cat << EOF
Использование: bash tool/build_linux.sh [ОПЦИИ]

Опции:
  --release             Собрать релизную версию (по умолчанию)
  --debug               Собрать отладочную версию (Debug)
  --clean               Выполнить flutter clean перед сборкой
  --no-archive          Не упаковывать бандл в tar.gz
  --version=X.Y.Z       Версия сборки (по умолчанию — из pubspec.yaml);
                        build-номер считается из неё, как в CI
  --defines=<путь>      Путь к JSON-файлу с Google Dart defines
  -h, --help            Показать эту справку

Примеры:
  bash tool/build_linux.sh
  bash tool/build_linux.sh --debug --no-archive
  bash tool/build_linux.sh --version=0.9.0
  bash tool/build_linux.sh --defines=~/.config/tunhub/google/binding-build-defines.json
EOF
}

# Парсинг аргументов
for arg in "$@"; do
  case "$arg" in
    --release)
      BUILD_MODE="release"
      ;;
    --debug)
      BUILD_MODE="debug"
      ;;
    --clean)
      DO_CLEAN=true
      ;;
    --no-archive)
      DO_ARCHIVE=false
      ;;
    --defines=*)
      DEFINES_FILE="${arg#*=}"
      ;;
    --version=*)
      VERSION_ARG="${arg#*=}"
      ;;
    -h|--help)
      show_help
      exit 0
      ;;
    *)
      print_error "Неизвестный параметр: $arg"
      show_help
      exit 1
      ;;
  esac
done

# ------------------------------------------------------------------------------
# 1. Проверка системного окружения (Preflight Checks)
# ------------------------------------------------------------------------------
print_step "Проверка системных зависимостей и окружения..."

MISSING_DEPS=()
MISSING_PKGS_APT=()
MISSING_PKGS_DNF=()
MISSING_PKGS_PACMAN=()

check_cmd() {
  local cmd="$1"
  local apt_pkg="$2"
  local dnf_pkg="$3"
  local pacman_pkg="$4"
  if ! command -v "$cmd" >/dev/null 2>&1; then
    MISSING_DEPS+=("$cmd")
    [[ -n "$apt_pkg" ]] && MISSING_PKGS_APT+=("$apt_pkg")
    [[ -n "$dnf_pkg" ]] && MISSING_PKGS_DNF+=("$dnf_pkg")
    [[ -n "$pacman_pkg" ]] && MISSING_PKGS_PACMAN+=("$pacman_pkg")
  fi
}

check_pkg_config() {
  local pkg="$1"
  local apt_pkg="$2"
  local dnf_pkg="$3"
  local pacman_pkg="$4"
  if ! pkg-config --exists "$pkg" >/dev/null 2>&1; then
    MISSING_DEPS+=("pkg-config($pkg)")
    [[ -n "$apt_pkg" ]] && MISSING_PKGS_APT+=("$apt_pkg")
    [[ -n "$dnf_pkg" ]] && MISSING_PKGS_DNF+=("$dnf_pkg")
    [[ -n "$pacman_pkg" ]] && MISSING_PKGS_PACMAN+=("$pacman_pkg")
  fi
}

# Проверка базовых бинарников
check_cmd "flutter" "" "" ""
check_cmd "go" "golang-go" "golang" "go"
check_cmd "python3" "python3" "python3" "python"
check_cmd "cmake" "cmake" "cmake" "cmake"
check_cmd "ninja" "ninja-build" "ninja-build" "ninja"
check_cmd "pkg-config" "pkg-config" "pkg-config" "pkgconf"
check_cmd "clang" "clang" "clang" "clang"
check_cmd "tar" "tar" "tar" "tar"
check_cmd "gzip" "gzip" "gzip" "gzip"

# Проверка системных библиотек через pkg-config (если pkg-config доступен)
if command -v pkg-config >/dev/null 2>&1; then
  check_pkg_config "gtk+-3.0" "libgtk-3-dev" "gtk3-devel" "gtk3"
  check_pkg_config "libsecret-1" "libsecret-1-dev" "libsecret-devel" "libsecret"
fi

if [ ${#MISSING_DEPS[@]} -gt 0 ]; then
  print_error "Обнаружены отсутствующие зависимости: ${MISSING_DEPS[*]}"
  echo ""
  echo "Для сборки TunHub под Linux установите недостающие пакеты:"
  echo ""
  if [ ${#MISSING_PKGS_APT[@]} -gt 0 ]; then
    echo -e "${BOLD}Ubuntu / Debian / Linux Mint:${NC}"
    echo "  sudo apt update && sudo apt install -y ${MISSING_PKGS_APT[*]} libjsoncpp-dev libsqlite3-dev liblzma-dev"
    echo ""
  fi
  if [ ${#MISSING_PKGS_DNF[@]} -gt 0 ]; then
    echo -e "${BOLD}Fedora / RHEL / CentOS:${NC}"
    echo "  sudo dnf install -y ${MISSING_PKGS_DNF[*]} jsoncpp-devel sqlite-devel xz-devel"
    echo ""
  fi
  if [ ${#MISSING_PKGS_PACMAN[@]} -gt 0 ]; then
    echo -e "${BOLD}Arch Linux / Manjaro:${NC}"
    echo "  sudo pacman -S --needed ${MISSING_PKGS_PACMAN[*]} jsoncpp sqlite xz"
    echo ""
  fi
  if ! command -v flutter >/dev/null 2>&1; then
    echo -e "${BOLD}Flutter SDK:${NC}"
    echo "  Установите Flutter SDK (версия 3.41.x): https://docs.flutter.dev/get-started/install/linux"
    echo "  Добавьте flutter в PATH: export PATH=\"\$PATH:/path/to/flutter/bin\""
    echo ""
  fi
  exit 1
fi

print_success "Все обязательные утилиты и библиотеки найдены."

# Проверка версий
FLUTTER_VER="$(flutter --version | sed -n '1p')"
GO_VER="$(go version)"
PYTHON_VER="$(python3 --version)"
echo "  Flutter: $FLUTTER_VER"
echo "  Go:      $GO_VER"
echo "  Python:  $PYTHON_VER"

# ------------------------------------------------------------------------------
# 2. Проверка Google defines
# ------------------------------------------------------------------------------
if [ -z "$DEFINES_FILE" ]; then
  DEFAULT_DEFINES="$HOME/.config/tunhub/google/binding-build-defines.json"
  if [ -f "$DEFAULT_DEFINES" ]; then
    DEFINES_FILE="$DEFAULT_DEFINES"
    print_warning "Найдены локальные Google defines: $DEFINES_FILE (будут использованы при сборке)"
  fi
fi

# Версия и build-номер — тем же модулем, что в CI (X*10000 + Y*100 + Z).
if [ -n "$VERSION_ARG" ]; then
  VERSION_SOURCE=(--tag "v$VERSION_ARG")
else
  VERSION_SOURCE=(--pubspec "$MANAGER_DIR/pubspec.yaml")
fi
if ! VERSION_INFO="$(GITHUB_OUTPUT='' python3 "$ROOT_DIR/tool/ci/release_version.py" "${VERSION_SOURCE[@]}")"; then
  print_error "Некорректная версия: $VERSION_INFO"
  exit 1
fi
VERSION="$(sed -n 's/^version=//p' <<<"$VERSION_INFO")"
BUILD_NUMBER="$(sed -n 's/^build=//p' <<<"$VERSION_INFO")"
echo "  Версия сборки: $VERSION (build $BUILD_NUMBER)"

EXTRA_BUILD_ARGS=(--build-name "$VERSION" --build-number "$BUILD_NUMBER")
# Settings → About shows the commit, as in CI builds.
if COMMIT="$(git -C "$ROOT_DIR" rev-parse HEAD 2>/dev/null)"; then
  EXTRA_BUILD_ARGS+=("--dart-define=TUNHUB_COMMIT=$COMMIT")
fi
if [ -n "$DEFINES_FILE" ]; then
  if [ -f "$DEFINES_FILE" ]; then
    EXTRA_BUILD_ARGS+=("--dart-define-from-file=$DEFINES_FILE")
    print_success "Применяются build defines из: $DEFINES_FILE"
  else
    print_error "Указанный файл defines не найден: $DEFINES_FILE"
    exit 1
  fi
else
  echo "  (Сборка без внешних Google defines: Google Drive авторизация настраивается в GUI)"
fi

# Desktop OAuth-клиент вшивается в сборку, как в CI. Значения идут через
# временный файл 0600 (не через argv) и удаляются после сборки.
DESKTOP_CLIENT="${TUNHUB_DESKTOP_CLIENT:-$HOME/.config/tunhub/google/desktop-client.json}"
DESKTOP_DEFINES=""
if [ -f "$DESKTOP_CLIENT" ]; then
  DESKTOP_DEFINES="$(mktemp "${TMPDIR:-/tmp}/tunhub-desktop-defines.XXXXXX.json")"
  trap 'rm -f "$DESKTOP_DEFINES"' EXIT
  python3 "$ROOT_DIR/tool/ci/google_defines.py" --desktop-client "$DESKTOP_CLIENT" --out "$DESKTOP_DEFINES" > /dev/null
  EXTRA_BUILD_ARGS+=("--dart-define-from-file=$DESKTOP_DEFINES")
  print_success "Desktop OAuth-клиент будет вшит в сборку: $DESKTOP_CLIENT"
else
  print_warning "Desktop OAuth-клиент не найден ($DESKTOP_CLIENT): при входе в Google приложение попросит JSON"
fi

# ------------------------------------------------------------------------------
# 3. Контроль целостности репозитория
# ------------------------------------------------------------------------------
print_step "Проверка архитектурных границ и целостности кода..."
cd "$ROOT_DIR"
python3 tool/check_workspace.py
python3 tool/generate_runner.py --check

print_step "Обновление файлов локализации ARB..."
(
  cd "$MANAGER_DIR"
  flutter gen-l10n
)

# ------------------------------------------------------------------------------
# 4. Очистка (при запросе) и загрузка зависимостей
# ------------------------------------------------------------------------------
if [ "$DO_CLEAN" = true ]; then
  print_step "Очистка кэша сборки (flutter clean)..."
  (
    cd "$MANAGER_DIR"
    flutter clean
  )
fi

print_step "Загрузка зависимостей Dart/Flutter..."
flutter pub get --enforce-lockfile || flutter pub get

# ------------------------------------------------------------------------------
# 5. Сборка Linux приложения
# ------------------------------------------------------------------------------
print_step "Компиляция TunHub Manager под Linux ($BUILD_MODE)..."
(
  cd "$MANAGER_DIR"
  flutter build linux "--$BUILD_MODE" --no-pub "${EXTRA_BUILD_ARGS[@]}"
)

BUNDLE_DIR="$MANAGER_DIR/build/linux/x64/$BUILD_MODE/bundle"
EXECUTABLE="$BUNDLE_DIR/tunhub"
MIHOMO_BIN="$BUNDLE_DIR/lib/tunhub-mihomo"
LIBAPP="$BUNDLE_DIR/lib/libapp.so"

if [ ! -f "$EXECUTABLE" ]; then
  print_error "Исполняемый файл $EXECUTABLE не найден после сборки!"
  exit 1
fi

# Flutter для Linux пишет version.json из pubspec и не учитывает --build-name /
# --build-number, а встроенное обновление берёт текущую версию именно оттуда.
VERSION_JSON="$BUNDLE_DIR/data/flutter_assets/version.json"
python3 - "$VERSION_JSON" "$VERSION" "$BUILD_NUMBER" << 'PY'
import json, os, sys, tempfile
path, version, build = sys.argv[1:]
with open(path, encoding='utf-8') as source:
    info = json.load(source)
if (info.get('version'), info.get('build_number')) != (version, build):
    info.update(version=version, build_number=build)
    handle, temp = tempfile.mkstemp(dir=os.path.dirname(path))
    with os.fdopen(handle, 'w', encoding='utf-8') as target:
        json.dump(info, target, separators=(',', ':'))
    os.chmod(temp, 0o644)
    os.replace(temp, path)
PY
print_success "version.json: $VERSION (build $BUILD_NUMBER)"

# Убеждаемся в наличии прав на запуск
chmod +x "$EXECUTABLE"
if [ -f "$MIHOMO_BIN" ]; then
  chmod +x "$MIHOMO_BIN"
fi

print_success "Сборка завершена успешно: $EXECUTABLE"

# ------------------------------------------------------------------------------
# 6. Проверка динамических библиотек через ldd
# ------------------------------------------------------------------------------
print_step "Проверка зависимостей динамической линковки (ldd)..."
LDD_ERRORS=0

check_ldd() {
  local target="$1"
  if [ -f "$target" ]; then
    local missing
    missing=$(ldd "$target" 2>&1 | grep "not found" || true)
    if [ -n "$missing" ]; then
      print_error "В файле $target обнаружены отсутствующие библиотеки:"
      echo "$missing"
      LDD_ERRORS=$((LDD_ERRORS + 1))
    else
      print_success "Линковка $target корректна"
    fi
  fi
}

check_ldd "$EXECUTABLE"
check_ldd "$LIBAPP"

if [ $LDD_ERRORS -gt 0 ]; then
  print_error "Обнаружены ошибки динамической линковки! Приложение может не запуститься."
  exit 1
fi

# ------------------------------------------------------------------------------
# 7. Упаковка релизного архива (tar.gz) — тем же упаковщиком, что в CI
# ------------------------------------------------------------------------------
# Архив с install.sh, .desktop, иконкой и маркером install-kind: его ставят
# `./install.sh`, и встроенное обновление знает, как приложение установлено.
if [ "$DO_ARCHIVE" = true ] && [ "$BUILD_MODE" != release ]; then
  print_warning "Debug-сборка не упаковывается: архив только для --release"
  DO_ARCHIVE=false
fi
if [ "$DO_ARCHIVE" = true ]; then
  print_step "Упаковка бандла в релизный архив..."

  RELEASES_DIR="$MANAGER_DIR/build/releases"
  mkdir -p "$RELEASES_DIR"
  ARCHIVE_NAME="$(python3 "$ROOT_DIR/tool/ci/package.py" name --version "$VERSION" --kind linux-tarball)"
  ARCHIVE_PATH="$RELEASES_DIR/$ARCHIVE_NAME"
  rm -f -- "$ARCHIVE_PATH" "$ARCHIVE_PATH.sha256"

  SOURCE_DATE_EPOCH="${SOURCE_DATE_EPOCH:-$(git -C "$ROOT_DIR" log -1 --format=%ct)}" \
    python3 "$ROOT_DIR/tool/ci/package.py" tarball --bundle "$BUNDLE_DIR" --version "$VERSION" --out "$RELEASES_DIR"

  ARCHIVE_SIZE=$(wc -c < "$ARCHIVE_PATH")
  ARCHIVE_SHA=$(sha256sum "$ARCHIVE_PATH" | awk '{print $1}')
  echo "$ARCHIVE_SHA  $ARCHIVE_NAME" > "$ARCHIVE_PATH.sha256"

  print_success "Релизный архив создан: $ARCHIVE_PATH"
  echo "  Размер:  $ARCHIVE_SIZE байт"
  echo "  SHA-256: $ARCHIVE_SHA"
fi

# ------------------------------------------------------------------------------
# Итог
# ------------------------------------------------------------------------------
echo ""
echo -e "${GREEN}${BOLD}================================================================${NC}"
echo -e "${GREEN}${BOLD}              Сборка TunHub успешно завершена!                 ${NC}"
echo -e "${GREEN}${BOLD}================================================================${NC}"
echo ""
echo "Бинарный бандл готов к запуску:"
echo "  $EXECUTABLE"
echo ""
if [ "$DO_ARCHIVE" = true ]; then
  echo "Релизный архив:"
  echo "  $ARCHIVE_PATH"
  echo "  (Контрольная сумма: $ARCHIVE_PATH.sha256)"
  echo ""
  echo "Установка для текущего пользователя (~/.local/opt/tunhub):"
  echo "  tar -xzf $ARCHIVE_PATH -C <каталог> && <каталог>/${ARCHIVE_NAME%.tar.gz}/install.sh"
  echo ""
fi
echo "Запуск приложения:"
echo "  cd $BUNDLE_DIR && ./tunhub"
echo ""
