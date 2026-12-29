import 'dart:async';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_appauth/flutter_appauth.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:url_launcher/url_launcher.dart';
import 'add_screen.dart';
import 'config.dart';
import 'db.dart';
import 'models.dart';
import 'sync_service.dart';
import 'web_auth_stub.dart' if (dart.library.html) 'web_auth_web.dart' as web_auth;
import 'cover_picker_stub.dart'
    if (dart.library.io) 'cover_picker_io.dart'
    if (dart.library.html) 'cover_picker_web.dart' as cover_picker;
import 'camera_scanner_stub.dart'
    if (dart.library.io) 'camera_scanner_io.dart' as camera_scanner;

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const MyBooksApp());
}

enum _SortMode { recent, title, creator, year }

class MyBooksApp extends StatelessWidget {
  const MyBooksApp({super.key});

  static const _terracotta = Color(0xFF9A4A24);
  static const _warmDarkAccent = Color(0xFFE09A6C);

  ThemeData _buildTheme(Brightness brightness) {
    final isDark = brightness == Brightness.dark;
    final baseScheme = ColorScheme.fromSeed(
      seedColor: isDark ? _warmDarkAccent : _terracotta,
      brightness: brightness,
    );
    final scheme = isDark
        ? baseScheme.copyWith(
            surface: const Color(0xFF171412),
            surfaceContainerLowest: const Color(0xFF120F0D),
            surfaceContainerLow: const Color(0xFF1F1A17),
            surfaceContainer: const Color(0xFF26201C),
            surfaceContainerHigh: const Color(0xFF2F2823),
            outlineVariant: const Color(0xFF433932),
          )
        : baseScheme.copyWith(
            primary: _terracotta,
            surface: const Color(0xFFFAF6F0),
            surfaceContainerLowest: const Color(0xFFFFFFFF),
            surfaceContainerLow: const Color(0xFFF3ECE2),
            surfaceContainer: const Color(0xFFECE3D5),
            surfaceContainerHigh: const Color(0xFFE4D8C7),
            outlineVariant: const Color(0xFFD8CCB9),
          );

    return ThemeData(
      useMaterial3: true,
      colorScheme: scheme,
      scaffoldBackgroundColor: scheme.surface,
      appBarTheme: AppBarTheme(
        elevation: 0,
        scrolledUnderElevation: 1,
        backgroundColor: scheme.surface,
        surfaceTintColor: Colors.transparent,
        titleTextStyle: TextStyle(
          color: scheme.onSurface,
          fontSize: 20,
          fontWeight: FontWeight.w700,
          letterSpacing: -0.3,
        ),
      ),
      cardTheme: CardThemeData(
        elevation: 0,
        color: scheme.surfaceContainerLow,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(color: scheme.outlineVariant.withValues(alpha: 0.7)),
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: scheme.surfaceContainerLowest,
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: scheme.outlineVariant),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: scheme.outlineVariant),
        ),
      ),
      navigationBarTheme: NavigationBarThemeData(
        elevation: 0,
        height: 68,
        backgroundColor: scheme.surfaceContainerLow,
        indicatorColor: scheme.primaryContainer,
        labelBehavior: NavigationDestinationLabelBehavior.alwaysShow,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: AppConfig.appName,
      debugShowCheckedModeBanner: false,
      theme: _buildTheme(Brightness.light),
      darkTheme: _buildTheme(Brightness.dark),
      themeMode: ThemeMode.system,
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
  final _searchFocus = FocusNode();

  String? _accessToken;
  List<CollectionItem> _items = [];
  bool _syncing = false;
  int _navIndex = 0;
  bool _gridView = true;
  _SortMode _sortMode = _SortMode.recent;
  late final SyncService _syncService;

  bool get _isMobile => !kIsWeb && (Platform.isAndroid || Platform.isIOS);

  @override
  void initState() {
    super.initState();
    _syncService = SyncService(getAccessToken: () => _accessToken, refreshAccessToken: _refreshToken);
    _init();
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    _searchFocus.dispose();
    super.dispose();
  }

  void _showMsg(String msg, {bool isError = false}) {
    if (!mounted) return;
    final cs = Theme.of(context).colorScheme;
    ScaffoldMessenger.of(context).clearSnackBars();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        behavior: SnackBarBehavior.floating,
        content: Text(msg),
        backgroundColor: isError ? cs.error : cs.inverseSurface,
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
      _showMsg('Library synced');
    } catch (e) {
      _showMsg('Sync failed: $e', isError: true);
    } finally {
      if (mounted) setState(() => _syncing = false);
    }
  }

  Future<void> _deleteItem(CollectionItem item) async {
    final cs = Theme.of(context).colorScheme;
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Remove from shelf?'),
        content: Text('Delete "${item.title}" from your library?'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: cs.error),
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
      if (!kIsWeb) {
        await LocalDb.deleteItem(item.id);
      }
      await _reloadLocal();
      _showMsg('Removed "${item.title}"');
    } catch (e) {
      _showMsg('Delete failed: $e', isError: true);
    }
  }

  Future<void> _openDetails(CollectionItem item) async {
    final cs = Theme.of(context).colorScheme;
    final coverUrl = _coverUrlFor(item);
    await showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: cs.surfaceContainerLow,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (ctx) => Padding(
        padding: const EdgeInsets.fromLTRB(24, 20, 24, 32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Center(
              child: Container(
                width: 40,
                height: 4,
                margin: const EdgeInsets.only(bottom: 18),
                decoration: BoxDecoration(
                  color: cs.outlineVariant,
                  borderRadius: BorderRadius.circular(99),
                ),
              ),
            ),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _CoverArtwork(
                  url: coverUrl,
                  mediaType: item.mediaType,
                  width: 96,
                  height: item.mediaType == 'record' ? 96 : 142,
                ),
                const SizedBox(width: 18),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        item.title,
                        style: Theme.of(ctx).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w700),
                      ),
                      if (item.creator != null) ...[
                        const SizedBox(height: 6),
                        Text(item.creator!, style: Theme.of(ctx).textTheme.bodyLarge),
                      ],
                      const SizedBox(height: 10),
                      Wrap(
                        spacing: 8,
                        runSpacing: 6,
                        children: [
                          Chip(
                            label: Text(item.mediaType == 'book' ? 'Book' : 'Vinyl Record'),
                            visualDensity: VisualDensity.compact,
                          ),
                          if (item.dirty)
                            Chip(
                              label: const Text('Pending sync'),
                              backgroundColor: cs.tertiaryContainer,
                              visualDensity: VisualDensity.compact,
                            ),
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 18),
            if (item.publisherOrLabel != null)
              _MetaRow(label: item.mediaType == 'book' ? 'Publisher' : 'Label', value: item.publisherOrLabel!),
            if (item.releaseYear != null) _MetaRow(label: 'Year', value: '${item.releaseYear}'),
            if (item.barcode != null) _MetaRow(label: 'ISBN / UPC', value: item.barcode!),
            if (item.formatNotes != null) _MetaRow(label: 'Notes', value: item.formatNotes!),
            const SizedBox(height: 22),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                TextButton.icon(
                  style: TextButton.styleFrom(foregroundColor: cs.error),
                  onPressed: () async {
                    Navigator.pop(ctx);
                    await _deleteItem(item);
                  },
                  icon: const Icon(Icons.delete_outline_rounded),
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

  List<CollectionItem> _sorted(List<CollectionItem> source) {
    final copy = List<CollectionItem>.from(source);
    switch (_sortMode) {
      case _SortMode.recent:
        return copy;
      case _SortMode.title:
        copy.sort((a, b) => a.title.toLowerCase().compareTo(b.title.toLowerCase()));
        return copy;
      case _SortMode.creator:
        copy.sort((a, b) => (a.creator ?? '').toLowerCase().compareTo((b.creator ?? '').toLowerCase()));
        return copy;
      case _SortMode.year:
        copy.sort((a, b) => (b.releaseYear ?? 0).compareTo(a.releaseYear ?? 0));
        return copy;
    }
  }

  Widget _buildCatalog(List<CollectionItem> rawList, {required bool isRecords}) {
    final cs = Theme.of(context).colorScheme;
    final list = _sorted(rawList);
    if (list.isEmpty) {
      return Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 380),
          child: Card(
            child: Padding(
              padding: const EdgeInsets.all(28),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    isRecords ? Icons.album_outlined : Icons.auto_stories_outlined,
                    size: 40,
                    color: cs.primary,
                  ),
                  const SizedBox(height: 12),
                  Text(
                    isRecords ? 'No records on this shelf yet' : 'No books on this shelf yet',
                    style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    isRecords
                        ? 'Tap Scan / Add to log a UPC or attach a sleeve photo.'
                        : 'Tap Scan / Add to scan an ISBN or attach a cover.',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: cs.onSurfaceVariant),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    }

    if (!_gridView) {
      return ListView.separated(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 96),
        itemCount: list.length,
        separatorBuilder: (_, __) => const SizedBox(height: 8),
        itemBuilder: (_, i) {
          final item = list[i];
          final coverUrl = _coverUrlFor(item);
          return Card(
            child: ListTile(
              contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
              onTap: () => _openDetails(item),
              leading: _CoverArtwork(
                url: coverUrl,
                mediaType: item.mediaType,
                width: 44,
                height: isRecords ? 44 : 64,
              ),
              title: Text(item.title, maxLines: 1, overflow: TextOverflow.ellipsis),
              subtitle: Text(
                [
                  if (item.creator != null) item.creator!,
                  if (item.releaseYear != null) '${item.releaseYear}',
                  if (item.barcode != null) item.barcode!,
                ].join(' · '),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (item.dirty)
                    Padding(
                      padding: const EdgeInsets.only(right: 6),
                      child: Icon(Icons.cloud_upload_outlined, size: 18, color: cs.tertiary),
                    ),
                  IconButton(
                    icon: const Icon(Icons.delete_outline_rounded),
                    tooltip: 'Delete',
                    onPressed: () => _deleteItem(item),
                  ),
                ],
              ),
            ),
          );
        },
      );
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        final cols = width >= 1100 ? 6 : width >= 820 ? 4 : width >= 540 ? 3 : 2;
        final aspect = isRecords ? 0.84 : 0.63;

        return GridView.builder(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 96),
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: cols,
            crossAxisSpacing: 14,
            mainAxisSpacing: 14,
            childAspectRatio: aspect,
          ),
          itemCount: list.length,
          itemBuilder: (_, i) {
            final item = list[i];
            final coverUrl = _coverUrlFor(item);
            return Card(
              clipBehavior: Clip.antiAlias,
              child: InkWell(
                onTap: () => _openDetails(item),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Expanded(
                      child: Stack(
                        fit: StackFit.expand,
                        children: [
                          _CoverArtwork(
                            url: coverUrl,
                            mediaType: item.mediaType,
                            radius: 0,
                          ),
                          if (item.dirty)
                            Positioned(
                              top: 8,
                              right: 8,
                              child: Container(
                                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                                decoration: BoxDecoration(
                                  color: cs.tertiaryContainer,
                                  borderRadius: BorderRadius.circular(99),
                                ),
                                child: Text(
                                  'Pending',
                                  style: TextStyle(
                                    fontSize: 11,
                                    fontWeight: FontWeight.w600,
                                    color: cs.onTertiaryContainer,
                                  ),
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(11, 10, 11, 11),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            item.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13.5),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            [
                              if (item.creator != null) item.creator!,
                              if (item.releaseYear != null) '${item.releaseYear}',
                            ].join(' · '),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            );
          },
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
      final pushErr = await _syncService.pushSingleItem(item);
      if (pushErr != null) throw Exception(pushErr);
    } catch (e) {
      if (!mounted) return;
      _showMsg('Sync failed for ${item.title}: $e', isError: true);
      return;
    }

    if (coverBytes != null && coverBytes.isNotEmpty) {
      try {
        await _syncService.uploadCover(item.id, coverBytes, coverFilename ?? 'cover.jpg');
      } catch (e) {
        coverWarning = 'cover failed: $e';
      }
    }

    await _reloadLocal();
    if (!mounted) return;
    final label = autoAdded ? 'Auto-added: ${item.title}' : 'Saved: ${item.title}';
    ScaffoldMessenger.of(context).clearSnackBars();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        behavior: SnackBarBehavior.floating,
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
    return cover_picker.pickCoverFilePlatform();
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
          onScanCamera: (!kIsWeb && _isMobile)
              ? () => camera_scanner.openCameraBarcodeScanner(context)
              : null,
          onNotify: (msg, {bool isError = false}) => _showMsg(msg, isError: isError),
        ),
      ),
    );
    await _reloadLocal();
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final books = _items.where((i) => i.mediaType == 'book').toList();
    final records = _items.where((i) => i.mediaType == 'record').toList();
    final pendingCount = _items.where((i) => i.dirty).length;
    final needsAuth = _accessToken == null && !AppConfig.devNoAuth;

    final isWide = MediaQuery.sizeOf(context).width >= 760;
    final isMac = !kIsWeb && Platform.isMacOS;
    final bodyContent = needsAuth
        ? Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 400),
              child: Card(
                child: Padding(
                  padding: const EdgeInsets.all(28),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.lock_open_rounded, size: 36, color: cs.primary),
                      const SizedBox(height: 12),
                      Text(
                        'Sign in to open your shelf',
                        style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700),
                      ),
                      const SizedBox(height: 8),
                      Text(
                        'Authenticate with Authentik to sync books, vinyl records, and covers.',
                        textAlign: TextAlign.center,
                        style: TextStyle(color: cs.onSurfaceVariant),
                      ),
                      const SizedBox(height: 18),
                      FilledButton.icon(
                        onPressed: _signIn,
                        icon: const Icon(Icons.login_rounded),
                        label: const Text('Login with SSO'),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          )
        : Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 10),
                child: Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _searchCtrl,
                        focusNode: _searchFocus,
                        onChanged: (_) => _reloadLocal(),
                        decoration: InputDecoration(
                          hintText: 'Search title, author, artist, or ISBN…',
                          prefixIcon: const Icon(Icons.search_rounded),
                          isDense: true,
                          suffixIcon: _searchCtrl.text.isEmpty
                              ? null
                              : IconButton(
                                  icon: const Icon(Icons.close_rounded),
                                  onPressed: () {
                                    _searchCtrl.clear();
                                    _reloadLocal();
                                  },
                                ),
                        ),
                      ),
                    ),
                    if (pendingCount > 0) ...[
                      const SizedBox(width: 10),
                      Chip(
                        avatar: Icon(Icons.cloud_upload_outlined, size: 16, color: cs.onTertiaryContainer),
                        backgroundColor: cs.tertiaryContainer,
                        label: Text('$pendingCount pending'),
                      ),
                    ],
                  ],
                ),
              ),
              Expanded(
                child: IndexedStack(
                  index: _navIndex.clamp(0, 1),
                  children: [
                    _buildCatalog(books, isRecords: false),
                    _buildCatalog(records, isRecords: true),
                  ],
                ),
              ),
            ],
          );

    final scaffold = Scaffold(
      appBar: AppBar(
        title: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.auto_stories_rounded, color: cs.primary),
            const SizedBox(width: 10),
            const Text('MyBooks'),
            const SizedBox(width: 8),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
              decoration: BoxDecoration(
                color: cs.surfaceContainerHigh,
                borderRadius: BorderRadius.circular(99),
              ),
              child: Text(
                'v0.4',
                style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: cs.onSurfaceVariant),
              ),
            ),
          ],
        ),
        actions: [
          IconButton(
            tooltip: _gridView ? 'Switch to list view' : 'Switch to cover grid',
            icon: Icon(_gridView ? Icons.view_list_rounded : Icons.grid_view_rounded),
            onPressed: () => setState(() => _gridView = !_gridView),
          ),
          PopupMenuButton<_SortMode>(
            tooltip: 'Sort shelf',
            icon: const Icon(Icons.sort_rounded),
            initialValue: _sortMode,
            onSelected: (mode) => setState(() => _sortMode = mode),
            itemBuilder: (_) => const [
              PopupMenuItem(value: _SortMode.recent, child: Text('Recently added')),
              PopupMenuItem(value: _SortMode.title, child: Text('Title (A–Z)')),
              PopupMenuItem(value: _SortMode.creator, child: Text('Author / Artist')),
              PopupMenuItem(value: _SortMode.year, child: Text('Year (newest)')),
            ],
          ),
          IconButton(
            tooltip: 'Sync now',
            icon: _syncing
                ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(Icons.sync_rounded),
            onPressed: needsAuth ? _signIn : _runSync,
          ),
          PopupMenuButton<String>(
            onSelected: (v) async {
              if (v == 'auth') await _signIn();
              if (v == 'signout') {
                await _storage.delete(key: 'access_token');
                setState(() {
                  _accessToken = null;
                  _items = [];
                });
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
                child: Text(_accessToken == null ? 'Login with SSO' : 'Re-authenticate (SSO)'),
              ),
              if (_accessToken != null) const PopupMenuItem(value: 'signout', child: Text('Sign out')),
              const PopupMenuItem(value: 'privacy', child: Text('Privacy Policy')),
              const PopupMenuItem(value: 'terms', child: Text('Terms of Service')),
            ],
          ),
        ],
      ),
      body: isWide
          ? Row(
              children: [
                NavigationRail(
                  selectedIndex: _navIndex.clamp(0, 1),
                  onDestinationSelected: (i) => setState(() => _navIndex = i),
                  labelType: NavigationRailLabelType.all,
                  backgroundColor: cs.surfaceContainerLow,
                  destinations: [
                    NavigationRailDestination(
                      icon: const Icon(Icons.menu_book_outlined),
                      selectedIcon: const Icon(Icons.menu_book_rounded),
                      label: Text('Books (${books.length})'),
                    ),
                    NavigationRailDestination(
                      icon: const Icon(Icons.album_outlined),
                      selectedIcon: const Icon(Icons.album_rounded),
                      label: Text('Records (${records.length})'),
                    ),
                  ],
                ),
                VerticalDivider(width: 1, color: cs.outlineVariant),
                Expanded(child: bodyContent),
              ],
            )
          : bodyContent,
      floatingActionButton: needsAuth
          ? null
          : FloatingActionButton.extended(
              onPressed: _openAddScreen,
              icon: const Icon(Icons.qr_code_scanner_rounded),
              label: const Text('Scan / Add'),
            ),
      bottomNavigationBar: (needsAuth || isWide)
          ? null
          : NavigationBar(
              selectedIndex: _navIndex.clamp(0, 1),
              onDestinationSelected: (i) => setState(() => _navIndex = i),
              destinations: [
                NavigationDestination(
                  icon: const Icon(Icons.menu_book_outlined),
                  selectedIcon: const Icon(Icons.menu_book_rounded),
                  label: 'Books (${books.length})',
                ),
                NavigationDestination(
                  icon: const Icon(Icons.album_outlined),
                  selectedIcon: const Icon(Icons.album_rounded),
                  label: 'Records (${records.length})',
                ),
              ],
            ),
    );

    if (!isMac) return scaffold;

    return Shortcuts(
      shortcuts: <ShortcutActivator, Intent>{
        const SingleActivator(LogicalKeyboardKey.keyF, meta: true): VoidCallbackIntent(() {}),
        const SingleActivator(LogicalKeyboardKey.keyN, meta: true): VoidCallbackIntent(() {}),
        const SingleActivator(LogicalKeyboardKey.keyR, meta: true): VoidCallbackIntent(() {}),
      },
      child: Actions(
        actions: <Type, Action<Intent>>{
          VoidCallbackIntent: CallbackAction<VoidCallbackIntent>(
            onInvoke: (intent) => null,
          ),
        },
        child: Focus(
          autofocus: true,
          onKeyEvent: (node, event) {
            if (event is! KeyDownEvent) return KeyEventResult.ignored;
            if (HardwareKeyboard.instance.isMetaPressed) {
              if (event.logicalKey == LogicalKeyboardKey.keyF) {
                _searchFocus.requestFocus();
                return KeyEventResult.handled;
              }
              if (event.logicalKey == LogicalKeyboardKey.keyN && !needsAuth) {
                _openAddScreen();
                return KeyEventResult.handled;
              }
              if (event.logicalKey == LogicalKeyboardKey.keyR && !needsAuth) {
                _runSync();
                return KeyEventResult.handled;
              }
            }
            return KeyEventResult.ignored;
          },
          child: scaffold,
        ),
      ),
    );
  }
}

