from io import BytesIO
from tempfile import TemporaryDirectory

from django.contrib.auth import get_user_model
from django.core.files.base import ContentFile
from django.test import TestCase, override_settings
from PIL import Image as PilImage
from rest_framework.test import APIClient

from .models import Equipment, EquipmentCategory, EquipmentImage

User = get_user_model()


def png_image():
    stream = BytesIO()
    PilImage.new("RGB", (4, 4), color=(37, 99, 235)).save(stream, format="PNG")
    return ContentFile(stream.getvalue(), name="public-led-wall.png")


class PublicEquipmentCatalogApiTests(TestCase):
    def setUp(self):
        self.client = APIClient()
        self.admin = User.objects.create_user(
            username="catalog-admin", password="pass12345", role=User.Role.ADMIN
        )
        self.category, _ = EquipmentCategory.objects.get_or_create(name="LED Wall")
        if not self.category.is_active:
            self.category.is_active = True
            self.category.save(update_fields=["is_active"])
        self.equipment, _ = Equipment.objects.get_or_create(
            name="LED Wall",
            defaults={
                "category": self.category,
                "total_quantity": 1,
                "asset_code": "GSU-LED-01",
            },
        )
        self.equipment.category = self.category
        self.equipment.is_active = True
        self.equipment.asset_code = "GSU-LED-01"
        self.equipment.notes = "Internal stock note"
        self.equipment.save(update_fields=["category", "is_active", "asset_code", "notes"])

    def test_anonymous_catalog_reads_are_limited_and_write_routes_stay_protected(self):
        with TemporaryDirectory() as media_root, override_settings(MEDIA_ROOT=media_root):
            EquipmentImage.objects.create(
                equipment=self.equipment,
                image=png_image(),
                is_primary=True,
            )

            listed = self.client.get("/api/equipment/")
            self.assertEqual(listed.status_code, 200, listed.content)
            item = next(row for row in listed.json() if row["id"] == self.equipment.id)
            self.assertTrue(item["images"][0]["url"].endswith("/media/equipment/public-led-wall.png"))
            for private_field in (
                "asset_code",
                "storage_location",
                "notes",
                "reservation_breakdown",
                "has_history",
            ):
                self.assertNotIn(private_field, item)
            self.assertNotIn("reserved", item["availability"])

            detail = self.client.get(f"/api/equipment/{self.equipment.id}/")
            self.assertEqual(detail.status_code, 200, detail.content)
            self.assertEqual(detail.json()["images"][0]["url"], item["images"][0]["url"])
            self.assertNotIn("open_maintenance", detail.json())
            self.assertNotIn("my_open_report", detail.json())

            stats = self.client.get("/api/equipment/stats/")
            self.assertEqual(stats.status_code, 200, stats.content)
            self.assertEqual(
                set(stats.json()), {"equipment_types", "total_units", "available_units"}
            )
            self.assertEqual(self.client.head("/api/equipment/").status_code, 200)
            self.assertEqual(self.client.options("/api/equipment/").status_code, 200)
            self.assertEqual(self.client.options("/api/equipment/stats/").status_code, 200)
            searched_by_asset_code = self.client.get("/api/equipment/?search=GSU-LED-01")
            self.assertEqual(searched_by_asset_code.status_code, 200)
            self.assertNotIn(self.equipment.id, {row["id"] for row in searched_by_asset_code.json()})

            self.assertIn(
                self.client.get(f"/api/equipment/{self.equipment.id}/history/").status_code,
                (401, 403),
            )
            self.assertIn(
                self.client.get(f"/api/equipment/{self.equipment.id}/maintenance/").status_code,
                (401, 403),
            )
            self.assertIn(self.client.post("/api/equipment/", {}, format="json").status_code, (401, 403))
            self.assertIn(self.client.put(f"/api/equipment/{self.equipment.id}/", {}, format="json").status_code, (401, 403))
            self.assertIn(self.client.patch(f"/api/equipment/{self.equipment.id}/", {}, format="json").status_code, (401, 403))
            self.assertIn(self.client.delete(f"/api/equipment/{self.equipment.id}/").status_code, (401, 403))

    def test_staff_keep_full_equipment_details_stats_and_write_access(self):
        self.client.force_authenticate(self.admin)

        detail = self.client.get(f"/api/equipment/{self.equipment.id}/")
        self.assertEqual(detail.status_code, 200, detail.content)
        self.assertEqual(detail.json()["asset_code"], "GSU-LED-01")
        self.assertIn("open_maintenance", detail.json())

        stats = self.client.get("/api/equipment/stats/")
        self.assertIn("damaged_records", stats.json())
        asset_search = self.client.get("/api/equipment/?search=GSU-LED-01")
        self.assertIn(self.equipment.id, {row["id"] for row in asset_search.json()})

        updated = self.client.patch(
            f"/api/equipment/{self.equipment.id}/",
            {"description": "Public digital display"},
            format="json",
        )
        self.assertEqual(updated.status_code, 200, updated.content)
