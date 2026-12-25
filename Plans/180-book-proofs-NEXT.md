# 180 · From a collection to a photographic book

**NEXT.** Select **Proof book** in [Collections](179-make-collection-NEXT.md). Start with a readable facing-page preview and a PDF that can be shared for review. Keep printer profiles, imposition and free-form page design out of the workflow.

**Built.** `collection proof` writes a PDF with one whole picture on each page: four page sizes, either orientation, a margin, captions, credits and a low-resolution list. The Collections page saves the same PDF from **Save As › PDF Proof**, and shows the pages first, singly or facing, drawn by the same code.

Pages hold one picture, a pair or a contact sheet, and pictures fit or fill their space around a point you choose.

**Left:** everything else below, such as section titles, notes chosen for print, reasoned page breaks and layout-ready folders.

## Layout

1. Offer a small set of page sizes, orientation and margin presets. Start with one image per page. Add facing pairs, edge-to-edge images, grids, captioned pages and contact sheets. Choose Fit by default. Show the crop explicitly for Fill. Make the binding edge and page turns visible. Preserve intentional blanks and give the final unpaired page a deterministic position.
2. Drag to reorder, change a spread, pin a crop or set a focal point. Apply a template to the rest without overriding pinned pages. Show changes before reflowing earlier approved pages. Flag low effective resolution at the chosen size, missing assets, cropped faces, text overflow and missing glyphs.
3. Allow optional section titles, notes selected for publication and editable credits. Reuse existing film title and elapsed whole-second clock in a compact translucent top-right label. Subtitles use the active cue, light grey italic text with a dark outline at bottom centre and no bar. Fonts are independent. Offer a separate page caption instead. Never print private notes or infer credits from a filename without review.

## Render once per approved revision

- Resolve the chosen frame at full precision. Respect [source brightness and managed replay](../DECISIONS.md) and the appropriate input for ordinary photographs. Apply the film or item treatment, then the book treatment. Avoid applying a baked look again. Place credits after both looks and final image positioning. Preserve clean unlabelled masters separately.
- Use the same resolved page geometry, crops and text layout in the viewer, PDF and CLI. Render previews at reduced resolution and check full-resolution assets before publication. Show an output proof using [147](147-automatic-colour-NEXT.md). Stream pages with a bounded memory budget.
- Offer PDF proof, labelled contact sheet, numbered full-resolution images, clean masters and a layout-ready folder. Include a manifest mapping page, slot, stable placement ID, filename, crop, dimensions and treatment revision. Retain exact replay information privately. External packages omit local paths, dialogue and private notes unless explicitly selected.
- Stage and validate each output set before replacing a completed edition. Show which pages changed after a revision. Permit cancellation, resumption and regeneration without altering approved earlier files. Expose the same choices through `collection proof` and `collection export`. Layout and credit choices are undoable and recordable.

## Acceptance

Use portrait, landscape and letterboxed material, odd page counts, long titles, multilingual subtitles and one missing original. Reopen the PDF with an independent reader. Compare page order, geometry, text wrapping, colour and crops with the spread proof. Match each clean image to its source selection before labels. Test a frame with two active text tracks, a silent frame, one changed LUT, an interrupted job and an output collision. A replacement cannot silently substitute a proxy, publish private notes or overwrite a previously approved edition.
