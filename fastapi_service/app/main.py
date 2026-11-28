from fastapi import FastAPI, BackgroundTasks
from services.email_service import send_notification_email

app = FastAPI(title="Griffin Hub Notification Service")

@app.post("/send-notification")
async def send_notification(
    background_tasks: BackgroundTasks,
    to_email: str,
    subject: str,
    post_url: str
):
    # BackgroundTasks 再加一层后台，接口立刻返回，邮件慢慢发
    background_tasks.add_task(
        send_notification_email,
        recipient_email=to_email,
        interaction_type=subject,
        post_url=post_url
    )
    return {"status": "ok", "msg": "Email task added to background"}

@app.get("/")
def root():
    return {"msg": "notification service running"}

if __name__ == "__main__":
    import uvicorn
    uvicorn.run(app, host="0.0.0.0", port=8001)


