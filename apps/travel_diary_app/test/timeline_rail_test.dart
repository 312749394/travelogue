import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:travel_diary_app/src/screens/trip_detail_screen.dart';
import 'package:travel_diary_app/src/widgets/journal/journal.dart';

/// 时间轴纵轴布局回归测试(2026-09-30 用户反馈:
/// "印章上面是时间,应该在左边时间轴上")。
///
/// 约束:日期印章必须压在左侧纵轴上(84px  rail 列内居中),
/// 足迹卡片在纵轴右侧,印章中心 x 必须小于卡片左边缘 x。
/// 静态演示与运行时(_JournalTimeline)共用同一布局模式,此处测演示分支。
void main() {
  testWidgets('日期印章在左侧纵轴上,卡片在右', (tester) async {
    // 无 AppScope 时 TripDetailScreen 走静态演示分支。
    await tester.pumpWidget(
      const MaterialApp(home: TripDetailScreen()),
    );
    await tester.pump(const Duration(milliseconds: 100));

    final stamp = find.byWidgetPredicate(
      (w) => w is StampDate && w.text == '9月22日',
    );
    expect(stamp, findsOneWidget);

    // 印章中心应在左侧纵轴列内。注意 PageFrame 在宽屏上居中内容,
    // 故不断言绝对 x,只断言"印章在卡片左侧"(这才是用户反馈的核心)。
    final stampCenter = tester.getCenter(stamp);

    // 卡片("西湖"标题)在印章右侧。
    final cardTitle = find.text('西湖');
    expect(cardTitle, findsOneWidget);
    final cardLeft = tester.getTopLeft(
      find.ancestor(of: cardTitle, matching: find.byType(Card)).first,
    );
    expect(stampCenter.dx, lessThan(cardLeft.dx));

    // 印章与卡片水平间距合理(印章在 84px 纵轴列内居中,卡片从纵轴右侧开始)。
    expect(cardLeft.dx - stampCenter.dx, greaterThan(20));

    // 纵轴虚线绘制器存在(与运行时 _JournalTimeline 共用)。
    expect(find.byType(CustomPaint), findsWidgets);
  });

  testWidgets('JournalCard 内的 ListTile 不触发 ink 断言', (tester) async {
    // 2026-09-30 修复:JournalCard 底色改由 Material 绘制,
    // 卡片内的 ListTile 能找到 Material 祖先画水波纹。
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: JournalCard(
            padding: EdgeInsets.zero,
            child: ListTile(title: Text('设置项')),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('设置项'), findsOneWidget);
    // 若断言仍存在,此处会抛 "ink splashes may be invisible"。
    expect(tester.takeException(), isNull);
  });
}
