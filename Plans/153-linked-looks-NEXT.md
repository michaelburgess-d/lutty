# 153 · Change a look across a set

**NEXT.** Some of the files in a shoot share one look. Changing it on one changes it on all of them, and what was done to each file by itself stays.

## 1. Linked looks

- **Link Look** on a selection gives the files the look of the first one, or of the file on screen when it is selected, and keeps it in step from then on. **Unlink Look** takes files out as they look now. Apply and Copy Edits still make independent copies, and pasting neither brings nor removes a link.
- Linked files share the look, its strength and the style layers that cover the whole picture. Masked, painted, tracked and timed layers, Auto, Shot Match, crop and the picture adjustments belong to each file.
- A change on one file changes the others at once, as one step that can be undone. When several linked files are changed together and differ, the first one decides.
- Masking or timing a shared layer takes that file out of the link in the same step. A file that comes back with an older look also loses its link.
- The Look tab says **Linked with N others**. Style & Send says when a change reached files outside the selection.
- The links are saved with each file's edits. On the command line: `look link PATH...`, `look unlink PATH...` and `look links`.

## 2. Later

- [Books](179-make-collection-NEXT.md) use the same links for a film treatment, and put the book's own treatment after it.
- A link that follows a saved style in the library, and says what it would change before it does.

## Prove it

Link a daylight and an indoor set, with a local correction on one file. Change the overall look, and the correction stays. Take one file out, change the look again, undo, close and reopen the project.
