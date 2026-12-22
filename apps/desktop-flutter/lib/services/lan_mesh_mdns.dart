import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;

const meshMdnsServiceType = '_webhtv-mesh._tcp.local';
const meshMdnsGroup = '224.0.0.251';
const meshMdnsPort = 5353;
const meshMdnsTtl = 150;

const _typeA = 1, _typePtr = 12, _typeTxt = 16, _typeSrv = 33, _classIn = 1;

final class MeshMdnsAdvert {
  const MeshMdnsAdvert({
    required this.groupId,
    required this.actorHash,
    required this.port,
    required this.sequence,
    required this.address,
    this.serviceName,
  });
  final String groupId, actorHash;
  final int port, sequence;
  final InternetAddress address;
  final String? serviceName;
  String get instance => serviceName ?? 'WebHTV-Mesh-$actorHash';
  String get target => '$actorHash.local';
  Map<String, String> get txt => {
    'v': '1',
    'g': groupId,
    'a': actorHash,
    's': '$sequence',
  };
}

sealed class MeshMdnsRecord {
  const MeshMdnsRecord(this.name, this.ttl);
  final String name;
  final int ttl;
}

final class MeshMdnsPtr extends MeshMdnsRecord {
  const MeshMdnsPtr(super.name, this.target, super.ttl);
  final String target;
}

final class MeshMdnsSrv extends MeshMdnsRecord {
  const MeshMdnsSrv(super.name, this.target, this.port, super.ttl);
  final String target;
  final int port;
}

final class MeshMdnsTxt extends MeshMdnsRecord {
  const MeshMdnsTxt(super.name, this.values, super.ttl);
  final Map<String, String> values;
}

final class MeshMdnsA extends MeshMdnsRecord {
  const MeshMdnsA(super.name, this.address, super.ttl);
  final InternetAddress address;
}

final class MeshMdnsMessage {
  const MeshMdnsMessage({
    required this.isResponse,
    this.questions = const [],
    required this.records,
  });
  final bool isResponse;
  final List<MeshMdnsQuestion> questions;
  final List<MeshMdnsRecord> records;
}

final class MeshMdnsQuestion {
  const MeshMdnsQuestion(this.name, this.type);
  final String name;
  final int type;
}

final class MeshMdnsCandidate {
  const MeshMdnsCandidate({
    required this.host,
    required this.port,
    required this.actorHash,
    required this.sequence,
  });
  final InternetAddress host;
  final int port;
  final String actorHash;
  final int sequence;
}

String meshActorHash(String actorId) =>
    _hex([..._sha256(utf8.encode(actorId)).take(8)]);

Uint8List encodeMeshMdnsQuery({String serviceType = meshMdnsServiceType}) {
  final out = BytesBuilder();
  out.add([0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0]);
  _writeName(out, serviceType);
  out.add([0, _typePtr, 0, _classIn]);
  return out.takeBytes();
}

Uint8List encodeMeshMdnsResponse(
  MeshMdnsAdvert advert, {
  String serviceType = meshMdnsServiceType,
}) {
  final out = BytesBuilder();
  out.add([0, 0, 0x84, 0, 0, 0, 0, 4, 0, 0, 0, 0]);
  final instance = '${advert.instance}.$serviceType';
  final target = advert.target;
  // PTR service -> instance.
  _writeName(out, serviceType);
  out.add([0, _typePtr, 0, _classIn, 0, 0, 0, meshMdnsTtl]);
  final ptr = BytesBuilder();
  _writeName(ptr, instance);
  _writeLength(out, ptr.length);
  out.add(ptr.takeBytes());
  // SRV instance -> host + port.
  _writeName(out, instance);
  out.add([0, _typeSrv, 0x80, _classIn, 0, 0, 0, meshMdnsTtl]);
  final srv = BytesBuilder();
  srv.add([0, 0, 0, 0, (advert.port >> 8) & 255, advert.port & 255]);
  _writeName(srv, target);
  final srvBytes = srv.takeBytes();
  _writeLength(out, srvBytes.length);
  out.add(srvBytes);
  // TXT.
  _writeName(out, instance);
  out.add([0, _typeTxt, 0x80, _classIn, 0, 0, 0, meshMdnsTtl]);
  final txt = BytesBuilder();
  for (final entry in advert.txt.entries) {
    final item = utf8.encode('${entry.key}=${entry.value}');
    txt.add([item.length]);
    txt.add(item);
  }
  final txtBytes = txt.takeBytes();
  _writeLength(out, txtBytes.length);
  out.add(txtBytes);
  // A.
  _writeName(out, target);
  out.add([0, _typeA, 0x80, _classIn, 0, 0, 0, meshMdnsTtl]);
  final raw = advert.address.rawAddress;
  if (raw.length != 4) throw ArgumentError('mDNS A record requires IPv4');
  out.add([0, 4, ...raw]);
  return out.takeBytes();
}