class _CoverArtwork extends StatelessWidget {
  final String? url;
  final String mediaType;
  final double? width;
  final double? height;
  final double radius;

  const _CoverArtwork({
    required this.url,
    required this.mediaType,
    this.width,
    this.height,
    this.radius = 10,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final fallback = Container(
      width: width,
      height: height,
      color: cs.surfaceContainerHigh,
      alignment: Alignment.center,
      child: Icon(
        mediaType == 'book' ? Icons.menu_book_rounded : Icons.album_rounded,
        size: 32,
        color: cs.onSurfaceVariant,
      ),
    );

    Widget child = fallback;
    if (url != null && url!.isNotEmpty) {
      final decodeWidth = width != null && width!.isFinite && width! > 0
          ? (width! * 2).round().clamp(120, 900)
          : 420;
      child = Image.network(
        url!,
        width: width,
        height: height,
        fit: BoxFit.cover,
        cacheWidth: decodeWidth,
        frameBuilder: (context, img, frame, wasSync) {
          if (wasSync || frame != null) return img;
          return fallback;
        },
        errorBuilder: (_, __, ___) => fallback,
      );
    }

    if (radius <= 0) return child;
    return ClipRRect(
      borderRadius: BorderRadius.circular(radius),
      child: child,
    );
  }
}

class _MetaRow extends StatelessWidget {
  final String label;
  final String value;

