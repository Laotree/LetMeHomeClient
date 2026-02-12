#!/usr/bin/env bash
#
# NAS Home 客户端
# 用法:
#   bash client.sh register --server URL --invite-code CODE --nas-url URL [--subdomain NAME]
#   bash client.sh stop
#   bash client.sh uninstall
#   bash client.sh status
#

set -euo pipefail

# ─── 颜色输出 ─────────────────────────────────────────
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m' # No Color

info()  { echo -e "${BLUE}[INFO]${NC} $*"; }
ok()    { echo -e "${GREEN}[OK]${NC} $*"; }
warn()  { echo -e "${YELLOW}[WARN]${NC} $*"; }
error() { echo -e "${RED}[ERROR]${NC} $*"; exit 1; }

# ─── 配置文件路径 ─────────────────────────────────────
CONFIG_DIR="${HOME}/.nas-home"
CONFIG_FILE="${CONFIG_DIR}/config"
PID_FILE="${CONFIG_DIR}/cloudflared.pid"
LOG_FILE="${CONFIG_DIR}/cloudflared.log"

# ─── 环境检测 ─────────────────────────────────────────

detect_os() {
    local uname_s
    uname_s=$(uname -s)
    case "${uname_s}" in
        Linux*)   echo "linux" ;;
        Darwin*)  echo "darwin" ;;
        *)        echo "unknown" ;;
    esac
}

detect_arch() {
    local uname_m
    uname_m=$(uname -m)
    case "${uname_m}" in
        x86_64)   echo "amd64" ;;
        aarch64)  echo "arm64" ;;
        armv7*)   echo "arm" ;;
        arm64)    echo "arm64" ;;
        *)        echo "${uname_m}" ;;
    esac
}

check_cloudflared() {
    if command -v cloudflared &>/dev/null; then
        echo "true"
    else
        echo "false"
    fi
}

check_dependencies() {
    for cmd in curl jq; do
        if ! command -v "${cmd}" &>/dev/null; then
            error "缺少依赖: ${cmd}，请先安装"
        fi
    done
}

# ─── 安装 cloudflared ─────────────────────────────────

install_cloudflared() {
    local download_url="$1"
    local os_type
    os_type=$(detect_os)

    info "正在下载 cloudflared..."

    if [[ "${os_type}" == "darwin" ]]; then
        # macOS: 下载 tgz
        curl -sSL "${download_url}" -o /tmp/cloudflared.tgz
        tar -xzf /tmp/cloudflared.tgz -C /tmp/
        sudo mv /tmp/cloudflared /usr/local/bin/cloudflared
        sudo chmod +x /usr/local/bin/cloudflared
        rm -f /tmp/cloudflared.tgz
    else
        # Linux: 直接下载二进制
        curl -sSL "${download_url}" -o /tmp/cloudflared
        sudo mv /tmp/cloudflared /usr/local/bin/cloudflared
        sudo chmod +x /usr/local/bin/cloudflared
    fi

    if command -v cloudflared &>/dev/null; then
        ok "cloudflared 安装成功: $(cloudflared --version 2>&1 | head -1)"
    else
        error "cloudflared 安装失败"
    fi
}

# ─── 注册 ─────────────────────────────────────────────

