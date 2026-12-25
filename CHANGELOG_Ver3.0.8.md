# BookExView Ver3.0.8 (build 29)

- Scope libarchive header decoding to a UTF-8 thread locale, restoring the previous locale after synchronous I/O. No process-wide locale changes.
- ZIP/CBZ retry CP932 header charset if default scan loses regular-file names or finds no images. Preserve selected charset for page extraction, original archive header indices, natural sorting and hidden-file exclusion.
- Validate UTF-8 names and fall back to Shift-JIS for raw names. Normalize archive path separators.
- User-supplied CP932 ZIP tested locally with Linux libarchive: 338 images (27 JPG, 311 PNG), all payloads read successfully under UTF-8 locale with and without CP932 option. iOS build and device verification pending. No user archive uploaded.
- Bundle ID, data schema, NAS mode and workflow unchanged.
