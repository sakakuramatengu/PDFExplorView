# Ver3.0 (initial build)
- ZIP/CBZ, unencrypted RAR/CBR, JPEG/PNG/WebP and direct-image folders.
- Image pages decoded on demand without permanent extraction; archive pages may require sequential reads.
- ZIP password entry and optional Keychain storage; encrypted RAR/CBR not supported by libarchive. Encryption compatibility and device behavior require testing.
- Existing PDF reader retained. Folder book history uses relative path; folder statistics and next-volume discovery need further validation.
- libarchive v3.8.1 built for iOS arm64; build workflow changed only for dependency.
