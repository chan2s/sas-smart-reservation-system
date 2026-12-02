const fs = require('fs');
let content = fs.readFileSync('lib/features/reservations/presentation/reservation_detail_page.dart', 'utf8');

// 1. Remove dart:io import
content = content.replace(/^import 'dart:io';\r?\n\r?\n/, '');

// 2. Update Scaffold structure
content = content.replace(
  /child: ListView\(\r?\n                  padding: const EdgeInsets\.fromLTRB\(14, 14, 14, 32\),\r?\n                  children: \[/,
  `child: Column(
                  children: [
                    Expanded(
                      child: ListView(
                        padding: const EdgeInsets.fromLTRB(
                          16,
                          12,
                          16,
                          0,
                        ),
                        children: [`
);

// 3. Add bottom spacer and close structure
content = content.replace(
  /\r?\n                \],\r?\n                \),\r?\n              \),\r?\n            \);\r?\n          \}\r?\n        \},/,
  `\r\n                  const SizedBox(height: 80),
                ]),
              ),
            ]),
          ]),
        ),
      ),
    );
  }
}`
);

// 4. Add back button
content = content.replace(
  /appBar: AppBar\(\r?\n        title: Text\(/,
  `appBar: AppBar(
        leading: const BackButton(),
        title: Text(`
);

// 5. Update InfoRow for Facility
content = content.replace(
  /InfoRow\(\r?\n                            label: 'Facility',\r?\n                            value: reservation\.facility,\r?\n                          \}\)/,
  `InfoRow(
                            label: 'Facility',
                            value: reservation.facility,
                            vertical: true,
                          )`
);

// 6. Update InfoRow for Organization
content = content.replace(
  /InfoRow\(\r?\n                            label: 'Organization',\r?\n                            value: reservation\.organization,\r?\n                          \}\)/,
  `InfoRow(
                            label: 'Organization',
                            value: reservation.organization,
                            vertical: true,
                          )`
);

// 7. Update InfoRow for Event
content = content.replace(
  /InfoRow\(label: 'Event', value: reservation\.eventName\)\)/,
  `InfoRow(
                            label: 'Event',
                            value: reservation.eventName,
                            vertical: true,
                          )`
);

// 8. Update InfoRow for Purpose
content = content.replace(
  /InfoRow\(label: 'Purpose', value: reservation\.purpose\)\)/,
  `InfoRow(
                            label: 'Purpose',
                            value: reservation.purpose,
                            vertical: true,
                          )`
);

// 9. Update InfoRow for Description
content = content.replace(
  /InfoRow\(\r?\n                              label: 'Description',\r?\n                              value: reservation\.description,\r?\n                            \}\)/,
  `InfoRow(
                              label: 'Description',
                              value: reservation.description,
                              vertical: true,
                            )`
);

// 10. Update InfoRow for Special requirements
content = content.replace(
  /InfoRow\(\r?\n                              label: 'Special requirements',\r?\n                              value: reservation\.specialRequirements,\r?\n                            \}\)/,
  `InfoRow(
                              label: 'Special requirements',
                              value: reservation.specialRequirements,
                              vertical: true,
                            )`
);

// 11. Update InfoRow for Notes
content = content.replace(
  /InfoRow\(label: 'Notes', value: reservation\.notes\)\)/,
  `InfoRow(
                            label: 'Notes',
                            value: reservation.notes,
                            vertical: true,
                          )`
);

// 12. Update InfoRow for Contact person
content = content.replace(
  /InfoRow\(\r?\n                            label: 'Contact person',\r?\n                            value: reservation\.contactPerson,\r?\n                          \}\)/,
  `InfoRow(
                            label: 'Contact person',
                            value: reservation.contactPerson,
                            vertical: true,
                          )`
);

// 13. Update InfoRow for Email
content = content.replace(
  /InfoRow\(\r?\n                            label: 'Email',\r?\n                            value: reservation\.contactEmail,\r?\n                          \}\)/,
  `InfoRow(
                            label: 'Email',
                            value: reservation.contactEmail,
                            vertical: true,
                          )`
);

fs.writeFileSync('lib/features/reservations/presentation/reservation_detail_page.dart', content);
console.log('Done');
