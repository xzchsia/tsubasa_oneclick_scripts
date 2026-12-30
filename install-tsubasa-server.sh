#!/usr/bin/env bash
set -Eeuo pipefail

# Tsubasa server one-click installer for Ubuntu 24.04 x86_64.
# Downloads the latest GitHub *stable release* (not prereleases).

REPO="AFK-in-RL/tsubasa"
SERVICE_NAME="tsubasa-tun"
INSTALL_DIR="/usr/local/bin"
ETC_DIR="/etc/tsubasa"
ENV_FILE="${ETC_DIR}/tun.env"
UNIT_FILE="/etc/systemd/system/${SERVICE_NAME}.service"
PORT="15300"
TUN_ADDR="10.9.0.1/24"
WORK_DIR="$(mktemp -d)"
trap 'rm -rf "$WORK_DIR"' EXIT

log()  { printf '\n[INFO] %s\n' "$*"; }
warn() { printf '\n[WARN] %s\n' "$*" >&2; }
die()  { printf '\n[ERROR] %s\n' "$*" >&2; exit 1; }

cleanup_on_error() {
  local rc=$?
  if [[ $rc -ne 0 ]]; then
    warn "安装未完成。可查看日志并重新运行脚本。"
  fi
}
trap cleanup_on_error ERR

[[ $EUID -eq 0 ]] || die "请使用 sudo 运行：sudo bash $0"
[[ -r /etc/os-release ]] || die "无法识别操作系统。"
. /etc/os-release
[[ "${ID:-}" == "ubuntu" ]] || warn "当前系统不是 Ubuntu，脚本仍会尝试继续。"
[[ "$(uname -m)" == "x86_64" ]] || die "此脚本目前只支持 x86_64。"

command -v python3 >/dev/null 2>&1 || die "缺少 python3，请先安装 python3。"

echo "=========================================="
echo "       Tsubasa Ubuntu 服务端一键安装"
echo "=========================================="
echo

read -r -p "请输入服务器公网 IPv4 地址：" PUBLIC_IP
python3 - "$PUBLIC_IP" <<'PY'
import ipaddress, sys
try:
    ip = ipaddress.ip_address(sys.argv[1])
    if ip.version != 4 or ip.is_private or ip.is_loopback or ip.is_unspecified:
        raise ValueError()
except Exception:
    print("请输入有效的公网 IPv4 地址。", file=sys.stderr)
    sys.exit(1)
PY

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

log "安装依赖工具"
export DEBIAN_FRONTEND=noninteractive
apt-get update
apt-get install -y ca-certificates curl jq tar unzip file python3

log "查询 GitHub 最新正式 Release"
API_URL="https://api.github.com/repos/${REPO}/releases/latest"
curl -fsSL --retry 3 "$API_URL" -o "${WORK_DIR}/release.json"

TAG="$(jq -r '.tag_name // empty' "${WORK_DIR}/release.json")"
[[ -n "$TAG" ]] || die "GitHub API 未返回正式 Release。"

# Select a Linux x86_64 archive. Print candidate names if no match is found.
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
install -m 0755 "$BIN" "${INSTALL_DIR}/tsubasa-tun"

log "写入服务端密码配置"
install -d -m 0700 "$ETC_DIR"
umask 077
printf 'TSUBASA_PASSWORD=%s\n' "$PASSWORD" > "$ENV_FILE"
chmod 0600 "$ENV_FILE"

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

[Install]
WantedBy=multi-user.target
EOF

systemctl daemon-reload
systemctl enable "$SERVICE_NAME"

log "配置 Ubuntu UFW（如果已启用）"
if command -v ufw >/dev/null 2>&1 && ufw status 2>/dev/null | grep -q "Status: active"; then
  ufw allow "${PORT}/udp"
  log "已在 UFW 中放行 UDP ${PORT}"
else
  log "UFW 未启用；未修改本机防火墙。"
fi

log "启动服务"
systemctl restart "$SERVICE_NAME"
sleep 2
if ! systemctl is-active --quiet "$SERVICE_NAME"; then
  systemctl status "$SERVICE_NAME" --no-pager || true
  journalctl -u "$SERVICE_NAME" -n 80 --no-pager || true
  die "服务启动失败，请根据上方日志排查。"
fi

log "生成 Windows 客户端连接链接"
# -link prints the import link and exits; it is deliberately NOT part of ExecStart.
set +e
LINK_OUTPUT="$(TSUBASA_PASSWORD="$PASSWORD" "${INSTALL_DIR}/tsubasa-tun" \
  -mode server -tun-addr "$TUN_ADDR" -gateway -fec -streams -multi \
  -listen ":${PORT}" -link "$PUBLIC_IP" 2>&1)"
LINK_RC=$?
set -e

LINK="$(printf '%s\n' "$LINK_OUTPUT" | grep -oE 'tsubasa://[^[:space:]]+' | tail -n 1 || true)"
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
  echo "服务：$(systemctl is-active "$SERVICE_NAME")"
  echo "UDP 端口：${PORT}"
  echo "公网 IP：${PUBLIC_IP}"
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
