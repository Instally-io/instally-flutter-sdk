import 'dart:async';
import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:instally/instally.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  final sent = <http.Request>[];
  String? raw;
  final replies = <http.Response>[];
  http.Response reply(Map<String, dynamic> json) =>
      http.Response(jsonEncode(json), 200);
  http.Response match() => reply({
    'matched': true,
    'click_id': 'abc',
    'method': 'referrer',
    'attribution_id': 'install',
  });
  void configure() {
    Instally.configure(appId: 'app', apiKey: 'key');
    Instally.setDeviceInfoOverride(() => {'platform': 'android'});
    Instally.setInstallReferrerOverride(() async => raw);
    Instally.setHttpClient(
      MockClient((request) async {
        sent.add(request);
        if (replies.isEmpty) throw Exception('offline');
        return replies.removeAt(0);
      }),
    );
  }

  setUp(() {
    Instally.reset();
    SharedPreferences.setMockInitialValues({
      'instally_attribution_id': 'legacy',
    });
    sent.clear();
    replies.clear();
    raw = 'utm_source=private&in_click_id=abc';
    configure();
  });
  test('iOS skips install and associated events despite old cache', () async {
    Instally.setDeviceInfoOverride(() => {'platform': 'ios'});
    expect((await Instally.trackInstall()).method, 'unsupported_platform');
    expect(await Instally.setUserId('u'), DeliveryStatus.unavailable);
    expect(sent, isEmpty);
  });
  test(
    'timeout remains retryable, successful organic result is final',
    () async {
      Instally.setInstallReferrerOverride(() => Completer<String?>().future);
      expect((await Instally.trackInstall()).method, 'deferred');
      raw = 'utm_source=organic';
      configure();
      expect((await Instally.trackInstall()).method, 'no_referrer');
      expect((await Instally.trackInstall()).method, 'cached');
      expect(await Instally.setUserId('u'), DeliveryStatus.unavailable);
      expect(sent, isEmpty);
    },
  );
  test(
    'validates Play method, reuses request ID and sends minimal fields',
    () async {
      raw = 'in_click_id%3Dabc%26utm_source%3Dprivate';
      expect((await Instally.trackInstall()).method, 'deferred');
      replies.add(
        reply({
          'matched': true,
          'attribution_id': 'bad',
          'click_id': 'abc',
          'method': 'fingerprint',
        }),
      );
      expect((await Instally.trackInstall()).method, 'invalid_response');
      replies.add(match());
      expect((await Instally.trackInstall()).matched, isTrue);
      final id = jsonDecode(sent.first.body)['install_request_id'];
      expect(id, isA<String>());
      for (final request in sent) {
        expect(jsonDecode(request.body), {
          'app_id': 'app',
          'platform': 'android',
          'in_click_id': 'abc',
          'install_request_id': id,
        });
        expect(request.headers['X-App-ID'], 'app');
      }
    },
  );
  test(
    'persists and retries purchase and user association across restart',
    () async {
      expect(
        await Future.wait([
          Instally.trackPurchase(
            productId: 'p',
            revenue: 4,
            transactionId: 'txn',
          ),
          Instally.setUserId('u'),
        ]),
        [DeliveryStatus.queued, DeliveryStatus.queued],
      );
      replies.add(match());
      await Instally.trackInstall();
      Instally.reset();
      configure();
      replies.addAll([
        reply({'status': 'duplicate'}),
        reply({'success': true}),
      ]);
      expect((await Instally.trackInstall()).method, 'cached');
      expect(sent.map((r) => r.url.pathSegments.last), [
        'attribution',
        'purchases',
        'purchases',
        'user-id',
      ]);
      expect(sent[1].body, sent[2].body);
      await Instally.trackInstall();
      expect(sent.length, 4);
    },
  );
  test(
    'returns visible delivery outcomes and continues after invalid event',
    () async {
      replies.add(match());
      await Instally.trackInstall();
      replies.add(http.Response('{}', 400));
      expect(await Instally.setUserId('bad'), DeliveryStatus.rejected);
      replies.add(reply({'success': true}));
      expect(await Instally.setUserId('ok'), DeliveryStatus.delivered);
      replies.add(reply({}));
      expect(
        await Instally.trackPurchase(productId: 'p', revenue: 0),
        DeliveryStatus.queued,
      );
    },
  );
  test('ambiguous Play referrers are never sent', () async {
    raw = 'in_click_id=abc&instally_click_id=def';
    expect((await Instally.trackInstall()).method, 'no_referrer');
    expect(sent, isEmpty);
  });
}
