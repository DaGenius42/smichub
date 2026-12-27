#!/usr/bin/env bash
# =============================================================================
# 服务器端自动部署脚本
#
# 由 GitHub Actions 通过 SSH 调用（.github/workflows/deploy.yml），
# 也可以在服务器上手动执行一次同样的流程：
#
#   bash deploy-on-server.sh              # 完整部署
#   bash deploy-on-server.sh --no-restart # 只更新代码/静态文件，不重启服务
#
# 流程：预检 → 拉代码 → 备份数据库 → 装依赖 → check → migrate
#       → collectstatic → 修权限 → 重启 → 健康检查
#
# 所有路径/服务名都可以用环境变量覆盖，方便在非生产机器上做冒烟验证，
# 例如：PROJECT_DIR=/tmp/x SERVICE=foo HEALTH_URL=... bash deploy-on-server.sh
# =============================================================================

set -Eeuo pipefail

PROJECT_DIR="${PROJECT_DIR:-/var/www/SMICHUB}"
ENV_FILE="${ENV_FILE:-/etc/smichub.env}"
VENV="${VENV:-$PROJECT_DIR/venv}"
DB_FILE="${DB_FILE:-$PROJECT_DIR/db.sqlite3}"
BACKUP_DIR="${BACKUP_DIR:-/root/smichubbackup}"
SERVICE="${SERVICE:-smichub}"                 # Django (gunicorn) 的 systemd 服务
NOTIFY_SERVICE="${NOTIFY_SERVICE:-smichub-notify}"  # FastAPI 邮件服务（可选）
BRANCH="${BRANCH:-main}"
BACKUP_KEEP="${BACKUP_KEEP:-10}"              # 保留最近多少份数据库备份
HEALTH_URL="${HEALTH_URL:-http://127.0.0.1:8000/}"
# gunicorn 只监听 127.0.0.1，且 ALLOWED_HOSTS 不含 127.0.0.1，所以健康检查必须带 Host 头
HEALTH_HOST="${HEALTH_HOST:-}"
SKIP_RESTART=0
[[ "${1:-}" == "--no-restart" ]] && SKIP_RESTART=1

if [[ -t 1 ]]; then
  RED=$'\033[31m'; GREEN=$'\033[32m'; YELLOW=$'\033[33m'; BLUE=$'\033[34m'; RESET=$'\033[0m'
else
  RED=''; GREEN=''; YELLOW=''; BLUE=''; RESET=''
fi

step() { printf '%s==> %s%s\n' "$BLUE" "$*" "$RESET"; }
ok()   { printf '%s    ✔ %s%s\n' "$GREEN" "$*" "$RESET"; }
warn() { printf '%s[WARN] %s%s\n' "$YELLOW" "$*" "$RESET"; }
die()  { printf '%s[ERROR] %s%s\n' "$RED" "$*" "$RESET" >&2; REPORTED=1; exit 1; }

REPORTED=0
OLD_SHA=""
NEW_SHA=""
on_error() {
  local code=$? cmd="${1:-}"
  (( REPORTED )) && exit "$code"
  printf '\n%s[FAILED] 部署中止：%s%s\n' "$RED" "$cmd" "$RESET" >&2

  if command -v systemctl >/dev/null 2>&1; then
    printf '%s--- %s 最近日志 ---%s\n' "$YELLOW" "$SERVICE" "$RESET" >&2
    systemctl status "$SERVICE" --no-pager -l 2>&1 | tail -n 15 >&2 || true
    journalctl -u "$SERVICE" -n 30 --no-pager 2>&1 >&2 || true
  fi

  if [[ -n "$NEW_SHA" && -n "$OLD_SHA" && "$OLD_SHA" != "$NEW_SHA" ]]; then
    printf '\n%s回滚到上一个正常版本：%s\n' "$YELLOW" "$RESET" >&2
    printf '  cd %s && git reset --hard %s && systemctl restart %s\n' \
      "$PROJECT_DIR" "$OLD_SHA" "$SERVICE" >&2
  fi
  printf '\n数据库备份保留在：%s\n' "$BACKUP_DIR" >&2
  exit "$code"
}
trap 'on_error "$BASH_COMMAND"' ERR

