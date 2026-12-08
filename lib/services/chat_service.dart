import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:libsignal/libsignal.dart' show LibSignalException, LibSignalErrorCode;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../core/theme.dart';
import 'crypto_service.dart';
import 'local_db_service.dart';
import 'notification_service.dart';
import 'push_service.dart';
import 'signal/signal_service.dart';

class ContactProfile {
  final String id;
  final String username;
  final String displayName;
  final String subnick;
  final NudgeStatus status;
  final String? avatarUrl;
  final String publicKey;
  final String relationStatus;

  const ContactProfile({
    required this.id,
    required this.username,
    required this.displayName,
    required this.subnick,
    required this.status,
    this.avatarUrl,
    required this.publicKey,
    required this.relationStatus,
  });

  factory ContactProfile.fromJson(dynamic json, String relationStatus) {
    return ContactProfile(
      id: json['id'] as String,
      username: json['username'] as String,
      displayName: (json['display_name'] as String?) ?? (json['username'] as String),
      subnick: (json['subnick'] as String?) ?? '',
      status: NudgeStatus.fromDb(json['status'] as String?),
      avatarUrl: json['avatar_url'] as String?,
      publicKey: json['public_key'] as String,
      relationStatus: relationStatus,
    );
  }
}

class ChatService {
  ChatService._();
  static final ChatService instance = ChatService._();

  final _supabase = Supabase.instance.client;
  final _crypto = CryptoService();
  final _localDb = LocalDbService.instance;
  final _signal = SignalService.instance;

  RealtimeChannel? _inboxChannel;
  Timer? _syncTimer;
  String? activeChatPeerId;
  final Set<String> _processingIds = {};
  final _incomingController = StreamController<LocalMessage>.broadcast();
  Stream<LocalMessage> get onMessageReceived => _incomingController.stream;

  /// Emite el id del contacto cuyo número de seguridad cambió.
  final _identityChangedController = StreamController<String>.broadcast();
  Stream<String> get onIdentityChanged => _identityChangedController.stream;

  String get currentUserId => _supabase.auth.currentUser!.id;

  /// Inicia o reconecta Realtime, refresca token y activa sincronización continua.
  Future<void> startListening() async {
    await stopListening();
    // Si un aviso push estaba descifrando con la app cerrada, esperar.
    await PushService.instance.waitForBackgroundWork();

    final token = _supabase.auth.currentSession?.accessToken;
    if (token != null) {
      _supabase.realtime.setAuth(token);
    }

    try {
      await _signal.ensureReady();
    } catch (e) {
      debugPrint('No se pudieron publicar las llaves de Signal: $e');
    }

    await syncPendingMessages();

    final myId = currentUserId;
    _inboxChannel = _supabase
        .channel('pending_inbox_${myId}_${DateTime.now().millisecondsSinceEpoch}')
        .onPostgresChanges(
          event: PostgresChangeEvent.insert,
          schema: 'public',
          table: 'pending_messages',
          filter: PostgresChangeFilter(
            type: PostgresChangeFilterType.eq,
            column: 'recipient_id',
            value: myId,
          ),
          callback: (payload) async {
            await _processAndDestroyEnvelope(payload.newRecord);
          },
        )
        .subscribe();

    _syncTimer = Timer.periodic(const Duration(seconds: 4), (_) {
      syncPendingMessages();
    });
  }

  void pauseForegroundSync() {
    _syncTimer?.cancel();
    _syncTimer = null;
  }

  Future<void> stopListening() async {
    pauseForegroundSync();
    if (_inboxChannel != null) {
      await _supabase.removeChannel(_inboxChannel!);
      _inboxChannel = null;
    }
  }

  /// Descarga mensajes recibidos mientras estabas fuera del chat o desconectado.
  Future<void> syncPendingMessages() async {
    if (_supabase.auth.currentUser == null) return;
    try {
      final myId = currentUserId;
      final rows = await _supabase
          .from('pending_messages')
          .select()
          .eq('recipient_id', myId)
          .order('created_at', ascending: true);

      for (final row in rows) {
        await _processAndDestroyEnvelope(row);
      }
    } catch (e) {
      debugPrint('Sync pendiente en espera: $e');
    }
  }

