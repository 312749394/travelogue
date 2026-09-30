import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:travel_diary_app/src/widgets/journal/journal.dart';

void main() {
  group('Journal 组件冒烟测试', () {
    testWidgets('JournalCard 渲染', (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: JournalCard(child: Text('hello')),
          ),
        ),
      );
      expect(find.text('hello'), findsOneWidget);
    });

    testWidgets('PolaroidPhoto 渲染（含 caption 与胶带）', (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: PolaroidPhoto(
              seed: 42,
              image: ColoredBox(color: Colors.red),
              caption: '测试',
            ),
          ),
        ),
      );
      expect(find.text('测试'), findsOneWidget);
      expect(find.byType(WashiTape), findsOneWidget);
    });

    testWidgets('StampDate 渲染', (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(body: StampDate(text: '10月2日')),
        ),
      );
      expect(find.text('10月2日'), findsOneWidget);
    });

    testWidgets('StampLabel 渲染', (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(body: StampLabel(text: '空间')),
        ),
      );
      expect(find.text('空间'), findsOneWidget);
    });

    testWidgets('StampLabel 在 ListView 中不被横向拉满（回归）', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ListView(
              children: const [StampLabel(text: '空间')],
            ),
          ),
        ),
      );
      final stampPaint = find.descendant(
        of: find.byType(StampLabel),
        matching: find.byType(CustomPaint),
      );
      final labelSize = tester.getSize(stampPaint.first);
      final listSize = tester.getSize(find.byType(ListView).first);
      // 印章标签应收紧为内容宽度，远小于列表宽度
      expect(labelSize.width, lessThan(listSize.width * 0.5));
    });

    testWidgets('WavyDivider 渲染', (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(body: WavyDivider()),
        ),
      );
      expect(find.byType(WavyDivider), findsOneWidget);
    });

    testWidgets('JournalButton 渲染与点击', (tester) async {
      var tapped = false;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: JournalButton(
              label: '保存',
              onPressed: () => tapped = true,
            ),
          ),
        ),
      );
      await tester.tap(find.text('保存'));
      expect(tapped, isTrue);
    });

    testWidgets('StampChip 渲染与选中态', (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(body: StampChip(label: '美食', selected: true)),
        ),
      );
      expect(find.text('美食'), findsOneWidget);
    });
  });
}
