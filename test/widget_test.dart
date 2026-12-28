import 'package:flutter_test/flutter_test.dart';
import 'package:mybooks/main.dart';

void main() {
  testWidgets('MyBooks app boots', (WidgetTester tester) async {
    await tester.pumpWidget(const MyBooksApp());
    expect(find.text('MyBooks'), findsOneWidget);
  });
}
