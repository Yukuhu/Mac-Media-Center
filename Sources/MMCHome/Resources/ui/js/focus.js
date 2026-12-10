/**
 * The focus engine (design §10, §9.4). The screen is rows of items, `[{id, items: [itemId, …]}, …]`, none empty. Up
 * and down move between rows, left and right within one; a move past an edge does nothing (no wrap-around). Each row
 * remembers its last focused item, and moving into a row focuses that item again (its first item the first time).
 *
 * A focus is a frozen `{row, item, rowIndex, itemIndex, remembered}`. Every function returns a new focus; `move`
 * returns null when the move does nothing.
 */

/** The focus at the start: the first item of the top row. Keeps what the rows remember. */
export function startFocus(rows, remembered = {}) {
  return rows.length ? at(rows, 0, 0, remembered) : null;
}

/** The focus on `item`, wherever it is in the rows, keeping what the other rows remember; null if no row has it. */
export function focusAt(rows, item, remembered = {}) {
  const r = rows.findIndex((row) => row.items.includes(item));
  return r >= 0 ? at(rows, r, rows[r].items.indexOf(item), remembered) : null;
}

/** The focus after `direction` (`up`, `down`, `left`, `right`), or null if there is nothing that way. */
export function move(focus, rows, direction) {
  const here = focus && locate(focus, rows);
  if (!here) return null;
  const [r, i] = here;
  switch (direction) {
    case 'left':
      return i > 0 ? at(rows, r, i - 1, focus.remembered) : null;
    case 'right':
      return i < rows[r].items.length - 1 ? at(rows, r, i + 1, focus.remembered) : null;
    case 'up':
      return r > 0 ? enter(rows, r - 1, focus.remembered) : null;
    case 'down':
      return r < rows.length - 1 ? enter(rows, r + 1, focus.remembered) : null;
    default:
      return null;
  }
}

/**
 * The focus once the rows have changed. Focus stays on its item wherever that is now. Only if the item is gone does it
 * move: to the item at the same place in its row, else into the row that took its row's place (the one below), else
 * the last row. With no focus yet, the start.
 */
export function reconcile(focus, rows) {
  if (!rows.length) return null;
  if (!focus) return startFocus(rows);
  const here = locate(focus, rows);
  if (here) {
    const [r, i] = here;
    return r === focus.rowIndex && i === focus.itemIndex ? focus : at(rows, r, i, focus.remembered);
  }
  const r = rows.findIndex((row) => row.id === focus.row);
  if (r >= 0) return at(rows, r, Math.min(focus.itemIndex, rows[r].items.length - 1), focus.remembered);
  return enter(rows, Math.min(focus.rowIndex, rows.length - 1), focus.remembered);
}

function enter(rows, r, remembered) {
  const i = rows[r].items.indexOf(remembered[rows[r].id]);
  return at(rows, r, i >= 0 ? i : 0, remembered);
}

function locate(focus, rows) {
  const r = rows.findIndex((row) => row.id === focus.row);
  const i = r >= 0 ? rows[r].items.indexOf(focus.item) : -1;
  return i >= 0 ? [r, i] : null;
}

function at(rows, rowIndex, itemIndex, remembered) {
  const row = rows[rowIndex];
  const item = row.items[itemIndex];
  return Object.freeze({
    row: row.id,
    item,
    rowIndex,
    itemIndex,
    remembered: Object.freeze({ ...remembered, [row.id]: item }),
  });
}
