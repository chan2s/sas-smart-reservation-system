from django.conf import settings
from django.db import models


class Notification(models.Model):
    class Type(models.TextChoices):
        RESERVATION = "RESERVATION", "Reservation"
        EQUIPMENT = "EQUIPMENT", "Equipment"
        MAINTENANCE = "MAINTENANCE", "Maintenance"
        SYSTEM = "SYSTEM", "System"

    user = models.ForeignKey(
        settings.AUTH_USER_MODEL, on_delete=models.CASCADE, related_name="notifications"
    )
    type = models.CharField(max_length=16, choices=Type.choices, default=Type.RESERVATION)
    title = models.CharField(max_length=160)
    message = models.TextField(blank=True)
    link = models.CharField(max_length=200, blank=True)
    read = models.BooleanField(default=False)
    created_at = models.DateTimeField(auto_now_add=True)
    event_key = models.CharField(max_length=180, null=True, blank=True, unique=True)

    class Meta:
        ordering = ["-created_at"]

    def __str__(self) -> str:
        return self.title


class PushSubscription(models.Model):
    """One browser installation's Web Push endpoint and encryption keys."""

    user = models.ForeignKey(
        settings.AUTH_USER_MODEL, on_delete=models.CASCADE, related_name="push_subscriptions"
    )
    device_name = models.CharField(max_length=120, blank=True)
    #: Origin of the app this device subscribed from (``http://localhost:5173``
    #: in development, the deployed origin in production). The browser shows
    #: the notification on behalf of the origin whose service worker delivered
    #: it, so a device registered on a different origin must not receive this
    #: deployment's push (see ``notifications.services.push_origin_allowed``).
    app_origin = models.CharField(max_length=255, blank=True, default="")
    endpoint = models.URLField(max_length=2048, unique=True)
    p256dh = models.CharField(max_length=255)
    auth = models.CharField(max_length=255)
    active = models.BooleanField(default=True)
    created_at = models.DateTimeField(auto_now_add=True)
    updated_at = models.DateTimeField(auto_now=True)
    last_successful_delivery = models.DateTimeField(null=True, blank=True)

    class Meta:
        ordering = ["-updated_at"]

    def __str__(self) -> str:
        return f"Push device {self.pk} for user {self.user_id}"


