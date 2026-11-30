#!/usr/bin/env bash
# 在服务器上运行的自动部署脚本（由 GitHub Actions 通过 SSH 调用）
# 用法：在 /var/www/SMICHUB 目录下执行  bash deploy-on-server.sh

set -Eeuo pipefail

PROJECT_DIR="/var/www/SMICHUB"
ENV_FILE="/etc/smichub.env"
VENV="$PROJECT_DIR/venv"
DB_FILE="$PROJECT_DIR/db.sqlite3"
BACKUP_DIR="/root/smichubbackup"
SERVICE="smichub"          # Django (gunicorn) 的 systemd 服务名
NOTIFY_SERVICE="smichub-notify"   # FastAPI 邮件通知服务（如果存在）

cd "$PROJECT_DIR"

echo "==> 1/7 备份数据库"
mkdir -p "$BACKUP_DIR"
sqlite3 "$DB_FILE" ".backup '$BACKUP_DIR/db-$(date +%Y%m%d-%H%M%S).sqlite3'"

echo "==> 2/7 加载环境变量"
set -a
# shellcheck disable=SC1090
source "$ENV_FILE"
set +a

echo "==> 3/7 拉取最新代码 (origin/main)"
git fetch origin
git reset --hard origin/main

echo "==> 4/7 安装 Python 依赖"
"$VENV/bin/pip" install -r requirements.txt

echo "==> 5/7 执行数据库迁移"
"$VENV/bin/python" manage.py migrate --noinput

echo "==> 6/7 收集静态文件"
"$VENV/bin/python" manage.py collectstatic --noinput

echo "==> 7/7 修正权限并重启服务"
chown -R www-data:www-data "$PROJECT_DIR/media" "$PROJECT_DIR/uploads" 2>/dev/null || true
chown www-data:www-data "$DB_FILE" 2>/dev/null || true
chmod 664 "$DB_FILE" 2>/dev/null || true

systemctl restart "$SERVICE"
# 邮件通知服务如果存在也一并重启；不存在则忽略
systemctl restart "$NOTIFY_SERVICE" 2>/dev/null || true

echo "==> 部署完成 ✔"
