/** "Item 3", or "Item 3 (Acme)" when the key names the item; the key of an item with no key setting is its position. */
export const itemLabel = (item: { index: number; key: string }, noun = 'Item') =>
  item.key === '' || item.key === String(item.index)
    ? `${noun} ${item.index + 1}`
    : `${noun} ${item.index + 1} (${item.key})`;
