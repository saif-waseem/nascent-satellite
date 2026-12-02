import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

class DashboardShortcuts extends StatefulWidget {
  final Map<String, Widget> cards;
  final SharedPreferences preferences;
  final String storageKey;
  final bool isMobile;
  const DashboardShortcuts({
    super.key,
    required this.cards,
    required this.preferences,
    required this.storageKey,
    required this.isMobile,
  });

  @override
  State<DashboardShortcuts> createState() => _DashboardShortcutsState();
}

class _DashboardShortcutsState extends State<DashboardShortcuts> {
  late List<String> order =
      widget.preferences.getStringList(widget.storageKey) ?? [];
  bool editing = false;
  bool saving = false;
  EdgeDraggingAutoScroller? scroller;

  Future<void> save() async {
    setState(() => saving = true);
    try {
      if (!await widget.preferences.setStringList(widget.storageKey, order)) {
        throw StateError('save');
      }
      if (mounted) setState(() => editing = false);
    } catch (_) {
      if (mounted)
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('تعذّر حفظ الترتيب. أعد المحاولة.')),
        );
    } finally {
      if (mounted) setState(() => saving = false);
    }
  }

  @override
  void dispose() {
    scroller?.stopAutoScroll();
    super.dispose();
  }

  void move(String source, String target) {
    final merged = {...order, ...widget.cards.keys}.toList();
    final visible = merged.where(widget.cards.containsKey).toList();
    final index = visible.indexOf(target);
    if (index < 0 || !visible.remove(source)) return;
    visible.insert(index, source);
    final reordered = visible.iterator;
    setState(
      () => order = [
        for (final id in merged)
          if (widget.cards.containsKey(id) && reordered.moveNext())
            reordered.current
          else
            id,
      ],
    );
  }

  Widget tile(String id) {
    final card = widget.cards[id]!;
    if (!editing) return KeyedSubtree(key: ValueKey(id), child: card);
    return DragTarget<String>(
      key: ValueKey(id),
      onWillAcceptWithDetails: (d) =>
          d.data != id && widget.cards.containsKey(d.data),
      onAcceptWithDetails: (d) => move(d.data, id),
      builder: (context, candidates, _) => Draggable<String>(
        data: id,
        hitTestBehavior: HitTestBehavior.opaque,
        onDragStarted: () {
          final scrollable = Scrollable.maybeOf(this.context);
          if (scrollable != null)
            scroller = EdgeDraggingAutoScroller(scrollable, velocityScalar: 12);
        },
        onDragUpdate: (d) => scroller?.startAutoScrollIfNecessary(
          Rect.fromCenter(center: d.globalPosition, width: 40, height: 64),
        ),
        onDragEnd: (_) {
          scroller?.stopAutoScroll();
          scroller = null;
        },
        feedback: const Material(
          elevation: 4,
          shape: CircleBorder(),
          child: Padding(
            padding: EdgeInsets.all(14),
            child: Icon(Icons.open_with),
          ),
        ),
        dragAnchorStrategy: pointerDragAnchorStrategy,
        childWhenDragging: Opacity(
          opacity: .35,
          child: IgnorePointer(child: card),
        ),
        child: Stack(
          fit: StackFit.expand,
          children: [
            IgnorePointer(child: card),
            PositionedDirectional(
              top: 4,
              end: 4,
              child: Icon(
                Icons.drag_indicator,
                color: Theme.of(context).colorScheme.primary,
              ),
            ),
            if (candidates.isNotEmpty)
              DecoratedBox(
                decoration: BoxDecoration(
                  border: Border.all(
                    color: Theme.of(context).colorScheme.primary,
                    width: 3,
                  ),
                  borderRadius: BorderRadius.circular(20),
                ),
              ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final mobile = widget.isMobile;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                'الأقسام الرئيسية',
                style: TextStyle(
                  fontSize: mobile ? 18 : 20,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
            TextButton.icon(
              onPressed: saving
                  ? null
                  : editing
                  ? save
                  : () => setState(() => editing = true),
              icon: Icon(editing ? Icons.check : Icons.swap_vert),
              label: Text(editing ? 'حفظ الترتيب' : 'ترتيب الأيقونات'),
            ),
          ],
        ),
        SizedBox(height: mobile ? 16 : 24),
        AbsorbPointer(
          absorbing: saving,
          child: GridView.count(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            crossAxisCount: mobile ? 2 : 4,
            crossAxisSpacing: mobile ? 12 : 20,
            mainAxisSpacing: mobile ? 12 : 20,
            childAspectRatio: mobile ? 0.9 : 1.1,
            children: [
              for (final id in {...order, ...widget.cards.keys})
                if (widget.cards.containsKey(id)) tile(id),
            ],
          ),
        ),
      ],
    );
  }
}
