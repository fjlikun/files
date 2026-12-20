#!/usr/bin/env bash
# ============================================================================
# nginx-add-proxy.sh —— 方式二：端口映射（反向代理）
#
# 把一个对外端口反向代理到后端服务（如 127.0.0.1:3000）：
#   server { listen <端口>; location / { proxy_pass http://后端; ... } }
# 交互输入：配置名 / 监听端口 / 后端地址 / 是否 default_server
#           （默认否，否时必须填 server_name）/ 是否透传真实 IP 头 / 是否支持 WebSocket
#
# 用法： bash nginx-add-proxy.sh
# 前置： 已运行 Init-altare.sh 装好 nginx
# ============================================================================

set -e

CONF_DIR="${CONF_DIR:-/etc/nginx/conf.d}"

log()  { echo "[INFO]  $*"; }
warn() { echo "[WARN]  $*"; }
ok()   { echo "[OK]    $*"; }
err()  { echo "[ERROR] $*" >&2; exit 1; }

valid_port() {
    case "$1" in ''|*[!0-9]*) return 1 ;; esac
    [ "$1" -ge 1 ] && [ "$1" -le 65535 ]
}

valid_name() {
    case "$1" in *[!A-Za-z0-9_-]*|'') return 1 ;; *) return 0 ;; esac
}

check_root() {
    [ "$(id -u)" -eq 0 ] || err "需要 root 权限运行（当前 UID=$(id -u)）"
}

# ---- 交互采集 ----
read -r -p "站点配置名（字母/数字/_/-，生成 conf.d/<名>.conf）: " NAME
valid_name "$NAME" || err "配置名不合法，只能用字母、数字、_、-"
CONF="$CONF_DIR/${NAME}.conf"
[ -e "$CONF" ] && warn "配置文件 $CONF 已存在，将被覆盖"

while true; do
    read -r -p "对外监听端口: " PORT
    valid_port "$PORT" && break
    warn "端口无效，请输入 1-65535 之间的数字"
done

read -r -p "后端地址（如 http://127.0.0.1:3000 或 http://unix:/run/app.sock）: " BACKEND
[ -n "$BACKEND" ] || err "后端地址不能为空"
case "$BACKEND" in
    http://*|https://*) ;;
    *) warn "后端地址未带 scheme，自动补 http://"; BACKEND="http://${BACKEND}" ;;
esac

# default_server 与 server_name
read -r -p "是否设为 default_server？[y/N，默认否]: " IS_DEFAULT
IS_DEFAULT="${IS_DEFAULT:-N}"
case "$IS_DEFAULT" in
    [yY]*)
        DEFAULT_MARK="default_server"
        SERVER_NAME="_"
        ok "设为 default_server，server_name 使用 _"
        ;;
    *)
        DEFAULT_MARK=""
        while true; do
            read -r -p "请输入 server_name（如 xlab.go.altare.global）: " SERVER_NAME
            [ -n "$SERVER_NAME" ] && break
            warn "非 default_server 必须填写 server_name"
        done
        ;;
esac

read -r -p "是否透传真实客户端 IP 头（X-Real-IP / X-Forwarded-For）？[Y/n]: " PASS_IP
PASS_IP="${PASS_IP:-Y}"

read -r -p "是否支持 WebSocket（Upgrade 头）？[y/N]: " WS
WS="${WS:-N}"

# ---- 应用配置 ----
main() {
    check_root
    echo "============================================================"
    echo " 端口映射站点：$NAME"
    echo "  :${PORT} -> ${BACKEND} | default_server=${DEFAULT_MARK:-否} | server_name=$SERVER_NAME"
    echo "============================================================"

    mkdir -p "$CONF_DIR"

    local listen_mark="${DEFAULT_MARK:+ $DEFAULT_MARK}"
    local extra_headers=""
    if [[ "$PASS_IP" =~ ^[Yy]$ ]]; then
        extra_headers="$extra_headers
        proxy_set_header Host \$host;
        proxy_set_header X-Real-IP \$remote_addr;
        proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto \$scheme;"
    fi
    local ws_block=""
    if [[ "$WS" =~ ^[Yy]$ ]]; then
        ws_block="
        proxy_http_version 1.1;
        proxy_set_header Upgrade \$http_upgrade;
        proxy_set_header Connection \"upgrade\";"
    fi

    cat > "$CONF" <<EOF
server {
    listen 0.0.0.0:${PORT}${listen_mark};
    listen [::]:${PORT}${listen_mark};
    server_name ${SERVER_NAME};

    location / {
        proxy_pass ${BACKEND};${extra_headers}${ws_block}
    }
}
EOF
    log "配置已写入：$CONF"

    if ! nginx -t 2>&1; then
        err "nginx 配置校验失败，请检查 $CONF（常见原因：同端口重复的 default_server）"
    fi
    if pgrep -x nginx >/dev/null 2>&1; then
        nginx -s reload
        ok "nginx 已 reload"
    else
        warn "nginx 未运行，请先执行 Init-altare.sh，或手动执行：nginx"
    fi

    echo "============================================================"
    ok "完成：$CONF"
    echo "  验证：curl -s -o /dev/null -w '%{http_code}' http://127.0.0.1:${PORT}/"
    echo "  提醒：确保后端服务已启动并监听；对外访问需在控制台把域名绑定到该端口"
    echo "============================================================"
}

main "$@"
