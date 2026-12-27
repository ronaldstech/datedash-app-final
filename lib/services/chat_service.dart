import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:http_parser/http_parser.dart';
import 'dart:async';
import 'dart:io';
import 'dart:convert';
import '../models/chat_model.dart';
import 'connectivity_service.dart';
import 'local_db_service.dart';
import 'profile_service.dart';
import '../config/app_config.dart';

class ChatService {
  final FirebaseFirestore _firestore = FirebaseFirestore.instance;
  final LocalDbService _localDb = LocalDbService();
  final ConnectivityService _connectivity = ConnectivityService();

  static final StreamController<String> _localUpdates =
      StreamController<String>.broadcast();
  static bool _isSyncing = false;

  /// Stream notified whenever a chat's local cache changes (offline send / sync complete).
  static Stream<String> get localUpdates => _localUpdates.stream;

  // Change this to your actual PHP server endpoint
  static const String _uploadEndpoint = AppConfig.chatMediaUploadUrl;

  /// Deterministic chat ID — sorted UIDs joined by underscore
  String getChatId(String uid1, String uid2) {
    final sorted = [uid1, uid2]..sort();
    return '${sorted[0]}_${sorted[1]}';
  }

  /// Creates a chat if it doesn't exist, returns the chat ID.
  /// Offline-first: returns deterministic chat ID immediately when offline.
  Future<String> getOrCreateChat(String myUid, String otherUid) async {
    final chatId = getChatId(myUid, otherUid);
    final isOnline = await _connectivity.checkConnectivity();
    if (!isOnline) {
      return chatId;
    }

    try {
      final docRef = _firestore.collection('chats').doc(chatId);
      final doc = await docRef.get();

      final isMatched = await ProfileService().checkMatchStatus(myUid, otherUid);

      if (!doc.exists) {
        await docRef.set({
          'participants': [myUid, otherUid],
          'lastMessage': '',
          'lastMessageTime': FieldValue.serverTimestamp(),
          'lastMessageSenderId': '',
          'unreadCount': {myUid: 0, otherUid: 0},
          'createdAt': FieldValue.serverTimestamp(),
          'requestStatus': isMatched ? 'accepted' : 'pending',
          'requestSenderId': isMatched ? null : myUid,
        });
      } else {
        final data = doc.data() as Map<String, dynamic>;
        if (!isMatched && data['requestStatus'] == null) {
          await docRef.update({
            'requestStatus': 'pending',
            'requestSenderId': myUid,
          });
        }
      }
    } catch (e) {
      debugPrint('getOrCreateChat offline fallback for $chatId: $e');
    }

    return chatId;
  }

  /// Sends a message offline-first: saves locally as 'pending' immediately,
  /// updates the cached chat list, and syncs to Firestore when online.
  Future<void> sendMessage({
    required String chatId,
    required String senderId,
    required String receiverId,
    required String text,
    MessageType messageType = MessageType.text,
    String? replyToId,
    String? replyToText,
    String? replyToSenderName,
  }) async {
    final trimmed = text.trim();
    if (trimmed.isEmpty) return;

    final msgRef =
        _firestore.collection('chats').doc(chatId).collection('messages').doc();
    final now = DateTime.now();

    final localMessage = ChatMessage(
      id: msgRef.id,
      senderId: senderId,
      text: trimmed,
      timestamp: now,
      isRead: false,
      isDelivered: false,
      messageType: messageType,
      replyToId: replyToId,
      replyToText: replyToText,
      replyToSenderName: replyToSenderName,
      syncStatus: 'pending',
      receiverId: receiverId,
    );

    // 1. Always persist locally first so the message appears immediately offline.
    await _localDb.insertMessage(localMessage, chatId);
    await _localDb.updateChatLastMessageLocal(
      chatId: chatId,
      senderId: senderId,
      receiverId: receiverId,
      lastMessage: trimmed,
      lastMessageTime: now,
    );
    _localUpdates.add(chatId);

    // 2. Attempt immediate sync if online; otherwise keep queued for reconnect.
    final isOnline = await _connectivity.checkConnectivity();
    if (!isOnline) {
      debugPrint('Offline: message ${localMessage.id} queued for sync.');
      return;
    }

    try {
      await _syncSingleMessage(
        chatId: chatId,
        receiverId: receiverId,
        message: localMessage,
      );
    } catch (e) {
      debugPrint('Send sync deferred for ${localMessage.id}: $e');
      // Keep syncStatus = 'pending' so syncPendingMessages() retries on reconnect.
    }
  }

