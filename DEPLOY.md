# 部署说明（push → 自动部署）

> 目标：**日常部署 = `git push`**。不再在这台电脑上手动 rsync / ssh / 重启服务。
> 原来那套 `deploy.sh`（本机 rsync 到 VPS）已经删掉，流程只剩 GitHub Actions 这一条路。

## 一、原理

```
你在这台 Mac 上 commit + push 到 GitHub 的 main
        │
        ▼
GitHub Actions 触发 .github/workflows/deploy.yml
  ①  校验 Secrets 是否齐全（缺了直接给出名字，不会只报红叉）
  ②  通过 SSH 登录服务器，确认 /var/www/SMICHUB 下脚本存在
        │
        ▼
服务器上执行 deploy-on-server.sh（每次部署都拉取最新版脚本，改了脚本当次就生效）
        │
        ├─ 1 预检：目录 / manage.py / .git / /etc/smichub.env / venv / sqlite3
        ├─ 2 git fetch + reset --hard origin/main（脚本自身有更新会用新版重跑一遍）
        ├─ 3 备份数据库（完整性校验 + 只保留最近 10 份）
        ├─ 4 加载 /etc/smichub.env
        ├─ 5 pip install -r requirements.txt
        ├─ 6 manage.py check
        ├─ 7 manage.py migrate
        ├─ 8 manage.py collectstatic
        └─ 9 修正 media/uploads/staticfiles 权限 → 重启 smichub + smichub-notify
             → 等 active → 本地 HTTP 健康检查
        │
        ▼
GitHub Actions 再对 https://smichub.org/ 做公网健康检查（10 次重试）
        │
        ▼
绿勾 = 上线成功；红叉 = 看日志，失败会打印回滚命令
```

## 二、日常（代码贡献者）

```bash
git fetch smichubb
git pull --rebase smichubb main
# ...改代码...
git add -A && git commit -m "feat: ..."
git push smichubb main
```

push 完打开仓库 **Actions → Deploy to production** 看进度：
- 每一步的名字就是它在干什么，失败的那一步会直接标红。
- 部署失败的运行里，`deploy-on-server.sh` 的输出会告诉你失败在第几步、卡在哪条命令，
  并给出**回滚命令**。
- 站点健康检查失败时，部署其实可能已经成功，问题在 nginx / 证书 / DNS。

> 想不提交代码、只重跑一次部署：Actions → Deploy to production → **Run workflow**。
>
> 应急（Actions 挂了/还没配好 Secrets）：登录服务器手动跑同一套流程
> `ssh root@smichub.org 'bash /var/www/SMICHUB/deploy-on-server.sh'`。

## 三、一次性初始化（服务器持有者，只做一次）

> **推荐用脚本完成**（`bootstrap-server.sh`，幂等，先演练再执行）：
>
> ```bash
> # 1) 传到服务器
> scp bootstrap-server.sh root@smichub.org:/root/
>
> # 2) 演练：只检查现状、打印计划，不改任何东西
> ssh root@smichub.org 'bash /root/bootstrap-server.sh'
>
> # 3) 执行：补 env、转 git 仓库、生成部署密钥、跑一次部署、打印要填的 Secrets
> ssh root@smichub.org 'bash /root/bootstrap-server.sh --apply'
> ```
>
> 脚本做的事和下面 1–3 步完全等价（旧目录会保留成 `SMICHUB.old.<时间戳>`）。
> 跑完它会把 4 个 Secrets 的取值打印出来，照着填到 GitHub 即可。
> 下面的手动步骤保留作为参考/排错用。

### 1. 环境变量文件 `/etc/smichub.env`

```bash
SECRET_KEY=<一串随机密钥>
DEBUG=False
ALLOWED_HOSTS=smichub.org,www.smichub.org

RESEND_API_KEY=re_xxx
RESEND_FROM_EMAIL=no-reply@smichub.org
MAIL_FROM=no-reply@smichub.org
BASE_URL=https://smichub.org
```

生成密钥：

```bash
/var/www/SMICHUB/venv/bin/python - <<'PY'
from django.core.management.utils import get_random_secret_key
print(get_random_secret_key())
PY
```

```bash
chmod 600 /etc/smichub.env
```

> `settings.py` 从环境变量读 `SECRET_KEY` / `DEBUG` / `ALLOWED_HOSTS`；这份文件不填对，
> 站点会起不来或者把 DEBUG 打开。脚本每次部署都会 source 它，并检查 DEBUG 是否被误开。

### 2. 把 `/var/www/SMICHUB` 变成 git 仓库（首次转换）

旧目录是 rsync 时代的产物，不是 git 仓库，需要转换一次（旧目录留作备份）：

