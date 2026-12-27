import re
from django.contrib.admin.sites import AdminSite
from django.test import RequestFactory, SimpleTestCase, TestCase
from django.urls import reverse
from unittest.mock import patch

from .admin import NewsAdmin
from .models import CustomUser, News, Notification, Post, UserNotificationSetting
from .moderation import is_post_approved


class PostModerationModelTests(SimpleTestCase):
    def test_classifier_approves_non_toxic_text(self):
        self.assertTrue(is_post_approved("Good morning", "Have a great day, everyone."))

    def test_classifier_rejects_toxic_text(self):
        self.assertFalse(is_post_approved("Message", "I hate you, go away."))


class PostModerationViewTests(TestCase):
    def setUp(self):
        self.author = CustomUser.objects.create_user(
            username="post_author",
            email="post_author@bjsmicschool.com",
            password="pw-Test-12345",
        )
        self.reader = CustomUser.objects.create_user(
            username="post_reader",
            email="post_reader@bjsmicschool.com",
            password="pw-Test-12345",
        )
        self.client.force_login(self.author)

    def submit_post(self, title="Moderated post", body="A post body"):
        return self.client.post(
            reverse("feed:create_post"),
            {"category": "discussion", "title": title, "body": body},
        )

    @patch("feed.views.is_post_approved", return_value=True)
    def test_approved_post_is_published_and_notifies_users(self, moderate):
        response = self.submit_post()

        post = Post.objects.get(title="Moderated post")
        self.assertEqual(post.moderation_status, Post.MODERATION_APPROVED)
        self.assertRedirects(response, reverse("feed:home"))
        self.assertTrue(Notification.objects.filter(recipient=self.reader, post=post).exists())

    @patch("feed.views.is_post_approved", return_value=False)
    def test_unapproved_post_is_private_and_author_can_delete_it(self, moderate):
        response = self.submit_post()
        post = Post.objects.get(title="Moderated post")

        self.assertRedirects(response, reverse("feed:profile"))
        self.assertEqual(post.moderation_status, Post.MODERATION_UNAPPROVED)
        self.assertFalse(Notification.objects.filter(post=post).exists())

        self.client.force_login(self.reader)
        self.assertNotContains(self.client.get(reverse("feed:home")), post.title)
        self.assertNotContains(
            self.client.get(reverse("feed:view_profile", args=[self.author.username])),
            post.title,
        )
        self.assertEqual(
            self.client.get(reverse("feed:user_post", args=[post.id])).status_code,
            404,
        )

        self.client.force_login(self.author)
        self.assertContains(self.client.get(reverse("feed:profile")), "Post Unapproved")
        self.assertContains(self.client.get(reverse("feed:user_post", args=[post.id])), "Post Unapproved")
        self.assertRedirects(
            self.client.post(reverse("feed:delete_post", args=[post.id])),
            reverse("feed:profile"),
        )
        self.assertFalse(Post.objects.filter(pk=post.pk).exists())

    @patch("feed.views.is_post_approved", return_value=False)
    def test_unapproved_post_cannot_be_liked_or_commented(self, moderate):
        self.submit_post()
        post = Post.objects.get(title="Moderated post")

        self.assertEqual(
            self.client.post(reverse("feed:like_post", args=[post.id])).status_code,
            404,
        )
        self.assertEqual(
            self.client.post(
                reverse("feed:create_comment", args=[post.id]),
                {"body": "A reply"},
            ).status_code,
            404,
        )

    def test_pending_post_is_visible_only_to_its_author(self):
        post = Post.objects.create(
            author=self.author,
            title="Pending post",
            body="Still verifying",
            moderation_status=Post.MODERATION_PENDING,
        )

        self.client.force_login(self.reader)
        self.assertEqual(
            self.client.get(reverse("feed:user_post", args=[post.id])).status_code,
            404,
        )

        self.client.force_login(self.author)
        self.assertContains(self.client.get(reverse("feed:profile")), "Verifying post")
        self.assertContains(self.client.get(reverse("feed:user_post", args=[post.id])), "Verifying post")

    def test_mobile_navigation_has_five_items_in_requested_order(self):
        response = self.client.get(reverse("feed:home"))
        html = response.content.decode()
        nav = html.split('<nav class="bottom-nav" aria-label="Mobile navigation">', 1)[1]
        nav = nav.split("</nav>", 1)[0]
        labels = re.findall(r'<span class="bottom-nav-label">(.*?)</span>', nav)

        self.assertEqual(
            labels,
            ["Home", "StuCo News", "New Post", "Notifications", "Profile"],
        )
        self.assertContains(response, "House Standings")
        self.assertContains(response, "CC · Charity Club")
        self.assertContains(response, reverse("feed:settings"))


