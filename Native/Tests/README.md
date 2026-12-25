# Host-side UnRAR bridge smoke checks

Compile the sources listed in Scripts/build-unrar.sh for the host (C++11, RARDLL, _FILE_OFFSET_BITS=64, _LARGEFILE_SOURCE), plus Native/RARBookBridge.cpp with Sources and the upstream Cunrar directory on the include path. Link each test separately with the resulting objects. The two executables expect fixtures in test/ relative to the working directory.
- RARBookBridgeSmoke.cpp: test.rar, encrypted.rar, encrypted-header.rar from Unrar.swift 0.5.4 (Tests/UnrarTests/fixture). Run this test first.
- RAR5BookBridgeSmoke.cpp: the four test_read_format_rar5_* encrypted .rar.uu fixtures from libarchive v3.8.1 (libarchive/test). UU-decode and rename to encrypted.rar, encrypted_filenames.rar, solid_encrypted.rar, solid_encrypted_filenames.rar. These replace the overlapping fixture name for the second test.
The external fixtures are not distributed in this repository. The tests verify memory extraction, expected sizes and error classification. iPhone image decoding and Keychain integration require the application/device tests.
