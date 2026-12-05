from django.db import migrations, models


class Migration(migrations.Migration):

    dependencies = [
        ("accounts", "0027_alter_user_role"),
    ]

    operations = [
        migrations.AlterField(
            model_name="user",
            name="role",
            field=models.CharField(
                choices=[
                    ("ADMIN", "Administrator"),
                    ("STAFF", "GSU Staff"),
                    ("REQUESTER", "Requester"),
                    (
                        "ASSISTANT_CAMPUS_DIRECTOR_ADMIN_FINANCE",
                        "Assistant Campus Director for Administration and Finance",
                    ),
                ],
                default="REQUESTER",
                max_length=48,
            ),
        ),
    ]
