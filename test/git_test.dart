import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:tncode/git.dart';

void main() {
  late Directory dir;

  void git(List<String> arguments) {
    final result = Process.runSync('git', [
      '-c',
      'user.name=Test',
      '-c',
      'user.email=test@example.com',
      ...arguments,
    ], workingDirectory: dir.path);
    if (result.exitCode != 0) fail('git $arguments: ${result.stderr}');
  }

  void write(String text) =>
      File('${dir.path}/file.txt').writeAsStringSync(text);

  /// Waits until [done], or for some seconds.
  Future<void> until(bool Function() done) async {
    for (var i = 0; i < 200 && !done(); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
  }

  /// Waits until [checkout] says that [name] is checked out.
  Future<void> becomes(Checkout checkout, String? name) async {
    await until(() => checkout.name == name);
    expect(checkout.name, name);
  }

  setUp(() {
    dir = Directory.systemTemp.createTempSync('tncode_git_test');
    git(['init', '-q', '-b', 'main']);
    write('one');
    git(['add', '.']);
    git(['commit', '-q', '-m', 'One']);
    git(['switch', '-q', '-c', 'other']);
    write('two');
    git(['commit', '-q', '-a', '-m', 'Two']);
    git(['switch', '-q', 'main']);
  });
  tearDown(() => dir.deleteSync(recursive: true));

  test('reads the branch, and the branches there are', () async {
    final checkout = Checkout(dir.path);
    addTearDown(checkout.dispose);
    expect(checkout.name, isNull);
    await becomes(checkout, 'main');
    expect(checkout.detached, isFalse);
    expect(await checkout.branches(), ['main', 'other']);
  });

  test('counts the files that are changed, as they change', () async {
    Future<void> counts(Checkout checkout, int files) async {
      await until(() => checkout.changed == files);
      expect(checkout.changed, files);
    }

    final checkout = Checkout(dir.path);
    addTearDown(checkout.dispose);
    // Waits until a directory of the project is watched, which it is a
    // moment after the system told of it.
    Future<void> watched(String path) async {
      final watched = '${dir.path}$path';
      await until(() => checkout.tree!.watched.contains(watched));
      expect(checkout.tree!.watched, contains(watched));
      await checkout.tree!.settled;
    }

    expect(checkout.changed, isNull);
    await counts(checkout, 0);

    await checkout.settled;
    final watch = Stopwatch()..start();
    write('changed');
    File('${dir.path}/new.txt').writeAsStringSync('new');
    await counts(checkout, 2);

    git(['add', '.']);
    git(['commit', '-q', '-m', 'Both']);
    await counts(checkout, 0);

    // In directories that came after, however deep and however fast.
    Directory('${dir.path}/a/b/c').createSync(recursive: true);
    await watched('/a/b/c');
    File('${dir.path}/a/b/c/deep.txt').writeAsStringSync('deep');
    await counts(checkout, 1);
    git(['add', '.']);
    git(['commit', '-q', '-m', 'Deep']);
    await counts(checkout, 0);
    File('${dir.path}/a/b/c/deep.txt').writeAsStringSync('deeper');
    await counts(checkout, 1);

    // And in one that went and came again.
    Directory('${dir.path}/a').deleteSync(recursive: true);
    await counts(checkout, 1);
    Directory('${dir.path}/a/b/c').createSync(recursive: true);
    File('${dir.path}/a/b/c/deep.txt').writeAsStringSync('deep');
    await counts(checkout, 0);
    await watched('/a/b/c');
    File('${dir.path}/a/b/c/deep.txt').writeAsStringSync('deepest');
    await counts(checkout, 1);
    // All of it was told of, and none of it found by looking time and again.
    expect(watch.elapsed, lessThan(const Duration(seconds: 3)));
  });

  test('watches no directory that git ignores', () async {
    File('${dir.path}/.gitignore').writeAsStringSync('build/\n');
    Directory('${dir.path}/build/out').createSync(recursive: true);
    Directory('${dir.path}/lib/src').createSync(recursive: true);
    final tree = TreeWatcher(dir.path, onChange: () {}, onUnwatched: () {});
    addTearDown(tree.dispose);
    Future<void> watches(List<String> dirs) async {
      final paths = {for (final path in dirs) '${dir.path}$path'};
      await until(() => tree.watched.toSet().length == paths.length);
      expect(tree.watched.toSet(), paths);
    }

    await watches(['', '/lib', '/lib/src']);

    // Nor one that is made later, or ignored later.
    Directory('${dir.path}/lib/build').createSync();
    Directory('${dir.path}/tool').createSync();
    await watches(['', '/lib', '/lib/src', '/tool']);
    File('${dir.path}/.gitignore').writeAsStringSync('build/\nsrc/\n');
    await watches(['', '/lib', '/tool']);
  });

  test('follows a branch that is changed elsewhere', () async {
    final checkout = Checkout(dir.path);
    addTearDown(checkout.dispose);
    await becomes(checkout, 'main');
    await checkout.settled;
    var changes = 0;
    checkout.addListener(() => changes++);

    git(['switch', '-q', 'other']);
    await becomes(checkout, 'other');
    expect(changes, 1);

    git(['switch', '-q', '--detach', 'main']);
    await until(() => checkout.detached);
    expect(checkout.detached, isTrue);
    expect(checkout.name, matches(RegExp(r'^[0-9a-f]{7,}$')));
    // The commit is not offered as a branch.
    expect(await checkout.branches(), ['main', 'other']);
  });

  test('checks out another branch', () async {
    final checkout = Checkout(dir.path);
    addTearDown(checkout.dispose);
    await becomes(checkout, 'main');
    expect(await checkout.switchTo('other'), isNull);
    expect(checkout.name, 'other');
    expect(File('${dir.path}/file.txt').readAsStringSync(), 'two');
  });

  test('says why git would not check a branch out', () async {
    final checkout = Checkout(dir.path);
    addTearDown(checkout.dispose);
    await becomes(checkout, 'main');
    write('changed and not committed');

    final refused = await checkout.switchTo('other');
    expect(refused, contains('would be overwritten'));
    expect(refused, contains('file.txt'));
    expect(checkout.name, 'main');

    expect(await checkout.switchTo('none-such'), contains('none-such'));
    expect(checkout.name, 'main');
  });

  test('has no branch where there is no repository', () async {
    final plain = Directory.systemTemp.createTempSync('tncode_git_test');
    addTearDown(() => plain.deleteSync(recursive: true));
    final checkout = Checkout(plain.path);
    addTearDown(checkout.dispose);
    await checkout.settled;
    expect(checkout.name, isNull);
    expect(checkout.changed, isNull);
    expect(await checkout.branches(), isEmpty);
  });
}