  /// Descifra un sobre entrante, lo guarda en SQLCipher local y lo elimina de Supabase.
  Future<void> _processAndDestroyEnvelope(dynamic row) async {
    final msgId = row['id'] as String?;
    if (msgId == null || _processingIds.contains(msgId)) return;
    _processingIds.add(msgId);

    try {
      final senderId = row['sender_id'] as String;
      final msgType = row['msg_type'] as String;
      final ciphertext = row['ciphertext'] as String;
      final nonce = row['nonce'] as String;
      final mediaPath = row['media_path'] as String?;
      final createdAt = (row['created_at'] as String?) ?? DateTime.now().toIso8601String();

      final senderProfile = await _supabase
          .from('profiles')
          .select('public_key, display_name, username')
          .eq('id', senderId)
          .maybeSingle();

      if (senderProfile == null) {
        await _supabase.from('pending_messages').delete().eq('id', msgId);
        return;
      }

      final senderName = (senderProfile['display_name'] as String?) ??
          (senderProfile['username'] as String?) ??
          'Contacto';

      // Si el número de seguridad de este contacto cambió, sus mensajes esperan
      // en el servidor hasta que el usuario acepte la nueva llave.
      if (await _signal.hasIdentityChange(senderId)) return;

      String plainText;
      String? fileKey;
      String? fileNonce;
      if (SignalEnvelope.isSignal(nonce)) {
        final Uint8List clear;
        try {
          clear = await _signal.decrypt(
            senderId,
            SignalEnvelope.typeFrom(nonce),
            base64Decode(ciphertext),
          );
        } on IdentityChangedException {
          _identityChangedController.add(senderId);
          return;
        } on LibSignalException catch (e) {
          // Un mensaje que no se puede descifrar no prueba nada sobre quién lo
          // envió: se descarta sin tocar la sesión.
          if (e.code != LibSignalErrorCode.duplicatedMessage) {
            debugPrint('Mensaje descartado (${e.code.name}).');
          }
          await _supabase.from('pending_messages').delete().eq('id', msgId);
          return;
        }
        final payload = jsonDecode(utf8.decode(clear)) as Map<String, dynamic>;
        plainText = (payload['b'] as String?) ?? '';
        fileKey = payload['k'] as String?;
        fileNonce = payload['n'] as String?;
      } else {
        // Mensajes del cifrado anterior que aún estaban en camino.
        plainText = await _crypto.decryptText(
          ciphertextBase64: ciphertext,
          nonceBase64: nonce,
          senderPublicKeyBase64: senderProfile['public_key'] as String,
        );
      }

      String? localMediaPath;
      if (msgType == 'drawing' && mediaPath != null && mediaPath.isNotEmpty) {
        final encryptedBytes = await _supabase.storage
            .from('encrypted-drawings')
            .download(mediaPath);

        final pngBytes = fileKey != null && fileNonce != null
            ? await _crypto.decryptWithKey(
                encryptedData: encryptedBytes,
                keyBase64: fileKey,
                nonceBase64: fileNonce,
              )
            : await _crypto.decryptBytes(
                encryptedData: encryptedBytes,
                nonceBase64: plainText,
                senderPublicKeyBase64: senderProfile['public_key'] as String,
              );

        final docsDir = await getApplicationDocumentsDirectory();
        final drawingsDir = Directory(p.join(docsDir.path, 'drawings'));
        if (!await drawingsDir.exists()) {
          await drawingsDir.create(recursive: true);
        }
        final filePath = p.join(drawingsDir.path, '$msgId.png');
        await File(filePath).writeAsBytes(pngBytes);
        localMediaPath = filePath;

        await _supabase.storage.from('encrypted-drawings').remove([mediaPath]);
      }

      final isResumed =
          WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
      final isInsideActiveChat = isResumed && activeChatPeerId == senderId;

      final localMsg = LocalMessage(
        id: msgId,
        peerId: senderId,
        senderId: senderId,
        msgType: msgType,
        content: msgType == 'drawing' ? '[Dibujo]' : plainText,
        localMediaPath: localMediaPath,
        isMine: false,
        isRead: isInsideActiveChat,
        createdAt: createdAt,
      );

      await _localDb.saveMessage(
        id: localMsg.id,
        peerId: localMsg.peerId,
        senderId: localMsg.senderId,
        msgType: localMsg.msgType,
        content: localMsg.content,
        localMediaPath: localMsg.localMediaPath,
        isMine: false,
        isRead: isInsideActiveChat,
        createdAt: localMsg.createdAt,
      );

      await _supabase.from('pending_messages').delete().eq('id', msgId);

      _incomingController.add(localMsg);

      final isNudge = msgType == 'nudge' || msgType == 'super_nudge';
      final preview = isNudge
          ? 'Te envió un zumbido'
          : (msgType == 'drawing' ? '🎨 Envió un dibujo' : plainText);

      await NotificationService.instance.notifyIncoming(
        senderName: senderName,
        body: preview,
        isNudge: isNudge,
        isInsideActiveChat: isInsideActiveChat,
      );
    } catch (e) {
      debugPrint('Error procesando mensaje entrante: $e');
    } finally {
      _processingIds.remove(msgId);
    }
  }

