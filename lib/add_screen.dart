import 'dart:math';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'config.dart';
import 'models.dart';
import 'sync_service.dart';

class AddItemScreen extends StatefulWidget {
  final SyncService syncService;
  final List<CollectionItem> existingItems;
  final bool isAuthenticated;
  final Future<void> Function(
    CollectionItem item, {
    Uint8List? coverBytes,
    String? coverFilename,
    bool autoAdded,
  }) onSaveItem;
  final Future<({Uint8List bytes, String filename})?> Function()? onPickCover;
  final void Function(String message, {bool isError}) onNotify;

  const AddItemScreen({
    super.key,
    required this.syncService,
    this.existingItems = const [],
    required this.isAuthenticated,
    required this.onSaveItem,
    this.onPickCover,
    required this.onNotify,
  });

  @override
  State<AddItemScreen> createState() => _AddItemScreenState();
}

class _AddItemScreenState extends State<AddItemScreen> {
  String _mediaType = 'book';
  bool _autoAddWhenComplete = true;
  bool _isLookingUp = false;
  bool _isSaving = false;
  bool _promptForCover = false;

  final _barcodeFocus = FocusNode();
  final _barcodeCtrl = TextEditingController();
  final _titleCtrl = TextEditingController();
  final _creatorCtrl = TextEditingController();
  final _publisherCtrl = TextEditingController();
  final _yearCtrl = TextEditingController();
  final _notesCtrl = TextEditingController();

  String? _activeCode;
  CollectionItem? _findDuplicate(String code) {
    if (code.isEmpty) return null;
    for (final item in widget.existingItems) {
      if (item.mediaType != _mediaType) continue;
      final existingCode = _normalizeCode(item.barcode ?? '');
      if (existingCode.isNotEmpty && existingCode == code) {
        return item;
      }
    }
    return null;
  }

