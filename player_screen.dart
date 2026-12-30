import 'package:flutter/material.dart';
import 'package:just_audio/just_audio.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../db.dart';
import '../models.dart';
import '../player.dart';

class PlayerScreen extends StatefulWidget {
  const PlayerScreen({super.key});
  @override
  State<PlayerScreen> createState() => _PlayerScreenState();
}

class _PlayerScreenState extends State<PlayerScreen> {
  final pc = PlayerController.instance;
  double fontSize = 20;
  String? songId;
  List<LyricLine> lines = [];
  List<GlobalKey> keys = [];
  bool favorite = false;
  int lastActive = -1;

  @override
  void initState() {
    super.initState();
    pc.addListener(_refresh);
    SharedPreferences.getInstance().then((p) {
      if (mounted) setState(() => fontSize = p.getDouble('fontSize') ?? 20);
    });
    _refresh();
  }

  @override
  void dispose() {
    pc.removeListener(_refresh);
    super.dispose();
  }

  Future<void> _refresh() async {
    final song = pc.current;
    if (song == null) return;
    if (song.id == songId) {
      if (mounted) setState(() {});
      return;
    }
    songId = song.id;
    final l = await Library.instance.lines(song.id);
    final f = await Library.instance.isFavorite(song.id);
    if (!mounted || songId != song.id) return;
    setState(() {
      lines = l;
      keys = List.generate(l.length, (_) => GlobalKey());
      favorite = f;
      lastActive = -1;
    });
  }

