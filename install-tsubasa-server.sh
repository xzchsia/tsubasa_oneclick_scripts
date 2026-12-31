#!/usr/bin/env bash
set -Eeuo pipefail

# Tsubasa server one-click installer for Ubuntu 24.04 x86_64.
# Downloads the latest GitHub *stable release* (not prereleases).

REPO="AFK-in-RL/tsubasa"
SERVICE_NAME="tsubasa-tun"
INSTALL_DIR="/usr/local/bin"
ETC_DIR="/etc/tsubasa"
ENV_FILE="${ETC_DIR}/tun.env"
VERSION_FILE="${ETC_DIR}/version"
HOST_FILE="${ETC_DIR}/server-host"
PORT_FILE="${ETC_DIR}/port"
UNIT_FILE="/etc/systemd/system/${SERVICE_NAME}.service"
PORT="15300"
TUN_ADDR="10.9.0.1/24"
WORK_DIR=""
STAGED_BIN=""
VERSION_STAGE=""
cleanup() {
  [[ -z "$STAGED_BIN" ]] || rm -f -- "$STAGED_BIN"
  [[ -z "$VERSION_STAGE" ]] || rm -f -- "$VERSION_STAGE"
  [[ -z "$WORK_DIR" ]] || rm -rf -- "$WORK_DIR"
}

log()  { printf '\n[INFO] %s\n' "$*"; }
warn() { printf '\n[WARN] %s\n' "$*" >&2; }
die()  { printf '\n[ERROR] %s\n' "$*" >&2; exit 1; }

cleanup_on_error() {
  local rc=$?
  if [[ $rc -ne 0 ]]; then
    warn "操作未完成。可查看日志并重新运行脚本。"
  fi
}

fetch_latest_binary() {
  log "查询 GitHub 最新正式 Release"
  local api_url="https://api.github.com/repos/${REPO}/releases/latest"
  curl -fsSL --retry 3 "$api_url" -o "${WORK_DIR}/release.json"

  TAG="$(jq -r '.tag_name // empty' "${WORK_DIR}/release.json")"
  [[ -n "$TAG" ]] || die "GitHub API 未返回正式 Release。"
  LATEST_VERSION="${TAG#v}"
  [[ "$LATEST_VERSION" =~ ^[0-9]+([.][0-9]+)*(-[A-Za-z0-9.+~-]+)?$ ]] ||
    die "无法识别 Release 版本号：${TAG}"

  ASSET_URL="$(jq -r '
    .assets[]
    | select(.name | test("(?i)(linux.*(amd64|x86_64)|(amd64|x86_64).*linux)"))
    | select(.name | test("(?i)\\.(tar\\.gz|tgz|zip)$"))
    | .browser_download_url
  ' "${WORK_DIR}/release.json" | head -n 1)"

  if [[ -z "$ASSET_URL" ]]; then
    echo "本次 Release 的附件列表：" >&2
    jq -r '.assets[].name' "${WORK_DIR}/release.json" >&2
    die "没有自动识别到 Linux x86_64 压缩包。请把附件列表发给维护者核对。"
  fi

  ASSET_NAME="$(basename "$ASSET_URL" | sed 's/[?#].*$//')"
  log "下载 ${TAG}：${ASSET_NAME}"
  curl -fL --retry 3 "$ASSET_URL" -o "${WORK_DIR}/${ASSET_NAME}"

  mkdir -p "${WORK_DIR}/unpack"
  case "$ASSET_NAME" in
    *.zip) unzip -q "${WORK_DIR}/${ASSET_NAME}" -d "${WORK_DIR}/unpack" ;;
    *.tar.gz|*.tgz) tar -xzf "${WORK_DIR}/${ASSET_NAME}" -C "${WORK_DIR}/unpack" ;;
    *) die "不支持的压缩包格式：${ASSET_NAME}" ;;
  esac

  BIN="$(find "${WORK_DIR}/unpack" -type f -name 'tsubasa-tun' -print -quit)"
  [[ -n "$BIN" ]] || die "压缩包内未找到 tsubasa-tun。"
}

