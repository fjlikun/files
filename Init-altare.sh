#!/usr/bin/env bash
# ============================================================================
# Init-altare.sh —— Altare 沙箱初始化脚本
#
# 适用环境：无 systemd 的 proot 容器（Altare Sandbox 及同类沙箱）
# 功能：
#   1. 执行 apt-get update
#   2. 安装 curl / sudo / nginx；安装时交互确认监听端口（回车默认 80）
#   3. 复用 nginx 自带默认站点与默认欢迎页，不另建 root / 配置 / 首页：
#      - 端口 = 80：默认配置直接用，零改动
#      - 端口 ≠ 80：仅把默认站点的 listen 端口改为输入值
#   4. 创建 /etc/profile.d/nginx-autostart.sh 开机自启（幂等、固定名）
#   5. 启动 nginx 并做本地验证
#
# 用法（需交互式终端，含 read 提示）：
#   bash Init-altare.sh
#
# 说明：
#   - nginx 装好即自带：/etc/nginx/sites-available/default（listen 80 default_server，
#     root /var/www/html）与 /var/www/html/index.nginx-debian.html，故无需自定义。
#   - 新增站点请用 nginx-add-root.sh / nginx-add-proxy.sh，无需改自启脚本。
#   - 沙箱为 no_new_privs 容器且登录即 root，sudo 装上后通常无需使用。
# ============================================================================

set -e

# ============================ 可配置区 ============================
AUTOSTART="${AUTOSTART:-/etc/profile.d/nginx-autostart.sh}"              # 自启脚本（固定名，与站点无关）
DEFAULT_PORT="${DEFAULT_PORT:-80}"                                       # 交互端口默认值（回车采用）
DEFAULT_SITE="${DEFAULT_SITE:-/etc/nginx/sites-available/default}"       # nginx 默认站点配置
KILL_STUCK_APT="${KILL_STUCK_APT:-0}"                                    # 是否自动清理卡死的 apt 进程（1=是）
# ================================================================

log()  { echo "[INFO]  $*"; }
warn() { echo "[WARN]  $*"; }
ok()   { echo "[OK]    $*"; }
err()  { echo "[ERROR] $*" >&2; exit 1; }

valid_port() {
    case "$1" in
        ''|*[!0-9]*) return 1 ;;
    esac
    [ "$1" -ge 1 ] && [ "$1" -le 65535 ]
}

# 交互询问端口，结果写入全局变量 PORT
ask_port() {
    local ans
    while true; do
        read -r -p "请输入 nginx 监听端口 [直接回车使用默认 ${DEFAULT_PORT}]: " ans
        ans="${ans:-$DEFAULT_PORT}"
        if valid_port "$ans"; then
            PORT="$ans"
            return
        fi
        warn "端口无效，请输入 1-65535 之间的数字"
    done
}

check_root() {
    [ "$(id -u)" -eq 0 ] || err "需要 root 权限运行（当前 UID=$(id -u)）"
    ok "当前为 root"
}

# 沙箱常见遗留 apt 进程占 dpkg 锁：默认只告警，KILL_STUCK_APT=1 才清理
handle_stuck_apt() {
    local stuck
    stuck=$(ps -eo pid,etime,pcpu,cmd 2>/dev/null | grep -E '[a]pt|[d]pkg' | awk '{print $1, $2, $3}' || true)
    [ -z "$stuck" ] && { ok "无 apt/dpkg 进程占用锁"; return; }
    warn "检测到 apt/dpkg 进程："
    echo "$stuck" | sed 's/^/        /'
    if [ "$KILL_STUCK_APT" = "1" ]; then
        for pid in $(echo "$stuck" | awk '{print $1}'); do
            kill -9 "$pid" 2>/dev/null && warn "已 kill 进程 $pid"
        done
        dpkg --configure -a >/dev/null 2>&1 || true
        ok "残留 apt 进程已清理"
    else
        warn "若确认卡死，可设 KILL_STUCK_APT=1 重跑，或手动 kill -9 <PID>"
    fi
}

install_packages() {
    export DEBIAN_FRONTEND=noninteractive
    log "apt-get update ..."
    apt-get update
    log "安装 curl / sudo / nginx ..."
    apt-get install -y curl sudo nginx
    # 沙箱无 systemd，policy-rc.d denied 属正常现象，不影响安装
    ok "安装完成：nginx $(nginx -v 2>&1 | sed 's/^[^ ]* //')"
}

# 复用默认站点：端口 80 无需改动；非 80 只改 listen 端口
configure_default_site() {
    if [ "$PORT" = "80" ]; then
        ok "端口为默认 80，nginx 默认站点与欢迎页可直接用，无需改动配置"
        return
    fi
    if [ ! -f "$DEFAULT_SITE" ]; then
        warn "未找到默认站点配置 $DEFAULT_SITE，请手动把 listen 80 改为 $PORT"
        return
    fi
    log "把默认站点 listen 端口改为 $PORT（保留默认 root 与欢迎页）"
    cp -f "$DEFAULT_SITE" "${DEFAULT_SITE}.bak"
    sed -i \
        -e "s/listen 80 default_server;/listen ${PORT} default_server;/" \
        -e "s/listen \[::\]:80 default_server;/listen [::]:${PORT} default_server;/" \
        -e "s/listen 80;/listen ${PORT};/" \
        -e "s/listen \[::\]:80;/listen [::]:${PORT};/" \
        "$DEFAULT_SITE"
    if grep -q "listen ${PORT}" "$DEFAULT_SITE"; then
        ok "默认站点端口已改为 $PORT（原配置备份：${DEFAULT_SITE}.bak）"
    else
        warn "未能自动替换 listen 端口，请手动编辑 $DEFAULT_SITE 将 80 改为 $PORT"
    fi
}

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
    ok "自启脚本已写入（幂等、固定名）"
}

start_and_verify() {
    if ! nginx -t 2>&1; then
        err "nginx 配置校验失败，请检查默认站点配置"
    fi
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
    [ "$code" = "200" ] && ok "本地验证通过：http://127.0.0.1:${PORT}/ => HTTP 200（默认欢迎页）" \
                         || warn "本地验证返回 HTTP ${code}，请检查配置"
}

main() {
    echo "============================================================"
    echo " Altare 沙箱初始化（curl / sudo / nginx）"
    echo "============================================================"
    check_root
    ask_port
    ok "nginx 监听端口：$PORT"
    handle_stuck_apt
    install_packages
    configure_default_site
    setup_autostart
    start_and_verify
    echo "============================================================"
    ok "初始化完成"
    echo "  监听端口   : $PORT"
    echo "  默认站点   : $DEFAULT_SITE"
    echo "  欢迎页     : /var/www/html/index.nginx-debian.html"
    echo "  自启脚本   : $AUTOSTART"
    echo ""
    echo "后续提示："
    echo "  1) 控制台为沙箱 Add port，分配端口需 = ${PORT}"
    echo "  2) 配置 HTTPS 名称绑定到该端口（证书自动签发）"
    echo "  3) 新端口通常需重启沙箱才生效；重启后 nginx 由自启脚本自动拉起"
    echo "  4) 新增站点请用 nginx-add-root.sh / nginx-add-proxy.sh，无需改自启脚本"
    echo "============================================================"
}

main "$@"
