const fs = require('fs');

let content = fs.readFileSync('lib/features/reservations/presentation/reservation_detail_page.dart', 'utf8');
let lines = content.split('\n');

console.log('Processing', lines.length, 'lines...');

// First, let's understand the current state
// Find the ListView children opening and closing
let listViewChildrenStart = -1;
let listViewChildrenEnd = -1;

for (let i = 0; i < lines.length; i++) {
  const trimmed = lines[i].trim();
  const indent = lines[i].search(/\S/);
  
  // Find `children: [` at 30 spaces that is inside a ListView
  if (listViewChildrenStart < 0 && trimmed === 'children: [' && indent === 30) {
    let j = i - 1;
    let foundListView = false;
    while (j >= 0 && j > i - 10) {
      if (lines[j].includes('child: ListView(')) {
        foundListView = true;
        break;
      }
      j--;
    }
    if (foundListView) {
      listViewChildrenStart = i;
      console.log('Found ListView children opening at line', i + 1, 'indent:', indent);
      continue;
    }
  }
  
  // Find the closing `],` at 24 spaces
  if (listViewChildrenStart >= 0 && listViewChildrenEnd < 0 && trimmed === '],' && indent === 24) {
    listViewChildrenEnd = i;
    console.log('Found ListView children closing at line', i + 1, 'indent:', indent);
    break;
  }
}

if (listViewChildrenStart < 0 || listViewChildrenEnd < 0) {
  console.log('ERROR: Could not find ListView children block');
  console.log('listViewChildrenStart:', listViewChildrenStart);
  console.log('listViewChildrenEnd:', listViewChildrenEnd);
  process.exit(1);
}

// Remove 6 spaces from line 464 (ListView children opening) - it was over-indented
lines[listViewChildrenStart] = lines[listViewChildrenStart].substring(6);

// Remove 6 spaces from line 988 (ListView children closing) - it was over-indented
lines[listViewChildrenEnd] = lines[listViewChildrenEnd].substring(6);

console.log('Fixed over-indentation of', listViewChildrenEnd - listViewChildrenStart + 1, 'lines');

// Now fix the closing structure (lines after listViewChildrenEnd)
// Current closing (after over-indentation fix):
// Line 989: `),` at 16 spaces - should be at 22 spaces (ListView close)
// Line 990: `),` at 14 spaces - should be at 20 spaces (Expanded close)
// Line 991: `),` at 6 spaces - should be SizedBox + Column closings
// Line 992: `);` at 4 spaces - should be RefreshIndicator close
// Line 993: `}` at 2 spaces - should be Scaffold close
// Line 994: `}` at 0 spaces - should be build method close

// The build method ends at line 994 (class close), build method `}` at 993
// We need to replace lines 989-995 with the correct closing

// Find the actual line numbers
const closeStart = listViewChildrenEnd + 1; // Line 989
const closeEnd = listViewChildrenEnd + 6; // Line 994 (class close)

console.log('Closing lines to replace:', closeStart + 1, 'to', closeEnd + 1);

// Get the indentation of the RefreshIndicator (12 spaces)
const refreshIndicatorLine = listViewChildrenStart - 4; // Should be around line 452
const refreshIndicatorIndent = lines[refreshIndicatorLine].search(/\S/);
console.log('RefreshIndicator indent:', refreshIndicatorIndent);

// The correct closing structure
const newClosing = [
  '                      ),',                              // ListView close at 22 spaces
  '                    ),',                                // Expanded close at 20 spaces
  '                    const SizedBox(height: 80),',       // Bottom spacer at 20 spaces
  '                  ],',                                  // Column children close at 18 spaces
  '                ),',                                   // Column close at 16 spaces
  '              ),',                                     // RefreshIndicator close at 14 spaces
  '            );',                                       // Scaffold close at 12 spaces
  '          }',                                          // build method close at 10 spaces
  '        }',                                            // class close at 8 spaces... wait
];

// Wait, I need to check the actual indentation levels
// From the file:
// Line 452: : RefreshIndicator( at 12 spaces
// Line 453: onRefresh: at 16 spaces... no wait

