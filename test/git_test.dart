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

  /// Waits until [branch] says that [name] is checked out.
  Future<void> becomes(GitBranch branch, String? name) async {
    for (var i = 0; i < 100 && branch.name != name; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    expect(branch.name, name);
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
    final branch = GitBranch(dir.path);
    addTearDown(branch.dispose);
    expect(branch.name, isNull);
    await becomes(branch, 'main');
    expect(branch.detached, isFalse);
    expect(await branch.branches(), ['main', 'other']);
  });

  test('follows a branch that is changed elsewhere', () async {
    final branch = GitBranch(dir.path);
    addTearDown(branch.dispose);
    await becomes(branch, 'main');
    // The directory of git is watched a moment after the branch is read.
    await Future<void>.delayed(const Duration(milliseconds: 200));
    var changes = 0;
    branch.addListener(() => changes++);

    git(['switch', '-q', 'other']);
    await becomes(branch, 'other');
    expect(changes, 1);

    git(['switch', '-q', '--detach', 'main']);
    for (var i = 0; i < 100 && !branch.detached; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    expect(branch.detached, isTrue);
    expect(branch.name, matches(RegExp(r'^[0-9a-f]{7,}$')));
    // The commit is not offered as a branch.
    expect(await branch.branches(), ['main', 'other']);
  });

  test('checks out another branch', () async {
    final branch = GitBranch(dir.path);
    addTearDown(branch.dispose);
    await becomes(branch, 'main');
    expect(await branch.switchTo('other'), isNull);
    expect(branch.name, 'other');
    expect(File('${dir.path}/file.txt').readAsStringSync(), 'two');
  });

  test('says why git would not check a branch out', () async {
    final branch = GitBranch(dir.path);
    addTearDown(branch.dispose);
    await becomes(branch, 'main');
    write('changed and not committed');

    final refused = await branch.switchTo('other');
    expect(refused, contains('would be overwritten'));
    expect(refused, contains('file.txt'));
    expect(branch.name, 'main');

    expect(await branch.switchTo('none-such'), contains('none-such'));
    expect(branch.name, 'main');
  });

  test('has no branch where there is no repository', () async {
    final plain = Directory.systemTemp.createTempSync('tncode_git_test');
    addTearDown(() => plain.deleteSync(recursive: true));
    final branch = GitBranch(plain.path);
    addTearDown(branch.dispose);
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(branch.name, isNull);
    expect(await branch.branches(), isEmpty);
  });
}