do_register() {
    local server_url=""
    local invite_code=""
    local nas_url=""
    local subdomain=""

    # 解析参数
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --server)     server_url="$2";    shift 2 ;;
            --invite-code) invite_code="$2"; shift 2 ;;
            --nas-url)    nas_url="$2";       shift 2 ;;
            --subdomain)  subdomain="$2";     shift 2 ;;
            *) error "未知参数: $1" ;;
        esac
    done

    [[ -z "${server_url}" ]] && error "请提供 --server 参数"
    [[ -z "${invite_code}" ]] && error "请提供 --invite-code 参数"
    [[ -z "${nas_url}" ]] && error "请提供 --nas-url 参数"

    check_dependencies

    # 1. 检测环境
    info "检测系统环境..."
    local os_type arch cloudflared_installed hostname_val
    os_type=$(detect_os)
    arch=$(detect_arch)
    cloudflared_installed=$(check_cloudflared)
    hostname_val=$(hostname 2>/dev/null || echo "unknown")

    ok "系统: ${os_type}/${arch}, cloudflared: ${cloudflared_installed}, 主机名: ${hostname_val}"

    # 2. 向服务平台注册
    info "正在向服务平台注册..."

    local payload
    payload=$(jq -n \
        --arg ic "${invite_code}" \
        --arg nu "${nas_url}" \
        --arg hn "${hostname_val}" \
        --arg ot "${os_type}" \
        --arg oa "${arch}" \
        --argjson ci "${cloudflared_installed}" \
        --arg sd "${subdomain}" \
        '{
            invite_code: $ic,
            nas_local_url: $nu,
            hostname: $hn,
            os_type: $ot,
            os_arch: $oa,
            cloudflared_installed: $ci,
            subdomain: (if $sd == "" then null else $sd end)
        }')

    local response http_code
    response=$(curl -sSL -w "\n%{http_code}" \
        -X POST "${server_url}/api/register" \
        -H "Content-Type: application/json" \
        -d "${payload}" 2>&1) || true

    http_code=$(echo "${response}" | tail -1)
    local body
    body=$(echo "${response}" | sed '$d')

    if [[ "${http_code}" != "200" ]]; then
        local detail
        detail=$(echo "${body}" | jq -r '.detail // "未知错误"' 2>/dev/null || echo "${body}")
        error "注册失败 (HTTP ${http_code}): ${detail}"
    fi

    ok "注册成功！"

    # 3. 解析响应
    local client_id run_command public_url download_url
    client_id=$(echo "${body}" | jq -r '.client_id')
    run_command=$(echo "${body}" | jq -r '.run_command')
    public_url=$(echo "${body}" | jq -r '.public_url')
    download_url=$(echo "${body}" | jq -r '.cloudflared_download_url // empty')

    info "客户端 ID: ${client_id}"
    info "公网地址: ${public_url}"

    # 4. 如果 cloudflared 未安装，先安装
    if [[ "${cloudflared_installed}" == "false" ]]; then
        if [[ -n "${download_url}" ]]; then
            install_cloudflared "${download_url}"
        else
            error "cloudflared 未安装且无法获取下载地址，请手动安装: https://developers.cloudflare.com/cloudflare-one/connections/connect-networks/downloads/"
        fi
    fi

    # 5. 保存配置
    mkdir -p "${CONFIG_DIR}"
    cat > "${CONFIG_FILE}" <<EOF
SERVER_URL=${server_url}
CLIENT_ID=${client_id}
PUBLIC_URL=${public_url}
RUN_COMMAND=${run_command}
NAS_URL=${nas_url}
REGISTERED_AT=$(date -u +"%Y-%m-%dT%H:%M:%SZ")
EOF

    ok "配置已保存到 ${CONFIG_FILE}"

    # 6. 启动 cloudflared tunnel
    info "正在启动 Cloudflare Tunnel..."
    nohup ${run_command} > "${LOG_FILE}" 2>&1 &
    local pid=$!
    echo "${pid}" > "${PID_FILE}"

    sleep 2
    if kill -0 "${pid}" 2>/dev/null; then
        ok "Cloudflare Tunnel 已启动 (PID: ${pid})"
        echo ""
        echo -e "${GREEN}════════════════════════════════════════════════${NC}"
        echo -e "${GREEN}  🎉 设置完成！${NC}"
        echo -e "${GREEN}  你的 NAS 现在可以通过以下地址访问:${NC}"
        echo -e "${GREEN}  ${public_url}${NC}"
        echo -e "${GREEN}════════════════════════════════════════════════${NC}"
        echo ""
    else
        error "Cloudflare Tunnel 启动失败，请查看日志: ${LOG_FILE}"
    fi
}

# ─── 停止 ─────────────────────────────────────────────