console.log('\nChecking actual indentation:');
for (let i = 450; i <= 456; i++) {
  console.log('Line', i + 1, ':', lines[i].substring(0, 60), '- indent:', lines[i].search(/\S/));
}

// Actually, the build method is at 4 spaces (line 429: return Scaffold()
// The Scaffold closes at 4 spaces
// The RefreshIndicator closes at 8 spaces... no

// Let me check the Scaffold closing indentation
// The build method returns Scaffold at 4 spaces
// So Scaffold's closing ); should be at 4 spaces

// But the current file has ); at 4 spaces (line 992)
// And } at 2 spaces (line 993) for build method
// And } at 0 spaces (line 994) for class

// After my changes, the structure is:
// return Scaffold(           <- 4 spaces
//   appBar: ...              <- 6 spaces
//   body: ...                <- 6 spaces
//     child: RefreshIndicator( <- 8 spaces
//       onRefresh: ...       <- 10 spaces
//       child: Column(       <- 10 spaces... wait

// Let me check the actual body indentation
console.log('\nChecking body indentation:');
for (let i = 444; i <= 454; i++) {
  console.log('Line', i + 1, ':', lines[i].substring(0, 60), '- indent:', lines[i].search(/\S/));
}

// OK from the output:
// Line 445: body: SafeArea( at 6 spaces
// Line 452: : RefreshIndicator( at 12 spaces
// Line 453: onRefresh: at 16 spaces
// Line 454: child: Column( at 16 spaces

// So the structure is:
// body: SafeArea(           <- 6 spaces
//   child: ...              <- 8 spaces
//     ? ...                 <- 12 spaces (ternary)
//     : RefreshIndicator(   <- 12 spaces
//       onRefresh: ...      <- 16 spaces
//       child: Column(      <- 16 spaces
//         children: [       <- 18 spaces
//           Expanded(       <- 20 spaces
//             child: ListView( <- 22 spaces
//               children: [ <- 24 spaces... but I changed it to 30!

// Wait, the original children: [ was at 18 spaces (inside Column)
// After my changes, it should be at 24 spaces (inside ListView at 22 spaces)
// But my fix_indent script added 6 spaces, making it 30 spaces

// So the correct indentation should be:
// children: [ at 24 spaces (inside ListView at 22 spaces)
// Items at 26 spaces (24 + 2)

// But my script made children: [ at 30 spaces and items at 26 spaces
// I already removed 6 spaces from children: [ (making it 24) and closing (making it 24 - 6 = 18... wait)

// Actually, I removed 6 spaces from line 988 (closing ]). 
// Original closing was at 18 spaces, I added 6 (making it 24), then I removed 6 (making it 18 again)
// But the closing should be at 24 spaces (to match children: [ at 24 spaces)

// Hmm, I'm confusing myself. Let me just check the current state and fix it directly.

console.log('\nCurrent state after fixes:');
for (let i = listViewChildrenStart - 2; i <= listViewChildrenEnd + 10; i++) {
  if (i >= 0 && i < lines.length) {
    console.log('Line', i + 1, ':', lines[i].substring(0, 70), '- indent:', lines[i].search(/\S/));
  }
}

// Based on the output, I'll construct the correct closing
// The ListView children closing should be at 24 spaces (matching children: [)
// Then ListView close at 22 spaces, Expanded close at 20 spaces, etc.

// Replace lines closeStart to closeEnd with correct closing
const correctClosing = [
  '                      ),',                              // ListView close at 22 spaces (child: ListView at 22)
  '                    ),',                                // Expanded close at 20 spaces (Expanded at 20)
  '                    const SizedBox(height: 80),',       // Spacer at 20 spaces (inside Column children)
  '                  ]',                                   // Column children close at 18 spaces (children: [ at 18)
  '                )',                                     // Column close at 16 spaces (child: Column at 16)
  '              )',                                       // RefreshIndicator close at 14 spaces (RefreshIndicator at 12... wait)
];

// Wait, let me check RefreshIndicator indent
// Line 452: : RefreshIndicator( at 12 spaces
// So RefreshIndicator close should be at 12 spaces

