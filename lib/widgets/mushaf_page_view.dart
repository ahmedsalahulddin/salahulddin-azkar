import 'dart:io';
import 'package:flutter/material.dart';
import '../services/mushaf_image_service.dart';
import '../data/ayah_boxes.dart';

/// The printed page with an ayah-selection layer over it.
///
/// The published images are a fixed width but vary in height, so rather than
/// assuming a size this reads the intrinsic dimensions off the decoded image
/// and derives the drawn rectangle from them. Tap points are mapped back into
/// that space before hit testing, which keeps selection accurate at any screen
/// size and at any zoom level.
class MushafPageImage extends StatefulWidget {
  /// The downloaded page. Null on the web, where [url] is shown instead.
  final File? file;
  final String? url;
  final List<AyahBoxes> boxes;
  final AyahBoxes? selected;
  final ValueChanged<AyahBoxes?> onAyahTapped;

  /// Called when the tap misses every ayah, e.g. a margin or the border.
  final VoidCallback onBackgroundTapped;

  /// Where the page actually landed inside the box it was given. Published
  /// heights vary from page to page, so the only way to draw a border that
  /// hugs the text is to be told where the text ended up.
  final ValueChanged<Rect>? onDrawn;

  /// The hizb marks that fall on this page: what to write, whether it opens a
  /// hizb, and the box of the ayah it belongs beside. The printed Mushaf sets
  /// these down its margin; these images carry the text block alone, with the
  /// margins cropped away, so the marks have to be drawn back on.
  final List<({String label, bool strong, Rect box})> marks;

  const MushafPageImage({
    super.key,
    this.file,
    this.url,
    required this.boxes,
    required this.selected,
    required this.onAyahTapped,
    required this.onBackgroundTapped,
    this.onDrawn,
    this.marks = const [],
  });

  @override
  State<MushafPageImage> createState() => _MushafPageImageState();
}

class _MushafPageImageState extends State<MushafPageImage> {
  late ImageProvider _provider;
  ImageStreamListener? _listener;
  ImageStream? _stream;
  Size? _intrinsic;

  @override
  void initState() {
    super.initState();
    _load();
  }

  /// On the web the image host allows no cross-origin reads, so the browser
  /// shows it in an image element of its own; its size cannot be read back,
  /// and every page of this set is the same 1024 x 1656.
  void _load() {
    if (widget.file == null) {
      _intrinsic = const Size(
        MushafImageService.imageWidth + 0.0,
        MushafImageService.imageWidth * MushafImageService.imageAspect,
      );
      return;
    }
    _provider = FileImage(widget.file!);
    _resolve();
  }

  @override
  void didUpdateWidget(MushafPageImage old) {
    super.didUpdateWidget(old);
    if (old.file?.path != widget.file?.path || old.url != widget.url) {
      _dropStream();
      _intrinsic = null;
      _load();
    }
  }

  @override
  void dispose() {
    _dropStream();
    super.dispose();
  }

  Rect? _reported;

  void _resolve() {
    _stream = _provider.resolve(const ImageConfiguration());
    _listener = ImageStreamListener((info, _) {
      final size = Size(
        info.image.width.toDouble(),
        info.image.height.toDouble(),
      );
      if (mounted && _intrinsic != size) setState(() => _intrinsic = size);
    });
    _stream!.addListener(_listener!);
  }

  void _dropStream() {
    if (_stream != null && _listener != null) {
      _stream!.removeListener(_listener!);
    }
    _stream = null;
    _listener = null;
  }

  /// Where the image actually lands inside [box] under BoxFit.contain.
  Rect _drawnRect(Size box, Size image) {
    final scale = (box.width / image.width).clamp(
      0.0,
      box.height / image.height,
    );
    final width = image.width * scale;
    final height = image.height * scale;
    return Rect.fromLTWH(
      (box.width - width) / 2,
      (box.height - height) / 2,
      width,
      height,
    );
  }

