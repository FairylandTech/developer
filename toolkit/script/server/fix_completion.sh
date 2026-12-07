#!/usr/bin/env bash
#
# fix_completion.sh — 修复 Ubuntu / Debian 服务器上的 Tab 命令补全（含 docker）
#
# 用法:
#   sudo bash fix_completion.sh              # 修复所有普通用户 + root
#   sudo bash fix_completion.sh alice bob    # 只修复指定用户（root 总会处理）
#
# 处理的常见原因:
#   1. 没装 bash-completion 包（最小化镜像 / 云镜像常见）
#   2. /etc/bash.bashrc 里加载 bash-completion 的代码块被注释掉了
#   3. 用户登录 shell 是 /bin/sh（dash），useradd 不加 -s 时的默认值 —— dash 不支持补全
#   4. 用户家目录缺少 ~/.bashrc，或 ~/.bash_profile 没有 source ~/.bashrc
#   5. docker 补全文件缺失（get.docker.com / 二进制 / snap 安装时常见）
#
set -euo pipefail

MARKER="# >>> bash-completion (added by fix_completion.sh) >>>"
MARKER_END="# <<< bash-completion (added by fix_completion.sh) <<<"
COMP_DIR="/usr/share/bash-completion/completions"

info()  { printf '\033[32m[INFO]\033[0m  %s\n' "$*"; }
warn()  { printf '\033[33m[WARN]\033[0m  %s\n' "$*"; }
error() { printf '\033[31m[ERROR]\033[0m %s\n' "$*" >&2; }

# ---------------------------------------------------------------- 前置检查
if [[ $EUID -ne 0 ]]; then
    error "请用 root 运行: sudo bash $0"
    exit 1
fi

if [[ -r /etc/os-release ]]; then
    # shellcheck disable=SC1091
    . /etc/os-release
else
    error "找不到 /etc/os-release，无法识别系统"
    exit 1
fi

case "${ID:-}:${ID_LIKE:-}" in
    ubuntu:*|debian:*|*:*debian*|*:*ubuntu*)
        info "检测到系统: ${PRETTY_NAME:-$ID}" ;;
    *)
        error "仅支持 Ubuntu / Debian，当前系统: ${PRETTY_NAME:-unknown}"
        exit 1 ;;
esac

export DEBIAN_FRONTEND=noninteractive

# ---------------------------------------------------------------- 1. 安装 bash-completion
if dpkg -s bash-completion >/dev/null 2>&1; then
    info "bash-completion 已安装"
else
    info "安装 bash-completion ..."
    apt-get update -qq
    apt-get install -y -qq bash-completion
fi

# ---------------------------------------------------------------- 2. 全局启用（/etc/bash.bashrc）
# Debian/Ubuntu 默认的那段代码是注释掉的；这里追加一个独立的、幂等的块
if grep -qF "$MARKER" /etc/bash.bashrc 2>/dev/null; then
    info "/etc/bash.bashrc 已包含补全加载代码"
else
    info "在 /etc/bash.bashrc 中启用 bash-completion"
    cp -a /etc/bash.bashrc "/etc/bash.bashrc.bak.$(date +%Y%m%d%H%M%S)"
    cat >> /etc/bash.bashrc <<EOF

$MARKER
if ! shopt -oq posix; then
  if [ -f /usr/share/bash-completion/bash_completion ]; then
    . /usr/share/bash-completion/bash_completion
  elif [ -f /etc/bash_completion ]; then
    . /etc/bash_completion
  fi
fi
$MARKER_END
EOF
fi

