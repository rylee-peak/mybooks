class CollectionItem {
  final String id;
  final String mediaType; // 'book' | 'record'
  final String? barcode;
  final String title;
  final String? creator;
  final String? publisherOrLabel;
  final int? releaseYear;
  final String? formatNotes;
  final String? coverPath;
  final String updatedAt;
  final bool dirty;
  final bool deleted;

  CollectionItem({
    required this.id,
    required this.mediaType,
    this.barcode,
    required this.title,
    this.creator,
    this.publisherOrLabel,
    this.releaseYear,
    this.formatNotes,
    this.coverPath,
    required this.updatedAt,
    this.dirty = false,
    this.deleted = false,
  });

  Map<String, dynamic> toApiJson() => {
        'id': id,
        'media_type': mediaType,
        'barcode': barcode,
        'title': title,
        'creator': creator,
        'publisher_or_label': publisherOrLabel,
        'release_year': releaseYear,
        'format_notes': formatNotes,
        'raw_metadata': {},
      };

  Map<String, Object?> toDbMap() => {
        'id': id,
        'media_type': mediaType,
        'barcode': barcode,
        'title': title,
        'creator': creator,
        'publisher_or_label': publisherOrLabel,
        'release_year': releaseYear,
        'format_notes': formatNotes,
        'cover_path': coverPath,
        'updated_at': updatedAt,
        'dirty': dirty ? 1 : 0,
        'deleted': deleted ? 1 : 0,
      };

  factory CollectionItem.fromDbMap(Map<String, Object?> m) => CollectionItem(
        id: m['id'] as String,
        mediaType: m['media_type'] as String,
        barcode: m['barcode'] as String?,
        title: m['title'] as String,
        creator: m['creator'] as String?,
        publisherOrLabel: m['publisher_or_label'] as String?,
        releaseYear: m['release_year'] as int?,
        formatNotes: m['format_notes'] as String?,
        coverPath: m['cover_path'] as String?,
        updatedAt: m['updated_at'] as String,
        dirty: (m['dirty'] as int? ?? 0) == 1,
        deleted: (m['deleted'] as int? ?? 0) == 1,
      );

  factory CollectionItem.fromApiJson(Map<String, dynamic> j) => CollectionItem(
        id: j['id'] as String,
        mediaType: j['media_type'] as String,
        barcode: j['barcode'] as String?,
        title: j['title'] as String,
        creator: j['creator'] as String?,
        publisherOrLabel: j['publisher_or_label'] as String?,
        releaseYear: j['release_year'] as int?,
        formatNotes: j['format_notes'] as String?,
        coverPath: j['cover_path'] as String?,
        updatedAt: (j['updated_at'] ?? DateTime.now().toUtc().toIso8601String())
            .toString(),
        dirty: false,
        deleted: j['deleted_at'] != null,
      );
}
