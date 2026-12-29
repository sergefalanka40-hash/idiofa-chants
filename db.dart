import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqflite/sqflite.dart';

import 'models.dart';

/// Base locale. Les favoris et les chants ajoutés sur le téléphone
/// sont conservés lors des mises à jour de l'application.
class Library extends ChangeNotifier {
  Library._();
  static final Library instance = Library._();
  late Database db;

  Future<void> open() async {
    db = await openDatabase(
      p.join(await getDatabasesPath(), 'idiofa.db'),
      version: 1,
      onCreate: (d, _) async {
        for (final sql in [
          'CREATE TABLE meta(key TEXT PRIMARY KEY, value TEXT)',
          'CREATE TABLE languages(id TEXT PRIMARY KEY, name TEXT NOT NULL)',
          'CREATE TABLE categories(id TEXT PRIMARY KEY, name TEXT NOT NULL, position INTEGER)',
          'CREATE TABLE subcategories(id TEXT PRIMARY KEY, category_id TEXT NOT NULL, name TEXT NOT NULL, position INTEGER)',
          'CREATE TABLE authors(id INTEGER PRIMARY KEY AUTOINCREMENT, name TEXT NOT NULL UNIQUE)',
          'CREATE TABLE songs(id TEXT PRIMARY KEY, title TEXT NOT NULL, title_search TEXT NOT NULL, '
              'author_id INTEGER, language_id TEXT NOT NULL, subcategory_id TEXT NOT NULL, '
              'audio_path TEXT NOT NULL, audio_is_asset INTEGER NOT NULL, duration_ms INTEGER, '
              'added_at TEXT, info TEXT, source TEXT, modified INTEGER DEFAULT 0, deleted INTEGER DEFAULT 0)',
          'CREATE TABLE lines(song_id TEXT, position INTEGER, text TEXT, start_ms INTEGER, PRIMARY KEY(song_id, position))',
          'CREATE TABLE favorites(song_id TEXT PRIMARY KEY)',
          'CREATE INDEX idx_songs_sub ON songs(subcategory_id)',
          'CREATE INDEX idx_songs_title ON songs(title_search)',
        ]) {
          await d.execute(sql);
        }
      },
    );
    await _applyBundled();
  }

  Future<int> get libraryVersion async {
    final r = await db.query('meta', where: "key='library_version'");
    return r.isEmpty ? 0 : int.parse(r.first['value'] as String);
  }

  /// Applique assets/data/library.json quand sa version augmente.
  Future<void> _applyBundled() async {
    final data = jsonDecode(await rootBundle.loadString('assets/data/library.json'))
        as Map<String, dynamic>;
    final version = data['version'] as int;
    if (version <= await libraryVersion) return;
    await _apply(data, const {}, 'library_version');
  }

  /// Dépôt public qui contient library.json et les MP3 des nouveaux chants.
  static const updateBase =
      'https://raw.githubusercontent.com/sergefalanka40-hash/idiofa-chants/main/';

  /// library.json passe par l'API GitHub : cache d'environ 1 minute au lieu de 5.
  static const listUrl =
      'https://api.github.com/repos/sergefalanka40-hash/idiofa-chants/contents/library.json';

  Future<int>? _updating;

  /// Télécharge les nouveaux chants un par un. Retourne leur nombre.
  /// Un second appel rejoint la mise à jour en cours.
  Future<int> updateFromInternet() =>
      _updating ??= _update().whenComplete(() => _updating = null);

