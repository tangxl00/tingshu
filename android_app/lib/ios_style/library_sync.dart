import 'dart:convert';
import 'dart:typed_data';
import 'package:dio/dio.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'models.dart';
import 'storage.dart';

const backupLimit = 8 * 1024 * 1024;
Uri davFile(String input) {
  final uri = Uri.parse(input.trim());
  if (uri.scheme != 'https' ||
      uri.host.isEmpty ||
      uri.userInfo.isNotEmpty ||
      uri.hasQuery ||
      uri.hasFragment) {
    throw const FormatException('请输入 HTTPS 目录地址');
  }
  return uri.replace(
    pathSegments: [
      ...uri.pathSegments.where((s) => s.isNotEmpty),
      'tingshu-v1.json',
    ],
  );
}

class LibraryBackup {
  static String export(LocalStore store) {
    final fav = store.favorites.where((b) => b.source != 'import').toList();
    final hist = store.playbackRecords.where((b) => b.source != 'import').toList();
    final keys = {
      for (final b in fav) b.key,
      for (final h in hist) h.key,
      ...store.libraryKeys,
    };
    return jsonEncode({
      'version': 1,
      'favorites': fav,
      'histories': hist,
      'books': [
        for (final k in keys.where((k) => !k.startsWith('import:')))
          {
            'key': k,
            'group': store.group(k),
            'pinned': store.pinned(k),
            'rate': store.speedFor(k),
            'done': store.finished(k).toList(),
            'marks': [
              for (final h in store.bookmarks(k))
                if (h.chapterId != null)
                  {
                    'chapter': h.chapterId,
                    'title': h.chapterTitle,
                    'position': h.positionMs,
                  },
            ],
          },
      ],
    });
  }

  static Future<void> merge(LocalStore store, String json) async {
    if (utf8.encode(json).length > backupLimit) throw const FormatException();
    final m = jsonDecode(json) as Map<String, dynamic>;
    if (m['version'] != 1) throw const FormatException();
    for (final entry in [
      ...m['favorites'] as List,
      ...m['histories'] as List,
    ]) {
      if (entry is! Map ||
          entry['source'] is! String ||
          entry['albumId'] is! int) {
        throw const FormatException();
      }
    }
    for (final h in m['histories'] as List) {
      if (h['updatedAt'] is! int ||
          h['chapterIdx'] is! int ||
          h['chapterTitle'] is! String ||
          h['positionMs'] is! int ||
          h['positionMs'] > 31536000000 ||
          h['updatedAt'] < 0 ||
          h['durationMs'] is! int ||
          h['albumTitle'] is! String ||
          (h['total'] != null && (h['total'] is! int || h['total'] < 0))) {
        throw const FormatException();
      }
    }
    final fav = [
      for (final b in m['favorites'] as List) FavoriteRecord.fromJson(b),
    ];
    final hist = [
      for (final b in m['histories'] as List) HistoryRecord.fromJson(b),
    ];
    final books = (m['books'] as List).cast<Map<String, dynamic>>();
    bool valid(String k) =>
        RegExp(r'^[\w.-]+:-?\d+$').hasMatch(k) && !k.startsWith('import:');
    if (fav.any((b) => !valid(b.key) || b.title.isEmpty) ||
        hist.any(
          (h) =>
              !valid(h.key) ||
              h.positionMs < 0 ||
              h.durationMs < 0 ||
              h.albumTitle.isEmpty,
        )) {
      throw const FormatException();
    }
    for (final b in books) {
      if (!valid(b['key']) ||
          int.tryParse((b['key'] as String).split(':').last) == null ||
          b['group'] is! String ||
          b['pinned'] is! bool ||
          b['rate'] is! num ||
          b['rate'] < 0.5 ||
          b['rate'] > 4) {
        throw const FormatException();
      }
      for (final id in b['done'] as List) {
        int.parse(id);
      }
      for (final mark in b['marks'] as List) {
        if (mark['chapter'] is! int ||
            mark['position'] is! int ||
            mark['position'] < 0 ||
            mark['position'] > 31536000000 ||
            mark['title'] is! String) {
          throw const FormatException();
        }
      }
    }
    await store.mergeLibrary(fav, hist, books);
  }
}

class SyncScreen extends StatefulWidget {
  const SyncScreen({super.key});
  @override
  State<SyncScreen> createState() => _SyncScreenState();
}

class _SyncScreenState extends State<SyncScreen> {
  final url = TextEditingController(),
      user = TextEditingController(),
      password = TextEditingController();
  bool busy = false;
  String message = '';
  @override
  void dispose() {
    url.dispose();
    user.dispose();
    password.dispose();
    super.dispose();
  }

