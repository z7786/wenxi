# AsterLink ftpconnect patches

Based on pub.dev ftpconnect **2.0.10**, upstream https://github.com/salim-lachdhaf/dartFTP, MIT. Original LICENSE, README and package metadata are retained. No toolchain upgrade.

- Added streaming `transferData` with passive connections, REST offsets, completion response validation and bounded read disconnects; no full-file staging.
- Control response buffering keeps split lines and multiple responses, parses multiline terminators and bounds reply size/time. Commands reject CR/LF/NUL and credentials are not logged.
- Abort closes control and active data sockets. TLS certificates are verified; data TLS starts after the transfer preliminary response, encrypted channel negotiation must succeed, and the control upgrade verifies the original host.
- MLSD facts are separated from filenames at the first space, preserving semicolons/equals in names.

Application protocol/queue regressions: test/network_storage_test.dart. Real loopback FTP testing covers UTF-8/special filenames, full/range/suffix read, upload/rename/delete, wrong password and cancellation; machine fixtures and logs remain .local/. Explicit TLS was also tested against loopback pyftpdlib with a locally trusted fixture certificate. Dart 3.11 closes TLS without close-notify; the test server uses OpenSSL OP_IGNORE_UNEXPECTED_EOF for data-channel completion. Strict servers that require close-notify may reject uploads; real FTPS/NAS acceptance remains required. No production certificate bypass was added. The app uses the streaming API; legacy File convenience APIs are not its upload path.
