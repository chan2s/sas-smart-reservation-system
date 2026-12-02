const fs = require('fs');

// Read the original file
let lines = fs.readFileSync('lib/features/reservations/presentation/reservation_detail_page.dart', 'utf8').split('\n');
const originalLineCount = lines.length;

console.log('Processing', originalLineCount, 'lines...');

// Track state
let inBuildMethod = false;
let inListViewChildren = false;
let listViewChildrenStartLine = -1;
let listViewChildrenIndent = 0;
let removedDartIo = false;
let addedBackButton = false;
let wrappedListView = false;
let fixedClosing = false;

const newLines = [];
let i = 0;

while (i < lines.length) {
  const line = lines[i];
  const trimmed = line.trim();
  const indent = line.search(/\S/);
  
  // 1. Remove dart:io import
  if (!removedDartIo && /^import 'dart:io';?\r?$/.test(line)) {
    removedDartIo = true;
    // Skip this line and the empty line after it
    i++;
    if (i < lines.length && lines[i].trim() === '') {
      i++;
    }
    console.log(`✓ Line ${i}: Removed dart:io import`);
    continue;
  }
  
  // 2. Add back button to AppBar
  if (!addedBackButton && /appBar: AppBar\(/.test(line)) {
    const nextLine = lines[i + 1];
    if (/^\s*title: Text\(/.test(nextLine)) {
      // Add leading: const BackButton() after AppBar(
      newLines.push(line);
      newLines.push('        leading: const BackButton(),');
      addedBackButton = true;
      i++;
      console.log(`✓ Lines ${i}-${i+1}: Added back button to AppBar`);
      continue;
    }
  }
  
  // 3. Wrap ListView in Column+Expanded
  if (!wrappedListView && /child: ListView\(/.test(line)) {
    const nextLine = lines[i + 1];
    if (/padding: const EdgeInsets\.fromLTRB\(14, 14, 14, 32\)/.test(nextLine)) {
      const nextNextLine = lines[i + 2];
      if (/children: \[/.test(nextNextLine)) {
        // Replace with Column+Expanded wrapper
        newLines.push(line.replace('child: ListView(', 'child: Column('));
        newLines.push(nextLine.replace('padding: const EdgeInsets.fromLTRB(14, 14, 14, 32),', 'children: ['));
        newLines.push('                    Expanded(');
        newLines.push('                      child: ListView(');
        newLines.push('                        padding: const EdgeInsets.fromLTRB(');
        newLines.push('                          16,');
        newLines.push('                          12,');
        newLines.push('                          16,');
        newLines.push('                          0,');
        newLines.push('                        ),');
        newLines.push('                        children: [');
        inListViewChildren = true;
        listViewChildrenStartLine = newLines.length;
        listViewChildrenIndent = 26; // Items should be at 26 spaces
        wrappedListView = true;
        i += 3; // Skip the next 2 lines (padding line and children line)
        console.log(`✓ Lines ${i-2}-${i}: Wrapped ListView in Column+Expanded`);
        continue;
      }
    }
  }
  
  // 4. Handle ListView children items - re-indent them
  if (inListViewChildren) {
    // Check if we've reached the closing of ListView children
    if (/^\s*\],/.test(line) && indent === 20) {
      // This is the original ListView children close at 20 spaces
      // Replace with proper closing at 24 spaces + SizedBox + Column/Expanded closings
      newLines.push('                        ],'); // ListView children close at 24 spaces
      newLines.push('                      ),'); // ListView close at 22 spaces
      newLines.push('                    ],'); // Wait, this is wrong. Expanded has no children array, it's a single child
      // Actually, Expanded has `child: ListView(...)`, so we close Expanded with )
      // Let me fix this
      newLines.pop(); // Remove the wrong line
      newLines.push('                      ),'); // ListView close at 22 spaces
      newLines.push('                    )'); // Expanded close at 20 spaces
      newLines.push('                    const SizedBox(height: 80),'); // Bottom spacer at 20 spaces
      newLines.push('                  ]'); // Column children close at 18 spaces
      newLines.push('                )'); // Column close at 16 spaces
      inListViewChildren = false;
      fixedClosing = true;
      console.log(`✓ Line ${i+1}: Fixed closing structure`);
      i++;
      continue;
    }
    
    // Re-indent ListView children items from 20/22 spaces to 26 spaces
    if (indent >= 18 && indent <= 24) {
      // This is a ListView children item - re-indent to 26 spaces
      const content = line.trim();
      newLines.push('                          ' + content); // 26 spaces
      i++;
      continue;
    }
  }
  
  // 5. Update InfoRow usages
  // Check for InfoRow with specific labels
  if (/InfoRow\(/.test(line)) {
    // Collect the full InfoRow call (may span multiple lines)
    let infoRowLines = [line];
    let j = i + 1;
    let parenCount = (line.match(/\(/g) || []).length - (line.match(/\)/g) || []).length;
    let hasVertical = false;
    
    while (j < lines.length && parenCount > 0) {
      infoRowLines.push(lines[j]);
      parenCount += (lines[j].match(/\(/g) || []).length - (lines[j].match(/\)/g) || []).length;
      j++;
    }
    
    const fullInfoRow = infoRowLines.join('');
    
    // Check if it's one of the labels we want to make vertical
    const labelsToMakeVertical = [
      { label: 'Facility', value: 'reservation.facility' },
      { label: 'Organization', value: 'reservation.organization' },
      { label: 'Event', value: 'reservation.eventName', compact: true },
      { label: 'Purpose', value: 'reservation.purpose', compact: true },
      { label: 'Description', value: 'reservation.description' },
      { label: 'Special requirements', value: 'reservation.specialRequirements' },
      { label: 'Notes', value: 'reservation.notes', compact: true },
      { label: 'Contact person', value: 'reservation.contactPerson' },
      { label: 'Email', value: 'reservation.contactEmail' },
    ];
    
    for (const { label, value, compact } of labelsToMakeVertical) {
      const regex = new RegExp(`InfoRow\\s*\\(\\s*label:\\s*'${label}'\\s*,\\s*value:\\s*${value.replace(/\\./g, '\\.')}`);
      if (regex.test(fullInfoRow) && !fullInfoRow.includes('vertical: true')) {
        // This InfoRow needs vertical: true
        if (compact) {
          // Compact form: InfoRow(label: 'Label', value: expr)
          // Replace with expanded form
          const compactRegex = new RegExp(`InfoRow\\s*\\(\\s*label:\\s*'${label}'\\s*,\\s*value:\\s*${value.replace(/\\./g, '\\.')}`);
          if (compactRegex.test(fullInfoRow)) {
            // Find the indentation of the InfoRow line
            const infoRowIndent = infoRowLines[0].search(/\S/);
            newLines.push(
              ' '.repeat(infoRowIndent) + 'InfoRow('
            );
            newLines.push(
              ' '.repeat(infoRowIndent + 2) + `label: '${label}',`
            );
            newLines.push(
              ' '.repeat(infoRowIndent + 2) + `value: ${value},`
            );
            newLines.push(
              ' '.repeat(infoRowIndent + 2) + 'vertical: true,'
            );
            newLines.push(
              ' '.repeat(infoRowIndent) + ')'
            );
            i = j - 1; // Skip the original lines
            console.log(`✓ InfoRow for '${label}' made vertical`);
            break;
          }
        } else {
          // Expanded form: InfoRow(\n  label: 'Label',\n  value: expr,\n)
          // Add vertical: true before the closing )
          const expandedRegex = new RegExp(`InfoRow\\s*\\(\\s*\\n\\s*label:\\s*'${label}'\\s*,\\s*\\n\\s*value:\\s*${value.replace(/\\./g, '\\.')}`);
          if (expandedRegex.test(fullInfoRow)) {
            // Find the closing ) line
            const closingLineIdx = infoRowLines.findIndex(l => /^\s*\)/.test(l));
            if (closingLineIdx >= 0) {
              // Insert vertical: true before the closing )
              const indent = infoRowLines[0].search(/\S/);
              for (let k = 0; k < infoRowLines.length; k++) {
                if (k < closingLineIdx) {
                  newLines.push(infoRowLines[k]);
                } else if (k === closingLineIdx) {
                  // Before the closing ), add vertical: true
                  newLines.push(
                    ' '.repeat(indent + 2) + 'vertical: true,'
                  );
                  newLines.push(infoRowLines[k]);
                } else {
                  newLines.push(infoRowLines[k]);
                }
              }
              i = j - 1;
              console.log(`✓ InfoRow for '${label}' made vertical`);
              break;
            }
          }
        }
      }
    }
    
    if (i < j) {
      // We modified this InfoRow, skip the original lines
      i = j - 1;
    } else {
      // Keep the original line
      newLines.push(line);
    }
  } else {
    // Not an InfoRow, keep the line
    newLines.push(line);
  }
  
  i++;
}

// If we never found the ListView children close, we need to add it at the end
if (inListViewChildren) {
  console.log('✗ Warning: ListView children never closed, adding closing...');
  newLines.push('                        ],');
  newLines.push('                      ),');
  newLines.push('                    )');
  newLines.push('                    const SizedBox(height: 80),');
  newLines.push('                  ]');
  newLines.push('                )');
  inListViewChildren = false;
}

// Write the modified file
const output = newLines.join('\n');
fs.writeFileSync('lib/features/reservations/presentation/reservation_detail_page.dart', output);
console.log('\nDone! Changes applied.');
console.log('Original lines:', originalLineCount);
console.log('New lines:', newLines.length);
console.log('Removed dart:io:', removedDartIo);
console.log('Added back button:', addedBackButton);
console.log('Wrapped ListView:', wrappedListView);
console.log('Fixed closing:', fixedClosing);
