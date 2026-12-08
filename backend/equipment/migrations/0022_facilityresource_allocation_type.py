from django.db import migrations, models


def configure_gymnasium_led_wall(apps, schema_editor):
    """Treat the Gymnasium installation as fixed equipment.

    Match by facility and catalog names rather than database identifiers. Other
    assignments, including any legacy LED Wall assignment at another facility,
    keep the default reservable behavior.
    """
    FacilityResource = apps.get_model("equipment", "FacilityResource")
    FacilityResource.objects.filter(
        facility__name__iexact="Gymnasium",
        equipment__name__iexact="LED Wall",
    ).update(allocation_type="FIXED")


def restore_gymnasium_led_wall(apps, schema_editor):
    FacilityResource = apps.get_model("equipment", "FacilityResource")
    FacilityResource.objects.filter(
        facility__name__iexact="Gymnasium",
        equipment__name__iexact="LED Wall",
    ).update(allocation_type="RESERVABLE")


class Migration(migrations.Migration):
    dependencies = [
        ("equipment", "0021_led_wall_single_package"),
    ]

    operations = [
        migrations.AddField(
            model_name="facilityresource",
            name="allocation_type",
            field=models.CharField(
                choices=[
                    ("RESERVABLE", "Reservable equipment"),
                    ("FIXED", "Fixed facility equipment"),
                ],
                default="RESERVABLE",
                help_text=(
                    "Fixed equipment stays installed at this facility and does "
                    "not use reservation quantity allocations. Maintenance and "
                    "facility status still affect its availability."
                ),
                max_length=16,
            ),
        ),
        migrations.RunPython(
            configure_gymnasium_led_wall,
            restore_gymnasium_led_wall,
        ),
    ]