wait_active() {
  local svc="$1"
  local secs="${2:-30}"
  local deadline=$(( SECONDS + secs ))
  while (( SECONDS < deadline )); do
    systemctl is-active --quiet "$svc" && return 0
    sleep 1
  done
  return 1
}

# ---------------------------------------------------------------- 0. 预检
step "1/9 预检"
[[ -d "$PROJECT_DIR" ]]        || die "项目目录不存在：$PROJECT_DIR"
cd "$PROJECT_DIR"
[[ -f manage.py ]]             || die "缺少 manage.py，$PROJECT_DIR 不是项目根目录"
[[ -d .git ]]                  || die "不是 git 仓库。先按 DEPLOY.md「二、2」做一次性转换"
[[ -f "$ENV_FILE" ]]           || die "缺少环境变量文件 ${ENV_FILE}，见 DEPLOY.md「二、1」"
[[ -x "$VENV/bin/python" ]]    || die "缺少虚拟环境：$VENV/bin/python"
[[ -f requirements.txt ]]      || die "缺少 requirements.txt"
command -v sqlite3 >/dev/null  || die "sqlite3 未安装：apt update && apt install -y sqlite3"
git remote get-url origin >/dev/null 2>&1 || die "git 没有配置 origin 远程"
ok "预检通过（${PROJECT_DIR}）"

# ---------------------------------------------------------------- 1. 拉代码
step "2/9 拉取 $BRANCH 分支代码"
OLD_SHA="$(git rev-parse HEAD 2>/dev/null || echo none)"
SCRIPT_BEFORE="$(git hash-object deploy-on-server.sh 2>/dev/null || echo none)"

git fetch --prune origin "+refs/heads/$BRANCH:refs/remotes/origin/$BRANCH"
git reset --hard "origin/$BRANCH"
NEW_SHA="$(git rev-parse HEAD)"

if [[ "$OLD_SHA" == "$NEW_SHA" ]]; then
  ok "已是最新：$(git rev-parse --short HEAD)"
else
  ok "${OLD_SHA:0:7} → ${NEW_SHA:0:7}"
  git log -1 --pretty='    %h %s（%an，%ar）'
fi
git log --oneline "$OLD_SHA..$NEW_SHA" 2>/dev/null | head -n 10 | sed 's/^/    · /' || true

# 本次拉取可能更新了本脚本自身。用新版本重新跑一遍，避免"改了脚本却没生效"。
if [[ "${DEPLOY_REEXEC:-0}" != "1" && "$SCRIPT_BEFORE" != "none" ]]; then
  SCRIPT_AFTER="$(git hash-object deploy-on-server.sh 2>/dev/null || echo none)"
  if [[ "$SCRIPT_AFTER" != "$SCRIPT_BEFORE" ]]; then
    step "部署脚本自身有更新，切换到新版本继续"
    exec env DEPLOY_REEXEC=1 bash "$PROJECT_DIR/deploy-on-server.sh" "$@"
  fi
fi

# ---------------------------------------------------------------- 2. 备份
step "3/9 备份数据库"
if [[ -f "$DB_FILE" ]]; then
  mkdir -p "$BACKUP_DIR"
  BACKUP_FILE="$BACKUP_DIR/db-$(date +%Y%m%d-%H%M%S).sqlite3"
  sqlite3 "$DB_FILE" ".backup '$BACKUP_FILE'" || die "数据库备份失败"
  [[ "$(sqlite3 "$BACKUP_FILE" 'PRAGMA integrity_check;')" == "ok" ]] \
    || { rm -f "$BACKUP_FILE"; die "备份文件完整性检查失败"; }
  # 只保留最近 BACKUP_KEEP 份，避免备份目录无限增长
  ls -1t "$BACKUP_DIR"/db-*.sqlite3 2>/dev/null | tail -n +$(( BACKUP_KEEP + 1 )) \
    | while IFS= read -r old; do rm -f "$old"; done || true
  ok "已备份：${BACKUP_FILE}（保留最近 ${BACKUP_KEEP} 份）"
else
  warn "数据库不存在，跳过备份（首次部署？）"
fi

# ---------------------------------------------------------------- 3. 环境变量
step "4/9 加载环境变量"
set -a
# shellcheck disable=SC1090
source "$ENV_FILE"
set +a
if [[ "${DEBUG:-}" =~ ^(1|true|True|TRUE|yes|on)$ ]]; then
  warn "DEBUG=${DEBUG}，生产环境应为 DEBUG=False"
