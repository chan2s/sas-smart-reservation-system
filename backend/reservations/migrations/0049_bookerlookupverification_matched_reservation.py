from django.db import migrations, models
import django.db.models.deletion


class Migration(migrations.Migration):

    dependencies = [
        ("reservations", "0048_alter_reservation_generated_gso_routing_letter_at"),
    ]

    operations = [
        migrations.AddField(
            model_name="bookerlookupverification",
            name="matched_reservation",
            field=models.ForeignKey(
                blank=True,
                help_text="Reservation matched by the verified phone lookup, used to repair a missing organization link after the next successful submission.",
                null=True,
                on_delete=django.db.models.deletion.SET_NULL,
                related_name="booker_lookup_verifications",
                to="reservations.reservation",
            ),
        ),
    ]
