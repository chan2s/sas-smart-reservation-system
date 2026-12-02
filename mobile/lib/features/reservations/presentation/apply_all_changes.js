const fs = require('fs');

// Read the original file
let content = fs.readFileSync('lib/features/reservations/presentation/reservation_detail_page.dart', 'utf8');

console.log('Original file length:', content.length, 'lines:', content.split('\n').length);

// 1. Remove dart:io import
const importRegex = /^import 'dart:io';\r?\n/;
if (importRegex.test(content)) {
  content = content.replace(importRegex, '');
  console.log('✓ Removed dart:io import');
} else {
  console.log('✗ dart:io import not found');
}

// 2. Add back button to AppBar
const appBarRegex = /appBar: AppBar\(\r?\n        title: Text\(/;
if (appBarRegex.test(content)) {
  content = content.replace(appBarRegex, 'appBar: AppBar(\n        leading: const BackButton(),\n        title: Text(');
  console.log('✓ Added back button to AppBar');
} else {
  console.log('✗ AppBar pattern not found');
  // Debug: find appBar
  const appBarIdx = content.indexOf('appBar: AppBar(');
  if (appBarIdx >= 0) {
    console.log('  Found appBar at index', appBarIdx);
    console.log('  Context:', content.substring(appBarIdx, appBarIdx + 100));
  }
}

// 3. Wrap ListView in Column+Expanded
const listViewRegex = /child: ListView\(\r?\n                  padding: const EdgeInsets\.fromLTRB\(14, 14, 14, 32\),\r?\n                  children: \[/;
if (listViewRegex.test(content)) {
  content = content.replace(listViewRegex, `child: Column(
                  children: [
                    Expanded(
                      child: ListView(
                        padding: const EdgeInsets.fromLTRB(
                          16,
                          12,
                          16,
                          0,
                        ),
                        children: [`);
  console.log('✓ Wrapped ListView in Column+Expanded');
} else {
  console.log('✗ ListView pattern not found');
  const lvIdx = content.indexOf('child: ListView(');
  if (lvIdx >= 0) {
    console.log('  Found ListView at index', lvIdx);
    console.log('  Context:', content.substring(lvIdx, lvIdx + 150));
  }
}

// 4. Fix closing structure
// The original closing is at the END of the build method, BEFORE the closing of the class
// Find: ], \n                ), \n              ), \n            ); \n          } \n        },
// But we need to find the EXACT pattern in the file

// First, find the position of the closing pattern
const closingPattern = /                    \],\r?\n                \),\r?\n              \),\r?\n            \);\r?\n          \}\r?\n        \},/;
if (closingPattern.test(content)) {
  content = content.replace(closingPattern, `\r\n                    const SizedBox(height: 80),\r\n                  ]),\r\n                ),\r\n              ]),\r\n            ]),\r\n          ),\r\n        ),\r\n      );\r\n    }\r\n  }`);
  console.log('✓ Fixed closing structure');
} else {
  console.log('✗ Closing pattern not found');
  // Debug: find the closing area
  const lines = content.split('\r\n');
  // Find the build method closing
  for (let i = 0; i < lines.length; i++) {
    if (lines[i].includes(']);') && lines[i].search(/\S/) < 10) {
      console.log('  Found build method close at line', i + 1);
      for (let j = i - 6; j <= i + 2; j++) {
        if (j >= 0 && j < lines.length) {
          const spaces = lines[j].search(/\S/);
          console.log(`    Line ${j + 1}: ${spaces} spaces: ${lines[j].substring(0, 80)}`);
        }
      }
      break;
    }
  }
}

// 5-13. Update InfoRow usages with vertical: true

