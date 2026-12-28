// ignore_for_file: avoid_web_libraries_in_flutter, deprecated_member_use
import 'dart:convert';
import 'dart:html' as html;
import 'dart:math';
import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'config.dart';

const _kAccess = 'mybooks_access_token';
const _kRefresh = 'mybooks_refresh_token';
const _kExpires = 'mybooks_expires_at';
const _kTokenEndpoint = 'mybooks_token_endpoint';

String _base64UrlNoPad(List<int> bytes) =>
    base64UrlEncode(bytes).replaceAll('=', '');

String _randomString(int byteLength) {
  final rng = Random.secure();
  final bytes = List<int>.generate(byteLength, (_) => rng.nextInt(256));
  return _base64UrlNoPad(bytes);
}

String _redirectUri() => '${Uri.base.origin}/';

String? getSavedWebToken() => html.window.localStorage[_kAccess];

bool isWebTokenExpiringSoon() {
  final raw = html.window.localStorage[_kExpires];
  if (raw == null) return false;
  final expiresAt = int.tryParse(raw);
  if (expiresAt == null) return false;
  return DateTime.now().millisecondsSinceEpoch >= (expiresAt - 60000);
}

void clearWebToken() {
  html.window.localStorage.remove(_kAccess);
  html.window.localStorage.remove(_kRefresh);
  html.window.localStorage.remove(_kExpires);
}

void _saveTokenPayload(Map<String, dynamic> decoded) {
  final access = decoded['access_token'] as String?;
  final refresh = decoded['refresh_token'] as String?;
  final expiresIn = decoded['expires_in'] as int?;

  if (access != null && access.isNotEmpty) {
    html.window.localStorage[_kAccess] = access;
  }
  if (refresh != null && refresh.isNotEmpty) {
    html.window.localStorage[_kRefresh] = refresh;
  }
  if (expiresIn != null) {
    final expiresAt = DateTime.now().millisecondsSinceEpoch + (expiresIn * 1000);
    html.window.localStorage[_kExpires] = expiresAt.toString();
  }
}

Future<String> _getTokenEndpoint() async {
  final cached = html.window.localStorage[_kTokenEndpoint];
  if (cached != null && cached.isNotEmpty) return cached;
  final discRes = await http.get(Uri.parse(AppConfig.authDiscoveryUrl));
  if (discRes.statusCode != 200) {
    throw Exception('OIDC discovery failed (${discRes.statusCode})');
  }
  final disc = jsonDecode(discRes.body) as Map<String, dynamic>;
  final endpoint = disc['token_endpoint'] as String;
  html.window.localStorage[_kTokenEndpoint] = endpoint;
  return endpoint;
}

Future<void> startWebLogin() async {
  final discRes = await http.get(Uri.parse(AppConfig.authDiscoveryUrl));
  if (discRes.statusCode != 200) {
    throw Exception('OIDC discovery failed (${discRes.statusCode})');
  }
  final disc = jsonDecode(discRes.body) as Map<String, dynamic>;
  final authEndpoint = disc['authorization_endpoint'] as String;
  final tokenEndpoint = disc['token_endpoint'] as String;

  final verifier = _randomString(48);
  final challenge = _base64UrlNoPad(sha256.convert(utf8.encode(verifier)).bytes);
  final state = _randomString(24);

  html.window.sessionStorage['oidc_verifier'] = verifier;
  html.window.sessionStorage['oidc_state'] = state;
  html.window.localStorage[_kTokenEndpoint] = tokenEndpoint;

  final uri = Uri.parse(authEndpoint).replace(queryParameters: {
    'client_id': AppConfig.authClientId,
    'redirect_uri': _redirectUri(),
    'response_type': 'code',
    'scope': AppConfig.scopes.join(' '),
    'code_challenge': challenge,
    'code_challenge_method': 'S256',
    'state': state,
  });

  html.window.location.assign(uri.toString());
}

Future<String?> completeWebLoginIfPresent() async {
  final params = Uri.base.queryParameters;
  final code = params['code'];
  final state = params['state'];
  if (code == null || code.isEmpty) return null;

  final savedState = html.window.sessionStorage['oidc_state'];
  final verifier = html.window.sessionStorage['oidc_verifier'];

  html.window.history.replaceState(null, '', '/');

  if (savedState == null || state != savedState || verifier == null) {
    throw Exception('Invalid OIDC state. Please try signing in again.');
  }

  final tokenEndpoint = await _getTokenEndpoint();
  final res = await http.post(
    Uri.parse(tokenEndpoint),
    headers: {'Content-Type': 'application/x-www-form-urlencoded'},
    body: {
      'grant_type': 'authorization_code',
      'client_id': AppConfig.authClientId,
      'code': code,
      'redirect_uri': _redirectUri(),
      'code_verifier': verifier,
    },
  );

  html.window.sessionStorage.remove('oidc_verifier');
  html.window.sessionStorage.remove('oidc_state');

  if (res.statusCode != 200) {
    throw Exception('Token exchange failed (${res.statusCode}): ${res.body}');
  }

  final decoded = jsonDecode(res.body) as Map<String, dynamic>;
  _saveTokenPayload(decoded);
  return decoded['access_token'] as String?;
}

Future<String?> refreshWebToken() async {
  final refresh = html.window.localStorage[_kRefresh];
  if (refresh == null || refresh.isEmpty) return null;

  final tokenEndpoint = await _getTokenEndpoint();
  final res = await http.post(
    Uri.parse(tokenEndpoint),
    headers: {'Content-Type': 'application/x-www-form-urlencoded'},
    body: {
      'grant_type': 'refresh_token',
      'client_id': AppConfig.authClientId,
      'refresh_token': refresh,
    },
  );

  if (res.statusCode != 200) {
    clearWebToken();
    return null;
  }

  final decoded = jsonDecode(res.body) as Map<String, dynamic>;
  _saveTokenPayload(decoded);
  return decoded['access_token'] as String?;
}
