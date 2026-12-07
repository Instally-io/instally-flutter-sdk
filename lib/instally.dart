import 'dart:async';
import 'dart:convert';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:http/http.dart' as http;
import 'package:play_install_referrer/play_install_referrer.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';

class AttributionResult {
  final bool matched;
  final String? attributionId;
  final double confidence;
  final String method;
  final String? clickId;

  AttributionResult({
    required this.matched,
    this.attributionId,
    required this.confidence,
    required this.method,
    this.clickId,
  });

  AttributionResult._unmatched(this.method)
    : matched = false,
      attributionId = null,
      confidence = 0,
      clickId = null;
}

enum DeliveryStatus { delivered, queued, unavailable, rejected }

class Instally {
  static _Client? _client;
  static String _apiBase =
      'https://us-central1-instally-5f6fd.cloudfunctions.net/api';
  static http.Client? _httpClient;
  static Map<String, dynamic> Function()? _deviceInfoOverride;
  static Future<String?> Function()? _installReferrerOverride;

  static void configure({required String appId, required String apiKey}) {
    if (_client?.appId == appId && _client?.apiKey == apiKey) return;
    _client = _Client(appId, apiKey);
  }

  static void setAPIBase(String url) => _apiBase = url;
  @visibleForTesting
  static void setHttpClient(http.Client? client) => _httpClient = client;
  @visibleForTesting
  static void setDeviceInfoOverride(
    Map<String, dynamic> Function()? resolver,
  ) => _deviceInfoOverride = resolver;
  @visibleForTesting
  static void setInstallReferrerOverride(
    Future<String?> Function()? resolver,
  ) => _installReferrerOverride = resolver;
  @visibleForTesting
  static void reset() {
    _client = null;
    _apiBase = 'https://us-central1-instally-5f6fd.cloudfunctions.net/api';
    _httpClient = null;
    _deviceInfoOverride = null;
    _installReferrerOverride = null;
  }

  static _Client get _configured =>
      _client ?? (throw StateError('Call Instally.configure() first'));
  static bool get isAttributed => _client?.result?.matched ?? false;
  static String? get attributionId => _client?.result?.attributionId;

  static Future<void> resetForTesting() async {
    final client = _client;
    if (client != null) await client.serialize(client.reset);
    final prefs = await SharedPreferences.getInstance();
    for (final key in prefs.getKeys()) {
      if ((client == null && key.startsWith('instally.play.v1.')) ||
          const {
            'instally_tracked',
            'instally_matched',
            'instally_attribution_id',
          }.contains(key)) {
        await prefs.remove(key);
      }
    }
  }

  static Future<AttributionResult> trackInstall() async {
    final client = _configured;
    return client.serialize(client.install);
  }

  static Future<DeliveryStatus> trackPurchase({
    required String productId,
    required double revenue,
    String currency = 'USD',
    String? transactionId,
  }) async {
    if (productId.isEmpty || !revenue.isFinite || revenue < 0)
      return DeliveryStatus.rejected;
    return _send('/v1/purchases', {
      'product_id': productId,
      'revenue': revenue,
      'currency': currency,
      'transaction_id':
          transactionId?.isNotEmpty == true
              ? transactionId
              : 'local-${const Uuid().v4()}',
    });
  }

  static Future<DeliveryStatus> setUserId(String userId) async {
    if (userId.trim().isEmpty) return DeliveryStatus.rejected;
    return _send('/v1/user-id', {'user_id': userId});
  }

  static Future<DeliveryStatus> _send(
    String endpoint,
    Map<String, dynamic> fields,
  ) async {
    final client = _configured;
    try {
      return await client.serialize(() => client.enqueue(endpoint, fields));
    } catch (_) {
      return DeliveryStatus.rejected;
    }
  }
}

class _InvalidEvent implements Exception {}

class _Client {
  final String appId;
  final String apiKey;
  AttributionResult? result;
  static Future<void> _tail = Future.value();
  _Client(this.appId, this.apiKey);

  bool get android =>
      (Instally._deviceInfoOverride?.call()['platform'] ??
          Platform.operatingSystem) ==
      'android';
  String key(String name) => 'instally.play.v1.$appId.$name';

  Future<T> serialize<T>(Future<T> Function() work) {
    final next = _tail.then((_) => work());
    _tail = next.then<void>((_) {}, onError: (Object _) {});
    return next;
  }

  Future<void> reset() async {
    final prefs = await SharedPreferences.getInstance();
    for (final name in ['install', 'queue', 'request']) {
      await prefs.remove(key(name));
    }
    result = null;
  }

  Future<Map<String, dynamic>> post(
    String path,
    Map<String, dynamic> fields,
  ) async {
    final client = Instally._httpClient ?? http.Client();
    try {
      final response = await client
          .post(
            Uri.parse('${Instally._apiBase}$path'),
            headers: {
              'Content-Type': 'application/json',
              'X-App-ID': appId,
              'X-API-Key': apiKey,
            },
            body: jsonEncode({'app_id': appId, ...fields}),
          )
          .timeout(const Duration(seconds: 10));
      if ([400, 422].contains(response.statusCode)) throw _InvalidEvent();
      if (response.statusCode < 200 || response.statusCode >= 300)
        throw StateError('HTTP ${response.statusCode}');
      return jsonDecode(response.body) as Map<String, dynamic>;
    } finally {
      if (Instally._httpClient == null) client.close();
    }
  }