  Future<void> _syncSingleMessage({
    required String chatId,
    required String receiverId,
    required ChatMessage message,
  }) async {
    // Update daily message count for non-premium users (best effort).
    try {
      final senderRef = _firestore.collection('users').doc(message.senderId);
      final senderDoc = await senderRef.get();
      if (senderDoc.exists) {
        final data = senderDoc.data() as Map<String, dynamic>;
        final bool isPremium = data['isPremium'] == true;
        if (!isPremium) {
          final String today = DateTime.now().toIso8601String().split('T')[0];
          final String? lastReset = data['lastMessageResetDate']?.toString();
          int dailyCount = (data['dailyMessageCount'] as num?)?.toInt() ?? 0;
          if (lastReset != today) {
            dailyCount = 0;
          }
          await senderRef.update({
            'dailyMessageCount': dailyCount + 1,
            'lastMessageResetDate': today,
          });
        }
      }
    } catch (e) {
      debugPrint('Daily message count update skipped during sync: $e');
    }

    final chatRef = _firestore.collection('chats').doc(chatId);
    final msgRef = chatRef.collection('messages').doc(message.id);

    // Ensure the parent chat document exists (e.g. created while offline).
    final chatSnap = await chatRef.get();
    final batch = _firestore.batch();

    if (!chatSnap.exists) {
      batch.set(chatRef, {
        'participants': [message.senderId, receiverId],
        'lastMessage': message.text,
        'lastMessageTime': FieldValue.serverTimestamp(),
        'lastMessageSenderId': message.senderId,
        'unreadCount': {message.senderId: 0, receiverId: 1},
        'createdAt': FieldValue.serverTimestamp(),
        'requestStatus': 'accepted',
      }, SetOptions(merge: true));
    } else {
      batch.update(chatRef, {
        'lastMessage': message.text,
        'lastMessageTime': FieldValue.serverTimestamp(),
        'lastMessageSenderId': message.senderId,
        'unreadCount.$receiverId': FieldValue.increment(1),
      });
    }

    batch.set(msgRef, {
      'senderId': message.senderId,
      'text': message.text,
      'timestamp': FieldValue.serverTimestamp(),
      'isRead': false,
      'isDelivered': true,
      'messageType': message.messageType.toString().split('.').last,
      if (message.mediaUrl != null) 'mediaUrl': message.mediaUrl,
      if (message.voiceDuration != null) 'voiceDuration': message.voiceDuration,
      'replyToId': message.replyToId,
      'replyToText': message.replyToText,
      'replyToSenderName': message.replyToSenderName,
    });

    await batch.commit();
    await _localDb.markMessageSynced(message.id);
    _localUpdates.add(chatId);
  }

  /// Syncs all locally queued ('pending') messages to Firestore in order.
  Future<void> syncPendingMessages() async {
    if (_isSyncing) return;
    final isOnline = await _connectivity.checkConnectivity();
    if (!isOnline) return;

    _isSyncing = true;
    try {
      final pending = await _localDb.getPendingMessages();
      if (pending.isEmpty) return;

      debugPrint('Syncing ${pending.length} pending chat message(s)...');
      for (final item in pending) {
        final chatId = item['chatId'] as String;
        final message = item['message'] as ChatMessage;
        String receiverId = (item['receiverId'] as String?) ?? '';

        if (receiverId.isEmpty) {
          final parts = chatId.split('_');
          receiverId = parts.firstWhere(
            (id) => id != message.senderId,
            orElse: () => '',
          );
        }

        if (receiverId.isEmpty) continue;

        try {
          await _syncSingleMessage(
            chatId: chatId,
            receiverId: receiverId,
            message: message,
          );
        } catch (e) {
          debugPrint('Failed to sync pending message ${message.id}: $e');
          // Stop on first failure (likely lost connection again); retry next reconnect.
          break;
        }
      }
    } finally {
      _isSyncing = false;
    }
  }

  /// Send a message with media (image, voice, GIF, etc.)
  Future<void> sendMediaMessage({
    required String chatId,
    required String senderId,
    required String receiverId,
    required String text,
    required MessageType messageType,
    required String mediaUrl,
    int? voiceDuration,
    String? replyToId,
    String? replyToText,
    String? replyToSenderName,
  }) async {
    final msgRef =
        _firestore.collection('chats').doc(chatId).collection('messages').doc();

    // --- Daily Free Message Limit Check ---
    final senderRef = _firestore.collection('users').doc(senderId);
    final senderDoc = await senderRef.get();
    if (senderDoc.exists) {
      final data = senderDoc.data() as Map<String, dynamic>;
      final bool isPremium = data['isPremium'] == true;
      
      if (!isPremium) {
        final String today = DateTime.now().toIso8601String().split('T')[0];
        final String? lastReset = data['lastMessageResetDate']?.toString();
        int dailyCount = (data['dailyMessageCount'] as num?)?.toInt() ?? 0;
        
        if (lastReset != today) {
          dailyCount = 0;
        }
        
        // We no longer throw an exception here. 
        // The client-side handles charging sparks after the 5 free messages are used up.
        
        await senderRef.update({
          'dailyMessageCount': dailyCount + 1,
          'lastMessageResetDate': today,
        });
      }
    }
    // ----------------------------------------

    // Create a local message object for caching
    final localMessage = ChatMessage(
      id: msgRef.id,
      senderId: senderId,
      text: text,
      timestamp: DateTime.now(),
      isRead: false,
      isDelivered: true,
      messageType: messageType,
      mediaUrl: mediaUrl,
      voiceDuration: voiceDuration,
      replyToId: replyToId,
      replyToText: replyToText,
      replyToSenderName: replyToSenderName,
    );

    try {
      final batch = _firestore.batch();

      // Add message to Firestore
      batch.set(msgRef, {
        'senderId': senderId,
        'text': text,
        'timestamp': FieldValue.serverTimestamp(),
        'isRead': false,
        'isDelivered': true,
        'messageType': messageType.toString().split('.').last,
        'mediaUrl': mediaUrl,
        'voiceDuration': voiceDuration,
        'replyToId': replyToId,
        'replyToText': replyToText,
        'replyToSenderName': replyToSenderName,
      });

      // Update chat metadata
      final displayText = messageType == MessageType.image
          ? '📷 Image'
          : messageType == MessageType.voice
              ? '🎤 Voice message'
              : messageType == MessageType.gif
                  ? '🎬 GIF'
                  : text;

      final chatRef = _firestore.collection('chats').doc(chatId);
      batch.update(chatRef, {
        'lastMessage': displayText,
        'lastMessageTime': FieldValue.serverTimestamp(),
        'lastMessageSenderId': senderId,
        'unreadCount.$receiverId': FieldValue.increment(1),
      });

      await batch.commit();

      // Cache locally after successful send
      await _localDb.insertMessage(localMessage, chatId);
    } catch (e) {
      debugPrint('Error sending media message: $e');
      // Still cache locally even if Firestore fails
      await _localDb.insertMessage(localMessage, chatId);
      rethrow;
    }
  }

