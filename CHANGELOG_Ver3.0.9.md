# Ver3.0.9 (build 30)

- Temporary per-reader local copy for PDF/ZIP/CBZ/RAR/CBR on lightweight roots, opt-out in settings. Original metadata paths retained. Chunked copy with progress, cancellation and free-space check; 180-second opening timeout for cache mode. Lease cleanup on release and startup sweep of dedicated temporary directory.
- Per-book serialized image decode and NSCache (14 entries, 64 MiB advisory limit), rolling configurable 0/3/5/10-page prefetch for cached archives, cancellation of queued work and cache release on close. Recent pages retained opportunistically, not guaranteed. No speculative direct NAS prefetch.
- Existing charset and password handling retained. No direct ZIP offset indexing in this version. Already blocked provider I/O cannot be interrupted; cleanup occurs after it returns. No persistent copies or source changes. Build workflow unchanged. Device verification pending.