  /// Envía texto o Nudge cifrado E2EE.
  Future<LocalMessage> sendEncryptedText({
    required ContactProfile peer,
    required String plainText,
    String msgType = 'text',
  }) async {
    await _sendSignal(peer: peer, msgType: msgType, payload: {'b': plainText});

    final nowIso = DateTime.now().toIso8601String();
    final localId = 'local_${DateTime.now().microsecondsSinceEpoch}';

    await _localDb.saveMessage(
      id: localId,
      peerId: peer.id,
      senderId: currentUserId,
      msgType: msgType,
      content: plainText,
      isMine: true,
      createdAt: nowIso,
    );

    return LocalMessage(
      id: localId,
      peerId: peer.id,
      senderId: currentUserId,
      msgType: msgType,
      content: plainText,
      isMine: true,
      createdAt: nowIso,
    );
  }

  /// Cifra un dibujo PNG transparente, lo sube al bucket privado y envía la referencia.
  Future<LocalMessage> sendEncryptedDrawing({
    required ContactProfile peer,
    required Uint8List pngBytes,
  }) async {
    // Cada archivo lleva su propia llave aleatoria, que viaja dentro del
    // mensaje cifrado con Signal.
    final encryptedFile = await _crypto.encryptWithRandomKey(pngBytes);

    final fileName = '${DateTime.now().millisecondsSinceEpoch}.enc';
    final storagePath = '${peer.id}/$currentUserId/$fileName';

    await _supabase.storage
        .from('encrypted-drawings')
        .uploadBinary(storagePath, encryptedFile.bytes);

    try {
      await _sendSignal(
        peer: peer,
        msgType: 'drawing',
        payload: {'b': '', 'k': encryptedFile.keyBase64, 'n': encryptedFile.nonceBase64},
        mediaPath: storagePath,
      );
    } catch (_) {
      await _supabase.storage.from('encrypted-drawings').remove([storagePath]);
      rethrow;
    }

    final nowIso = DateTime.now().toIso8601String();
    final localId = 'local_${DateTime.now().microsecondsSinceEpoch}';

    final docsDir = await getApplicationDocumentsDirectory();
    final drawingsDir = Directory(p.join(docsDir.path, 'drawings'));
    if (!await drawingsDir.exists()) {
      await drawingsDir.create(recursive: true);
    }
    final localPath = p.join(drawingsDir.path, '$localId.png');
    await File(localPath).writeAsBytes(pngBytes);

    await _localDb.saveMessage(
      id: localId,
      peerId: peer.id,
      senderId: currentUserId,
      msgType: 'drawing',
      content: '[Dibujo]',
      localMediaPath: localPath,
      isMine: true,
      createdAt: nowIso,
    );

    return LocalMessage(
      id: localId,
      peerId: peer.id,
      senderId: currentUserId,
      msgType: 'drawing',
      content: '[Dibujo]',
      localMediaPath: localPath,
      isMine: true,
      createdAt: nowIso,
    );
  }

  Future<void> _sendSignal({
    required ContactProfile peer,
    required String msgType,
    required Map<String, dynamic> payload,
    String? mediaPath,
  }) async {
    final envelope = await _signal.encrypt(
      peer.id,
      Uint8List.fromList(utf8.encode(jsonEncode(payload))),
    );
    // Regla del proyecto: sin .select().single() (RLS solo deja leer al destinatario).
    await _supabase.from('pending_messages').insert({
      'sender_id': currentUserId,
      'recipient_id': peer.id,
      'msg_type': msgType,
      'ciphertext': base64Encode(envelope.body),
      'nonce': envelope.marker,
      'media_path': ?mediaPath,
    });
  }

  // ───────────── Número de seguridad ─────────────

  Future<bool> hasIdentityChange(String peerId) => _signal.hasIdentityChange(peerId);

  Future<String?> safetyNumber(String peerId) => _signal.safetyNumber(peerId);

  /// Acepta la nueva llave del contacto y descarga los mensajes que esperaban.
  Future<void> acceptIdentityChange(String peerId) async {
    await _signal.acceptIdentityChange(peerId);
    await syncPendingMessages();
  }

  /// Obtiene mi perfil actual.
  Future<ContactProfile> getMyProfile() async {
    final row = await _supabase
        .from('profiles')
        .select()
        .eq('id', currentUserId)
        .single();
    return ContactProfile.fromJson(row, 'self');
  }

