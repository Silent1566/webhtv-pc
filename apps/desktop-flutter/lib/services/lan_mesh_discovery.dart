import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import '../core/lan_mesh.dart';
import 'lan_mesh_mdns.dart' as dns;

const meshDiscoveryPort = 39978;
const meshDiscoveryGroup = '239.255.77.77';
const meshDiscoveryMaxPacket = 160;
const meshDiscoveryTtl = Duration(seconds: 150);
const meshDiscoveryAnnounceInterval = Duration(seconds: 45);
const meshDiscoverySweepInterval = Duration(seconds: 15);

String meshGroupId(List<int> secret) =>
    _deriveHex(secret, 'webhtv-lan-mesh-v1:group-id', 8);
Uint8List meshBeaconKey(List<int> secret) =>
    _derive(secret, 'webhtv-lan-mesh-v1:beacon', 32);
Uint8List meshAuthKey(List<int> secret) =>
    _derive(secret, 'webhtv-lan-mesh-v1:auth', 32);
Uint8List _derive(List<int> secret, String info, int length) {
  if (secret.length != 32) throw const MeshException('共享组密钥无效');
  final prk = Hmac(sha256, List<int>.filled(32, 0)).convert(secret).bytes;
  final context = utf8.encode(info);
  final output = <int>[];
  var previous = <int>[];
  for (var counter = 1; output.length < length; counter++) {
    previous = Hmac(
      sha256,
      prk,
    ).convert([...previous, ...context, counter]).bytes;
    output.addAll(previous);
  }
  return Uint8List.fromList(output.take(length).toList());
}

String _deriveHex(List<int> secret, String info, int length) => _derive(
  secret,
  info,
  length,
).map((b) => b.toRadixString(16).padLeft(2, '0')).join();
String meshActorHash(String actorId) =>
    _hex(sha256.convert(utf8.encode(actorId)).bytes.take(8));

final class MeshPeerCandidate {
  const MeshPeerCandidate({
    required this.host,
    required this.port,
    required this.lastSeen,
    this.actorHash = '',
    this.source = 'manual',
  });
  final String host;
  final int port;
  final String actorHash;
  final String source;
  final DateTime lastSeen;
  String get key => '${host.toLowerCase()}:$port';
}

final class MeshBeacon {
  const MeshBeacon({
    required this.groupId,
    required this.actorHash,
    required this.port,
    required this.sequence,
  });
  final String groupId, actorHash;
  final int port, sequence;
}

Uint8List encodeMeshBeacon(
  List<int> groupSecret, {
  required String actorId,
  required int port,
  required int sequence,
}) {
  if (groupSecret.length != 32 ||
      actorId.isEmpty ||
      actorId.length > 128 ||
      port < 1 ||
      port > 65535 ||
      sequence < 0) {
    throw const MeshException('局域网发现配置无效');
  }
  final body = Uint8List(31);
  body.setRange(0, 5, [...ascii.encode('WHTM'), 1]);
  body.setRange(5, 13, _unhex(meshGroupId(groupSecret)));
  body.setRange(13, 21, sha256.convert(utf8.encode(actorId)).bytes.take(8));
  final view = ByteData.sublistView(body);
  view.setUint16(21, port);
  view.setInt64(23, sequence);
  final tag = Hmac(
    sha256,
    meshBeaconKey(groupSecret),
  ).convert(body).bytes.take(8);
  return Uint8List.fromList([...body, ...tag]);
}

MeshBeacon? decodeMeshBeacon(
  List<int> groupSecret, {
  required InternetAddress source,
  required List<int> packet,
}) {
  if (groupSecret.length != 32 ||
      packet.length != 39 ||
      packet.length > meshDiscoveryMaxPacket ||
      !_isPrivateMeshPeer(source) ||
      String.fromCharCodes(packet.take(4)) != 'WHTM' ||
      packet[4] != 1) {
    return null;
  }
  final bytes = Uint8List.fromList(packet);
  final view = ByteData.sublistView(bytes);
  final port = view.getUint16(21), sequence = view.getInt64(23);
  if (port == 0 ||
      sequence < 0 ||
      !_constant(packet.sublist(5, 13), _unhex(meshGroupId(groupSecret)))) {
    return null;
  }
  final tag = Hmac(
    sha256,
    meshBeaconKey(groupSecret),
  ).convert(packet.sublist(0, 31)).bytes.take(8);
  if (!_constant(packet.sublist(31), tag)) return null;
  return MeshBeacon(
    groupId: _hex(packet.sublist(5, 13)),
    actorHash: _hex(packet.sublist(13, 21)),
    port: port,
    sequence: sequence,
  );
}

