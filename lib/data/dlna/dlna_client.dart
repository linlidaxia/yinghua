import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/services.dart';

import '../../core/utils/charset_support.dart';
import 'dlna_device.dart';

class DlnaException implements Exception {
  const DlnaException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// 用局域网可达的地址替换推流 URL 的协议 / 主机 / 端口，路径与查询参数保持不变。
///
/// 服务器配置为 IPv6、而 DLNA 音箱只支持 IPv4 时，用它把推流地址换成
/// NAS 的局域网地址（例如 `http://192.168.31.32:4533`）。
Uri applyDlnaLanBase(Uri original, String baseRaw) {
  final raw = baseRaw.trim();
  if (raw.isEmpty) return original;
  final base = Uri.tryParse(raw);
  if (base == null || !base.hasScheme || base.host.isEmpty) return original;
  final scheme = base.scheme.toLowerCase();
  if (scheme != 'http' && scheme != 'https') return original;
  final port = base.hasPort ? base.port : (scheme == 'https' ? 443 : 80);
  return original.replace(scheme: scheme, host: base.host, port: port);
}

/// 音箱回传的播放进度与状态。
class DlnaPlaybackInfo {
  const DlnaPlaybackInfo({
    required this.position,
    required this.duration,
    required this.state,
  });

  final Duration position;
  final Duration duration;

  /// UPnP 的 CurrentTransportState：PLAYING / PAUSED_PLAYBACK / STOPPED …
  final String state;

  bool get isPlaying => state == 'PLAYING';
  bool get isPaused => state == 'PAUSED_PLAYBACK' || state == 'PAUSED';
  bool get isStopped =>
      state == 'STOPPED' || state == 'NO_MEDIA_PRESENT' || state == 'NO_MEDIA';
}

/// SSDP 发现 + UPnP 设备描述解析。
class DlnaDiscovery {
  DlnaDiscovery._();

  static const String _ssdpHost = '239.255.255.250';
  static const int _ssdpPort = 1900;
  static const MethodChannel _channel = MethodChannel(
    'com.yinghua.yinghua/dlna',
  );

  static final Dio _dio = Dio(
    BaseOptions(
      connectTimeout: const Duration(seconds: 4),
      receiveTimeout: const Duration(seconds: 6),
      followRedirects: true,
    ),
  );

