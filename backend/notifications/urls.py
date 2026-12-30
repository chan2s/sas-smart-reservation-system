from django.urls import path
from rest_framework.routers import DefaultRouter

from .views import (
    NotificationViewSet,
    PushSubscriptionDetailView,
    PushSubscriptionListView,
    VapidPublicKeyView,
)

router = DefaultRouter()
# See facilities/urls.py — the DRF API root at "/api/" is not published.
router.include_root_view = False
router.register("notifications", NotificationViewSet, basename="notification")

urlpatterns = [
    path("push/public-key/", VapidPublicKeyView.as_view(), name="push-public-key"),
    path("push/subscriptions/", PushSubscriptionListView.as_view(), name="push-subscriptions"),
    path("push/subscriptions/<int:pk>/", PushSubscriptionDetailView.as_view(), name="push-subscription-detail"),
] + router.urls