```bash
TS=$(date +%Y%m%d-%H%M%S)
cd /var/www
mv SMICHUB SMICHUB.old.$TS

git clone https://github.com/DaGenius42/smichub.git SMICHUB
cd SMICHUB

# 恢复生产数据（数据库、上传文件、旧虚拟环境）
mv ../SMICHUB.old.$TS/db.sqlite3 .
mv ../SMICHUB.old.$TS/media    . 2>/dev/null || mkdir -p media
mv ../SMICHUB.old.$TS/uploads  . 2>/dev/null || mkdir -p uploads
mv ../SMICHUB.old.$TS/venv     .

# 装依赖 + 迁移 + 收静态
set -a; . /etc/smichub.env; set +a
./venv/bin/python -m pip install -r requirements.txt
./venv/bin/python manage.py migrate --noinput
./venv/bin/python manage.py collectstatic --noinput

# 权限（nginx 要能读 staticfiles / media）
chown -R www-data:www-data media uploads staticfiles
chown www-data:www-data db.sqlite3 && chmod 664 db.sqlite3

systemctl restart smichub smichub-notify
```

验证：浏览器打开 `https://smichub.org`，能登录就说明这一步 OK。

> 转换要注意：`git clone` 出来的目录属主是 root，而 gunicorn 以 `www-data` 跑，
> 所以 `db.sqlite3` 的属主/权限必须按上面最后两行修正，否则登录会报
> `attempt to write a readonly database`。

### 3. 部署专用 SSH 密钥（给 GitHub Actions 用）

```bash
ssh-keygen -t ed25519 -C "github-actions-deploy" -f /root/.ssh/github_deploy -N ""
cat /root/.ssh/github_deploy.pub >> /root/.ssh/authorized_keys
chmod 700 /root/.ssh && chmod 600 /root/.ssh/authorized_keys

cat /root/.ssh/github_deploy    # 复制整段（含 BEGIN/END），下一步用
```

> 只给部署用的公钥，不要复用你自己的登录私钥。要撤销时把 `.pub` 从
> `authorized_keys` 里删掉即可。

### 4. GitHub 仓库 Secrets

仓库 → **Settings → Secrets and variables → Actions → New repository secret**，四个：

| Name | 值 |
|---|---|
| `SSH_HOST` | `smichub.org`（或服务器 IP） |
| `SSH_USER` | `root` |
| `SSH_PRIVATE_KEY` | 第 3 步 `cat` 出来的私钥全文（含 `-----BEGIN/END-----`） |
| `SSH_PORT` | `22`（改过端口就填实际端口，并在防火墙放行） |

### 5. 跑第一次

Actions → Deploy to production → **Run workflow** → 绿勾即完成。
之后再 push 到 main 都会自动走同一条流水线。

## 四、排错表

| 现象 | 原因 | 处理 |
|---|---|---|
| 几秒内就红叉，日志里是 `SSH_HOST 未配置` | 第 4 步 Secrets 没配齐 | 补 Secrets 后 Run workflow |
| `Permission denied (publickey)` | 公钥没进 `authorized_keys`，或 Secrets 里粘错私钥 | 重新 `ssh-keygen`，公钥追加到 `authorized_keys`，私钥整段重贴 |
| `Host key verification failed` | 服务器重装过，known_hosts 变了 | 本机 `ssh-keygen -R smichub.org`；Actions 侧用新密钥即可 |
| `ERROR: /var/www/SMICHUB 不是 git 仓库` | 还没做「三、2」的转换 | 按那一步做一次 |
| `sqlite3: command not found` | 服务器没装 sqlite3 | `apt update && apt install -y sqlite3` |
| `systemctl: Unit smichub.service not found` | systemd 服务名不对 | `systemctl list-units --type=service \| grep smichub` 核对，必要时改脚本里的 `SERVICE` |
| `attempt to write a readonly database` | `db.sqlite3` 属主/权限不对 | `chown www-data:www-data db.sqlite3 && chmod 664 db.sqlite3` |
| 读页面正常，登录 / 注册 / 发帖后 500，`journalctl -u smichub` 里**没有 traceback** | 项目目录不是 `www-data` 可写（重新 `git clone` 后是 `root:root 755`），SQLite 写事务建不了 journal 文件；gunicorn 默认把 worker 的 stderr 丢进 `/dev/null`，所以看不到堆栈 | `chown root:www-data /var/www/SMICHUB && chmod 775 /var/www/SMICHUB`，然后 `systemctl restart smichub`。部署脚本 9/9 步会自动修正 |
| 部署绿勾，但网站 502 | gunicorn 没起来 / nginx 反代挂了 | 服务器上 `systemctl status smichub`、`journalctl -u smichub -n 100` |
| 公网健康检查红叉 | nginx / 证书 / DNS / 防火墙 | `curl -I https://smichub.org`，看 `systemctl status nginx` |
| `pip install` 失败提示 Django 6.0.x 需要更高 Python | 服务器 Python < 3.12 | 升级系统 Python 或调整 `requirements.txt` 的 Django 版本 |