  /// 搜索局域网内的 MediaRenderer。默认等待 4 秒。
  static Future<List<DlnaDevice>> discover({
    Duration timeout = const Duration(seconds: 4),
  }) async {
    final locations = <String>{};
    final sockets =
        <({RawDatagramSocket socket, String iface, InternetAddress? local})>[];
    final subs = <StreamSubscription<RawSocketEvent>>[];
    var lockHeld = false;

    void bindSocket(
      RawDatagramSocket socket,
      String iface,
      InternetAddress? local,
    ) {
      socket.broadcastEnabled = true;
      sockets.add((socket: socket, iface: iface, local: local));
      subs.add(
        socket.listen((event) {
          if (event != RawSocketEvent.read) return;
          Datagram? datagram;
          while ((datagram = socket.receive()) != null) {
            final text = latin1.decode(datagram!.data, allowInvalid: true);
            final location = _header(text, 'location');
            if (location != null && location.isNotEmpty) {
              locations.add(location);
            }
          }
        }),
      );
    }

    try {
      try {
        final ok = await _channel.invokeMethod<bool>('acquireMulticastLock');
        lockHeld = ok ?? false;
      } catch (_) {
        // 非 Android 平台没有组播锁。
      }

      // 按每个 IPv4 网卡分别发 SSDP：手机同时开着 Wi-Fi 和 5G 时，
      // 绑定到 anyIPv4 的组播包可能从蜂窝口出去，局域网设备就收不到。
      try {
        final interfaces = await NetworkInterface.list(
          type: InternetAddressType.IPv4,
          includeLoopback: false,
        );
        for (final iface in interfaces) {
          for (final address in iface.addresses) {
            try {
              bindSocket(
                await RawDatagramSocket.bind(address, 0),
                iface.name,
                address,
              );
            } catch (_) {
              // 某些虚拟网卡不允许绑定，跳过。
            }
          }
        }
      } catch (_) {}
      if (sockets.isEmpty) {
        bindSocket(
          await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0),
          '',
          null,
        );
      }

      // 不同品牌只响应特定 ST：小爱 / 小度等对 ssdp:all 与 MediaRenderer 的支持不一样，
      // 几种都发一遍，再按设备描述里是否有 AVTransport 过滤。
      const searchTargets = [
        'urn:schemas-upnp-org:device:MediaRenderer:1',
        'urn:schemas-upnp-org:service:AVTransport:1',
        'ssdp:all',
      ];
      final target = InternetAddress(_ssdpHost);
      for (var round = 0; round < 2; round++) {
        for (final st in searchTargets) {
          final payload = utf8.encode(
            'M-SEARCH * HTTP/1.1\r\n'
            'HOST: $_ssdpHost:$_ssdpPort\r\n'
            'MAN: "ssdp:discover"\r\n'
            'MX: 2\r\n'
            'ST: $st\r\n'
            '\r\n',
          );
          for (final entry in sockets) {
            try {
              entry.socket.send(payload, target, _ssdpPort);
            } catch (_) {
              // 蜂窝/虚拟网卡不可达时忽略。
            }
          }
          await Future<void>.delayed(const Duration(milliseconds: 220));
        }
      }

      // 小爱音箱等设备不会回应组播 / 广播的 SSDP，只会回应直接发给它的
      // 单播 M-SEARCH。这里对同网段 /24 逐个 IP 发一遍作为兜底。
      final scannedSubnets = <String>{};
      for (final entry in sockets) {
        final local = entry.local;
        if (local == null) continue;
        final name = entry.iface.toLowerCase();
        if (name.startsWith('rmnet') ||
            name.contains('ccmni') ||
            name.startsWith('tun') ||
            name.startsWith('ppp') ||
            name.startsWith('dummy') ||
            name.startsWith('v4-')) {
          // 跳过蜂窝 / VPN / 虚拟网卡，避免扫描公网或流量网段。
          continue;
        }
        final parts = local.address.split('.');
        if (parts.length != 4) continue;
        final a = int.tryParse(parts[0]) ?? 0;
        final b = int.tryParse(parts[1]) ?? 0;
        final isPrivate =
            (a == 192 && b == 168) ||
            a == 10 ||
            (a == 172 && b >= 16 && b <= 31);
        if (!isPrivate) continue;
        final prefix = '${parts[0]}.${parts[1]}.${parts[2]}';
        if (!scannedSubnets.add(prefix)) continue;
        for (var i = 1; i <= 254; i++) {
          final host = '$prefix.$i';
          if (host == local.address) continue;
          final payload = utf8.encode(
            'M-SEARCH * HTTP/1.1\r\n'
            'HOST: $host:$_ssdpPort\r\n'
            'MAN: "ssdp:discover"\r\n'
            'MX: 1\r\n'
            'ST: urn:schemas-upnp-org:device:MediaRenderer:1\r\n'
            '\r\n',
          );
          try {
            entry.socket.send(payload, InternetAddress(host), _ssdpPort);
          } catch (_) {
            // 单个地址不可达时忽略。
          }
        }
      }
      await Future<void>.delayed(timeout);
    } catch (_) {
      // 没有网络 / 无法创建 socket 时返回空列表，由 UI 提示。
    } finally {
      for (final sub in subs) {
        await sub.cancel();
      }
      for (final entry in sockets) {
        entry.socket.close();
      }
      if (lockHeld) {
        try {
          await _channel.invokeMethod('releaseMulticastLock');
        } catch (_) {}
      }
    }

    final devices = <DlnaDevice>[];
    final seen = <String>{};
    // 并行拉取设备描述，避免某台设备超时拖慢整个列表。
    final parsed = await Future.wait(
      locations.map((location) async {
        final uri = Uri.tryParse(location);
        if (uri == null) return null;
        try {
          final response = await _dio.get<List<int>>(
            location,
            options: Options(responseType: ResponseType.bytes),
          );
          final xml = CharsetSupport.decode(
            response.data ?? const <int>[],
            contentType: response.headers.value('content-type'),
          );
          return parseDeviceDescription(xml, uri);
        } catch (_) {
          // 单个设备描述拉取失败不影响其它设备。
          return null;
        }
      }),
    );
    for (final device in parsed) {
      // ssdp:all 还会发现路由器 / NAS 等，只保留带 AVTransport 的渲染设备。
      if (device != null && device.canPlay && seen.add(device.id)) {
        devices.add(device);
      }
    }
    devices.sort((a, b) => a.name.compareTo(b.name));
    return devices;
  }

