import 'package:flutter/material.dart';

/// Text that is in English whatever language the app is in: it runs from the left, and a screen reader reads it as
/// English.
class EnglishText extends StatelessWidget {
  const EnglishText(this.text, {super.key, this.style});

  final String text;
  final TextStyle? style;

  @override
  Widget build(BuildContext context) => SizedBox(
        width: double.infinity,
        child: Text.rich(
          TextSpan(text: text, locale: const Locale('en')),
          textDirection: TextDirection.ltr,
          textAlign: TextAlign.left,
          style: style,
        ),
      );
}
