from django.db import migrations, models


def migrate_moderation_status(apps, schema_editor):
    Post = apps.get_model("feed", "Post")
    posts = Post.objects.using(schema_editor.connection.alias)
    posts.filter(verified=True).update(moderation_status="approved")
    posts.filter(verified=False).update(moderation_status="unapproved")


def restore_verified_flag(apps, schema_editor):
    Post = apps.get_model("feed", "Post")
    posts = Post.objects.using(schema_editor.connection.alias)
    posts.filter(moderation_status="approved").update(verified=True)
    posts.exclude(moderation_status="approved").update(verified=False)


class Migration(migrations.Migration):

    dependencies = [
        ("feed", "0015_charityslot"),
    ]

    operations = [
        migrations.AddField(
            model_name="post",
            name="moderation_status",
            field=models.CharField(
                choices=[
                    ("pending", "Verifying post"),
                    ("approved", "Approved"),
                    ("unapproved", "Post Unapproved"),
                ],
                default="pending",
                max_length=12,
            ),
        ),
        migrations.RunPython(migrate_moderation_status, restore_verified_flag),
        migrations.RemoveField(
            model_name="post",
            name="verified",
        ),
    ]
