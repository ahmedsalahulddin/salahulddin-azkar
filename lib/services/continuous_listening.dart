import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:just_audio/just_audio.dart';
import 'package:just_audio_background/just_audio_background.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../data/quran_data.dart';
import '../l10n/strings.dart';
import 'app_audio.dart';
import 'app_locale.dart';
import 'connectivity_check.dart';
import 'playback_speed.dart';
import 'recitation_downloads.dart';
import 'recitation_service.dart';

/// Recitation that does not stop at the end of a surah.
///
/// The other players in the app are for reading along: they run to the end of
/// what is on the page and stop. This one is for listening — in the car, while
/// working, falling asleep — so when a surah ends the next one begins, and the
/// Mushaf plays through to An-Nas and starts again at Al-Fatiha.
///
/// Where the listener reached is remembered, which is the whole point of
/// coming back: the reader who left off at Yusuf resumes at Yusuf, not at the
/// beginning.
///
/// The playlist is laid down one surah at a time rather than all 6,236 ayat at
/// once: a playlist that long takes seconds to build, holds far more in memory
/// than a phone should give a background player, and would have to be rebuilt
/// from scratch every time the listener jumps.
class ContinuousListening {
  ContinuousListening._();

  static const _surahKey = '@noor_listen_surah';
  static const _ayahKey = '@noor_listen_ayah';

  /// Distinguishes this playlist from the ones the Mushaf and the surah screen
  /// load, which are tagged with the reciter's own id.
  static const owner = 'listen:';

  static final surah = ValueNotifier<int>(1);
  static final ayah = ValueNotifier<int>(1);

  /// True while this screen's playlist is the one loaded, whether or not it is
  /// sounding — the buttons belong to it either way.
  static final active = ValueNotifier<bool>(false);

  /// Set whenever a play attempt fails outright — most often no internet
  /// and nothing downloaded for the current position — and cleared the next
  /// time a track actually starts. The listening screen shows this as a
  /// toast; there is otherwise nothing to tell the listener why the room
  /// went quiet.
  static final lastError = ValueNotifier<String?>(null);

  static final reciter = ValueNotifier<Reciter>(
    RecitationService.defaultReciter,
  );

  static List<SurahInfo> _index = const [];
  static bool _wired = false;
  static StreamSubscription<int?>? _indexSub;
  static StreamSubscription<PlayerState>? _stateSub;
  static StreamSubscription<PlayerException>? _errorSub;

  /// Consecutive network/playback failures at the current position. A
  /// reciter streamed one file per ayah makes hundreds of requests an hour —
  /// one dropping, especially with the screen off and the phone throttling
  /// background data, is routine, not exceptional. Without this, that single
  /// failure ended the session for good with nothing telling the listener
  /// why the room had gone quiet.
  static int _errorRetries = 0;

  /// Guards the error handler the same way [_advancing] guards the
  /// completion handler, so a burst of errors from one bad ayah does not
  /// pile up overlapping recovery attempts.
  static bool _recovering = false;

  /// The surah whose playlist is currently loaded. Set to 0 while a new
  /// playlist is being loaded so that stale currentIndexStream events from the
  /// previous surah are ignored rather than overwriting ayah.value.
  static int _loadedSurah = 0;

  /// Guards against the completion handler firing while the next surah is
  /// still being loaded, which would skip a surah for every ayah left in the
  /// stream's queue.
  static bool _advancing = false;

  /// Set by [stop] and cleared at the top of [play] — checked before a
  /// delayed retry resumes playback in [_recoverFromLoadFailure], so an
  /// explicit stop during the couple of seconds a retry is waiting out
  /// stays stopped instead of starting itself back up.
  static bool _stopRequested = false;

  static SurahInfo? infoFor(int number) =>
      _index.where((s) => s.number == number).firstOrNull;

  static String nameFor(int number) => infoFor(number)?.name ?? '';

  static Future<void> load() async {
    _index = await QuranService.index();
    reciter.value = await RecitationService.getReciter();
    try {
      final prefs = await SharedPreferences.getInstance();
      final at = prefs.getInt(_surahKey) ?? 1;
      surah.value = at.clamp(1, 114);
      // An ayah beyond the surah — a store written by an older build, or a
      // surah that changed hands — starts the surah rather than failing.
      final count = infoFor(surah.value)?.ayahCount ?? 1;
      ayah.value = (prefs.getInt(_ayahKey) ?? 1).clamp(1, count);
    } catch (_) {
      // Al-Fatiha from its first ayah is a safe place to begin.
    }
  }