  bool _duplicateConfirmedForCurrentCode = false;
  int _lookupGeneration = 0;
  String? _statusMessage;
  bool? _coverFound;
  String? _previewCoverUrl;
  Uint8List? _customCoverBytes;
  String? _customCoverFilename;
  int _sessionAddedCount = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _focusScanner());
  }

  @override
  void dispose() {
    _barcodeFocus.dispose();
    _barcodeCtrl.dispose();
    _titleCtrl.dispose();
    _creatorCtrl.dispose();
    _publisherCtrl.dispose();
    _yearCtrl.dispose();
    _notesCtrl.dispose();
    super.dispose();
  }

  void _focusScanner() {
    if (!mounted) return;
    FocusScope.of(context).requestFocus(_barcodeFocus);
  }

  void _clearMetadataOnly({bool clearCode = false}) {
    if (clearCode) _barcodeCtrl.clear();
    _titleCtrl.clear();
    _creatorCtrl.clear();
    _publisherCtrl.clear();
    _yearCtrl.clear();
    _notesCtrl.clear();
    _activeCode = null;
    _statusMessage = null;
    _coverFound = null;
    _previewCoverUrl = null;
    _customCoverBytes = null;
    _customCoverFilename = null;
    _promptForCover = false;
    _duplicateConfirmedForCurrentCode = false;
  }

  void _resetForNext({bool keepMode = true, bool keepAutoAdd = true}) {
    setState(() {
      if (!keepMode) _mediaType = 'book';
      if (!keepAutoAdd) _autoAddWhenComplete = true;
      _clearMetadataOnly(clearCode: true);
    });
    WidgetsBinding.instance.addPostFrameCallback((_) => _focusScanner());
  }

  String _normalizeCode(String raw) => raw.replaceAll(RegExp(r'[^0-9Xx]'), '').toUpperCase();

  Future<void> onBarcodeScanned(String rawCode) async {
    final code = _normalizeCode(rawCode);
    if (code.isEmpty) return;

    // Immediately wipe old metadata so a new scan never bleeds into the next book.
    setState(() {
      _clearMetadataOnly(clearCode: false);
      _barcodeCtrl.text = code;
      _activeCode = code;
      _isLookingUp = true;
      _statusMessage = 'Scanning $code — clearing previous book & fetching metadata…';
    });

    final existing = _findDuplicate(code);
    if (existing != null && !_duplicateConfirmedForCurrentCode) {
      setState(() {
        _isLookingUp = false;
        _statusMessage = 'Already in your library: "${existing.title}" ($code). Tap Save again to add a duplicate.';
      });
      _focusScanner();
      return;
    }
    await _lookupCode(code);
  }

  Future<void> _lookupCode(String code) async {
    final gen = ++_lookupGeneration;
    try {
      final meta = await widget.syncService.lookupBarcode(code, mediaHint: _mediaType);
      if (!mounted || gen != _lookupGeneration || _activeCode != code) return;

      final map = meta is Map<String, dynamic> ? meta : <String, dynamic>{};
      final title = (map['title'] as String?)?.trim() ?? '';
      final creator = (map['creator'] as String?)?.trim() ?? '';
      final publisher = (map['publisher_or_label'] as String?)?.trim() ?? '';
      final year = map['release_year']?.toString() ?? '';

      _titleCtrl.text = title;
      _creatorCtrl.text = creator;
      _publisherCtrl.text = publisher;
      _yearCtrl.text = year;

      bool coverOk = _customCoverBytes != null;
      String? coverUrl;
      if (!coverOk && _mediaType == 'book') {
        coverOk = await widget.syncService.isbnCoverExists(code);
        if (coverOk) {
          coverUrl = '${AppConfig.apiBaseUrl}/covers/isbn/$code';
        }
      }

      if (!mounted || gen != _lookupGeneration || _activeCode != code) return;

      setState(() {
        _coverFound = coverOk;
        _previewCoverUrl = coverUrl;
        _isLookingUp = false;
        _promptForCover = !coverOk;
        if (title.isEmpty) {
          _statusMessage = 'No metadata found for $code — enter details or add a cover.';
        } else if (coverOk) {
          _statusMessage = 'Metadata & cover found for $code.';
        } else {
          _statusMessage = 'Metadata found for $code, but no cover was found.';
        }
      });

      final hasCompleteInfo = _titleCtrl.text.trim().isNotEmpty && _creatorCtrl.text.trim().isNotEmpty;
      if (_autoAddWhenComplete && hasCompleteInfo && coverOk) {
        await _saveItem(autoAdded: true);
      } else {
        _focusScanner();
      }
    } catch (e) {
      if (!mounted || gen != _lookupGeneration) return;
      setState(() {
        _isLookingUp = false;
        _promptForCover = _customCoverBytes == null;
        _statusMessage = 'Lookup failed: $e';
      });
      _focusScanner();
    }
  }

  Future<void> _pickCoverAndMaybeAutoAdd() async {
    if (widget.onPickCover == null) {
      widget.onNotify('Cover picker is not wired on this build.', isError: true);
      return;
    }
    final picked = await widget.onPickCover!.call();
    if (!mounted || picked == null) return;

    setState(() {
      _customCoverBytes = picked.bytes;
      _customCoverFilename = picked.filename;
      _coverFound = true;
      _promptForCover = false;
      _statusMessage = 'Cover attached (${picked.filename}).';
    });

    final hasCompleteInfo = _titleCtrl.text.trim().isNotEmpty && _creatorCtrl.text.trim().isNotEmpty;
    if (_autoAddWhenComplete && hasCompleteInfo) {
      await _saveItem(autoAdded: true);
    }
  }

  String _newUuidV4() {
    final rng = Random.secure();
    final bytes = List<int>.generate(16, (_) => rng.nextInt(256));
    bytes[6] = (bytes[6] & 0x0f) | 0x40;
    bytes[8] = (bytes[8] & 0x3f) | 0x80;
    String hex(int start, int end) =>
        bytes.sublist(start, end).map((b) => b.toRadixString(16).padLeft(2, '0')).join();
    return '${hex(0, 4)}-${hex(4, 6)}-${hex(6, 8)}-${hex(8, 10)}-${hex(10, 16)}';
  }

  Future<void> _saveItem({bool autoAdded = false}) async {
    final title = _titleCtrl.text.trim();
    if (title.isEmpty) {
      widget.onNotify('Title is required.', isError: true);
      return;
    }

    setState(() => _isSaving = true);
    final code = _normalizeCode(_barcodeCtrl.text);
    final existing = _findDuplicate(code);
    if (!autoAdded && existing != null && !_duplicateConfirmedForCurrentCode) {
      _duplicateConfirmedForCurrentCode = true;
      setState(() {
        _statusMessage = 'Duplicate detected: "${existing.title}" is already in your library. Tap Save & Listen Next again to confirm.';
      });
      widget.onNotify('Already in library (${existing.title}). Tap Save again to duplicate.', isError: true);
      return;
    }
    final now = DateTime.now().toUtc().toIso8601String();
    final item = CollectionItem(
      id: _newUuidV4(),
      mediaType: _mediaType,
      barcode: code.isEmpty ? null : code,
      title: title,
      creator: _creatorCtrl.text.trim().isEmpty ? null : _creatorCtrl.text.trim(),
      publisherOrLabel: _publisherCtrl.text.trim().isEmpty ? null : _publisherCtrl.text.trim(),
      releaseYear: int.tryParse(_yearCtrl.text.trim()),
      formatNotes: _notesCtrl.text.trim().isEmpty ? null : _notesCtrl.text.trim(),
      coverPath: null,
      updatedAt: now,
      dirty: true,
    );

    try {
      await widget.onSaveItem(
        item,
        coverBytes: _customCoverBytes,
        coverFilename: _customCoverFilename,
        autoAdded: autoAdded,
      );
      if (!mounted) return;
      _sessionAddedCount += 1;
      _resetForNext(keepMode: true, keepAutoAdd: true);
    } finally {
      if (mounted) setState(() => _isSaving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Scan & Add'),
        actions: [
          if (_sessionAddedCount > 0)
            Padding(
              padding: const EdgeInsets.only(right: 12),
              child: Center(child: Chip(label: Text('$_sessionAddedCount added'))),
            ),
        ],
      ),
      body: Listener(
        onPointerDown: (_) {
          // Keep scanner focus ready when tapping outside text fields.
        },
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            Card(
              elevation: 0,
              color: cs.surfaceContainerLow,
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  children: [
                    Row(
                      children: [
                        SegmentedButton<String>(
                          segments: const [
                            ButtonSegment(value: 'book', label: Text('Book'), icon: Icon(Icons.menu_book_rounded)),
                            ButtonSegment(value: 'record', label: Text('Record'), icon: Icon(Icons.album_rounded)),
                          ],
                          selected: {_mediaType},
                          onSelectionChanged: (s) {
                            setState(() => _mediaType = s.first);
                            _focusScanner();
                          },
                        ),
                        const Spacer(),
                        IconButton(
                          tooltip: 'Refocus ISBN listener',
                          icon: const Icon(Icons.hearing_rounded),
                          onPressed: _focusScanner,
                        ),
                      ],
                    ),
                    SwitchListTile.adaptive(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('Auto-add when cover & metadata match'),
                      subtitle: const Text('Saves immediately and clears for the next ISBN'),
                      value: _autoAddWhenComplete,
                      onChanged: (v) => setState(() => _autoAddWhenComplete = v),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 12),
            Card(
              elevation: 0,
              color: cs.surfaceContainerLow,
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    TextField(
                      controller: _barcodeCtrl,
                      focusNode: _barcodeFocus,
                      autofocus: true,
                      autocorrect: false,
                      enableSuggestions: false,
                      autofillHints: const [],
                      keyboardType: TextInputType.text,
                      textInputAction: TextInputAction.search,
                      onSubmitted: onBarcodeScanned,
                      decoration: InputDecoration(
                        labelText: _mediaType == 'book' ? 'ISBN Listener (always ready)' : 'UPC Listener (always ready)',
                        hintText: 'Scan barcode or press Enter',
                        prefixIcon: const Icon(Icons.qr_code_scanner_rounded),
                        border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                        suffixIcon: _isLookingUp
                            ? const Padding(
                                padding: EdgeInsets.all(12),
                                child: SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)),
                              )
                            : IconButton(
                                tooltip: 'Lookup ISBN',
                                icon: const Icon(Icons.search_rounded),
                                onPressed: () => onBarcodeScanned(_barcodeCtrl.text),
                              ),
                      ),
                    ),
                    if (_statusMessage != null) ...[
                      const SizedBox(height: 10),
                      Row(
                        children: [
                          Icon(
                            _coverFound == true ? Icons.verified_rounded : Icons.info_outline_rounded,
                            size: 18,
                            color: _coverFound == true ? Colors.green.shade700 : cs.primary,
                          ),
                          const SizedBox(width: 8),
                          Expanded(child: Text(_statusMessage!)),
                        ],
                      ),
                    ],
                    if (_promptForCover) ...[
                      const SizedBox(height: 12),
                      Container(
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: cs.secondaryContainer,
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: Row(
                          children: [
                            Icon(Icons.add_photo_alternate_rounded, color: cs.onSecondaryContainer),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Text(
                                'No cover found. Add a cover photo to finish.',
                                style: TextStyle(color: cs.onSecondaryContainer),
                              ),
                            ),
                            FilledButton.tonal(
                              onPressed: _pickCoverAndMaybeAutoAdd,
                              child: const Text('Add Cover'),
                            ),
                          ],
                        ),
                      ),
                    ],
                    if (_customCoverBytes != null || _previewCoverUrl != null) ...[
                      const SizedBox(height: 12),
                      Row(
                        children: [
                          ClipRRect(
                            borderRadius: BorderRadius.circular(10),
                            child: _customCoverBytes != null
                                ? Image.memory(_customCoverBytes!, width: 64, height: 92, fit: BoxFit.cover)
                                : Image.network(_previewCoverUrl!, width: 64, height: 92, fit: BoxFit.cover),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Text(
                              _customCoverBytes != null ? 'Custom cover attached' : 'Cover found',
                            ),
                          ),
                          TextButton(
                            onPressed: _pickCoverAndMaybeAutoAdd,
                            child: const Text('Replace'),
                          ),
                        ],
                      ),
                    ],
                    const SizedBox(height: 14),
                    TextField(
                      controller: _titleCtrl,
                      decoration: InputDecoration(
                        labelText: 'Title',
                        border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                      ),
                    ),
                    const SizedBox(height: 10),
                    TextField(
                      controller: _creatorCtrl,
                      decoration: InputDecoration(
                        labelText: _mediaType == 'book' ? 'Author' : 'Artist',
                        border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                      ),
                    ),
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        Expanded(
                          flex: 2,
                          child: TextField(
                            controller: _publisherCtrl,
                            decoration: InputDecoration(
                              labelText: _mediaType == 'book' ? 'Publisher' : 'Label',
                              border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                            ),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: TextField(
                            controller: _yearCtrl,
                            keyboardType: TextInputType.number,
                            decoration: InputDecoration(
                              labelText: 'Year',
                              border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    TextField(
                      controller: _notesCtrl,
                      decoration: InputDecoration(
                        labelText: 'Format / Notes',
                        border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                      ),
                    ),
                    const SizedBox(height: 16),
                    Row(
                      children: [
                        Expanded(
                          child: FilledButton.icon(
                            onPressed: _isSaving ? null : () => _saveItem(autoAdded: false),
                            icon: const Icon(Icons.check_circle_outline_rounded),
                            label: Text(_isSaving ? 'Saving…' : 'Save & Listen Next'),
                          ),
                        ),
                        const SizedBox(width: 10),
                        OutlinedButton(
                          onPressed: _isSaving ? null : () => _resetForNext(keepMode: true, keepAutoAdd: true),
                          child: const Text('Clear'),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
