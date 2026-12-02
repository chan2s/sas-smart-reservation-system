const fs = require('fs');

let content = fs.readFileSync('lib/features/reservations/presentation/reservation_detail_page.dart', 'utf8');
let lines = content.split('\n');

// Find the line with `const SizedBox(height: 80)`
let sizedBoxLine = -1;
for (let i = 0; i < lines.length; i++) {
  if (lines[i].includes('const SizedBox(height: 80)') && lines[i].search(/\S/) >= 18) {
    sizedBoxLine = i;
    console.log('Found SizedBox at line', i + 1, 'indent:', lines[i].search(/\S/));
    break;
  }
}

if (sizedBoxLine < 0) {
  console.log('ERROR: Could not find SizedBox');
  process.exit(1);
}

// Find the class close (should be `}` at 0 spaces, followed by class _Header)
let classCloseLine = -1;
for (let i = sizedBoxLine; i < lines.length; i++) {
  if (lines[i].trim() === '}' && lines[i].search(/\S/) === 0) {
    // Check if next non-empty line is class _Header
    let j = i + 1;
    while (j < lines.length && lines[j].trim() === '') j++;
    if (j < lines.length && lines[j].includes('class _Header')) {
      classCloseLine = i;
      console.log('Found class close at line', i + 1);
      break;
    }
  }
}

if (classCloseLine < 0) {
  console.log('ERROR: Could not find class close');
  process.exit(1);
}

// Find the Scaffold close (should be `);` at 4 spaces)
let scaffoldCloseLine = -1;
for (let i = sizedBoxLine; i <= classCloseLine; i++) {
  if (lines[i].trim() === ');' && lines[i].search(/\S/) === 4) {
    scaffoldCloseLine = i;
    console.log('Found Scaffold close at line', i + 1, 'indent:', lines[i].search(/\S/));
    break;
  }
}

if (scaffoldCloseLine < 0) {
  console.log('ERROR: Could not find Scaffold close');
  process.exit(1);
}

// Find the build method close (should be `}` at 2 spaces)
let buildMethodCloseLine = -1;
for (let i = sizedBoxLine; i < scaffoldCloseLine; i++) {
  if (lines[i].trim() === '}' && lines[i].search(/\S/) === 2) {
    buildMethodCloseLine = i;
    console.log('Found build method close at line', i + 1, 'indent:', lines[i].search(/\S/));
    break;
  }
}

if (buildMethodCloseLine < 0) {
  console.log('ERROR: Could not find build method close');
  process.exit(1);
}

// Now I know the structure. Let me check the current state around these lines
console.log('\nCurrent closing structure:');
for (let i = sizedBoxLine - 2; i <= classCloseLine + 2; i++) {
  if (i >= 0 && i < lines.length) {
    const s = lines[i].search(/\S/);
    console.log('Line', i + 1, ':', s, 'spaces:', lines[i].substring(0, 70));
  }
}

// The correct closing should be:
// Line sizedBoxLine: const SizedBox(height: 80), at 20 spaces (keep)
// Line sizedBoxLine+1: ] at 18 spaces (Column children close)
// Line sizedBoxLine+2: ) at 16 spaces (Column close)
// Line sizedBoxLine+3: ) at 12 spaces (RefreshIndicator close)
// Line sizedBoxLine+4: ); at 4 spaces (Scaffold close)
// Line sizedBoxLine+5: } at 2 spaces (build method close)
// Line sizedBoxLine+6: } at 0 spaces (class close)

// But the current file might have the closing at different lines
// Let me just replace lines sizedBoxLine+1 to classCloseLine with the correct closing

const correctClosing = [
  '                  ],                              // Column children close at 18 spaces',
  '                ),                                // Column close at 16 spaces',
  '              ),                                 // RefreshIndicator close at 12 spaces',
  '            );                                   // Scaffold close at 4 spaces',
  '          }                                      // build method close at 2 spaces',
  '        }                                        // class close at 0 spaces',
];

// Replace lines sizedBoxLine+1 to classCloseLine
const linesToRemove = classCloseLine - sizedBoxLine;
console.log('\nRemoving', linesToRemove, 'lines from', sizedBoxLine + 2, 'to', classCloseLine + 1);

lines.splice(sizedBoxLine + 1, linesToRemove, ...correctClosing);

// Write the modified file
fs.writeFileSync('lib/features/reservations/presentation/reservation_detail_page.dart', lines.join('\n'));
console.log('Done! Closing structure fixed.');