parse_arguments() {
  case "${1:-}" in
    "")
      [[ $# -eq 0 ]] || die "用法：sudo bash $0"
      ;;
    -h|--help)
      [[ $# -eq 1 ]] || die "用法：sudo bash $0"
      echo "用法：sudo bash $0"
      echo "  不加参数：显示菜单，选择安装、升级、显示客户端链接、卸载或退出"
      exit 0
      ;;
    *)
      die "未知参数：$1。用法：sudo bash $0"
      ;;
  esac
}

uninstall_server() {
  echo
  warn "此操作将停止并禁用服务，删除服务单元、${INSTALL_DIR}/tsubasa-tun 和 ${ETC_DIR}（包含连接密码）。"
  warn "不会自动删除 UFW 规则；如需清理，请在卸载后手动检查防火墙规则。"
  if ! read -r -p "确认卸载？请输入 yes：" UNINSTALL_CONFIRM; then
    log "未收到确认，取消卸载。"
    return 0
  fi
  [[ "$UNINSTALL_CONFIRM" == "yes" ]] || {
    log "未确认卸载，未修改系统。"
    return 0
  }

  command -v systemctl >/dev/null 2>&1 || die "缺少 systemctl，无法安全停止和移除服务。"
  local unit_load_state=""
  unit_load_state="$(systemctl show --property=LoadState --value "$SERVICE_NAME")" ||
    die "无法查询 systemd 服务状态；未删除任何服务文件或配置。"
  [[ "$unit_load_state" != "error" ]] ||
    die "systemd 无法加载 ${SERVICE_NAME}；未删除任何服务文件或配置。"

  if [[ -e "$UNIT_FILE" || -L "$UNIT_FILE" ]]; then
    systemctl stop "$SERVICE_NAME" || die "无法停止 ${SERVICE_NAME}；未删除服务文件或配置。"
    systemctl disable "$SERVICE_NAME" || die "无法禁用 ${SERVICE_NAME}；未删除服务文件或配置。"
  else
    if systemctl is-active --quiet "$SERVICE_NAME"; then
      systemctl stop "$SERVICE_NAME" || die "无法停止 ${SERVICE_NAME}；未删除二进制或配置。"
    fi
    if systemctl is-enabled --quiet "$SERVICE_NAME"; then
      systemctl disable "$SERVICE_NAME" || die "无法禁用 ${SERVICE_NAME}；未删除二进制或配置。"
    fi
  fi

  rm -f -- "$UNIT_FILE" "${INSTALL_DIR}/tsubasa-tun"
  systemctl daemon-reload || die "已停止服务，但 systemd daemon-reload 失败；配置目录尚未删除。"
  rm -rf -- "$ETC_DIR"

  log "卸载完成：服务、服务单元、服务端二进制和 ${ETC_DIR} 配置已移除。"
  warn "UFW 规则未改动；请按需手动删除此前放行的 UDP 端口规则。"
}

read_binary_version() {
  local binary="$1"
  local output=""
  local version=""

  if output="$("$binary" -version 2>&1)"; then
    version="$(printf '%s\n' "$output" | awk 'NR == 1 { print $2 }')"
  fi

  if [[ ! "$version" =~ ^[0-9]+([.][0-9]+)*(-[A-Za-z0-9.+~-]+)?$ ]] && [[ -s "$VERSION_FILE" ]]; then
    version="$(<"$VERSION_FILE")"
  fi

  [[ "$version" =~ ^[0-9]+([.][0-9]+)*(-[A-Za-z0-9.+~-]+)?$ ]] ||
    die "无法读取已安装版本（$binary -version）；未修改现有服务。"
  printf '%s\n' "$version"
}

validate_environment() {
  [[ $EUID -eq 0 ]] || die "请使用 sudo 运行：sudo bash $0"
  [[ -r /etc/os-release ]] || die "无法识别操作系统。"
  . /etc/os-release
  [[ "${ID:-}" == "ubuntu" ]] || warn "当前系统不是 Ubuntu，脚本仍会尝试继续。"
  [[ "$(uname -m)" == "x86_64" ]] || die "此脚本目前只支持 x86_64。"
}

service_is_running() {
  local properties=""
  local property=""
  local value=""
  local active_state=""
  local sub_state=""
  local main_pid=""

  properties="$(systemctl show -p ActiveState -p SubState -p MainPID "$SERVICE_NAME")" || return 1
  while IFS='=' read -r property value; do
    case "$property" in
      ActiveState) active_state="$value" ;;
      SubState) sub_state="$value" ;;
      MainPID) main_pid="$value" ;;
    esac
  done <<< "$properties"

  SERVICE_MAIN_PID="$main_pid"
  [[ "$active_state" == "active" &&
    "$sub_state" == "running" &&
    "$main_pid" =~ ^[1-9][0-9]*$ ]]
}

