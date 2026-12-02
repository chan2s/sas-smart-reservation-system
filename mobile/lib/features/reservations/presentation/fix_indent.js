const fs = require('fs');

let content = fs.readFileSync('lib/features/reservations/presentation/reservation_detail_page.dart', 'utf8');
const lines = content.split('\n');

// Find the ListView children opening and closing
let listViewChildrenStart = -1;
let listViewChildrenEnd = -1;

for (let i = 0; i < lines.length; i++) {
  const line = lines[i];
  const trimmed = line.trim();
  const indent = line.search(/\S/);
  
  // Find `children: [` at 24 spaces that is inside a ListView
  if (listViewChildrenStart < 0 && trimmed === 'children: [' && indent === 24) {
    // Look backward to see if this is inside a ListView
    let j = i - 1;
    let foundListView = false;
    while (j >= 0 && j > i - 10) {
      if (lines[j].includes('child: ListView(') || lines[j].includes('ListView(')) {
        foundListView = true;
        break;
      }
      j--;
    }
    if (foundListView) {
      listViewChildrenStart = i;
      console.log('Found ListView children opening at line', i + 1);
      continue;
    }
  }
  
  // Find the ListView children closing: `],` at 18 spaces
  if (listViewChildrenStart >= 0 && listViewChildrenEnd < 0 && trimmed === '],' && indent === 18) {
    listViewChildrenEnd = i;
    console.log('Found ListView children closing at line', i + 1);
    break;
  }
}

if (listViewChildrenStart >= 0 && listViewChildrenEnd >= 0) {
  console.log('ListView children span:', listViewChildrenEnd - listViewChildrenStart + 1, 'lines');
  
  // Add 6 spaces to all lines in the ListView children block
  for (let i = listViewChildrenStart; i <= listViewChildrenEnd; i++) {
    const line = lines[i];
    const indent = line.search(/\S/);
    if (indent >= 0) {
      lines[i] = '      ' + line; // Add 6 spaces
    }
  }
  
  console.log('Added 6 spaces to', listViewChildrenEnd - listViewChildrenStart + 1, 'lines');
} else {
  console.log('Could not find ListView children block');
  console.log('listViewChildrenStart:', listViewChildrenStart);
  console.log('listViewChildrenEnd:', listViewChildrenEnd);
}

// Write the modified file
fs.writeFileSync('lib/features/reservations/presentation/reservation_detail_page.dart', lines.join('\n'));
console.log('Done');
