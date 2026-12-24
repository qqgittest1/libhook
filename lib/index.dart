import 'dart:io';

import 'package:code_assets/code_assets.dart';
import 'package:hooks/hooks.dart';

/// Выполняет подключение нативной библиотеки к проекту.
///
/// Библиотека должна размещаться в каталоге:
///   `prebuilt/<targetOs>/<targetArch>`.
///
/// Для `ios` используется каталог:
///   `prebuilt/ios/<simulator|device>/<targetArch>`
///
/// Для всех платформ библиотеки должны иметь одинаковое название
/// без учета расширения файла и префикса, который зависит от платформы.
/// Это название должно передаваться в эту функцию через [libraryName].
///
/// Для автоматического применения функции необходимо создать файл
/// в проекте `hook/build.dart` и в этом пакете вызывать текущую функцию
/// из `main` функции. В качестве [args] должны передаваться аргументы
/// функции `main`.
///
/// Библиотека привязывается к проекту через `asset` с идентификатором, который
/// определяется названием пакета, в котором находится библиотека и названием
/// библиотеки. Используется следующий формат для идентификатора `asset`:
///
/// `package:<package_name>/<libraryName>.dart`
///
/// Значение `package_name` берется из списка [args].
///
/// При генерации через `ffigen` файла для работы с библиотекой в верхней части
/// файла должна быть сгенерирована строка вида:
///
/// `@ffi.DefaultAsset('package:<package_name>/<libraryName>.dart')`
///
/// Значения `package_name`, `libraryName` должны совпадать с теми, которые
/// применяются для этой функции.
Future<void> prepareLibrary(String libraryName, List<String> args) async {
  const libraryExtensions = ['.so', '.dll', '.dylib', '.a', '.lib'];
  final libraryNameRegExp = RegExp(r'^[A-Za-z0-9][A-Za-z0-9._-]*$');
  if (!libraryNameRegExp.hasMatch(libraryName) ||
      libraryExtensions.any(libraryName.endsWith)) {
    throw ArgumentError.value(libraryName, 'libraryName');
  }

  await build(args, (input, output) async {
    if (!input.config.buildCodeAssets) {
      return;
    }

    final codeConfig = input.config.code;
    final os = codeConfig.targetOS;
    final arch = codeConfig.targetArchitecture;

    // На выходе всегда DynamicLoadingBundled. Проверяется только случай,
    // когда вызывающая сторона требует static.
    if (codeConfig.linkModePreference == LinkModePreference.static) {
      throw UnsupportedError(
        'Static linking is not supported by libhook: prebuilt libraries '
        'are attached with DynamicLoadingBundled.',
      );
    }

    final fileName = os.dylibFileName(libraryName);

    final relativePath = switch ((os, arch)) {
      (.linux, .x64) => 'prebuilt/linux/x64/$fileName',
      (.linux, .arm64) => 'prebuilt/linux/arm64/$fileName',

      (.windows, .x64) => 'prebuilt/windows/x64/$fileName',

      (.macOS, .x64) => 'prebuilt/macos/x64/$fileName',
      (.macOS, .arm64) => 'prebuilt/macos/arm64/$fileName',

      (.android, .arm64) => 'prebuilt/android/arm64/$fileName',
      (.android, .arm) => 'prebuilt/android/arm32/$fileName',
      (.android, .x64) => 'prebuilt/android/x64/$fileName',

      (.iOS, .arm64) when codeConfig.iOS.targetSdk == IOSSdk.iPhoneSimulator =>
        'prebuilt/ios/simulator/arm64/$fileName',
      (.iOS, .arm64) when codeConfig.iOS.targetSdk == IOSSdk.iPhoneOS =>
        'prebuilt/ios/device/arm64/$fileName',

      _ => throw UnsupportedError('Unsupported platform $os/$arch'),
    };

    final file = input.packageRoot.resolve(relativePath);

    if (!File.fromUri(file).existsSync()) {
      throw StateError('Prebuilt library not found: ${file.toFilePath()}');
    }

    output.dependencies.add(file);

    output.assets.code.add(
      // При генерации ffi биндингов должны применяться такие же packageName, libraryName.
      CodeAsset(
        package: input.packageName,
        name: '$libraryName.dart',
        linkMode: DynamicLoadingBundled(),
        file: file,
      ),
    );
  });
}
