# 部署说明（Git push → 自动部署）

## 原理

```
你 push 到 GitHub main 分支
        │
        ▼
GitHub Actions 触发 .github/workflows/deploy.yml
        │
        ▼
用 SSH 登录服务器，执行 deploy-on-server.sh：
  备份数据库 → git pull → 装依赖 → migrate → collectstatic → 重启服务
```

所以**以后部署 = 一条命令 `git push`**，不需要再手动登录服务器。

---

## 一、代码贡献者（日常）

```bash
git add -A
git commit -m "描述你的改动"
git push origin main
```

push 完成后，到 GitHub 仓库的 **Actions** 标签页可以看到部署进度和日志。
部署失败时，点开那次运行看红色报错即可定位。

---

## 二、服务器持有者（一次性初始化，只需做一次）

### 1. 准备环境变量文件 `/etc/smichub.env`

必须包含这几项（缺一不可）：

```bash
SECRET_KEY=一串随机密钥          # 用下面的命令生成
DEBUG=False
ALLOWED_HOSTS=smichub.org,www.smichub.org

# 邮件通知（原来就有的话保留不动）
RESEND_API_KEY=re_xxx
RESEND_FROM_EMAIL=no-reply@smichub.org
MAIL_FROM=no-reply@smichub.org
BASE_URL=https://smichub.org
```

生成密钥：`/var/www/SMICHUB/venv/bin/python -c "from django.core.management.utils import get_random_secret_key; print(get_random_secret_key())"`

> 说明：`settings.py` 现在从环境变量读 `SECRET_KEY`/`DEBUG`/`ALLOWED_HOSTS`，
> 所以这份文件里不填对，网站会启动失败或 DEBUG 开着。

### 2. 把 `/var/www/SMICHUB` 变成 git 仓库（首次转换）

之前是 rsync 部署，服务器目录不是 git 仓库，需一次性转换。旧目录会保留成备份：

```bash
TS=$(date +%Y%m%d-%H%M%S)
cd /var/www
mv SMICHUB SMICHUB.old.$TS          # 先备份整目录

git clone https://github.com/DaGenius42/smichub.git SMICHUB
cd SMICHUB

# 恢复生产数据（数据库、用户上传、旧虚拟环境）
mv ../SMICHUB.old.$TS/db.sqlite3 .
mv ../SMICHUB.old.$TS/media .
mv ../SMICHUB.old.$TS/uploads .
mv ../SMICHUB.old.$TS/venv .

# 更新依赖 + 迁移 + 收静态
set -a; source /etc/smichub.env; set +a
./venv/bin/pip install -r requirements.txt
./venv/bin/python manage.py migrate --noinput
./venv/bin/python manage.py collectstatic --noinput

# 权限
chown -R www-data:www-data media uploads staticfiles
chown www-data:www-data db.sqlite3
chmod 664 db.sqlite3

# 重启
systemctl restart smichub smichub-notify
```

验证：浏览器打开 `https://smichub.org`，能正常登录即成功。

### 3. 生成部署 SSH 密钥（给 GitHub Actions 用）

```bash
ssh-keygen -t ed25519 -C "github-actions-deploy" -f /root/.ssh/github_deploy -N ""
cat /root/.ssh/github_deploy.pub >> /root/.ssh/authorized_keys
chmod 600 /root/.ssh/authorized_keys

cat /root/.ssh/github_deploy    # 复制整段内容（含 BEGIN/END 行），下一步用
```

### 4. 在 GitHub 仓库配置 Secrets

打开 GitHub 仓库 → **Settings → Secrets and variables → Actions → New repository secret**，添加 4 个：

| Name | 值 |
|---|---|
| `SSH_HOST` | `smichub.org`（或服务器 IP） |
| `SSH_USER` | `root` |
| `SSH_PRIVATE_KEY` | 第 3 步 `cat` 出来的私钥全文 |
| `SSH_PORT` | `22` |

> 注意：GitHub 的服务器要从公网连你服务器的 22 端口。如果 SSH 改了端口，
> 把 `SSH_PORT` 填成实际端口，并确保防火墙放行。

### 5. 测试

到 GitHub 仓库 **Actions → Deploy to production → Run workflow** 手动触发一次，
看到绿勾即完成。之后每次 push 都会自动部署。

---

## 三、重要约定（避免再踩坑）

- **不要在服务器上直接改代码**，改了也会被下一次 `git pull`（`git reset --hard`）覆盖。
- `settings.py` 已被 git 跟踪，但所有敏感配置走环境变量，所以 git pull 不会泄露密钥。
- `db.sqlite3`、`media/`、`uploads/`、`staticfiles/` 都在 `.gitignore`，git pull 不会碰它们。
- 旧目录 `SMICHUB.old.*` 确认没问题后可删除，释放磁盘。
