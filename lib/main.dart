import 'package:flutter/material.dart';

import 'editor.dart';

void main() {
  runApp(MaterialApp(
    title: 'Bhargav Video Editor',
    debugShowCheckedModeBanner: false,
    theme: ThemeData(brightness: Brightness.dark, colorSchemeSeed: Colors.amber),
    home: const Editor(),
  ));
}
