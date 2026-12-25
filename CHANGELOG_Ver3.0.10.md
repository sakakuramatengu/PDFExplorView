# Ver3.0.10 (build 31)

- NAS copy buffer 4 MiB. Ordinary unencrypted UTF-8 ZIP32/CBZ with stored/deflate entries: read central directory, seek directly to selected image, verify decompressed size and CRC, start full temporary copy after initial page request. Switch subsequent reads to completed local lease. Existing full-copy path retained for unsupported ZIP, CP932, encryption, PDF and RAR/CBR. No new external dependency; system zlib already linked.
- One utility copy queue; existing bounded image cache and cancellation retained. Copy failures leave direct reading available. Blocked provider calls cannot be interrupted. No next-volume prefetch or persistent cache. Device timing unverified. Build workflow unchanged.
