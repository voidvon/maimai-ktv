import 'package:pinyin_pro_flutter/pinyin_pro_flutter.dart';

import '../models/song.dart';

const MatchOptions _initialMatchOptions = MatchOptions(
  precision: MatchPrecision.first,
  lastPrecision: MatchPrecision.first,
  continuous: true,
);
const PinyinOptions _singleCharPinyinOptions = PinyinOptions(
  returnType: PinyinReturnType.array,
  toneType: ToneType.none,
  multiple: true,
  v: false,
);
const String pinyinInitialsOverflowMarker = '*';
const int _defaultMaxPinyinInitialVariants = 32;
const int _maxCachedRuneInitials = 8192;

final RegExp _initialQueryPattern = RegExp(r'^[a-z]+$');
final Map<int, List<String>> _runeInitialsCache = <int, List<String>>{};

bool isPinyinInitialsQuery(String query) {
  final String normalizedQuery = query.trim().toLowerCase();
  return normalizedQuery.isNotEmpty &&
      _initialQueryPattern.hasMatch(normalizedQuery);
}

/// Precomputes a compact, space-separated lowercase initials index matching
/// [matchesPinyinInitials] semantics (consecutive initials only, spaces
/// ignored, polyphonic readings expanded up to [maxVariants] per contiguous
/// segment).
///
/// If a contiguous segment's polyphonic combinations exceed [maxVariants],
/// [pinyinInitialsOverflowMarker] is emitted so callers know to verify that
/// row with [matchesPinyinInitials] instead of risking false negatives.
String buildPinyinInitialsIndex(
  String text, {
  int maxVariants = _defaultMaxPinyinInitialVariants,
}) {
  if (text.isEmpty || maxVariants <= 0) {
    return '';
  }

  final String normalizedText = text.toLowerCase();
  final Set<String> tokens = <String>{};
  final List<List<String>> currentSegment = <List<String>>[];

  for (final int rune in normalizedText.runes) {
    if (rune == 0x20) {
      // matchPinyin ignores ASCII spaces when checking continuity.
      continue;
    }
    final List<String> initials = _resolveRuneInitials(rune);
    if (initials.isEmpty) {
      _flushInitialsSegment(currentSegment, tokens, maxVariants: maxVariants);
      currentSegment.clear();
      continue;
    }
    currentSegment.add(initials);
  }
  _flushInitialsSegment(currentSegment, tokens, maxVariants: maxVariants);

  if (tokens.isEmpty) {
    return '';
  }
  return tokens.join(' ');
}

bool matchesSongSearch(Song song, String query) {
  final String normalizedQuery = query.trim().toLowerCase();
  if (normalizedQuery.isEmpty) {
    return true;
  }
  if (song.searchIndex.toLowerCase().contains(normalizedQuery)) {
    return true;
  }
  return matchesPinyinInitials(song.title, normalizedQuery) ||
      matchesPinyinInitials(song.artist, normalizedQuery);
}

bool matchesTextSearch(String text, String query, {String? exactSearchIndex}) {
  final String normalizedQuery = query.trim().toLowerCase();
  if (normalizedQuery.isEmpty) {
    return true;
  }
  final String normalizedExactText = (exactSearchIndex ?? text).toLowerCase();
  if (normalizedExactText.contains(normalizedQuery)) {
    return true;
  }
  return matchesPinyinInitials(text, normalizedQuery);
}

bool matchesPinyinInitials(String text, String query) {
  final String normalizedQuery = query.trim().toLowerCase();
  if (!isPinyinInitialsQuery(normalizedQuery)) {
    return false;
  }

  final List<int>? matchedIndices = matchPinyin(
    text,
    normalizedQuery,
    options: _initialMatchOptions,
  );
  if (matchedIndices == null) {
    return false;
  }

  // matchPinyin also accepts complete syllables. Requiring exactly one query
  // letter per matched character keeps this feature initials-only.
  return _matchedRuneCount(text, matchedIndices) == normalizedQuery.length;
}

List<String> _resolveRuneInitials(int rune) {
  if (rune >= 0x61 && rune <= 0x7a) {
    return <String>[String.fromCharCode(rune)];
  }
  if (rune < 0x80) {
    return const <String>[];
  }
  final List<String>? cached = _runeInitialsCache[rune];
  if (cached != null) {
    return cached;
  }
  final List<String> readings =
      (pinyin(String.fromCharCode(rune), options: _singleCharPinyinOptions)
              as List<dynamic>)
          .cast<String>();
  final Set<String> uniqueInitials = <String>{};
  for (final String reading in readings) {
    if (reading.isEmpty) {
      continue;
    }
    final int firstCodeUnit = reading.codeUnitAt(0);
    if (firstCodeUnit >= 0x61 && firstCodeUnit <= 0x7a) {
      uniqueInitials.add(String.fromCharCode(firstCodeUnit));
    }
  }
  final List<String> result = uniqueInitials.isEmpty
      ? const <String>[]
      : List<String>.unmodifiable(uniqueInitials);
  if (_runeInitialsCache.length >= _maxCachedRuneInitials) {
    _runeInitialsCache.clear();
  }
  _runeInitialsCache[rune] = result;
  return result;
}

void _flushInitialsSegment(
  List<List<String>> segment,
  Set<String> tokens, {
  required int maxVariants,
}) {
  if (segment.isEmpty) {
    return;
  }
  int variantCount = 1;
  for (final List<String> initials in segment) {
    variantCount *= initials.length;
    if (variantCount > maxVariants) {
      tokens.add(pinyinInitialsOverflowMarker);
      return;
    }
  }
  List<String> variants = <String>[''];
  for (final List<String> initials in segment) {
    final List<String> nextVariants = <String>[];
    for (final String prefix in variants) {
      for (final String initial in initials) {
        nextVariants.add('$prefix$initial');
      }
    }
    variants = nextVariants;
  }
  tokens.addAll(variants);
}

int _matchedRuneCount(String text, List<int> matchedCodeUnitIndices) {
  final Set<int> matchedIndices = matchedCodeUnitIndices.toSet();
  int codeUnitOffset = 0;
  int matchedRunes = 0;
  for (final int rune in text.runes) {
    final int codeUnitLength = rune > 0xffff ? 2 : 1;
    bool matched = false;
    for (int index = 0; index < codeUnitLength; index += 1) {
      if (matchedIndices.contains(codeUnitOffset + index)) {
        matched = true;
        break;
      }
    }
    if (matched) {
      matchedRunes += 1;
    }
    codeUnitOffset += codeUnitLength;
  }
  return matchedRunes;
}
