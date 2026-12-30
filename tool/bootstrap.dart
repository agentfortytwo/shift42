/// One-time bootstrap after cloning: regenerates the binary files that are
/// not committed to this repository.
///
/// - android/gradle/wrapper/gradle-wrapper.jar (decoded from the committed
///   base64 copy in tool/gradle-wrapper.jar.b64)
/// - App icon PNGs for Android and iOS (drawn here: dark background with
///   orange up/down chevrons)
/// - iOS launch image PNGs (1x1 dark)
///
/// Run from the repository root:  dart run tool/bootstrap.dart
library;

import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

void main() {
  final root = Directory.current.path;
  _restoreGradleWrapper(root);
  _generateAndroidIcons(root);
  _generateIosIcons(root);
  _generateLaunchImages(root);
  stdout.writeln('Bootstrap done.');
}

void _restoreGradleWrapper(String root) {
  final b64 = File('$root/tool/gradle-wrapper.jar.b64').readAsStringSync();
  final bytes = base64Decode(b64.replaceAll(RegExp(r'\s'), ''));
  final target = File('$root/android/gradle/wrapper/gradle-wrapper.jar');
  target.parent.createSync(recursive: true);
  target.writeAsBytesSync(bytes);
  stdout.writeln('Wrote ${target.path} (${bytes.length} bytes)');
}

void _generateAndroidIcons(String root) {
  const sizes = {
    'mipmap-mdpi': 48,
    'mipmap-hdpi': 72,
    'mipmap-xhdpi': 96,
    'mipmap-xxhdpi': 144,
    'mipmap-xxxhdpi': 192,
  };
  sizes.forEach((folder, size) {
    final file = File('$root/android/app/src/main/res/$folder/ic_launcher.png');
    file.parent.createSync(recursive: true);
    file.writeAsBytesSync(_iconPng(size));
    stdout.writeln('Wrote ${file.path} (${size}x$size)');
  });
}

void _generateIosIcons(String root) {
  final iconSet = '$root/ios/Runner/Assets.xcassets/AppIcon.appiconset';
  final contents = jsonDecode(
    File('$iconSet/Contents.json').readAsStringSync(),
  ) as Map<String, dynamic>;
  for (final image in contents['images'] as List<dynamic>) {
    final entry = image as Map<String, dynamic>;
    final filename = entry['filename'] as String?;
    if (filename == null) continue;
    final sizePoints = double.parse((entry['size'] as String).split('x').first);
    final scale = double.parse((entry['scale'] as String).replaceAll('x', ''));
    final pixels = (sizePoints * scale).round();
    final file = File('$iconSet/$filename');
    file.writeAsBytesSync(_iconPng(pixels));
    stdout.writeln('Wrote ${file.path} (${pixels}x$pixels)');
  }
}

void _generateLaunchImages(String root) {
  final dir = '$root/ios/Runner/Assets.xcassets/LaunchImage.imageset';
  for (final name in [
    'LaunchImage.png',
    'LaunchImage@2x.png',
    'LaunchImage@3x.png',
  ]) {
    final file = File('$dir/$name');
    file.writeAsBytesSync(_solidPng(1, 0x0B, 0x0E, 0x13));
    stdout.writeln('Wrote ${file.path} (1x1)');
  }
}

// ------------------------------------------------------------------- drawing

/// Dark rounded-square look (full-bleed; the OS masks corners) with two
/// orange chevrons: up on top, down below — shift up, shift down.
Uint8List _iconPng(int size) {
  const bg = [0x0B, 0x0E, 0x13];
  const orange = [0xFF, 0x7A, 0x1A];
  const pale = [0xFF, 0xB3, 0x7A];
  // Chevron polylines in normalized coordinates (y grows downward).
  const upChevron = [
    [0.27, 0.44],
    [0.50, 0.23],
    [0.73, 0.44],
  ];
  const downChevron = [
    [0.27, 0.56],
    [0.50, 0.77],
    [0.73, 0.56],
  ];
  const halfThickness = 0.045;

  final rgb = Uint8List(size * size * 3);
  for (var y = 0; y < size; y++) {
    for (var x = 0; x < size; x++) {
      final nx = (x + 0.5) / size;
      final ny = (y + 0.5) / size;
      var color = bg;
      // Simple anti-aliasing: blend near the chevron edge.
      final dUp = _distanceToPolyline(nx, ny, upChevron);
      final dDown = _distanceToPolyline(nx, ny, downChevron);
      final aa = 1.5 / size;
      if (dUp < halfThickness + aa) {
        color = _blend(bg, orange, _coverage(dUp, halfThickness, aa));
      } else if (dDown < halfThickness + aa) {
        color = _blend(bg, pale, _coverage(dDown, halfThickness, aa));
      }
      final offset = (y * size + x) * 3;
      rgb[offset] = color[0];
      rgb[offset + 1] = color[1];
      rgb[offset + 2] = color[2];
    }
  }
  return _encodePng(size, size, rgb);
}

