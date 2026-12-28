import 'dart:io';
import 'package:flutter/foundation.dart';
import 'dart:async';
import 'dart:typed_data';
import 'dart:html' as html;
import 'package:flutter/material.dart';
import 'package:flutter_appauth/flutter_appauth.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:google_mlkit_text_recognition/google_mlkit_text_recognition.dart';
import 'package:image_picker/image_picker.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:uuid/uuid.dart';
import 'config.dart';
import 'db.dart';
import 'models.dart';
import 'add_screen.dart';
import 'sync_service.dart';
import 'web_auth_stub.dart' if (dart.library.html) 'web_auth_web.dart' as web_auth;

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const MyBooksApp());
}

class MyBooksApp extends StatelessWidget {
  const MyBooksApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: AppConfig.appName,
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF3949AB), brightness: Brightness.light),
        useMaterial3: true,
        cardTheme: CardThemeData(
          elevation: 0,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        ),
      ),
      darkTheme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF7986CB), brightness: Brightness.dark),
        useMaterial3: true,
      ),
      home: const LibraryHomePage(),
    );
  }
}

class LibraryHomePage extends StatefulWidget {
  const LibraryHomePage({super.key});

  @override
  State<LibraryHomePage> createState() => _LibraryHomePageState();
}

class _LibraryHomePageState extends State<LibraryHomePage> {
  final _storage = const FlutterSecureStorage();
  final _appAuth = const FlutterAppAuth();
  final _searchCtrl = TextEditingController();
  final _usbScannerCtrl = TextEditingController();
  final _usbFocus = FocusNode();

  String? _accessToken;
  List<CollectionItem> _items = [];
  bool _syncing = false;
  int _navIndex = 0;
  late final SyncService _syncService;

  bool get _isMobile => !kIsWeb && (Platform.isAndroid || Platform.isIOS);

  @override
  void initState() {
    super.initState();
    _syncService = SyncService(getAccessToken: () => _accessToken, refreshAccessToken: _refreshToken);
    _init();
  }