wait_for_service() {
  local attempt=0
  while (( attempt < 15 )); do
    if service_is_running; then
      log "服务已进入运行状态（PID ${SERVICE_MAIN_PID}）。"
      return 0
    fi
    sleep 1
    ((attempt += 1))
  done
  return 1
}

show_service_diagnostics() {
  systemctl show -p ActiveState -p SubState -p MainPID --no-pager "$SERVICE_NAME" || true
  systemctl status "$SERVICE_NAME" --no-pager || true
  journalctl -u "$SERVICE_NAME" -n 80 --no-pager || true
}

upgrade_server() {
  [[ -x "${INSTALL_DIR}/tsubasa-tun" ]] || die "没有找到已安装的 ${INSTALL_DIR}/tsubasa-tun。"
  [[ -f "$ENV_FILE" && -f "$UNIT_FILE" ]] || die "没有找到现有服务配置；请先运行安装模式。"
  for cmd in curl jq tar unzip dpkg systemctl install; do
    command -v "$cmd" >/dev/null 2>&1 || die "缺少命令 $cmd；请先安装该依赖后重试。"
  done
  SERVICE_TYPE="$(systemctl show --property=Type --value "$SERVICE_NAME")"
  [[ "$SERVICE_TYPE" == "simple" ]] ||
    die "现有服务类型为 ${SERVICE_TYPE}，不是预期的 simple；请先选择安装/重新配置以修复 systemd 服务。"

  echo "=========================================="
  echo "       Tsubasa Ubuntu 服务端升级"
  echo "=========================================="
  fetch_latest_binary

  CURRENT_VERSION="$(read_binary_version "${INSTALL_DIR}/tsubasa-tun")"
  log "当前版本：${CURRENT_VERSION}；GitHub 最新版本：${LATEST_VERSION}"
  if ! dpkg --compare-versions "$LATEST_VERSION" gt "$CURRENT_VERSION"; then
    log "当前版本已是最新版本或高于 GitHub 最新版，无需升级。"
    return 0
  fi

  read -r -p "发现新版本 ${LATEST_VERSION}，是否升级？[y/N] " CONFIRM_UPGRADE
  case "$CONFIRM_UPGRADE" in
    y|Y|yes|YES) ;;
    *) log "已取消升级，未修改现有服务。"; return 0 ;;
  esac

  TARGET_BIN="${INSTALL_DIR}/tsubasa-tun"
  STAGED_BIN="${INSTALL_DIR}/.tsubasa-tun.new.$$"
  BACKUP_BIN="${WORK_DIR}/tsubasa-tun.previous"
  install -m 0755 "$BIN" "$STAGED_BIN"
  STAGED_VERSION="$(read_binary_version "$STAGED_BIN")"
  [[ "$STAGED_VERSION" == "$LATEST_VERSION" ]] ||
    die "下载的客户端版本为 ${STAGED_VERSION}，与 Release 版本 ${LATEST_VERSION} 不一致。"
  cp -p "$TARGET_BIN" "$BACKUP_BIN"

  SERVICE_WAS_ACTIVE=0
  if systemctl is-active --quiet "$SERVICE_NAME"; then
    service_is_running ||
      die "systemd 将服务标记为 active，但主进程未处于 running 状态；请先选择安装/重新配置以修复服务。"
    SERVICE_WAS_ACTIVE=1
    systemctl stop "$SERVICE_NAME"
  fi
  if ! mv -f "$STAGED_BIN" "$TARGET_BIN"; then
    if [[ "$SERVICE_WAS_ACTIVE" -eq 1 ]]; then
      systemctl start "$SERVICE_NAME" || true
    fi
    die "无法替换服务端二进制；现有服务配置未修改。"
  fi
  STAGED_BIN=""

  if [[ "$SERVICE_WAS_ACTIVE" -eq 1 ]]; then
    if ! systemctl start "$SERVICE_NAME" || ! wait_for_service; then
      warn "新版本启动失败，正在恢复旧版二进制。"
      systemctl stop "$SERVICE_NAME" >/dev/null 2>&1 || true
      STAGED_BIN="${INSTALL_DIR}/.tsubasa-tun.new.$$"
      install -m 0755 "$BACKUP_BIN" "$STAGED_BIN"
      mv -f "$STAGED_BIN" "$TARGET_BIN"
      STAGED_BIN=""
      if ! systemctl start "$SERVICE_NAME" || ! wait_for_service; then
        warn "旧版二进制已恢复，但服务未进入运行状态；请检查 systemctl status ${SERVICE_NAME}。"
        show_service_diagnostics
      fi
      die "升级失败，已尝试回滚到 ${CURRENT_VERSION}。"
    fi
  fi

  printf '%s\n' "$LATEST_VERSION" > "${WORK_DIR}/version"
  VERSION_STAGE="${ETC_DIR}/.version.new.$$"
  install -m 0644 "${WORK_DIR}/version" "$VERSION_STAGE"
  mv -f "$VERSION_STAGE" "$VERSION_FILE"
  VERSION_STAGE=""
  log "升级完成：${CURRENT_VERSION} -> ${LATEST_VERSION}"
  if [[ "$SERVICE_WAS_ACTIVE" -eq 1 ]]; then
    log "服务已重启并保持运行；密码、端口和 systemd 配置均已保留。"
  else
    log "原服务处于停止状态，已更新二进制但没有启动服务；配置已保留。"
  fi
}