/// Bounded LAN discovery: WHTM UDP plus best-effort DNS-SD responder/browser.
/// Proposals never authenticate a peer; `/p2p/v1/hello` remains authoritative.
final class LanMeshDiscovery {
  LanMeshDiscovery({
    required List<int> groupSecret,
    required this.actorId,
    required this.httpPort,
    this.sequence = 0,
    this.onChanged,
    this.advertiseAddress,
    this.mdnsPort = dns.meshMdnsPort,
    this.mdnsGroup = dns.meshMdnsGroup,
    this.enableMdns = true,
  }) : _secret = Uint8List.fromList(groupSecret) {
    if (_secret.length != 32 ||
        actorId.isEmpty ||
        actorId.length > 128 ||
        httpPort < 1 ||
        httpPort > 65535 ||
        sequence < 0) {
      throw const MeshException('局域网发现配置无效');
    }
    _groupId = meshGroupId(_secret);
    _ownActorHash = meshActorHash(actorId);
  }
  final Uint8List _secret;
  final String actorId;
  final int httpPort;
  final void Function(List<MeshPeerCandidate>)? onChanged;
  final InternetAddress? advertiseAddress;
  final int mdnsPort;
  final String mdnsGroup;
  final bool enableMdns;
  int sequence;
  late final String _groupId, _ownActorHash;
  final Map<String, MeshPeerCandidate> _peers = {};
  final Map<String, _MdnsInstance> _instances = {};
  final Map<String, _MdnsAddress> _addresses = {};
  RawDatagramSocket? _udp, _mdnsSocket;
  StreamSubscription<RawSocketEvent>? _udpEvents, _mdnsEvents;
  Timer? _announce, _sweep, _browse;
  bool _closed = false;
  InternetAddress? _serviceAddress;
  List<MeshPeerCandidate> get candidates => List.unmodifiable(_peers.values);
  String get serviceName => 'WebHTV-Mesh-$_ownActorHash';

  Future<void> start() async {
    if (_closed) return;
    try {
      final socket = await RawDatagramSocket.bind(
        InternetAddress.anyIPv4,
        meshDiscoveryPort,
        reuseAddress: true,
        reusePort: true,
      );
      if (_closed) {
        socket.close();
        return;
      }
      socket.broadcastEnabled = true;
      socket.joinMulticast(InternetAddress(meshDiscoveryGroup));
      _udp = socket;
      _udpEvents = socket.listen((event) {
        if (event != RawSocketEvent.read) return;
        final data = socket.receive();
        if (data != null) _acceptBeacon(data.address, data.data);
      }, onError: (Object _) {});
      _announceNow();
    } catch (_) {}
    if (enableMdns) {
      _serviceAddress = advertiseAddress ?? await _pickLocalAddress();
      await _startMdns();
    }
    if (_closed) return;
    _announce = Timer.periodic(meshDiscoveryAnnounceInterval, (_) {
      _announceNow();
      _announceMdns();
      _queryMdns();
    });
    _sweep = Timer.periodic(meshDiscoverySweepInterval, (_) => _expire());
  }

  void updateSequence(int value) {
    if (value < 0 || value == sequence || _closed) return;
    sequence = value;
    _announceNow();
    _announceMdns();
    _queryMdns();
  }

  void addManual(String host, int port) {
    final ip = InternetAddress.tryParse(host);
    if (ip == null || !_isPrivateMeshPeer(ip) || port < 1 || port > 65535) {
      throw const MeshException('请填写有效的局域网 IP 和端口');
    }
    final key = '${ip.address.toLowerCase()}:$port';
    _peers[key] = MeshPeerCandidate(
      host: ip.address,
      port: port,
      lastSeen: DateTime.now(),
    );
    _notify();
  }

  void _announceNow() {
    final socket = _udp;
    if (_closed || socket == null) return;
    try {
      socket.send(
        encodeMeshBeacon(
          _secret,
          actorId: actorId,
          port: httpPort,
          sequence: sequence,
        ),
        InternetAddress(meshDiscoveryGroup),
        meshDiscoveryPort,
      );
    } catch (_) {}
  }

  void _acceptBeacon(InternetAddress source, List<int> bytes) {
    final beacon = decodeMeshBeacon(_secret, source: source, packet: bytes);
    if (_closed ||
        beacon == null ||
        beacon.actorHash == _ownActorHash ||
        beacon.groupId != _groupId) {
      return;
    }
    _propose(source.address, beacon.port, beacon.actorHash, 'udp');
  }

  void _propose(String host, int port, String actorHash, String source) {
    if (_closed || port < 1 || port > 65535) return;
    final ip = InternetAddress.tryParse(host);
    if (ip == null || !_isPrivateMeshPeer(ip)) return;
    final key = '${ip.address.toLowerCase()}:$port';
    final previous = _peers[key];
    if (previous != null && previous.source == 'manual') return;
    _peers[key] = MeshPeerCandidate(
      host: ip.address,
      port: port,
      actorHash: actorHash,
      source: source,
      lastSeen: DateTime.now(),
    );
    _notify();
  }

