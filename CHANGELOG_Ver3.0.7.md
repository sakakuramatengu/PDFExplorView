# BookExView Ver3.0.7 (build 28)

- Per-root optional NAS lightweight mode; defaults on for PC書籍, NAS names or SMB paths. Manual override in Settings.
- Lightweight mode suppresses folder cover and unknown image-page probes, delays file covers, serializes background asset operations, avoids negative thumbnail caching on network errors.
- Automatic relocation tracking delayed eight seconds and throttled to two minutes; no automatic full-tree recovery in lightweight mode. Explicit full tracking available in Settings. Foreground requests cancel pending tracking and asset tasks use existing cancellation.
- Larger in-memory cover cache retained across root switches, listing elapsed milliseconds shown in Settings.
- No hard cancellation of already blocked provider calls; foreground and other explicit operations can overlap. No guarantee of network detection or speed. Local default unchanged. Build workflow unchanged. Device tests pending.