class StucoNewsNotificationTests(TestCase):
    def setUp(self):
        self.publisher = CustomUser.objects.create_user(
            username="stuco_publisher",
            email="stuco_publisher@bjsmicschool.com",
            password="pw-Test-12345",
        )
        self.reader = CustomUser.objects.create_user(
            username="reader",
            email="reader@bjsmicschool.com",
            password="pw-Test-12345",
        )

    def publish_from_admin(self, title="Spirit week", body="Wear purple on Friday"):
        """Save a news item the way the Django admin does."""
        request = RequestFactory().post("/admin/feed/news/add/")
        request.user = self.publisher
        news = News(title=title, body=body)
        NewsAdmin(News, AdminSite()).save_model(request, news, form=None, change=False)
        return news

    def test_new_news_notifies_every_other_user(self):
        news = News.objects.create(title="Spirit week", body="Wear purple on Friday")

        notification = Notification.objects.get(recipient=self.reader, news=news)
        self.assertEqual(notification.notification_type, "stuco_news")
        self.assertIn("Spirit week", notification.message)
        self.assertFalse(notification.is_read)

    def test_publisher_is_not_notified(self):
        news = self.publish_from_admin()

        self.assertFalse(Notification.objects.filter(recipient=self.publisher).exists())
        self.assertTrue(Notification.objects.filter(recipient=self.reader, news=news).exists())

    def test_admin_publish_records_the_publisher(self):
        news = self.publish_from_admin()

        notification = Notification.objects.get(recipient=self.reader, news=news)
        self.assertEqual(notification.actor, self.publisher)

    def test_news_without_publisher_has_no_actor(self):
        news = News.objects.create(title="Imported news", body="Body")

        notification = Notification.objects.get(recipient=self.reader, news=news)
        self.assertIsNone(notification.actor)

    def test_users_who_opted_out_are_skipped(self):
        setting = UserNotificationSetting.objects.create(user=self.reader)
        setting.notify_stuco_news = False
        setting.save()

        News.objects.create(title="Quiet news", body="Nothing to see")

        self.assertFalse(Notification.objects.filter(recipient=self.reader).exists())

    def test_editing_news_does_not_notify_again(self):
        news = News.objects.create(title="First version", body="Body")
        Notification.objects.all().delete()

        news.title = "Edited title"
        news.save()

        self.assertEqual(Notification.objects.count(), 0)

    def test_notifications_page_links_to_the_news_item(self):
        news = News.objects.create(title="Spirit week", body="Wear purple on Friday")
        self.client.force_login(self.reader)

        response = self.client.get(reverse("feed:notifications"))

        self.assertContains(response, "New StuCo news: Spirit week")
        self.assertContains(response, reverse("feed:news_post", args=[news.id]))


class NotificationSettingsTests(TestCase):
    def setUp(self):
        self.owner = CustomUser.objects.create_user(
            username="settings_owner",
            email="settings_owner@bjsmicschool.com",
            password="pw-Test-12345",
        )
        self.actor = CustomUser.objects.create_user(
            username="settings_actor",
            email="settings_actor@bjsmicschool.com",
            password="pw-Test-12345",
        )
        self.post = Post.objects.create(
            author=self.owner,
            title="A post",
            body="Post body",
            moderation_status=Post.MODERATION_APPROVED,
        )
        self.client.force_login(self.owner)

    def test_settings_page_creates_defaults_and_saves_preferences(self):
        response = self.client.get(reverse("feed:settings"))

        self.assertEqual(response.status_code, 200)
        setting = UserNotificationSetting.objects.get(user=self.owner)
        self.assertTrue(setting.notify_comment)
        self.assertContains(response, "Notification settings")
        self.assertContains(response, "House points")
        self.assertContains(response, "Log out")

        response = self.client.post(
            reverse("feed:settings"),
            {"notify_comment": "on", "notify_stuco_news": "on"},
        )

        self.assertRedirects(response, reverse("feed:settings"))
        setting.refresh_from_db()
        self.assertFalse(setting.notify_like)
        self.assertTrue(setting.notify_comment)
        self.assertFalse(setting.notify_new_post)
        self.assertTrue(setting.notify_stuco_news)
        self.assertFalse(setting.notify_house_point)

    def test_muted_comment_and_like_do_not_create_notifications(self):
        UserNotificationSetting.objects.create(
            user=self.owner,
            notify_comment=False,
            notify_like=False,
        )
        self.client.force_login(self.actor)

        with patch("feed.signals.trigger_email_notify") as send_email:
            response = self.client.post(
                reverse("feed:create_comment", args=[self.post.id]),
                {"body": "A new comment"},
            )

        self.assertRedirects(response, reverse("feed:user_post", args=[self.post.id]))
        self.assertFalse(
            Notification.objects.filter(
                recipient=self.owner,
                notification_type="comment",
            ).exists()
        )
        send_email.assert_not_called()

        response = self.client.post(reverse("feed:like_post", args=[self.post.id]))

        self.assertRedirects(response, reverse("feed:user_post", args=[self.post.id]))
        self.assertFalse(
            Notification.objects.filter(
                recipient=self.owner,
                notification_type="like",
            ).exists()
        )

    @patch("feed.views.is_post_approved", return_value=True)
    def test_new_post_notifications_respect_recipient_preference(self, moderate):
        UserNotificationSetting.objects.create(
            user=self.owner,
            notify_new_post=False,
        )
        self.client.force_login(self.actor)

        response = self.client.post(
            reverse("feed:create_post"),
            {"category": "discussion", "title": "Another post", "body": "Post body"},
        )

        self.assertRedirects(response, reverse("feed:home"))
        self.assertFalse(
            Notification.objects.filter(
                recipient=self.owner,
                notification_type="new_post",
            ).exists()
        )


