## 2.0.0-dev.0 (local)
- Match Google Play click IDs only. Skip individual install matching on iOS.
- Bound Play and API waits and persist the request ID for retries.
- Queue purchase and customer-ID reports and return their delivery status.

## 1.0.1

- Added `Instally.resetForTesting()` for development attribution tests.
- Clarified development-build testing guidance.

## 1.0.0

- Initial release
- Install attribution tracking
- Purchase tracking
- User ID linking
- SharedPreferences caching (runs once per install)
