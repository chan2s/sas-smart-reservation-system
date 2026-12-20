from django.db import migrations, models


class Migration(migrations.Migration):
    dependencies = [
        ("reservations", "0049_bookerlookupverification_matched_reservation"),
    ]

    operations = [
        migrations.AlterField(
            model_name="reservationfee",
            name="fee_type",
            field=models.CharField(
                choices=[
                    ("FACILITY", "Facility"),
                    ("OVERTIME", "Overtime"),
                    ("EQUIPMENT", "Equipment"),
                    ("OPERATOR", "Operator"),
                    ("ENVIRONMENTAL", "Environmental"),
                    ("EXTENDED_HOURS", "Extended operating hours"),
                ],
                max_length=16,
            ),
        ),
    ]
