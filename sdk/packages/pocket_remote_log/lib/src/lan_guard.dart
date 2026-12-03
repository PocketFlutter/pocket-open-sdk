import 'dart:io';

/// Returns true if [rawHost] resolves syntactically to a private LAN,
/// loopback, link-local, `localhost`, or `.local` hostname.
bool isPrivateLanHost(String rawHost) {
  var host = rawHost.trim().toLowerCase();
  if (host.isEmpty) return false;
  if (host.startsWith('[') && host.endsWith(']')) {
    host = host.substring(1, host.length - 1);
  }
  final zoneIdx = host.indexOf('%');
  if (zoneIdx >= 0) {
    host = host.substring(0, zoneIdx);
  }
  if (host.isEmpty) return false;
  if (host == 'localhost' || host.endsWith('.local')) {
    return true;
  }

  final addr = InternetAddress.tryParse(host);
  if (addr == null) return false;

  if (addr.type == InternetAddressType.IPv4) {
    return _isPrivateIpv4(addr.rawAddress);
  }
  if (addr.type == InternetAddressType.IPv6) {
    return _isPrivateIpv6(addr.rawAddress);
  }
  return false;
}

bool _isPrivateIpv4(List<int> octets) {
  if (octets.length != 4) return false;
  final a = octets[0];
  final b = octets[1];
  if (a == 127) return true; // 127.0.0.0/8 loopback
  if (a == 10) return true; // 10.0.0.0/8 private
  if (a == 172 && b >= 16 && b <= 31) return true; // 172.16.0.0/12 private
  if (a == 192 && b == 168) return true; // 192.168.0.0/16 private
  if (a == 169 && b == 254) return true; // 169.254.0.0/16 link-local
  return false;
}

bool _isPrivateIpv6(List<int> bytes) {
  if (bytes.length != 16) return false;
  // ::1 loopback
  var isLoopback = true;
  for (var i = 0; i < 15; i += 1) {
    if (bytes[i] != 0) {
      isLoopback = false;
      break;
    }
  }
  if (isLoopback && bytes[15] == 1) return true;

  // fc00::/7 unique local addresses
  if ((bytes[0] & 0xfe) == 0xfc) return true;

  // fe80::/10 link-local unicast
  if (bytes[0] == 0xfe && (bytes[1] & 0xc0) == 0x80) return true;

  // ::ffff:a.b.c.d IPv4-mapped IPv6 addresses
  var isMappedIpv4 = true;
  for (var i = 0; i < 10; i += 1) {
    if (bytes[i] != 0) {
      isMappedIpv4 = false;
      break;
    }
  }
  if (isMappedIpv4 && bytes[10] == 0xff && bytes[11] == 0xff) {
    return _isPrivateIpv4(bytes.sublist(12, 16));
  }
  return false;
}

/// Validates whether [uri] is permitted for remote log delivery.
bool isAllowedRemoteLogEndpoint(
  Uri uri, {
  required bool allowPrivateLanOnly,
  required Set<String> allowedHosts,
}) {
  final scheme = uri.scheme.toLowerCase();
  if (scheme != 'http' && scheme != 'https') return false;
  if (uri.host.isEmpty || uri.userInfo.isNotEmpty) return false;
  final host = uri.host.toLowerCase();
  if (allowPrivateLanOnly && !isPrivateLanHost(host)) {
    return false;
  }
  if (scheme == 'http' && allowedHosts.isNotEmpty) {
    final normalized = <String>{
      for (final item in allowedHosts)
        if (item.trim().isNotEmpty) item.trim().toLowerCase(),
    };
    if (normalized.isNotEmpty && !normalized.contains(host)) {
      return false;
    }
  }
  return true;
}