  void _expire() {
    if (_closed) return;
    final now = DateTime.now(), cutoff = now.subtract(meshDiscoveryTtl);
    final before = _peers.length;
    _peers.removeWhere(
      (_, peer) => peer.source != 'manual' && peer.lastSeen.isBefore(cutoff),
    );
    final changed = _peers.length != before;
    _instances.removeWhere((_, entry) {
      return entry.expires.isBefore(now) || entry.touched.isBefore(cutoff);
    });
    _addresses.removeWhere((_, entry) => entry.expires.isBefore(now));
    _pruneMdnsPeers(changed);
  }

  void _pruneMdnsPeers(bool changed) {
    if (!changed) return;
    _notify();
  }

  void _notify() => onChanged?.call(candidates);

  Future<void> _startMdns() async {
    try {
      final socket = await RawDatagramSocket.bind(
        InternetAddress.anyIPv4,
        mdnsPort,
        reuseAddress: true,
        reusePort: true,
      );
      if (_closed) {
        socket.close();
        return;
      }
      socket.multicastHops = 1;
      socket.joinMulticast(InternetAddress(mdnsGroup));
      _mdnsSocket = socket;
      _mdnsEvents = socket.listen((event) {
        if (event != RawSocketEvent.read) return;
        final data = socket.receive();
        if (data != null) _acceptMdns(data.data);
      }, onError: (Object _) {});
      _queryMdns();
      _announceMdns();
    } catch (_) {}
  }

  void _queryMdns() {
    final socket = _mdnsSocket;
    if (_closed || socket == null) return;
    try {
      socket.send(
        dns.encodeMeshMdnsQuery(),
        InternetAddress(mdnsGroup),
        mdnsPort,
      );
    } catch (_) {}
  }

  void _announceMdns() {
    final socket = _mdnsSocket, address = _serviceAddress;
    if (_closed || socket == null || address == null) return;
    try {
      final bytes = dns.encodeMeshMdnsResponse(
        dns.MeshMdnsAdvert(
          groupId: _groupId,
          actorHash: _ownActorHash,
          port: httpPort,
          sequence: sequence,
          address: address,
          serviceName: serviceName,
        ),
      );
      socket.send(bytes, InternetAddress(mdnsGroup), mdnsPort);
    } catch (_) {}
  }

  void _acceptMdns(List<int> packet) {
    final message = dns.parseMeshMdnsMessage(packet);
    if (_closed || message == null) return;
    if (!message.isResponse) {
      for (final question in message.questions) {
        final name = question.name.toLowerCase(),
            instance = '${serviceName.toLowerCase()}.${dns.meshMdnsServiceType}'
                .toLowerCase();
        if (question.type == 12 || question.type == 255) {
          if (name == dns.meshMdnsServiceType || name == instance) {
            _announceMdns();
            break;
          }
        } else if ((question.type == 33 ||
                question.type == 16 ||
                question.type == 1) &&
            name == instance) {
          _announceMdns();
          break;
        }
      }
      return;
    }
    final now = DateTime.now();
    var touched = false;
    for (final record in message.records) {
      final name = _normalize(record.name).toLowerCase();
      if (record is dns.MeshMdnsPtr) {
        final target = _normalize(record.target).toLowerCase();
        final instance = _instanceName(target);
        if (instance == null) continue;
        final entry = _instances.putIfAbsent(instance, _MdnsInstance.new);
        entry.ptr = record.ttl > 0;
        entry.expires = now.add(
          Duration(seconds: record.ttl.clamp(0, dns.meshMdnsTtl)),
        );
        entry.touched = now;
        touched = true;
      } else if (record is dns.MeshMdnsSrv) {
        final instance = _instanceName(name);
        if (instance == null) continue;
        final entry = _instances.putIfAbsent(instance, _MdnsInstance.new);
        entry.target = _normalize(record.target).toLowerCase();
        entry.port = record.port;
        entry.expires = now.add(
          Duration(seconds: record.ttl.clamp(0, dns.meshMdnsTtl)),
        );
        entry.touched = now;
        touched = true;
      } else if (record is dns.MeshMdnsTxt) {
        final instance = _instanceName(name);
        if (instance == null) continue;
        final entry = _instances.putIfAbsent(instance, _MdnsInstance.new);
        entry.values = Map.unmodifiable(record.values);
        entry.expires = now.add(
          Duration(seconds: record.ttl.clamp(0, dns.meshMdnsTtl)),
        );
        entry.touched = now;
        touched = true;
      } else if (record is dns.MeshMdnsA) {
        _addresses[name] = _MdnsAddress(
          record.address,
          now.add(Duration(seconds: record.ttl.clamp(0, dns.meshMdnsTtl))),
        );
        touched = true;
      }
    }
    if (touched) _reconcileMdns();
  }

