import 'package:flutter_test/flutter_test.dart';
import 'package:veil/security/seed_phrase.dart';

void main() {
  test('generates valid 24-word English BIP-39 phrases', () {
    final p1 = SeedPhrase.generate();
    final p2 = SeedPhrase.generate();
    expect(p1, isNot(p2));
    expect(SeedPhrase.normalizeAndValidate(p1), hasLength(24));
    expect(SeedPhrase.normalizeAndValidate(p2), hasLength(24));
  });

  test('rejects invalid word counts and invalid checksums', () {
    expect(
      () => SeedPhrase.normalizeAndValidate('abandon abandon abandon'),
      throwsFormatException,
    );
    expect(
      () => SeedPhrase.normalizeAndValidate(
        List.filled(24, 'notaword').join(' '),
      ),
      throwsFormatException,
    );
  });

  test('derives deterministic origin-bound credentials matching seed-account protocol', () async {
    final phrase = SeedPhrase.generate();
    final creds1 = await SeedPhrase.deriveCredentials(
      phrase: phrase.toUpperCase().replaceAll(' ', '   '),
      projectUrl: 'https://example.supabase.co/',
    );
    final creds2 = await SeedPhrase.deriveCredentials(
      phrase: phrase,
      projectUrl: 'https://EXAMPLE.supabase.co',
    );
    final otherOrigin = await SeedPhrase.deriveCredentials(
      phrase: phrase,
      projectUrl: 'https://other.supabase.co',
    );

    expect(creds1.accountId, creds2.accountId);
    expect(creds1.password, creds2.password);
    expect(creds1.accountId, isNot(otherOrigin.accountId));
    expect(creds1.password, isNot(otherOrigin.password));
    expect(
      RegExp(r'^v1\.[a-z2-7]{51}[aq]$').hasMatch(creds1.accountId),
      isTrue,
    );
    expect(
      RegExp(r'^Veil1![A-Za-z0-9_-]{43}$').hasMatch(creds1.password),
      isTrue,
    );
    expect(creds1.email, '${creds1.accountId}@seed.veil.invalid');
  });
}
