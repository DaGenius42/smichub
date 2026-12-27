# SMICHUB

校园社区站（Django + FastAPI 通知服务）。

## 本地开发

```bash
source .venv/bin/activate
python manage.py migrate
python manage.py runserver
```

## Post moderation

New posts are checked synchronously using the local TF-IDF vectorizer and logistic-regression classifier in `fastapi_service/models/`. The title and body are checked; attachments are not. Pending and unapproved posts remain private to their author, and only approved posts appear in public feeds and profiles. The classifier artifacts were saved with scikit-learn 1.9.1, so that version is pinned in `requirements.txt`.

## 部署

**push 到 `main` 即自动部署到服务器**，不需要本机 rsync / ssh：

```bash
git add -A && git commit -m "..." && git push smichubb main
```

流程、一次性初始化、排错与回滚见 [DEPLOY.md](DEPLOY.md)。