  void _reconcileMdns() {
    final now = DateTime.now();
    for (final entry in _instances.entries) {
      final instance = entry.value;
      final values = instance.values,
          target = instance.target,
          port = instance.port;
      if (values == null || target == null || port == null) continue;
      if (!instance.ptr ||
          !_validTxt(values) ||
          instance.expires.isBefore(now)) {
        continue;
      }
      final address = _addresses[target];
      if (address == null ||
          address.expires.isBefore(now) ||
          !_isPrivateMeshPeer(address.address)) {
        continue;
      }
      final actor = values['a']!;
      _propose(address.address.address, port, actor.toLowerCase(), 'mdns');
    }
  }

  bool _validTxt(Map<String, String> values) {
    if (values.length != 4 || values['v'] != '1' || values['g'] != _groupId) {
      return false;
    }
    final actor = values['a'], seq = values['s'];
    if (actor == null ||
        !RegExp(r'^[0-9a-fA-F]{16}$').hasMatch(actor) ||
        actor.toLowerCase() == _ownActorHash.toLowerCase()) {
      return false;
    }
    if (seq == null || !RegExp(r'^(0|[1-9][0-9]{0,18})$').hasMatch(seq)) {
      return false;
    }
    final parsed = int.tryParse(seq);
    return parsed != null && parsed >= 0 && parsed <= 0x7fffffffffffffff;
  }

  String? _instanceName(String serviceNameAndType) {
    final suffix = '.${dns.meshMdnsServiceType}'.toLowerCase();
    if (!serviceNameAndType.endsWith(suffix)) return null;
    final instance = serviceNameAndType.substring(
      0,
      serviceNameAndType.length - suffix.length,
    );
    if (instance.isEmpty || instance.length > 128 || instance.contains('.')) {
      return null;
    }
    if (instance == serviceName.toLowerCase()) return null;
    return instance;
  }

  static String _normalize(String name) =>
      name.endsWith('.') ? name.substring(0, name.length - 1) : name;

  Future<InternetAddress?> _pickLocalAddress() async {
    try {
      final interfaces = await NetworkInterface.list(
        type: InternetAddressType.IPv4,
        includeLoopback: false,
      );
      for (final interface in interfaces) {
        for (final address in interface.addresses) {
          if (_isPrivateMeshPeer(address)) return address;
        }
      }
    } catch (_) {}
    return null;
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    _announce?.cancel();
    _sweep?.cancel();
    _browse?.cancel();
    await _udpEvents?.cancel();
    await _mdnsEvents?.cancel();
    _udp?.close();
    _mdnsSocket?.close();
    _secret.fillRange(0, _secret.length, 0);
    _peers.clear();
    _instances.clear();
    _addresses.clear();
  }
}

final class _MdnsInstance {
  bool ptr = false;
  String? target;
  int? port;
  Map<String, String>? values;
  DateTime expires = DateTime.fromMillisecondsSinceEpoch(0),
      touched = DateTime.now();
}

final class _MdnsAddress {
  const _MdnsAddress(this.address, this.expires);
  final InternetAddress address;
  final DateTime expires;
}

bool _isPrivateMeshPeer(InternetAddress address) {
  final b = address.rawAddress;
  if (b.length == 4) {
    return b[0] == 10 ||
        b[0] == 172 && b[1] >= 16 && b[1] <= 31 ||
        b[0] == 192 && b[1] == 168 ||
        b[0] == 169 && b[1] == 254;
  }
  if (b.length != 16) return false;
  final mapped =
      b.take(10).every((x) => x == 0) && b[10] == 255 && b[11] == 255;
  if (mapped) {
    return b[12] == 10 ||
        b[12] == 172 && b[13] >= 16 && b[13] <= 31 ||
        b[12] == 192 && b[13] == 168;
  }
  return (b[0] & 0xfe) == 0xfc || b[0] == 0xfe && (b[1] & 0xc0) == 0x80;
}

List<int> _unhex(String value) => [
  for (var i = 0; i < value.length; i += 2)
    int.parse(value.substring(i, i + 2), radix: 16),
];
String _hex(Iterable<int> value) =>
    value.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
bool _constant(List<int> a, Iterable<int> b) {
  final other = b.toList();
  if (a.length != other.length) return false;
  var diff = 0;
  for (var i = 0; i < a.length; i++) {
    diff |= a[i] ^ other[i];
  }
  return diff == 0;
}
