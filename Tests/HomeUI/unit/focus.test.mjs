import assert from 'node:assert/strict';
import { test } from 'node:test';
import { js } from './ui.mjs';

const { focusAt, move, reconcile, startFocus } = await import(js('focus.js'));

const pairAndApps = [
  { id: 'pair', items: ['pair'] },
  { id: 'apps', items: ['app:a', 'app:b', 'app:c'] },
];
const appsOnly = [pairAndApps[1]];

function walk(rows, ...directions) {
  let focus = startFocus(rows);
  for (const direction of directions) focus = move(focus, rows, direction) ?? focus;
  return focus;
}

test('focus starts on the first item of the top row', () => {
  assert.equal(startFocus(pairAndApps).item, 'pair');
  assert.equal(startFocus(appsOnly).item, 'app:a');
  assert.equal(startFocus([]), null);
});

test('focus can be put on any item, and the other rows keep what they remember', () => {
  const rows = [
    { id: 'a', items: ['a1', 'a2'] },
    { id: 'b', items: ['b1', 'b2', 'b3'] },
  ];
  const focus = focusAt(rows, 'b3', { a: 'a2' });
  assert.deepEqual([focus.row, focus.item, focus.rowIndex, focus.itemIndex], ['b', 'b3', 1, 2]);
  assert.equal(move(focus, rows, 'up').item, 'a2');
  assert.equal(focusAt(rows, 'c1'), null);
});

test('left and right move within a row and stop at its ends', () => {
  const rows = appsOnly;
  let focus = startFocus(rows);
  assert.equal(move(focus, rows, 'left'), null);
  focus = move(focus, rows, 'right');
  assert.equal(focus.item, 'app:b');
  focus = move(move(focus, rows, 'right'), rows, 'left');
  assert.equal(focus.item, 'app:b');
  focus = move(focus, rows, 'right');
  assert.equal(focus.item, 'app:c');
  // No wrap-around.
  assert.equal(move(focus, rows, 'right'), null);
});

test('up and down move between rows and stop at the top and bottom', () => {
  let focus = startFocus(pairAndApps);
  assert.equal(move(focus, pairAndApps, 'up'), null);
  focus = move(focus, pairAndApps, 'down');
  assert.deepEqual([focus.row, focus.item], ['apps', 'app:a']);
  assert.equal(move(focus, pairAndApps, 'down'), null);
  assert.equal(move(focus, appsOnly, 'up'), null);
});

test('a row focuses again the item it had last', () => {
  const focus = walk(pairAndApps, 'down', 'right', 'right', 'up');
  assert.equal(focus.item, 'pair');
  assert.equal(move(focus, pairAndApps, 'down').item, 'app:c');
});

test('anything but a direction moves nothing', () => {
  const focus = startFocus(appsOnly);
  for (const command of ['ok', 'back', 'home', 'menu', undefined]) assert.equal(move(focus, appsOnly, command), null);
  assert.equal(move(null, appsOnly, 'right'), null);
});

test('a focus is frozen, and moving makes a new one', () => {
  const focus = startFocus(appsOnly);
  assert.ok(Object.isFrozen(focus));
  assert.ok(Object.isFrozen(focus.remembered));
  assert.throws(() => {
    'use strict';
    focus.item = 'app:c';
  });
  assert.notEqual(move(focus, appsOnly, 'right'), focus);
});

test('focus stays on its item when rows come and go around it', () => {
  // Paired: the pair row goes; focus on an app stays on that app.
  const onB = walk(pairAndApps, 'down', 'right');
  const afterPairing = reconcile(onB, appsOnly);
  assert.deepEqual([afterPairing.row, afterPairing.item, afterPairing.rowIndex], ['apps', 'app:b', 0]);
  // Unpaired: the pair row comes back above; focus does not jump to it.
  const afterUnpairing = reconcile(afterPairing, pairAndApps);
  assert.deepEqual([afterUnpairing.item, afterUnpairing.rowIndex], ['app:b', 1]);
  // Nothing changed: the same focus.
  assert.equal(reconcile(afterUnpairing, pairAndApps), afterUnpairing);
});

test('focus stays on its item when two rows swap', () => {
  const rows = [
    { id: 'resume', items: ['r1', 'r2'] },
    { id: 'live', items: ['l1', 'l2', 'l3'] },
    { id: 'apps', items: ['app:a', 'app:b'] },
  ];
  const onL2 = walk(rows, 'down', 'right');
  assert.deepEqual([onL2.row, onL2.item, onL2.rowIndex, onL2.itemIndex], ['live', 'l2', 1, 1]);
  const swapped = [rows[1], rows[0], rows[2]];
  const after = reconcile(onL2, swapped);
  assert.deepEqual([after.row, after.item, after.rowIndex, after.itemIndex], ['live', 'l2', 0, 1]);
  // The moves go from where it is now: up from the top row is nothing, down is the row that was above.
  assert.equal(move(after, swapped, 'up'), null);
  assert.equal(move(after, swapped, 'down').row, 'resume');
});

test('focus stays on its item when the tiles of its row reorder', () => {
  const rows = [{ id: 'resume', items: ['r1', 'r2', 'r3'] }, appsOnly[0]];
  const onR2 = walk(rows, 'right');
  const reordered = [{ id: 'resume', items: ['r3', 'r1', 'r2'] }, appsOnly[0]];
  const after = reconcile(onR2, reordered);
  assert.deepEqual([after.row, after.item, after.rowIndex, after.itemIndex], ['resume', 'r2', 0, 2]);
  // The moves go from where it is now: nothing to the right of the row's last tile.
  assert.equal(move(after, reordered, 'right'), null);
  assert.equal(move(after, reordered, 'left').item, 'r1');
  // Both at once: the rows swap and the tiles reorder.
  const both = [appsOnly[0], { id: 'resume', items: ['r2', 'r3', 'r1'] }];
  const moved = reconcile(onR2, both);
  assert.deepEqual([moved.row, moved.item, moved.rowIndex, moved.itemIndex], ['resume', 'r2', 1, 0]);
});

test('focus moves only when its item is gone', () => {
  // The focused app's tile goes: the item now at its place in the row.
  const onB = walk(appsOnly, 'right');
  const withoutB = [{ id: 'apps', items: ['app:a', 'app:c'] }];
  assert.equal(reconcile(onB, withoutB).item, 'app:c');
  const onC = walk(appsOnly, 'right', 'right');
  assert.equal(reconcile(onC, withoutB).item, 'app:c');
  const onlyA = [{ id: 'apps', items: ['app:a'] }];
  assert.equal(reconcile(onC, onlyA).item, 'app:a');
  // The focused row goes (pairing while on the pair card): the row that took its place, at its remembered item.
  const backOnPair = walk(pairAndApps, 'down', 'right', 'up');
  assert.equal(reconcile(backOnPair, appsOnly).item, 'app:b');
  // Before the first state there is no focus; then the start.
  assert.equal(reconcile(null, pairAndApps).item, 'pair');
  assert.equal(reconcile(backOnPair, []), null);
});
