# Personal Auto

Teach Auto your taste. The app calls it **Remembered Tweaks**. After Auto runs and you nudge the result, Lutty can remember the nudge for that camera and add it from then on.

## What works now

- **Remember My Tweaks** saves the difference between what Auto chose and what you left it at. It works after Auto Adjust, Enhance and Normalise Source.
- The most specific saved tweak wins: camera and kind (still or video), then input profile and kind, then all cameras.
- A chip in Styles shows when a file includes your tweaks. Click it to turn them off for that file.
- **Settings › Editing › Remembered Tweaks** lists each one, with a strength slider, Remove, and import and export as JSON.
- After the same nudge on five different files from one camera, Lutty offers once to remember it. Undone, pasted, recipe, Automation and linked-look changes don't count. The evidence stays on this Mac and holds no file names.
- Each file keeps its own copy of the values, so changing a saved tweak never alters finished edits. **Update Remembered Tweaks** brings one file, or a whole selection as one undo step, up to date.
- On the command line: `auto bias list`, `set`, `remove`, `save-from`, `update` and `clear`. `style auto`, `edit enhance` and `grade auto` include saved tweaks.

## Rules to keep

- Rendering and export read the values stored on the edit, never the preferences.
- Taking the tweaks onto the file you saved them from must not change its picture.
- Sharpness, noise reduction, definition and vignette stay out, because they depend on the picture more than on taste.

## Later

One set of tweaks can't suit every scene: warmth that suits daylight may be wrong indoors. Only if people's corrections turn out to differ by light or subject, offer a narrower version such as "Warmer for indoor portraits on this camera". Show it on several pictures first, and never add two overlapping tweaks together.
