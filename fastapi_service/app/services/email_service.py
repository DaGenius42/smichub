import os
import requests
from dotenv import load_dotenv

# 加载 .env
load_dotenv()

RESEND_API_KEY = os.getenv("RESEND_API_KEY")
RESEND_FROM_EMAIL = os.getenv("RESEND_FROM_EMAIL")

async def send_notification_email(recipient_email: str, interaction_type: str, post_url: str):
    try:
        print(f"✅ 开始发送邮件，收件人：{recipient_email}")
        html_content = f"""
        <p>Someone commented on your post.</p>
        <p>Click link to view: <a href="{post_url}">{post_url}</a></p>
        """
        payload = {
            "from": RESEND_FROM_EMAIL,
            "to": recipient_email,
            "subject": interaction_type,
            "html": html_content
        }
        auth_str = f"Bearer {RESEND_API_KEY}"
        headers = {
            "Authorization": auth_str.encode("ascii").decode("ascii"),
            "Content-Type": "application/json; charset=utf-8"
        }
        resp = requests.post(
            "https://api.resend.com/emails",
            json=payload,
            headers=headers,
            timeout=10
        )
        resp.raise_for_status()
        print(f"✅ Resend发送成功！返回：{resp.json()}")
    except Exception as e:
        print(f"❌ 发送出错: {repr(e)}")
        if "resp" in locals():
            print(f"response text: {resp.text}")
