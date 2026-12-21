import 'package:openmuse_remote_agent/openmuse_remote_agent.dart';

Future<bool?> pickAndSave(
  TaskArtifact file,
  Future<TaskFile> Function() read,
  bool Function() current,
) => throw UnsupportedError('Browser only');