  /// Sends a meetup request message
  Future<void> sendMeetupMessage({
    required String chatId,
    required String senderId,
    required String receiverId,
    required String meetupId,
    required String text, // e.g. "Proposed a meetup on May 20, 2024 at 18:00"
  }) async {
    final msgRef =
        _firestore.collection('chats').doc(chatId).collection('messages').doc();

    // --- Daily Free Message Limit Check ---
    final senderRef = _firestore.collection('users').doc(senderId);
    final senderDoc = await senderRef.get();
    if (senderDoc.exists) {
      final data = senderDoc.data() as Map<String, dynamic>;
      final bool isPremium = data['isPremium'] == true;
      
      if (!isPremium) {
        final String today = DateTime.now().toIso8601String().split('T')[0];
        final String? lastReset = data['lastMessageResetDate']?.toString();
        int dailyCount = (data['dailyMessageCount'] as num?)?.toInt() ?? 0;
        
        if (lastReset != today) {
          dailyCount = 0;
        }
        
        // We no longer throw an exception here. 
        // The client-side handles charging sparks after the 5 free messages are used up.
        
        await senderRef.update({
          'dailyMessageCount': dailyCount + 1,
          'lastMessageResetDate': today,
        });
      }
    }
    // ----------------------------------------

    final localMessage = ChatMessage(
      id: msgRef.id,
      senderId: senderId,
      text: text,
      timestamp: DateTime.now(),
      isRead: false,
      isDelivered: true,
      messageType: MessageType.meetup,
      mediaUrl: meetupId, // Use mediaUrl to store meetupId
    );

    try {
      final batch = _firestore.batch();

      batch.set(msgRef, {
        'senderId': senderId,
        'text': text,
        'timestamp': FieldValue.serverTimestamp(),
        'isRead': false,
        'isDelivered': true,
        'messageType': MessageType.meetup.toString().split('.').last,
        'mediaUrl': meetupId,
      });

      final chatRef = _firestore.collection('chats').doc(chatId);
      batch.update(chatRef, {
        'lastMessage': '📅 Meetup Proposal',
        'lastMessageTime': FieldValue.serverTimestamp(),
        'lastMessageSenderId': senderId,
        'unreadCount.$receiverId': FieldValue.increment(1),
      });

      await batch.commit();
      await _localDb.insertMessage(localMessage, chatId);
    } catch (e) {
      debugPrint('Error sending meetup message: $e');
      await _localDb.insertMessage(localMessage, chatId);
      rethrow;
    }
  }

  /// Sends a Super Request (boosts existing conversation/message to top with glowing highlight)
  Future<void> sendSuperRequest({
    required String chatId,
    required String senderId,
    required String receiverId,
    required String text,
  }) async {
    final batch = _firestore.batch();
    final chatRef = _firestore.collection('chats').doc(chatId);

    // Fetch existing messages to see if there is an existing last message
    final messagesSnap = await chatRef
        .collection('messages')
        .orderBy('timestamp', descending: true)
        .limit(1)
        .get();

    if (messagesSnap.docs.isNotEmpty) {
      // Highlight the existing latest message & refresh its timestamp to now
      final lastDoc = messagesSnap.docs.first;
      final lastData = lastDoc.data();
      final messageText = text.isNotEmpty && text != 'Sent a Super Request! 🔥' 
          ? text 
          : (lastData['text'] as String? ?? 'Sent a Super Request! 🔥');

      batch.update(lastDoc.reference, {
        'isSuperRequest': true,
        'timestamp': FieldValue.serverTimestamp(),
      });

      batch.update(chatRef, {
        'isSuperRequest': true,
        'lastMessage': '🔥 Super Request: $messageText',
        'lastMessageTime': FieldValue.serverTimestamp(),
        'lastMessageSenderId': senderId,
        'unreadCount.$receiverId': FieldValue.increment(1),
      });

      await batch.commit();

      final localChat = await _localDb.getChatById(chatId);
      if (localChat != null) {
        await _localDb.insertOrUpdateChat(Chat(
          id: localChat.id,
          participants: localChat.participants,
          lastMessage: '🔥 Super Request: $messageText',
          lastMessageTime: DateTime.now(),
          lastMessageSenderId: senderId,
          unreadCount: localChat.unreadCount,
          isSuperRequest: true,
        ));
      }
    } else {
      // If no message exists yet, create a new super request message
      final msgRef = chatRef.collection('messages').doc();

      batch.update(chatRef, {
        'isSuperRequest': true,
        'lastMessage': '🔥 Super Request: $text',
        'lastMessageTime': FieldValue.serverTimestamp(),
        'lastMessageSenderId': senderId,
        'unreadCount.$receiverId': FieldValue.increment(1),
      });

      batch.set(msgRef, {
        'senderId': senderId,
        'text': text,
        'timestamp': FieldValue.serverTimestamp(),
        'isRead': false,
        'isDelivered': true,
        'messageType': 'text',
        'isSuperRequest': true,
      });

      await batch.commit();

      final localChat = await _localDb.getChatById(chatId);
      if (localChat != null) {
        await _localDb.insertOrUpdateChat(Chat(
          id: localChat.id,
          participants: localChat.participants,
          lastMessage: '🔥 Super Request: $text',
          lastMessageTime: DateTime.now(),
          lastMessageSenderId: senderId,
          unreadCount: localChat.unreadCount,
          isSuperRequest: true,
        ));
      }
    }
  }