function replaceInfoRow(content, label, valueExpr, isCompact = false) {
  if (isCompact) {
    // Compact form: InfoRow(label: 'Label', value: expr)
    const regex = new RegExp(`InfoRow\\(label: '${label}', value: ${valueExpr}\\)`);
    if (regex.test(content)) {
      content = content.replace(regex, `InfoRow(\n                            label: '${label}',\n                            value: ${valueExpr},\n                            vertical: true,\n                          )`);
      return { success: true, message: `✓ Updated ${label} InfoRow (compact)` };
    } else {
      // Try with optional whitespace
      const regex2 = new RegExp(`InfoRow\\(\\s*label:\\s*'${label}',\\s*value:\\s*${valueExpr}\\)`);
      if (regex2.test(content)) {
        content = content.replace(regex2, `InfoRow(\n                            label: '${label}',\n                            value: ${valueExpr},\n                            vertical: true,\n                          )`);
        return { success: true, message: `✓ Updated ${label} InfoRow (compact, alt)` };
      }
      return { success: false, message: `✗ ${label} InfoRow (compact) not found` };
    }
  } else {
    // Expanded form: InfoRow(\n                          label: 'Label',\n                          value: expr,\n                        )
    const regex = new RegExp(`InfoRow\\(\\r?\\n\\s+label:\\s*'${label}',\\r?\\n\\s+value:\\s*${valueExpr},\\r?\\n\\s+\\)`);
    if (regex.test(content)) {
      content = content.replace(regex, `InfoRow(\r\n                            label: '${label}',\r\n                            value: ${valueExpr},\r\n                            vertical: true,\r\n                          )`);
      return { success: true, message: `✓ Updated ${label} InfoRow (expanded)` };
    } else {
      // Try with more specific indentation
      const regex2 = new RegExp(`InfoRow\\(\\r?\\n\\s{10,}label:\\s*'${label}',\\r?\\n\\s{10,}value:\\s*${valueExpr},\\r?\\n\\s{10,}\\)`);
      if (regex2.test(content)) {
        content = content.replace(regex2, `InfoRow(\r\n                            label: '${label}',\r\n                            value: ${valueExpr},\r\n                            vertical: true,\r\n                          )`);
        return { success: true, message: `✓ Updated ${label} InfoRow (expanded, alt)` };
      }
      return { success: false, message: `✗ ${label} InfoRow (expanded) not found` };
    }
  }
}

// Schedule & venue section
const facilityResult = replaceInfoRow(content, 'Facility', 'reservation\\.facility');
if (facilityResult.success) {
  content = facilityResult.newContent || content;
  console.log(facilityResult.message);
} else {
  console.log(facilityResult.message + ' - trying manual replacement');
  const fRegex = /InfoRow\(\r?\n\s+label:\s*'Facility',\r?\n\s+value:\s*reservation\.facility,\r?\n\s+\)/;
  if (fRegex.test(content)) {
    content = content.replace(fRegex, `InfoRow(
                            label: 'Facility',
                            value: reservation.facility,
                            vertical: true,
                          )`);
    console.log('✓ Updated Facility InfoRow (manual)');
  } else {
    console.log('✗ Facility InfoRow not found');
  }
}

const orgResult = replaceInfoRow(content, 'Organization', 'reservation\\.organization');
if (orgResult.success) {
  content = orgResult.newContent || content;
  console.log(orgResult.message);
} else {
  console.log(orgResult.message);
  const oRegex = /InfoRow\(\r?\n\s+label:\s*'Organization',\r?\n\s+value:\s*reservation\.organization,\r?\n\s+\)/;
  if (oRegex.test(content)) {
    content = content.replace(oRegex, `InfoRow(
                            label: 'Organization',
                            value: reservation.organization,
                            vertical: true,
                          )`);
    console.log('✓ Updated Organization InfoRow (manual)');
  } else {
    console.log('✗ Organization InfoRow not found');
  }
}

// Event details section
const eventResult = replaceInfoRow(content, 'Event', 'reservation\\.eventName', true);
if (eventResult.success) {
  content = eventResult.newContent || content;
  console.log(eventResult.message);
} else {
  console.log(eventResult.message);
  const eRegex = /InfoRow\(label:\s*'Event',\s*value:\s*reservation\.eventName\)/;
  if (eRegex.test(content)) {
    content = content.replace(eRegex, `InfoRow(
                            label: 'Event',
                            value: reservation.eventName,
                            vertical: true,
                          )`);
    console.log('✓ Updated Event InfoRow (manual)');
  } else {
    console.log('✗ Event InfoRow not found');
  }
}

