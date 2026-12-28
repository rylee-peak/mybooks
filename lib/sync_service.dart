import 'dart:typed_data';
import 'dart:convert';
import 'package:http/http.dart' as http;
import 'config.dart';
import 'db.dart';
import 'models.dart';

class SyncService {
  final String? Function() getAccessToken;
  final Future<String?> Function()? refreshAccessToken;

  SyncService({required this.getAccessToken, this.refreshAccessToken});

  Future<http.Response> _authed(Future<http.Response> Function() request) async {
    var res = await request();
    if (res.statusCode == 401 && refreshAccessToken != null) {
      final newToken = await refreshAccessToken!();
      if (newToken != null && newToken.isNotEmpty) {
        res = await request();
      }
    }
    return res;
  }

  Map<String, String> _headers() {
    final token = getAccessToken();
    return {
      'Content-Type': 'application/json',
      if (token != null && token.isNotEmpty) 'Authorization': 'Bearer $token',
    };
  }

  Future<dynamic> lookupBarcode(String code, {String? mediaHint}) async {
    final uri = Uri.parse('${AppConfig.apiBaseUrl}/lookup/$code').replace(
      queryParameters: {if (mediaHint != null) 'media_hint': mediaHint},
    );
    final res = await _authed(() => http.get(uri, headers: _headers()));
    if (res.statusCode == 200) {
      final body = jsonDecode(res.body) as Map<String, dynamic>;
      return body['data'];
    }
    if (res.statusCode == 404) return null;
    throw Exception('HTTP ${res.statusCode}: ${res.body}');
  }

  Future<void> queueOpenLibraryContribution(CollectionItem item) async {
    final uri = Uri.parse('${AppConfig.apiBaseUrl}/contributions/openlibrary');
    final res = await http.post(
      uri,
      headers: _headers(),
      body: jsonEncode({
        'item_id': item.id,
        'barcode': item.barcode,
        'payload': item.toApiJson(),
      }),
    );
    if (res.statusCode != 200 && res.statusCode != 201) {
      throw Exception('Contribution HTTP ${res.statusCode}: ${res.body}');
    }
  }

  Future<String?> pushSingleItem(CollectionItem item) async {
    final res = await _authed(() => http.post(
      Uri.parse('${AppConfig.apiBaseUrl}/sync/batch'),
      headers: _headers(),
      body: jsonEncode({
        'items': [item.toApiJson()]
      }),
    ));
    if (res.statusCode == 200) return null;
    return 'HTTP ${res.statusCode}: ${res.body}';
  }

  Future<List<CollectionItem>> fetchServerItems() async {
    final res = await _authed(() => http.get(
      Uri.parse('${AppConfig.apiBaseUrl}/sync/items'),
      headers: _headers(),
    ));
    if (res.statusCode == 200) {
      final decoded = jsonDecode(res.body) as Map<String, dynamic>;
      final items = (decoded['items'] as List<dynamic>? ?? []);
      return items
          .map((raw) => CollectionItem.fromApiJson(raw as Map<String, dynamic>))
          .where((i) => !i.deleted)
          .toList();
    }
    throw Exception('Fetch HTTP ${res.statusCode}: ${res.body}');
  }

  Future<int> syncNow() async {
    final token = getAccessToken();
    if (!AppConfig.devNoAuth && (token == null || token.isEmpty)) return 0;

    final dirty = await LocalDb.getDirtyItems();
    if (dirty.isNotEmpty) {
      final pushRes = await _authed(() => http.post(
        Uri.parse('${AppConfig.apiBaseUrl}/sync/batch'),
        headers: _headers(),
        body: jsonEncode({'items': dirty.map((e) => e.toApiJson()).toList()}),
      ));
      if (pushRes.statusCode == 200) {
        for (final item in dirty) {
          await LocalDb.upsertItem(CollectionItem(
            id: item.id,
            mediaType: item.mediaType,
            barcode: item.barcode,
            title: item.title,
            creator: item.creator,
            publisherOrLabel: item.publisherOrLabel,
            releaseYear: item.releaseYear,
            formatNotes: item.formatNotes,
            coverPath: item.coverPath,
            updatedAt: item.updatedAt,
            dirty: false,
            deleted: item.deleted,
          ));
        }
      } else {
        throw Exception('Push HTTP ${pushRes.statusCode}: ${pushRes.body}');
      }
    }

    final since = await LocalDb.getLastSync();
    final pullUri = Uri.parse('${AppConfig.apiBaseUrl}/sync/items').replace(
      queryParameters: {if (since != null) 'since': since},
    );
    final pullRes = await _authed(() => http.get(pullUri, headers: _headers()));
    if (pullRes.statusCode == 200) {
      final decoded = jsonDecode(pullRes.body) as Map<String, dynamic>;
      final items = (decoded['items'] as List<dynamic>? ?? []);
      for (final raw in items) {
        await LocalDb.upsertItem(
          CollectionItem.fromApiJson(raw as Map<String, dynamic>),
        );
      }
      final serverTime = decoded['server_time'] as String?;
      if (serverTime != null) {
        await LocalDb.setLastSync(serverTime);
      }
      return items.length;
    }
    throw Exception('Pull HTTP ${pullRes.statusCode}: ${pullRes.body}');
  }

  Future<String?> deleteServerItem(String id) async {
    final res = await _authed(() => http.delete(
      Uri.parse('${AppConfig.apiBaseUrl}/items/$id'),
      headers: _headers(),
    ));
    if (res.statusCode == 200) return null;
    return 'Delete HTTP ${res.statusCode}: ${res.body}';
  }

  Future<String?> uploadCover(String itemId, Uint8List bytes, String filename) async {
    final uri = Uri.parse('${AppConfig.apiBaseUrl}/items/$itemId/cover');
    final req = http.MultipartRequest('POST', uri);
    final token = getAccessToken();
    if (token != null && token.isNotEmpty) {
      req.headers['Authorization'] = 'Bearer $token';
    }
    req.files.add(http.MultipartFile.fromBytes('file', bytes, filename: filename));
    final streamed = await req.send();
    final body = await streamed.stream.bytesToString();
    if (streamed.statusCode == 200) {
      final decoded = jsonDecode(body) as Map<String, dynamic>;
      return decoded['cover_path'] as String?;
    }
    throw Exception('Cover upload HTTP ${streamed.statusCode}: $body');
  }

  Future<bool> isbnCoverExists(String isbn) async {
    try {
      final res = await http.get(
        Uri.parse('${AppConfig.apiBaseUrl}/covers/isbn/$isbn'),
      );
      return res.statusCode == 200;
    } catch (_) {
      return false;
    }
  }
}
