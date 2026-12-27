#!/usr/bin/env bash
# =============================================================================
# SMICHUB 服务器一次性引导脚本
#
# 把 /var/www/SMICHUB 从"rsync 手工目录"变成"push 到 GitHub 就自动部署"的状态。
# 它做 7 件事：
#   1. 检查/安装 git、sqlite3
#   2. 补齐 /etc/smichub.env（SECRET_KEY / DEBUG / ALLOWED_HOSTS）
#   3. 把项目目录转成 git 仓库（旧目录原样保留成 SMICHUB.old.<时间戳>）
#   4. 检查 venv 与 Python 版本（Django 6 需要 >= 3.12）
#   5. 生成 GitHub Actions 用的部署密钥并写入 authorized_keys
#   6. 跑一次 deploy-on-server.sh，确认新流程自身可用
#   7. 打印要粘贴到 GitHub Secrets 的内容
#
# 用法（在服务器上以 root 执行）：
#   bash bootstrap-server.sh                     # 演练：只检查和打印计划，不动任何东西
#   bash bootstrap-server.sh --apply             # 真正执行
#   bash bootstrap-server.sh --apply --no-deploy # 执行但不跑最后那次部署
#
# 可覆盖的环境变量：
#   PROJECT_DIR=/var/www/SMICHUB  ENV_FILE=/etc/smichub.env
#   BRANCH=main  KEY_FILE=/root/.ssh/github_deploy  SERVICE=smichub
# =============================================================================

set -Eeuo pipefail

PROJECT_DIR="${PROJECT_DIR:-/var/www/SMICHUB}"
ENV_FILE="${ENV_FILE:-/etc/smichub.env}"
REPO_URL="${REPO_URL:-https://github.com/DaGenius42/smichub.git}"
BRANCH="${BRANCH:-main}"
KEY_FILE="${KEY_FILE:-/root/.ssh/github_deploy}"
SERVICE="${SERVICE:-smichub}"
NOTIFY_SERVICE="${NOTIFY_SERVICE:-smichub-notify}"

APPLY=0
RUN_DEPLOY=1
for arg in "$@"; do
  case "$arg" in
    --apply)     APPLY=1 ;;
    --no-deploy) RUN_DEPLOY=0 ;;
    -h|--help)   sed -n '2,30p' "$0"; exit 0 ;;
    *)           echo "未知参数：${arg}（用 --help 看用法）" >&2; exit 2 ;;
  esac
done

if [[ -t 1 ]]; then
  RED=$'\033[31m'; GREEN=$'\033[32m'; YELLOW=$'\033[33m'; BLUE=$'\033[34m'; BOLD=$'\033[1m'; RESET=$'\033[0m'
else
  RED=''; GREEN=''; YELLOW=''; BLUE=''; BOLD=''; RESET=''
fi

step() { printf '\n%s==> %s%s\n' "$BLUE" "$*" "$RESET"; }
ok()   { printf '%s    ✔ %s%s\n' "$GREEN" "$*" "$RESET"; }
warn() { printf '%s[WARN] %s%s\n' "$YELLOW" "$*" "$RESET"; }
info() { printf '    %s\n' "$*"; }
die()  { printf '\n%s[ERROR] %s%s\n' "$RED" "$*" "$RESET" >&2; exit 1; }

# 有 --apply 才真的执行；否则只打印
act() {
  if (( APPLY )); then
    "$@"
  else
    printf '    [演练] %s\n' "$*"
  fi
}

if (( APPLY )) && [[ "$(id -u)" -ne 0 ]]; then
  die "需要 root 权限执行（当前 uid=$(id -u)）。请用 root 登录，或 sudo bash $0 --apply"
fi

if (( ! APPLY )); then
  printf '%s\n' "${BOLD}当前是演练模式：只检查、只打印计划，不会修改任何文件。${RESET}"
  printf '确认无误后加 --apply 再跑一次。\n'
fi

gen_secret() {
  if command -v openssl >/dev/null 2>&1; then
    openssl rand -hex 32
  else
    head -c 32 /dev/urandom | od -An -tx1 | tr -d ' \n'
  fi
}