normalize_server_host() {
  python3 - "$1" <<'PY'
import ipaddress
import re
import sys

host = sys.argv[1].strip()
if host.endswith("."):
    host = host[:-1]

try:
    address = ipaddress.ip_address(host)
except ValueError:
    address = None

if address is not None:
    if address.version != 4 or address.is_private or address.is_loopback or address.is_unspecified:
        sys.exit(1)
    print(address)
    sys.exit(0)

try:
    hostname = host.encode("idna").decode("ascii").lower()
except UnicodeError:
    sys.exit(1)

label_pattern = re.compile(r"^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$")
labels = hostname.split(".")
if len(hostname) > 253 or len(labels) < 2 or any(
    len(label) > 63 or not label_pattern.fullmatch(label) for label in labels
):
    sys.exit(1)

print(hostname)
PY
}

read_server_host() {
  local prompt="${1:-请输入服务器公网 IPv4 或域名（域名需配置 A 记录）：}"
  local input=""

  command -v python3 >/dev/null 2>&1 || die "缺少 python3，无法验证服务器地址。"
  if ! read -r -p "$prompt" input; then
    die "未输入服务器地址。"
  fi
  SERVER_HOST="$(normalize_server_host "$input")" ||
    die "请输入有效的公网 IPv4 地址或 DNS 域名。"
}

prompt_server_config() {
  read_server_host

  echo
  echo "连接密码："
  echo "  1) 自动生成随机密码（推荐）"
  echo "  2) 手动输入密码（至少 20 位，仅允许字母、数字、_、-）"
  read -r -p "请选择 [1]：" PW_CHOICE
  PW_CHOICE="${PW_CHOICE:-1}"
  if [[ "$PW_CHOICE" == "2" ]]; then
    read -r -s -p "请输入连接密码：" PASSWORD
    echo
    [[ "$PASSWORD" =~ ^[A-Za-z0-9_-]{20,}$ ]] || die "密码格式不符合要求。"
    read -r -s -p "请再次输入密码：" PASSWORD2
    echo
    [[ "$PASSWORD" == "$PASSWORD2" ]] || die "两次输入的密码不一致。"
  else
    PASSWORD="$(openssl rand -hex 32 2>/dev/null || true)"
    if [[ -z "$PASSWORD" ]]; then
      PASSWORD="$(python3 -c 'import secrets; print(secrets.token_hex(32))')"
    fi
  fi

  echo
  read -r -p "UDP 监听端口 [15300]：" INPUT_PORT
  PORT="${INPUT_PORT:-15300}"
  [[ "$PORT" =~ ^[0-9]+$ ]] && (( PORT >= 1 && PORT <= 65535 )) || die "端口必须是 1-65535 之间的整数。"
}

install_dependencies() {
  log "安装依赖工具"
  export DEBIAN_FRONTEND=noninteractive
  apt-get update
  apt-get install -y ca-certificates curl jq tar unzip file python3
}

install_server_binary() {
  fetch_latest_binary
  STAGED_BIN="${INSTALL_DIR}/.tsubasa-tun.new.$$"
  install -m 0755 "$BIN" "$STAGED_BIN"
  "$STAGED_BIN" -version >/dev/null 2>&1 ||
    die "下载的 tsubasa-tun 无法运行；现有服务端二进制未替换。"
  mv -f "$STAGED_BIN" "${INSTALL_DIR}/tsubasa-tun"
  STAGED_BIN=""
}

