import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// One system's cartridge (or disc) for the Shelf view, from D-Slot's own
/// shells (github.com/Dmussi/d-slot, GPL-3.0): its size in shell units and
/// where its label sits on it. `assets/carts/` holds three layers per shell:
/// `<key>.png` the blank cart, `<key>_mask.png` the label window's shape
/// (the label's box, white where art shows) and `<key>_frame.png` the
/// plastic laid back over the label's edges.
class CartShell {
  const CartShell(this.key, this.width, this.height, this.label);

  final String key;
  final double width;
  final double height;
  final Rect label;

  double get aspectRatio => width / height;

  String get blankAsset => 'assets/carts/$key.png';
  String get maskAsset => 'assets/carts/${key}_mask.png';
  String get frameAsset => 'assets/carts/${key}_frame.png';

  static const Map<String, CartShell> _shells = {
    'gba': CartShell('gba', 360, 212, Rect.fromLTWH(48, 50, 264, 136)),
    'gb': CartShell('gb', 312, 337, Rect.fromLTWH(46, 98, 220, 195)),
    'gbc': CartShell('gbc', 312, 337, Rect.fromLTWH(46, 98, 220, 195)),
    'nes': CartShell('nes', 312, 352, Rect.fromLTWH(126, 0, 145, 239)),
    'snes': CartShell('snes', 312, 215, Rect.fromLTWH(22, 11, 269, 92)),
    'md': CartShell('md', 312, 210, Rect.fromLTWH(48, 0, 216, 179)),
    'sms': CartShell('sms', 312, 200, Rect.fromLTWH(8, 4, 296, 42)),
    'gg': CartShell('gg', 312, 316, Rect.fromLTWH(28, 58, 256, 185)),
    'ngp': CartShell('ngp', 312, 280, Rect.fromLTWH(31, 66, 252, 138)),
    'ws': CartShell('ws', 312, 188, Rect.fromLTWH(10, 26, 293, 108)),
    'lynx': CartShell('lynx', 312, 326, Rect.fromLTWH(5, 69, 302, 211)),
    'pokemini': CartShell(
      'pokemini',
      312,
      300,
      Rect.fromLTWH(19, 107, 274, 149),
    ),
    'pico8': CartShell('pico8', 312, 400, Rect.fromLTWH(36, 66, 240, 296)),
    'neogeo': CartShell('neogeo', 312, 226, Rect.fromLTWH(84, 1, 145, 97)),
    'pce': CartShell('pce', 312, 494, Rect.fromLTWH(14, 54, 284, 243)),
    'nds': CartShell('nds', 312, 294, Rect.fromLTWH(31, 22, 248, 230)),
    'n3ds': CartShell('n3ds', 312, 294, Rect.fromLTWH(26, 25, 242, 236)),
    'psx': CartShell('psx', 312, 312, Rect.fromLTWH(0, 0, 312, 312)),
    'n64': CartShell('n64', 312, 206, Rect.fromLTWH(75, 21, 162, 170)),
    'psp': CartShell('psp', 312, 300, Rect.fromLTWH(21, 16, 272, 269)),
    'dc': CartShell('dc', 312, 312, Rect.fromLTWH(0, 0, 312, 312)),
    'gc': CartShell('gc', 312, 312, Rect.fromLTWH(0, 0, 312, 312)),
    'switch': CartShell('switch', 312, 394, Rect.fromLTWH(22, 30, 268, 309)),
    'ps2': CartShell('ps2', 312, 312, Rect.fromLTWH(0, 0, 312, 312)),
    'wii': CartShell('wii', 312, 312, Rect.fromLTWH(0, 0, 312, 312)),
  };

  /// NeoStation's system folders and the shell each is drawn with.
  static const Map<String, String> _systems = {
    'gba': 'gba',
    'gba-hacks': 'gba',
    'gb': 'gb',
    'gb-hacks': 'gb',
    'gbc': 'gbc',
    'gbc-hacks': 'gbc',
    'nes': 'nes',
    'nes-hacks': 'nes',
    'fc': 'nes',
    'fds': 'nes',
    'snes': 'snes',
    'snes-hacks': 'snes',
    'sfc': 'snes',
    'sfc-hacks': 'snes',
    'satellaview': 'snes',
    'md': 'md',
    'md-hacks': 'md',
    'genesis': 'md',
    'genesis-hacks': 'md',
    '32x': 'md',
    'sms': 'sms',
    'mark3': 'sms',
    'sg1k': 'sms',
    'gg': 'gg',
    'gg-hacks': 'gg',
    'ngp': 'ngp',
    'ngpc': 'ngp',
    'ws': 'ws',
    'wsc': 'ws',
    'lynx': 'lynx',
    'mini': 'pokemini',
    'pico8': 'pico8',
    'neogeo': 'neogeo',
    'pce': 'pce',
    'tg16': 'pce',
    'ds': 'nds',
    '3ds': 'n3ds',
    'n64': 'n64',
    'psp': 'psp',
    'pspminis': 'psp',
    'ps1': 'psx',
    'pccd': 'psx',
    'tgcd': 'psx',
    'scd': 'psx',
    'mcd': 'psx',
    'sat': 'psx',
    'ngcd': 'psx',
    '3do': 'psx',
    'cdi': 'psx',
    'dc': 'dc',
    'naomi': 'dc',
    'naomigd': 'dc',
    'gc': 'gc',
    'switch': 'switch',
    'ps2': 'ps2',
    'wii': 'wii',
    'wiiu': 'wii',
  };