  void _follow(int active) {
    if (active == lastActive) return;
    lastActive = active;
    if (active < 0) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || active >= keys.length) return;
      final c = keys[active].currentContext;
      if (c != null) {
        Scrollable.ensureVisible(c, alignment: 0.4, duration: const Duration(milliseconds: 300));
      }
    });
  }

  void _resize(double delta) {
    setState(() => fontSize = (fontSize + delta).clamp(14, 40).toDouble());
    SharedPreferences.getInstance().then((p) => p.setDouble('fontSize', fontSize));
  }

  void _properties(Song s) {
    final rows = {
      'Identifiant': s.id,
      'Titre': s.title,
      'Auteur': s.author,
      'Langue': s.language,
      'Catégorie principale': s.category,
      'Sous-catégorie': s.subcategory,
      'Durée': formatMs(s.durationMs),
      "Date d'ajout": s.addedAt,
      'Informations': s.info.isEmpty ? '—' : s.info,
    };
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (_) => SafeArea(
        child: ListView(shrinkWrap: true, children: [
          const ListTile(title: Text('Propriétés')),
          for (final e in rows.entries)
            ListTile(dense: true, title: Text(e.key), subtitle: Text(e.value)),
        ]),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final song = pc.current;
    if (song == null) return const Scaffold();
    final colors = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(title: Text(song.title), actions: [
        IconButton(
          tooltip: 'Favori',
          icon: Icon(favorite ? Icons.favorite : Icons.favorite_border),
          onPressed: () async {
            await Library.instance.toggleFavorite(song.id);
            final f = await Library.instance.isFavorite(song.id);
            if (mounted) setState(() => favorite = f);
          },
        ),
        IconButton(
            tooltip: 'Réduire le texte',
            icon: const Icon(Icons.text_decrease),
            onPressed: () => _resize(-2)),
        IconButton(
            tooltip: 'Agrandir le texte',
            icon: const Icon(Icons.text_increase),
            onPressed: () => _resize(2)),
        IconButton(
            tooltip: 'Propriétés',
            icon: const Icon(Icons.info_outline),
            onPressed: () => _properties(song)),
      ]),
      body: Column(children: [
        Expanded(
          child: StreamBuilder<Duration>(
            stream: pc.audio.positionStream,
            builder: (context, snap) {
              final active = activeLine(lines, snap.data?.inMilliseconds ?? 0);
              _follow(active);
              return SingleChildScrollView(
                key: ValueKey(song.id),
                padding: const EdgeInsets.all(20),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (var i = 0; i < lines.length; i++)
                      InkWell(
                        key: keys[i],
                        onTap: lines[i].startMs == null
                            ? null
                            : () => pc.audio.seek(Duration(milliseconds: lines[i].startMs!)),
                        borderRadius: BorderRadius.circular(16),
                        child: AnimatedContainer(
                          duration: const Duration(milliseconds: 300),
                          margin: const EdgeInsets.symmetric(vertical: 2),
                          padding: const EdgeInsets.all(10),
                          decoration: BoxDecoration(
                            color: i == active ? colors.primaryContainer : Colors.transparent,
                            borderRadius: BorderRadius.circular(16),
                          ),
                          child: Text(
                            lines[i].text,
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              fontSize: fontSize,
                              color: i == active ? colors.onPrimaryContainer : colors.onSurface,
                              fontWeight: i == active ? FontWeight.bold : FontWeight.normal,
                            ),
                          ),
                        ),
                      ),
                    const SizedBox(height: 24),
                    Text('Auteur : ${song.author}',
                        textAlign: TextAlign.right,
                        style: TextStyle(fontSize: fontSize * 0.8, fontStyle: FontStyle.italic)),
                  ],
                ),
              );
            },
          ),
        ),
        const Divider(height: 1),
        SafeArea(top: false, child: _controls()),
      ]),
    );
  }

  Widget _controls() => Column(mainAxisSize: MainAxisSize.min, children: [
        StreamBuilder<Duration>(
          stream: pc.audio.positionStream,
          builder: (context, snap) {
            final total = pc.audio.duration?.inMilliseconds ?? 0;
            final pos = (snap.data?.inMilliseconds ?? 0).clamp(0, total);
            return Row(children: [
              const SizedBox(width: 12),
              Text(formatMs(pos)),
              Expanded(
                child: Slider(
                  value: pos.toDouble(),
                  max: total == 0 ? 1 : total.toDouble(),
                  onChanged: (v) => pc.audio.seek(Duration(milliseconds: v.round())),
                ),
              ),
              Text(formatMs(total)),
              const SizedBox(width: 12),
            ]);
          },
        ),
        Row(mainAxisAlignment: MainAxisAlignment.spaceEvenly, children: [
          IconButton(
            tooltip: 'Répéter',
            isSelected: pc.audio.loopMode == LoopMode.one,
            icon: const Icon(Icons.repeat),
            selectedIcon: const Icon(Icons.repeat_one_on),
            onPressed: pc.toggleRepeat,
          ),
          IconButton(
              tooltip: 'Chant précédent',
              icon: const Icon(Icons.skip_previous),
              onPressed: pc.index > 0 ? pc.previous : null),
          IconButton(
              tooltip: 'Reculer de 10 s',
              icon: const Icon(Icons.replay_10),
              onPressed: () => pc.skip(-10)),
          StreamBuilder<PlayerState>(
            stream: pc.audio.playerStateStream,
            builder: (context, s) {
              final done = s.data?.processingState == ProcessingState.completed;
              final playing = (s.data?.playing ?? false) && !done;
              return IconButton.filled(
                iconSize: 36,
                tooltip: playing ? 'Pause' : 'Lecture',
                icon: Icon(playing ? Icons.pause : Icons.play_arrow),
                onPressed: () async {
                  if (playing) {
                    await pc.audio.pause();
                  } else {
                    if (done) await pc.audio.seek(Duration.zero);
                    await pc.audio.play();
                  }
                },
              );
            },
          ),
          IconButton(
              tooltip: 'Avancer de 10 s',
              icon: const Icon(Icons.forward_10),
              onPressed: () => pc.skip(10)),
          IconButton(
              tooltip: 'Chant suivant',
              icon: const Icon(Icons.skip_next),
              onPressed: pc.index + 1 < pc.queue.length ? pc.next : null),
        ]),
        StreamBuilder<double>(
          stream: pc.audio.volumeStream,
          builder: (context, s) => Row(children: [
            const SizedBox(width: 16),
            const Icon(Icons.volume_up, size: 20),
            Expanded(child: Slider(value: s.data ?? 1, onChanged: pc.audio.setVolume)),
          ]),
        ),
      ]);
}