  /// The reader opened [number] to read it (the Mushaf or a surah screen), so
  /// continuous listening starts there next time rather than where listening
  /// last stopped. Ignored while its own playlist is loaded.
  static Future<void> noteReading(int number) async {
    if (active.value || number < 1 || number > 114) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      // Same surah as before: keep the ayah listening had reached.
      if (prefs.getInt(_surahKey) == number) return;
      await prefs.setInt(_surahKey, number);
      await prefs.setInt(_ayahKey, 1);
    } catch (_) {
      // Listening then starts where it last was.
    }
  }

  static Future<void> _remember() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setInt(_surahKey, surah.value);
      await prefs.setInt(_ayahKey, ayah.value);
    } catch (_) {
      // The position still holds for this session.
    }
  }

  static Future<void> setReciter(Reciter chosen) async {
    reciter.value = chosen;
    await RecitationService.setReciter(chosen.id);
    // Reload in the new voice from where the listener is, rather than making
    // them find their place again.
    if (active.value) await play(surah.value, fromAyah: ayah.value);
  }

  /// Loads [number] and plays it, continuing into what follows.
  static Future<void> play(int number, {int fromAyah = 1}) async {
    final info = infoFor(number);
    if (info == null) return;

    _wire();
    _stopRequested = false;
    surah.value = number;
    await _remember();

    if (reciter.value.isPerAyah) {
      await _playPerAyah(number: number, info: info, fromAyah: fromAyah);
    } else {
      await _playPerSurah(number: number, info: info);
    }
  }

  static Future<void> _playPerAyah({
    required int number,
    required SurahInfo info,
    required int fromAyah,
  }) async {
    // Capture the start index as a local variable BEFORE any awaits.
    // _indexSub can fire while setAudioSources below is still replacing the
    // sequence and overwrite ayah.value with a stale index from the old
    // surah; reading ayah.value again at the setAudioSources call would then
    // start the new surah at the wrong ayah. The local variable is immune to
    // that race.
    final startIndex = fromAyah.clamp(1, info.ayahCount) - 1;
    ayah.value = startIndex + 1;
    await _remember();
    try {
      _loadedSurah = 0;
      // just_audio_background's stop() disposes the underlying native player
      // and hands back a fresh, uncompleted one — a full teardown, not a
      // pause. Calling it on every automatic surah-to-surah transition (as
      // this used to) tore down the foreground service's player on a
      // schedule of the app's own making, which is exactly the kind of
      // disruption Android's background limits are least forgiving of: the
      // first rebuild would usually still land, and the next one, still
      // inside the same backgrounded session, would not — matching reports
      // of playback advancing once and then going silent. setAudioSources
      // replaces the source on the SAME live player, which is the supported
      // way to move to the next track and never drops the session.
      final sources = <AudioSource>[
        for (var n = 1; n <= info.ayahCount; n++)
          AudioSource.uri(
            await RecitationDownloads.sourceFor(
              reciter: reciter.value,
              surah: number,
              ayah: n,
            ),
            tag: MediaItem(
              id: '$owner$number:$n',
              title:
                  '${info.name} — ${t('qs.ayahWord')} ${AppLocale.digits(n)}',
              artist: reciter.value.name,
              album: t('qs.continuousListeningTitle'),
            ),
          ),
      ];
      await AppAudio.player.setAudioSources(sources, initialIndex: startIndex);
      // just_audio_background sometimes settles on index 0 for a moment after
      // setAudioSources before honouring initialIndex — the background
      // session's own restore can race the one just requested. An explicit
      // seek forces the position rather than trusting that race, and without
      // it a jump to any ayah but the first would silently reopen at ayah 1.
      if (startIndex != 0) {
        await AppAudio.player.seek(Duration.zero, index: startIndex);
      }
      _loadedSurah = number;
      // Only now. Claiming it before the playlist is loaded left a window —
      // across the awaits above — where the listener saw the previous owner's
      // tag still on the player (the Mushaf's, the radio's, or none at all on
      // a first run), read that as "somebody else took it", and switched this
      // off again. The first surah still played, and then nothing followed it,
      // which is the one thing this file exists to prevent.
      active.value = true;
      lastError.value = null;
      _errorRetries = 0;
      await PlaybackSpeed.apply();
      await AppAudio.player.play();
    } catch (_) {
      await _recoverFromLoadFailure(number: number, fromAyah: fromAyah);
    }
  }

  // Per-surah reciters (mp3quran.net): one file per surah.
  // Ayah tracking is unavailable; the completion handler still advances.
  static Future<void> _playPerSurah({
    required int number,
    required SurahInfo info,
  }) async {
    ayah.value = 1;
    await _remember();
    try {
      _loadedSurah = 0;
      // See _playPerAyah: no stop() here either, for the same reason — it
      // disposes the native player rather than merely pausing it.
      await AppAudio.player.setAudioSource(
        AudioSource.uri(
          await RecitationDownloads.sourceFor(
            reciter: reciter.value,
            surah: number,
          ),
          tag: MediaItem(
            id: '$owner$number:1',
            title: info.name,
            artist: reciter.value.name,
            album: t('qs.continuousListeningTitle'),
          ),
        ),
      );
      _loadedSurah = number;
      active.value = true;
      lastError.value = null;
      _errorRetries = 0;
      await PlaybackSpeed.apply();
      await AppAudio.player.play();
    } catch (_) {
      await _recoverFromLoadFailure(number: number, fromAyah: 1);
    }
  }

  static Future<String> _failureMessage() async =>
      (await ConnectivityCheck.online)
      ? t('qs.recitationPlaybackFailed')
      : t('qs.recitationNeedsInternet');

  /// [play] itself failing to load a surah — as opposed to a track that was
  /// already playing dropping out, which [_handleError] covers — used to end
  /// the session outright on the very first failed attempt. That is exactly
  /// the transition the automatic "surah ended, load the next one" completion
  /// handler makes below, so a single dropped request on that handoff (no
  /// different from the mid-playback ones [_handleError] already shrugs off)
  /// stopped "continuous" listening cold with nothing to retry it. This
  /// mirrors that same retry-then-move-past pattern for a load that never
  /// got off the ground.
  static Future<void> _recoverFromLoadFailure({
    required int number,
    required int fromAyah,
  }) async {
    // No connection at all: skipping ahead would only fail at every ayah
    // after this one too. Wait for it, then carry on from the same place.
    if (!await ConnectivityCheck.online) {
      if (await _waitForConnection()) {
        await play(number, fromAyah: fromAyah);
      } else if (!_stopRequested) {
        active.value = false;
        lastError.value = await _failureMessage();
      }
      return;
    }
    if (_errorRetries < 3) {
      _errorRetries++;
      await Future.delayed(const Duration(seconds: 2));
      if (_stopRequested) return;
      await play(number, fromAyah: fromAyah);
      return;
    }

    _errorRetries = 0;
    if (_stopRequested) return;
    final info = infoFor(number);
    if (reciter.value.isPerAyah && info != null && fromAyah < info.ayahCount) {
      await play(number, fromAyah: fromAyah + 1);
    } else if (number < 114) {
      await play(nextSurah(number));
    } else {
      // Wrapping past An-Nas back to Al-Fatiha here too would, with no
      // connection at all, retry every surah in the Quran once before
      // looping forever — better to stop and say so than spin silently.
      active.value = false;
      lastError.value = await _failureMessage();
    }
  }

  /// Polls for a connection for up to ten minutes; false if it never came
  /// back or the listener stopped in the meantime.
  static Future<bool> _waitForConnection() async {
    final until = DateTime.now().add(const Duration(minutes: 10));
    while (DateTime.now().isBefore(until)) {
      await Future.delayed(const Duration(seconds: 5));
      if (_stopRequested || !active.value) return false;
      if (await ConnectivityCheck.online) return true;
    }
    return false;
  }

  /// Al-Fatiha follows An-Nas: the Mushaf is read in a circle, not to an end.
  static int nextSurah(int number) => number >= 114 ? 1 : number + 1;

  static int previousSurah(int number) => number <= 1 ? 114 : number - 1;

  static Future<void> skipNext() => play(nextSurah(surah.value));

  static Future<void> skipPrevious() => play(previousSurah(surah.value));

  static Future<void> skipNextAyah() async {
    if (!reciter.value.isPerAyah) return;
    if (!AppAudio.ownsCurrent(owner)) return;
    final info = infoFor(surah.value);
    if (info == null) return;
    if (ayah.value >= info.ayahCount) {
      await play(nextSurah(surah.value));
    } else {
      // seek to the start of the next ayah (index = current 0-based index + 1)
      await AppAudio.player.seek(Duration.zero, index: ayah.value);
    }
  }

  static Future<void> skipPreviousAyah() async {
    if (!reciter.value.isPerAyah) return;
    if (!AppAudio.ownsCurrent(owner)) return;
    if (ayah.value <= 1) {
      await play(previousSurah(surah.value));
    } else {
      await AppAudio.player.seek(Duration.zero, index: ayah.value - 2);
    }
  }

  static Future<void> toggle() async {
    if (!active.value || !AppAudio.ownsCurrent(owner)) {
      await play(surah.value, fromAyah: ayah.value);
      return;
    }
    if (AppAudio.player.playing) {
      await AppAudio.player.pause();
    } else {
      await AppAudio.player.play();
    }
  }

  static Future<void> stop() async {
    active.value = false;
    _stopRequested = true;
    await AppAudio.player.stop();
  }

  /// Attached once. Another screen taking the shared player simply clears the
  /// flag; nothing here fights it for the sound.
  static void _wire() {
    if (_wired) return;
    _wired = true;

    _indexSub = AppAudio.player.currentIndexStream.listen((i) {
      if (i == null || !AppAudio.ownsCurrent(owner)) return;
      if (surah.value != _loadedSurah) return;
      ayah.value = i + 1;
      _remember();
      // Reaching a new index at all means the one before it played fine —
      // the listener has moved past whatever it was retrying.
      _errorRetries = 0;
    });

    _stateSub = AppAudio.player.playerStateStream.listen((state) async {
      if (!active.value) return;
      if (!AppAudio.ownsCurrent(owner)) {
        active.value = false;
        return;
      }
      if (state.processingState != ProcessingState.completed) return;
      if (_advancing) return;

      _advancing = true;
      try {
        await play(nextSurah(surah.value));
      } finally {
        _advancing = false;
      }
    });

    // just_audio only auto-skips a failed item when the player is built with
    // maxSkipsOnError, which the app's shared player is not — so left alone,
    // a single dropped request (network hiccup, the proxy briefly down)
    // stops playback for good with no completion event ever following. This
    // is the recovery that keeps "continuous" true to its name: a couple of
    // retries in place for a hiccup, then move past whatever ayah or surah
    // will not load rather than sit silent.
    _errorSub = AppAudio.player.errorStream.listen((_) => _handleError());
  }

  static Future<void> _handleError() async {
    if (!active.value || !AppAudio.ownsCurrent(owner) || _recovering) return;
    _recovering = true;
    try {
      // Gives a transient drop a moment to clear instead of hammering a
      // server that just failed.
      await Future.delayed(const Duration(seconds: 2));
      if (!active.value || !AppAudio.ownsCurrent(owner)) return;

      if (!await ConnectivityCheck.online) {
        if (await _waitForConnection()) {
          await play(surah.value, fromAyah: ayah.value);
        } else if (!_stopRequested) {
          active.value = false;
          lastError.value = await _failureMessage();
        }
        return;
      }

      _errorRetries++;
      if (_errorRetries <= 3) {
        await play(surah.value, fromAyah: ayah.value);
        return;
      }

      _errorRetries = 0;
      final info = infoFor(surah.value);
      if (reciter.value.isPerAyah &&
          info != null &&
          ayah.value < info.ayahCount) {
        await play(surah.value, fromAyah: ayah.value + 1);
      } else {
        await play(nextSurah(surah.value));
      }
    } finally {
      _recovering = false;
    }
  }

  @visibleForTesting
  static Future<void> debugReset() async {
    await _indexSub?.cancel();
    await _stateSub?.cancel();
    await _errorSub?.cancel();
    _indexSub = null;
    _stateSub = null;
    _errorSub = null;
    _wired = false;
    _advancing = false;
    _recovering = false;
    _errorRetries = 0;
    _loadedSurah = 0;
    _stopRequested = false;
    active.value = false;
    lastError.value = null;
    surah.value = 1;
    ayah.value = 1;
    _index = const [];
  }
}

extension _FirstOrNull<T> on Iterable<T> {
  T? get firstOrNull => isEmpty ? null : first;
}