  static String? _header(String text, String name) {
    for (final line in const LineSplitter().convert(text)) {
      final index = line.indexOf(':');
      if (index <= 0) continue;
      if (line.substring(0, index).trim().toLowerCase() != name) continue;
      return line.substring(index + 1).trim();
    }
    return null;
  }
}

/// 单个 DLNA 设备的 AVTransport / RenderingControl 控制。
class DlnaClient {
  DlnaClient(this.device)
    : _dio = Dio(
        BaseOptions(
          connectTimeout: const Duration(seconds: 5),
          receiveTimeout: const Duration(seconds: 10),
          headers: const {'Content-Type': 'text/xml; charset="utf-8"'},
        ),
      );

  final DlnaDevice device;
  final Dio _dio;

  static const String _avTransport =
      'urn:schemas-upnp-org:service:AVTransport:1';
  static const String _renderingControl =
      'urn:schemas-upnp-org:service:RenderingControl:1';

  Future<void> setAvTransportUri(String url, {required String metadata}) async {
    await _invoke(device.avTransportUrl, _avTransport, 'SetAVTransportURI', {
      'InstanceID': '0',
      'CurrentURI': url,
      'CurrentURIMetaData': metadata,
    });
  }

  Future<void> play() => _invoke(device.avTransportUrl, _avTransport, 'Play', {
    'InstanceID': '0',
    'Speed': '1',
  });

  Future<void> pause() => _invoke(
    device.avTransportUrl,
    _avTransport,
    'Pause',
    {'InstanceID': '0'},
  );

  Future<void> stop() =>
      _invoke(device.avTransportUrl, _avTransport, 'Stop', {'InstanceID': '0'});

  Future<void> seek(Duration position) => _invoke(
    device.avTransportUrl,
    _avTransport,
    'Seek',
    {'InstanceID': '0', 'Unit': 'REL_TIME', 'Target': hms(position)},
  );

  Future<void> setVolume(int volume) async {
    final control = device.renderingControlUrl;
    if (control == null || control.isEmpty) return;
    await _invoke(control, _renderingControl, 'SetVolume', {
      'InstanceID': '0',
      'Channel': 'Master',
      'DesiredVolume': '$volume',
    });
  }

  Future<String?> transportState() async {
    try {
      final body = await _invoke(
        device.avTransportUrl,
        _avTransport,
        'GetTransportInfo',
        {'InstanceID': '0'},
      );
      final match = RegExp(
        r'<CurrentTransportState>([^<]+)</CurrentTransportState>',
      ).firstMatch(body);
      return match?.group(1);
    } catch (_) {
      return null;
    }
  }

  /// 同时读取进度与传输状态，用于手机端同步显示与自动下一集。
  Future<DlnaPlaybackInfo?> playbackInfo() async {
    try {
      final results = await Future.wait([
        _invoke(device.avTransportUrl, _avTransport, 'GetPositionInfo', {
          'InstanceID': '0',
        }),
        _invoke(device.avTransportUrl, _avTransport, 'GetTransportInfo', {
          'InstanceID': '0',
        }),
      ]);
      final positionXml = results[0];
      final stateXml = results[1];
      return DlnaPlaybackInfo(
        position: parseHms(_tag(positionXml, 'RelTime')) ?? Duration.zero,
        duration: parseHms(_tag(positionXml, 'TrackDuration')) ?? Duration.zero,
        state:
            _tag(stateXml, 'CurrentTransportState') ??
            _tag(positionXml, 'CurrentTransportState') ??
            'UNKNOWN',
      );
    } catch (_) {
      return null;
    }
  }

  static String? _tag(String xml, String name) =>
      RegExp('<$name>([^<]*)</$name>').firstMatch(xml)?.group(1);

  /// 解析 UPnP 的 `HH:MM:SS` 时间（部分设备会带毫秒）。
  static Duration? parseHms(String? value) {
    if (value == null) return null;
    final parts = value.trim().split(':');
    if (parts.length != 3) return null;
    final hours = int.tryParse(parts[0]);
    final minutes = int.tryParse(parts[1]);
    final seconds = int.tryParse(parts[2].split('.').first);
    if (hours == null || minutes == null || seconds == null) return null;
    return Duration(hours: hours, minutes: minutes, seconds: seconds);
  }