write_server_configuration() {
  log "写入服务端密码配置"
  install -d -m 0700 "$ETC_DIR"
  umask 077
  printf 'TSUBASA_PASSWORD=%s\n' "$PASSWORD" > "$ENV_FILE"
  chmod 0600 "$ENV_FILE"
  printf '%s\n' "$LATEST_VERSION" > "$VERSION_FILE"
  chmod 0644 "$VERSION_FILE"
  printf '%s\n' "$SERVER_HOST" > "$HOST_FILE"
  chmod 0644 "$HOST_FILE"
  printf '%s\n' "$PORT" > "$PORT_FILE"
  chmod 0644 "$PORT_FILE"

  log "创建 systemd 服务"
  cat > "$UNIT_FILE" <<EOF
[Unit]
Description=Tsubasa Tunnel Server
Wants=network-online.target
After=network-online.target

[Service]
Type=simple
EnvironmentFile=${ENV_FILE}
ExecStart=${INSTALL_DIR}/tsubasa-tun -mode server -tun-addr ${TUN_ADDR} -gateway -fec -streams -multi -listen :${PORT}
Restart=on-failure
RestartSec=5
LimitNOFILE=1048576
RemainAfterExit=no

[Install]
WantedBy=multi-user.target
EOF
  chmod 0644 "$UNIT_FILE"

  systemctl daemon-reload
  SERVICE_TYPE="$(systemctl show --property=Type --value "$SERVICE_NAME")"
  [[ "$SERVICE_TYPE" == "simple" ]] ||
    die "systemd 未加载预期的 simple 服务配置（当前类型：${SERVICE_TYPE}）。"
  systemctl enable "$SERVICE_NAME"
}

configure_firewall() {
  log "配置 Ubuntu UFW（如果已启用）"
  if command -v ufw >/dev/null 2>&1 && ufw status 2>/dev/null | grep -q "Status: active"; then
    ufw allow "${PORT}/udp"
    log "已在 UFW 中放行 UDP ${PORT}"
  else
    log "UFW 未启用；未修改本机防火墙。"
  fi
}

start_server() {
  log "启动服务"
  systemctl restart "$SERVICE_NAME"
  if ! wait_for_service; then
    show_service_diagnostics
    die "服务未进入运行状态（要求 ActiveState=active、SubState=running 且 MainPID 非零），请根据上方日志排查。"
  fi
}

generate_connection_link() {
  local output=""
  if output="$(TSUBASA_PASSWORD="$PASSWORD" "${INSTALL_DIR}/tsubasa-tun" \
    -mode server -tun-addr "$TUN_ADDR" -gateway -fec -streams -multi \
    -listen ":${PORT}" -link "$SERVER_HOST" 2>&1)"; then
    LINK_RC=0
  else
    LINK_RC=$?
  fi

  LINK_OUTPUT="$output"
  LINK="$(printf '%s\n' "$LINK_OUTPUT" | grep -oE 'tsubasa://[^[:space:]]+' | tail -n 1 || true)"
}

show_connection_details() {
  log "生成 Windows 客户端连接链接"
  # -link prints the import link and exits; it is deliberately NOT part of ExecStart.
  generate_connection_link
  if ! service_is_running; then
    show_service_diagnostics
    die "服务在生成连接链接后未保持运行。"
  fi

  if [[ $LINK_RC -ne 0 || -z "$LINK" ]]; then
    warn "服务已启动，但未能从 -link 输出中自动提取连接链接。"
    echo "$LINK_OUTPUT"
    warn "请核对当前版本的 -link 输出格式；不要把密码公开发送。"
  else
    echo
    echo "=========================================="
    echo "             安装完成"
    echo "=========================================="
    echo "版本：${TAG}"
    echo "服务：running（PID ${SERVICE_MAIN_PID}）"
    echo "UDP 端口：${PORT}"
    echo "服务器地址：${SERVER_HOST}"
    echo
    echo "Windows 客户端连接链接（请妥善保管）："
    echo "$LINK"
    echo
    echo "服务状态： sudo systemctl status ${SERVICE_NAME}"
    echo "查看日志： sudo journalctl -u ${SERVICE_NAME} -f"
    echo "重启服务： sudo systemctl restart ${SERVICE_NAME}"
    echo "=========================================="
  fi

  echo
  warn "还需要在 Oracle Cloud NSG / Security List 入站规则中放行 UDP ${PORT}。"
  warn "不要开放 TCP 1080；Windows SOCKS5 仅监听本机 127.0.0.1。"
  warn "连接链接包含密码，请勿公开分享。"
}

