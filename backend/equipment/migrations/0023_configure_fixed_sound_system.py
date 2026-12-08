from django.db import migrations


FIXED_FACILITY_NAMES = ("Gymnasium", "Audio-Visual Room")


def configure_sound_system(apps, schema_editor):
    """Mark the existing installed Sound System assignments as fixed.

    FacilityResource's model documentation identifies the physical system as
    serving the Gymnasium and AVR. The legacy Dorm Cafeteria assignment is
    deliberately left unchanged; fixed-equipment availability remains scoped
    to its configured fixed facilities.
    """
    FacilityResource = apps.get_model("equipment", "FacilityResource")
    FacilityResource.objects.filter(
        facility__name__in=FIXED_FACILITY_NAMES,
        equipment__name__iexact="Sound System",
    ).update(allocation_type="FIXED")


def restore_sound_system(apps, schema_editor):
    FacilityResource = apps.get_model("equipment", "FacilityResource")
    FacilityResource.objects.filter(
        facility__name__in=FIXED_FACILITY_NAMES,
        equipment__name__iexact="Sound System",
    ).update(allocation_type="RESERVABLE")


class Migration(migrations.Migration):
    dependencies = [("equipment", "0022_facilityresource_allocation_type")]

    operations = [migrations.RunPython(configure_sound_system, restore_sound_system)]
