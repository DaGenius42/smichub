# feed/utils.py
import requests
import logging

FASTAPI_NOTIFY_URL = "http://127.0.0.1:8001/send-notification"
logger = logging.getLogger(__name__)

def trigger_email_notify(to_email: str, subject: str, post_absolute_url: str):
    """Call FastAPI notification service. Django won't block, failures only log warning."""
    params = {
        "to_email": to_email,
        "subject": subject,
        "post_url": post_absolute_url
    }
    try:
        resp = requests.post(FASTAPI_NOTIFY_URL, params=params, timeout=4)
        resp.raise_for_status()
    except Exception as e:
        logger.warning(f"Email notify failed to call FastAPI service: {str(e)}")