# ---------------------------------------------------------------- 3/4. 修复各用户的 shell 与 rc 文件
fix_user() {
    local user="$1" home shell group
    home=$(getent passwd "$user" | cut -d: -f6)
    shell=$(getent passwd "$user" | cut -d: -f7)
    group=$(id -gn "$user")

    if [[ -z "$home" || ! -d "$home" ]]; then
        warn "用户 $user 的家目录不存在，跳过"
        return
    fi

    # 登录 shell 不是 bash 时改成 bash（只改 sh/dash/空，不动 zsh、fish 等用户自选的 shell）
    case "$shell" in
        ""|/bin/sh|/usr/bin/sh|/bin/dash|/usr/bin/dash)
            info "用户 $user 的登录 shell 是 '${shell:-空}'，改为 /bin/bash"
            chsh -s /bin/bash "$user" ;;
        */bash) ;;
        *nologin|*/false) return ;;
        *)  warn "用户 $user 使用 $shell，非 bash，不做修改" ;;
    esac

    # 缺 ~/.bashrc 时从 /etc/skel 复制
    if [[ ! -f "$home/.bashrc" ]]; then
        info "为 $user 创建 ~/.bashrc"
        cp /etc/skel/.bashrc "$home/.bashrc"
        chown "$user:$group" "$home/.bashrc"
    fi

    # 登录 shell（SSH 登录）读 ~/.bash_profile > ~/.bash_login > ~/.profile，
    # 必须保证其中会 source ~/.bashrc
    local profile=""
    for f in .bash_profile .bash_login .profile; do
        if [[ -f "$home/$f" ]]; then profile="$home/$f"; break; fi
    done
    if [[ -z "$profile" ]]; then
        info "为 $user 创建 ~/.profile"
        cp /etc/skel/.profile "$home/.profile"
        chown "$user:$group" "$home/.profile"
    elif ! grep -qE '(\.|source)[[:space:]]+("?\$HOME"?|~)/\.bashrc' "$profile"; then
        info "让 $profile 加载 ~/.bashrc"
        cat >> "$profile" <<'EOF'

# load ~/.bashrc for login shells (added by fix_completion.sh)
if [ -n "$BASH_VERSION" ] && [ -f "$HOME/.bashrc" ]; then
    . "$HOME/.bashrc"
fi
EOF
    fi
}

if [[ $# -gt 0 ]]; then
    users=("$@")
else
    # 所有 UID >= 1000 的普通用户
    mapfile -t users < <(getent passwd | awk -F: '$3 >= 1000 && $3 < 65534 {print $1}')
fi
users+=("root")

for u in "${users[@]}"; do
    if id "$u" >/dev/null 2>&1; then
        fix_user "$u"
    else
        warn "用户 $u 不存在，跳过"
    fi
done

# ---------------------------------------------------------------- 5. docker 补全
install_docker_completion() {
    local target="$COMP_DIR/docker"
    mkdir -p "$COMP_DIR"

    # docker-ce 的 deb 包会带补全文件；已存在且非空就不动
    if [[ -s "$target" ]]; then
        info "docker 补全文件已存在: $target"
        return
    fi

    # Docker 23+ 自带 `docker completion bash`
    if docker completion bash >/dev/null 2>&1; then
        info "用 'docker completion bash' 生成补全文件"
        docker completion bash > "$target"
    else
        # 老版本 docker：从 docker/cli 仓库下载对应版本的补全脚本
        local ver url
        ver=$(docker version --format '{{.Client.Version}}' 2>/dev/null || true)
        url="https://raw.githubusercontent.com/docker/cli/v${ver}/contrib/completion/bash/docker"
        info "从 GitHub 下载 docker 补全脚本 (v${ver:-unknown})"
        if ! curl -fsSL "$url" -o "$target" 2>/dev/null; then
            curl -fsSL "https://raw.githubusercontent.com/docker/cli/master/contrib/completion/bash/docker" -o "$target" \
                || { warn "下载失败，跳过 docker 补全"; rm -f "$target"; return; }
        fi
    fi
    chmod 644 "$target"
    info "docker 补全已安装: $target"
}

if command -v docker >/dev/null 2>&1; then
    install_docker_completion
    # docker compose v2 插件的补全包含在 docker 补全里；旧版独立 docker-compose 单独处理
    if command -v docker-compose >/dev/null 2>&1 && [[ ! -s "$COMP_DIR/docker-compose" ]] \
       && docker-compose completion bash >/dev/null 2>&1; then
        docker-compose completion bash > "$COMP_DIR/docker-compose" || true
    fi
else
    warn "未检测到 docker 命令，跳过 docker 补全（装好 docker 后重新运行本脚本即可）"
fi

# ---------------------------------------------------------------- 完成
echo
info "全部完成。请退出并重新 SSH 登录，或在当前会话执行:  exec bash -l"
info "验证: 输入 'apt ins<Tab>' / 'docker ru<Tab>' / 'systemctl sta<Tab>' 看是否能补全"
