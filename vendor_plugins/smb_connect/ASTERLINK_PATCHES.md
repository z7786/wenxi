# AsterLink smb_connect patches

Based on pub.dev smb_connect **0.0.9**, upstream https://github.com/vadia/smb_connect, Apache-2.0. LICENSE, README and upstream metadata remain included. Pure Dart SMB 2.0/2.1 avoids changing the Flutter toolchain; pointycastle constraint follows the project's existing 4.0.0 dependency.

- Authentication accepts custom port, requires SMB2 unless SMB1 explicitly requested by a library caller (the app never requests it), bounds connect/response times, closes failed connections.
- Transport uses the actual port, destroys sockets and fails waiters on close, drains responses received before registration, serializes decode and reports socket/decode failures. Requests are not automatically replayed after timeout.
- Verify signatures over full wire length including response padding; correct SESSION_SETUP security buffer padding direction. Signature verification stays enabled.
- CREATE / optional SET_INFO / CLOSE run sequentially with the actual handle. Failed CREATE never issues CLOSE; failed SET_INFO still closes without masking the primary error.
- Stream reads allocate per-result buffers, return only actual bytes, reject premature EOF and close handles in finally. Async stream writes propagate errors and reject zero progress. Socket writes no longer hide errors in async void.

Persistent regressions: test/network_vendor_test.dart (signature padding/tampering and handle lifecycle), test/network_storage_test.dart (account isolation, range relay, queue backup/restore, cancel/failure).

Local Impacket SMB2 protocol fixture verified login, read/write, >1 MiB transfer, full/range/suffix read, rename/delete, wrong password and cancellation. Windows Python fixture required test-only fixes for file-handle sharing on rename and handle release on disconnect; those are not production client changes. Different NAS, Windows shared folders, Android and Apple devices require separate acceptance. SMB3-only/encryption-required servers are unsupported.