  const _MetaRow({required this.label, required this.value});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 96,
            child: Text(label, style: TextStyle(color: cs.onSurfaceVariant, fontWeight: FontWeight.w500)),
          ),
          Expanded(child: Text(value)),
        ],
      ),
    );
  }
}


class _OnboardingPerk extends StatelessWidget {
  final IconData icon;
  final String text;

  const _OnboardingPerk({required this.icon, required this.text});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Row(
      children: [
        Icon(icon, size: 18, color: cs.primary),
        const SizedBox(width: 10),
        Expanded(
          child: Text(
            text,
            style: TextStyle(fontSize: 13, color: cs.onSurface),
          ),
        ),
      ],
    );
  }
}


class _LegalLinksRow extends StatelessWidget {
  final VoidCallback onOpenPrivacy;
  final VoidCallback onOpenTerms;

  const _LegalLinksRow({
    required this.onOpenPrivacy,
    required this.onOpenTerms,
  });

  @override
  Widget build(BuildContext context) {
    final style = Theme.of(context).textTheme.bodySmall?.copyWith(
          decoration: TextDecoration.underline,
        );
    return Wrap(
      alignment: WrapAlignment.center,
      spacing: 16,
      children: [
        TextButton(
          onPressed: onOpenPrivacy,
          child: Text('Privacy Policy', style: style),
        ),
        TextButton(
          onPressed: onOpenTerms,
          child: Text('Terms of Service', style: style),
        ),
      ],
    );
  }
}