  Future<int> _update() async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 20);
    try {
      Future<List<int>> get(String name) async {
        final request = await client.getUrl(Uri.parse('$updateBase${Uri.encodeComponent(name)}'));
        final response = await request.close();
        if (response.statusCode != 200) throw 'Fichier introuvable : $name';
        return response.fold<List<int>>(<int>[], (all, part) => all..addAll(part));
      }

      Future<List<int>> latestList() async {
        try {
          final request = await client.getUrl(Uri.parse(listUrl));
          request.headers.set('Accept', 'application/vnd.github.raw+json');
          request.headers.set('User-Agent', 'Idiofa-Chante');
          final response = await request.close();
          final bytes = await response
              .fold<List<int>>(<int>[], (all, part) => all..addAll(part));
          if (response.statusCode == 200) return bytes;
        } catch (_) {}
        return get('library.json'); // secours (limite de l'API atteinte, etc.)
      }

      final data = jsonDecode(utf8.decode(await latestList())) as Map<String, dynamic>;
      final seen = await db.query('meta', where: "key='mirror_version'");
      if (seen.isNotEmpty && seen.first['value'] == '${data['version']}') return 0;

      final dir = Directory(p.join((await getApplicationDocumentsDirectory()).path, 'remote'));
      await dir.create(recursive: true);
      // Reprend le fichier .part là où la connexion s'est coupée.
      Future<void> download(String name, File file) async {
        final part = File('${file.path}.part');
        final start = await part.exists() ? await part.length() : 0;
        final request = await client.getUrl(Uri.parse('$updateBase${Uri.encodeComponent(name)}'));
        request.headers.set('Accept-Encoding', 'identity');
        if (start > 0) request.headers.set('Range', 'bytes=$start-');
        final response = await request.close().timeout(const Duration(seconds: 30));
        if (response.statusCode != 200 && response.statusCode != 206) {
          if (response.statusCode == 416) await part.delete();
          throw 'Fichier indisponible : $name';
        }
        final sink = part.openWrite(
            mode: response.statusCode == 206 ? FileMode.append : FileMode.write);
        try {
          await sink.addStream(response.timeout(const Duration(seconds: 30)));
        } finally {
          await sink.close();
        }
        await part.rename(file.path);
      }

      final known = {for (final r in await db.query('songs', columns: ['id'])) r['id']};
      var added = 0;
      // D'abord les catégories et les suppressions (aucun téléchargement).
      await _apply(data, const {}, 'mirror_version', only: const [], done: false);
      notifyListeners();
      // Puis les chants un par un, dans l'ordre : chacun apparaît dès qu'il est reçu.
      for (final s in data['songs'] as List) {
        final audio = s['audio'] as String;
        final files = <String, String>{};
        var bundled = true;
        try {
          await rootBundle.load(audio); // déjà dans l'application
        } catch (_) {
          bundled = false;
        }
        if (!bundled) {
          final name = p.basename(audio);
          final file = File(p.join(dir.path, name));
          for (var attempt = 1; !await file.exists(); attempt++) {
            try {
              await download(name, file);
            } catch (_) {
              if (attempt >= 3) rethrow; // la prochaine mise à jour reprendra ici
              await Future.delayed(const Duration(seconds: 3));
            }
          }
          files[audio] = file.path;
        }
        await _apply(data, files, 'mirror_version', only: [s], done: false);
        if (!known.contains(s['id'])) added++;
        notifyListeners();
      }
      await _apply(data, const {}, 'mirror_version', only: const []);
      notifyListeners();
      return added;
    } finally {
      client.close();
    }
  }

  Future<void> _apply(
      Map<String, dynamic> data, Map<String, String> files, String versionKey,
      {List? only, bool done = true}) async {
    await db.transaction((t) async {
      const replace = ConflictAlgorithm.replace;
      for (final l in data['languages'] as List) {
        await t.insert('languages', {'id': l['id'], 'name': l['name']}, conflictAlgorithm: replace);
      }
      var i = 0;
      for (final c in data['categories'] as List) {
        await t.insert('categories', {'id': c['id'], 'name': c['name'], 'position': i++},
            conflictAlgorithm: replace);
        var j = 0;
        for (final s in c['subcategories'] as List) {
          await t.insert('subcategories',
              {'id': s['id'], 'category_id': c['id'], 'name': s['name'], 'position': j++},
              conflictAlgorithm: replace);
        }
      }
      for (final s in only ?? data['songs'] as List) {
        final old = await t.query('songs', where: 'id=?', whereArgs: [s['id']]);
        // En ligne : la liste publiée fait foi (un chant republié revient).
        if (old.isNotEmpty &&
            (old.first['modified'] == 1 ||
                (versionKey != 'mirror_version' && old.first['deleted'] == 1))) continue;
        await _write(t,
            id: s['id'],
            title: s['title'],
            author: s['author'],
            languageId: s['language'],
            subcategoryId: s['subcategory'],
            audioPath: files[s['audio']] ?? s['audio'],
            audioIsAsset: !files.containsKey(s['audio']),
            durationMs: s['durationMs'] ?? 0,
            addedAt: s['addedAt'] ?? '',
            info: s['info'] ?? '',
            source: 'bundled',
            modified: false,
            lines: [for (final l in s['lines'] as List) LyricLine(l['text'], l['startMs'])]);
      }
      for (final id in (data['removed'] as List? ?? const [])) {
        await t.update('songs', {'deleted': 1}, where: 'id=? AND modified=0', whereArgs: [id]);
      }
      // Miroir : un chant absent de la liste publiée disparaît du téléphone.
      // Les chants créés sur ce téléphone (modified=1) sont gardés.
      if (versionKey == 'mirror_version') {
        final ids = [for (final s in data['songs'] as List) s['id']];
        await t.update('songs', {'deleted': 1},
            where: ids.isEmpty
                ? 'modified=0'
                : 'modified=0 AND id NOT IN (${List.filled(ids.length, '?').join(',')})',
            whereArgs: ids);
      }
      if (done) {
        await t.insert('meta', {'key': versionKey, 'value': '${data['version']}'},
            conflictAlgorithm: replace);
      }
    });
  }

  Future<void> _write(
    DatabaseExecutor t, {
    required String id,
    required String title,
    required String author,
    required String languageId,
    required String subcategoryId,
    required String audioPath,
    required bool audioIsAsset,
    required int durationMs,
    required String addedAt,
    required String info,
    required String source,
    required bool modified,
    required List<LyricLine> lines,
  }) async {
    await t.insert('authors', {'name': author}, conflictAlgorithm: ConflictAlgorithm.ignore);
    final a = await t.query('authors', where: 'name=?', whereArgs: [author]);
    await t.insert(
        'songs',
        {
          'id': id,
          'title': title,
          'title_search': normalize(title),
          'author_id': a.first['id'],
          'language_id': languageId,
          'subcategory_id': subcategoryId,
          'audio_path': audioPath,
          'audio_is_asset': audioIsAsset ? 1 : 0,
          'duration_ms': durationMs,
          'added_at': addedAt,
          'info': info,
          'source': source,
          'modified': modified ? 1 : 0,
          'deleted': 0,
        },
        conflictAlgorithm: ConflictAlgorithm.replace);
    await t.delete('lines', where: 'song_id=?', whereArgs: [id]);
    final batch = t.batch();
    for (var i = 0; i < lines.length; i++) {
      batch.insert('lines',
          {'song_id': id, 'position': i, 'text': lines[i].text, 'start_ms': lines[i].startMs});
    }
    await batch.commit(noResult: true);
  }

  /// Enregistrement depuis l'espace administrateur.
  Future<void> saveSong({
    String? id,
    Song? previous,
    required String title,
    required String author,
    required String languageId,
    required String subcategoryId,
    required String audioPath,
    required bool audioIsAsset,
    required int durationMs,
    required String info,
    required List<LyricLine> lines,
  }) async {
    await db.transaction((t) => _write(t,
        id: id ?? 'local-${DateTime.now().microsecondsSinceEpoch}',
        title: title,
        author: author,
        languageId: languageId,
        subcategoryId: subcategoryId,
        audioPath: audioPath,
        audioIsAsset: audioIsAsset,
        durationMs: durationMs,
        addedAt: previous?.addedAt ?? DateTime.now().toIso8601String().substring(0, 10),
        info: info,
        source: previous?.source ?? 'local',
        modified: true,
        lines: lines));
    notifyListeners();
  }

  Future<void> deleteSong(String id) async {
    await db.update('songs', {'deleted': 1, 'modified': 1}, where: 'id=?', whereArgs: [id]);
    notifyListeners();
  }

  Future<List<Song>> songs({String? subcategoryId, String? search, bool favorites = false}) async {
    final where = ['s.deleted=0'];
    final args = <Object>[];
    if (subcategoryId != null) {
      where.add('s.subcategory_id=?');
      args.add(subcategoryId);
    }
    if (search != null && search.isNotEmpty) {
      where.add('instr(s.title_search, ?) > 0');
      args.add(normalize(search));
    }
    if (favorites) where.add('s.id IN (SELECT song_id FROM favorites)');
    final rows = await db.rawQuery(
        'SELECT s.*, a.name AS author, l.name AS language, sc.name AS subcategory, c.name AS category '
        'FROM songs s LEFT JOIN authors a ON a.id=s.author_id '
        'LEFT JOIN languages l ON l.id=s.language_id '
        'LEFT JOIN subcategories sc ON sc.id=s.subcategory_id '
        'LEFT JOIN categories c ON c.id=sc.category_id '
        'WHERE ${where.join(' AND ')} ORDER BY s.title_search',
        args);
    return rows.map(Song.fromRow).toList();
  }

  Future<List<LyricLine>> lines(String songId) async {
    final rows = await db.query('lines', where: 'song_id=?', whereArgs: [songId], orderBy: 'position');
    return [for (final r in rows) LyricLine(r['text'] as String, r['start_ms'] as int?)];
  }

  Future<bool> isFavorite(String id) async =>
      (await db.query('favorites', where: 'song_id=?', whereArgs: [id])).isNotEmpty;

  Future<void> toggleFavorite(String id) async {
    if (await isFavorite(id)) {
      await db.delete('favorites', where: 'song_id=?', whereArgs: [id]);
    } else {
      await db.insert('favorites', {'song_id': id});
    }
    notifyListeners();
  }

  Future<List<Map<String, Object?>>> categories() => db.query('categories', orderBy: 'position, name');
  Future<List<Map<String, Object?>>> subcategories([String? categoryId]) => db.query('subcategories',
      where: categoryId == null ? null : 'category_id=?',
      whereArgs: categoryId == null ? null : [categoryId],
      orderBy: 'category_id, position, name');
  Future<List<Map<String, Object?>>> languages() => db.query('languages', orderBy: 'name');

  /// Ajoute une ligne dans languages, categories ou subcategories.
  Future<void> addReference(String table, String name, {String? categoryId}) async {
    await db.insert(table, {
      'id': 'local-${DateTime.now().microsecondsSinceEpoch}',
      'name': name,
      if (table != 'languages') 'position': 1000,
      if (categoryId != null) 'category_id': categoryId,
    });
    notifyListeners();
  }

  Future<void> renameReference(String table, String id, String name) async {
    await db.update(table, {'name': name}, where: 'id=?', whereArgs: [id]);
    notifyListeners();
  }
}