  /// Sends a gift in chat, deducting sparks from sender
  Future<void> sendGift({
    required String chatId,
    required String senderId,
    required String receiverId,
    required String giftType,
    required int giftValue,
  }) async {
    final batch = _firestore.batch();
    final chatRef = _firestore.collection('chats').doc(chatId);
    final msgRef = chatRef.collection('messages').doc();
    final senderRef = _firestore.collection('users').doc(senderId);
    final receiverRef = _firestore.collection('users').doc(receiverId);

    // 1. Deduct sparks from sender
    batch.update(senderRef, {
      'credits': FieldValue.increment(-giftValue),
    });

    // 2. Add sparks to receiver
    batch.update(receiverRef, {
      'credits': FieldValue.increment(giftValue),
    });

    // 3. Add gift message
    final text = 'sent you a $giftType!';
    batch.set(msgRef, {
      'senderId': senderId,
      'text': text,
      'timestamp': FieldValue.serverTimestamp(),
      'isRead': false,
      'isDelivered': true,
      'messageType': 'gift',
      'giftType': giftType,
      'giftValue': giftValue,
    });

    // 3. Update chat meta
    batch.update(chatRef, {
      'lastMessage': '🎁 $giftType',
      'lastMessageTime': FieldValue.serverTimestamp(),
      'lastMessageSenderId': senderId,
      'unreadCount.$receiverId': FieldValue.increment(1),
    });

    await batch.commit();

    // Cache locally
    final localMessage = ChatMessage(
      id: msgRef.id,
      senderId: senderId,
      text: text,
      timestamp: DateTime.now(),
      messageType: MessageType.gift,
      giftType: giftType,
      giftValue: giftValue,
    );
    await _localDb.insertMessage(localMessage, chatId);
  }

  /// Upload a file to PHP backend server
  Future<String> uploadFile({
    required String filePath,
    required String fileType, // 'images', 'voice', 'gifs'
    required String chatId,
    required String userId,
  }) async {
    try {
      final file = File(filePath);
      if (!file.existsSync()) {
        throw Exception('File not found: $filePath');
      }

      // Safe extension extraction
      String fileExtension = '';
      if (filePath.contains('.')) {
        fileExtension = filePath.split('.').last.toLowerCase();
      }

      // Fallback to jpg if the extension is missing or invalid for web standards
      const validExtensions = ['jpg', 'jpeg', 'png', 'gif', 'webp'];
      if (fileExtension.isEmpty || !validExtensions.contains(fileExtension)) {
        fileExtension = 'jpg';
      }

      // Determine proper mime subtype
      final mimeSubtype = fileExtension == 'jpg' ? 'jpeg' : fileExtension;

      // Create multipart request
      var request = http.MultipartRequest('POST', Uri.parse(_uploadEndpoint));

      // Add file to request
      request.files.add(
        await http.MultipartFile.fromPath(
          'file',
          filePath,
          filename:
              '${DateTime.now().millisecondsSinceEpoch}_$userId.$fileExtension',
          contentType: MediaType('image', mimeSubtype),
        ),
      );

      // Add metadata
      request.fields['chatId'] = chatId;
      request.fields['userId'] = userId;
      request.fields['fileType'] = fileType;

      // Send request
      var streamResponse =
          await request.send().timeout(const Duration(seconds: 60));
      var response = await http.Response.fromStream(streamResponse);

      if (response.statusCode != 200) {
        throw Exception(
            'Upload failed with status ${response.statusCode}: ${response.body}');
      }

      // Parse response
      final Map<String, dynamic> data =
          jsonDecode(response.body) as Map<String, dynamic>;

      if (data['success'] == true && data['file_url'] != null) {
        String url = data['file_url'] as String;
        // Fix for backend script upload2.php omitting the app directory
        if (url.contains('unimarket-mw.com/uploads/')) {
          url = url.replaceFirst('unimarket-mw.com/uploads/',
              'unimarket-mw.com/snellum/api/uploads/');
        }
        return url;
      } else {
        throw Exception(data['error'] ?? 'Unknown error');
      }
    } catch (e) {
      debugPrint('Error uploading file: $e');
      rethrow;
    }
  }