  Future<String> _invoke(
    String? controlUrl,
    String serviceType,
    String action,
    Map<String, String> args,
  ) async {
    if (controlUrl == null || controlUrl.isEmpty) {
      throw const DlnaException('该设备不支持投屏控制（缺少 AVTransport）');
    }
    final response = await _dio.post<String>(
      controlUrl,
      data: buildEnvelope(serviceType, action, args),
      options: Options(
        responseType: ResponseType.plain,
        headers: {'SOAPACTION': '"$serviceType#$action"'},
        validateStatus: (status) => status != null && status < 500,
      ),
    );
    final body = response.data ?? '';
    if ((response.statusCode ?? 0) != 200) {
      throw DlnaException('设备返回 HTTP ${response.statusCode}');
    }
    if (body.contains('<s:Fault>') || body.contains('<UPnPError')) {
      final description = RegExp(
        r'<errorDescription>([^<]*)</errorDescription>',
      ).firstMatch(body)?.group(1);
      throw DlnaException(
        description?.isNotEmpty == true ? description! : '设备拒绝了这次操作',
      );
    }
    return body;
  }

  /// SOAP 1.1 信封。
  static String buildEnvelope(
    String serviceType,
    String action,
    Map<String, String> args,
  ) {
    final inner = args.entries
        .map(
          (entry) => '<${entry.key}>${escapeXml(entry.value)}</${entry.key}>',
        )
        .join();
    return '<?xml version="1.0" encoding="utf-8"?>'
        '<s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/" '
        's:encodingStyle="http://schemas.xmlsoap.org/soap/encoding/">'
        '<s:Body><u:$action xmlns:u="$serviceType">$inner</u:$action></s:Body>'
        '</s:Envelope>';
  }

  /// DIDL-Lite 元数据，告诉设备标题 / 歌手 / 封面与资源类型。
  static String buildMetadata({
    required String id,
    required String title,
    String? artist,
    String? album,
    String? coverUrl,
    required String resourceUrl,
    required String mimeType,
  }) {
    final buffer = StringBuffer()
      ..write(
        '<DIDL-Lite xmlns="urn:schemas-upnp-org:metadata-1-0/DIDL-Lite/" '
        'xmlns:dc="http://purl.org/dc/elements/1.1/" '
        'xmlns:upnp="urn:schemas-upnp-org:metadata-1-0/upnp/">',
      )
      ..write('<item id="${escapeXml(id)}" parentID="0" restricted="1">')
      ..write('<dc:title>${escapeXml(title)}</dc:title>');
    if ((artist ?? '').trim().isNotEmpty) {
      buffer
        ..write('<dc:creator>${escapeXml(artist!)}</dc:creator>')
        ..write('<upnp:artist>${escapeXml(artist)}</upnp:artist>');
    }
    if ((album ?? '').trim().isNotEmpty) {
      buffer.write('<upnp:album>${escapeXml(album!)}</upnp:album>');
    }
    if ((coverUrl ?? '').isNotEmpty) {
      buffer.write(
        '<upnp:albumArtURI>${escapeXml(coverUrl!)}</upnp:albumArtURI>',
      );
    }
    buffer
      ..write('<upnp:class>object.item.audioItem.musicTrack</upnp:class>')
      ..write(
        '<res protocolInfo="http-get:*:${escapeXml(mimeType)}:*">'
        '${escapeXml(resourceUrl)}</res>',
      )
      ..write('</item></DIDL-Lite>');
    return buffer.toString();
  }

  static String hms(Duration position) {
    final hours = position.inHours;
    final minutes = position.inMinutes.remainder(60);
    final seconds = position.inSeconds.remainder(60);
    return '${hours.toString().padLeft(2, '0')}:'
        '${minutes.toString().padLeft(2, '0')}:'
        '${seconds.toString().padLeft(2, '0')}';
  }

  static String escapeXml(String value) => value
      .replaceAll('&', '&amp;')
      .replaceAll('<', '&lt;')
      .replaceAll('>', '&gt;')
      .replaceAll('"', '&quot;')
      .replaceAll("'", '&apos;');
}
