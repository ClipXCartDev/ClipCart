// Colouring one word of a title recoloured the whole title. Words now carry
// their own colour as runs over the text, and those runs have to stay on the
// same words while the text around them is typed, deleted and replaced.

import 'package:clipcart/models/editor_state.dart';
import 'package:clipcart/models/video_geometry.dart';
import 'package:clipcart/widgets/designed_clip.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

const orange = 0xFFFF7A00;
const white = 0xFFFFFFFF;

SubtitleSegment _seg(String text) => SubtitleSegment(text: text, start: 0, end: 3);

void main() {
  group('colouring a selection', () {
    test('colours only the selected word', () {
      final s = _seg('Bello hsjak fnsjs')..colorRange(6, 11, orange);
      expect(s.runs, [const ColorRun(6, 11, orange)]);
      expect(s.colorAt(0), white);
      expect(s.colorAt(6), orange);
      expect(s.colorAt(11), white);
    });

    test('the layer colour clears a range back', () {
      final s = _seg('Bello hsjak fnsjs')
        ..colorRange(6, 11, orange)
        ..colorRange(6, 11, white);
      expect(s.runs, isEmpty);
    });

    test('a new colour over part of a run splits it', () {
      final s = _seg('abcdefghij')
        ..colorRange(0, 10, orange)
        ..colorRange(3, 5, 0xFF3B9EFF);
      expect(s.runs, [
        const ColorRun(0, 3, orange),
        const ColorRun(3, 5, 0xFF3B9EFF),
        const ColorRun(5, 10, orange),
      ]);
    });

    test('touching runs of one colour merge', () {
      final s = _seg('abcdefghij')
        ..colorRange(0, 3, orange)
        ..colorRange(3, 6, orange);
      expect(s.runs, [const ColorRun(0, 6, orange)]);
    });
  });

  group('typing keeps colours on their words', () {
    SubtitleSegment coloured() => _seg('Bello hsjak fnsjs')..colorRange(6, 11, orange);

    test('typing before the word moves the colour with it', () {
      final s = coloured()..setText('Hey Bello hsjak fnsjs');
      expect(s.text.substring(s.runs.single.start, s.runs.single.end), 'hsjak');
    });

    test('typing after the word leaves the new letters plain', () {
      final s = coloured()..setText('Bello hsjakX fnsjs');
      expect(s.runs, [const ColorRun(6, 11, orange)]);
    });

    test('typing inside the word grows the colour', () {
      final s = coloured()..setText('Bello hsXjak fnsjs');
      expect(s.text.substring(s.runs.single.start, s.runs.single.end), 'hsXjak');
    });

    test('deleting the word drops its colour', () {
      final s = coloured()..setText('Bello  fnsjs');
      expect(s.runs, isEmpty);
    });

    test('colours survive a save and load', () {
      final s = coloured();
      final back = SubtitleSegment.fromJson(s.toJson());
      expect(back.runs, s.runs);
      // and a duplicate is its own copy
      final dup = s.copy()..colorRange(0, 5, orange);
      expect(s.runs, [const ColorRun(6, 11, orange)]);
      expect(dup.runs.length, 2);
    });

    test('a layer with no colours saves no colour key', () {
      expect(_seg('plain').toJson().containsKey('rs'), isFalse);
    });
  });

  group('the span the preview and export draw', () {
    test('splits the text at the coloured word', () {
      final s = _seg('Bello hsjak fnsjs')..colorRange(6, 11, orange);
      final span = s.richSpan(const TextStyle(color: Colors.white));
      final kids = span.children!.cast<TextSpan>();
      expect(kids.map((k) => k.text), ['Bello ', 'hsjak', ' fnsjs']);
      expect(kids[1].style!.color, const Color(orange));
      expect(span.toPlainText(), 'Bello hsjak fnsjs');
    });

    test('a run saved past the end of the text cannot break drawing', () {
      final s = _seg('short')..runs = [const ColorRun(2, 40, orange), const ColorRun(-3, 1, orange)];
      expect(s.richSpan(const TextStyle()).toPlainText(), 'short');
    });
  });

  group('keeping a layer on the frame', () {
    test('a centred layer stays where it is', () {
      expect(keepInside(540, 200, 1080), 540);
    });

    test('a layer pushed past the edge sits against it', () {
      // the client's logo text, its centre at 95% of the width
      expect(keepInside(0.95 * 1080, 270, 1080), 1080 - 135);
      expect(keepInside(10, 270, 1080), 135);
    });

    test('a layer wider than the frame is centred', () {
      expect(keepInside(100, 1200, 1080), 540);
    });
  });

  group('reading a clip\'s design for the player', () {
    test('the client\'s upload: title, logo text and captions', () {
      final d = ClipDesign.from({
        'authoredShort': 1080.0,
        'aspect': 1,
        'subs': [
          {'t': 'why you laughing', 's': 0.0, 'e': 10.1, 'c': white, 'fs': 52.0, 'dx': 0.5, 'dy': 0.17, 'k': 'text'},
          {'t': '@clipscart', 's': 0.0, 'e': 10.1, 'c': white, 'fs': 42.0, 'dx': 0.95, 'dy': 0.28, 'k': 'handle'},
        ],
      });
      expect(d, isNotNull);
      expect(d!.project.subtitles.length, 2);
      expect(d.authoredShort, 1080);
      // 9:16 on a 720x1280 preview is the whole frame
      expect(d.frameFor(const Size(720, 1280)), const Size(720, 1280));
    });

    test('a clip with nothing to draw is shown as it is', () {
      expect(ClipDesign.from(null), isNull);
      expect(ClipDesign.from({'subs': []}), isNull);
      expect(ClipDesign.from({'subs': [
        {'t': '  ', 's': 0.0, 'e': 3.0, 'c': white, 'fs': 44.0, 'dx': 0.5, 'dy': 0.8},
      ]}), isNull);
    });

    test('an image logo alone is enough', () {
      expect(ClipDesign.from({'subs': [], 'logoUrl': 'https://x/y.png'}), isNotNull);
    });

    test('a square crop of a vertical clip is the square in the middle', () {
      final d = ClipDesign.from({
        'aspect': 2, // 1:1
        'subs': [{'t': 'hi', 's': 0.0, 'e': 3.0, 'c': white, 'fs': 44.0, 'dx': 0.5, 'dy': 0.5}],
      })!;
      expect(d.frameFor(const Size(720, 1280)), const Size(720, 720));
    });
  });

  group('the frame text is measured against', () {
    test('a landscape clip set to 9:16 Fit is the padded 9:16 box, not the crop', () {
      // the client's comparison with another editor: captions there sat small
      // under the picture; here they covered it, measured against a frame
      // half the real one's width
      final f = VideoGeometry.frameIn(1280, 720, 9 / 16, true);
      expect(f.w, 1280);
      expect(f.h, closeTo(2275.6, 0.1));
    });

    test('the same clip set to 9:16 Fill is the crop', () {
      final f = VideoGeometry.frameIn(1280, 720, 9 / 16, false);
      expect(f.h, 720);
      expect(f.w, closeTo(405, 0.1));
    });

    test('no shape chosen is the source itself', () {
      final f = VideoGeometry.frameIn(720, 1280, null, true);
      expect((f.w, f.h), (720.0, 1280.0));
    });

    test('the player lays a Fit design out on the same box', () {
      final d = ClipDesign.from({
        'aspect': 1, 'videoFitContain': true,
        'subs': [{'t': 'hi', 's': 0.0, 'e': 3.0, 'c': white, 'fs': 44.0, 'dx': 0.5, 'dy': 0.82}],
      })!;
      final f = d.frameFor(const Size(720, 720));
      expect(f.width, 720);
      expect(f.height, closeTo(1280, 0.1));
    });
  });

  group('font size in frame units (client: pixels = size x frame height / ref height)', () {
    test('a size is the same share of any frame', () {
      // 64 units on a 1920 frame is 64 px; on a 1280 frame it is 42.7 px
      expect(64 * 1920 / kRefFrameHeight, 64);
      expect(64 * 1280 / kRefFrameHeight, closeTo(42.67, 0.01));
    });

    test('an old clip keeps its look when read into frame units', () {
      // set on a 1080-short file as 44 px; opened on a 720x1280 preview
      final p = EditorProject(baseClipPath: '', defaultFontPath: '', authoredShort: 720)
        ..restore({'subs': [{'t': 'hi', 's': 0.0, 'e': 3.0, 'c': white, 'fs': 44.0, 'dx': 0.5, 'dy': 0.5, 'sw': 3.0}]});
      expect(p.textUnits, 0);
      p.ensureFrameUnits(720, 1280, setOnShort: 1080);
      // 44 px of a 1080 file = 29.3 px of this 720 file = 29.3/1280 of the frame
      expect(p.subtitles.single.fontSize, closeTo(44 * (720 / 1080) * 1920 / 1280, 0.01));
      expect(p.subtitles.single.strokeWidth, closeTo(3 * (720 / 1080) * 1920 / 1280, 0.01));
      expect(p.textUnits, 1);
      // and only once
      p.ensureFrameUnits(720, 1280, setOnShort: 1080);
      expect(p.subtitles.single.fontSize, closeTo(44 * (720 / 1080) * 1920 / 1280, 0.01));
    });

    test('a project saved in frame units says so and is left alone', () {
      final p = EditorProject(baseClipPath: '', defaultFontPath: '');
      expect(p.snapshot()['tu'], 1);
      final q = EditorProject(baseClipPath: '', defaultFontPath: '')..restore(p.snapshot());
      expect(q.textUnits, 1);
    });
  });

  group('styling several captions together', () {
    test('a change on the lead lands on the others, and nothing else does', () {
      final other = SubtitleSegment(text: 'other', start: 5, end: 6, fontSize: 64, color: 0xFFFF0000);
      other.adoptStyle({'sc': 0.5, 'ln': 2});
      expect(other.scale, 0.5);
      expect(other.line, 2);
      // its own words, timing and colour stay
      expect((other.text, other.start, other.color), ('other', 5.0, 0xFFFF0000));
    });
  });

  group('moving a Fit video', () {
    test('a landscape clip in 9:16 Fit can travel up and down its bands at full size', () {
      final l = VideoGeometry.panLimits(scale: 1.0, aspect: 9 / 16, fit: true, sourceAspect: 16 / 9);
      expect(l.x, 0);
      // the picture fills 9/16 / 16/9 = 0.316 of the height: 0.342 each way
      expect(l.y, closeTo((1 - (9 / 16) / (16 / 9)) / 2, 1e-9));
    });

    test('the export pads the picture into the box where it was moved to', () {
      final g = VideoGeometry.resolve(aspectRatio: 9 / 16, scale: 1, dx: 0, dy: 0.2, fitContain: true,
          bgColor: 0xFF000000, sourceAspect: 16 / 9);
      expect(g.panY, 0.2);
      final chain = g.filterChain();
      expect(chain, contains("y='clip((oh-ih)/2+oh*0.2000"));
      expect(chain, isNot(contains('crop=')));
    });

    test('without the source shape the old limit holds', () {
      final g = VideoGeometry.resolve(aspectRatio: 9 / 16, scale: 1, dx: 0, dy: 0.2, fitContain: true, bgColor: 0xFF000000);
      expect(g.panY, 0);
    });
  });
}
