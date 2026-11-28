import 'package:flutter/material.dart';

import '../constants/theme.dart';
import '../l10n/strings.dart';
import '../services/section_config.dart';

/// Turns home-screen sections and their cards on and off, and reorders them,
/// without shipping a new build.
///
/// Laid out the way the home screen is: each section is a group, in the
/// order it appears there, with its cards under it in their own order. A
/// section drags among sections, a card drags only inside its own section,
/// and hiding a section dims its cards.
///
/// Reachable only for accounts listed in app_admins.
class AdminScreen extends StatefulWidget {
  const AdminScreen({super.key});

  @override
  State<AdminScreen> createState() => _AdminScreenState();
}

class _AdminScreenState extends State<AdminScreen> {
  /// The sections, in order; each one's cards are in [_cards] under its key.
  List<SectionSetting> _sections = [];
  final Map<String, List<SectionSetting>> _cards = {};
  final Set<String> _open = {};
  bool _loading = true;
  bool _saving = false;
  bool _dirty = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    await SectionConfig.refresh();
    if (!mounted) return;
    final all = SectionConfig.settings.value.values.toList()
      ..sort((a, b) => a.sortOrder.compareTo(b.sortOrder));
    setState(() {
      _sections = [
        for (final s in all)
          if (s.isSection) s,
      ];
      _cards
        ..clear()
        ..addEntries(
          _sections.map(
            (s) => MapEntry(s.key, [
              for (final c in all)
                if (c.parentKey == s.key) c,
            ]),
          ),
        );
      // A card whose section row is missing would otherwise vanish from the
      // list, and from the save with it.
      final orphans = [
        for (final c in all)
          if (!c.isSection && !_cards.containsKey(c.parentKey)) c,
      ];
      for (final c in orphans) {
        (_cards[c.parentKey!] ??= []).add(c);
      }
      _loading = false;
    });
  }

  /// The whole tree flattened for [SectionConfig.save], which numbers each
  /// sibling group by position.
  List<SectionSetting> get _flat => [
    ..._sections,
    for (final s in _sections) ...?_cards[s.key],
  ];

  Future<void> _save() async {
    setState(() => _saving = true);
    final ok = await SectionConfig.save(_flat);
    if (!mounted) return;
    setState(() {
      _saving = false;
      if (ok) _dirty = false;
    });
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          ok ? t('misc.saveSuccessMessage') : t('misc.saveFailureMessage'),
          textDirection: TextDirection.rtl,
        ),
        backgroundColor: ok ? AppColors.emerald : AppColors.error,
      ),
    );
  }

  void _showAll() => setState(() {
    _sections = [for (final s in _sections) s.copyWith(enabled: true)];
    for (final k in _cards.keys.toList()) {
      _cards[k] = [for (final c in _cards[k]!) c.copyWith(enabled: true)];
    }
    _dirty = true;
  });

  int get _hiddenSections => _sections.where((s) => !s.enabled).length;
  int get _hiddenCards =>
      _cards.values.expand((l) => l).where((c) => !c.enabled).length;

  @override
  Widget build(BuildContext context) {
    final hidden = _hiddenSections + _hiddenCards;
    return Directionality(
      textDirection: TextDirection.rtl,
      child: Scaffold(
        backgroundColor: AppColors.black,
        appBar: AppBar(
          title: Text(t('misc.manageSectionsTitle')),
          backgroundColor: AppColors.black,
          foregroundColor: AppColors.gold,
          actions: [
            if (_dirty)
              TextButton(
                onPressed: _saving ? null : _save,
                child: Text(
                  _saving ? t('misc.saving') : t('misc.save'),
                  style: const TextStyle(
                    color: AppColors.gold,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
          ],
        ),
        body: _loading
            ? const Center(
                child: CircularProgressIndicator(color: AppColors.gold),
              )
            : Column(
                children: [
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
                    color: AppColors.blackCard,
                    child: Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                hidden == 0
                                    ? t('misc.allSectionsVisible')
                                    : '$_hiddenSections قسم و$_hiddenCards كارت مخفي',
                                style: const TextStyle(
                                  color: AppColors.textGold,
                                  fontSize: 13,
                                ),
                              ),
                              const SizedBox(height: 4),
                              const Text(
                                'الترتيب هنا هو ترتيب ظهورها في الصفحة الرئيسية. '
                                'اسحب ☰ لتغيير مكان قسم، أو كارت داخل قسمه.',
                                style: TextStyle(
                                  color: AppColors.textMuted,
                                  fontSize: 11,
                                  height: 1.5,
                                ),
                              ),
                            ],
                          ),
                        ),
                        if (hidden > 0)
                          TextButton(
                            onPressed: _showAll,
                            child: const Text(
                              'إظهار الكل',
                              style: TextStyle(color: AppColors.gold),
                            ),
                          ),
                      ],
                    ),
                  ),
                  Expanded(
                    child: ReorderableListView.builder(
                      padding: const EdgeInsets.all(12),
                      buildDefaultDragHandles: false,
                      itemCount: _sections.length,
                      onReorder: (from, to) => setState(() {
                        if (to > from) to--;
                        _sections.insert(to, _sections.removeAt(from));
                        _dirty = true;
                      }),
                      itemBuilder: (context, i) => _section(_sections[i], i),
                    ),
                  ),
                ],
              ),
      ),
    );
  }

  Widget _section(SectionSetting s, int index) {
    final cards = _cards[s.key] ?? const <SectionSetting>[];
    final shown = cards.where((c) => c.enabled).length;
    final open = _open.contains(s.key);
    final dim = !s.enabled;
    return Container(
      key: ValueKey('section-${s.key}'),
      margin: const EdgeInsets.only(bottom: 10),
      decoration: BoxDecoration(
        color: AppColors.blackCard,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: s.enabled ? AppColors.goldBorder : AppColors.blackSurface,
        ),
      ),
      child: Column(
        children: [
          InkWell(
            borderRadius: BorderRadius.circular(14),
            onTap: cards.isEmpty
                ? null
                : () => setState(() {
                    open ? _open.remove(s.key) : _open.add(s.key);
                  }),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
              child: Row(
                children: [
                  ReorderableDragStartListener(
                    index: index,
                    child: const Padding(
                      padding: EdgeInsets.all(8),
                      child: Icon(
                        Icons.drag_handle,
                        color: AppColors.textMuted,
                        size: 22,
                      ),
                    ),
                  ),
                  CircleAvatar(
                    radius: 11,
                    backgroundColor: AppColors.goldMuted,
                    child: Text(
                      '${index + 1}',
                      style: const TextStyle(
                        color: AppColors.gold,
                        fontSize: 11,
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          s.title,
                          style: TextStyle(
                            color: dim
                                ? AppColors.textMuted
                                : AppColors.textPrimary,
                            fontSize: 16,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        Text(
                          dim
                              ? 'القسم مخفي'
                              : cards.isEmpty
                              ? s.key
                              : '$shown من ${cards.length} كارت ظاهر',
                          style: TextStyle(
                            color: dim ? AppColors.error : AppColors.textMuted,
                            fontSize: 11,
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (cards.isNotEmpty)
                    Icon(
                      open ? Icons.expand_less : Icons.expand_more,
                      color: AppColors.textMuted,
                    ),
                  Switch(
                    value: s.enabled,
                    activeThumbColor: AppColors.gold,
                    activeTrackColor: AppColors.emerald,
                    inactiveTrackColor: AppColors.blackSurface,
                    onChanged: (v) => setState(() {
                      _sections[index] = s.copyWith(enabled: v);
                      _dirty = true;
                    }),
                  ),
                ],
              ),
            ),
          ),
          if (open && cards.isNotEmpty)
            Opacity(
              opacity: dim ? 0.45 : 1,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
                child: ReorderableListView.builder(
                  shrinkWrap: true,
                  physics: const NeverScrollableScrollPhysics(),
                  buildDefaultDragHandles: false,
                  itemCount: cards.length,
                  onReorder: (from, to) => setState(() {
                    if (to > from) to--;
                    cards.insert(to, cards.removeAt(from));
                    _dirty = true;
                  }),
                  itemBuilder: (context, i) => _card(s, cards, i),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _card(SectionSetting section, List<SectionSetting> cards, int i) {
    final c = cards[i];
    return Container(
      key: ValueKey('card-${c.key}'),
      margin: const EdgeInsets.only(top: 6),
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: AppColors.blackSurface,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Row(
        children: [
          ReorderableDragStartListener(
            index: i,
            child: const Padding(
              padding: EdgeInsets.all(8),
              child: Icon(
                Icons.drag_indicator,
                color: AppColors.textMuted,
                size: 18,
              ),
            ),
          ),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  c.title,
                  style: TextStyle(
                    color: c.enabled
                        ? AppColors.textPrimary
                        : AppColors.textMuted,
                    fontSize: 14,
                    decoration: c.enabled ? null : TextDecoration.lineThrough,
                  ),
                ),
                Text(
                  c.key,
                  style: const TextStyle(
                    color: AppColors.textMuted,
                    fontSize: 10,
                  ),
                ),
              ],
            ),
          ),
          if (!c.enabled)
            const Padding(
              padding: EdgeInsets.symmetric(horizontal: 6),
              child: Text(
                'مخفي',
                style: TextStyle(color: AppColors.error, fontSize: 11),
              ),
            ),
          Switch(
            value: c.enabled,
            activeThumbColor: AppColors.gold,
            activeTrackColor: AppColors.emerald,
            inactiveTrackColor: AppColors.blackCard,
            onChanged: (v) => setState(() {
              cards[i] = c.copyWith(enabled: v);
              _dirty = true;
            }),
          ),
        ],
      ),
    );
  }
}