  /// Stream of messages for a chat (real-time with local fallback)
  Stream<List<ChatMessage>> getMessagesStream(String chatId) {
    return _firestore
        .collection('chats')
        .doc(chatId)
        .collection('messages')
        .snapshots(includeMetadataChanges: true)
        .map((snap) {
      final messages = snap.docs.map(ChatMessage.fromDoc).toList();

      // Sort in Dart to include messages with null timestamps (pending server sync)
      // null timestamps are handled by ChatMessage.fromDoc using DateTime.now()
      messages.sort((a, b) => a.timestamp.compareTo(b.timestamp));

      // Cache messages to local DB
      _localDb.insertMessages(messages, chatId);
      return messages;
    }).handleError((error) {
      debugPrint('Error in getMessagesStream: $error');
      // Return cached messages on error
      return _localDb.getMessagesForChat(chatId);
    });
  }

  /// Get messages since a specific timestamp (for incremental sync)
  Future<List<ChatMessage>> getMessagesSinceTimestamp(
    String chatId,
    DateTime? sinceTimestamp,
  ) async {
    try {
      final query = _firestore
          .collection('chats')
          .doc(chatId)
          .collection('messages')
          .orderBy('timestamp', descending: false);

      final targetQuery = sinceTimestamp != null
          ? query.where('timestamp',
              isGreaterThan: Timestamp.fromDate(sinceTimestamp))
          : query;

      final snap = await targetQuery.get();
      final messages = snap.docs.map(ChatMessage.fromDoc).toList();

      // Cache new messages
      if (messages.isNotEmpty) {
        await _localDb.insertMessages(messages, chatId);
      }

      return messages;
    } catch (e) {
      debugPrint('Error fetching messages since timestamp: $e');
      return [];
    }
  }

  /// Offline-first stream: immediately emits cached SQLite messages (including
  /// locally queued 'pending' messages), then keeps merging live Firestore updates
  /// and local outbox changes in real time.
  Stream<List<ChatMessage>> getMessagesStreamSmart(
    String chatId, {
    int limit = 25,
  }) {
    late StreamController<List<ChatMessage>> controller;
    StreamSubscription<QuerySnapshot>? firestoreSub;
    StreamSubscription<String>? localSub;
    List<ChatMessage> latestRemote = const [];

    Future<void> emitMerged() async {
      if (controller.isClosed) return;
      final cachedMessages = await _localDb.getMessagesForChat(chatId);
      final Map<String, ChatMessage> messageMap = {};

      // Start with cached messages (ensures offline history & pending queue are visible).
      for (final msg in cachedMessages) {
        messageMap[msg.id] = msg;
      }

      // Overlay synced Firestore messages (authoritative server state).
      for (final msg in latestRemote) {
        final existing = messageMap[msg.id];
        if (existing != null &&
            existing.syncStatus == 'pending' &&
            msg.syncStatus == 'pending') {
          messageMap[msg.id] = existing;
        } else {
          messageMap[msg.id] = msg;
        }
      }

      final combined = messageMap.values.toList()
        ..sort((a, b) => b.timestamp.compareTo(a.timestamp));

      final limited = combined.length > limit
          ? combined.sublist(0, limit)
          : combined;

      if (!controller.isClosed) {
        controller.add(limited);
      }
    }

    controller = StreamController<List<ChatMessage>>(
      onListen: () {
        // 1. Emit cached messages immediately for instant offline-first rendering.
        emitMerged();

        // 2. Re-emit whenever a local send or sync completion happens for this chat.
        localSub = localUpdates
            .where((updatedChatId) => updatedChatId == chatId)
            .listen((_) => emitMerged());

        // 3. Stream live Firestore messages and persist them to SQLite.
        firestoreSub = _firestore
            .collection('chats')
            .doc(chatId)
            .collection('messages')
            .orderBy('timestamp', descending: true)
            .limit(limit)
            .snapshots(includeMetadataChanges: true)
            .listen(
          (snap) async {
            final firestoreMessages =
                snap.docs.map(ChatMessage.fromDoc).toList();
            latestRemote = firestoreMessages;

            final syncedMessages = firestoreMessages
                .where((m) => m.syncStatus == 'synced')
                .toList();
            if (syncedMessages.isNotEmpty) {
              await _localDb.insertMessages(syncedMessages, chatId);
            }

            await emitMerged();
          },
          onError: (error) {
            debugPrint('Error in smart message stream (using cache): $error');
            emitMerged();
          },
        );
      },
      onCancel: () async {
        await firestoreSub?.cancel();
        await localSub?.cancel();
      },
    );

    return controller.stream;
  }

