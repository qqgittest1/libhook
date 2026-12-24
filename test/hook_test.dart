import 'dart:io';

import 'package:code_assets/code_assets.dart';
import 'package:hooks/hooks.dart';
import 'package:libhook/index.dart';
import 'package:test/test.dart';

// testCodeBuildHook использует текущий каталог пакета как packageRoot,
// поэтому временные prebuilt-файлы создаются прямо здесь.
final _packageRoot = Directory.current.uri;

/// Создаёт временный prebuilt-файл в packageRoot и удаляет его после проверки.
Future<void> _withPrebuilt(
  String relativePath,
  Future<void> Function() action,
  List<int> bytes,
) async {
  final file = File.fromUri(_packageRoot.resolve(relativePath));
  file.parent.createSync(recursive: true);
  file.writeAsBytesSync(bytes);
  try {
    await action();
  } finally {
    if (file.existsSync()) {
      file.deleteSync();
    }
  }
}

/// Запускает hook с подменой target OS/arch и позволяет проверить output.
Future<void> _runHook({
  required OS targetOS,
  required Architecture targetArch,
  required void Function(BuildInput input, BuildOutput output) check,
  IOSSdk targetIOSSdk = IOSSdk.iPhoneOS,
  LinkModePreference linkModePreference = LinkModePreference.dynamic,
}) async {
  await testCodeBuildHook(
    mainMethod: (args) => prepareLibrary('probe', args),
    targetOS: targetOS,
    targetArchitecture: targetArch,
    targetIOSSdk: targetIOSSdk,
    linkModePreference: linkModePreference,
    check: check,
  );
}