const purposeResult = replaceInfoRow(content, 'Purpose', 'reservation\\.purpose', true);
if (purposeResult.success) {
  content = purposeResult.newContent || content;
  console.log(purposeResult.message);
} else {
  console.log(purposeResult.message);
  const pRegex = /InfoRow\(label:\s*'Purpose',\s*value:\s*reservation\.purpose\)/;
  if (pRegex.test(content)) {
    content = content.replace(pRegex, `InfoRow(
                            label: 'Purpose',
                            value: reservation.purpose,
                            vertical: true,
                          )`);
    console.log('✓ Updated Purpose InfoRow (manual)');
  } else {
    console.log('✗ Purpose InfoRow not found');
  }
}

// Description
const descResult = replaceInfoRow(content, 'Description', 'reservation\\.description');
if (descResult.success) {
  content = descResult.newContent || content;
  console.log(descResult.message);
} else {
  console.log(descResult.message);
  const dRegex = /InfoRow\(\r?\n\s+label:\s*'Description',\r?\n\s+value:\s*reservation\.description,\r?\n\s+\)/;
  if (dRegex.test(content)) {
    content = content.replace(dRegex, `InfoRow(
                            label: 'Description',
                            value: reservation.description,
                            vertical: true,
                          )`);
    console.log('✓ Updated Description InfoRow (manual)');
  } else {
    console.log('✗ Description InfoRow not found');
  }
}

// Special requirements
const specialResult = replaceInfoRow(content, 'Special requirements', 'reservation\\.specialRequirements');
if (specialResult.success) {
  content = specialResult.newContent || content;
  console.log(specialResult.message);
} else {
  console.log(specialResult.message);
  const sRegex = /InfoRow\(\r?\n\s+label:\s*'Special requirements',\r?\n\s+value:\s*reservation\.specialRequirements,\r?\n\s+\)/;
  if (sRegex.test(content)) {
    content = content.replace(sRegex, `InfoRow(
                            label: 'Special requirements',
                            value: reservation.specialRequirements,
                            vertical: true,
                          )`);
    console.log('✓ Updated Special requirements InfoRow (manual)');
  } else {
    console.log('✗ Special requirements InfoRow not found');
  }
}

// Notes
const notesResult = replaceInfoRow(content, 'Notes', 'reservation\\.notes', true);
if (notesResult.success) {
  content = notesResult.newContent || content;
  console.log(notesResult.message);
} else {
  console.log(notesResult.message);
  const nRegex = /InfoRow\(label:\s*'Notes',\s*value:\s*reservation\.notes\)/;
  if (nRegex.test(content)) {
    content = content.replace(nRegex, `InfoRow(
                            label: 'Notes',
                            value: reservation.notes,
                            vertical: true,
                          )`);
    console.log('✓ Updated Notes InfoRow (manual)');
  } else {
    console.log('✗ Notes InfoRow not found');
  }
}

// Contact section
const contactResult = replaceInfoRow(content, 'Contact person', 'reservation\\.contactPerson');
if (contactResult.success) {
  content = contactResult.newContent || content;
  console.log(contactResult.message);
} else {
  console.log(contactResult.message);
  const cRegex = /InfoRow\(\r?\n\s+label:\s*'Contact person',\r?\n\s+value:\s*reservation\.contactPerson,\r?\n\s+\)/;
  if (cRegex.test(content)) {
    content = content.replace(cRegex, `InfoRow(
                            label: 'Contact person',
                            value: reservation.contactPerson,
                            vertical: true,
                          )`);
    console.log('✓ Updated Contact person InfoRow (manual)');
  } else {
    console.log('✗ Contact person InfoRow not found');
  }
}

const emailResult = replaceInfoRow(content, 'Email', 'reservation\\.contactEmail');
if (emailResult.success) {
  content = emailResult.newContent || content;
  console.log(emailResult.message);
} else {
  console.log(emailResult.message);
  const e2Regex = /InfoRow\(\r?\n\s+label:\s*'Email',\r?\n\s+value:\s*reservation\.contactEmail,\r?\n\s+\)/;
  if (e2Regex.test(content)) {
    content = content.replace(e2Regex, `InfoRow(
                            label: 'Email',
                            value: reservation.contactEmail,
                            vertical: true,
                          )`);
    console.log('✓ Updated Email InfoRow (manual)');
  } else {
    console.log('✗ Email InfoRow not found');
  }
}

// Write the modified file
fs.writeFileSync('lib/features/reservations/presentation/reservation_detail_page.dart', content);
console.log('\nDone! File written.');
console.log('New file length:', content.length, 'lines:', content.split('\n').length);
