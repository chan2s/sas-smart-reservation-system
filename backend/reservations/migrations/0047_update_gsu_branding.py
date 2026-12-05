"""Rebrand stored approval-letter content from GSO to GSU.

The earlier ``0039``/``0040`` data migrations wrote the GSO branding into saved
approval-letter settings and template versions. Editing those applied
migrations would not reach existing databases, so the rebrand is applied
forward here. Reservation records themselves are deliberately untouched:
historical ``GSO-YYYY-#####`` references must keep resolving.
"""

from django.db import migrations


REPLACEMENTS = (
    ("General Services Office (GSO)", "GSU"),
    ("General Services Office (GSU)", "GSU"),
    ("GSO RESERVE", "GSU RESERVE"),
    ("GSO Reserve", "GSU Reserve"),
    ("GSO/UED", "GSU/UED"),
    ("GSO Office", "GSU Office"),
    ("GSO Staff", "GSU Staff"),
    ("GSO staff", "GSU staff"),
    ("GSO Administrator", "GSU Administrator"),
    ("GSO administrator", "GSU administrator"),
    ("GSO Coordinator", "GSU Coordinator"),
    ("GSO coordinator", "GSU coordinator"),
    ("GSO", "GSU"),
)

TEXT_FIELDS = (
    "letter_title",
    "approval_message",
    "introductory_paragraphs",
    "instructions_template",
    "additional_content",
    "footer_disclaimer",
    "approval_label",
    "authorized_signatory_name",
    "credentials",
    "designation",
    "sas_staff_display_name",
    "sas_staff_designation",
)


def _replace(value):
    if isinstance(value, str):
        for old, new in REPLACEMENTS:
            value = value.replace(old, new)
        return value
    if isinstance(value, list):
        return [_replace(item) for item in value]
    if isinstance(value, dict):
        return {key: _replace(item) for key, item in value.items()}
    return value


def update_gsu_branding(apps, schema_editor):
    Settings = apps.get_model("reservations", "ApprovalLetterSettings")
    Version = apps.get_model("reservations", "ApprovalLetterTemplateVersion")

    for row in Settings.objects.all():
        fields = []
        for field in TEXT_FIELDS:
            value = getattr(row, field)
            replacement = _replace(value)
            if replacement != value:
                setattr(row, field, replacement)
                fields.append(field)
        body = _replace(row.body_content)
        if body != row.body_content:
            row.body_content = body
            fields.append("body_content")
        if fields:
            row.save(update_fields=fields)

    for version in Version.objects.all().iterator():
        configuration = _replace(dict(version.configuration or {}))
        if configuration != version.configuration:
            version.configuration = configuration
            version.save(update_fields=("configuration",))


class Migration(migrations.Migration):

    dependencies = [
        ("reservations", "0046_equipment_routing_letters"),
    ]

    operations = [
        migrations.RunPython(update_gsu_branding, migrations.RunPython.noop),
    ]
