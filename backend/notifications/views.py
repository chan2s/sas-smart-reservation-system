import logging

from django.db import transaction
from rest_framework import viewsets, status as http_status
from rest_framework.decorators import action
from rest_framework.permissions import IsAuthenticated
from rest_framework.response import Response
from rest_framework.views import APIView

from accounts.permissions import IsAccountApprovedOrReadOnly
from config.frontend import request_origin

from .models import Notification, PushSubscription
from .serializers import NotificationSerializer, PushSubscriptionSerializer
from .services import normalize_app_origin, validate_vapid_configuration

logger = logging.getLogger(__name__)


def _subscription_origin(request) -> str:
    """The app origin that registered a device, or ``""`` when unknown.

    Only ``Origin``/``Referer`` describe the application the browser is
    running: the host Django sees is the backend (the Vite dev proxy rewrites
    it), never the page the user is on. The value is validated and normalized
    by the shared origin helpers, so it is always a bare ``scheme://host``.
    """
    if not (request.headers.get("Origin") or request.headers.get("Referer")):
        return ""
    return normalize_app_origin(request_origin(request))


class VapidPublicKeyView(APIView):
    permission_classes = [IsAuthenticated]

    def get(self, request):
        try:
            public_key = validate_vapid_configuration()
        except Exception as exc:
            logger.error(
                "VAPID public-key request rejected: configuration error=%s detail=%s",
                type(exc).__name__,
                str(exc),
            )
            return Response(
                {"detail": "Web Push is not configured correctly."},
                status=http_status.HTTP_503_SERVICE_UNAVAILABLE,
            )
        return Response({"public_key": public_key})


class PushSubscriptionListView(APIView):
    permission_classes = [IsAuthenticated, IsAccountApprovedOrReadOnly]

    def get(self, request):
        rows = PushSubscription.objects.filter(user=request.user)
        return Response(PushSubscriptionSerializer(rows, many=True).data)

    def post(self, request):
        serializer = PushSubscriptionSerializer(data=request.data, context={"request": request})
        serializer.is_valid(raise_exception=True)
        endpoint = serializer.validated_data["endpoint"]
        app_origin = _subscription_origin(request)
        subscription_values = {
            key: value
            for key, value in serializer.validated_data.items()
            if key != "endpoint"
        }
        with transaction.atomic():
            subscription, created = PushSubscription.objects.select_for_update().get_or_create(
                endpoint=endpoint,
                defaults={
                    **subscription_values,
                    "user": request.user,
                    "app_origin": app_origin,
                },
            )
        if subscription and subscription.user_id != request.user.pk:
            return Response({"detail": "This device is already registered to another account."}, status=http_status.HTTP_409_CONFLICT)
        if not created:
            for key, value in subscription_values.items():
                setattr(subscription, key, value)
            subscription.user = request.user
            # Keep the origin current on re-registration; never erase a known
            # origin because a later request omitted the header.
            subscription.app_origin = app_origin or subscription.app_origin
            subscription.active = True
            subscription.save()
        logger.info(
            "Push subscription %s: subscription_id=%s user_id=%s active=%s",
            "created" if created else "updated",
            subscription.pk,
            request.user.pk,
            subscription.active,
        )
        return Response(PushSubscriptionSerializer(subscription).data, status=http_status.HTTP_201_CREATED)


class PushSubscriptionDetailView(APIView):
    permission_classes = [IsAuthenticated, IsAccountApprovedOrReadOnly]

    def patch(self, request, pk):
        if not isinstance(request.data.get("active"), bool):
            return Response({"active": ["A boolean value is required."]}, status=http_status.HTTP_400_BAD_REQUEST)
        subscription = PushSubscription.objects.filter(user=request.user, pk=pk).first()
        if not subscription:
            return Response(status=http_status.HTTP_404_NOT_FOUND)
        subscription.active = request.data["active"]
        subscription.save(update_fields=["active", "updated_at"])
        return Response(PushSubscriptionSerializer(subscription).data)

    def delete(self, request, pk):
        deleted, _ = PushSubscription.objects.filter(user=request.user, pk=pk).delete()
        return Response(status=http_status.HTTP_204_NO_CONTENT if deleted else http_status.HTTP_404_NOT_FOUND)


class NotificationViewSet(viewsets.ReadOnlyModelViewSet):
    serializer_class = NotificationSerializer
    search_fields = ("title", "message")

    def get_queryset(self):
        qs = Notification.objects.filter(user=self.request.user)
        unread_only = self.request.query_params.get("unread") == "true"
        if unread_only:
            qs = qs.filter(read=False)
        return qs

    @action(detail=False, methods=["get"])
    def unread_count(self, request):
        """Return the current user's unread notification count."""
        count = Notification.objects.filter(user=request.user, read=False).count()
        return Response({"count": count})

    @action(detail=False, methods=["post"])
    def mark_all_read(self, request):
        Notification.objects.filter(user=request.user, read=False).update(read=True)
        return Response({"count": 0})

    @action(detail=True, methods=["post"])
    def mark_read(self, request, pk=None):
        notification = self.get_object()
        notification.read = True
        notification.save(update_fields=["read"])
        return Response(NotificationSerializer(notification).data)

