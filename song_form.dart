import 'dart:io';

import 'package:archive/archive_io.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../db.dart';
import '../models.dart';
import '../player.dart';
import 'sync_screen.dart';

class SongForm extends StatefulWidget {
  final Song? song;
  final bool copy; // duplication dans une autre catégorie
  const SongForm({super.key, this.song, this.copy = false});
  @override
  State<SongForm> createState() => _SongFormState();
}

class _SongFormState extends State<SongForm> {
  final form = GlobalKey<FormState>();
  late final title = TextEditingController(text: widget.song?.title);
  late final author = TextEditingController(text: widget.song?.author);
  late final info = TextEditingController(text: widget.song?.info);
  final lyrics = TextEditingController();
  List<LyricLine> synced = [];
  List<Map<String, Object?>> categories = [], subs = [], languages = [];
  String? categoryId, subId, languageId, audioPath;
  bool audioIsAsset = false, loading = true, saving = false;
  int durationMs = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final lib = Library.instance;
    categories = await lib.categories();
    subs = await lib.subcategories();
    languages = await lib.languages();
    final s = widget.song;
    if (s != null) {
      languageId = s.languageId;
      subId = s.subcategoryId;
      categoryId =
          subs.firstWhere((e) => e['id'] == subId)['category_id'] as String;
      audioPath = s.audioPath;
      audioIsAsset = s.audioIsAsset;
      durationMs = s.durationMs;
      synced = await lib.lines(s.id);
      lyrics.text = synced.map((l) => l.text).join('\n');
    } else {
      languageId = languages.any((l) => l['id'] == 'kg') ? 'kg' : null;
    }
    if (mounted) setState(() => loading = false);
  }

  /// Phrases du texte saisi, en gardant les temps des phrases inchangées.
  List<LyricLine> _lines() {
    final texts =
        lyrics.text.split('\n').map((t) => t.trim()).where((t) => t.isNotEmpty).toList();
    final sameCount = texts.length == synced.length;
    final used = <int>{};
    return [
      for (var i = 0; i < texts.length; i++)
        () {
          var j = -1;
          if (sameCount) {
            j = i; // correction d'orthographe : mêmes temps
          } else {
            for (var k = 0; k < synced.length; k++) {
              if (!used.contains(k) && synced[k].text == texts[i]) {
                j = k;
                used.add(k);
                break;
              }
            }
          }
          return LyricLine(texts[i], j < 0 ? null : synced[j].startMs);
        }()
    ];
  }

  void _message(String m) =>
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(m)));

  /// Extrait un MP3 d'un ZIP vers [dest]. Retourne false si rien n'est choisi.
  Future<bool> _unzip(XFile file, String dest) async {
    final zip = ZipDecoder().decodeBytes(await file.readAsBytes());
    final songs =
        zip.files.where((f) => f.isFile && f.name.toLowerCase().endsWith('.mp3')).toList();
    if (songs.isEmpty) {
      if (mounted) _message('Aucun MP3 dans ce ZIP.');
      return false;
    }
    if (!mounted) return false;
    final chosen = songs.length == 1
        ? songs.first
        : await showDialog<ArchiveFile>(
            context: context,
            builder: (c) => SimpleDialog(title: const Text('Choisir le chant'), children: [
              for (final f in songs)
                SimpleDialogOption(onPressed: () => Navigator.pop(c, f), child: Text(f.name)),
            ]),
          );
    if (chosen == null) return false;
    await File(dest).writeAsBytes(chosen.content as List<int>);
    return true;
  }

  Future<void> _pickAudio() async {
    const type = XTypeGroup(
        label: 'MP3 ou ZIP',
        extensions: ['mp3', 'zip'],
        mimeTypes: ['audio/mpeg', 'application/zip']);
    final file = await openFile(acceptedTypeGroups: [type]);
    if (file == null) return;
    try {
      final dir = Directory(p.join((await getApplicationDocumentsDirectory()).path, 'audio'));
      await dir.create(recursive: true);
      final dest = p.join(dir.path, '${DateTime.now().microsecondsSinceEpoch}.mp3');
      if (file.name.toLowerCase().endsWith('.zip')) {
        if (!await _unzip(file, dest)) return;
      } else {
        await file.saveTo(dest);
      }
      final audio = await _compress(dest);
      final d = await PlayerController.instance.load(audio, false);
      if (!mounted) return;
      setState(() {
        audioPath = audio;
        audioIsAsset = false;
        durationMs = d;
      });
    } catch (e) {
      if (mounted) _message('Fichier audio illisible : $e');
    }
  }

  /// Réduit le fichier (AAC 64 kbps mono). Garde l'original si impossible.
  Future<String> _compress(String source) async {
    final target = '${p.withoutExtension(source)}.m4a';
    setState(() => saving = true);
    _message('Compression en cours, patientez…');
    var result = source;
    try {
      await const MethodChannel('idiofa/audio')
          .invokeMethod('compress', {'src': source, 'dst': target});
      final before = await File(source).length();
      final after = await File(target).length();
      if (after < before) {
        await File(source).delete();
        result = target;
        if (mounted) {
          _message('Compressé : ${(before / 1048576).toStringAsFixed(1)} Mo → '
              '${(after / 1048576).toStringAsFixed(1)} Mo');
        }
      } else {
        await File(target).delete();
        if (mounted) _message('Fichier déjà léger : original gardé.');
      }
    } catch (e) {
      if (mounted) _message('Compression impossible, original gardé : $e');
    }
    if (mounted) setState(() => saving = false);
    return result;
  }

  Future<void> _sync() async {
    final lines = _lines();
    if (audioPath == null || lines.isEmpty) {
      _message("Ajoutez d'abord le fichier audio et les paroles.");
      return;
    }
    final result = await Navigator.push<List<LyricLine>>(
      context,
      MaterialPageRoute(
          builder: (_) => SyncScreen(audioPath: audioPath!, isAsset: audioIsAsset, lines: lines)),
    );
    if (result != null && mounted) setState(() => synced = result);
  }

  Future<void> _save() async {
    if (!form.currentState!.validate()) return;
    if (audioPath == null) {
      _message('Le fichier audio est obligatoire.');
      return;
    }
    setState(() => saving = true);
    try {
      await Library.instance.saveSong(
        id: widget.copy ? null : widget.song?.id,
        previous: widget.copy ? null : widget.song,
        title: title.text.trim(),
        author: author.text.trim(),
        languageId: languageId!,
        subcategoryId: subId!,
        audioPath: audioPath!,
        audioIsAsset: audioIsAsset,
        durationMs: durationMs,
        info: info.text.trim(),
        lines: _lines(),
      );
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (!mounted) return;
      setState(() => saving = false);
      _message('Enregistrement impossible : $e');
    }
  }

  String? _required(String? v) => (v == null || v.trim().isEmpty) ? 'Obligatoire' : null;

  Widget _choice(String label, List<Map<String, Object?>> items, String? value,
          ValueChanged<String?> onChanged) =>
      DropdownButtonFormField<String>(
        key: ValueKey('$label$categoryId'),
        initialValue: value,
        isExpanded: true,
        decoration: InputDecoration(labelText: label),
        validator: _required,
        items: [
          for (final i in items)
            DropdownMenuItem(value: i['id'] as String, child: Text(i['name'] as String)),
        ],
        onChanged: onChanged,
      );

  @override
  Widget build(BuildContext context) {
    final marked = _lines().where((l) => l.startMs != null).length;
    return Scaffold(
      appBar: AppBar(
          title: Text(widget.copy
              ? 'Dupliquer le chant'
              : widget.song == null
                  ? 'Nouveau chant'
                  : 'Modifier le chant')),
      body: loading
          ? const Center(child: CircularProgressIndicator())
          : Form(
              key: form,
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(16),
                child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  TextFormField(
                      controller: title,
                      validator: _required,
                      decoration: const InputDecoration(labelText: 'Titre')),
                  TextFormField(
                      controller: author,
                      validator: _required,
                      decoration: const InputDecoration(labelText: 'Auteur')),
                  _choice('Langue', languages, languageId, (v) => setState(() => languageId = v)),
                  _choice('Rubrique', categories, categoryId, (v) {
                    setState(() {
                      categoryId = v;
                      subId = null;
                    });
                  }),
                  _choice('Partie de la messe ou célébration',
                      subs.where((s) => s['category_id'] == categoryId).toList(), subId,
                      (v) => setState(() => subId = v)),
                  TextFormField(
                      controller: info,
                      decoration:
                          const InputDecoration(labelText: 'Informations complémentaires')),
                  const SizedBox(height: 16),
                  OutlinedButton.icon(
                    onPressed: _pickAudio,
                    icon: const Icon(Icons.audio_file),
                    label: Text(audioPath == null
                        ? 'Importer un MP3 ou un ZIP'
                        : 'Remplacer l\'audio (${formatMs(durationMs)})'),
                  ),
                  const SizedBox(height: 16),
                  TextFormField(
                    controller: lyrics,
                    validator: _required,
                    minLines: 6,
                    maxLines: null,
                    onChanged: (_) => setState(() {}),
                    decoration: const InputDecoration(
                        labelText: 'Paroles (une phrase par ligne)', border: OutlineInputBorder()),
                  ),
                  const SizedBox(height: 8),
                  OutlinedButton.icon(
                    onPressed: _sync,
                    icon: const Icon(Icons.timer),
                    label: Text('Synchroniser ($marked/${_lines().length})'),
                  ),
                  const SizedBox(height: 16),
                  FilledButton(
                      onPressed: saving ? null : _save, child: const Text('Enregistrer')),
                ]),
              ),
            ),
    );
  }
}
