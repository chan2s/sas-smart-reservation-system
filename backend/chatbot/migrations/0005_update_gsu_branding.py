"""Rebrand stored chatbot knowledge-base entries from GSO to GSU.

``0003``/``0004`` wrote the GSO name into the knowledge base; those applied
migrations are left intact, so the rebrand is applied forward here.
"""

import re

from django.db import migrations


REPLACEMENTS = (
    ("General Services Office (GSO)", "GSU"),
    ("General Services Office (GSU)", "GSU"),
    ("GSO RESERVE", "GSU RESERVE"),
    ("GSO Reserve", "GSU Reserve"),
    ("gso reserve", "gsu reserve"),
    ("GSO/UED", "GSU/UED"),
    ("GSO Office", "GSU Office"),
    ("GSO Staff", "GSU Staff"),
    ("GSO staff", "GSU staff"),
    ("GSO Administrator", "GSU Administrator"),
    ("GSO", "GSU"),
)

WORD_REPLACEMENTS = ((re.compile(r"\bgso\b", re.IGNORECASE), "GSU"),)


def _replace(value):
    if not isinstance(value, str):
        return value
    for old, new in REPLACEMENTS:
        value = value.replace(old, new)
    for pattern, new in WORD_REPLACEMENTS:
        value = pattern.sub(new, value)
    return value


def update_gsu_branding(apps, schema_editor):
    Entry = apps.get_model("chatbot", "KnowledgeBaseEntry")
    for entry in Entry.objects.all().iterator():
        fields = []
        for field in ("title", "content", "keywords"):
            value = getattr(entry, field)
            replacement = _replace(value)
            if replacement != value:
                setattr(entry, field, replacement)
                fields.append(field)
        if fields:
            entry.save(update_fields=fields)


class Migration(migrations.Migration):

    dependencies = [
        ("chatbot", "0004_update_gso_reserve_branding"),
    ]

    operations = [
        migrations.RunPython(update_gsu_branding, migrations.RunPython.noop),
    ]
