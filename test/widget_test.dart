import 'package:flutter_test/flutter_test.dart';
import 'package:routerx/main.dart';

void main() {
  testWidgets('RouterX dashboard renders the router connection section', (tester) async {
    await tester.pumpWidget(const RouterXApp(enableLivePingMonitor: false));
    // Let the dashboard's 4-second connectivity timeout complete under FakeAsync.
    await tester.pump(const Duration(seconds: 5));

    expect(find.text('RouterX'), findsOneWidget);
    expect(find.text('ROUTER CONNECTION'), findsOneWidget);
  });

  testWidgets('Speed Test tab opens the internet speed test screen', (tester) async {
    await tester.pumpWidget(const RouterXApp(enableLivePingMonitor: false));
    // Complete the dashboard connectivity timeout before navigating away.
    await tester.pump(const Duration(seconds: 5));
    await tester.tap(find.text('Speed Test'));
    // The app has an indeterminate progress animation; avoid pumpAndSettle.
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));

    expect(find.text('INTERNET SPEED TEST'), findsOneWidget);
    expect(find.text('Start speed test'), findsOneWidget);
  });
  testWidgets('BDIX Test tab opens the embedded BDIX speed test', (tester) async {
    await tester.pumpWidget(const RouterXApp(enableLivePingMonitor: false));
    await tester.pump(const Duration(seconds: 5));
    await tester.tap(find.text('BDIX Test'));
    await tester.pump();
    expect(find.text('BDIX SPEED TEST'), findsOneWidget);
  });

}