void main() {
  tearDownAll(() {
    final directory = Directory('prebuilt');
    if (directory.existsSync()) {
      directory.deleteSync(recursive: true);
    }
  });

  group('prepareLibrary', () {
    test('формирует asset id и DynamicLoadingBundled', () async {
      // Проверяем, что библиотека привязана к пакету и помечена как
      // динамически загружаемый bundled-файл, а не системная библиотека.
      await _withPrebuilt('prebuilt/linux/x64/libprobe.so', () async {
        await _runHook(
          targetOS: OS.linux,
          targetArch: Architecture.x64,
          check: (input, output) {
            final asset = output.assets.code.single;
            expect(asset.id, 'package:libhook/probe.dart');
            expect(asset.linkMode, isA<DynamicLoadingBundled>());
            expect(asset.file?.path, endsWith('libprobe.so'));
          },
        );
      }, _minimalElfX64);
    });

    test('добавляет выбранный файл в dependencies', () async {
      // Зависимость нужна кэшу хука: при замене prebuilt-файла сборка
      // должна повториться, а не использовать старый native_assets.yaml.
      await _withPrebuilt('prebuilt/linux/x64/libprobe.so', () async {
        await _runHook(
          targetOS: OS.linux,
          targetArch: Architecture.x64,
          check: (input, output) {
            final asset = output.assets.code.single;
            expect(output.dependencies, contains(asset.file));
          },
        );
      }, _minimalElfX64);
    });

    test('для android arm использует каталог arm32', () async {
      // Architecture.arm соответствует NDK ABI armeabi-v7a, каталог — arm32.
      await _withPrebuilt('prebuilt/android/arm32/libprobe.so', () async {
        await _runHook(
          targetOS: OS.android,
          targetArch: Architecture.arm,
          check: (input, output) {
            expect(
              output.assets.code.single.file?.path,
              endsWith('prebuilt/android/arm32/libprobe.so'),
            );
          },
        );
      }, _minimalElfArm);
    });

    test('для iOS device выбирает device/arm64', () async {
      // У iOS device и simulator несовместимые SDK, поэтому проверяем обе
      // ветки отдельно: arm64 device и arm64 simulator.
      await _withPrebuilt('prebuilt/ios/device/arm64/libprobe.dylib', () async {
        await _runHook(
          targetOS: OS.iOS,
          targetArch: Architecture.arm64,
          targetIOSSdk: IOSSdk.iPhoneOS,
          check: (input, output) {
            expect(
              output.assets.code.single.file?.path,
              endsWith('prebuilt/ios/device/arm64/libprobe.dylib'),
            );
          },
        );
      }, _minimalMachOArm64);
    });

    test('для iOS simulator выбирает simulator/arm64', () async {
      await _withPrebuilt(
        'prebuilt/ios/simulator/arm64/libprobe.dylib',
        () async {
          await _runHook(
            targetOS: OS.iOS,
            targetArch: Architecture.arm64,
            targetIOSSdk: IOSSdk.iPhoneSimulator,
            check: (input, output) {
              expect(
                output.assets.code.single.file?.path,
                endsWith('prebuilt/ios/simulator/arm64/libprobe.dylib'),
              );
            },
          );
        },
        _minimalMachOArm64,
      );
    });

    test('бросает StateError, если prebuilt-файл отсутствует', () async {
      // Ветка, когда платформа поддержана, но бинарник не положили в prebuilt.
      expect(
        () => _runHook(
          targetOS: OS.linux,
          targetArch: Architecture.x64,
          check: (input, output) {},
        ),
        throwsA(isA<StateError>()),
      );
    });

    test('бросает UnsupportedError для неизвестной платформы', () async {
      // riscv32 намеренно не поддержан: лучше явная ошибка, чем попытка
      // загрузить бинарник другой архитектуры.
      await _withPrebuilt('prebuilt/linux/x64/libprobe.so', () async {
        expect(
          () => _runHook(
            targetOS: OS.linux,
            targetArch: Architecture.riscv32,
            check: (input, output) {},
          ),
          throwsA(isA<UnsupportedError>()),
        );
      }, _minimalElfX64);
    });

    test('бросает ArgumentError на некорректном libraryName', () async {
      // Имя не должно содержать пути, расширения и служебные символы:
      // префикс lib и расширение добавляются автоматически.
      for (final name in ['../evil', '', 'libfoo.so', 'foo.dll', 'foo bar']) {
        await expectLater(
          () => prepareLibrary(name, const []),
          throwsA(isA<ArgumentError>()),
        );
      }
    });

    test('бросает UnsupportedError при static link mode', () async {
      // Prebuilt подключается только как DynamicLoadingBundled.
      await _withPrebuilt('prebuilt/linux/x64/libprobe.so', () async {
        expect(
          () => _runHook(
            targetOS: OS.linux,
            targetArch: Architecture.x64,
            linkModePreference: LinkModePreference.static,
            check: (input, output) {},
          ),
          throwsA(isA<UnsupportedError>()),
        );
      }, _minimalElfX64);
    });
  });
}

/// Минимальные заголовки, чтобы встроенная проверка code_assets считала
/// файлы подходящими под целевую архитектуру.
const _minimalElfX64 = <int>[
  0x7f, 0x45, 0x4c, 0x46, // ELF magic
  0x02, // 64-bit
  0x01, // little-endian
  0x01, // version
  0x00, // OS ABI
  0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
  0x03, 0x00, // ET_DYN
  0x3e, 0x00, // EM_X86_64
];

const _minimalElfArm = <int>[
  0x7f, 0x45, 0x4c, 0x46,
  0x01, // 32-bit
  0x01,
  0x01,
  0x00,
  0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
  0x03, 0x00,
  0x28, 0x00, // EM_ARM
];

const _minimalMachOArm64 = <int>[
  0xcf, 0xfa, 0xed, 0xfe, // MH_MAGIC_64, little-endian
  0x0c, 0x00, 0x00, 0x01, // CPU_TYPE_ARM64
  0x00, 0x00, 0x00, 0x00, // CPU_SUBTYPE_ARM64_ALL
];