// But Column is at 16 spaces (child: Column)
// And the Column's closing ) should be at 16 spaces
// RefreshIndicator is the PARENT of Column's return value
// So RefreshIndicator close should be at 12 spaces (where RefreshIndicator opened)

// Hmm, but the body: is at 6 spaces, and RefreshIndicator( is at 12 spaces
// So the structure is:
// body: SafeArea(           <- 6 spaces
//   child: ...              <- 8 spaces (SafeArea's child)
//     ... (ternary result) <- 12 spaces
//       RefreshIndicator(   <- 12 spaces
//         onRefresh: ...    <- 16 spaces
//         child: Column(    <- 16 spaces
//           children: [     <- 18 spaces

// OK so RefreshIndicator is at 12 spaces, and its closing ) should be at 12 spaces
// Column is at 16 spaces, and its closing ) should be at 16 spaces
// Expanded is at 20 spaces, and its closing ) should be at 20 spaces
// ListView is at 22 spaces, and its closing ) should be at 22 spaces
// ListView children ] should be at 24 spaces

// But wait, looking at the original file:
// Line 452: : RefreshIndicator( at 12 spaces
// Line 453: onRefresh: at 16 spaces (12 + 4)
// Line 454: child: Column( at 16 spaces (12 + 4)
// Line 455: children: [ at 18 spaces (16 + 2)
// Line 456: Expanded( at 20 spaces (18 + 2)
// Line 457: child: ListView( at 22 spaces (20 + 2)
// Line 464: children: [ at 24 spaces (22 + 2)

// So the closing should be:
// ListView children ] at 24 spaces
// ListView ) at 22 spaces
// Expanded ) at 20 spaces
// SizedBox at 20 spaces (inside Column children)
// Column children ] at 18 spaces
// Column ) at 16 spaces
// RefreshIndicator ) at 12 spaces
// Scaffold ) at 4 spaces... wait, no

// The body: is at 6 spaces, SafeArea at 8 spaces, child at 10 spaces... wait

// Let me check the actual indentation of body:
console.log('\nActual body indentation:');
for (let i = 444; i <= 448; i++) {
  console.log('Line', i + 1, ':', lines[i].substring(0, 60), '- indent:', lines[i].search(/\S/));
}

// From the earlier output:
// Line 445: body: SafeArea( at 6 spaces

// So body is at 6 spaces, and its content is at 8 spaces
// The ternary result is at 12 spaces
// RefreshIndicator( is at 12 spaces
// So RefreshIndicator close ) should be at 12 spaces

// But wait, the original file had:
// Line 992: ); at 4 spaces (Scaffold close)
// Line 993: } at 2 spaces (build method close)

// So Scaffold close is at 4 spaces, not 12 spaces!
// The build method is:
//   @override
//   Widget build(BuildContext context) {
//     ...
//     return Scaffold(
//       appBar: ...,
//       body: ...,
//     );
//   }

// So Scaffold is at 4 spaces (indented 4 from build method at 2 spaces)
// Scaffold close ); should be at 4 spaces

// RefreshIndicator is inside body: which is inside Scaffold
// body: is at 6 spaces
// RefreshIndicator( is at 12 spaces (body's content at 8, ternary at 12)
// So RefreshIndicator close ) should be at 12 spaces

// Column is inside RefreshIndicator's child:
// child: is at 16 spaces
// Column( is at 16 spaces
// So Column close ) should be at 16 spaces

// Expanded is inside Column's children:
// children: [ is at 18 spaces
// Expanded( is at 20 spaces
// So Expanded close ) should be at 20 spaces

// ListView is inside Expanded's child:
// child: ListView( is at 22 spaces
// So ListView close ) should be at 22 spaces

// ListView children [ is at 24 spaces
// So ListView children close ] should be at 24 spaces

// OK so the correct closing is:
// ] at 24 spaces (ListView children)
// ) at 22 spaces (ListView)
// ) at 20 spaces (Expanded)
// const SizedBox(height: 80), at 20 spaces (inside Column children)
// ] at 18 spaces (Column children)
// ) at 16 spaces (Column)
// ) at 12 spaces (RefreshIndicator)
// ); at 4 spaces (Scaffold)
// } at 2 spaces (build method)
// } at 0 spaces (class)