  AttributionResult? cached(SharedPreferences prefs) {
    final raw = prefs.getString(key('install'));
    if (raw == null) return null;
    final json = jsonDecode(raw);
    return AttributionResult(
      matched: json['matched'],
      attributionId: json['attribution_id'],
      clickId: json['click_id'],
      confidence: json['matched'] ? 1 : 0,
      method: 'cached',
    );
  }

  Future<Map<String, dynamic>?> pendingRequest(SharedPreferences prefs) async {
    final pending = prefs.getString(key('request'));
    if (pending != null) return jsonDecode(pending) as Map<String, dynamic>;
    final referrer = await (Instally._installReferrerOverride?.call() ??
            PlayInstallReferrer.installReferrer.then((r) => r.installReferrer))
        .timeout(const Duration(seconds: 3));
    final raw = referrer ?? '';
    final params = raw.contains('=') ? raw : Uri.decodeQueryComponent(raw);
    final ids = <String>[];
    for (final field in params.split('&')) {
      final index = field.indexOf('=');
      if (index < 0) continue;
      final name = Uri.decodeQueryComponent(field.substring(0, index));
      if (name == 'in_click_id' || name == 'instally_click_id') {
        ids.add(Uri.decodeQueryComponent(field.substring(index + 1)));
      }
    }
    final click = ids.length == 1 ? ids.single : null;
    if (click == null || !RegExp(r'^[a-zA-Z0-9_-]{1,128}$').hasMatch(click))
      return null;
    final request = {
      'in_click_id': click,
      'install_request_id': const Uuid().v4(),
    };
    if (!await prefs.setString(key('request'), jsonEncode(request)))
      throw StateError('Storage failure');
    return request;
  }

  Future<AttributionResult> install() async {
    if (!android) return AttributionResult._unmatched('unsupported_platform');
    try {
      final prefs = await SharedPreferences.getInstance();
      final saved = cached(prefs);
      if (saved != null) {
        result = saved;
        await flush(prefs, saved);
        return saved;
      }
      final request = await pendingRequest(prefs);
      var outcome = AttributionResult._unmatched('no_referrer');
      if (request != null) {
        final click = request['in_click_id'] as String;
        final json = await post('/v1/attribution', {
          'platform': 'android',
          ...request,
        });
        final id = json['attribution_id'];
        if (json['matched'] == true &&
            json['method'] == 'referrer' &&
            json['click_id'] == click &&
            id is String &&
            id.isNotEmpty) {
          outcome = AttributionResult(
            matched: true,
            attributionId: id,
            clickId: click,
            confidence: 1,
            method: 'referrer',
          );
        } else if (json['matched'] == false &&
            json.containsKey('attribution_id') &&
            id == null &&
            json['method'] == 'no_match' &&
            json.containsKey('click_id') &&
            json['click_id'] == null) {
          outcome = AttributionResult._unmatched(json['method']);
        } else {
          return AttributionResult._unmatched('invalid_response');
        }
      }
      if (!await prefs.setString(
        key('install'),
        jsonEncode({
          'matched': outcome.matched,
          'attribution_id': outcome.attributionId,
          'click_id': outcome.clickId,
        }),
      ))
        throw StateError('Storage failure');
      result = outcome;
      await flush(prefs, outcome);
      return outcome;
    } catch (_) {
      return AttributionResult._unmatched('deferred');
    }
  }

  Future<DeliveryStatus> enqueue(
    String endpoint,
    Map<String, dynamic> fields,
  ) async {
    if (!android) return DeliveryStatus.unavailable;
    final prefs = await SharedPreferences.getInstance();
    final saved = cached(prefs);
    if (saved != null && !saved.matched) return DeliveryStatus.unavailable;
    var events = prefs.getStringList(key('queue')) ?? [];
    final event = jsonEncode({'endpoint': endpoint, 'fields': fields});
    if (!events.contains(event)) {
      if (events.length >= 100 && saved != null) {
        await flush(prefs, saved);
        events = prefs.getStringList(key('queue')) ?? [];
      }
      if (events.length >= 100) return DeliveryStatus.rejected;
      if (!await prefs.setStringList(key('queue'), [...events, event]))
        return DeliveryStatus.rejected;
    }
    return saved == null ? DeliveryStatus.queued : flush(prefs, saved, event);
  }

  Future<DeliveryStatus> flush(
    SharedPreferences prefs,
    AttributionResult install, [
    String? target,
  ]) async {
    if (!install.matched) {
      await prefs.remove(key('queue'));
      return DeliveryStatus.unavailable;
    }
    final events = prefs.getStringList(key('queue')) ?? [];
    for (final encoded in events.take(3).toList()) {
      final event = jsonDecode(encoded);
      try {
        final json = await post(event['endpoint'], {
          ...event['fields'],
          'attribution_id': install.attributionId,
        });
        if (json['status'] == 'ignored') throw _InvalidEvent();
        final accepted =
            event['endpoint'] == '/v1/user-id'
                ? json['success'] == true
                : ['ok', 'duplicate'].contains(json['status']);
        if (!accepted) break;
      } on _InvalidEvent {
        events.removeAt(0);
        if (!await prefs.setStringList(key('queue'), events)) break;
        if (encoded == target) return DeliveryStatus.rejected;
        continue;
      } catch (_) {
        break;
      }
      events.removeAt(0);
      if (!await prefs.setStringList(key('queue'), events)) break;
      if (encoded == target) return DeliveryStatus.delivered;
    }
    return DeliveryStatus.queued;
  }
}