日志位置：
- Actions 里：本次运行的每一步输出。
- 服务器上：`journalctl -u smichub -n 200`、`journalctl -u smichub-notify -n 200`、
  `/var/log/nginx/error.log`。

> 注意：gunicorn 默认不转发 worker 的 stderr，Django 的 500 堆栈会直接进 `/dev/null`。
> 排查线上 500 时给 `ExecStart` 加上 `--capture-output`，堆栈才会出现在 `journalctl -u smichub` 里：
> `ExecStart=/var/www/SMICHUB/venv/bin/gunicorn --capture-output --workers 1 ...`，改完 `systemctl daemon-reload && systemctl restart smichub`。

## 五、回滚

部署脚本在失败时会打印类似：

```
cd /var/www/SMICHUB && git reset --hard <上一个提交> && systemctl restart smichub
```

同样的思路也适用于"部署成功了但功能坏了"：把那条命令里的提交换成任意一个正常提交即可
（提交号在 Actions 日志「2 拉取代码」那一步里能看到）。数据库备份在 `/root/smichubbackup/`，
需要恢复时：

```bash
systemctl stop smichub
cp /root/smichubbackup/db-<时间戳>.sqlite3 /var/www/SMICHUB/db.sqlite3
chown www-data:www-data /var/www/SMICHUB/db.sqlite3
systemctl start smichub
```

## 六、为什么不用 Cloudflare 那套「授权即部署」

结论先给：**Cloudflare Pages 跑不了 Django；Cloudflare Workers 现在能跑 Django，但这个项目
不能用**（要把 SQLite + 本地 media 全部重写）。

| 方案 | 能否直接承载本项目 | 说明 |
|---|---|---|
| Cloudflare Pages | ❌ | 只有静态资源 + 边缘函数（JS），Django 是 Python 进程，Pages 没有执行环境 |
| Cloudflare Workers (Python) | ⚠️ 需重写 | 已经 GA，支持 Django 的 WSGI/ASGI 适配器；但数据库只能走 D1 / Durable Objects：**不支持事务**（`transaction.atomic` 变空操作），也不支持 `__regex`、`TruncDate`、部分聚合函数；而且没有本地文件系统，`media/` 上传和 Pillow 处理都得换成 R2。等于重写数据层 + 存储层再迁移数据 |
| Cloudflare Tunnel + 现有流水线 | ✅ 可选加固 | 在服务器跑 `cloudflared`，把 SSH 通过隧道暴露给 Actions，服务器不用对公网开 22 端口；密钥机制不变，仍需要一个私钥 |
| GitHub Self-hosted Runner | ✅ 可选 | 服务器装一个 runner 主动去 GitHub 拉任务，完全不需要入站端口、不需要 SSH 密钥；"授权一次"的体验最接近你要的。**但本仓库是 public**，自托管 runner 跑公共仓库的代码有风险（GitHub 官方也不推荐），必须确认只跑 `push: main` 触发 |
| Render / Railway / Fly.io | ⚠️ 需改造 | 真正的 GitHub OAuth 授权即部署，但 SQLite 需要持久磁盘（免费档没有，重启即丢数据），还要迁 DNS、改启动命令 |

所以现阶段最省事且最稳的仍然是 **GitHub Actions + SSH**：一次性配 4 个 Secrets，之后就是 `git push`。
如果以后想去掉"22 端口暴露"，再在服务器上加 `cloudflared`，Actions 那边只改 `SSH_HOST` 一个值即可。

## 七、约定（避免再踩坑）

- **不要在服务器上直接改代码**：每次部署都会 `git reset --hard origin/main`，改动会被覆盖。
- `settings.py` 在 git 里跟踪，但敏感值全部走 `/etc/smichub.env`（该文件不在仓库里）。
- `db.sqlite3`、`media/`、`uploads/`、`staticfiles/`、`venv/` 都在 `.gitignore`，部署不会碰。
- `deploy-on-server.sh` 自己也会被拉取更新：本次 push 改了脚本，会在同一次部署里自动用新版继续跑。
- 部署是**串行**的（`concurrency: production-deploy`），连续 push 会排队，不会并发打架。
- `SMICHUB.old.*` 确认没问题后可以删掉，释放磁盘空间。
