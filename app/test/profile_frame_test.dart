// Another user's profile page showed MY avatar frame instead of theirs.
import 'package:flutter_test/flutter_test.dart';
import 'package:samafox/widgets/FramedAvatar.dart';

void main() {
  String? url(bool own, String? mine, String? owner) => AvatarFrame.profileFrameUrl(
      isOwnProfile: own, myActiveFrameUrl: mine, ownerFrameUrl: owner);

  test("another user's page shows their frame, never mine", () {
    expect(url(false, '/mine.png', '/theirs.png'), '/theirs.png');
    expect(url(false, '/mine.png', null), isNull);
    expect(url(false, '/mine.png', ''), isNull);
  });

  test('my page shows the frame I just equipped', () {
    expect(url(true, '/new.png', '/old.png'), '/new.png');
    expect(url(true, null, '/old.png'), '/old.png');
    expect(url(true, null, null), isNull);
  });
}
