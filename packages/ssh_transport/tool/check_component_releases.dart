import 'dart:convert';
import 'package:tunhub_ssh_transport/tunhub_ssh_transport.dart';

Future<void> main() async {
  final latest = await const GithubComponentReleaseSource().check();
  print(
    jsonEncode({
      'latest': latest,
      'checkedAt': DateTime.now().toUtc().toIso8601String(),
    }),
  );
}
