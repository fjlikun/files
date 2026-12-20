#!/usr/bin/env bash
# ============================================================================
# Altare 沙箱 Nginx 安装 + 开机自启 一键脚本
#
# 适用环境：无 systemd 的 proot 容器（Altare Sandbox 及同类沙箱）
# 功能：
#   1. 安装 nginx（apt，自动处理卡死的 apt 进程）
#   2. 配置监听指定端口（平台分配的对外端口，非 80/443）
#   3. 生成测试首页
#   4. 创建 /etc/profile.d 开机自启脚本（幂等，重复登录不会重复启动）
#   5. 启动并做本地验证
#
# 用法：
#   A. 直接改下方「可配置区」的变量，然后： bash install-nginx-altare.sh
#   B. 不改脚本，用环境变量覆盖：PORT=3000 WEB_ROOT=/var/www/demo bash install-nginx-altare.sh
#
# 注意：Altare 沙箱中「对外域名」需在控制台 Add port + 配置 HTTPS 名称，
#       本脚本只负责沙箱内部监听，两者端口要一致。
# ============================================================================

set -e

# ============================ 可配置区 ============================
PORT="${PORT:-25826}"                                          # 监听端口（需与 Altare 控制台分配端口一致）
WEB_ROOT="${WEB_ROOT:-/var/www/xlab}"                          # 网站根目录
SITE_CONF="${SITE_CONF:-/etc/nginx/conf.d/xlab.conf}"           # nginx 站点配置文件
AUTOSTART="${AUTOSTART:-/etc/profile.d/nginx-autostart.sh}"     # 开机自启脚本路径（固定名，与站点无关，勿按站点改名）
SERVER_NAME="${SERVER_NAME:-_}"                                 # server_name，默认通配
INDEX_TITLE="${INDEX_TITLE:-It works!}"                         # 首页标题
KILL_STUCK_APT="${KILL_STUCK_APT:-0}"                            # 是否自动清理卡死的 apt 进程（1=是）
# ================================================================

log()  { echo "[INFO]  $*"; }
warn() { echo "[WARN]  $*"; }
ok()   { echo "[OK]    $*"; }
err()  { echo "[ERROR] $*" >&2; exit 1; }

# ---- 0. 前置检查 ----
check_root() {
    [ "$(id -u)" -eq 0 ] || err "需要 root 权限运行（当前 UID=$(id -u)）"
    ok "当前为 root"
}

# ---- 1. 处理卡死的 apt 进程 ----
# 沙箱中常见遗留的 apt 进程占用 dpkg 锁，导致安装失败。
# 默认只检测告警；设 KILL_STUCK_APT=1 才会自动 kill。
handle_stuck_apt() {
    local stuck
    stuck=$(ps -eo pid,etime,pcpu,cmd 2>/dev/null \
            | grep -E '[a]pt|[d]pkg' \
            | awk '{print $1, $2, $3}' || true)

    if [ -z "$stuck" ]; then
        ok "无 apt/dpkg 进程占用锁"
        return
    fi

    warn "检测到 apt/dpkg 进程："
    echo "$stuck" | sed 's/^/        /'
    if [ "$KILL_STUCK_APT" = "1" ]; then
        for pid in $(echo "$stuck" | awk '{print $1}'); do
            kill -9 "$pid" 2>/dev/null && warn "已 kill 进程 $pid"
        done
        dpkg --configure -a >/dev/null 2>&1 || true
        ok "残留 apt 进程已清理"
    else
        warn "若确认是卡死进程，可设 KILL_STUCK_APT=1 重跑，或手动 kill -9 <PID>"
    fi
}

# ---- 2. 安装 nginx ----
install_nginx() {
    if command -v nginx >/dev/null 2>&1; then
        ok "nginx 已安装：$(nginx -v 2>&1)"
        return
    fi
    log "apt-get update ..."
    export DEBIAN_FRONTEND=noninteractive
    apt-get update -qq
    log "安装 nginx ..."
    apt-get install -y -qq nginx
    ok "nginx 安装完成：$(nginx -v 2>&1)"
    # 沙箱无 systemd，policy-rc.d denied 属正常现象，不影响安装
}

