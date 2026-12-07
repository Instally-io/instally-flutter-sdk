# Instally Flutter SDK

Track installs from Google Play links. This local development version requires Flutter 3.29+ and Dart 3.7+. Place the reviewed SDK checkout beside your app.

```yaml
dependencies:
  instally:
    path: ../instally-flutter-sdk
```

Run `flutter pub get`. Add `<uses-permission android:name="android.permission.INTERNET" />` inside the main Android manifest for release builds. The Play plugin compiles against Android SDK 36. Configure the SDK, start the UI, and request install tracking on each launch.

```dart
WidgetsFlutterBinding.ensureInitialized();
Instally.configure(appId: 'YOUR_APP_ID', apiKey: 'YOUR_API_KEY');
runApp(const MyApp());
Instally.trackInstall();
```

Android reads the click ID supplied by Google Play and sends it with the app ID, platform and an app-scoped request UUID. Temporary referrer or HTTP failures remain retryable. iOS returns `unsupported_platform` locally. Test real Android matches with a link to a Play internal test release.

```dart
final user = await Instally.setUserId(providerCustomerId);
final purchase = await Instally.trackPurchase(productId: productId, revenue: amount,
    currency: currency, transactionId: storeTransactionId);
```

Both methods return a DeliveryStatus. Delivered means the API acknowledged the event. Queued events persist across launches until delivery or a terminal install result. Unavailable means this install cannot link events. Rejected indicates invalid input, a full queue or storage failure. Call trackInstall on subsequent launches to retry pending events. Use the store transaction ID for safe retries across calls.