  /// Upload a voice note (.m4a) to PHP backend server
  Future<String> uploadVoiceFile({
    required String filePath,
    required String chatId,
    required String userId,
  }) async {
    try {
      final file = File(filePath);
      if (!file.existsSync()) {
        throw Exception('Voice file not found: $filePath');
      }

      var request = http.MultipartRequest('POST', Uri.parse(_uploadEndpoint));

      request.files.add(
        await http.MultipartFile.fromPath(
          'file',
          filePath,
          filename: '${DateTime.now().millisecondsSinceEpoch}_$userId.m4a',
          contentType: MediaType('audio', 'm4a'),
        ),
      );

      request.fields['chatId'] = chatId;
      request.fields['userId'] = userId;
      request.fields['fileType'] = 'voice';

      var streamResponse =
          await request.send().timeout(const Duration(seconds: 60));
      var response = await http.Response.fromStream(streamResponse);

      if (response.statusCode != 200) {
        throw Exception(
            'Upload failed with status ${response.statusCode}: ${response.body}');
      }

      final Map<String, dynamic> data =
          jsonDecode(response.body) as Map<String, dynamic>;

      if (data['success'] == true && data['file_url'] != null) {
        String url = data['file_url'] as String;
        if (url.contains('unimarket-mw.com/uploads/')) {
          url = url.replaceFirst('unimarket-mw.com/uploads/',
              'unimarket-mw.com/snellum/api/uploads/');
        }
        return url;
      } else {
        throw Exception(data['error'] ?? 'Unknown error');
      }
    } catch (e) {
      debugPrint('Error uploading voice file: $e');
      rethrow;
    }
  }

  Stream<List<Chat>> getChatsStream(String uid) {
    late StreamController<List<Chat>> controller;
    StreamSubscription<QuerySnapshot>? firestoreSub;
    StreamSubscription<String>? localSub;

    List<Chat> sortChats(List<Chat> chats) {
      chats.sort((a, b) {
        if (a.isSuperRequest && !b.isSuperRequest) return -1;
        if (!a.isSuperRequest && b.isSuperRequest) return 1;

        final aTime =
            a.lastMessageTime ?? DateTime.fromMillisecondsSinceEpoch(0);
        final bTime =
            b.lastMessageTime ?? DateTime.fromMillisecondsSinceEpoch(0);
        return bTime.compareTo(aTime);
      });
      return chats;
    }

    Future<void> emitCached() async {
      if (controller.isClosed) return;
      final cached = await _localDb.getChatsForUser(uid);
      if (!controller.isClosed) {
        controller.add(sortChats(List<Chat>.from(cached)));
      }
    }

    controller = StreamController<List<Chat>>(
      onListen: () {
        emitCached();

        localSub = localUpdates.listen((_) => emitCached());

        firestoreSub = _firestore
            .collection('chats')
            .where('participants', arrayContains: uid)
            .snapshots()
            .listen(
          (snap) async {
            final chats = snap.docs
                .map(Chat.fromDoc)
                .where((chat) => !chat.deletedBy.contains(uid))
                .toList();
            for (final chat in chats) {
              await _localDb.insertOrUpdateChat(chat);
            }
            if (!controller.isClosed) {
              controller.add(sortChats(chats));
            }
          },
          onError: (error) {
            debugPrint('Error in getChatsStream (using cache): $error');
            emitCached();
          },
        );
      },
      onCancel: () async {
        await firestoreSub?.cancel();
        await localSub?.cancel();
      },
    );

    return controller.stream;
  }

  /// Deletes a chat for the specific user (soft delete on server + remove from local DB)
  Future<void> deleteChatForUser(String chatId, String userId) async {
    try {
      final chatRef = _firestore.collection('chats').doc(chatId);
      await chatRef.update({
        'deletedBy': FieldValue.arrayUnion([userId]),
      });
      await _localDb.deleteChat(chatId);
    } catch (e) {
      debugPrint('Error deleting chat for user: $e');
      rethrow;
    }
  }

  /// Mark message as read
  Future<void> markMessageAsRead(
    String chatId,
    String messageId,
  ) async {
    try {
      await _firestore
          .collection('chats')
          .doc(chatId)
          .collection('messages')
          .doc(messageId)
          .update({
        'isRead': true,
      });
      // Also update local DB
      await _localDb.updateMessageReadStatus(messageId, true);
    } catch (e) {
      debugPrint('Error marking message as read: $e');
      // Still update local DB even if Firestore fails
      await _localDb.updateMessageReadStatus(messageId, true);
    }
  }

  /// Mark all messages from a sender as read
  Future<void> markAllMessagesAsRead(
    String chatId,
    String senderId,
    String myUid,
  ) async {
    try {
      final messagesRef = _firestore
          .collection('chats')
          .doc(chatId)
          .collection('messages')
          .where('senderId', isEqualTo: senderId)
          .where('isRead', isEqualTo: false);

      final snapshot = await messagesRef.get();
      final batch = _firestore.batch();

      for (final doc in snapshot.docs) {
        batch.update(doc.reference, {'isRead': true});
      }

      // Update unread count
      batch.update(
        _firestore.collection('chats').doc(chatId),
        {
          'unreadCount.$myUid': 0,
        },
      );

      await batch.commit();
    } catch (e) {
      debugPrint('Error marking all messages as read: $e');
    }
  }

  /// Set user online status
  Future<void> setUserOnline(String uid, bool isOnline) async {
    try {
      await _firestore.collection('users').doc(uid).set(
        {
          'isOnline': isOnline,
          'lastSeen': FieldValue.serverTimestamp(),
        },
        SetOptions(merge: true),
      );
    } catch (e) {
      debugPrint('Error setting user online status: $e');
    }
  }

