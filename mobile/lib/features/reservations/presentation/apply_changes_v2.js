const fs = require('fs');

// Read the original file
let content = fs.readFileSync('lib/features/reservations/presentation/reservation_detail_page.dart', 'utf8');
const lines = content.split('\n');

console.log('Processing', lines.length, 'lines...');

// Track state
let inListViewChildren = false;
let listViewChildrenStartLine = -1;
let listViewChildrenEndLine = -1;
let removedDartIo = false;
let addedBackButton = false;
let wrappedListView = false;

const newLines = [];
let i = 0;

while (i < lines.length) {
  const line = lines[i];
  const trimmed = line.trim();
  const indent = line.search(/\S/);
  
  // 1. Remove dart:io import
  if (!removedDartIo && /^import 'dart:io';?\r?$/.test(line)) {
    removedDartIo = true;
    // Skip this line AND the next empty line
    i++;
    if (i < lines.length && lines[i].trim() === '') {
      i++;
    }
    console.log('✓ Removed dart:io import');
    continue;
  }
  
  // 2. Add back button to AppBar
  if (!addedBackButton && /appBar: AppBar\(/.test(line)) {
    const nextLine = lines[i + 1];
    if (/^\s*title: Text\(/.test(nextLine)) {
      newLines.push(line);
      newLines.push('        leading: const BackButton(),');
      addedBackButton = true;
      i++;
      console.log('✓ Added back button to AppBar');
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
        newLines.push('                  children: [');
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
        wrappedListView = true;
        i += 3; // Skip the original 3 lines
        console.log('✓ Wrapped ListView in Column+Expanded');
        continue;
      }
    }
  }
  
  // 4. Handle ListView children items
  if (inListViewChildren) {
    // Check if we've reached the closing of ListView children
    if (/^\s*\],/.test(line) && indent === 18) {
      // This is the original ListView children close at 18 spaces
      // We need to add the proper closing for the new structure
      
      // First, close the ListView children with ] at 26 spaces
      newLines.push('                          ],');
      // Close ListView with ) at 24 spaces
      newLines.push('                        ),');
      // Close Expanded with ) at 22 spaces
      newLines.push('                      ),');
      // Add bottom spacer at 22 spaces
      newLines.push('                      const SizedBox(height: 80),');
      // Close Column children with ] at 20 spaces
      newLines.push('                    ]');
      // Close Column with ) at 18 spaces
      newLines.push('                  )');
      // Close RefreshIndicator will be handled by the original closing
      
      inListViewChildren = false;
      listViewChildrenEndLine = i;
      console.log('✓ Fixed ListView children closing at line', i + 1);
      i++;
      continue;
    }
    
    // Re-indent ListView children items from 20 spaces to 26 spaces
    if (indent >= 18 && indent <= 24) {
      // This is a ListView children item - re-indent to 26 spaces
      const content = line.trim();
      newLines.push('                          ' + content); // 26 spaces
      i++;
      continue;
    }
  }
  
  // 5. Keep the original line
  newLines.push(line);
  i++;
}

// If we never found the ListView children close, we need to handle it
if (inListViewChildren) {
  console.log('⚠ Warning: ListView children never closed, adding closing...');
  newLines.push('                          ],');
  newLines.push('                        ),');
  newLines.push('                      ),');
  newLines.push('                      const SizedBox(height: 80),');
  newLines.push('                    ]');
  newLines.push('                  )');
  inListViewChildren = false;
}

// 6. Now fix the remaining closing structure
// The original file has closing brackets after the ListView children
// We need to remove the original closing and add the correct one

// Find the original closing structure (after the ListView children)
// It should be: ], \n                ), \n              ), \n            ); \n          } \n        },
// We need to replace this with the correct closing for the new structure

// Find the Scaffold closing (should be ); at 4 spaces)
let scaffoldCloseIdx = -1;
for (let i = newLines.length - 1; i >= 0; i--) {
  if (newLines[i].trim() === ');' && newLines[i].search(/\S/) === 4) {
    scaffoldCloseIdx = i;
    break;
  }
}

if (scaffoldCloseIdx >= 0) {
  console.log('Found Scaffold closing at index', scaffoldCloseIdx);
  // The original closing structure is just before scaffoldCloseIdx
  // We need to remove the extra closings and keep only the Scaffold closing
  
  // Remove lines from scaffoldCloseIdx - 5 to scaffoldCloseIdx - 1
  // These are: ], ), ), }, },
  // We want to keep only: ), }, }
  
  const linesToRemove = 5;
  if (scaffoldCloseIdx - linesToRemove >= 0) {
    // Check if these lines match the original closing pattern
    const pattern = [
      newLines[scaffoldCloseIdx - 5], // ],
      newLines[scaffoldCloseIdx - 4], // ),
      newLines[scaffoldCloseIdx - 3], // ),
      newLines[scaffoldCloseIdx - 2], // },
      newLines[scaffoldCloseIdx - 1], // },
    ];
    
    // Only remove if they match the pattern (declining indentation)
    const indents = pattern.map(l => l.search(/\S/));
    if (indents[0] > indents[1] && indents[1] > indents[2] && indents[2] > indents[3] && indents[3] > indents[4]) {
      console.log('Removing original closing structure...');
      newLines.splice(scaffoldCloseIdx - 5, linesToRemove);
    }
  }
}

// Write the modified file
const output = newLines.join('\n');
fs.writeFileSync('lib/features/reservations/presentation/reservation_detail_page.dart', output);
console.log('\nDone! Changes applied.');
console.log('Original lines:', lines.length);
console.log('New lines:', newLines.length);
console.log('Removed dart:io:', removedDartIo);
console.log('Added back button:', addedBackButton);
console.log('Wrapped ListView:', wrappedListView);