fi
if [[ -z "${SECRET_KEY:-}" && -z "${DJANGO_SECRET_KEY:-}" ]]; then
  warn "SECRET_KEY / DJANGO_SECRET_KEY 都为空，settings.py 会退回内置开发密钥"
fi

# ---------------------------------------------------------------- 4. 依赖
step "5/9 安装 Python 依赖"
"$VENV/bin/python" -m pip install --disable-pip-version-check --no-input -r requirements.txt
ok "依赖安装完成"

# ---------------------------------------------------------------- 5. check
step "6/9 Django 配置检查"
"$VENV/bin/python" manage.py check

# ---------------------------------------------------------------- 6. migrate
step "7/9 执行数据库迁移"
"$VENV/bin/python" manage.py migrate --noinput

# ---------------------------------------------------------------- 7. 静态
step "8/9 收集静态文件"
"$VENV/bin/python" manage.py collectstatic --noinput

# ---------------------------------------------------------------- 8. 权限 + 重启
step "9/9 修正权限并重启服务"
mkdir -p media uploads staticfiles
if id -u www-data >/dev/null 2>&1; then
  # 项目目录必须对 www-data 可写：SQLite 写事务需要在目录里创建 journal 文件。
  # 目录是 root:root 时读页面正常，但登录/注册/发帖这些写操作会 500
  # （attempt to write a readonly database），而且 gunicorn 默认吞掉 worker 的
  # stderr，日志里看不到 traceback。重新 git clone 出来的目录就是这个坑。
  chown root:www-data "$PROJECT_DIR" 2>/dev/null || true
  chmod 775 "$PROJECT_DIR" 2>/dev/null || true
  chown -R www-data:www-data media uploads staticfiles 2>/dev/null || warn "chown media/uploads/staticfiles 失败（可忽略）"
  chown www-data:www-data "$DB_FILE" 2>/dev/null || true
  chmod 664 "$DB_FILE" 2>/dev/null || true
fi

if (( SKIP_RESTART )); then
  warn "--no-restart：跳过服务重启"
else
  systemctl cat "$SERVICE" >/dev/null 2>&1 \
    || die "找不到 systemd 服务 ${SERVICE}，核对服务名：systemctl list-units --type=service | grep smichub"

  systemctl restart "$SERVICE"
  wait_active "$SERVICE" 40 || {
    warn "$SERVICE 在 40 秒内没有进入 active 状态"
    systemctl status "$SERVICE" --no-pager -l 2>&1 | tail -n 20 || true
    journalctl -u "$SERVICE" -n 60 --no-pager || true
    die "$SERVICE 启动失败"
  }
  ok "$SERVICE 已重启并处于 active"

  if systemctl cat "$NOTIFY_SERVICE" >/dev/null 2>&1; then
    systemctl restart "$NOTIFY_SERVICE"
    wait_active "$NOTIFY_SERVICE" 20 || warn "$NOTIFY_SERVICE 未进入 active 状态（邮件通知可能不可用）"
    ok "$NOTIFY_SERVICE 已重启"
  else
    warn "未找到 $NOTIFY_SERVICE 服务，跳过（不影响主站）"
  fi

  if command -v curl >/dev/null 2>&1; then
    if [[ -z "$HEALTH_HOST" ]]; then
      if [[ -n "${ALLOWED_HOSTS:-}" ]]; then HEALTH_HOST="${ALLOWED_HOSTS%%,*}"; else HEALTH_HOST="smichub.org"; fi
    fi
    for i in 1 2 3 4 5 6; do
      code="$(curl -s -o /dev/null -w '%{http_code}' --max-time 5 -H "Host: ${HEALTH_HOST}" "$HEALTH_URL" 2>/dev/null || echo 000)"
      case "$code" in
        200|301|302|303|307|308)
          ok "本地健康检查 HTTP ${code}（Host: ${HEALTH_HOST}）"
          break
          ;;
      esac
      (( i == 6 )) && die "健康检查失败：$HEALTH_URL 返回 $code（Host: ${HEALTH_HOST}）"
      sleep 3
    done
  fi
fi

printf '\n%s部署完成 ✔  %s%s  %s\n' "$GREEN" "$(git rev-parse --short HEAD)" "$RESET" "$(date '+%F %T')"