  /// Stream user's online status
  Stream<bool> getUserOnlineStatus(String uid) {
    return _firestore.collection('users').doc(uid).snapshots().map((snap) {
      if (!snap.exists) return false;
      final data = snap.data();
      if (data == null) return false;

      final isOnlineFlag = (data['isOnline'] as bool?) ?? false;
      if (!isOnlineFlag) return false;

      // Check lastSeen timestamp freshness to prevent stale online status
      final lastSeenRaw = data['lastSeen'];
      if (lastSeenRaw is Timestamp) {
        final lastSeen = lastSeenRaw.toDate();
        final diffInSeconds = DateTime.now().difference(lastSeen).inSeconds;
        // If lastSeen was over 2 minutes (120 seconds) ago, treat as offline
        if (diffInSeconds > 120) {
          return false;
        }
      }

      return true;
    }).handleError((error) {
      debugPrint('Error getting user online status: $error');
      return false;
    });
  }

  /// Marks all messages as read when opening a chat and expires any active super request
  Future<void> markAsRead(String chatId, String myUid) async {
    try {
      final chatRef = _firestore.collection('chats').doc(chatId);
      final chatDoc = await chatRef.get();

      if (chatDoc.exists) {
        final data = chatDoc.data()!;
        final isSuper = data['isSuperRequest'] as bool? ?? false;

        Map<String, dynamic> updateData = {
          'unreadCount.$myUid': 0,
        };

        // When the chat is opened, the super request status expires
        if (isSuper) {
          updateData['isSuperRequest'] = false;
        }

        await chatRef.update(updateData);

        // Update local SQLite cache immediately
        final localChat = await _localDb.getChatById(chatId);
        if (localChat != null) {
          final updatedUnread = Map<String, int>.from(localChat.unreadCount);
          updatedUnread[myUid] = 0;
          await _localDb.insertOrUpdateChat(Chat(
            id: localChat.id,
            participants: localChat.participants,
            lastMessage: localChat.lastMessage,
            lastMessageTime: localChat.lastMessageTime,
            lastMessageSenderId: localChat.lastMessageSenderId,
            unreadCount: updatedUnread,
            isSuperRequest: false,
            requestStatus: localChat.requestStatus,
            requestSenderId: localChat.requestSenderId,
            deletedBy: localChat.deletedBy,
          ));
        }
      }

      // Mark all unread messages as read
      final messagesRef = _firestore
          .collection('chats')
          .doc(chatId)
          .collection('messages')
          .where('isRead', isEqualTo: false);

      final snapshot = await messagesRef.get();
      final batch = _firestore.batch();

      for (final doc in snapshot.docs) {
        batch.update(doc.reference, {'isRead': true});
      }

      await batch.commit();
    } catch (e) {
      debugPrint('Error marking as read: $e');
    }
  }

  /// Expires a super request on a chat so it immediately drops priority and badge
  Future<void> expireSuperRequest(String chatId) async {
    try {
      final chatRef = _firestore.collection('chats').doc(chatId);
      await chatRef.update({'isSuperRequest': false});

      final localChat = await _localDb.getChatById(chatId);
      if (localChat != null) {
        await _localDb.insertOrUpdateChat(Chat(
          id: localChat.id,
          participants: localChat.participants,
          lastMessage: localChat.lastMessage,
          lastMessageTime: localChat.lastMessageTime,
          lastMessageSenderId: localChat.lastMessageSenderId,
          unreadCount: localChat.unreadCount,
          isSuperRequest: false,
          requestStatus: localChat.requestStatus,
          requestSenderId: localChat.requestSenderId,
          deletedBy: localChat.deletedBy,
        ));
      }
    } catch (e) {
      debugPrint('Error expiring super request: $e');
    }
  }

  /// Sets typing status for the current user in a chat
  Future<void> setTypingStatus(String chatId, String userId, bool isTyping) async {
    try {
      await _firestore.collection('chats').doc(chatId).update({
        'typingStatus.$userId': isTyping,
      });
    } catch (e) {
      debugPrint('Error updating typing status: $e');
    }
  }

  /// Streams the typing status of the other user in a chat
  Stream<bool> getTypingStream(String chatId, String otherUserId) {
    return _firestore.collection('chats').doc(chatId).snapshots().map((snap) {
      if (!snap.exists) return false;
      final data = snap.data();
      if (data == null) return false;
      final typingMap = data['typingStatus'] as Map<String, dynamic>?;
      return typingMap?[otherUserId] == true;
    }).handleError((error) {
      debugPrint('Error in getTypingStream: $error');
      return false;
    });
  }

  /// Get total unread message count for a user
  Stream<int> getUnreadMessageCountStream(String uid) {
    return _firestore
        .collection('chats')
        .where('participants', arrayContains: uid)
        .snapshots()
        .map((snap) {
      int totalUnread = 0;
      for (final doc in snap.docs) {
        final data = doc.data();
        final unreadCount = data['unreadCount'] as Map<dynamic, dynamic>?;
        if (unreadCount != null) {
          final userUnread = unreadCount[uid];
          if (userUnread is int) {
            totalUnread += userUnread;
          }
        }
      }
      return totalUnread;
    }).handleError((error) {
      debugPrint('Error getting unread count: $error');
      return 0;
    });
  }

