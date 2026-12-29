import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart' as m;
import 'package:flutter/widgets.dart';

import 'i18n_data.dart';

/// App language. Every `Text` of the app (this file's Text replaces Flutter's) looks its words up
/// in [kTr]; a text that is not in the table stays English. Urdu and Arabic switch to right-to-left.
class L {
  static const langs = [
    ('en', 'English'),
    ('ur', 'اردو'),
    ('ar', 'العربية'),
    ('fr', 'Français'),
    ('es', 'Español'),
    ('tr', 'Türkçe'),
    ('pt', 'Português'),
    ('de', 'Deutsch'),
  ];
  static const _col = {'ur': 0, 'ar': 1, 'fr': 2, 'es': 3, 'tr': 4, 'pt': 5, 'de': 6};

  static final ValueNotifier<String> code = ValueNotifier<String>('en');

  static bool supported(String c) => c == 'en' || _col.containsKey(c);
  static bool get rtl => code.value == 'ur' || code.value == 'ar';
  static TextDirection get dir => rtl ? TextDirection.rtl : TextDirection.ltr;

  static String t(String s) {
    final c = code.value;
    if (c == 'en') return s;
    final row = kTr[s];
    final i = _col[c];
    if (row == null || i == null) return s;
    return row[i];
  }
}

/// Rebuilds every Text below it when the language changes (also the `const` ones).
class LangScope extends StatefulWidget {
  const LangScope({super.key, required this.child});
  final Widget child;

  @override
  State<LangScope> createState() => _LangScopeState();
}

class _LangScopeState extends State<LangScope> {
  @override
  void initState() {
    super.initState();
    L.code.addListener(_changed);
  }

  @override
  void dispose() {
    L.code.removeListener(_changed);
    super.dispose();
  }

  void _changed() => setState(() {});

  @override
  Widget build(BuildContext context) =>
      _LangInherited(code: L.code.value, child: Directionality(textDirection: L.dir, child: widget.child));
}

class _LangInherited extends InheritedWidget {
  const _LangInherited({required this.code, required super.child});
  final String code;

  @override
  bool updateShouldNotify(_LangInherited old) => old.code != code;
}

class Text extends StatelessWidget {
  const Text(this.data, {super.key, this.style, this.textAlign, this.maxLines, this.overflow, this.softWrap});
  final String data;
  final TextStyle? style;
  final TextAlign? textAlign;
  final int? maxLines;
  final TextOverflow? overflow;
  final bool? softWrap;

  @override
  Widget build(BuildContext context) {
    context.dependOnInheritedWidgetOfExactType<_LangInherited>();
    return m.Text(L.t(data), style: style, textAlign: textAlign, maxLines: maxLines, overflow: overflow, softWrap: softWrap);
  }
}
