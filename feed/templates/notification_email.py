# feed/templates/notification_email.py
def build_notification_email(subject_text: str, post_url: str):
    html = f"""
<!DOCTYPE html>
<html lang="en">
<head>
    <meta charset="UTF-8">
    <meta name="viewport" content="width=device-width, initial-scale=1.0">
    <title>{subject_text}</title>
</head>
<body style="margin:0; padding:0; background-color:#f4f7fa; font-family: Arial, Helvetica, sans-serif;">
    <table width="100%" cellpadding="0" cellspacing="0" border="0" style="background-color:#f4f7fa; padding:20px;">
        <tr>
            <td align="center">
                <table width="600" cellpadding="0" cellspacing="0" border="0" style="background:#ffffff; border-radius:12px; overflow:hidden;">
                    <!-- Header -->
                    <tr>
                        <td style="background:#2563eb; padding:24px; text-align:center;">
                            <h1 style="color:white; margin:0; font-size:24px;">Griffin Hub</h1>
                        </td>
                    </tr>
                    <!-- Body -->
                    <tr>
                        <td style="padding:32px;">
                            <h2 style="color:#1f2937; margin-top:0;">You have a new notification</h2>
                            <p style="font-size:16px; color:#4b5563; line-height:1.6;">
                                {subject_text}
                            </p>
                            <p style="font-size:16px; color:#4b5563; line-height:1.6;">
                                Click the button below to view:
                            </p>
                            <div style="margin:32px 0; text-align:center;">
                                <a href="{post_url}" target="_blank" style="background:#2563eb; color:#ffffff; padding:14px 28px; border-radius:8px; text-decoration:none; font-weight:bold; font-size:16px;">
                                    View Post
                                </a>
                            </div>
                            <p style="font-size:14px; color:#6b7280;">
                                If the button does not work, copy this link: <br>
                                <a href="{post_url}" style="color:#2563eb;">{post_url}</a>
                            </p>
                        </td>
                    </tr>
                    <!-- Footer -->
                    <tr>
                        <td style="background:#f9fafb; padding:20px; text-align:center; font-size:13px; color:#6b7280;">
                            This is an automated notification from Griffin Hub. <br>
                            Do not reply to this email.
                        </td>
                    </tr>
                </table>
            </td>
        </tr>
    </table>
</body>
</html>
"""
    text = f"""
Griffin Hub Notification
{subject_text}

View here: {post_url}

This is an automated email, do not reply.
"""
    return html, text
