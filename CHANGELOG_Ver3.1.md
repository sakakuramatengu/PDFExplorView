# Ver3.1 (build 34)
- JSON backup/restore for reading metadata, favorites, roots, display preferences and scroll anchors. Versioned SHA-256 envelope; 128 MiB limit.
- Replace or merge (current data wins for identical root ID and relative path; current settings retained in merge). Pre-restore recovery snapshot in app support, exportable.
- Root relinking by existing ID for changed device/provider access. No book content or Keychain passwords included.
- Recovery snapshot is app-local and replaced on next restore. Bookmarks may require reauthorization. Root IDs from independent installations are not automatically matched. Last tab stays on Settings after restore.
- History write is atomic; UserDefaults updates are separate, not a cross-store transaction. Device testing pending. build.yml unchanged.
