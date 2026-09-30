import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:travel_diary_app/src/theme/journal_transitions.dart';

void main() {
  for (final reduced in [false, true]) {
    testWidgets('page transition reduced motion = $reduced', (tester) async {
      const transitions = JournalPageTransitionsBuilder();
      await tester.pumpWidget(Directionality(
          textDirection: TextDirection.ltr,
          child: MediaQuery(
            data: MediaQueryData(disableAnimations: reduced),
            child: Builder(
                builder: (context) => transitions.buildTransitions(
                      MaterialPageRoute<void>(builder: (_) => const SizedBox()),
                      context,
                      const AlwaysStoppedAnimation<double>(.5),
                      const AlwaysStoppedAnimation<double>(0),
                      const Text('page'),
                    )),
          )));
      expect(find.text('page'), findsOneWidget);
      expect(find.byType(SlideTransition),
          reduced ? findsNothing : findsOneWidget);
      if (!reduced) {
        final transition =
            tester.widget<SlideTransition>(find.byType(SlideTransition));
        expect(transition.position.value.dx, inExclusiveRange(0, .045));
      }
      expect(tester.takeException(), isNull);
    });
  }
}
