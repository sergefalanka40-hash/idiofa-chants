import 'dart:io';

import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../db.dart';
import '../export.dart';
import '../models.dart';
import 'home.dart';
import 'song_form.dart';

Future<File> _passwordFile() async =>
    File(p.join((await getApplicationSupportDirectory()).path, 'admin.pass'));

Future<String> _readPassword() async {
  final f = await _passwordFile();
  return await f.exists() ? await f.readAsString() : 'Irsefa';
}

class _PasswordField extends StatefulWidget {
  const _PasswordField(this.label, this.onChanged);
  final String label;
  final ValueChanged<String> onChanged;
  @override
  State<_PasswordField> createState() => _PasswordFieldState();
}

class _PasswordFieldState extends State<_PasswordField> {
  bool hidden = true;

  @override
  Widget build(BuildContext context) => TextField(
        obscureText: hidden,
        autocorrect: false,
        enableSuggestions: false,
        onChanged: widget.onChanged,
        decoration: InputDecoration(
          labelText: widget.label,
          suffixIcon: IconButton(
            icon: Icon(hidden ? Icons.visibility : Icons.visibility_off),
            onPressed: () => setState(() => hidden = !hidden),
          ),
        ),
      );
}

class AdminScreen extends StatefulWidget {
  const AdminScreen({super.key});
  @override
  State<AdminScreen> createState() => _AdminScreenState();
}

class _AdminScreenState extends State<AdminScreen> {
  bool exporting = false;
  bool unlocked = false;
  String _typed = '';

  Future<void> _unlock() async {
    final ok = _typed.trim() == await _readPassword();
    if (!mounted) return;
    if (ok) {
      setState(() => unlocked = true);
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('Mot de passe correct')));
    } else {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('Mot de passe incorrect')));
    }
  }

  Future<void> _changePassword() async {
    var old = '';
    var next = '';
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Modifier le mot de passe'),
        content: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            _PasswordField('Ancien mot de passe', (v) => old = v),
            _PasswordField('Nouveau (4 caractères ou plus)', (v) => next = v),
          ]),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Annuler')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Enregistrer')),
        ],
      ),
    );
    if (ok != true) return;
    var message = 'Ancien mot de passe incorrect';
    if (old == await _readPassword()) {
      if (next.length < 4) {
        message = 'Nouveau mot de passe trop court';
      } else {
        await (await _passwordFile()).writeAsString(next, flush: true);
        message = 'Mot de passe modifié';
      }
    }
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
  }

  Widget _lockScreen() => Scaffold(
        appBar: AppBar(title: const Text('Administration')),
        body: ListView(padding: const EdgeInsets.all(24), children: [
          _PasswordField('Mot de passe', (v) => _typed = v),
          const SizedBox(height: 16),
          FilledButton(onPressed: _unlock, child: const Text('Entrer')),
        ]),
      );

  Future<void> _export() async {
    setState(() => exporting = true);
    try {
      await exportLibrary();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('Export impossible : $e')));
      }
    }
    if (mounted) setState(() => exporting = false);
  }

  /// Ouvre le formulaire et publie dès que le chant est enregistré.
  Future<void> _edit(SongForm form) async {
    final saved = await Navigator.push<bool>(
        context, MaterialPageRoute<bool>(builder: (_) => form));
    if (saved == true && mounted) await _publish();
  }

  bool _again = false; // un changement est arrivé pendant une publication

  Future<String?> _askKey([String initial = '']) {
    var text = initial;
    var hidden = true;
    return showDialog<String>(
      context: context,
      builder: (c) => StatefulBuilder(
        builder: (c, refresh) => AlertDialog(
          title: const Text('Clé GitHub (pas le mot de passe)'),
          content: TextFormField(
            initialValue: initial,
            autofocus: true,
            autocorrect: false,
            enableSuggestions: false,
            obscureText: hidden,
            onChanged: (v) => text = v,
            decoration: InputDecoration(
              suffixIcon: IconButton(
                tooltip: hidden ? 'Voir la clé' : 'Cacher la clé',
                icon: Icon(hidden ? Icons.visibility : Icons.visibility_off),
                onPressed: () => refresh(() => hidden = !hidden),
              ),
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c), child: const Text('Annuler')),
            FilledButton(
                onPressed: () => Navigator.pop(c, text.trim()),
                child: const Text('Enregistrer')),
          ],
        ),
      ),
    );
  }

  bool _isGithubKey(String key) {
    if (key.startsWith('github_pat_') || key.startsWith('ghp_')) return true;
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('Ce n\'est pas une clé GitHub. Elle commence par github_pat_')));
    }
    return false;
  }

  Future<void> _changeKey() async {
    final current = await readPublishKey() ?? '';
    if (!mounted) return;
    final key = await _askKey(current);
    if (key == null || key.isEmpty || !_isGithubKey(key)) return;
    await savePublishKey(key);
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(const SnackBar(content: Text('Clé enregistrée')));
  }

  Future<void> _publish() async {
    if (exporting) {
      _again = true;
      return;
    }
    var key = await readPublishKey();
    if (key == null || key.isEmpty) {
      if (!mounted) return;
      key = await _askKey();
      if (key == null || key.isEmpty || !_isGithubKey(key)) return;
      await savePublishKey(key);
    }
    if (!mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    setState(() => exporting = true);
    var message = 'Publication réussie';
    try {
      do {
        _again = false;
        await publishLibrary(key);
      } while (_again);
    } on SocketException {
      message = 'Pas de connexion Internet. Touchez Publier plus tard.';
    } catch (e) {
      message = 'Publication impossible : $e';
    }
    messenger.showSnackBar(SnackBar(content: Text(message)));
    if (mounted) setState(() => exporting = false);
  }

  Future<void> _delete(Song s) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Supprimer ce chant ?'),
        content: Text(s.title),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Annuler')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Supprimer')),
        ],
      ),
    );
    if (ok != true) return;
    await Library.instance.deleteSong(s.id);
    if (mounted) await _publish();
  }

  @override
  Widget build(BuildContext context) => !unlocked
      ? _lockScreen()
      : Scaffold(
        appBar: AppBar(title: const Text('Administration'), actions: [
          IconButton(
            tooltip: 'Modifier le mot de passe',
            icon: const Icon(Icons.lock_reset),
            onPressed: _changePassword,
          ),
          IconButton(
            tooltip: 'Modifier la clé',
            icon: const Icon(Icons.key),
            onPressed: _changeKey,
          ),
          IconButton(
            tooltip: 'Catégories et langues',
            icon: const Icon(Icons.category),
            onPressed: () => push(context, const ReferencesScreen()),
          ),
          IconButton(
            tooltip: 'Exporter la bibliothèque',
            icon: const Icon(Icons.ios_share),
            onPressed: exporting ? null : _export,
          ),
        ]),
        floatingActionButton: FloatingActionButton.extended(
          onPressed: () => _edit(const SongForm()),
          icon: const Icon(Icons.add),
          label: const Text('Ajouter'),
        ),
        body: LibraryBuilder<List<Song>>(
          load: Library.instance.songs,
          builder: (context, songs) {
            final groups = <String, int>{};
            for (final s in songs) {
              final k = '${s.language} · ${s.category}';
              groups[k] = (groups[k] ?? 0) + 1;
            }
            return ListView(padding: const EdgeInsets.only(bottom: 90), children: [
              if (exporting) const LinearProgressIndicator(),
              Padding(
                padding: const EdgeInsets.all(12),
                child: FilledButton.icon(
                  onPressed: exporting ? null : _publish,
                  icon: const Icon(Icons.cloud_upload),
                  label: const Text('Publier'),
                ),
              ),
              ListTile(title: Text('${songs.length} chant(s) au total')),
              for (final g in groups.entries) ListTile(dense: true, title: Text('${g.key} : ${g.value}')),
              const Divider(),
              for (final s in songs)
                ListTile(
                  title: Text(s.title),
                  subtitle: Text('${s.subcategory} · ${s.language}'),
                  onTap: () => _edit(SongForm(song: s)),
                  trailing: PopupMenuButton<String>(
                    icon: const Icon(Icons.more_vert),
                    onSelected: (choice) {
                      if (choice == 'edit') _edit(SongForm(song: s));
                      if (choice == 'copy') _edit(SongForm(song: s, copy: true));
                      if (choice == 'delete') _delete(s);
                    },
                    itemBuilder: (_) => const [
                      PopupMenuItem(value: 'edit', child: Text('Modifier')),
                      PopupMenuItem(value: 'copy', child: Text('Dupliquer')),
                      PopupMenuItem(value: 'delete', child: Text('Supprimer')),
                    ],
                  ),
                ),
            ]);
          },
        ),
      );
}

