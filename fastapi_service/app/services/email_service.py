import asyncio
import resend
from core.config import RESEND_API_KEY, MAIL_FROM
from templates.notification_email import build_notification_email

resend.api_key = RESEND_API_KEY

async def send_notification_email(recipient_email: str, interaction_type: str, post_url: str):
    subject = f"Griffin Hub — {interaction_type}"
    html, text = build_notification_email(interaction_type, post_url)

    await asyncio.to_thread(
        resend.Emails.send,
        {
            "from": MAIL_FROM,
            "to": [recipient_email],
            "subject": subject,
            "html": html,
            "text": text,
        }
    )