Uint8List _solidPng(int size, int r, int g, int b) {
  final rgb = Uint8List(size * size * 3);
  for (var i = 0; i < size * size; i++) {
    rgb[i * 3] = r;
    rgb[i * 3 + 1] = g;
    rgb[i * 3 + 2] = b;
  }
  return _encodePng(size, size, rgb);
}

double _coverage(double distance, double halfThickness, double aa) {
  if (distance <= halfThickness - aa) return 1;
  if (distance >= halfThickness + aa) return 0;
  return (halfThickness + aa - distance) / (2 * aa);
}

List<int> _blend(List<int> from, List<int> to, double t) => [
  for (var i = 0; i < 3; i++) (from[i] + (to[i] - from[i]) * t).round(),
];

double _distanceToPolyline(double x, double y, List<List<double>> points) {
  var best = double.infinity;
  for (var i = 0; i + 1 < points.length; i++) {
    best = math.min(best, _distanceToSegment(x, y, points[i], points[i + 1]));
  }
  return best;
}

double _distanceToSegment(double x, double y, List<double> a, List<double> b) {
  final dx = b[0] - a[0];
  final dy = b[1] - a[1];
  final lengthSquared = dx * dx + dy * dy;
  var t = lengthSquared == 0
      ? 0.0
      : ((x - a[0]) * dx + (y - a[1]) * dy) / lengthSquared;
  t = t.clamp(0.0, 1.0);
  final px = a[0] + t * dx - x;
  final py = a[1] + t * dy - y;
  return math.sqrt(px * px + py * py);
}

// -------------------------------------------------------------- PNG encoding

/// Minimal PNG encoder: 8-bit RGB, filter type 0 per scanline, zlib IDAT.
Uint8List _encodePng(int width, int height, Uint8List rgb) {
  final raw = BytesBuilder();
  for (var y = 0; y < height; y++) {
    raw.addByte(0); // filter: none
    raw.add(Uint8List.sublistView(rgb, y * width * 3, (y + 1) * width * 3));
  }
  final ihdr = BytesBuilder()
    ..add(_uint32(width))
    ..add(_uint32(height))
    ..add([
      8,
      2,
      0,
      0,
      0,
    ]); // bit depth, color type RGB, deflate, filter, no interlace
  final png = BytesBuilder()
    ..add([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
    ..add(_chunk('IHDR', ihdr.toBytes()))
    ..add(_chunk('IDAT', ZLibEncoder().convert(raw.toBytes())))
    ..add(_chunk('IEND', const []));
  return png.toBytes();
}

Uint8List _chunk(String type, List<int> data) {
  final typeBytes = ascii.encode(type);
  final builder = BytesBuilder()
    ..add(_uint32(data.length))
    ..add(typeBytes)
    ..add(data)
    ..add(_uint32(_crc32([...typeBytes, ...data])));
  return builder.toBytes();
}

List<int> _uint32(int value) => [
  (value >> 24) & 0xFF,
  (value >> 16) & 0xFF,
  (value >> 8) & 0xFF,
  value & 0xFF,
];

final List<int> _crcTable = _buildCrcTable();

List<int> _buildCrcTable() {
  final table = List<int>.filled(256, 0);
  for (var n = 0; n < 256; n++) {
    var c = n;
    for (var k = 0; k < 8; k++) {
      c = (c & 1) != 0 ? 0xEDB88320 ^ (c >> 1) : c >> 1;
    }
    table[n] = c;
  }
  return table;
}

int _crc32(List<int> bytes) {
  var crc = 0xFFFFFFFF;
  for (final byte in bytes) {
    crc = _crcTable[(crc ^ byte) & 0xFF] ^ (crc >> 8);
  }
  return (crc ^ 0xFFFFFFFF) & 0xFFFFFFFF;
}