  void _handleTap(TapUpDetails details, Size box) {
    final image = _intrinsic;
    if (image == null) return;

    final drawn = _drawnRect(box, image);
    final local = details.localPosition;
    if (!drawn.contains(local)) {
      widget.onBackgroundTapped();
      return;
    }

    // Back into source-image pixels, then into the reference space the boxes
    // were recorded in.
    final scale = image.width / drawn.width;
    final inImage = Offset(
      (local.dx - drawn.left) * scale,
      (local.dy - drawn.top) * scale,
    );
    final toReference = AyahBoxService.referenceWidth / image.width;
    final point = inImage * toReference;

    final hit = AyahBoxService.hitTest(widget.boxes, point);
    if (hit == null) {
      widget.onBackgroundTapped();
    } else {
      widget.onAyahTapped(hit);
    }
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final box = Size(constraints.maxWidth, constraints.maxHeight);
        final image = _intrinsic;

        if (image != null && widget.onDrawn != null) {
          final drawn = _drawnRect(box, image);
          if (drawn != _reported) {
            _reported = drawn;
            // After this frame: the listener resizes what encloses us.
            WidgetsBinding.instance.addPostFrameCallback(
              (_) => widget.onDrawn!(drawn),
            );
          }
        }

        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapUp: (d) => _handleTap(d, box),
          child: Stack(
            fit: StackFit.expand,
            children: [
              if (widget.file != null)
                Image(image: _provider, fit: BoxFit.contain)
              else
                // Taps are read by the detector around it, not by the element.
                IgnorePointer(
                  child: Image.network(
                    widget.url!,
                    fit: BoxFit.contain,
                    webHtmlElementStrategy: WebHtmlElementStrategy.prefer,
                  ),
                ),
              if (image != null && widget.selected != null)
                CustomPaint(
                  painter: _HighlightPainter(
                    rects: widget.selected!.rects,
                    drawn: _drawnRect(box, image),
                    referenceWidth: AyahBoxService.referenceWidth,
                    imageWidth: image.width,
                  ),
                ),
              if (image != null && widget.marks.isNotEmpty)
                CustomPaint(
                  painter: _HizbPainter(
                    marks: widget.marks,
                    drawn: _drawnRect(box, image),
                    referenceWidth: AyahBoxService.referenceWidth,
                  ),
                ),
            ],
          ),
        );
      },
    );
  }
}

/// Lays a soft wash over the selected ayah — visible enough to locate it,
/// light enough to read straight through.
class _HighlightPainter extends CustomPainter {
  final List<Rect> rects;
  final Rect drawn;
  final double referenceWidth;
  final double imageWidth;

  const _HighlightPainter({
    required this.rects,
    required this.drawn,
    required this.referenceWidth,
    required this.imageWidth,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final scale = drawn.width / referenceWidth;
    final fill = Paint()..color = const Color(0x33C9A227);
    final edge = Paint()
      ..color = const Color(0x66B8860B)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.2;

    for (final r in rects) {
      final mapped = Rect.fromLTRB(
        drawn.left + r.left * scale,
        drawn.top + r.top * scale,
        drawn.left + r.right * scale,
        drawn.top + r.bottom * scale,
      ).inflate(1.5);
      final rounded = RRect.fromRectAndRadius(mapped, const Radius.circular(3));
      canvas.drawRRect(rounded, fill);
      canvas.drawRRect(rounded, edge);
    }
  }

  @override
  bool shouldRepaint(_HighlightPainter old) =>
      old.rects != rects || old.drawn != drawn;
}

/// The hizb marks, set in the margin beside the line they open.
///
/// A small ring with the part inside it — the hizb's own opening filled, its
/// quarters left open — which is how the printed page distinguishes them at a
/// glance without reading the number.
class _HizbPainter extends CustomPainter {
  final List<({String label, bool strong, Rect box})> marks;
  final Rect drawn;
  final double referenceWidth;

  const _HizbPainter({
    required this.marks,
    required this.drawn,
    required this.referenceWidth,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final scale = drawn.width / referenceWidth;
    // Sized to the page rather than fixed, so it holds on a small phone and
    // on a tablet alike.
    final radius = (10 * scale).clamp(7.0, 16.0);

    for (final mark in marks) {
      // Beside the line, at the page's right edge — where the Mushaf sets it.
      final y = drawn.top + (mark.box.top + mark.box.height / 2) * scale;
      final centre = Offset(drawn.right - radius - 2, y);

      canvas.drawCircle(
        centre,
        radius,
        Paint()
          ..color = mark.strong
              ? const Color(0xE6B8860B)
              : const Color(0x00000000)
          ..style = PaintingStyle.fill,
      );
      canvas.drawCircle(
        centre,
        radius,
        Paint()
          ..color = const Color(0xCCB8860B)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.3,
      );

      final text = TextPainter(
        text: TextSpan(
          text: mark.label,
          style: TextStyle(
            color: mark.strong
                ? const Color(0xFFFFF8E7)
                : const Color(0xFFB8860B),
            fontSize: radius * (mark.label.length > 2 ? 0.72 : 1.0),
            fontWeight: FontWeight.bold,
          ),
        ),
        textDirection: TextDirection.rtl,
      )..layout();
      text.paint(canvas, centre - Offset(text.width / 2, text.height / 2));
    }
  }

  @override
  bool shouldRepaint(_HizbPainter old) =>
      old.drawn != drawn || old.marks.length != marks.length;
}
