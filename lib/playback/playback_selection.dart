import 'dart:io';
import '../core/json.dart';
import 'package:asterlink/playback/playback_state.dart';

/// Settings belong to the media, while native readers hold independent leases.
/// A failed native close must keep every subtitle that it may still be reading.
class PlaybackSelection {
  PlaybackSelection(this.key);
  final String key;
  Json remembered = {};

  void restoreRemembered(Json value) {
    remembered = value;
    final a = value.obj('audio'), s = value.obj('subtitle');
    if (a.str('id').isNotEmpty) {
      audio = AudioTrack(a.str('id'), a.str('title'), a.str('language'));
    }
    if (s.str('id').isNotEmpty) {
      subtitle = SubtitleTrack(s.str('id'), s.str('title'), s.str('language'));
    }
  }

  void rememberAudio(AudioTrack track, Tracks tracks) {
    remembered = {
      ...remembered,
      'audio': _describe(
        track.id,
        track.title,
        track.language,
        tracks.audio
            .where((t) => !{'auto', 'no'}.contains(t.id))
            .toList()
            .indexWhere((t) => t.id == track.id),
      ),
    };
  }

  void rememberSubtitle(SubtitleTrack track, Tracks tracks) {
    // An external subtitle belongs to this episode, never to the next one.
    if (track.uri || track.data) return;
    remembered = {
      ...remembered,
      'subtitle': _describe(
        track.id,
        track.title,
        track.language,
        tracks.subtitle
            .where((t) => !{'auto', 'no'}.contains(t.id))
            .toList()
            .indexWhere((t) => t.id == track.id),
      ),
    };
  }

  Json _describe(String id, String? title, String? language, int index) => {
    'id': id,
    'title': title ?? '',
    'language': language ?? '',
    'index': index,
  };

  AudioTrack? audio;
  SubtitleTrack? subtitle;
  double audioDelay = 0, subtitleDelay = 0;
  int subtitleRevision = 0, audioRevision = 0;
  String? cloudSubtitleId;
  final files = <File>[];
  int _references = 1;

  void retain() => _references++;

  Future<void> release() async {
    if (--_references != 0) return;
    for (final file in files) {
      try {
        if (await file.exists()) await file.delete();
      } on FileSystemException {
        // A later cache cleanup can retry an unavailable private file.
      }
    }
    files.clear();
  }

  AudioTrack? audioFor(Tracks tracks) {
    final selected = audio;
    if (selected == null || {'auto', 'no'}.contains(selected.id)) {
      return selected;
    }
    return _match(
      tracks.audio,
      selected.id,
      selected.title,
      selected.language,
      remembered.obj('audio').integer('index', -1),
    );
  }

  SubtitleTrack? subtitleFor(Tracks tracks) {
    final selected = subtitle;
    if (selected == null ||
        selected.uri ||
        selected.data ||
        {'auto', 'no'}.contains(selected.id)) {
      return selected;
    }
    return _match(
      tracks.subtitle,
      selected.id,
      selected.title,
      selected.language,
      remembered.obj('subtitle').integer('index', -1),
    );
  }

  T? _match<T>(
    List<T> tracks,
    String id,
    String? title,
    String? language,
    int index,
  ) {
    String trackId(T t) => t is AudioTrack ? t.id : (t as SubtitleTrack).id;
    String? trackTitle(T t) =>
        t is AudioTrack ? t.title : (t as SubtitleTrack).title;
    String? trackLanguage(T t) =>
        t is AudioTrack ? t.language : (t as SubtitleTrack).language;
    String norm(String? v) => (v ?? '').trim().toLowerCase();
    bool sameMetadata(T t) =>
        norm(trackTitle(t)) == norm(title) &&
        norm(trackLanguage(t)) == norm(language);
    final real = tracks
        .where((t) => !{'auto', 'no'}.contains(trackId(t)))
        .toList();
    final hasMetadata = norm(title).isNotEmpty || norm(language).isNotEmpty;
    final exact = real
        .where((t) => trackId(t) == id && sameMetadata(t))
        .firstOrNull;
    if (exact != null) return exact;
    if (hasMetadata) {
      final metadata = real.where(sameMetadata).firstOrNull;
      if (metadata != null) return metadata;
      if (norm(language).isNotEmpty) {
        return real
            .where((t) => norm(trackLanguage(t)) == norm(language))
            .firstOrNull;
      }
      return real.where((t) => norm(trackTitle(t)) == norm(title)).firstOrNull;
    }
    if (index >= 0 && index < real.length) return real[index];
    return real.where((t) => trackId(t) == id).firstOrNull;
  }
}
