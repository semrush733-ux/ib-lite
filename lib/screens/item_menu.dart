import 'package:flutter/material.dart';

import '../i18n.dart';
import '../theme.dart';
import '../widgets.dart';

/// One line in [showActionMenu].
class MenuAction {
  const MenuAction(this.id, this.icon, this.label, {this.danger = false});
  final String id;
  final IconData icon;
  final String label;
  final bool danger;
}

/// A small list of actions that works with the remote (the first line is focused) and with touch.
/// Returns the picked action's id, or null when closed.
Future<String?> showActionMenu(BuildContext context, {required String title, required List<MenuAction> actions}) {
  return showDialog<String>(
    context: context,
    builder: (ctx) => AlertDialog(
      backgroundColor: C.panel,
      title: Text(title, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 20)),
      content: SizedBox(
        width: 360,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (var i = 0; i < actions.length; i++)
                Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: TvFocus(
                    autofocus: i == 0,
                    radius: 10,
                    color: C.card,
                    onTap: () => Navigator.of(ctx).pop(actions[i].id),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                      child: Row(
                        children: [
                          Icon(actions[i].icon, size: 21, color: actions[i].danger ? C.danger : C.accent),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Text(t(actions[i].label),
                                style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
      actions: [TextButton(onPressed: () => Navigator.of(ctx).pop(), child: Text(t('Close')))],
    ),
  );
}