do_stop() {
    info "正在停止 Cloudflare Tunnel..."

    if [[ -f "${PID_FILE}" ]]; then
        local pid
        pid=$(cat "${PID_FILE}")
        if kill -0 "${pid}" 2>/dev/null; then
            kill "${pid}"
            sleep 2
            if kill -0 "${pid}" 2>/dev/null; then
                kill -9 "${pid}" 2>/dev/null || true
            fi
            ok "Cloudflare Tunnel 已停止 (PID: ${pid})"
        else
            warn "进程 ${pid} 已不存在"
        fi
        rm -f "${PID_FILE}"
    else
        # 尝试 pkill
        if pkill -f "cloudflared tunnel run" 2>/dev/null; then
            ok "Cloudflare Tunnel 进程已终止"
        else
            warn "未找到运行中的 Cloudflare Tunnel 进程"
        fi
    fi

    # 通知服务平台
    if [[ -f "${CONFIG_FILE}" ]]; then
        source "${CONFIG_FILE}"
        if [[ -n "${SERVER_URL:-}" && -n "${CLIENT_ID:-}" ]]; then
            curl -sSL -X POST "${SERVER_URL}/api/clients/${CLIENT_ID}/stop" >/dev/null 2>&1 || true
            info "已通知服务平台"
        fi
    fi
}

# ─── 卸载 ─────────────────────────────────────────────

do_uninstall() {
    warn "即将卸载 NAS Home 客户端..."
    echo -n "确认卸载? (y/N): "
    read -r confirm
    if [[ "${confirm}" != "y" && "${confirm}" != "Y" ]]; then
        info "取消卸载"
        exit 0
    fi

    # 1. 停止服务
    do_stop 2>/dev/null || true

    # 2. 通知服务平台删除
    if [[ -f "${CONFIG_FILE}" ]]; then
        source "${CONFIG_FILE}"
        if [[ -n "${SERVER_URL:-}" && -n "${CLIENT_ID:-}" ]]; then
            curl -sSL -X DELETE "${SERVER_URL}/api/clients/${CLIENT_ID}" >/dev/null 2>&1 || true
            info "已通知服务平台删除 Tunnel"
        fi
    fi

    # 3. 清理配置
    rm -rf "${CONFIG_DIR}"
    ok "配置目录已清理"

    echo ""
    echo -e "${YELLOW}注意: cloudflared 二进制文件未删除。如需删除，请手动执行:${NC}"
    echo "  sudo rm /usr/local/bin/cloudflared"
    echo ""
    ok "卸载完成"
}

# ─── 状态查看 ─────────────────────────────────────────

do_status() {
    if [[ ! -f "${CONFIG_FILE}" ]]; then
        warn "客户端未注册"
        exit 1
    fi

    source "${CONFIG_FILE}"

    echo ""
    echo "NAS Home 客户端状态"
    echo "──────────────────────────────────"
    echo "客户端 ID:  ${CLIENT_ID:-N/A}"
    echo "公网地址:   ${PUBLIC_URL:-N/A}"
    echo "NAS 地址:   ${NAS_URL:-N/A}"
    echo "注册时间:   ${REGISTERED_AT:-N/A}"

    # 检查进程
    if [[ -f "${PID_FILE}" ]]; then
        local pid
        pid=$(cat "${PID_FILE}")
        if kill -0 "${pid}" 2>/dev/null; then
            echo -e "隧道状态:   ${GREEN}运行中${NC} (PID: ${pid})"
        else
            echo -e "隧道状态:   ${RED}已停止${NC}"
        fi
    else
        if pgrep -f "cloudflared tunnel run" >/dev/null 2>&1; then
            echo -e "隧道状态:   ${GREEN}运行中${NC}"
        else
            echo -e "隧道状态:   ${RED}已停止${NC}"
        fi
    fi
    echo "──────────────────────────────────"
    echo ""
}

# ─── 主入口 ───────────────────────────────────────────

usage() {
    echo "NAS Home 客户端"
    echo ""
    echo "用法:"
    echo "  $0 register --server URL --invite-code CODE --nas-url URL [--subdomain NAME]"
    echo "  $0 stop"
    echo "  $0 uninstall"
    echo "  $0 status"
    echo ""
    echo "命令:"
    echo "  register   注册并启动 Tunnel (首次使用)"
    echo "  stop       停止 Tunnel"
    echo "  uninstall  卸载客户端并删除 Tunnel"
    echo "  status     查看当前状态"
}

main() {
    if [[ $# -lt 1 ]]; then
        usage
        exit 1
    fi

    local command="$1"
    shift

    case "${command}" in
        register)   do_register "$@" ;;
        stop)       do_stop ;;
        uninstall)  do_uninstall ;;
        status)     do_status ;;
        help|--help|-h) usage ;;
        *)          error "未知命令: ${command}，使用 --help 查看帮助" ;;
    esac
}

main "$@"
