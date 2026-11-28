# services/email_service.py
import resend

resend.api_key = "你的RESEND_API_KEY"

async def send_notification_email(recipient_email: str, interaction_type: str, post_url: str):
    try:
        print(f"✅ 开始发送邮件，收件人：{recipient_email}")
        params = {
            "from": "你验证过的发件邮箱@xxx.com", # 重点！Resend要求这个域名提前验证
            "to": recipient_email,
            "subject": interaction_type,
            "html": f"<p>有人评论你的帖子：<a href='{post_url}'>{post_url}</a></p>"
        }
        result = resend.Emails.send(params)
        print(f"✅ Resend 发送成功！返回结果：{result}")
    except Exception as e:
        print(f"❌ Resend发送出错: {repr(e)}")