# ---------------------------------------------------------------- 1. 基础工具
step "1/7 检查 git / sqlite3"
missing=()
command -v git     >/dev/null 2>&1 || missing+=(git)
command -v sqlite3 >/dev/null 2>&1 || missing+=(sqlite3)
if (( ${#missing[@]} )); then
  warn "缺少：${missing[*]}"
  command -v apt-get >/dev/null 2>&1 \
    || die "缺少 ${missing[*]} 且没有 apt-get，请手动安装后再跑"
  act env DEBIAN_FRONTEND=noninteractive apt-get update -qq
  act env DEBIAN_FRONTEND=noninteractive apt-get install -y "${missing[@]}"
  info "已安装：${missing[*]}"
else
  ok "git 与 sqlite3 都在"
fi

# ---------------------------------------------------------------- 2. 现状
step "2/7 检查服务器现状"
HAS_DIR=0; [[ -d "$PROJECT_DIR" ]] && HAS_DIR=1
IS_GIT=0;  [[ -d "$PROJECT_DIR/.git" ]] && IS_GIT=1
HAS_APP=0; [[ -f "$PROJECT_DIR/manage.py" ]] && HAS_APP=1
HAS_DB=0;  [[ -f "$PROJECT_DIR/db.sqlite3" ]] && HAS_DB=1
HAS_VENV=0; [[ -x "$PROJECT_DIR/venv/bin/python" ]] && HAS_VENV=1
HAS_MEDIA=0; [[ -d "$PROJECT_DIR/media" ]] && HAS_MEDIA=1
HAS_UPLOADS=0; [[ -d "$PROJECT_DIR/uploads" ]] && HAS_UPLOADS=1

info "项目目录       : $PROJECT_DIR $([[ $HAS_DIR -eq 1 ]] && echo '（存在）' || echo '（不存在）')"
info "已是 git 仓库  : $([[ $IS_GIT -eq 1 ]] && echo 是 || echo 否)"
info "有 manage.py   : $([[ $HAS_APP -eq 1 ]] && echo 是 || echo 否)"
info "有 db.sqlite3  : $([[ $HAS_DB -eq 1 ]] && echo 是 || echo 否)"
info "有 venv        : $([[ $HAS_VENV -eq 1 ]] && echo 是 || echo 否)"
info "有 media/      : $([[ $HAS_MEDIA -eq 1 ]] && echo 是 || echo 否)"
info "有 uploads/    : $([[ $HAS_UPLOADS -eq 1 ]] && echo 是 || echo 否)"

if (( HAS_DIR && ! HAS_APP && ! IS_GIT )); then
  die "$PROJECT_DIR 存在但既不是 git 仓库也没有 manage.py，和预期不符。请确认路径，或用 PROJECT_DIR=/实际路径 重跑"
fi
if (( HAS_DIR )) && command -v df >/dev/null 2>&1; then
  info "磁盘剩余：$(df -h "$PROJECT_DIR" | awk 'NR==2 {print $4}')（转换需要额外一份代码 + 一份数据拷贝）"
fi

# ---------------------------------------------------------------- 3. 环境变量
step "3/7 检查 $ENV_FILE"
OLD_SECRET=""
if [[ -f "$PROJECT_DIR/campushub/settings.py" ]]; then
  OLD_SECRET="$(sed -nE "s/^SECRET_KEY *= *['\"]([^'\"]+)['\"].*/\1/p" "$PROJECT_DIR/campushub/settings.py" | head -n1 || true)"
  [[ -n "$OLD_SECRET" ]] && info "旧 settings.py 里有一份 SECRET_KEY，可复用（避免所有会话失效）"
fi

if [[ ! -f "$ENV_FILE" ]]; then
  warn "$ENV_FILE 不存在，将新建"
  SECRET_TO_USE="${OLD_SECRET:-$(gen_secret)}"
  act bash -c "cat > '${ENV_FILE}' <<'ENVEOF'
SECRET_KEY=${SECRET_TO_USE}
DEBUG=False
ALLOWED_HOSTS=smichub.org,www.smichub.org

# 邮件通知（用到就填，不填只是不发邮件）
# RESEND_API_KEY=re_xxx
# RESEND_FROM_EMAIL=no-reply@smichub.org
# MAIL_FROM=no-reply@smichub.org
BASE_URL=https://smichub.org
ENVEOF"
  act chmod 600 "$ENV_FILE"
  if (( APPLY )); then ok "已创建 ${ENV_FILE}（记得按需填 RESEND_API_KEY）"; fi
else
  ok "已存在"
  NEED_PATCH=0
  # 服务器历史上用的是 DJANGO_SECRET_KEY，两种名字都算已配置
  grep -qE '^(SECRET_KEY|DJANGO_SECRET_KEY)=' "$ENV_FILE" || NEED_PATCH=1
  grep -qE '^DEBUG='        "$ENV_FILE" || NEED_PATCH=1
  grep -qE '^ALLOWED_HOSTS=' "$ENV_FILE" || NEED_PATCH=1

  if (( NEED_PATCH )); then
    ENV_BAK="$ENV_FILE.bak.$(date +%Y%m%d-%H%M%S)"
    warn "缺少必要配置项，先备份再补齐：$ENV_BAK"
    act cp -a "$ENV_FILE" "$ENV_BAK"
    if ! grep -qE '^(SECRET_KEY|DJANGO_SECRET_KEY)=' "$ENV_FILE"; then
      SECRET_TO_USE="${OLD_SECRET:-$(gen_secret)}"
      info "追加 SECRET_KEY"
      act bash -c "printf '\nSECRET_KEY=%s\n' '${SECRET_TO_USE}' >> '${ENV_FILE}'"
    fi
    if ! grep -qE '^DEBUG=' "$ENV_FILE"; then
      info "追加 DEBUG=False"
      act bash -c "printf 'DEBUG=False\n' >> '${ENV_FILE}'"
    fi
    if ! grep -qE '^ALLOWED_HOSTS=' "$ENV_FILE"; then
      info "追加 ALLOWED_HOSTS"
      act bash -c "printf 'ALLOWED_HOSTS=smichub.org,www.smichub.org\n' >> '${ENV_FILE}'"
    fi
  else
    ok "SECRET_KEY / DEBUG / ALLOWED_HOSTS 都在"
  fi

  if grep -qE '^DEBUG=(True|true|1|yes|on)$' "$ENV_FILE"; then
    warn "$ENV_FILE 里 DEBUG 是开着的，生产环境建议改成 DEBUG=False"
  fi
fi

# ---------------------------------------------------------------- 4. Python
step "4/7 检查 Python 版本"
PY_BIN=""
if (( HAS_VENV )); then PY_BIN="$PROJECT_DIR/venv/bin/python"; else PY_BIN="$(command -v python3 || true)"; fi
if [[ -n "$PY_BIN" ]]; then
  PY_VER="$("$PY_BIN" -c 'import sys; print("%d.%d" % sys.version_info[:2])' 2>/dev/null || echo unknown)"
  PY_MAJOR="${PY_VER%%.*}"; PY_MINOR="${PY_VER#*.}"
  info "使用 $PY_BIN → Python $PY_VER"
  if [[ "$PY_VER" != "unknown" ]] && (( PY_MAJOR < 3 || (PY_MAJOR == 3 && PY_MINOR < 12) )); then
    die "requirements.txt 里 Django==6.0.7 需要 Python >= 3.12，当前 ${PY_VER}。
  两个选择：升级到 Python 3.12+ 后重建 venv，或把 requirements.txt 的 Django 降到支持当前版本的 5.x。
  这两步都会中断转换，所以现在什么都没改。"
  fi
  ok "Python 版本满足要求"
else
  warn "没找到 python3，转换后会尝试创建 venv"
fi

# ---------------------------------------------------------------- 5. 转 git
step "5/7 项目目录转成 git 仓库"
if (( IS_GIT )); then
  ok "已经是 git 仓库，跳过转换"
  act git -C "$PROJECT_DIR" remote set-url origin "$REPO_URL"
else
  OLD_DIR="$PROJECT_DIR.old.$(date +%Y%m%d-%H%M%S)"
  RESTORE=()
  for item in db.sqlite3 media uploads venv; do
    [[ -e "$PROJECT_DIR/$item" ]] && RESTORE+=("$item")
  done
  if (( HAS_DIR )); then
    warn "会把 ${PROJECT_DIR} 移到 ${OLD_DIR}，再克隆一份干净的仓库"
    info "随后从备份里恢复：${RESTORE[*]:-（无）}"
    act mv "$PROJECT_DIR" "$OLD_DIR"
  fi
  act git clone --branch "$BRANCH" "$REPO_URL" "$PROJECT_DIR"

  # 把生产数据搬回来（旧目录保持原样当备份）
  if (( ${#RESTORE[@]} )); then
    for item in "${RESTORE[@]}"; do
      info "恢复 $item"
      act cp -a "$OLD_DIR/$item" "$PROJECT_DIR/"
    done
  fi

  if (( APPLY )); then
    [[ -f "$PROJECT_DIR/manage.py" ]] || die "克隆后仍找不到 manage.py，转换失败；旧目录在 ${OLD_DIR}，可 mv 回去恢复"
    [[ -d "$PROJECT_DIR/.git" ]]      || die "克隆后仍不是 git 仓库；旧目录在 $OLD_DIR"
    ok "转换完成，旧目录保留在 $OLD_DIR"
  fi
fi

# venv 兜底：没有就建一个
if (( APPLY )) && [[ ! -x "$PROJECT_DIR/venv/bin/python" ]]; then
  warn "没有可用的 venv，尝试创建"
  python3 -m venv "$PROJECT_DIR/venv" 2>/dev/null || {
    command -v apt-get >/dev/null 2>&1 || die "创建 venv 失败，且没有 apt-get"
    DEBIAN_FRONTEND=noninteractive apt-get install -y python3-venv
    python3 -m venv "$PROJECT_DIR/venv"
  }
  ok "venv 已创建"
fi

# 目录权限：SQLite 写事务需要在项目目录里创建 journal 文件，目录必须对 www-data 可写，
# 否则读页面正常、登录/注册/发帖等写操作会 500（attempt to write a readonly database）。
if (( APPLY )) && id -u www-data >/dev/null 2>&1; then
  chown root:www-data "$PROJECT_DIR" 2>/dev/null || true
  chmod 775 "$PROJECT_DIR" 2>/dev/null || true
  ok "目录权限已修正为 root:www-data 775"
fi

# ---------------------------------------------------------------- 6. 部署密钥
step "6/7 生成部署密钥"
act mkdir -p "$(dirname "$KEY_FILE")"
act chmod 700 "$(dirname "$KEY_FILE")"
if [[ -f "$KEY_FILE" ]]; then
  ok "密钥已存在，复用：$KEY_FILE"
else
  act ssh-keygen -t ed25519 -C "github-actions-deploy" -f "$KEY_FILE" -N ""
fi

if [[ -f "$KEY_FILE.pub" ]]; then
  PUB_BODY="$(awk '{print $2}' "$KEY_FILE.pub")"
  touch "$(dirname "$KEY_FILE")/authorized_keys"
  if grep -qF "$PUB_BODY" "$(dirname "$KEY_FILE")/authorized_keys" 2>/dev/null; then
    ok "公钥已在 authorized_keys 中"
  else
    act bash -c "cat '${KEY_FILE}.pub' >> '$(dirname "$KEY_FILE")/authorized_keys'"
    act chmod 600 "$(dirname "$KEY_FILE")/authorized_keys"
    ok "公钥已追加到 authorized_keys"
  fi
elif (( APPLY )); then
  die "没有生成 $KEY_FILE.pub，请检查 ssh-keygen 是否可用"
fi

# ---------------------------------------------------------------- 7. 首次部署
step "7/7 跑一次部署验证"
if (( RUN_DEPLOY )); then
  act bash "$PROJECT_DIR/deploy-on-server.sh"
else
  warn "--no-deploy：跳过"
fi

if (( APPLY )); then
  if command -v systemctl >/dev/null 2>&1 && systemctl is-active --quiet "$SERVICE"; then
    ok "$SERVICE 处于 active"
  else
    warn "$SERVICE 未处于 active，检查：journalctl -u $SERVICE -n 50 --no-pager"
  fi
fi

# ---------------------------------------------------------------- 输出 Secrets
printf '\n%s\n' "============================================================"
if (( APPLY )); then
  printf '%s\n' "${BOLD}把下面 4 个值填进 GitHub Secrets${RESET}"
  printf '  仓库 → Settings → Secrets and variables → Actions → New repository secret\n'
  printf '  https://github.com/DaGenius42/smichub/settings/secrets/actions\n\n'
  printf '  SSH_HOST            = smichub.org\n'
  printf '  SSH_USER            = root\n'
  printf '  SSH_PORT            = 22\n'
  printf '  SSH_PRIVATE_KEY     = 下面 -----BEGIN 到 -----END 的全部内容\n\n'
  if [[ -f "$KEY_FILE" ]]; then
    printf '%s\n' "----- 从这里开始复制（含首尾两行） -----"
    cat "$KEY_FILE"
    printf '%s\n' "----- 到这里结束 -----"
  else
    warn "找不到 $KEY_FILE"
  fi
  printf '\n填完之后，在本机执行一次 git push（或让我 push），Actions 就会自动部署。\n'
else
  printf '%s\n' "${BOLD}演练结束，没有做任何修改。${RESET}"
  printf '确认上面的计划没问题后，执行： bash %s --apply\n' "$(basename "$0")"
fi
printf '%s\n' "============================================================"
