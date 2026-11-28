import os
import requests
from dotenv import load_dotenv

load_dotenv()
RESEND_API_KEY = os.getenv("RESEND_API_KEY")
RESEND_FROM_EMAIL = os.getenv("RESEND_FROM_EMAIL")
TO_EMAIL = "270005@bjsmicschool.com"

def test():
    auth_str = f"Bearer {RESEND_API_KEY}"
    headers = {
        "Authorization": auth_str.encode("ascii").decode("ascii"),
        "Content-Type": "application/json"
    }
    payload = {
        "from": RESEND_FROM_EMAIL,
        "to": TO_EMAIL,
        "subject": "Test Email",
        "html": "<p>Hello test</p>"
    }
    r = requests.post("https://api.resend.com/emails", json=payload, headers=headers)
    print(r.status_code, r.text)

if __name__ == "__main__":
    test()
