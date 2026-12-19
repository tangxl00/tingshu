import 'package:dio/dio.dart';

import '../core/app_meta.dart';

/// v2.0.7：建议反馈通道，与 iOS 共用同一 Bot / Chat。
class FeedbackService {
  static const String _token = '9207609550:AAGnlsQZD34_KdEwcnro7j26Zd9dLuUiiEw';
  static const String _chatId = '5832294036';

  /// 优化·建议反馈加图片：Telegram sendPhoto multipart 上传。
  static Future<void> sendPhoto(String text, List<int> imageBytes, {String fileName = 'feedback.jpg'}) async {
    final content = text.trim();
    if (content.isEmpty) return;
    final payload = '【听书 Android ${AppMeta.version}】\n$content';
    final file = MultipartFile.fromBytes(imageBytes, filename: fileName);
    final response = await Dio().post(
      'https://api.telegram.org/bot$_token/sendPhoto',
      data: FormData()..fields.add(MapEntry('chat_id', _chatId))
        ..fields.add(MapEntry('caption', payload))
        ..files.add(MapEntry('photo', file)),
      options: Options(sendTimeout: const Duration(seconds: 30),
          receiveTimeout: const Duration(seconds: 30)),
    );
    final data = response.data;
    if (data is! Map || data['ok'] != true) {
      throw Exception(data is Map ? (data['description'] ?? '发送失败') : '发送失败');
    }
  }

  static Future<void> send(String text) async {
    final content = text.trim();
    if (content.isEmpty) return;
    final payload = '【听书 Android ${AppMeta.version}】\n$content';
    final response = await Dio().post(
      'https://api.telegram.org/bot$_token/sendMessage',
      data: {'chat_id': _chatId, 'text': payload},
      options: Options(
        contentType: Headers.formUrlEncodedContentType,
        sendTimeout: const Duration(seconds: 15),
        receiveTimeout: const Duration(seconds: 15),
      ),
    );
    final data = response.data;
    if (data is! Map || data['ok'] != true) {
      throw Exception(data is Map ? (data['description'] ?? '发送失败') : '发送失败');
    }
  }
}
