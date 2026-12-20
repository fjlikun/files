#!/usr/bin/env bash
# ============================================================================
# nginx-add-root.sh —— 方式一：目录映射（静态站点）
#
# 把一个本地目录映射为站点：server { root <目录>; ... }
# 交互输入：配置名 / 监听端口 / 网站根目录 / index / 是否 default_server
#           （默认否，否时必须填 server_name）/ 是否生成测试首页
#
# 用法： bash nginx-add-root.sh
# 前置： 已运行 Init-altare.sh 装好 nginx（本脚本只新增 conf.d 配置并 reload）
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
    read -r -p "监听端口: " PORT
    valid_port "$PORT" && break
    warn "端口无效，请输入 1-65535 之间的数字"
done

read -r -p "网站根目录（如 /var/www/mysite）: " WEB_ROOT
[ -n "$WEB_ROOT" ] || err "网站根目录不能为空"

read -r -p "首页索引文件 [默认 index.html index.htm]: " INDEX
INDEX="${INDEX:-index.html index.htm}"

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

read -r -p "是否生成测试首页 $WEB_ROOT/index.html？[Y/n]: " GEN_INDEX
GEN_INDEX="${GEN_INDEX:-Y}"

# ---- 应用配置 ----
main() {
    check_root
    echo "============================================================"
    echo " 目录映射站点：$NAME"
    echo "  端口=$PORT | 根目录=$WEB_ROOT | default_server=${DEFAULT_MARK:-否} | server_name=$SERVER_NAME"
    echo "============================================================"

    mkdir -p "$CONF_DIR" "$WEB_ROOT"

    # listen 行按需附加 default_server
    local listen_mark="${DEFAULT_MARK:+ $DEFAULT_MARK}"
    cat > "$CONF" <<EOF
server {
    listen 0.0.0.0:${PORT}${listen_mark};
    listen [::]:${PORT}${listen_mark};
    server_name ${SERVER_NAME};
    root ${WEB_ROOT};
    index ${INDEX};
    location / {
        try_files \$uri \$uri/ =404;
    }
}
EOF
    log "配置已写入：$CONF"

    if [[ "$GEN_INDEX" =~ ^[Yy]$ ]]; then
        cat > "$WEB_ROOT/index.html" <<EOF
<!DOCTYPE html>
<html>
<head><meta charset="utf-8"><title>${NAME}</title></head>
<body>
    <h1>${NAME} — root mapping OK</h1>
    <p>root: ${WEB_ROOT} | port: ${PORT}</p>
</body>
</html>
EOF
        ok "测试首页已生成"
    fi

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
    echo "  本地验证：curl -s -o /dev/null -w '%{http_code}' http://127.0.0.1:${PORT}/"
    echo "  提醒：同一 IP:端口 只能有一个 default_server；对外访问需在控制台绑定域名到该端口"
    echo "============================================================"
}

main "$@"