// Wait, but the original had:
// ] at 18 spaces (ListView children in original)
// ) at 16 spaces (ListView in original)
// ) at 14 spaces (RefreshIndicator in original)
// ); at 4 spaces (Scaffold)

// After my changes, ListView children moved from 18 to 24 spaces (+6)
// So ListView ) should move from 16 to 22 spaces (+6)
// And RefreshIndicator ) should move from 14 to 20 spaces (+6)
// And Column ) should be at 16 spaces (new)
// And Column children ] should be at 18 spaces (new)

// But the original closing had:
// ] at 18 spaces -> now at 24 spaces (+6)
// ) at 16 spaces -> now at 22 spaces (+6)
// ) at 14 spaces -> now at 20 spaces (+6)

// And the new closings:
// ) at 20 spaces (Expanded)
// ] at 18 spaces (Column children) -> this is the SAME as the original ListView children close!
// ) at 16 spaces (Column) -> this is the SAME as the original ListView close!
// ) at 12 spaces (RefreshIndicator) -> this is the SAME as... wait, original had ) at 14 spaces

// Hmm, I'm getting confused again. Let me just construct the closing directly based on the current file state.

// Current state:
// Line 464 (listViewChildrenStart): children: [ at 30 spaces (will be fixed to 24)
// Line 988 (listViewChildrenEnd): ] at 24 spaces (will be fixed to 18... wait, I already removed 6)

// After removing 6 spaces:
// Line 464: children: [ at 24 spaces
// Line 988: ] at 18 spaces

// But ] should be at 24 spaces (to match children: [)
// So I shouldn't have removed 6 spaces from line 988!

// Ugh, I made a mistake. Let me revert and try again.

console.log('\nERROR: My previous fix was incorrect. Need to revert and redo.');
console.log('The closing ] should be at 24 spaces (same as children: [)');
console.log('I incorrectly removed 6 spaces from the closing.');

// Let's just rewrite the entire closing section
// Find the Scaffold closing
let scaffoldCloseLine = -1;
for (let i = lines.length - 1; i >= 0; i--) {
  if (lines[i].trim() === ');' && lines[i].search(/\S/) === 4) {
    scaffoldCloseLine = i;
    break;
  }
}

if (scaffoldCloseLine < 0) {
  console.log('ERROR: Could not find Scaffold closing');
  process.exit(1);
}

console.log('Found Scaffold closing at line', scaffoldCloseLine + 1);

// The lines from listViewChildrenEnd + 1 to scaffoldCloseLine need to be replaced
const linesToReplace = scaffoldCloseLine - listViewChildrenEnd;
console.log('Lines to replace:', linesToReplace, 'from line', listViewChildrenEnd + 2, 'to', scaffoldCloseLine + 1);

// Remove the incorrect lines and add correct closing
lines.splice(listViewChildrenEnd + 1, linesToReplace);

// Add correct closing
const newLines = [
  '                      ),                              // ListView close at 22 spaces',
  '                    ),                                // Expanded close at 20 spaces',
  '                    const SizedBox(height: 80),      // Bottom spacer at 20 spaces',
  '                  ],                                  // Column children close at 18 spaces',
  '                ),                                    // Column close at 16 spaces',
  '              ),                                      // RefreshIndicator close at 12 spaces',
];

// Wait, I need to keep the original Scaffold closing ); and build method }
// Those are already in the file at scaffoldCloseLine (which I removed)

// Actually, I removed lines from listViewChildrenEnd + 1 to scaffoldCloseLine
// So I need to add the correct closing AND the Scaffold closing

// But I already have the Scaffold closing in the removed lines
// Let me just add the correct closing before the Scaffold closing

// Hmm, this is getting too complicated. Let me just revert to original and start fresh with a simpler approach.

// REVERT TO ORIGINAL
console.log('\nReverting to original...');
let originalContent = fs.readFileSync('lib/features/reservations/presentation/reservation_detail_page.dart', 'utf8');
// We'll apply changes manually using str_replace

fs.writeFileSync('lib/features/reservations/presentation/reservation_detail_page.dart', originalContent);
console.log('Reverted');