  /// Actualiza mi estado o subnick.
  Future<void> updateMyPresence({NudgeStatus? status, String? subnick}) async {
    final updates = <String, dynamic>{
      'updated_at': DateTime.now().toIso8601String(),
    };
    if (status != null) updates['status'] = status.dbValue;
    if (subnick != null) updates['subnick'] = subnick.trim();

    await _supabase.from('profiles').update(updates).eq('id', currentUserId);
  }

  /// Carga contactos aceptados y solicitudes pendientes (excluyendo bloqueados).
  Future<List<ContactProfile>> loadContacts() async {
    final myId = currentUserId;

    final blockedRows = await _supabase
        .from('blocked_users')
        .select('blocked_id')
        .eq('blocker_id', myId);
    final blockedIds = blockedRows.map((r) => r['blocked_id'] as String).toSet();

    final relations = await _supabase
        .from('contacts')
        .select()
        .or('user_id.eq.$myId,contact_id.eq.$myId');

    if (relations.isEmpty) return [];

    final peerRelationMap = <String, String>{};
    for (final rel in relations) {
      final uId = rel['user_id'] as String;
      final cId = rel['contact_id'] as String;
      final st = rel['status'] as String;
      final peerId = uId == myId ? cId : uId;

      if (blockedIds.contains(peerId)) continue;

      if (st == 'accepted') {
        peerRelationMap[peerId] = 'accepted';
      } else if (cId == myId) {
        peerRelationMap[peerId] = 'pending_incoming';
      } else {
        peerRelationMap[peerId] = 'pending_outgoing';
      }
    }

    if (peerRelationMap.isEmpty) return [];

    final profiles = await _supabase
        .from('profiles')
        .select()
        .inFilter('id', peerRelationMap.keys.toList());

    return profiles
        .map((p) => ContactProfile.fromJson(p, peerRelationMap[p['id']]!))
        .toList();
  }

  /// Envía solicitud de amistad por @username.
  Future<void> sendContactRequest(String rawUsername) async {
    final username = rawUsername.trim().toLowerCase().replaceAll('@', '');
    if (username.isEmpty) throw Exception('Escribe un nombre de usuario.');

    final target = await _supabase
        .from('profiles')
        .select('id, username')
        .eq('username', username)
        .maybeSingle();

    if (target == null) {
      throw Exception('No existe ningún usuario @$username.');
    }
    final targetId = target['id'] as String;
    if (targetId == currentUserId) {
      throw Exception('No puedes agregarte a ti mismo.');
    }

    await _supabase.from('contacts').insert({
      'user_id': currentUserId,
      'contact_id': targetId,
      'status': 'pending',
    });
  }

  /// Acepta una solicitud entrante.
  Future<void> acceptContactRequest(String peerId) async {
    await _supabase
        .from('contacts')
        .update({'status': 'accepted'})
        .eq('user_id', peerId)
        .eq('contact_id', currentUserId);
  }

  /// Bloquea a un usuario en Supabase.
  Future<void> blockUser(String peerId) async {
    await _supabase.from('blocked_users').upsert({
      'blocker_id': currentUserId,
      'blocked_id': peerId,
    });
  }

  /// Reporta a un usuario con opción de adjuntar últimos 5 mensajes descifrados.
  Future<void> reportUser({
    required String peerId,
    required String reason,
    required bool includeEvidence,
  }) async {
    String? snapshot;
    if (includeEvidence) {
      final msgs = await _localDb.getMessages(peerId);
      final recent = msgs.length > 5 ? msgs.sublist(msgs.length - 5) : msgs;
      snapshot = jsonEncode(
        recent
            .map((m) => {
                  'sender_id': m.senderId,
                  'type': m.msgType,
                  'content': m.content,
                  'at': m.createdAt,
                })
            .toList(),
      );
    }

    await _supabase.from('user_reports').insert({
      'reporter_id': currentUserId,
      'reported_id': peerId,
      'reason': reason,
      'evidence_snapshot': snapshot,
    });
  }

  /// Ejecuta la Edge Function `delete-account` y limpia toda la bóveda local y llaves.
  Future<void> deleteAccountPermanently() async {
    await stopListening();
    final response = await _supabase.functions.invoke('delete-account');
    if (response.status != 200) {
      throw Exception('No se pudo eliminar la cuenta en el servidor.');
    }

    await PushService.instance.unregister();
    await _signal.reset();
    await _localDb.wipeLocalVault();
    const secureStorage = FlutterSecureStorage();
    await secureStorage.deleteAll();
    await _supabase.auth.signOut();
  }
}