/// Strict bounded DNS parser. Compression pointers are supported only as back-references.
MeshMdnsMessage? parseMeshMdnsMessage(List<int> packet) {
  if (packet.length < 12 || packet.length > 4096) return null;
  try {
    final data = Uint8List.fromList(packet);
    final view = ByteData.sublistView(data);
    final flags = view.getUint16(2);
    final questions = view.getUint16(4),
        answers = view.getUint16(6),
        authority = view.getUint16(8),
        additional = view.getUint16(10);
    if ((flags & 0x7800) != 0 ||
        questions > 8 ||
        answers + authority + additional > 128) {
      return null;
    }
    var offset = 12;
    final parsedQuestions = <MeshMdnsQuestion>[];
    for (var i = 0; i < questions; i++) {
      final parsed = _readName(data, offset);
      offset = parsed.$2;
      if (offset + 4 > data.length) return null;
      parsedQuestions.add(MeshMdnsQuestion(parsed.$1, view.getUint16(offset)));
      offset += 4;
    }
    final records = <MeshMdnsRecord>[];
    final total = answers + authority + additional;
    for (var i = 0; i < total; i++) {
      final parsedName = _readName(data, offset);
      offset = parsedName.$2;
      if (offset + 10 > data.length) return null;
      final type = view.getUint16(offset),
          klass = view.getUint16(offset + 2),
          ttl = view.getUint32(offset + 4),
          length = view.getUint16(offset + 8);
      offset += 10;
      if (offset + length > data.length || (klass & 0x7fff) != _classIn) {
        return null;
      }
      final end = offset + length;
      switch (type) {
        case _typeA when length == 4:
          records.add(
            MeshMdnsA(
              parsedName.$1,
              InternetAddress.fromRawAddress(data.sublist(offset, end)),
              ttl,
            ),
          );
        case _typePtr:
          final target = _readName(data, offset);
          if (target.$2 != end) return null;
          records.add(MeshMdnsPtr(parsedName.$1, target.$1, ttl));
        case _typeSrv when length >= 7:
          final port = view.getUint16(offset + 4);
          final target = _readName(data, offset + 6);
          if (target.$2 != end || port == 0) return null;
          records.add(MeshMdnsSrv(parsedName.$1, target.$1, port, ttl));
        case _typeTxt:
          final values = <String, String>{};
          var cursor = offset;
          while (cursor < end) {
            final size = data[cursor++];
            if (size == 0 || cursor + size > end) return null;
            final text = utf8.decode(
              data.sublist(cursor, cursor + size),
              allowMalformed: false,
            );
            final eq = text.indexOf('=');
            if (eq <= 0) return null;
            final key = text.substring(0, eq);
            if (values.containsKey(key)) return null;
            values[key] = text.substring(eq + 1);
            cursor += size;
          }
          records.add(
            MeshMdnsTxt(parsedName.$1, Map.unmodifiable(values), ttl),
          );
        default:
          break;
      }
      offset = end;
    }
    return MeshMdnsMessage(
      isResponse: (flags & 0x8000) != 0,
      questions: List.unmodifiable(parsedQuestions),
      records: List.unmodifiable(records),
    );
  } catch (_) {
    return null;
  }
}

