import 'dart:convert';
import 'dart:io';

import 'package:uuid/uuid.dart';

/// All windows sharing an application support directory use the same table.
class LinuxDownloadStore {
  LinuxDownloadStore(this.support)
    : _directory = Directory('${support.path}/download-state');

  final Directory support;
  final Directory _directory;
  File _file(String name) => File('${_directory.path}/$name');

  Future<T> withTableLock<T>(Future<T> Function() operation) async {
    await _directory.create(recursive: true);
    // Lock a stable inode: saving a snapshot replaces the data file.
    final handle = await _file('table.lock').open(mode: FileMode.append);
    try {
      await handle.lock(FileLock.blockingExclusive);
      return await operation();
    } finally {
      await handle.close();
    }
  }

  Future<List<Map<String, dynamic>>> read(
    Future<List<Map<String, dynamic>>> Function() legacyRows,
  ) async {
    final table = _file('jobs.json');
    if (!await table.exists()) {
      final rows = await legacyRows();
      await write(rows);
      return rows;
    }
    final rows = jsonDecode(await table.readAsString()) as List<dynamic>;
    return rows.cast<Map<String, dynamic>>();
  }

  Future<void> write(List<Map<String, dynamic>> rows) async {
    final temp = _file('jobs.tmp');
    await temp.writeAsString(jsonEncode(rows), flush: true);
    await temp.rename(_file('jobs.json').path);
  }

  File _lease(String id) => _file('job-${Uri.encodeComponent(id)}.lock');

  Future<RandomAccessFile> claim(String id) async {
    await _directory.create(recursive: true);
    final handle = await _lease(id).open(mode: FileMode.append);
    try {
      await handle.lock();
      return handle;
    } catch (_) {
      await handle.close();
      rethrow;
    }
  }

  Future<void> release(String id, RandomAccessFile handle) async {
    try {
      await _lease(id).delete();
    } finally {
      await handle.close();
    }
  }

  /// Called under the table lock, only for a job not active in this isolate.
  Future<bool> hasLiveOwner(String id) async {
    if (!Uuid.isValidUUID(fromString: id)) return false;
    final file = _lease(id);
    final RandomAccessFile handle;
    try {
      handle = await file.open();
    } on PathNotFoundException {
      return false; // Includes interrupted jobs imported from older releases.
    }
    try {
      try {
        await handle.lock(FileLock.shared);
      } on FileSystemException catch (error) {
        // fcntl(F_SETLK) uses EAGAIN or EACCES for a conflicting lock.
        if (error.osError?.errorCode == 11 || error.osError?.errorCode == 13) {
          return true;
        }
        rethrow;
      }
      // The kernel released the owner's exclusive lock when the process exited.
      await file.delete();
      return false;
    } finally {
      await handle.close();
    }
  }
}