class ReferencesScreen extends StatelessWidget {
  const ReferencesScreen({super.key});

  Future<void> _edit(BuildContext context, String table,
      {Map<String, Object?>? item, String? categoryId}) async {
    var text = (item?['name'] as String?) ?? '';
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(item == null ? 'Ajouter' : 'Renommer'),
        content: TextFormField(initialValue: text, autofocus: true, onChanged: (v) => text = v),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Annuler')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('OK')),
        ],
      ),
    );
    if (ok != true || text.trim().isEmpty) return;
    if (item == null) {
      await Library.instance.addReference(table, text.trim(), categoryId: categoryId);
    } else {
      await Library.instance.renameReference(table, item['id'] as String, text.trim());
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('Catégories et langues')),
        body: LibraryBuilder<List<List<Map<String, Object?>>>>(
          load: () => Future.wait([
            Library.instance.languages(),
            Library.instance.categories(),
            Library.instance.subcategories(),
          ]),
          builder: (context, data) {
            Widget add(String label, String table, [String? categoryId]) => ListTile(
                  leading: const Icon(Icons.add),
                  title: Text(label),
                  onTap: () => _edit(context, table, categoryId: categoryId),
                );
            Widget row(String table, Map<String, Object?> item) => ListTile(
                  title: Text(item['name'] as String),
                  trailing: const Icon(Icons.edit, size: 18),
                  onTap: () => _edit(context, table, item: item),
                );
            return ListView(children: [
              ExpansionTile(title: const Text('Langues'), children: [
                for (final l in data[0]) row('languages', l),
                add('Nouvelle langue', 'languages'),
              ]),
              for (final c in data[1])
                ExpansionTile(title: Text(c['name'] as String), children: [
                  for (final s in data[2].where((s) => s['category_id'] == c['id']))
                    row('subcategories', s),
                  add('Nouvelle sous-catégorie', 'subcategories', c['id'] as String),
                ]),
              add('Nouvelle catégorie', 'categories'),
            ]);
          },
        ),
      );
}