# ---- 3. 配置站点 ----
configure_site() {
    log "禁用默认 80 站点（避免与平台端口冲突）"
    rm -f /etc/nginx/sites-enabled/default

    log "写入站点配置：$SITE_CONF（端口 $PORT）"
    mkdir -p "$(dirname "$SITE_CONF")"
    cat > "$SITE_CONF" <<EOF
server {
    listen 0.0.0.0:${PORT} default_server;
    listen [::]:${PORT} default_server;
    server_name ${SERVER_NAME};
    root ${WEB_ROOT};
    index index.html index.htm;
    location / {
        try_files \$uri \$uri/ =404;
    }
}
EOF

    log "生成测试首页：$WEB_ROOT/index.html"
    mkdir -p "$WEB_ROOT"
    cat > "$WEB_ROOT/index.html" <<EOF
<!DOCTYPE html>
<html>
<head><meta charset="utf-8"><title>${INDEX_TITLE}</title></head>
<body>
    <h1>${INDEX_TITLE} — nginx on port ${PORT}</h1>
    <p>Server is running on Altare Sandbox.</p>
</body>
</html>
EOF

    log "校验 nginx 配置 ..."
    nginx -t
    ok "站点配置完成"
}

# ---- 4. 开机自启（profile.d 方式，无 systemd） ----
setup_autostart() {
    log "写入开机自启脚本：$AUTOSTART"
    mkdir -p "$(dirname "$AUTOSTART")"
    cat > "$AUTOSTART" <<'EOF'
#!/bin/sh
# 沙箱开机自启：若 nginx 未运行则拉起（幂等）。
# 沙箱启动时 start.sh 最终执行 /bin/bash -l，必定加载 /etc/profile.d/*.sh。
# 每次登录 shell（开机、SSH、控制台 Shell）都会执行本脚本，
# 但检测到 nginx 已运行则跳过，不会重复启动。
if [ -x /usr/sbin/nginx ]; then
    if ! pgrep -x nginx >/dev/null 2>&1; then
        /usr/sbin/nginx >/dev/null 2>&1
    fi
fi
EOF
    chmod +x "$AUTOSTART"
    ok "自启脚本已写入（幂等）"
}

# ---- 5. 启动并验证 ----
start_and_verify() {
    if pgrep -x nginx >/dev/null 2>&1; then
        log "nginx 已在运行，重载配置"
        nginx -s reload
    else
        log "启动 nginx"
        nginx
    fi
    sleep 1

    log "当前监听端口："
    awk 'NR>1 && $4=="0A" {print $2}' /proc/net/tcp /proc/net/tcp6 2>/dev/null \
        | while read -r addr; do printf '  %d\n' "$((16#${addr##*:}))"; done \
        | sort -n -u

    local code
    code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 5 "http://127.0.0.1:${PORT}/" 2>/dev/null || echo "000")
    if [ "$code" = "200" ]; then
        ok "本地验证通过：http://127.0.0.1:${PORT}/ => HTTP 200"
    else
        warn "本地验证返回 HTTP ${code}，请检查配置"
    fi
}

# ---- 主流程 ----
main() {
    echo "============================================================"
    echo " Altare 沙箱 Nginx 安装与自启配置"
    echo " 端口: $PORT | 网站根目录: $WEB_ROOT"
    echo "============================================================"
    check_root
    handle_stuck_apt
    install_nginx
    configure_site
    setup_autostart
    start_and_verify
    echo "============================================================"
    ok "全部完成"
    echo ""
    echo "后续操作提示："
    echo "  1) 在 Altare 控制台为该沙箱 Add port，确保分配端口 = ${PORT}"
    echo "  2) 配置 HTTPS 名称（如 xxx.go.altare.global）绑定到该端口"
    echo "  3) 首次新增端口通常需重启沙箱才生效；重启后 nginx 会由自启脚本自动拉起"
    echo "  4) 常用命令：nginx | nginx -s reload | nginx -s stop"
    echo "============================================================"
}

main "$@"