  void _showMsg(String msg, {bool isError = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(msg),
        backgroundColor: isError ? Colors.red.shade700 : Colors.green.shade700,
        duration: Duration(seconds: isError ? 4 : 2),
      ),
    );
  }

  String? _coverUrlFor(CollectionItem item) {
    if (item.coverPath != null && item.coverPath!.isNotEmpty) {
      final p = item.coverPath!;
      if (p.startsWith('http://') || p.startsWith('https://')) return p;
      if (p.startsWith('/covers/')) return '${AppConfig.apiBaseUrl}$p';
      if (!p.contains('/')) return '${AppConfig.apiBaseUrl}/covers/$p';
    }
    if (item.mediaType == 'book' && item.barcode != null && item.barcode!.isNotEmpty) {
      return '${AppConfig.apiBaseUrl}/covers/isbn/${item.barcode}';
    }
    return null;
  }

  Future<String?> _refreshToken() async {
    try {
      if (kIsWeb) {
        final refreshed = await web_auth.refreshWebToken();
        if (mounted) setState(() => _accessToken = refreshed);
        return refreshed;
      }
      final refreshToken = await _storage.read(key: 'refresh_token');
      if (refreshToken == null || refreshToken.isEmpty) return null;

      final result = await _appAuth.token(
        TokenRequest(
          AppConfig.authClientId,
          AppConfig.mobileRedirectUri,
          discoveryUrl: AppConfig.authDiscoveryUrl,
          refreshToken: refreshToken,
          scopes: AppConfig.scopes,
        ),
      );
      if (result.accessToken != null) {
        _accessToken = result.accessToken;
        await _storage.write(key: 'access_token', value: _accessToken);
        if (result.refreshToken != null) {
          await _storage.write(key: 'refresh_token', value: result.refreshToken);
        }
        if (result.accessTokenExpirationDateTime != null) {
          await _storage.write(
            key: 'expires_at',
            value: result.accessTokenExpirationDateTime!.millisecondsSinceEpoch.toString(),
          );
        }
        if (mounted) setState(() {});
        return _accessToken;
      }
    } catch (_) {
      // Fall through to clear invalid tokens
    }
    _accessToken = null;
    if (kIsWeb) {
      web_auth.clearWebToken();
    } else {
      await _storage.delete(key: 'access_token');
                    await _storage.delete(key: 'refresh_token');
                    await _storage.delete(key: 'expires_at');
      await _storage.delete(key: 'refresh_token');
      await _storage.delete(key: 'expires_at');
    }
    if (mounted) setState(() {});
    return null;
  }

  Future<void> _init() async {
    if (kIsWeb) {
      try {
        final callbackToken = await web_auth.completeWebLoginIfPresent();
        _accessToken = callbackToken ?? web_auth.getSavedWebToken();
        if (_accessToken != null && web_auth.isWebTokenExpiringSoon()) {
          _accessToken = await _refreshToken();
        }
      } catch (e) {
        _showMsg('Sign-in error: $e', isError: true);
      }
      if (mounted) setState(() {});
      if (_accessToken != null) {
        await _reloadLocal();
      }
      return;
    }
    _accessToken = await _storage.read(key: 'access_token');
    final expRaw = await _storage.read(key: 'expires_at');
    final expMs = expRaw != null ? int.tryParse(expRaw) : null;
    if (_accessToken != null &&
        expMs != null &&
        DateTime.now().millisecondsSinceEpoch >= (expMs - 60000)) {
      await _refreshToken();
    }
    if (mounted) setState(() {});
    await _reloadLocal();
    if (_accessToken != null || AppConfig.devNoAuth) {
      await _runSync();
    }
  }

  Future<void> _reloadLocal() async {
    try {
      if (kIsWeb) {
        final all = await _syncService.fetchServerItems();
        final q = _searchCtrl.text.trim().toLowerCase();
        final filtered = q.isEmpty
            ? all
            : all
                .where((i) =>
                    i.title.toLowerCase().contains(q) ||
                    (i.creator ?? '').toLowerCase().contains(q) ||
                    (i.barcode ?? '').toLowerCase().contains(q))
                .toList();
        if (mounted) setState(() => _items = filtered);
        return;
      }
      final rows = await LocalDb.getItems(query: _searchCtrl.text);
      if (mounted) setState(() => _items = rows);
    } catch (e) {
      _showMsg('Load failed: $e', isError: true);
    }
  }

  Future<void> _signIn() async {
    if (kIsWeb) {
      try {
        await web_auth.startWebLogin();
      } catch (e) {
        _showMsg('Sign-in failed: $e', isError: true);
      }
      return;
    }
    if (!_isMobile && !Platform.isMacOS) {
      _showMsg('Sign-in is supported on Web, iOS, Android, and macOS.');
      return;
    }
    try {
      final result = await _appAuth.authorizeAndExchangeCode(
        AuthorizationTokenRequest(
          AppConfig.authClientId,
          AppConfig.mobileRedirectUri,
          discoveryUrl: AppConfig.authDiscoveryUrl,
          scopes: AppConfig.scopes,
        ),
      );
      if (result.accessToken != null) {
        _accessToken = result.accessToken;
        if (!kIsWeb) {
          await _storage.write(key: 'access_token', value: _accessToken);
          if (result.refreshToken != null) {
            await _storage.write(key: 'refresh_token', value: result.refreshToken);
          }
          if (result.accessTokenExpirationDateTime != null) {
            await _storage.write(
              key: 'expires_at',
              value: result.accessTokenExpirationDateTime!.millisecondsSinceEpoch.toString(),
            );
          }
        }
        await _runSync();
      }
    } catch (e) {
      _showMsg('Sign-in failed: $e', isError: true);
    }
  }

  Future<void> _runSync() async {
    setState(() => _syncing = true);
    try {
      if (!kIsWeb) {
        await _syncService.syncNow();
      }
      await _reloadLocal();
      _showMsg('Synced with server');
    } catch (e) {
      _showMsg('Sync failed: $e', isError: true);
    } finally {
      if (mounted) setState(() => _syncing = false);
    }
  }

  CollectionItem? _findDuplicate(String? barcode, String title, String mediaType) {
    final cleanCode = barcode?.trim();
    for (final item in _items) {
      if (cleanCode != null && cleanCode.isNotEmpty && item.barcode?.trim() == cleanCode) {
        return item;
      }
      if (cleanCode == null || cleanCode.isEmpty) {
        if (item.mediaType == mediaType &&
            item.title.trim().toLowerCase() == title.trim().toLowerCase()) {
          return item;
        }
      }
    }
    return null;
  }

  Future<void> _handleBarcode(String code, {String? mediaHint}) async {
    final cleaned = code.trim();
    if (cleaned.isEmpty) return;

    final existing = _findDuplicate(cleaned, '', '');
    if (existing != null) {
      _showMsg('Already in your library: "${existing.title}"', isError: true);
      await _openDetails(existing);
      return;
    }

    Map<String, dynamic>? meta;
    try {
      final res = await _syncService.lookupBarcode(cleaned, mediaHint: mediaHint);
      if (res is Map<String, dynamic>) meta = res;
    } catch (e) {
      _showMsg('Lookup failed: $e', isError: true);
      meta = null;
    }

    if (!mounted) return;
    await _openEditor(
      initialBarcode: cleaned,
      initialMediaType: meta?['media_type'] as String? ??
          (cleaned.startsWith('978') || cleaned.startsWith('979') ? 'book' : 'record'),
      initialTitle: meta?['title'] as String? ?? '',
      initialCreator: meta?['creator'] as String? ?? '',
      initialPublisher: meta?['publisher_or_label'] as String? ?? '',
      initialYear: meta?['release_year'] as int?,
      notFound: meta == null,
    );
  }

  Future<void> _deleteItem(CollectionItem item) async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete Item?'),
        content: Text('Remove "${item.title}" from your library?'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Colors.red),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirm != true) return;

    try {
      final err = await _syncService.deleteServerItem(item.id);
      if (err != null) {
        _showMsg(err, isError: true);
        return;
      }
      await LocalDb.deleteItem(item.id);
      await _reloadLocal();
      _showMsg('Deleted "${item.title}"');
    } catch (e) {
      _showMsg('Delete failed: $e', isError: true);
    }
  }

  Future<void> _openDetails(CollectionItem item) async {
    final coverUrl = _coverUrlFor(item);
    await showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => Padding(
        padding: const EdgeInsets.fromLTRB(20, 20, 20, 32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (coverUrl != null)
                  ClipRRect(
                    borderRadius: BorderRadius.circular(8),
                    child: Image.network(
                      coverUrl,
                      width: 96,
                      height: 140,
                      fit: BoxFit.cover,
                      errorBuilder: (_, __, ___) => Container(
                        width: 96,
                        height: 140,
                        color: Colors.grey.shade200,
                        child: Icon(
                          item.mediaType == 'book' ? Icons.menu_book : Icons.album,
                          size: 40,
                        ),
                      ),
                    ),
                  )
                else
                  Container(
                    width: 96,
                    height: 140,
                    decoration: BoxDecoration(
                      color: Colors.grey.shade200,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Icon(
                      item.mediaType == 'book' ? Icons.menu_book : Icons.album,
                      size: 40,
                    ),
                  ),
                const SizedBox(width: 16),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(item.title, style: Theme.of(ctx).textTheme.titleLarge),
                      const SizedBox(height: 6),
                      if (item.creator != null)
                        Text('By ${item.creator!}', style: Theme.of(ctx).textTheme.bodyLarge),
                      const SizedBox(height: 8),
                      Chip(
                        label: Text(item.mediaType == 'book' ? 'Book' : 'Vinyl Record'),
                        visualDensity: VisualDensity.compact,
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 16),
            if (item.publisherOrLabel != null)
              Text('${item.mediaType == 'book' ? 'Publisher' : 'Label'}: ${item.publisherOrLabel}'),
            if (item.releaseYear != null) Text('Year: ${item.releaseYear}'),
            if (item.barcode != null) Text('Barcode / ISBN: ${item.barcode}'),
            if (item.formatNotes != null) Text('Notes: ${item.formatNotes}'),
            const SizedBox(height: 20),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                TextButton.icon(
                  style: TextButton.styleFrom(foregroundColor: Colors.red),
                  onPressed: () async {
                    Navigator.pop(ctx);
                    await _deleteItem(item);
                  },
                  icon: const Icon(Icons.delete_outline),
                  label: const Text('Delete'),
                ),
                const SizedBox(width: 8),
                FilledButton(
                  onPressed: () => Navigator.pop(ctx),
                  child: const Text('Close'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _openCameraScanner() async {
    if (!_isMobile) {
      _showMsg('Use the barcode field on desktop/web, or scan on iOS/Android.');
      return;
    }
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => Scaffold(
          appBar: AppBar(title: const Text('Scan Barcode')),
          body: MobileScanner(
            onDetect: (capture) {
              final raw = capture.barcodes.firstOrNull?.rawValue;
              if (raw != null && raw.isNotEmpty) {
                Navigator.of(context).pop();
                _handleBarcode(raw);
              }
            },
          ),
        ),
      ),
    );
  }

  Future<void> _openEditor({
    String? initialBarcode,
    String initialMediaType = 'book',
    String initialTitle = '',
    String initialCreator = '',
    String initialPublisher = '',
    int? initialYear,
    bool notFound = false,
  }) async {
    if (!mounted) return;
    _showMsg(
      notFound
          ? 'No metadata found for ${initialBarcode ?? 'item'}. Use Scan / Add to enter details.'
          : 'Use Scan / Add to edit or add items.',
    );
  }

  Widget _buildList(List<CollectionItem> list, String emptyText) {
    if (list.isEmpty) {
      return Center(child: Text(emptyText));
    }
    return ListView.builder(
      itemCount: list.length,
      itemBuilder: (_, i) {
        final item = list[i];
        final coverUrl = _coverUrlFor(item);
        return ListTile(
          onTap: () => _openDetails(item),
          leading: coverUrl != null
              ? ClipRRect(
                  borderRadius: BorderRadius.circular(4),
                  child: Image.network(
                    coverUrl,
                    width: 40,
                    height: 56,
                    fit: BoxFit.cover,
                    errorBuilder: (_, __, ___) => const Icon(Icons.menu_book),
                  ),
                )
              : Icon(item.mediaType == 'book' ? Icons.menu_book : Icons.album),
          title: Text(item.title),
          subtitle: Text([
            if (item.creator != null) item.creator!,
            if (item.barcode != null) item.barcode!,
            if (item.dirty) 'Pending sync',
          ].join(' • ')),
          trailing: IconButton(
            icon: const Icon(Icons.delete_outline),
            tooltip: 'Delete',
            onPressed: () => _deleteItem(item),
          ),
        );
      },
    );
  }

  Future<void> _handleSaveFromAddScreen(
    CollectionItem item, {
    Uint8List? coverBytes,
    String? coverFilename,
    bool autoAdded = false,
  }) async {
    String? coverWarning;
    try {
      await _syncService.pushSingleItem(item);
    } catch (e) {
      if (!mounted) return;
      _showMsg('Sync failed for ${item.title}: $e', isError: true);
      return;
    }

    if (coverBytes != null && coverBytes.isNotEmpty) {
      try {
        await _syncService.uploadCover(item.id, coverBytes, coverFilename ?? 'cover.jpg');
      } catch (e) {
        coverWarning = 'Cover upload failed: $e';
      }
    }

    await _reloadLocal();
    if (!mounted) return;
    final label = autoAdded ? 'Auto-added: ${item.title}' : 'Saved: ${item.title}';
    ScaffoldMessenger.of(context).clearSnackBars();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(coverWarning == null ? label : '$label ($coverWarning)'),
        action: SnackBarAction(
          label: 'Undo',
          onPressed: () async {
            try {
              await _syncService.deleteServerItem(item.id);
            } catch (_) {}
            await _reloadLocal();
          },
        ),
      ),
    );
  }

  Future<({Uint8List bytes, String filename})?> _pickCoverFile() async {
    if (!kIsWeb) {
      _showMsg('Cover picker on native builds requires image_picker.', isError: true);
      return null;
    }
    final completer = Completer<({Uint8List bytes, String filename})?>();
    final input = html.FileUploadInputElement()..accept = 'image/*';
    input.onChange.listen((_) {
      final file = input.files?.isNotEmpty == true ? input.files!.first : null;
      if (file == null) {
        if (!completer.isCompleted) completer.complete(null);
        return;
      }
      final reader = html.FileReader();
      reader.onLoadEnd.listen((_) {
        final result = reader.result;
        if (result is ByteBuffer) {
          completer.complete((bytes: Uint8List.view(result), filename: file.name));
        } else if (result is Uint8List) {
          completer.complete((bytes: result, filename: file.name));
        } else {
          completer.complete(null);
        }
      });
      reader.readAsArrayBuffer(file);
    });
    input.click();
    return completer.future;
  }

  Future<void> _openAddScreen() async {
    await Navigator.of(context).push(
      MaterialPageRoute(
        fullscreenDialog: true,
        builder: (_) => AddItemScreen(
          syncService: _syncService,
          existingItems: _items,
          isAuthenticated: _accessToken != null || AppConfig.devNoAuth,
          onSaveItem: _handleSaveFromAddScreen,
          onPickCover: _pickCoverFile,
          onNotify: (msg, {bool isError = false}) => _showMsg(msg, isError: isError),
        ),
      ),
    );
    await _reloadLocal();
  }

  @override
  Widget build(BuildContext context) {
    final books = _items.where((i) => i.mediaType == 'book').toList();
    final records = _items.where((i) => i.mediaType == 'record').toList();

    return DefaultTabController(
      length: 2,
      child: Scaffold(
        appBar: AppBar(
          title: const Text('MyBooks v0.3.0'),
          bottom: TabBar(
            tabs: [
              Tab(icon: const Icon(Icons.menu_book), text: 'Books (${books.length})'),
              Tab(icon: const Icon(Icons.album), text: 'Records (${records.length})'),
            ],
          ),
          actions: [
            IconButton(
              icon: _syncing
                  ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                  : const Icon(Icons.sync),
              onPressed: (_accessToken == null && !AppConfig.devNoAuth) ? _signIn : _runSync,
              tooltip: 'Sync now',
            ),
            PopupMenuButton<String>(
              onSelected: (v) async {
                if (v == 'auth') await _signIn();
                if (v == 'signout') {
                  _accessToken = null;
                  if (kIsWeb) {
                    web_auth.clearWebToken();
                  } else {
                    await _storage.delete(key: 'access_token');
                    await _storage.delete(key: 'refresh_token');
                    await _storage.delete(key: 'expires_at');
                  }
                  setState(() => _items = []);
                  _showMsg('Signed out');
                }
                if (v == 'privacy') await launchUrl(Uri.parse(AppConfig.privacyUrl));
                if (v == 'terms') await launchUrl(Uri.parse(AppConfig.termsUrl));
              },
              itemBuilder: (_) => [
                PopupMenuItem(
                  value: 'auth',
                  child: Text(_accessToken == null ? 'Sign in (Authentik)' : 'Signed in (Re-auth)'),
                ),
                if (_accessToken != null) const PopupMenuItem(value: 'signout', child: Text('Sign out')),
                const PopupMenuItem(value: 'privacy', child: Text('Privacy Policy')),
                const PopupMenuItem(value: 'terms', child: Text('Terms of Service')),
              ],
            ),
          ],
        ),
      body: (kIsWeb && _accessToken == null && !AppConfig.devNoAuth)
          ? Center(
              child: FilledButton.icon(
                onPressed: _signIn,
                icon: const Icon(Icons.login),
                label: const Text('Sign in with Authentik'),
              ),
            )
          : IndexedStack(
              index: _navIndex.clamp(0, 1),
              children: [
                _buildList(books, 'No books yet. Scan or enter an ISBN.'),
                _buildList(records, 'No vinyl records yet. Scan or enter a UPC.'),
              ],
            ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _openAddScreen,
        icon: const Icon(Icons.qr_code_scanner_rounded),
        label: const Text('Scan / Add'),
      ),
      bottomNavigationBar: NavigationBar(
        selectedIndex: _navIndex.clamp(0, 1),
        onDestinationSelected: (i) => setState(() => _navIndex = i),
        destinations: const [
          NavigationDestination(
            icon: Icon(Icons.menu_book_outlined),
            selectedIcon: Icon(Icons.menu_book_rounded),
            label: 'Books',
          ),
          NavigationDestination(
            icon: Icon(Icons.album_outlined),
            selectedIcon: Icon(Icons.album_rounded),
            label: 'Records',
          ),
        ],
      ),
      ),
    );
  }
}
