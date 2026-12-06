import 'package:flutter/material.dart';

/// Seletor de hora sempre em 24h: com o aparelho em 12h, digitar 13 a 23 era recusado.
Widget seletor24h(BuildContext context, Widget? filho) => MediaQuery(
      data: MediaQuery.of(context).copyWith(alwaysUse24HourFormat: true),
      child: filho!,
    );