  Future<void> run(String action) async {
    if (busy) return;
    final store = context.read<LocalStore>();
    if (action != '导出 JSON') {
      final yes = await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
          title: Text(action),
          content: Text(
            action == '上传备份'
                ? '将在所填服务器覆盖 tingshu-v1.json。建议先合并远端记录。'
                : '将合并收藏、书签和已听章节，进度采用较新记录，同名分组和倍速采用备份值。',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(c),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(c, true),
              child: const Text('继续'),
            ),
          ],
        ),
      );
      if (!mounted || yes != true) return;
    }
    setState(() {
      busy = true;
      message = '';
    });
    final http = Dio(
      BaseOptions(
        followRedirects: false,
        connectTimeout: const Duration(seconds: 12),
        receiveTimeout: const Duration(seconds: 25),
        sendTimeout: const Duration(seconds: 25),
      ),
    );
    try {
      if (action == '导出 JSON' || action == '上传备份') {
        final data = Uint8List.fromList(
          utf8.encode(LibraryBackup.export(store)),
        );
        if (data.length > backupLimit) throw const FormatException();
        if (action == '导出 JSON') {
          if (await FilePicker.platform.saveFile(
                fileName: 'tingshu-v1.json',
                bytes: data,
              ) ==
              null) {
            return;
          }
        } else {
          await http.putUri(
            davFile(url.text),
            data: data,
            options: Options(
              headers: headers,
              contentType: 'application/json',
              responseType: ResponseType.plain,
            ),
          );
        }
      } else {
        String json;
        if (action == '导入 JSON') {
          final result = await FilePicker.platform.pickFiles(
            withData: false,
            withReadStream: true,
            type: FileType.custom,
            allowedExtensions: ['json'],
          );
          if (result == null) return;
          final file = result.files.single;
          if (file.size > backupLimit) throw const FormatException();
          final bytes = BytesBuilder();
          await for (final chunk in file.readStream!) {
            if (bytes.length + chunk.length > backupLimit) {
              throw const FormatException();
            }
            bytes.add(chunk);
          }
          json = utf8.decode(bytes.takeBytes());
        } else {
          final response = await http.getUri<ResponseBody>(
            davFile(url.text),
            options: Options(
              headers: headers,
              responseType: ResponseType.stream,
            ),
          );
          final bytes = BytesBuilder();
          await for (final chunk in response.data!.stream) {
            bytes.add(chunk);
            if (bytes.length > backupLimit) throw const FormatException();
          }
          json = utf8.decode(bytes.takeBytes());
        }
        await LibraryBackup.merge(store, json);
      }
      message = '$action完成';
    } on DioException catch (e) {
      message = '连接失败 ${e.response?.statusCode ?? ""}，请检查目录和应用密码';
    } catch (_) {
      message = '操作未完成，请检查地址、备份格式和大小（最多 8 MB）';
    } finally {
      http.close(force: true);
      if (mounted) setState(() => busy = false);
    }
  }

  Map<String, String> get headers => {
    if (user.text.isNotEmpty)
      'Authorization':
          'Basic ${base64Encode(utf8.encode("${user.text}:${password.text}"))}',
  };
  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('备份与同步')),
    body: ListView(
      padding: const EdgeInsets.all(16),
      children: [
        const Text('手动合并两台设备的书架、播放历史、已听章节、书签、分组、置顶和倍速。本地导入的音频和链接不参与同步。'),
        const SizedBox(height: 20),
        const Text(
          'WebDAV',
          style: TextStyle(fontWeight: FontWeight.bold, fontSize: 18),
        ),
        TextField(
          controller: url,
          keyboardType: TextInputType.url,
          decoration: const InputDecoration(labelText: 'HTTPS 目录地址'),
        ),
        TextField(
          controller: user,
          decoration: const InputDecoration(labelText: '账号'),
        ),
        TextField(
          controller: password,
          obscureText: true,
          enableSuggestions: false,
          autocorrect: false,
          decoration: const InputDecoration(labelText: '应用密码'),
        ),
        const SizedBox(height: 14),
        const Text('仅连接你信任的服务器。备份为明文 JSON，账号与密码不会写入备份或保存到设备。'),
        const SizedBox(height: 14),
        for (final s in ['下载合并', '上传备份', '导出 JSON', '导入 JSON'])
          OutlinedButton(onPressed: busy ? null : () => run(s), child: Text(s)),
        if (busy) const LinearProgressIndicator(),
        if (message.isNotEmpty) Text(message),
      ],
    ),
  );
}