  /// Deletes all messages in a chat and resets metadata
  Future<void> clearChat(String chatId) async {
    try {
      // Delete messages in batches of 500 (Firestore limit)
      while (true) {
        final snap = await _firestore
            .collection('chats')
            .doc(chatId)
            .collection('messages')
            .limit(500)
            .get();

        if (snap.docs.isEmpty) break;

        final batch = _firestore.batch();
        for (final doc in snap.docs) {
          batch.delete(doc.reference);
        }
        await batch.commit();
      }

      // Reset chat metadata
      await _firestore.collection('chats').doc(chatId).update({
        'lastMessage': '',
        'lastMessageTime': FieldValue.serverTimestamp(),
        'lastMessageSenderId': '',
      });

      // Clear local SQLite cache
      await _localDb.deleteMessagesForChat(chatId);
    } catch (e) {
      debugPrint('Error clearing chat: $e');
      rethrow;
    }
  }

  /// Edits a message's text
  Future<void> editMessage(
      String chatId, String messageId, String newText) async {
    try {
      final trimmed = newText.trim();
      if (trimmed.isEmpty) return;

      final batch = _firestore.batch();
      final msgRef = _firestore
          .collection('chats')
          .doc(chatId)
          .collection('messages')
          .doc(messageId);

      batch.update(msgRef, {
        'text': trimmed,
        'isEdited': true,
      });

      // Update chat meta if this was the last message
      final chatDoc = await _firestore.collection('chats').doc(chatId).get();
      if (chatDoc.exists) {
        // We can't easily know if this EXACT message was the last one without checking id
        // but checking the timestamp proximity is a good heuristic if we don't have lastMsgId in chat meta.
        // For now, let's just update lastMessage if it matches the previous text or just always update if it's the sender
        // A better way would be to check the actual last message in the collection.

        final lastMsgs = await _firestore
            .collection('chats')
            .doc(chatId)
            .collection('messages')
            .orderBy('timestamp', descending: true)
            .limit(1)
            .get();

        if (lastMsgs.docs.isNotEmpty && lastMsgs.docs.first.id == messageId) {
          batch.update(_firestore.collection('chats').doc(chatId), {
            'lastMessage': trimmed,
          });
        }
      }

      await batch.commit();
      await _localDb.updateMessageTextOrStatus(messageId,
          text: trimmed, isEdited: true);
    } catch (e) {
      debugPrint('Error editing message: $e');
      rethrow;
    }
  }

  /// Soft deletes a message
  Future<void> deleteMessage(String chatId, String messageId) async {
    try {
      final batch = _firestore.batch();
      final msgRef = _firestore
          .collection('chats')
          .doc(chatId)
          .collection('messages')
          .doc(messageId);

      batch.update(msgRef, {
        'text': 'This message was deleted',
        'isDeleted': true,
        'mediaUrl': null,
        'voiceDuration': null,
      });

      // Update chat meta if this was the last message
      final lastMsgs = await _firestore
          .collection('chats')
          .doc(chatId)
          .collection('messages')
          .orderBy('timestamp', descending: true)
          .limit(1)
          .get();

      if (lastMsgs.docs.isNotEmpty && lastMsgs.docs.first.id == messageId) {
        batch.update(_firestore.collection('chats').doc(chatId), {
          'lastMessage': 'This message was deleted',
        });
      }

      await batch.commit();
      await _localDb.updateMessageTextOrStatus(messageId,
          text: 'This message was deleted', isDeleted: true);
    } catch (e) {
      debugPrint('Error deleting message: $e');
      rethrow;
    }
  }

  /// Set or clear a reaction on a message (single emoji per user -> toggle).
  /// Returns the emoji now attached (null if cleared).
  Future<String?> updateMessageReaction(
    String chatId,
    String messageId,
    String userId,
    String emoji, {
    String? currentEmoji,
  }) async {
    try {
      final msgRef = _firestore
          .collection('chats')
          .doc(chatId)
          .collection('messages')
          .doc(messageId);

      if (emoji == currentEmoji) {
        await msgRef.update({
          'reactions.$userId': FieldValue.delete(),
        });
        return null;
      }

      await msgRef.update({
        'reactions.$userId': emoji,
      });
      return emoji;
    } catch (e) {
      debugPrint('Error updating reaction: $e');
      rethrow;
    }
  }

  /// Stream of a single chat document
  Stream<Chat?> getChatStream(String chatId) {
    return _firestore.collection('chats').doc(chatId).snapshots().map((snap) {
      if (!snap.exists || snap.data() == null) return null;
      return Chat.fromDoc(snap);
    });
  }

  /// Accept a message request
  Future<void> acceptRequest(String chatId) async {
    try {
      await _firestore.collection('chats').doc(chatId).update({
        'requestStatus': 'accepted',
      });
    } catch (e) {
      debugPrint('Error accepting request: $e');
    }
  }

  /// Decline a message request
  Future<void> declineRequest(String chatId) async {
    try {
      await _firestore.collection('chats').doc(chatId).update({
        'requestStatus': 'declined',
      });
    } catch (e) {
      debugPrint('Error declining request: $e');
    }
  }
}