/// Validates a single complete mDNS response without trusting any discovery field.
MeshMdnsCandidate? decodeMeshMdnsCandidate(
  List<int> packet, {
  required String groupId,
  required String ownActorHash,
  String serviceType = meshMdnsServiceType,
}) {
  final message = parseMeshMdnsMessage(packet);
  if (message == null || !message.isResponse) return null;
  final instances = <String>{};
  final srvs = <String, MeshMdnsSrv>{};
  final txts = <String, MeshMdnsTxt>{};
  final addresses = <String, InternetAddress>{};
  for (final record in message.records) {
    final name = _normalizeName(record.name), lower = name.toLowerCase();
    if (record is MeshMdnsPtr && lower == serviceType.toLowerCase()) {
      instances.add(_normalizeName(record.target));
    } else if (record is MeshMdnsSrv) {
      srvs[lower] = record;
    } else if (record is MeshMdnsTxt) {
      txts[lower] = record;
    } else if (record is MeshMdnsA) {
      addresses[_normalizeName(record.name).toLowerCase()] = record.address;
    }
  }
  for (final instance in instances) {
    final srv = srvs[instance.toLowerCase()];
    final txt = txts[instance.toLowerCase()];
    if (srv == null || txt == null) continue;
    final address = addresses[_normalizeName(srv.target).toLowerCase()];
    if (address == null || !isPrivateMeshPeer(address)) continue;
    if (!_validTxt(txt.values, groupId, ownActorHash)) continue;
    return MeshMdnsCandidate(
      host: address,
      port: srv.port,
      actorHash: txt.values['a']!,
      sequence: int.parse(txt.values['s']!),
    );
  }
  return null;
}

bool _validTxt(
  Map<String, String> values,
  String groupId,
  String ownActorHash,
) {
  if (values.length != 4 || values['v'] != '1' || values['g'] != groupId) {
    return false;
  }
  final actor = values['a'], sequence = values['s'];
  if (actor == null ||
      !RegExp(r'^[0-9a-fA-F]{16}$').hasMatch(actor) ||
      actor.toLowerCase() == ownActorHash.toLowerCase()) {
    return false;
  }
  if (sequence == null ||
      !RegExp(r'^(0|[1-9][0-9]{0,18})$').hasMatch(sequence)) {
    return false;
  }
  final parsed = int.tryParse(sequence);
  return parsed != null && parsed >= 0 && parsed <= 0x7fffffffffffffff;
}

bool isPrivateMeshPeer(InternetAddress address) {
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

void _writeName(BytesBuilder out, String name) {
  for (final label in name.split('.')) {
    if (label.isEmpty) continue;
    final bytes = utf8.encode(label);
    if (bytes.length > 63) throw ArgumentError('DNS label too long');
    out.add([bytes.length, ...bytes]);
  }
  out.addByte(0);
}

void _writeLength(BytesBuilder out, int value) {
  out.add([(value >> 8) & 255, value & 255]);
}

String _normalizeName(String name) =>
    name.endsWith('.') ? name.substring(0, name.length - 1) : name;
(String, int) _readName(Uint8List data, int start) {
  final labels = <String>[];
  var offset = start, next = -1, jumps = 0;
  while (true) {
    if (offset >= data.length) {
      throw const FormatException('Truncated DNS name');
    }
    final length = data[offset];
    if (length == 0) {
      offset++;
      break;
    }
    if ((length & 0xc0) == 0xc0) {
      if (offset + 1 >= data.length || ++jumps > 32) {
        throw const FormatException('Invalid DNS pointer');
      }
      final pointer = ((length & 0x3f) << 8) | data[offset + 1];
      if (pointer >= offset || pointer >= data.length) {
        throw const FormatException('DNS pointer loop');
      }
      if (next < 0) next = offset + 2;
      offset = pointer;
      continue;
    }
    if ((length & 0xc0) != 0 ||
        length > 63 ||
        offset + 1 + length > data.length) {
      throw const FormatException('Invalid DNS label');
    }
    labels.add(
      utf8.decode(
        data.sublist(offset + 1, offset + 1 + length),
        allowMalformed: false,
      ),
    );
    offset += 1 + length;
    if (labels.length > 32 || labels.join('.').length > 255) {
      throw const FormatException('DNS name too long');
    }
  }
  return (labels.join('.'), next < 0 ? offset : next);
}

List<int> _sha256(List<int> data) => crypto.sha256.convert(data).bytes;
String _hex(Iterable<int> value) =>
    value.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
