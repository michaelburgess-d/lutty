# 151 · Pick a colour and change it

**NEXT.** Click a colour in the picture, then change its hue, saturation or brightness. Everything else stays as it was.

## 1. Pick a colour

- **Pick Colour** is in Adjustments › Colour, for the whole picture and for a local mask. A click takes the colour around it, and a drag takes the average of the patch. Another click picks it again, and Esc or Done finishes. A grey has no colour to pick, and Lutty says so.
- The colour is taken as it is before it is changed, so changing its hue never moves what is selected. What is saved is the colour, not the place, so it works on another photo and on every frame of a clip.
- Colours near it change with it, less and less with distance and across 0°. Greys and almost black tones are left alone. A local mask keeps the change to one place.
- Each colour has a swatch. Hue, Saturation and Brightness are shown, with Range and Feather under More. **Show Area** marks what changes, and so does holding Range or Feather. A picture can have eight.

## 2. Brightness curve

- The curve is in Adjustments › Light. Click to add a point, up to eight, and drag it. Delete or a double-click removes it, the arrow keys move it, and Reset makes the line straight. It never swaps two tones.
- A drag is one step that can be undone.

## 3. Everywhere else

- Preview and export draw the same pixels. Copy Edits, recipes and Automation carry the colours and the curve.
- On the command line: `picture colour list`, `add`, `set` and `remove`, and `picture curve POINTS|reset`.

## Prove it

Darken a blue sky beside blue clothing, with a mask. Shift foliage beside a grey chart. Pick a red near 0°, and look for flicker on a noisy moving subject. Compare a saved frame with the viewer and the command line.
