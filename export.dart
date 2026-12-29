import 'dart:convert';
import 'dart:io';

import 'package:archive/archive_io.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import 'db.dart';

/// Contenu de library.json. Remplit [audios] : nom du MP3 -> chemin sur le téléphone.
Future<List<int>> _libraryJson(Map<String, String> audios) async {
  final lib = Library.instance;
  final songs = <Map<String, Object?>>[];
  for (final s in await lib.songs()) {
    var audio = s.audioPath;
    if (!s.audioIsAsset) {
      final name = p.basename(s.audioPath);
      audio = 'assets/audio/$name';
      audios[name] = s.audioPath;
    }
    songs.add({
      'id': s.id,
      'title': s.title,
      'author': s.author,
      'language': s.languageId,
      'subcategory': s.subcategoryId,
      'audio': audio,
      'durationMs': s.durationMs,
      'addedAt': s.addedAt,
      'info': s.info,
      'lines': [
        for (final l in await lib.lines(s.id)) {'text': l.text, 'startMs': l.startMs}
      ],
    });
  }
  final subs = await lib.subcategories();
  final removed = await lib.db.query('songs', columns: ['id'], where: 'deleted=1');
  return utf8.encode(const JsonEncoder.withIndent('  ').convert({
    'version': DateTime.now().millisecondsSinceEpoch ~/ 60000,
    'languages': await lib.languages(),
    'categories': [
      for (final c in await lib.categories())
        {
          'id': c['id'],
          'name': c['name'],
          'subcategories': [
            for (final s in subs.where((s) => s['category_id'] == c['id']))
              {'id': s['id'], 'name': s['name']}
          ],
        }
    ],
    'songs': songs,
    'removed': [for (final r in removed) r['id']],
  }));
}

/// Crée un ZIP (library.json + nouveaux MP3) à intégrer à la prochaine version
/// avec tools/importer.py.
Future<void> exportLibrary() async {
  final tmp = (await getTemporaryDirectory()).path;
  final zipPath = p.join(tmp, 'idiofa-export.zip');
  final zip = ZipFileEncoder()..create(zipPath);
  final audios = <String, String>{};
  final bytes = await _libraryJson(audios);
  for (final a in audios.entries) {
    await zip.addFile(File(a.value), 'audio/${a.key}');
  }
  zip.addArchiveFile(ArchiveFile('library.json', bytes.length, bytes));
  await zip.close();
  await Share.shareXFiles([XFile(zipPath)], text: 'Bibliothèque Idiofa-Chante');
}

const _api = 'https://api.github.com/repos/sergefalanka40-hash/idiofa-chants/contents';

Future<File> _keyFile() async =>
    File(p.join((await getApplicationSupportDirectory()).path, 'publication.key'));

/// Clé GitHub enregistrée sur ce téléphone seulement (null si absente).
Future<String?> readPublishKey() async {
  final f = await _keyFile();
  return await f.exists() ? (await f.readAsString()).trim() : null;
}

Future<void> savePublishKey(String key) async =>
    (await _keyFile()).writeAsString(key.replaceAll(RegExp(r'\s'), ''), flush: true);

/// Envoie library.json et les nouveaux MP3 dans le dépôt public.
Future<void> publishLibrary(String key) async {
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 20);
  try {
    Future<dynamic> call(String method, String name, [Map<String, Object?>? body]) async {
      final request =
          await client.openUrl(method, Uri.parse(name.isEmpty ? _api : '$_api/${Uri.encodeComponent(name)}'));
      request.headers.set('Authorization', 'Bearer $key');
      request.headers.set('Accept', 'application/vnd.github+json');
      request.headers.set('User-Agent', 'Idiofa-Chante');
      if (body != null) {
        final data = utf8.encode(jsonEncode(body));
        request.headers.contentType = ContentType.json;
        request.contentLength = data.length;
        request.add(data);
      }
      final response = await request.close();
      final text = await response.transform(utf8.decoder).join();
      final code = response.statusCode;
      if (code >= 300) {
        // La clé n'est jamais effacée : on la remplace avec le bouton clé.
        var detail = '';
        try {
          detail = '${(jsonDecode(text) as Map)['message']}';
        } catch (_) {}
        final why = code == 401
            ? 'clé incorrecte, supprimée ou remplacée'
            : (code == 403 || code == 404)
                ? 'la clé ne peut pas écrire dans idiofa-chants'
                : 'envoi refusé';
        throw 'GitHub $code : $why. $detail';
      }
      return jsonDecode(text);
    }

    final online = {for (final f in await call('GET', '') as List) f['name'] as String: f};

    Future<void> put(String name, List<int> bytes) async {
      await call('PUT', name, {
        'message': 'Publication : $name',
        'content': base64Encode(bytes),
        if (online[name] != null) 'sha': online[name]['sha'],
      });
    }

    final audios = <String, String>{};
    final json = await _libraryJson(audios);
    for (final a in audios.entries) {
      final file = File(a.value);
      if (online[a.key]?['size'] == await file.length()) continue; // déjà en ligne
      await put(a.key, await file.readAsBytes());
    }
    await put('library.json', json); // en dernier : les MP3 sont déjà là
  } finally {
    client.close();
  }
}
