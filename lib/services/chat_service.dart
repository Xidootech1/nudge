import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:libsignal/libsignal.dart' show LibSignalException;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:cryptography/cryptography.dart' show SecretBoxAuthenticationError;
import 'package:supabase_flutter/supabase_flutter.dart';
import '../core/appearance_controller.dart';
import '../core/theme.dart';
import '../features/nudge_space/nudge_space.dart'
    show NudgeSpacePackage, SpaceLimits, SpacePackageException, sha256Hex;
import 'crypto_service.dart';
import 'device_service.dart';
import 'local_db_service.dart';
import 'notification_service.dart';
import 'push_service.dart';
import 'signal/signal_service.dart';
import 'space_store.dart';
import 'two_factor_service.dart';

class ContactProfile {
  final String id;
  final String username;
  final String displayName;
  final String subnick;
  final NudgeStatus status;
  final String? avatarUrl;
  final String relationStatus;

  const ContactProfile({
    required this.id,
    required this.username,
    required this.displayName,
    required this.subnick,
    required this.status,
    this.avatarUrl,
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
      relationStatus: relationStatus,
    );
  }
}

/// Opciones que viajan DENTRO del mensaje cifrado (el servidor no las ve).
class MessageOptions {
  static const maxViewSecs = 15;

  final String? ref;
  final int? expireSecs;
  final int? viewSecs;
  final bool blur;
  final bool canSave;

  const MessageOptions({this.ref, this.expireSecs, this.viewSecs, this.blur = false, this.canSave = false});

  Map<String, dynamic> toPayload() => {
        'i': ?ref,
        'e': ?expireSecs,
        'v': ?viewSecs,
        if (blur) 'bl': true,
        if (canSave) 'dl': true,
      };