show_saved_connection_link() {
  [[ -x "${INSTALL_DIR}/tsubasa-tun" && -f "$ENV_FILE" && -f "$UNIT_FILE" ]] ||
    die "未检测到已安装的服务配置；请先选择 1 安装后再查看连接链接。"
  command -v python3 >/dev/null 2>&1 || die "缺少 python3，无法验证已保存的服务器地址。"

  PASSWORD="$(sed -n 's/^TSUBASA_PASSWORD=//p' "$ENV_FILE")"
  [[ -n "$PASSWORD" ]] || die "已安装配置中没有可用密码；请重新安装或检查 ${ENV_FILE}。"

  if [[ -s "$HOST_FILE" ]]; then
    SERVER_HOST="$(normalize_server_host "$(<"$HOST_FILE")")" ||
      die "已保存的服务器地址无效；请检查 ${HOST_FILE}。"
  else
    warn "当前安装未保存服务器地址，请输入之前用于连接的公网 IPv4 或域名。"
    read_server_host "请输入当前服务器公网 IPv4 或域名："
  fi

  if [[ -s "$PORT_FILE" ]]; then
    PORT="$(<"$PORT_FILE")"
  else
    PORT="$(sed -n 's/.*-listen :\([0-9][0-9]*\).*/\1/p' "$UNIT_FILE" | head -n 1)"
  fi
  [[ "$PORT" =~ ^[0-9]{1,5}$ ]] && (( 10#$PORT >= 1 && 10#$PORT <= 65535 )) ||
    die "无法从已安装配置读取有效的 UDP 端口；请重新安装或检查 ${UNIT_FILE}。"

  generate_connection_link
  if [[ "$LINK_RC" -ne 0 || -z "$LINK" ]]; then
    warn "无法从当前配置生成连接链接。"
    echo "$LINK_OUTPUT"
    die "请检查密码、服务器地址和客户端版本。"
  fi

  if [[ ! -s "$HOST_FILE" ]]; then
    printf '%s\n' "$SERVER_HOST" > "$HOST_FILE"
    chmod 0644 "$HOST_FILE"
  fi
  if [[ ! -s "$PORT_FILE" ]]; then
    printf '%s\n' "$PORT" > "$PORT_FILE"
    chmod 0644 "$PORT_FILE"
  fi

  echo
  echo "=========================================="
  echo "Windows 客户端连接链接（请妥善保管）："
  echo "$LINK"
  echo "服务器地址：${SERVER_HOST}"
  echo "UDP 端口：${PORT}"
  echo "=========================================="
}

install_server() {
  command -v python3 >/dev/null 2>&1 || die "缺少 python3，请先安装 python3。"
  echo "=========================================="
  echo "       Tsubasa Ubuntu 服务端一键安装"
  echo "=========================================="
  echo

  prompt_server_config
  install_dependencies
  install_server_binary
  write_server_configuration
  configure_firewall
  start_server
  show_connection_details
}

main() {
  parse_arguments "$@"
  local menu_choice=""

  echo "=========================================="
  echo "       Tsubasa Ubuntu 服务端管理"
  echo "=========================================="
  echo "  1) 安装 / 重新配置服务端"
  echo "  2) 检查并升级服务端"
  echo "  7) 显示 Windows 客户端连接链接"
  echo "  9) 卸载服务端及其配置"
  echo "  0) 退出"
  echo

  while true; do
    if ! read -r -p "请选择 [1/2/7/9/0]：" menu_choice; then
      log "未收到选择，退出脚本。"
      return 0
    fi

    case "$menu_choice" in
      0)
        log "已退出。"
        return 0
        ;;
      9)
        validate_environment
        uninstall_server
        return 0
        ;;
      7)
        validate_environment
        show_saved_connection_link
        return 0
        ;;
      1|2)
        validate_environment
        WORK_DIR="$(mktemp -d)"
        trap cleanup EXIT
        trap cleanup_on_error ERR
        if [[ "$menu_choice" == "1" ]]; then
          install_server
        else
          upgrade_server
        fi
        return 0
        ;;
      *)
        warn "无效选项，请输入 1、2、7、9 或 0。"
        ;;
    esac
  done
}

main "$@"
