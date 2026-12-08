# xCrash local capture

Source: iqiyi/xCrash v3.1.0, commit `16dff882f9967f58e9415808456492fcf8cb20bf` (MIT plus bundled BSD/public-domain components; see the complete LICENSE).
Only the library sources are included. No network reporting is configured.

- Build with the project's NDK 28.2 and CMake 3.22, with 16 KB ELF page alignment for the library and dumper. Use ordinary warnings instead of the old compiler's `-Weverything -Werror` set.
- Add `XCrash.setRecordingEnabled` and an atomic native capture gate. When recording is disabled, the crash signal is forwarded to Android before touching log storage or invoking Java callbacks. It does not attempt to recover a crashing process.
- Application configuration disables xCrash Java/ANR capture, logcat, memory maps, descriptors, network information and other-thread dumps. Existing Java handling and Android system ANR history remain authoritative.
- Pending native reports stay private and are reduced to the signal and crashing stack on next launch. No raw tombstone is included in ordinary diagnostic exports.

Acceptance requires a release ARM64 device crash, opt-out crash, and Android 16 KB page device run; host compilation alone does not establish runtime compatibility.