  factory MessageOptions.fromPayload(Map<String, dynamic> p) {
    int? positive(Object? v) => v is int && v > 0 ? v : null;
    final view = positive(p['v']);
    final ref = p['i'];
    return MessageOptions(
      ref: ref is String && ref.length <= 64 ? ref : null,
      // Máximo una semana: un valor absurdo no debe dejar un mensaje eterno
      // que "parezca" temporal.
      expireSecs: positive(p['e']) == null ? null : min(positive(p['e'])!, 7 * 24 * 3600),
      viewSecs: view == null ? null : min(view, maxViewSecs),
      blur: p['bl'] == true,
      canSave: view == null && p['dl'] == true,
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

  /// Emite el id del mensaje cuyo dibujo terminó de descargarse.
  final _mediaReadyController = StreamController<String>.broadcast();
  Stream<String> get onMediaReady => _mediaReadyController.stream;

  /// Emite el id del contacto cuyo chat cambió por un borrado remoto.
  final _chatChangedController = StreamController<String>.broadcast();
  Stream<String> get onChatChanged => _chatChangedController.stream;

  /// La cuenta se abrió en otro dispositivo: hay que cerrar sesión aquí.
  /// Esta sesión se cerró desde otro dispositivo de la cuenta.
  final _deviceRemovedController = StreamController<void>.broadcast();
  Stream<void> get onDeviceRemoved => _deviceRemovedController.stream;
  bool _deviceRemoved = false;
  StreamSubscription<String>? _newPeerDeviceSub;

  String get currentUserId => _supabase.auth.currentUser!.id;

  Future<void>? _starting;

  /// Inicia o reconecta Realtime y la sincronización de respaldo. Si ya se
  /// está iniciando, espera a ese mismo inicio (nunca dos relojes a la vez).
  Future<void> startListening() =>
      _starting ??= _start().whenComplete(() => _starting = null);

  Future<void> _start() async {
    await stopListening();
    // Sin el código de 2FA el servidor no deja leer nada; además una lectura
    // vacía de las llaves no debe confundirse con "la cuenta se movió".
    if (_deviceRemoved || TwoFactorService.instance.needsCode) return;
    // Si un aviso push estaba descifrando con la app cerrada, esperar.
    await PushService.instance.waitForBackgroundWork();

    final token = _supabase.auth.currentSession?.accessToken;
    if (token != null) {
      _supabase.realtime.setAuth(token);
    }

    try {
      // Al volver a la app: ¿me cerraron la sesión desde otro dispositivo?
      await DeviceService.instance.verify();
      await _signal.ensureReady();
    } on DeviceRemovedException {
      _onDeviceRemoved();
      return;
    } catch (e) {
      debugPrint('No se pudieron publicar las llaves de Signal: $e');
    }

    _newPeerDeviceSub ??= _signal.onNewPeerDevice.listen(_noteNewPeerDevice);
    await syncPendingMessages();
    unawaited(touchActivity());
    unawaited(_checkNewOwnDevices());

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
            if (_isMine(payload.newRecord, await _signal.myDevice())) {
              await _processAndDestroyEnvelope(payload.newRecord);
            }
          },
        )
        .subscribe();

    // Respaldo por si Realtime se cae sin avisar. Al volver de segundo plano
    // se sincroniza de inmediato, así que no hace falta más seguido.
    _syncTimer = Timer.periodic(const Duration(seconds: 60), (_) {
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

  void _onDeviceRemoved() {
    if (_deviceRemoved) return;
    _deviceRemoved = true;
    unawaited(stopListening());
    _deviceRemovedController.add(null);
  }

  /// Aviso en el chat cuando un contacto suma un dispositivo nuevo.
  Future<void> _noteNewPeerDevice(String peerId) async {
    try {
      await _localDb.saveMessage(
        id: 'notice_${DateTime.now().microsecondsSinceEpoch}',
        peerId: peerId,
        senderId: peerId,
        msgType: 'notice',
        content: 'Tu contacto empezó a usar un dispositivo nuevo. Si no lo esperabas, comparen el número de seguridad',
        isMine: false,
        createdAt: utcStamp(DateTime.now()),
      );
      _chatChangedController.add(peerId);
    } catch (e) {
      debugPrint('No se pudo guardar el aviso de dispositivo nuevo: $e');
    }
  }

  /// Avisa si se inició sesión en un dispositivo nuevo de esta cuenta.
  Future<void> _checkNewOwnDevices() async {
    for (final d in await DeviceService.instance.newSinceLastCheck()) {
      await NotificationService.instance.showSecurityAlert(
        'Nuevo inicio de sesión',
        'Se inició sesión en "${d.name}". Si no fuiste tú, ciérrala en Seguridad → Dispositivos.',
      );
    }
  }

  bool _isMine(dynamic row, int mine) {
    final device = row['recipient_device'] as int?;
    // Sobres sin número: de la versión de un solo dispositivo (era el 1).
    return (device ?? 1) == mine;
  }

  /// Descarga mensajes recibidos mientras estabas fuera del chat o desconectado.
  Future<void> syncPendingMessages() async {
    if (_supabase.auth.currentUser == null || _deviceRemoved) return;
    if (TwoFactorService.instance.needsCode) return;
    await purgeExpired();
    await _retryPendingMedia();
    try {
      final myId = currentUserId;
      final mine = await _signal.myDevice();
      // Cada dispositivo tiene su propio sobre: solo se tocan los de este.
      final rows = await _supabase
          .from('pending_messages')
          .select()
          .eq('recipient_id', myId)
          .or('recipient_device.eq.$mine,recipient_device.is.null')
          .order('created_at', ascending: true);

      for (final row in rows) {
        if (_isMine(row, mine)) await _processAndDestroyEnvelope(row);
      }
    } catch (e) {
      debugPrint('Sync pendiente en espera: $e');
    }
  }

  /// Descifra un sobre entrante, lo guarda en SQLCipher local y lo elimina de Supabase.
  ///
  /// Signal solo deja abrir cada mensaje una vez, así que lo descifrado se
  /// guarda en la bóveda ANTES de cualquier otro paso que pueda fallar (como
  /// descargar un dibujo). El dibujo se reintenta después desde la bóveda.
  Future<void> _processAndDestroyEnvelope(dynamic row) async {
    final msgId = row['id'] as String?;
    if (msgId == null || _processingIds.contains(msgId) || _deviceRemoved) return;
    _processingIds.add(msgId);

    try {
      final senderId = row['sender_id'] as String;
      final senderDevice = (row['sender_device'] as int?) ?? 1;
      // Copia de algo que envié desde otro de mis dispositivos.
      final fromMe = senderId == currentUserId;
      final msgType = row['msg_type'] as String;
      final ciphertext = row['ciphertext'] as String;
      final nonce = row['nonce'] as String;
      // La ruta viene sin cifrar del servidor: solo vale dentro de la carpeta
      // de este remitente hacia mí (si no, podría borrar archivos de otros).
      final rawPath = row['media_path'] as String?;
      final mediaPath =
          rawPath != null && rawPath.startsWith('$currentUserId/$senderId/') && !rawPath.contains('..')
              ? rawPath
              : null;
      final createdAt = normalizeStamp(
          (row['created_at'] as String?) ?? DateTime.now().toIso8601String());

      // Solo se aceptan mensajes de Signal. El cifrado anterior confiaba en la
      // llave del perfil, que el servidor podría cambiar para suplantar.
      if (!SignalEnvelope.isSignal(nonce)) {
        await _deleteEnvelope(msgId, mediaPath);
        return;
      }

      // Si el número de seguridad de este contacto cambió, sus mensajes esperan
      // en el servidor hasta que el usuario acepte la nueva llave.
      if (!fromMe && await _signal.hasIdentityChange(senderId)) return;

      final senderProfile = await _supabase
          .from('profiles')
          .select('display_name, username')
          .eq('id', senderId)
          .maybeSingle();
      if (senderProfile == null) {
        await _deleteEnvelope(msgId, mediaPath);
        return;
      }
      final senderName = (senderProfile['display_name'] as String?) ??
          (senderProfile['username'] as String?) ??
          'Contacto';

      final Uint8List clear;
      try {
        clear = await _signal.decrypt(
          senderId,
          senderDevice,
          SignalEnvelope.typeFrom(nonce),
          base64Decode(ciphertext),
        );
      } on IdentityChangedException {
        if (fromMe) {
          // Uno de mis dispositivos con una llave que no reconozco: se descarta.
          await _deleteEnvelope(msgId, mediaPath);
        } else {
          _identityChangedController.add(senderId);
        }
        return;
      } on DeviceRemovedException {
        _onDeviceRemoved();
        return;
      } on LibSignalException catch (e) {
        // Un mensaje que no se puede descifrar no prueba nada sobre quién lo
        // envió: se descarta sin tocar la sesión.
        debugPrint('Mensaje descartado (${e.code.name}).');
        await _deleteEnvelope(msgId, mediaPath);
        return;
      }

      String plainText = '';
      String? fileKey;
      String? fileNonce;
      String? kind;
      Map<String, dynamic> payload = const {};
      try {
        final decoded = jsonDecode(utf8.decode(clear));
        if (decoded is Map<String, dynamic>) payload = decoded;
        String? str(String k) => payload[k] is String ? payload[k] as String : null;
        plainText = str('b') ?? '';
        fileKey = str('k');
        fileNonce = str('n');
        kind = str('t');
      } on FormatException {
        // Contenido ilegible: se guarda vacío en vez de perderlo en silencio.
      }

      // Órdenes de control ("borrar para ambos", "vaciar chat"). Viajan como
      // texto normal, así que el servidor no las distingue de un mensaje.
      // En las copias propias, 'sy' dice de qué chat es.
      final syncPeer = payload['sy'];
      if (fromMe && (syncPeer is! String || syncPeer == currentUserId)) {
        await _deleteEnvelope(msgId, mediaPath);
        return;
      }
      final chatPeer = fromMe ? syncPeer as String : senderId;

      final control = payload['x'];
      if (control is String) {
        await _applyControl(chatPeer, control, payload, fromMe: fromMe);
        await _supabase.from('pending_messages').delete().eq('id', msgId);
        return;
      }
      // Un Nudge Space no es un mensaje del chat: se guarda aparte.
      if (msgType == 'drawing' && kind == 'space') {
        await _receiveSpace(chatPeer, msgId, mediaPath, payload, fromMe: fromMe);
        return;
      }
      final opts = MessageOptions.fromPayload(payload);

      // Fotos y dibujos viajan igual ('drawing' en el servidor); solo el
      // contenido cifrado dice cuál es, así el servidor tampoco lo sabe.
      final isDrawing = msgType == 'drawing';
      final isPhoto = isDrawing && kind == 'photo';
      final localType = isPhoto ? 'image' : msgType;
      final hasMedia = isDrawing &&
          mediaPath != null && mediaPath.isNotEmpty && fileKey != null && fileNonce != null;
      final pending = hasMedia ? PendingMedia(msgId, mediaPath, fileKey, fileNonce) : null;

      final isResumed =
          WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
      final isInsideActiveChat = isResumed && activeChatPeerId == chatPeer;

      final localMsg = LocalMessage(
        id: msgId,
        peerId: chatPeer,
        senderId: senderId,
        msgType: localType,
        content: isPhoto ? '[Foto]' : (isDrawing ? '[Dibujo]' : plainText),
        isMine: fromMe,
        isRead: fromMe || isInsideActiveChat,
        createdAt: createdAt,
        mediaPending: hasMedia,
        ref: opts.ref,
        expireSecs: opts.expireSecs,
        viewSecs: isPhoto ? opts.viewSecs : null,
        blur: isPhoto && opts.blur,
        canSave: isPhoto && (fromMe || opts.canSave),
      );

      await _localDb.saveMessage(
        id: localMsg.id,
        peerId: localMsg.peerId,
        senderId: localMsg.senderId,
        msgType: localMsg.msgType,
        content: localMsg.content,
        isMine: fromMe,
        isRead: localMsg.isRead,
        createdAt: localMsg.createdAt,
        pendingMedia: pending,
        ref: localMsg.ref,
        expireSecs: localMsg.expireSecs,
        viewSecs: localMsg.viewSecs,
        blur: localMsg.blur,
        canSave: localMsg.canSave,
      );

      // El archivo del dibujo se queda en el servidor hasta descargarlo.
      await _supabase.from('pending_messages').delete().eq('id', msgId);

      _incomingController.add(localMsg);
      if (!fromMe) unawaited(_maybeRequestSpace(chatPeer, payload['sp']));

      if (fromMe) {
        if (pending != null) await _downloadMedia(pending);
        return; // Lo que yo envié no se notifica.
      }

      final isNudge = msgType == 'nudge' || msgType == 'super_nudge';
      // Lo temporal no se copia en la notificación: ahí no se borraría.
      final preview = isNudge
          ? 'Te envió un zumbido'
          : isPhoto
              ? (localMsg.viewSecs != null ? '📷 Te envió una foto temporal' : '📷 Te envió una foto')
              : isDrawing
                  ? '🎨 Envió un dibujo'
                  : (localMsg.expireSecs != null ? '⏱ Mensaje temporal' : plainText);

      await NotificationService.instance.notifyIncoming(
        senderName: senderName,
        body: preview,
        isNudge: isNudge,
        isInsideActiveChat: isInsideActiveChat,
      );

      if (pending != null) await _downloadMedia(pending);
    } catch (e) {
      debugPrint('Error procesando mensaje entrante: $e');
    } finally {
      _processingIds.remove(msgId);
    }
  }

  /// [fromMe]: la orden viene de otro de mis dispositivos y borra mis
  /// mensajes; si viene del contacto, solo puede borrar los suyos.
  Future<void> _applyControl(String chatPeer, String control, Map<String, dynamic> payload,
      {bool fromMe = false}) async {
    switch (control) {
      case 'del':
        final refs = (payload['r'] as List?)?.whereType<String>().toList() ?? const <String>[];
        await _localDb.deleteByRefs(chatPeer, refs, mine: fromMe);
      case 'clear':
        await _localDb.clearChat(chatPeer);
      case 'space_req':
        if (!fromMe) await _answerSpaceRequest(chatPeer, payload['rev']);
        return;
      default:
        return; // Orden desconocida (de una versión más nueva): se ignora.
    }
    _chatChangedController.add(chatPeer);
  }

  // ───────────── Borrado por inactividad ─────────────

  int? _inactivityMonths;
  String? _touchedFor;

  /// Plazo elegido (1, 3 o 6 meses), o null si aún no se sabe.
  int? get inactivityMonths => _inactivityMonths;

  /// Marca la cuenta como usada hoy (una vez por sesión de la app). Solo se
  /// llama con la app abierta: un aviso push no cuenta como uso.
  Future<int?> touchActivity() async {
    final uid = _supabase.auth.currentUser?.id;
    if (uid == null) return null;
    if (_touchedFor == uid && _inactivityMonths != null) return _inactivityMonths;
    try {
      final months = await _supabase.rpc('touch_activity');
      _inactivityMonths = (months as num?)?.toInt();
      _touchedFor = uid;
    } catch (e) {
      // Sin la migración 20261210 en Supabase todavía: no pasa nada.
      debugPrint('No se pudo registrar la actividad: $e');
    }
    return _inactivityMonths;
  }

  Future<void> setInactivityMonths(int months) async {
    await _supabase.rpc('set_inactivity_months', params: {'p_months': months});
    _inactivityMonths = months;
  }

  // ───────────── Borrar y temporales ─────────────

  /// Borra mensajes solo en este teléfono.
  Future<void> deleteForMe(List<LocalMessage> messages) =>
      _localDb.deleteMessages([for (final m in messages) m.id]);

  /// Borra mensajes propios en los dos teléfonos. Los mensajes de versiones
  /// anteriores no tienen identificador común y solo se borran aquí.
  Future<void> deleteForBoth(ContactProfile peer, List<LocalMessage> messages) async {
    final refs = [for (final m in messages) if (m.isMine && m.ref != null) m.ref!];
    if (refs.isNotEmpty) {
      await _sendSignal(peer: peer, msgType: 'text', payload: {'x': 'del', 'r': refs});
    }
    await deleteForMe(messages);
  }

  /// Vacía la conversación en los dos teléfonos.
  Future<void> clearChatForBoth(ContactProfile peer) async {
    await _sendSignal(peer: peer, msgType: 'text', payload: {'x': 'clear'});
    await _localDb.clearChat(peer.id);
  }

  /// Borra los temporales vencidos y avisa a la pantalla.
  Future<int> purgeExpired() async {
    try {
      return await _localDb.purgeExpired();
    } catch (e) {
      debugPrint('No se pudieron borrar los temporales: $e');
      return 0;
    }
  }

  static String _newRef() {
    final rnd = Random.secure();
    return base64UrlEncode(List<int>.generate(12, (_) => rnd.nextInt(256)));
  }

  Future<void> _deleteEnvelope(String msgId, String? mediaPath) async {
    await _supabase.from('pending_messages').delete().eq('id', msgId);
    if (mediaPath != null && mediaPath.isNotEmpty) {
      try {
        await _supabase.storage.from('encrypted-drawings').remove([mediaPath]);
      } catch (_) {}
    }
  }

  final Set<String> _downloading = {};

  /// Baja, descifra y guarda un dibujo. Si falla la red se reintenta en la
  /// siguiente sincronización; si el archivo no existe o está dañado, se da
  /// por perdido (no hay forma de recuperarlo).
  Future<void> _downloadMedia(PendingMedia media) async {
    if (!_downloading.add(media.messageId)) return;
    try {
      final encrypted =
          await _supabase.storage.from('encrypted-drawings').download(media.remotePath);
      final png = await _crypto.decryptWithKey(
        encryptedData: encrypted,
        keyBase64: media.keyBase64,
        nonceBase64: media.nonceBase64,
      );
      await _localDb.completeMedia(media.messageId, png);
      try {
        await _supabase.storage.from('encrypted-drawings').remove([media.remotePath]);
      } catch (_) {}
      _mediaReadyController.add(media.messageId);
    } on StorageException catch (e) {
      if (e.statusCode == '404' || e.statusCode == '400') {
        await _localDb.completeMedia(media.messageId, null);
        _mediaReadyController.add(media.messageId);
      } else {
        debugPrint('Dibujo pendiente, se reintentará: ${e.message}');
      }
    } on SecretBoxAuthenticationError {
      await _localDb.completeMedia(media.messageId, null);
      _mediaReadyController.add(media.messageId);
    } on FormatException {
      await _localDb.completeMedia(media.messageId, null);
      _mediaReadyController.add(media.messageId);
    } catch (e) {
      debugPrint('Dibujo pendiente, se reintentará: $e');
    } finally {
      _downloading.remove(media.messageId);
    }
  }

  Future<void> _retryPendingMedia() async {
    try {
      for (final media in await _localDb.getPendingMedia()) {
        await _downloadMedia(media);
      }
      for (final space in await _localDb.getPendingSpaces()) {
        await _downloadSpace(space);
      }
    } catch (e) {
      debugPrint('No se pudieron reintentar los dibujos: $e');
    }
  }

  // ───────────── Nudge Space ─────────────

  final _spaceChangedController = StreamController<String>.broadcast();

  /// Avisa el id del contacto cuyo Nudge Space cambió (llegó o se borró).
  Stream<String> get onSpaceChanged => _spaceChangedController.stream;

  SpaceStore _spaceStore() => SpaceStore.instance..setAccount(currentUserId);

  /// Envía mi Nudge Space publicado a [peer] (solo a sus dispositivos: los
  /// míos no lo necesitan). El paquete viaja como cualquier archivo: cifrado
  /// con una llave aleatoria que va dentro del mensaje de Signal.
  Future<bool> sendSpace(ContactProfile peer) async {
    final pub = await _spaceStore().published();
    if (pub == null) return false;
    final encrypted = await _crypto.encryptWithRandomKey(pub.bytes);
    await _sendSignal(
      peer: peer,
      msgType: 'drawing',
      payload: {
        'b': '',
        't': 'space',
        'rev': pub.rev,
        'h': pub.hash,
        'sz': pub.bytes.length,
        'k': encrypted.keyBase64,
        'n': encrypted.nonceBase64,
      },
      file: encrypted.bytes,
      includeOwnCopies: false,
    );
    return true;
  }

  /// ¿Debo mostrar (y por lo tanto descargar) el diseño de [peerId]?
  Future<bool> _wantsSpaceOf(String peerId, [PeerSpace? known]) async {
    if (!AppearanceController.instance.showContactDesigns) return false;
    return (known ?? await _localDb.getPeerSpace(peerId))?.showDesign ?? true;
  }

  /// Llegó el anuncio de un paquete. Primero se guarda en la bóveda (regla 7:
  /// Signal no deja descifrar dos veces), luego se baja y se valida.
  Future<void> _receiveSpace(String peerId, String msgId, String? mediaPath, Map<String, dynamic> payload,
      {required bool fromMe}) async {
    final rev = payload['rev'];
    final hash = payload['h'];
    final size = payload['sz'];
    final key = payload['k'];
    final nonce = payload['n'];
    final valid = !fromMe &&
        rev is int &&
        rev > 0 &&
        hash is String &&
        RegExp(r'^[0-9a-f]{64}$').hasMatch(hash) &&
        size is int &&
        size > 0 &&
        size <= SpaceLimits.maxPackageBytes &&
        key is String &&
        nonce is String &&
        mediaPath != null &&
        mediaPath.isNotEmpty;
    // Inválido, rev vieja (anti-reversión) o diseños apagados: se descarta.
    if (!valid || !await _wantsSpaceOf(peerId)) {
      await _deleteEnvelope(msgId, mediaPath);
      return;
    }
    final pending = PendingSpace(peerId, rev, mediaPath, key, nonce, hash);
    final replaced = await _localDb.setPendingSpace(pending);
    if (replaced == null) {
      await _deleteEnvelope(msgId, mediaPath);
      return;
    }
    // Un pendiente más viejo que nunca se bajó: su archivo no se queda en el bucket.
    if (replaced.isNotEmpty) {
      try {
        await _supabase.storage.from('encrypted-drawings').remove([replaced]);
      } catch (_) {}
    }
    await _supabase.from('pending_messages').delete().eq('id', msgId);
    await _downloadSpace(pending);
  }

  final Set<String> _downloadingSpaces = {};

  Future<void> _downloadSpace(PendingSpace s) async {
    if (!_downloadingSpaces.add(s.peerId)) return;
    Future<void> drop() async {
      await _localDb.dropPendingSpace(s.peerId, s.rev);
      try {
        await _supabase.storage.from('encrypted-drawings').remove([s.remotePath]);
      } catch (_) {}
    }

    try {
      final encrypted = await _supabase.storage.from('encrypted-drawings').download(s.remotePath);
      // Cifrado = paquete + 16 bytes de etiqueta; nada más grande se descifra.
      if (encrypted.length > SpaceLimits.maxPackageBytes + 64) {
        await drop();
        return;
      }
      final pkg = await _crypto.decryptWithKey(
        encryptedData: encrypted,
        keyBase64: s.keyBase64,
        nonceBase64: s.nonceBase64,
      );
      if (sha256Hex(pkg) != s.hash) {
        await drop();
        return;
      }
      // Validación completa fuera del hilo de la pantalla.
      final rev = await Isolate.run(() => NudgeSpacePackage.parse(pkg).manifest.rev);
      if (rev != s.rev) {
        await drop();
        return;
      }
      await _localDb.storePeerSpace(s.peerId, s.rev, s.hash, pkg);
      try {
        await _supabase.storage.from('encrypted-drawings').remove([s.remotePath]);
      } catch (_) {}
      _spaceChangedController.add(s.peerId);
    } on StorageException catch (e) {
      if (e.statusCode == '404' || e.statusCode == '400') {
        await drop();
      } else {
        debugPrint('Nudge Space pendiente, se reintentará: ${e.message}');
      }
    } on SecretBoxAuthenticationError {
      await drop();
    } on SpacePackageException catch (e) {
      debugPrint('Nudge Space rechazado: $e');
      await drop();
    } on FormatException {
      await drop();
    } catch (e) {
      debugPrint('Nudge Space pendiente, se reintentará: $e');
    } finally {
      _downloadingSpaces.remove(s.peerId);
    }
  }

  /// Un mensaje anunció la rev [announced] del Space del contacto: si es más
  /// nueva que la mía, se la pido (una vez por rev, pocas veces al día).
  Future<void> _maybeRequestSpace(String peerId, Object? announced) async {
    try {
      if (announced is! int || announced < 1) return;
      final cached = await _localDb.getPeerSpace(peerId);
      if ((cached?.rev ?? 0) >= announced || (cached?.pending?.rev ?? 0) >= announced) return;
      if (!await _wantsSpaceOf(peerId, cached)) return;
      if (!await _localDb.claimSpaceRequest(peerId, announced)) return;
      await _sendSignal(
        peer: _bareProfile(peerId),
        msgType: 'text',
        payload: {'x': 'space_req', 'rev': announced},
        includeOwnCopies: false,
      );
    } catch (e) {
      debugPrint('No se pudo pedir el Nudge Space: $e');
    }
  }

  /// El contacto pidió mi Space: se envía si tengo uno al menos tan nuevo
  /// como el que pidió, con el mismo límite por contacto y día.
  Future<void> _answerSpaceRequest(String peerId, Object? asked) async {
    try {
      final pub = await _spaceStore().published();
      if (pub == null || (asked is int && asked > pub.rev)) return;
      if (!await _localDb.claimSpaceSend(peerId, pub.rev)) return;
      await sendSpace(_bareProfile(peerId));
    } catch (e) {
      debugPrint('No se pudo enviar el Nudge Space: $e');
    }
  }

  /// Para cifrar solo hace falta el id.
  ContactProfile _bareProfile(String id) => ContactProfile(
        id: id,
        username: '',
        displayName: '',
        subnick: '',
        status: NudgeStatus.values.first,
        relationStatus: 'accepted',
      );

  /// Paquete del contacto (ya validado al llegar), o null si no hay o si su
  /// diseño está apagado.
  Future<Uint8List?> peerSpacePackage(String peerId) async {
    if (!await _wantsSpaceOf(peerId)) return null;
    return (await _localDb.getPeerSpace(peerId, withPackage: true))?.package;
  }

  Future<void> setShowPeerDesign(String peerId, bool show) async {
    await _localDb.setShowPeerDesign(peerId, show);
    _spaceChangedController.add(peerId);
  }

  /// Envía texto o Nudge cifrado E2EE.
  Future<LocalMessage> sendEncryptedText({
    required ContactProfile peer,
    required String plainText,
    String msgType = 'text',
    int? expireSecs,
  }) async {
    final opts = MessageOptions(ref: _newRef(), expireSecs: expireSecs);
    await _sendSignal(peer: peer, msgType: msgType, payload: {'b': plainText, ...opts.toPayload()});

    final now = DateTime.now();
    final message = LocalMessage(
      id: 'local_${now.microsecondsSinceEpoch}',
      peerId: peer.id,
      senderId: currentUserId,
      msgType: msgType,
      content: plainText,
      isMine: true,
      createdAt: utcStamp(now),
      ref: opts.ref,
      expireSecs: expireSecs,
      // En el teléfono de quien envía, la cuenta atrás empieza al enviar.
      expiresAt: expireSecs == null ? null : utcStamp(now.add(Duration(seconds: expireSecs))),
    );
    await _saveOwn(message);
    return message;
  }

  Future<void> _saveOwn(LocalMessage m, {Uint8List? media}) => _localDb.saveMessage(
        id: m.id,
        peerId: m.peerId,
        senderId: m.senderId,
        msgType: m.msgType,
        content: m.content,
        isMine: true,
        createdAt: m.createdAt,
        media: media,
        ref: m.ref,
        expireSecs: m.expireSecs,
        expiresAt: m.expiresAt,
        viewSecs: m.viewSecs,
        blur: m.blur,
        canSave: m.canSave,
      );

  /// Cifra un dibujo PNG transparente, lo sube al bucket privado y envía la referencia.
  Future<LocalMessage> sendEncryptedDrawing({
    required ContactProfile peer,
    required Uint8List pngBytes,
    int? expireSecs,
  }) =>
      _sendMedia(
          peer: peer,
          bytes: pngBytes,
          localType: 'drawing',
          label: '[Dibujo]',
          opts: MessageOptions(ref: _newRef(), expireSecs: expireSecs));

  /// Envía una foto ya limpia de metadatos (ver PhotoService.sanitize).
  /// [viewSecs] (1 a 15) la vuelve temporal: se ve una vez y se borra.
  Future<LocalMessage> sendEncryptedPhoto({
    required ContactProfile peer,
    required Uint8List jpegBytes,
    int? expireSecs,
    int? viewSecs,
    bool blur = false,
    bool canSave = false,
  }) =>
      _sendMedia(
        peer: peer,
        bytes: jpegBytes,
        localType: 'image',
        label: '[Foto]',
        kind: 'photo',
        opts: MessageOptions(
          ref: _newRef(),
          expireSecs: expireSecs,
          viewSecs: viewSecs?.clamp(1, MessageOptions.maxViewSecs),
          blur: blur,
          // Una foto temporal nunca se puede guardar.
          canSave: viewSecs == null && canSave,
        ),
      );

  Future<LocalMessage> _sendMedia({
    required ContactProfile peer,
    required Uint8List bytes,
    required String localType,
    required String label,
    required MessageOptions opts,
    String? kind,
  }) async {
    // Cada archivo lleva su propia llave aleatoria, que viaja dentro del
    // mensaje cifrado con Signal.
    final encryptedFile = await _crypto.encryptWithRandomKey(bytes);

    await _sendSignal(
      peer: peer,
      msgType: 'drawing',
      payload: {
        'b': '',
        'k': encryptedFile.keyBase64,
        'n': encryptedFile.nonceBase64,
        't': ?kind,
        ...opts.toPayload(),
      },
      file: encryptedFile.bytes,
    );

    final now = DateTime.now();
    final message = LocalMessage(
      id: 'local_${now.microsecondsSinceEpoch}',
      peerId: peer.id,
      senderId: currentUserId,
      msgType: localType,
      content: label,
      isMine: true,
      createdAt: utcStamp(now),
      ref: opts.ref,
      expireSecs: opts.expireSecs,
      expiresAt: opts.expireSecs == null ? null : utcStamp(now.add(Duration(seconds: opts.expireSecs!))),
      viewSecs: opts.viewSecs,
      blur: opts.blur,
      canSave: true, // Quien la tomó siempre puede guardarla.
    );
    // El archivo se guarda dentro de la bóveda cifrada, no suelto en disco.
    await _saveOwn(message, media: bytes);
    return message;
  }

  /// Cifra y deja un sobre para cada dispositivo del contacto, más una copia
  /// (con 'sy' = el chat) para cada uno de mis otros dispositivos. Con [file],
  /// cada sobre lleva su propia copia del archivo cifrado: así cada dispositivo
  /// borra la suya al descargarla sin quitársela a los demás.
  Future<void> _sendSignal({
    required ContactProfile peer,
    required String msgType,
    required Map<String, dynamic> payload,
    Uint8List? file,
    bool includeOwnCopies = true,
  }) async {
    // Los mensajes normales anuncian la rev de mi Nudge Space, para que el
    // contacto lo pida si tiene una más vieja (las órdenes no la llevan).
    if (payload['x'] == null && payload['t'] != 'space') {
      final rev = (await _spaceStore().published())?.rev;
      if (rev != null) payload = {...payload, 'sp': rev};
    }
    final List<DeviceEnvelope> toPeer;
    final List<DeviceEnvelope> toMine;
    try {
      toPeer = await _signal.encryptForUser(peer.id, Uint8List.fromList(utf8.encode(jsonEncode(payload))));
      if (toPeer.isEmpty) {
        throw Exception('Tu contacto necesita abrir la versión nueva de Nudge para recibir mensajes.');
      }
      toMine = includeOwnCopies
          ? await _signal.encryptForUser(
              currentUserId, Uint8List.fromList(utf8.encode(jsonEncode({...payload, 'sy': peer.id}))))
          : const [];
    } on DeviceRemovedException {
      _onDeviceRemoved();
      rethrow;
    }

    final me = currentUserId;
    final mine = await _signal.myDevice();
    final stamp = DateTime.now().millisecondsSinceEpoch;
    final uploaded = <String>[];
    try {
      final rows = <Map<String, dynamic>>[];
      for (final e in [...toPeer, ...toMine]) {
        String? path;
        if (file != null) {
          path = '${e.userId}/$me/${stamp}_${e.deviceId}.enc';
          await _supabase.storage.from('encrypted-drawings').uploadBinary(path, file);
          uploaded.add(path);
        }
        rows.add({
          'sender_id': me,
          'sender_device': mine,
          'recipient_id': e.userId,
          'recipient_device': e.deviceId,
          'msg_type': msgType,
          'ciphertext': base64Encode(e.envelope.body),
          'nonce': e.envelope.marker,
          'media_path': ?path,
        });
      }
      // Regla del proyecto: sin .select().single() (RLS solo deja leer al destinatario).
      await _supabase.from('pending_messages').insert(rows);
    } catch (_) {
      if (uploaded.isNotEmpty) {
        try {
          await _supabase.storage.from('encrypted-drawings').remove(uploaded);
        } catch (_) {}
      }
      rethrow;
    }
  }

  // ───────────── Número de seguridad ─────────────

  Future<bool> hasIdentityChange(String peerId) => _signal.hasIdentityChange(peerId);

  Future<String?> safetyNumber(String peerId) => _signal.safetyNumber(peerId);

  /// Acepta la nueva llave del contacto y descarga los mensajes que esperaban.
  Future<void> acceptIdentityChange(String peerId) async {
    await _signal.acceptIdentityChange(peerId);
    await syncPendingMessages();
  }

  static const _pendingUsernameKey = 'nudge_pending_username';

  Future<bool> hasMyProfile() async {
    final row = await _supabase.from('profiles').select('id').eq('id', currentUserId).maybeSingle();
    return row != null;
  }

  /// El @usuario elegido al registrarse si hubo que confirmar el correo antes.
  Future<String?> pendingUsername() =>
      const FlutterSecureStorage().read(key: _pendingUsernameKey);

  Future<void> rememberPendingUsername(String username) =>
      const FlutterSecureStorage().write(key: _pendingUsernameKey, value: username);

  /// `null` si el @usuario es válido; si no, el motivo.
  static String? validateUsername(String username) {
    if (username.length < 3 || username.length > 24 || username.contains(' ')) {
      return 'El usuario debe tener entre 3 y 24 caracteres sin espacios.';
    }
    return null;
  }

  static String cleanUsername(String raw) => raw.trim().toLowerCase().replaceAll('@', '');

  /// Crea el perfil de la cuenta con sesión iniciada.
  Future<void> createMyProfile({
    required String username,
    String displayName = '',
    NudgeStatus status = NudgeStatus.available,
  }) async {
    final clean = cleanUsername(username);
    final invalid = validateUsername(clean);
    if (invalid != null) throw Exception(invalid);
    final taken = await _supabase
        .from('profiles')
        .select('id')
        .eq('username', clean)
        .neq('id', currentUserId)
        .maybeSingle();
    if (taken != null) throw Exception('@$clean ya está en uso.');

    final random = Random.secure();
    await _supabase.from('profiles').upsert({
      'id': currentUserId,
      'username': clean,
      'display_name': displayName.trim().isEmpty ? clean : displayName.trim(),
      'status': status.dbValue,
      // Columna del cifrado anterior; ya no se usa para nada.
      'public_key': base64Encode(List<int>.generate(32, (_) => random.nextInt(256))),
      'updated_at': utcStamp(DateTime.now()),
    });
    await const FlutterSecureStorage().delete(key: _pendingUsernameKey);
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
    // Su diseño se borra de este teléfono.
    await _localDb.deletePeerSpace(peerId);
    _spaceChangedController.add(peerId);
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

  /// Cierra sesión en este teléfono. Si [deviceRemoved], otro dispositivo de
  /// la cuenta cerró esta sesión (p. ej. un teléfono robado): se borran aquí
  /// los chats, la llave Signal y el registro del dispositivo.
  Future<void> signOut({bool deviceRemoved = false}) async {
    await stopListening();
    final uid = _supabase.auth.currentUser?.id;
    if (deviceRemoved) {
      await _signal.reset();
      try {
        await _localDb.wipeLocalVault();
      } catch (e) {
        debugPrint('No se pudo borrar la bóveda: $e');
      }
      if (uid != null) await DeviceService.instance.forget(uid);
    } else {
      await PushService.instance.unregister();
      _signal.forgetSessionCache();
      await _localDb.close();
    }
    _deviceRemoved = false;
    try {
      await _supabase.auth.signOut(scope: SignOutScope.local);
    } catch (_) {}
  }

  /// Ejecuta la Edge Function `delete-account` y limpia toda la bóveda local y llaves.
  Future<void> deleteAccountPermanently() async {
    await stopListening();
    await PushService.instance.unregister();
    final response = await _supabase.functions.invoke('delete-account');
    if (response.status != 200) {
      throw Exception('No se pudo eliminar la cuenta en el servidor.');
    }

    await _signal.reset();
    await _spaceStore().wipe();
    await _localDb.wipeLocalVault();
    // Dibujos sueltos de versiones anteriores, si quedara alguno.
    final legacyDrawings =
        Directory(p.join((await getApplicationDocumentsDirectory()).path, 'drawings'));
    if (await legacyDrawings.exists()) await legacyDrawings.delete(recursive: true);
    // Solo lo de esta cuenta: otras cuentas del teléfono conservan su bóveda.
    await const FlutterSecureStorage().delete(key: 'nudge_x25519_private_key');
    await _supabase.auth.signOut();
  }
}