  /// The shell for a system folder, or null for systems with no cart
  /// (arcade, computers, ports), which keep their box card.
  static CartShell? forSystem(String? folderName) {
    final key = _systems[(folderName ?? '').toLowerCase()];
    return key == null ? null : _shells[key];
  }

  static final Map<String, Future<ui.Image>> _masks = {};

  /// The label window's shape, decoded once per shell.
  Future<ui.Image> mask() => _masks.putIfAbsent(maskAsset, () async {
    final data = await rootBundle.load(maskAsset);
    final codec = await ui.instantiateImageCodec(data.buffer.asUint8List());
    final frame = await codec.getNextFrame();
    return frame.image;
  });
}

/// A game drawn as its system's cartridge: the box art on the label,
/// clipped to the label window, under the shell's plastic. Without art the
/// blank cart carries the game's title on its label.
class CartCard extends StatefulWidget {
  const CartCard({
    super.key,
    required this.shell,
    required this.title,
    this.artPath,
    this.selected = false,
    this.cacheWidth,
  });

  final CartShell shell;
  final String title;

  /// The box art's file, or null when the game has none.
  final String? artPath;
  final bool selected;
  final int? cacheWidth;

  @override
  State<CartCard> createState() => _CartCardState();
}

class _CartCardState extends State<CartCard> {
  ui.Image? _mask;

  @override
  void initState() {
    super.initState();
    _loadMask();
  }

  @override
  void didUpdateWidget(CartCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.shell.key != widget.shell.key) {
      _mask = null;
      _loadMask();
    }
  }

  void _loadMask() {
    final shell = widget.shell;
    unawaited(
      shell.mask().then((image) {
        if (mounted && widget.shell.key == shell.key) {
          setState(() => _mask = image);
        }
      }),
    );
  }

  @override
  Widget build(BuildContext context) {
    final shell = widget.shell;
    final art = widget.artPath;
    final hasArt = art != null && art.isNotEmpty;
    return Center(
      child: AspectRatio(
        aspectRatio: shell.aspectRatio,
        child: LayoutBuilder(
          builder: (context, constraints) {
            final scale = constraints.maxWidth / shell.width;
            final label = Rect.fromLTWH(
              shell.label.left * scale,
              shell.label.top * scale,
              shell.label.width * scale,
              shell.label.height * scale,
            );
            return Stack(
              clipBehavior: Clip.none,
              children: [
                Positioned.fill(
                  child: Image.asset(
                    shell.blankAsset,
                    fit: BoxFit.fill,
                    filterQuality: FilterQuality.medium,
                  ),
                ),
                if (hasArt && _mask != null)
                  Positioned.fromRect(
                    rect: label,
                    child: _MaskedArt(
                      mask: _mask!,
                      child: Image.file(
                        File(art),
                        key: ValueKey(art),
                        fit: BoxFit.cover,
                        alignment: const Alignment(0, -0.25),
                        cacheWidth: widget.cacheWidth,
                        filterQuality: FilterQuality.medium,
                        errorBuilder: (context, error, stack) =>
                            const SizedBox.shrink(),
                      ),
                    ),
                  ),
                if (hasArt && _mask != null)
                  Positioned.fill(
                    child: Image.asset(
                      shell.frameAsset,
                      fit: BoxFit.fill,
                      filterQuality: FilterQuality.medium,
                    ),
                  ),
                if (!hasArt)
                  Positioned.fromRect(
                    rect: label.deflate(label.shortestSide * 0.08),
                    child: Center(
                      child: Text(
                        widget.title,
                        textAlign: TextAlign.center,
                        maxLines: 4,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: Colors.white.withValues(alpha: 0.92),
                          fontWeight: FontWeight.w700,
                          fontSize: (label.shortestSide * 0.14).clamp(
                            8.0,
                            28.0,
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            );
          },
        ),
      ),
    );
  }
}

/// Its child shown only where [mask] is white (the label window's shape).
class _MaskedArt extends StatelessWidget {
  const _MaskedArt({required this.mask, required this.child});

  final ui.Image mask;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return ShaderMask(
      blendMode: BlendMode.dstIn,
      shaderCallback: (bounds) {
        final matrix = Matrix4.diagonal3Values(
          bounds.width / mask.width,
          bounds.height / mask.height,
          1,
        );
        return ui.ImageShader(
          mask,
          ui.TileMode.clamp,
          ui.TileMode.clamp,
          matrix.storage,
        );
      },
      child: child,
    );
  }
}
